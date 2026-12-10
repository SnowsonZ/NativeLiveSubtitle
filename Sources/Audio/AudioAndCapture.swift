import AppKit
import AVFoundation
import CoreAudio
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Speech

// MARK: - Audio Buffer Converter

final class AudioBufferConverter: @unchecked Sendable {
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    let targetFormat: AVAudioFormat

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == targetFormat { return buffer }

        if converter == nil || sourceFormat != buffer.format {
            sourceFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else { return nil }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }

        var error: NSError?
        var consumed = false
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        if error != nil || outBuffer.frameLength == 0 { return nil }
        return outBuffer
    }
}

// MARK: - RMS Energy-Aware Silence Gate

final class SilenceSleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var _enabled: Bool = true
    private var _isSleeping: Bool = false
    private var lastNonSilentTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var lastActivityCallbackTime: CFAbsoluteTime = 0

    /// Enter sleep after 10 seconds of silence below -48 dBFS; wake immediately above -44 dBFS.
    private let sleepThresholdDB: Float = -48.0
    private let wakeThresholdDB: Float = -44.0
    private let sleepDelaySeconds: CFAbsoluteTime = 10.0

    var onSleepStateChanged: (@Sendable (Bool) -> Void)?
    var onSpeechActivity: (@Sendable () -> Void)?

    var isEnabled: Bool {
        get { lock.withLock { _enabled } }
        set {
            let wokeUp: Bool = lock.withLock {
                _enabled = newValue
                if !newValue && _isSleeping {
                    _isSleeping = false
                    lastNonSilentTime = CFAbsoluteTimeGetCurrent()
                    return true
                }
                return false
            }
            if wokeUp {
                onSleepStateChanged?(false)
            }
        }
    }

    func reset() {
        let wasSleeping: Bool = lock.withLock {
            let prev = _isSleeping
            _isSleeping = false
            lastNonSilentTime = CFAbsoluteTimeGetCurrent()
            return prev
        }
        if wasSleeping {
            onSleepStateChanged?(false)
        }
    }

    /// Returns true if the audio buffer should be forwarded to downstream engines.
    func shouldForward(buffer: AVAudioPCMBuffer) -> Bool {
        let db = Self.computeRMSdBFS(buffer)
        let now = CFAbsoluteTimeGetCurrent()

        var stateChangedTo: Bool?
        var notifyActivity = false
        var shouldSend = true

        lock.lock()
        if db >= wakeThresholdDB || (!_isSleeping && db >= sleepThresholdDB) {
            lastNonSilentTime = now
            if _isSleeping {
                _isSleeping = false
                stateChangedTo = false
            }
            if now - lastActivityCallbackTime > 0.35 {
                lastActivityCallbackTime = now
                notifyActivity = true
            }
            shouldSend = true
        } else if _enabled {
            if !_isSleeping && (now - lastNonSilentTime) >= sleepDelaySeconds {
                _isSleeping = true
                stateChangedTo = true
            }
            shouldSend = !_isSleeping
        } else {
            shouldSend = true
        }
        lock.unlock()

        if let newState = stateChangedTo {
            onSleepStateChanged?(newState)
        }
        if notifyActivity {
            onSpeechActivity?()
        }
        return shouldSend
    }

    static func computeRMSdBFS(_ buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return -100.0 }

        var sumSquares: Float = 0.0
        if let floatData = buffer.floatChannelData {
            let ptr = floatData[0]
            let strideStep = max(1, frameCount / 256)
            var count = 0
            var i = 0
            while i < frameCount {
                let s = ptr[i]
                sumSquares += s * s
                count += 1
                i += strideStep
            }
            guard count > 0 else { return -100.0 }
            let rms = sqrtf(sumSquares / Float(count))
            return rms > 1e-6 ? 20.0 * log10f(rms) : -100.0
        } else if let int16Data = buffer.int16ChannelData {
            let ptr = int16Data[0]
            let strideStep = max(1, frameCount / 256)
            var count = 0
            var i = 0
            while i < frameCount {
                let s = Float(ptr[i]) / 32768.0
                sumSquares += s * s
                count += 1
                i += strideStep
            }
            guard count > 0 else { return -100.0 }
            let rms = sqrtf(sumSquares / Float(count))
            return rms > 1e-6 ? 20.0 * log10f(rms) : -100.0
        }
        return -40.0
    }
}

// MARK: - Multi-Locale Audio Broadcaster

final class AudioBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(continuation: AsyncStream<AnalyzerInput>.Continuation, converter: AudioBufferConverter)] = []

    func register(targetFormat: AVAudioFormat) -> AsyncStream<AnalyzerInput> {
        let converter = AudioBufferConverter(targetFormat: targetFormat)
        var cont: AsyncStream<AnalyzerInput>.Continuation!
        let stream = AsyncStream<AnalyzerInput>(bufferingPolicy: .bufferingNewest(32)) { continuation in
            cont = continuation
        }
        lock.withLock {
            entries.append((cont, converter))
        }
        return stream
    }

    func yield(_ buffer: AVAudioPCMBuffer) {
        let snapshot = lock.withLock { entries }
        for entry in snapshot {
            if let converted = entry.converter.convert(buffer) {
                entry.continuation.yield(AnalyzerInput(buffer: converted))
            }
        }
    }

    func finishAll() {
        let snapshot = lock.withLock {
            let current = entries
            entries.removeAll()
            return current
        }
        for entry in snapshot {
            entry.continuation.finish()
        }
    }
}

// MARK: - Core Audio Process Taps (Pure System/App Audio — No Screen Recording & No Purple Indicator)

final class CoreAudioTapCapture: @unchecked Sendable {
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private let tapQueue = DispatchQueue(label: "com.livesubtitle.coreaudiotap", qos: .userInteractive)
    private var isStopped = false
    private let stopLock = NSLock()

    func start(
        targetBundleID: String?,
        broadcaster: AudioBroadcaster?,
        onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?,
        silenceGate: SilenceSleepGate
    ) throws {
        let desc: CATapDescription
        if let bid = targetBundleID, !bid.isEmpty {
            let pids = NSRunningApplication.runningApplications(withBundleIdentifier: bid).map { $0.processIdentifier }
            let procObjIDs = pids.compactMap { Self.translatePIDToAudioObjectID($0) }
            desc = CATapDescription(monoMixdownOfProcesses: procObjIDs)
            desc.bundleIDs = [bid]
            desc.isProcessRestoreEnabled = true
        } else {
            let selfObjIDs = Self.translatePIDToAudioObjectID(getpid()).map { [$0] } ?? []
            desc = CATapDescription(monoGlobalTapButExcludeProcesses: selfObjIDs)
        }
        desc.name = "LiveSubtitleTap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(desc, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw NSError(domain: "CoreAudioTapCapture", code: Int(tapStatus), userInfo: [
                NSLocalizedDescriptionKey: "创建纯系统音频 Tap 失败（OSStatus \(tapStatus)）"
            ])
        }
        self.tapID = createdTapID

        // Query tap UID & stream format
        let tapUID = Self.readTapUID(tapID: createdTapID) ?? desc.uuid.uuidString
        var tapASBD = try Self.readTapFormat(tapID: createdTapID)
        guard let tapFormat = AVAudioFormat(streamDescription: &tapASBD) else {
            stop()
            throw NSError(domain: "CoreAudioTapCapture", code: -101, userInfo: [
                NSLocalizedDescriptionKey: "无法解析系统音频 Tap 格式"
            ])
        }

        // Create private aggregate device wrapping the tap
        let aggUID = "com.local.LiveSubtitle.tap.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "LiveSubtitle Audio Tap",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            stop()
            throw NSError(domain: "CoreAudioTapCapture", code: Int(aggStatus), userInfo: [
                NSLocalizedDescriptionKey: "创建音频聚合设备失败（OSStatus \(aggStatus)）"
            ])
        }
        self.aggregateDeviceID = createdAggID

        let bytesPerFrame = max(1, Int(tapASBD.mBytesPerFrame))
        let channels = max(1, Int(tapASBD.mChannelsPerFrame))
        let isInterleaved = (tapASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0

        var procID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, createdAggID, tapQueue) { _, inInputData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let firstBuf = abl.first, let mData = firstBuf.mData, firstBuf.mDataByteSize > 0 else { return }

            let frameCount: AVAudioFrameCount
            if isInterleaved {
                frameCount = AVAudioFrameCount(Int(firstBuf.mDataByteSize) / bytesPerFrame)
            } else {
                frameCount = AVAudioFrameCount(Int(firstBuf.mDataByteSize) / MemoryLayout<Float>.size)
            }
            guard frameCount > 0,
                  let pcmBuffer = AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: frameCount) else {
                return
            }
            pcmBuffer.frameLength = frameCount

            if let dst = pcmBuffer.floatChannelData {
                if isInterleaved && channels > 1 {
                    let src = mData.assumingMemoryBound(to: Float.self)
                    let count = Int(frameCount)
                    let outPtr = dst[0]
                    for i in 0..<count {
                        var sum: Float = 0
                        for ch in 0..<channels { sum += src[i * channels + ch] }
                        outPtr[i] = sum / Float(channels)
                    }
                } else {
                    memcpy(dst[0], mData, Int(frameCount) * MemoryLayout<Float>.size)
                }
            }

            if silenceGate.shouldForward(buffer: pcmBuffer) {
                if let direct = onAudioBuffer {
                    direct(pcmBuffer)
                } else {
                    broadcaster?.yield(pcmBuffer)
                }
            }
        }

        guard ioStatus == noErr, let validProcID = procID else {
            stop()
            throw NSError(domain: "CoreAudioTapCapture", code: Int(ioStatus), userInfo: [
                NSLocalizedDescriptionKey: "注册音频 Tap 回调失败（OSStatus \(ioStatus)）"
            ])
        }
        self.ioProcID = validProcID

        let startStatus = AudioDeviceStart(createdAggID, validProcID)
        guard startStatus == noErr else {
            stop()
            throw NSError(domain: "CoreAudioTapCapture", code: Int(startStatus), userInfo: [
                NSLocalizedDescriptionKey: "启动系统音频 Tap 失败（OSStatus \(startStatus)）"
            ])
        }
    }

    func stop() {
        stopLock.lock()
        if isStopped {
            stopLock.unlock()
            return
        }
        isStopped = true
        let aggID = aggregateDeviceID
        let procID = ioProcID
        let tID = tapID
        aggregateDeviceID = kAudioObjectUnknown
        ioProcID = nil
        tapID = kAudioObjectUnknown
        stopLock.unlock()

        if aggID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(aggID, procID)
            AudioDeviceDestroyIOProcID(aggID, procID)
        }
        if aggID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggID)
        }
        if tID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tID)
        }
    }

    deinit {
        stop()
    }

    private static func translatePIDToAudioObjectID(_ pid: pid_t) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var inPID = pid
        var outObjID: AudioObjectID = kAudioObjectUnknown
        var outSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &inPID,
            &outSize,
            &outObjID
        )
        return (status == noErr && outObjID != kAudioObjectUnknown) ? outObjID : nil
    }

    private static func readTapUID(tapID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &cfStr)
        guard status == noErr, let str = cfStr?.takeRetainedValue() else { return nil }
        return str as String
    }

    private static func readTapFormat(tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd)
        guard status == noErr, asbd.mSampleRate > 0 else {
            throw NSError(domain: "CoreAudioTapCapture", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "读取系统音频 Tap 格式失败（OSStatus \(status)）"
            ])
        }
        return asbd
    }
}

// MARK: - ScreenCaptureKit Audio + Low-Overhead Adaptive Luminance Delegate (Opt-In When Adaptive Contrast Enabled)

final class SystemAudioAndLumaDelegate: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let broadcaster: AudioBroadcaster?
    private let onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private let silenceGate: SilenceSleepGate
    private let onError: @Sendable (SCStream, Error) -> Void
    private let onLumaUpdate: @Sendable (Double) -> Void

    private let forwardingLock = NSLock()
    private var isForwarding = false
    private let rectLock = NSLock()
    /// Normalized rect (0...1, top-left origin) matching the subtitle panel's position on screen.
    private var _normalizedSampleRect: CGRect = CGRect(x: 0.20, y: 0.78, width: 0.60, height: 0.14)
    private var lastLumaTimestamp: CFAbsoluteTime = 0

    init(
        broadcaster: AudioBroadcaster?,
        onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil,
        silenceGate: SilenceSleepGate,
        onLumaUpdate: @escaping @Sendable (Double) -> Void,
        onError: @escaping @Sendable (SCStream, Error) -> Void
    ) {
        self.broadcaster = broadcaster
        self.onAudioBuffer = onAudioBuffer
        self.silenceGate = silenceGate
        self.onLumaUpdate = onLumaUpdate
        self.onError = onError
    }

    func setForwarding(_ enabled: Bool) {
        forwardingLock.withLock { isForwarding = enabled }
    }

    func updateNormalizedSampleRect(_ rect: CGRect) {
        let clampedX = min(max(rect.origin.x, 0.0), 0.95)
        let clampedY = min(max(rect.origin.y, 0.0), 0.95)
        let clampedW = min(max(rect.width, 0.05), 1.0 - clampedX)
        let clampedH = min(max(rect.height, 0.05), 1.0 - clampedY)
        rectLock.withLock {
            _normalizedSampleRect = CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, forwardingLock.withLock({ isForwarding }) else { return }

        switch type {
        case .audio:
            guard let pcmBuffer = Self.makePCMBuffer(from: sampleBuffer) else { return }
            forwardingLock.withLock {
                guard isForwarding, silenceGate.shouldForward(buffer: pcmBuffer) else { return }
                if let direct = onAudioBuffer {
                    direct(pcmBuffer)
                } else {
                    broadcaster?.yield(pcmBuffer)
                }
            }
        case .screen:
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastLumaTimestamp >= 0.45 else { return }
            lastLumaTimestamp = now
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let sampleRect = rectLock.withLock { _normalizedSampleRect }
            if let luma = Self.averageLuminance(pixelBuffer: pixelBuffer, normalizedRect: sampleRect) {
                onLumaUpdate(luma)
            }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError(stream, error)
    }

    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        var asbd = asbdPtr.pointee
        guard let avFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return nil }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: avFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: pcmBuffer.mutableAudioBufferList
        )
        return status == noErr ? pcmBuffer : nil
    }

    private static func averageLuminance(pixelBuffer: CVPixelBuffer, normalizedRect: CGRect) -> Double? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let x0 = max(0, min(width - 1, Int(normalizedRect.minX * CGFloat(width))))
        let x1 = max(x0 + 1, min(width, Int(normalizedRect.maxX * CGFloat(width))))
        let y0 = max(0, min(height - 1, Int(normalizedRect.minY * CGFloat(height))))
        let y1 = max(y0 + 1, min(height, Int(normalizedRect.maxY * CGFloat(height))))

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var lumaSum = 0.0
        var count = 0

        for y in y0..<y1 {
            let row = ptr + y * bytesPerRow
            for x in x0..<x1 {
                let px = row + x * 4
                let b = Double(px[0]) / 255.0
                let g = Double(px[1]) / 255.0
                let r = Double(px[2]) / 255.0
                lumaSum += 0.299 * r + 0.587 * g + 0.114 * b
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return lumaSum / Double(count)
    }
}

// MARK: - Running Apps Helper (Zero Screen-Recording Permission Needed)

enum ScreenCaptureHelper {
    @MainActor
    static func fetchCapturableApps() async -> [CapturableApp] {
        let selfBundle = Bundle.main.bundleIdentifier ?? ""
        var seen = Set<String>()
        var result: [CapturableApp] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bid = app.bundleIdentifier, !bid.isEmpty, bid != selfBundle else { continue }
            guard let name = app.localizedName, !name.isEmpty else { continue }
            guard !seen.contains(bid) else { continue }
            seen.insert(bid)
            result.append(CapturableApp(bundleID: bid, name: name, pid: app.processIdentifier))
        }

        let priorityKeywords = ["Chrome", "Safari", "Firefox", "Arc", "Edge", "IINA", "VLC", "QuickTime", "Zoom", "Teams", "Meet", "Slack", "Discord", "Spotify", "Music", "TV", "YouTube", "Netflix"]
        result.sort { a, b in
            let aPrio = priorityKeywords.contains { a.name.localizedCaseInsensitiveContains($0) }
            let bPrio = priorityKeywords.contains { b.name.localizedCaseInsensitiveContains($0) }
            if aPrio != bPrio { return aPrio }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return result
    }
}
