import AVFoundation
import Darwin
import Foundation
import NaturalLanguage

/// Low-overhead, ultra-responsive native Metal/GGML Qwen3-ASR engine with Silero VAD v6.2 voice gating.
final class QwenASREngine: @unchecked Sendable {
    static let defaultModelsDirectory: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/LiveSubtitle/models"
    }()

    static let legacyModelsDirectory: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/hex/models"
    }()

    static let defaultRuntimeLibDirectory: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/LiveSubtitle/lib"
    }()

    static let defaultModelFilename = "Qwen3-ASR-0.6B-Q8_0.gguf"
    static let defaultVADFilename = "silero-vad-v6.2-F32.gguf"

    static func effectiveModelsDirectory(customDir: String?) -> String {
        let trimmed = customDir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return (trimmed as NSString).expandingTildeInPath }
        if findModelFile(in: defaultModelsDirectory, preferredName: defaultModelFilename, prefix: "qwen3-asr") != nil {
            return defaultModelsDirectory
        }
        if findModelFile(in: legacyModelsDirectory, preferredName: defaultModelFilename, prefix: "qwen3-asr") != nil {
            return legacyModelsDirectory
        }
        return defaultModelsDirectory
    }

    private static func findModelFile(in dir: String, preferredName: String, prefix: String) -> String? {
        let fm = FileManager.default
        let exact = (dir as NSString).appendingPathComponent(preferredName)
        if fm.fileExists(atPath: exact) { return exact }
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        if let matched = items.sorted().first(where: {
            let lower = $0.lowercased()
            return lower.hasPrefix(prefix) && lower.hasSuffix(".gguf")
        }) {
            return (dir as NSString).appendingPathComponent(matched)
        }
        return nil
    }

    static func resolveModelPath(customDir: String? = nil) -> String {
        let dir = effectiveModelsDirectory(customDir: customDir)
        return findModelFile(in: dir, preferredName: defaultModelFilename, prefix: "qwen3-asr")
            ?? (dir as NSString).appendingPathComponent(defaultModelFilename)
    }

    static func resolveVADModelPath(customDir: String? = nil) -> String {
        let dir = effectiveModelsDirectory(customDir: customDir)
        return findModelFile(in: dir, preferredName: defaultVADFilename, prefix: "silero-vad")
            ?? (dir as NSString).appendingPathComponent(defaultVADFilename)
    }

    static func isModelAvailable(customDir: String? = nil) -> Bool {
        FileManager.default.fileExists(atPath: resolveModelPath(customDir: customDir))
    }

    static func isVADAvailable(customDir: String? = nil) -> Bool {
        FileManager.default.fileExists(atPath: resolveVADModelPath(customDir: customDir))
    }

    static func resolveLibraryDirectory(customDir: String? = nil) -> String? {
        let fm = FileManager.default
        var candidateDirs: [String] = []
        let trimmed = customDir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            candidateDirs.append((trimmed as NSString).expandingTildeInPath)
        }
        if let fw = Bundle.main.privateFrameworksPath {
            candidateDirs.append(fw)
        }
        if let envDir = ProcessInfo.processInfo.environment["TRANSCRIBE_LIB_DIR"], !envDir.isEmpty {
            candidateDirs.append((envDir as NSString).expandingTildeInPath)
        }
        candidateDirs.append(defaultRuntimeLibDirectory)

        for dir in candidateDirs {
            if fm.fileExists(atPath: "\(dir)/libtranscribe.dylib") {
                return dir
            }
        }
        return nil
    }

    static func isLibraryAvailable(customDir: String? = nil) -> Bool {
        resolveLibraryDirectory(customDir: customDir) != nil
    }

    static func isRuntimeReady(modelDir: String? = nil, libDir: String? = nil) -> Bool {
        isModelAvailable(customDir: modelDir) && isLibraryAvailable(customDir: libDir)
    }

    // MARK: C Function Pointer Types (Verified against libtranscribe.dylib v0.5.2 ABI)
    private typealias FnInitBackends = @convention(c) () -> Int32
    private typealias FnParamsInit = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias FnModelLoadFile = @convention(c) (UnsafePointer<CChar>?, UnsafeRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    private typealias FnSessionInit = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    private typealias FnRun = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Float>?, Int32, UnsafeRawPointer?) -> Int32
    private typealias FnSessionStr = @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
    private typealias FnFreePtr = @convention(c) (UnsafeMutableRawPointer?) -> Void

    // Silero VAD C ABI (Verified via disassembly & ctypes against silero-vad-v6.2-F32.gguf)
    private typealias FnVADSessionInit = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    private typealias FnVADStreamFeed = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Float>?, Int32, UnsafeRawPointer?) -> Int32
    private typealias FnVADStreamReset = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias FnVADGetResult = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32
    private typealias FnVADProbs = @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<Float>?

    private struct LibSymbols {
        let initBackends: FnInitBackends
        let modelLoadParamsInit: FnParamsInit
        let modelLoadFile: FnModelLoadFile
        let sessionParamsInit: FnParamsInit
        let sessionInit: FnSessionInit
        let runParamsInit: FnParamsInit
        let run: FnRun
        let fullText: FnSessionStr
        let detectedLanguage: FnSessionStr
        let sessionFree: FnFreePtr
        let modelFree: FnFreePtr

        // Optional Silero VAD symbols
        let vadSessionParamsInit: FnParamsInit?
        let vadSessionInit: FnVADSessionInit?
        let vadSessionFree: FnFreePtr?
        let vadParamsInit: FnParamsInit?
        let vadResultInit: FnParamsInit?
        let vadStreamFeed: FnVADStreamFeed?
        let vadStreamReset: FnVADStreamReset?
        let vadGetResult: FnVADGetResult?
        let vadProbs: FnVADProbs?
    }

    private static var loadedSymbols: LibSymbols?
    private static var loadedFromDir: String?
    private static let loadLock = NSLock()

    private static func loadLibrary(customDir: String? = nil) throws -> LibSymbols {
        loadLock.lock()
        defer { loadLock.unlock() }
        guard let dir = resolveLibraryDirectory(customDir: customDir) else {
            throw NSError(domain: "QwenASREngine", code: -10, userInfo: [
                NSLocalizedDescriptionKey: "未找到 libtranscribe.dylib 动态库，请在「偏好设置 → 引擎与翻译」中指定动态库目录或使用内置打包版本"
            ])
        }
        if let existing = loadedSymbols, loadedFromDir == dir {
            return existing
        }

        let deps = ["libggml-base.dylib", "libggml-cpu.dylib", "libggml-metal.dylib", "libggml.dylib"]
        for dep in deps {
            _ = dlopen("\(dir)/\(dep)", RTLD_NOW | RTLD_GLOBAL)
        }
        guard let handle = dlopen("\(dir)/libtranscribe.dylib", RTLD_NOW | RTLD_GLOBAL) else {
            let err = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            throw NSError(domain: "QwenASREngine", code: -11, userInfo: [
                NSLocalizedDescriptionKey: "加载 libtranscribe.dylib 失败：\(err)"
            ])
        }

        func sym<T>(_ name: String, as type: T.Type) throws -> T {
            guard let ptr = dlsym(handle, name) else {
                throw NSError(domain: "QwenASREngine", code: -12, userInfo: [
                    NSLocalizedDescriptionKey: "缺少符号 \(name)"
                ])
            }
            return unsafeBitCast(ptr, to: T.self)
        }

        func optSym<T>(_ name: String, as type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: T.self)
        }

        let syms = LibSymbols(
            initBackends: try sym("transcribe_init_backends_default", as: FnInitBackends.self),
            modelLoadParamsInit: try sym("transcribe_model_load_params_init", as: FnParamsInit.self),
            modelLoadFile: try sym("transcribe_model_load_file", as: FnModelLoadFile.self),
            sessionParamsInit: try sym("transcribe_session_params_init", as: FnParamsInit.self),
            sessionInit: try sym("transcribe_session_init", as: FnSessionInit.self),
            runParamsInit: try sym("transcribe_run_params_init", as: FnParamsInit.self),
            run: try sym("transcribe_run", as: FnRun.self),
            fullText: try sym("transcribe_full_text", as: FnSessionStr.self),
            detectedLanguage: try sym("transcribe_detected_language", as: FnSessionStr.self),
            sessionFree: try sym("transcribe_session_free", as: FnFreePtr.self),
            modelFree: try sym("transcribe_model_free", as: FnFreePtr.self),
            vadSessionParamsInit: optSym("transcribe_vad_session_params_init", as: FnParamsInit.self),
            vadSessionInit: optSym("transcribe_vad_session_init", as: FnVADSessionInit.self),
            vadSessionFree: optSym("transcribe_vad_session_free", as: FnFreePtr.self),
            vadParamsInit: optSym("transcribe_vad_params_init", as: FnParamsInit.self),
            vadResultInit: optSym("transcribe_vad_result_init", as: FnParamsInit.self),
            vadStreamFeed: optSym("transcribe_vad_stream_feed", as: FnVADStreamFeed.self),
            vadStreamReset: optSym("transcribe_vad_stream_reset", as: FnVADStreamReset.self),
            vadGetResult: optSym("transcribe_vad_get_result", as: FnVADGetResult.self),
            vadProbs: optSym("transcribe_vad_probs", as: FnVADProbs.self)
        )

        _ = syms.initBackends()
        loadedSymbols = syms
        loadedFromDir = dir
        return syms
    }

    // MARK: Instance State

    private let symbols: LibSymbols
    private var modelPtr: UnsafeMutableRawPointer?
    private var sessionPtr: UnsafeMutableRawPointer?
    private var runParamsBuf: [UInt8]

    // Silero VAD state (runs strictly on CPU @ ~0.14ms/frame, 0% GPU)
    private var vadModelPtr: UnsafeMutableRawPointer?
    private var vadSessionPtr: UnsafeMutableRawPointer?
    private var vadParamsBuf: [UInt8] = []
    private var vadResultBuf: [UInt8] = []
    private var lastVADProbCount: Int = 0
    let usingSileroVAD: Bool

    private let inferenceQueue = DispatchQueue(label: "com.livesubtitle.qwen3asr.infer", qos: .userInitiated)
    private let bufferLock = NSLock()
    private let fallbackConverter: AudioBufferConverter

    // 16kHz mono PCM rolling window state
    private var preRollRing: [Float] = []
    private let preRollMaxSamples = 2400 // 150ms pre-roll so first syllable isn't clipped
    private var utterancePCM: [Float] = []
    private var isSpeaking: Bool = false
    private var lastSpeechTime: CFAbsoluteTime = 0
    private var lastPartialDispatchTime: CFAbsoluteTime = 0
    private var lastInferredSampleCount: Int = 0
    private var lastSpeechSampleCount: Int = 0
    private var lastPartialResult: (text: String, lang: AppLanguage?)?
    private var isInferring: Bool = false
    private var pendingInference: (samples: [Float], isFinal: Bool)?
    private var isStopped: Bool = false

    // Fallback adaptive noise floor (used only if Silero VAD model is unavailable)
    private var noiseFloorDB: Float = -56.0

    // Backend-tuned low-latency & smart clause-boundary cadence:
    // Metal mode uses CPU Silero VAD gating (0% GPU on silence) + 220ms responsive partials + 6s clause ceiling.
    private let minPartialSamples: Int
    private let minNewSamplesForPartial: Int
    private let partialIntervalSec: CFAbsoluteTime
    private let silenceFinalizeSec: CFAbsoluteTime      // Mid-sentence breath tolerance (avoids choppy splits)
    private let sentenceEndSilenceSec: CFAbsoluteTime   // Fast finalize when text already ends with .?!。？！
    private let maxUtteranceSamples: Int
    private let softSentenceCutSamples: Int
    private let softClauseCutSamples: Int
    private let rollOverlapSamples: Int = 2560 // 160ms tight overlap on continuous speech roll

    // Silero VAD probability hysteresis (filters out BGM/SFX cleanly)
    private let vadStartThreshold: Float = 0.46
    private let vadContinueThreshold: Float = 0.28

    enum ComputeBackend: UInt32 {
        case metalAuto = 0
        case cpuStrict = 1
    }

    let backend: ComputeBackend
    var onResult: (@Sendable (_ text: String, _ detectedLang: AppLanguage?, _ isFinal: Bool, _ latencyMs: Double) -> Void)?

    init(
        modelPath: String = QwenASREngine.resolveModelPath(),
        vadModelPath: String = QwenASREngine.resolveVADModelPath(),
        libraryDir: String? = nil,
        backend: ComputeBackend = .metalAuto
    ) throws {
        self.backend = backend
        if backend == .metalAuto {
            self.minPartialSamples = 11200         // 0.70s first partial (avoids half-syllable hallucinations & noise pops)
            self.minNewSamplesForPartial = 8000    // 0.50s new speech increment (~2 Hz steady cadence)
            self.partialIntervalSec = 0.50         // 500ms balanced interval (stable clauses + low GPU churn)
            self.silenceFinalizeSec = 0.52         // 520ms mid-sentence breath tolerance
            self.sentenceEndSilenceSec = 0.36      // 360ms fast finalize on genuine complete sentences
            self.maxUtteranceSamples = 72000       // 4.5s ceiling keeps full-buffer re-decode fast
            self.softSentenceCutSamples = 40000    // 2.5s natural sentence-punctuation boundary cut
            self.softClauseCutSamples = 60000      // 3.75s fallback clause cut
        } else {
            self.minPartialSamples = 11200         // 0.70s first partial
            self.minNewSamplesForPartial = 9600    // 0.60s new speech increment
            self.partialIntervalSec = 0.65         // 650ms balanced CPU cadence
            self.silenceFinalizeSec = 0.54         // 540ms mid-sentence breath tolerance
            self.sentenceEndSilenceSec = 0.38      // 380ms fast finalize on genuine complete sentences
            self.maxUtteranceSamples = 64000       // 4.0s ceiling
            self.softSentenceCutSamples = 38400    // 2.4s natural sentence-punctuation boundary cut
            self.softClauseCutSamples = 56000      // 3.5s fallback clause cut
        }
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw NSError(domain: "QwenASREngine", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "未找到本地 Qwen3-ASR 模型：\(modelPath)"
            ])
        }

        let syms = try Self.loadLibrary(customDir: libraryDir)
        self.symbols = syms

        var loadParams = [UInt8](repeating: 0, count: 128)
        loadParams.withUnsafeMutableBytes { raw in
            syms.modelLoadParamsInit(raw.baseAddress)
            // Verified ABI (libtranscribe v0.5.2): offset 0x08 is uint32_t backend enum (0=auto/Metal, 1=strict CPU)
            raw.storeBytes(of: backend.rawValue, toByteOffset: 8, as: UInt32.self)
        }

        var mPtr: UnsafeMutableRawPointer?
        let loadStatus = modelPath.withCString { cPath in
            loadParams.withUnsafeBytes { pBuf in
                syms.modelLoadFile(cPath, pBuf.baseAddress, &mPtr)
            }
        }
        guard loadStatus == 0, let validModel = mPtr else {
            throw NSError(domain: "QwenASREngine", code: Int(loadStatus), userInfo: [
                NSLocalizedDescriptionKey: "加载 Qwen3-ASR GGUF 失败（状态码 \(loadStatus)）"
            ])
        }
        self.modelPtr = validModel

        var sessParams = [UInt8](repeating: 0, count: 128)
        sessParams.withUnsafeMutableBytes { syms.sessionParamsInit($0.baseAddress) }

        var sPtr: UnsafeMutableRawPointer?
        let sessStatus = sessParams.withUnsafeBytes { pBuf in
            syms.sessionInit(validModel, pBuf.baseAddress, &sPtr)
        }
        guard sessStatus == 0, let validSession = sPtr else {
            syms.modelFree(validModel)
            self.modelPtr = nil
            throw NSError(domain: "QwenASREngine", code: Int(sessStatus), userInfo: [
                NSLocalizedDescriptionKey: "创建 Qwen3-ASR 推理会话失败（状态码 \(sessStatus)）"
            ])
        }
        self.sessionPtr = validSession

        var rParams = [UInt8](repeating: 0, count: 128)
        rParams.withUnsafeMutableBytes { syms.runParamsInit($0.baseAddress) }
        self.runParamsBuf = rParams

        // Initialize Silero VAD v6.2 strictly on CPU (1.2 MiB, ~0.14ms/frame, 0% GPU)
        var vadReady = false
        if FileManager.default.fileExists(atPath: vadModelPath),
           let vadSessParamsInit = syms.vadSessionParamsInit,
           let vadSessInit = syms.vadSessionInit,
           let vadParamsInit = syms.vadParamsInit,
           let vadResInit = syms.vadResultInit,
           syms.vadStreamFeed != nil,
           syms.vadGetResult != nil,
           syms.vadProbs != nil {
            var vadLoadParams = [UInt8](repeating: 0, count: 128)
            vadLoadParams.withUnsafeMutableBytes { raw in
                syms.modelLoadParamsInit(raw.baseAddress)
                raw.storeBytes(of: ComputeBackend.cpuStrict.rawValue, toByteOffset: 8, as: UInt32.self)
            }
            var vmPtr: UnsafeMutableRawPointer?
            let vmStatus = vadModelPath.withCString { cPath in
                vadLoadParams.withUnsafeBytes { pBuf in
                    syms.modelLoadFile(cPath, pBuf.baseAddress, &vmPtr)
                }
            }
            if vmStatus == 0, let validVM = vmPtr {
                var vsParams = [UInt8](repeating: 0, count: 128)
                vsParams.withUnsafeMutableBytes { vadSessParamsInit($0.baseAddress) }
                var vsPtr: UnsafeMutableRawPointer?
                let vsStatus = vsParams.withUnsafeBytes { pBuf in
                    vadSessInit(validVM, pBuf.baseAddress, &vsPtr)
                }
                if vsStatus == 0, let validVS = vsPtr {
                    self.vadModelPtr = validVM
                    self.vadSessionPtr = validVS
                    var vp = [UInt8](repeating: 0, count: 128)
                    vp.withUnsafeMutableBytes { vadParamsInit($0.baseAddress) }
                    self.vadParamsBuf = vp
                    var vr = [UInt8](repeating: 0, count: 64)
                    vr.withUnsafeMutableBytes { vadResInit($0.baseAddress) }
                    self.vadResultBuf = vr
                    vadReady = true
                } else {
                    syms.modelFree(validVM)
                }
            }
        }
        self.usingSileroVAD = vadReady

        guard let fmt16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else {
            fatalError("Failed to create 16kHz AVAudioFormat")
        }
        self.fallbackConverter = AudioBufferConverter(targetFormat: fmt16k)
    }

    deinit {
        stop()
    }

    func stop() {
        bufferLock.withLock {
            isStopped = true
            utterancePCM.removeAll()
            preRollRing.removeAll()
            pendingInference = nil
            isSpeaking = false
            if let vs = vadSessionPtr {
                symbols.vadSessionFree?(vs)
                vadSessionPtr = nil
            }
            if let vm = vadModelPtr {
                symbols.modelFree(vm)
                vadModelPtr = nil
            }
        }
        inferenceQueue.sync {
            if let s = sessionPtr {
                symbols.sessionFree(s)
                sessionPtr = nil
            }
            if let m = modelPtr {
                symbols.modelFree(m)
                modelPtr = nil
            }
        }
    }

    /// Ultra-fast 48kHz -> 16kHz exact 3:1 decimation (zero AVAudioConverter state lag), with fallback for other sample rates.
    private func extract16kMono(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return [] }

        if buffer.format.sampleRate == 48000, let chData = buffer.floatChannelData {
            let ptr = chData[0]
            let outCount = frames / 3
            guard outCount > 0 else { return [] }
            var out = [Float](repeating: 0, count: outCount)
            for i in 0..<outCount {
                let base = i * 3
                out[i] = (ptr[base] + ptr[base + 1] + ptr[base + 2]) * 0.33333334
            }
            return out
        }

        if buffer.format.sampleRate == 16000, let chData = buffer.floatChannelData {
            return Array(UnsafeBufferPointer(start: chData[0], count: frames))
        }

        guard let converted = fallbackConverter.convert(buffer),
              let ptr = converted.floatChannelData?[0],
              converted.frameLength > 0 else {
            return []
        }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(converted.frameLength)))
    }

    private static func rmsDB(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -100.0 }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        let rms = sqrtf(sumSq / Float(samples.count))
        return rms > 1e-6 ? 20.0 * log10f(rms) : -100.0
    }

    /// Evaluates Silero VAD speech probability for the new 16kHz samples (must be called under `bufferLock`).
    private func evaluateSileroVADLocked(_ samples: [Float]) -> Float? {
        guard let vs = vadSessionPtr,
              let feed = symbols.vadStreamFeed,
              let getRes = symbols.vadGetResult,
              let getProbs = symbols.vadProbs else {
            return nil
        }

        let rc: Int32 = samples.withUnsafeBufferPointer { pcmBuf in
            vadParamsBuf.withUnsafeBytes { pBuf in
                feed(vs, pcmBuf.baseAddress, Int32(samples.count), UnsafeMutableRawPointer(mutating: pBuf.baseAddress))
            }
        }
        guard rc == 0 else { return nil }

        let resRC: Int32 = vadResultBuf.withUnsafeMutableBytes { rBuf in
            getRes(vs, rBuf.baseAddress)
        }
        guard resRC == 0 else { return nil }

        // Verified ABI: offset 0x08 is Int32 n_probs
        let nProbs: Int = vadResultBuf.withUnsafeBytes { raw in
            Int(raw.load(fromByteOffset: 8, as: Int32.self))
        }
        guard nProbs > 0, let probsPtr = getProbs(vs) else { return 0.0 }

        let startIdx = min(lastVADProbCount, nProbs)
        var maxProb: Float = 0.0
        if startIdx < nProbs {
            for i in startIdx..<nProbs {
                let p = probsPtr[i]
                if p > maxProb { maxProb = p }
            }
        } else {
            maxProb = probsPtr[nProbs - 1]
        }
        lastVADProbCount = nProbs

        // Periodically reset VAD internal probs buffer during silence to keep memory O(1)
        if !isSpeaking && nProbs > 500 {
            symbols.vadStreamReset?(vs)
            lastVADProbCount = 0
        }
        return maxProb
    }

    /// Feed raw audio from Core Audio Process Tap, ScreenCaptureKit, or AVAudioEngine.
    func ingest(buffer: AVAudioPCMBuffer) {
        let samples = extract16kMono(buffer)
        guard !samples.isEmpty else { return }

        let now = CFAbsoluteTimeGetCurrent()
        var shouldStartWorker = false

        bufferLock.lock()
        if isStopped {
            bufferLock.unlock()
            return
        }

        let speechDetectedStart: Bool
        let speechDetectedContinue: Bool

        if let vadProb = evaluateSileroVADLocked(samples) {
            // Neural Silero VAD: ignores music, SFX, and ambient noise
            speechDetectedStart = vadProb >= vadStartThreshold
            speechDetectedContinue = vadProb >= vadContinueThreshold
        } else {
            // Fallback adaptive RMS energy gate
            let db = Self.rmsDB(samples)
            if db < noiseFloorDB {
                noiseFloorDB = noiseFloorDB * 0.85 + db * 0.15
            } else if !isSpeaking && db < -34.0 {
                noiseFloorDB = noiseFloorDB * 0.985 + db * 0.015
            }
            let clampedFloor = min(max(noiseFloorDB, -62.0), -36.0)
            speechDetectedStart = db >= max(-42.0, clampedFloor + 8.0)
            speechDetectedContinue = db >= max(-46.0, clampedFloor + 5.0)
        }

        var reusedFinalResult: (text: String, lang: AppLanguage?)?

        if !isSpeaking {
            if speechDetectedStart {
                isSpeaking = true
                lastSpeechTime = now
                lastPartialDispatchTime = now - partialIntervalSec
                lastInferredSampleCount = 0
                lastPartialResult = nil
                utterancePCM = preRollRing
                utterancePCM.append(contentsOf: samples)
                lastSpeechSampleCount = utterancePCM.count
                preRollRing.removeAll(keepingCapacity: true)
            } else {
                preRollRing.append(contentsOf: samples)
                if preRollRing.count > preRollMaxSamples {
                    preRollRing.removeFirst(preRollRing.count - preRollMaxSamples)
                }
            }
        } else {
            utterancePCM.append(contentsOf: samples)
            if speechDetectedContinue {
                lastSpeechTime = now
                lastSpeechSampleCount = utterancePCM.count
            }

            let silenceDuration = now - lastSpeechTime
            let hasTerminalPunct = lastPartialResult.map { Self.endsWithSentenceBoundary($0.text) } ?? false
            let effectiveSilenceFinalize = hasTerminalPunct ? sentenceEndSilenceSec : silenceFinalizeSec
            if silenceDuration >= effectiveSilenceFinalize {
                if utterancePCM.count >= minPartialSamples {
                    // If no meaningful new speech arrived after the last partial inference (only trailing silence),
                    // promote the cached partial result directly to final with ZERO extra GPU compute!
                    let newSpeechSinceLastInfer = lastSpeechSampleCount - lastInferredSampleCount
                    if !isInferring, newSpeechSinceLastInfer <= 1920, let cached = lastPartialResult {
                        reusedFinalResult = cached
                    } else {
                        // Trim trailing silence to avoid decoding dead air
                        let usefulLen = min(utterancePCM.count, max(minPartialSamples, lastSpeechSampleCount + 1600))
                        let trimmedChunk = Array(utterancePCM.prefix(usefulLen))
                        pendingInference = (trimmedChunk, true)
                        shouldStartWorker = !isInferring
                        if shouldStartWorker { isInferring = true }
                    }
                }
                utterancePCM.removeAll(keepingCapacity: true)
                lastInferredSampleCount = 0
                lastSpeechSampleCount = 0
                lastPartialResult = nil
                isSpeaking = false
                if let vs = vadSessionPtr, lastVADProbCount > 250 {
                    symbols.vadStreamReset?(vs)
                    lastVADProbCount = 0
                }
            } else if let cached = lastPartialResult,
                      ((utterancePCM.count >= softSentenceCutSamples && Self.endsWithSentenceBoundary(cached.text)) ||
                       (utterancePCM.count >= softClauseCutSamples && Self.endsWithClauseBoundary(cached.text))) {
                // Natural punctuation/clause boundary cut: gives Apple Translation complete sentences instead of chopped shards.
                let newSpeechSinceLastInfer = lastSpeechSampleCount - lastInferredSampleCount
                if !isInferring, newSpeechSinceLastInfer <= 1920 {
                    reusedFinalResult = cached
                } else {
                    pendingInference = (utterancePCM, true)
                    shouldStartWorker = !isInferring
                    if shouldStartWorker { isInferring = true }
                }
                let tail = Array(utterancePCM.suffix(rollOverlapSamples))
                utterancePCM = tail
                lastInferredSampleCount = 0
                lastSpeechSampleCount = tail.count
                lastPartialResult = nil
                lastSpeechTime = now
                lastPartialDispatchTime = now
            } else if utterancePCM.count >= maxUtteranceSamples {
                // Hard ceiling rolling cut during very long uninterrupted speech
                pendingInference = (utterancePCM, true)
                shouldStartWorker = !isInferring
                if shouldStartWorker { isInferring = true }
                let tail = Array(utterancePCM.suffix(rollOverlapSamples))
                utterancePCM = tail
                lastInferredSampleCount = 0
                lastSpeechSampleCount = tail.count
                lastPartialResult = nil
                lastSpeechTime = now
                lastPartialDispatchTime = now
            } else if !isInferring,
                      utterancePCM.count >= minPartialSamples,
                      (lastSpeechSampleCount - lastInferredSampleCount) >= minNewSamplesForPartial,
                      (now - lastPartialDispatchTime) >= partialIntervalSec {
                lastPartialDispatchTime = now
                lastInferredSampleCount = utterancePCM.count
                pendingInference = (utterancePCM, false)
                isInferring = true
                shouldStartWorker = true
            }
        }
        bufferLock.unlock()

        if let reused = reusedFinalResult {
            onResult?(reused.text, reused.lang, true, 0.0)
        } else if shouldStartWorker {
            drainInferenceQueue()
        }
    }

    private func drainInferenceQueue() {
        inferenceQueue.async { [weak self] in
            guard let self else { return }
            while true {
                let job: (samples: [Float], isFinal: Bool)? = self.bufferLock.withLock {
                    if self.isStopped {
                        self.pendingInference = nil
                        self.isInferring = false
                        return nil
                    }
                    if let next = self.pendingInference {
                        self.pendingInference = nil
                        return next
                    }
                    self.isInferring = false
                    return nil
                }
                guard let job else { break }
                guard let session = self.sessionPtr else { continue }

                let t0 = CFAbsoluteTimeGetCurrent()
                let status: Int32 = job.samples.withUnsafeBufferPointer { pcmBuf in
                    self.runParamsBuf.withUnsafeBytes { paramsBuf in
                        self.symbols.run(session, pcmBuf.baseAddress, Int32(job.samples.count), paramsBuf.baseAddress)
                    }
                }
                let latencyMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                guard status == 0 else { continue }

                let rawText = self.symbols.fullText(session).map { String(cString: $0) } ?? ""
                let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }

                let rawLang = self.symbols.detectedLanguage(session).map { String(cString: $0) } ?? ""
                var detected = AppLanguage.fromDetectedCode(rawLang)
                if detected == nil {
                    detected = Self.inferLanguageFromText(cleaned)
                }

                if !job.isFinal {
                    self.bufferLock.withLock {
                        if self.isSpeaking {
                            self.lastPartialResult = (cleaned, detected)
                        }
                    }
                }

                self.onResult?(cleaned, detected, job.isFinal, latencyMs)
            }
        }
    }

    private static func endsWithSentenceBoundary(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        // Ignore premature periods on 1-2 word fragments (e.g. "So.", "所以。", "Yeah.") so they don't trigger early cuts.
        let isCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
        let minCompleteLen = isCJK ? 7 : 20
        if trimmed.count < minCompleteLen { return false }

        if "?!。？！".contains(last) { return true }
        guard last == "." else { return false }
        let lower = trimmed.lowercased()
        let abbrevs = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "u.s.", "u.k.", "vs.", "etc.", "e.g.", "i.e."]
        for abbr in abbrevs where lower.hasSuffix(abbr) {
            return false
        }
        return true
    }

    private static func endsWithClauseBoundary(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        return ",;:，；：".contains(last)
    }

    private static func inferLanguageFromText(_ text: String) -> AppLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = AppLanguage.allCases.map { $0.nlLanguage } + [.traditionalChinese]
        recognizer.processString(text)
        if let dom = recognizer.dominantLanguage {
            if dom == .traditionalChinese || dom == .simplifiedChinese { return .zh }
            if let mapped = AppLanguage.allCases.first(where: { $0.nlLanguage == dom }) {
                return mapped
            }
        }
        var hangul = 0, kana = 0, han = 0, latin = 0
        for s in text.unicodeScalars {
            let v = s.value
            if (0xAC00...0xD7AF).contains(v) || (0x3130...0x318F).contains(v) { hangul += 1 }
            else if (0x3040...0x30FF).contains(v) { kana += 1 }
            else if (0x4E00...0x9FFF).contains(v) { han += 1 }
            else if (0x0041...0x007A).contains(v) || (0x00C0...0x024F).contains(v) { latin += 1 }
        }
        if hangul > 0 { return .ko }
        if kana > 0 { return .ja }
        if han > 0 && han >= latin { return .zh }
        if latin > 0 { return .en }
        return nil
    }
}
