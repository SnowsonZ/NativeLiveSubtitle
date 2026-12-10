import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import Speech
import SwiftUI
import Translation

// MARK: - Lightweight MenuBar State (Prevents High-Frequency NSStatusItem Redraws)

@MainActor
final class MenuBarStatusModel: ObservableObject {
    @Published var isRunning: Bool = false
}

// MARK: - ViewModel

@MainActor
final class SubtitleViewModel: ObservableObject {
    static let shared = SubtitleViewModel()
    let menuBarStatus = MenuBarStatusModel()

    // MARK: Language & Audio Settings
    @Published var sourceMode: SourceLanguageMode = .auto { didSet { saveSettings(); restartIfRunning() } }
    @Published var targetLanguage: AppLanguage = .zh {
        didSet {
            saveSettings()
            refreshTranslationConfiguration()
            if isRunning && sourceMode == .auto { restartIfRunning() }
        }
    }
    @Published var asrEngine: ASREngineMode = QwenASREngine.isModelAvailable() ? .qwen3Metal : .appleNative { didSet { saveSettings(); restartIfRunning() } }
    @Published var audioSource: AudioSourceMode = .systemAudio { didSet { saveSettings(); restartIfRunning() } }
    @Published var selectedAppBundleID: String = "" { didSet { saveSettings(); if audioSource == .specificApp { restartIfRunning() } } }
    @Published var capturableApps: [CapturableApp] = []

    // MARK: Translation Engine Settings
    @Published var translationEngine: TranslationEngineMode = .appleOffline { didSet { saveSettings() } }
    @Published var llmBaseURL: String = LLMProviderPreset.llamaServerLocal.hostAndPath { didSet { saveSettings() } }
    @Published var llmModel: String = LLMProviderPreset.llamaServerLocal.defaultModel { didSet { saveSettings() } }
    @Published var llmAPIKey: String = "" { didSet { saveSettings() } }
    @Published var llmHybridFastPreview: Bool = true { didSet { saveSettings() } }
    @Published var llmTestStatus: String?
    @Published var isTestingLLM: Bool = false

    // MARK: Immersive & Invisible UX Settings (Screenshot Defaults)
    @Published var activePreset: ScenePreset? = .cinema { didSet { saveSettings() } }
    @Published var displayMode: SubtitleDisplayMode = .translated {
        didSet {
            let shouldShowSecondary = (displayMode == .bilingual)
            if showSourceText != shouldShowSecondary { showSourceText = shouldShowSecondary }
            saveSettings()
            overlayController.adjustHeightIfNeeded()
        }
    }
    @Published var showSourceText: Bool = false {
        didSet {
            if showSourceText && displayMode != .bilingual { displayMode = .bilingual }
            else if !showSourceText && displayMode == .bilingual { displayMode = .translated }
            saveSettings()
            overlayController.adjustHeightIfNeeded()
        }
    }
    @Published var clickThrough: Bool = true { didSet { saveSettings(); overlayController.updateMouseInteractivity() } }
    @Published var textHuggingBackdrop: Bool = true { didSet { saveSettings() } }
    @Published var adaptiveContrast: Bool = false { didSet { saveSettings(); restartIfRunning() } }
    @Published var avoidBottomPlayerBar: Bool = false { didSet { saveSettings() } }
    @Published var enableEnergySleep: Bool = true {
        didSet {
            saveSettings()
            silenceGate.isEnabled = enableEnergySleep
        }
    }
    @Published var silenceFadeSeconds: Double = 4.0 {
        didSet {
            saveSettings()
            if silenceFadeSeconds <= 0 { isSilenceFaded = false }
        }
    }
    @Published var minConfirmedHoldSeconds: Double = 1.0 { didSet { saveSettings() } }

    // MARK: Typography & Layout Settings (Screenshot Defaults)
    @Published var fontSize: Double = 16 { didSet { saveSettings(); overlayController.adjustHeightIfNeeded() } }
    @Published var maxSubtitleWidth: Double = 400 { didSet { saveSettings(); overlayController.adjustHeightIfNeeded() } }
    @Published var subtitleFont: SubtitleFontFamily = .system { didSet { saveSettings(); overlayController.adjustHeightIfNeeded() } }
    @Published var backgroundOpacity: Double = 0.24 { didSet { saveSettings() } }
    @Published var autoAdjustHeight: Bool = true { didSet { saveSettings(); overlayController.adjustHeightIfNeeded() } }
    @Published var dockPosition: DockPosition = .bottom {
        didSet {
            saveSettings()
            overlayController.applyDockPosition(dockPosition)
        }
    }

    // MARK: Runtime State
    @Published var isRunning: Bool = false {
        didSet {
            if menuBarStatus.isRunning != isRunning {
                menuBarStatus.isRunning = isRunning
            }
        }
    }
    @Published var isOverlayVisible: Bool = true {
        didSet { overlayController.setOverlayVisible(isOverlayVisible) }
    }
    @Published var selectedSettingsSection: SettingsSection = .appearance
    @Published var isCommandPressed: Bool = false
    @Published var isSleeping: Bool = false
    @Published var isSilenceFaded: Bool = false
    @Published var copiedFeedback: Bool = false
    @Published var adaptiveLuma: Double = 0.25
    private var lastASRLatencyMs: Double = 0

    @Published var statusText: String = "就绪（按 ⌥⌘S 开始）"
    @Published var errorMessage: String?
    @Published var detectedLanguage: AppLanguage?

    // Stabilized rendering: confirmed (100% opacity) vs volatile (72% opacity)
    @Published var confirmedSourceText: String = ""
    @Published var volatileSourceText: String = ""
    @Published var confirmedTranslatedText: String = ""
    @Published var volatileTranslatedText: String = ""

    // Permission states
    @Published var hasScreenCapturePermission: Bool = false
    @Published var micPermissionStatus: AVAuthorizationStatus = .notDetermined

    // Translation framework (Direct macOS 26+ TranslationSession(installedSource:target:) cache)
    @Published var translationConfig: TranslationSession.Configuration?
    private var translationSession: TranslationSession?
    private var directSessionCache: [String: TranslationSession] = [:]
    private var translationSourceLang: AppLanguage?
    private var isTranslatingVolatile: Bool = false
    private var queuedVolatileText: String?
    private var queuedVolatileSourceLang: AppLanguage?
    private var lastTranslatedVolatileNorm: String = ""
    private var lastVolatileTranslateDispatchTime: CFAbsoluteTime = 0
    private var volatileThrottleTask: Task<Void, Never>?
    private var confirmedHoldUntil: CFAbsoluteTime = 0
    private var confirmedClearTask: Task<Void, Never>?
    private var pendingConfirmedText: String?
    private var pendingVolatileTranslateTask: Task<Void, Never>?
    private var incompleteSentencePrefix: String = ""
    private var incompleteSentenceUpdatedAt: CFAbsoluteTime = 0

    private let llmTranslator = OpenAICompatibleTranslator()

    // Core controllers & engines
    let overlayController = OverlayWindowController()
    private let hotkeyManager = GlobalHotkeyManager()
    private let silenceGate = SilenceSleepGate()

    private var qwenEngine: QwenASREngine?
    private var coreAudioTap: CoreAudioTapCapture?
    private var broadcaster: AudioBroadcaster?
    private var scStream: SCStream?
    private var scDelegate: SystemAudioAndLumaDelegate?
    private var audioEngine: AVAudioEngine?
    private var recognizerTasks: [Task<Void, Never>] = []
    private var analyzers: [SpeechAnalyzer] = []
    private var silenceFadeTimer: Timer?
    private var lastTextActivityDate: Date = .distantPast
    private var lastOverlayNormalizedRect: CGRect = CGRect(x: 0.20, y: 0.78, width: 0.60, height: 0.14)

    // Language scoring state
    private var lastScores: [AppLanguage: Double] = [:]
    private var recentSnippets: [AppLanguage: [String]] = [:]
    private var activeSourceLang: AppLanguage?
    private var activeSwitchHoldCount: Int = 0
    private var isBootstrapped: Bool = false
    private var isLoadingSettings: Bool = false
    private var openSettingsCallback: (() -> Void)?

    // MARK: Computed Display Texts

    private var isSameLanguageAsTarget: Bool {
        guard let detected = detectedLanguage else { return false }
        return detected == targetLanguage
    }

    var confirmedPrimaryText: String {
        (displayMode == .sourceOnly || isSameLanguageAsTarget) ? confirmedSourceText : confirmedTranslatedText
    }

    var volatilePrimaryText: String {
        if displayMode == .sourceOnly || isSameLanguageAsTarget { return volatileSourceText }
        // Never flash raw source audio text while translation is in flight.
        return volatileTranslatedText
    }

    var renderedPrimaryFullText: String {
        let c = confirmedPrimaryText
        let v = volatilePrimaryText
        if c.isEmpty { return v }
        if v.isEmpty { return c }
        return "\(c) \(v)"
    }

    var renderedSecondaryFullText: String {
        let c = confirmedSourceText
        let v = volatileSourceText
        if c.isEmpty { return v }
        if v.isEmpty { return c }
        return "\(c) \(v)"
    }

    // MARK: Init & Bootstrap

    private init() {
        loadSettings()
        refreshPermissionStatus()
        silenceGate.isEnabled = enableEnergySleep
        silenceGate.onSleepStateChanged = { [weak self] sleeping in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.isSleeping = sleeping
                self.statusText = sleeping ? "静音节能休眠中（有声音自动唤醒）" : "实时监听中…"
            }
        }
        silenceGate.onSpeechActivity = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                if self.isSleeping { self.isSleeping = false }
            }
        }
    }

    func bootstrap(openSettings: @escaping () -> Void) {
        self.openSettingsCallback = openSettings
        guard !isBootstrapped else { return }
        isBootstrapped = true

        overlayController.show(viewModel: self, openSettings: openSettings)
        overlayController.setOverlayVisible(isOverlayVisible)
        startSilenceFadeTimer()

        hotkeyManager.register { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleRunning:
                self.toggleRunning()
            case .toggleVisibility:
                self.isOverlayVisible.toggle()
            case .toggleBilingual:
                self.cycleDisplayMode()
            case .toggleClickThrough:
                self.clickThrough.toggle()
            case .cycleDockPosition:
                self.cycleDockPosition()
            }
        }

        Task {
            await refreshCapturableApps()
        }
    }

    // MARK: Persistence

    private enum Keys {
        static let schemaVersion = "NLS2.schemaVersion"
        static let sourceMode = "NLS2.sourceMode"
        static let targetLanguage = "NLS2.targetLanguage"
        static let asrEngine = "NLS2.asrEngine"
        static let audioSource = "NLS2.audioSource"
        static let selectedAppBundleID = "NLS2.selectedAppBundleID"
        static let translationEngine = "NLS2.translationEngine"
        static let llmBaseURL = "NLS2.llmBaseURL"
        static let llmModel = "NLS2.llmModel"
        static let llmAPIKey = "NLS2.llmAPIKey"
        static let llmHybridFastPreview = "NLS2.llmHybridFastPreview"
        static let activePreset = "NLS2.activePreset"
        static let displayMode = "NLS2.displayMode"
        static let showSourceText = "NLS2.showSourceText"
        static let clickThrough = "NLS2.clickThrough"
        static let textHuggingBackdrop = "NLS2.textHuggingBackdrop"
        static let adaptiveContrast = "NLS2.adaptiveContrast"
        static let avoidBottomPlayerBar = "NLS2.avoidBottomPlayerBar"
        static let enableEnergySleep = "NLS2.enableEnergySleep"
        static let silenceFadeSeconds = "NLS2.silenceFadeSeconds"
        static let minConfirmedHoldSeconds = "NLS2.minConfirmedHoldSeconds"
        static let fontSize = "NLS2.fontSize"
        static let maxSubtitleWidth = "NLS2.maxSubtitleWidth"
        static let subtitleFont = "NLS2.subtitleFont"
        static let backgroundOpacity = "NLS2.backgroundOpacity"
        static let autoAdjustHeight = "NLS2.autoAdjustHeight"
        static let dockPosition = "NLS2.dockPosition"
    }

    private func loadSettings() {
        isLoadingSettings = true
        let d = UserDefaults.standard
        let savedSchema = d.integer(forKey: Keys.schemaVersion)

        if let sm = d.string(forKey: Keys.sourceMode) {
            if sm == "auto" { sourceMode = .auto }
            else if let lang = AppLanguage(rawValue: sm) { sourceMode = .fixed(lang) }
        }
        if let tl = d.string(forKey: Keys.targetLanguage), let lang = AppLanguage(rawValue: tl) {
            targetLanguage = lang
        }
        if let asrc = d.string(forKey: Keys.audioSource), let mode = AudioSourceMode(rawValue: asrc) {
            audioSource = mode
        }
        if let bid = d.string(forKey: Keys.selectedAppBundleID) {
            selectedAppBundleID = bid
        }
        if let te = d.string(forKey: Keys.translationEngine), let mode = TranslationEngineMode(rawValue: te) {
            translationEngine = mode
        }
        if let u = d.string(forKey: Keys.llmBaseURL), !u.isEmpty { llmBaseURL = u }
        if let m = d.string(forKey: Keys.llmModel), !m.isEmpty { llmModel = m }
        if let k = d.string(forKey: Keys.llmAPIKey) { llmAPIKey = k }
        if d.object(forKey: Keys.llmHybridFastPreview) != nil { llmHybridFastPreview = d.bool(forKey: Keys.llmHybridFastPreview) }

        if savedSchema >= 230 {
            if savedSchema >= 240, let eng = d.string(forKey: Keys.asrEngine), let mode = ASREngineMode(rawValue: eng) {
                let needsQwen = (mode == .qwen3CPU || mode == .qwen3Metal)
                asrEngine = (needsQwen && !QwenASREngine.isModelAvailable()) ? .appleNative : mode
            } else {
                // v2.4 upgrade: switch default ASR to ultra-low-latency VAD-gated Metal while preserving user appearance settings
                asrEngine = QwenASREngine.isModelAvailable() ? .qwen3Metal : .appleNative
            }
            if let pr = d.string(forKey: Keys.activePreset) {
                activePreset = ScenePreset(rawValue: pr)
            }
            if let dm = d.string(forKey: Keys.displayMode), let mode = SubtitleDisplayMode(rawValue: dm) {
                displayMode = mode
                showSourceText = (mode == .bilingual)
            } else if d.object(forKey: Keys.showSourceText) != nil {
                let b = d.bool(forKey: Keys.showSourceText)
                showSourceText = b
                displayMode = b ? .bilingual : .translated
            }
            if d.object(forKey: Keys.clickThrough) != nil { clickThrough = d.bool(forKey: Keys.clickThrough) }
            if d.object(forKey: Keys.textHuggingBackdrop) != nil { textHuggingBackdrop = d.bool(forKey: Keys.textHuggingBackdrop) }
            if d.object(forKey: Keys.adaptiveContrast) != nil { adaptiveContrast = d.bool(forKey: Keys.adaptiveContrast) }
            if savedSchema >= 241, d.object(forKey: Keys.avoidBottomPlayerBar) != nil {
                avoidBottomPlayerBar = d.bool(forKey: Keys.avoidBottomPlayerBar)
            } else {
                avoidBottomPlayerBar = false
            }
            if d.object(forKey: Keys.enableEnergySleep) != nil { enableEnergySleep = d.bool(forKey: Keys.enableEnergySleep) }
            if d.object(forKey: Keys.silenceFadeSeconds) != nil { silenceFadeSeconds = d.double(forKey: Keys.silenceFadeSeconds) }
            if d.object(forKey: Keys.minConfirmedHoldSeconds) != nil { minConfirmedHoldSeconds = max(0, min(4.0, d.double(forKey: Keys.minConfirmedHoldSeconds))) }
            if d.object(forKey: Keys.fontSize) != nil { fontSize = max(14, min(52, d.double(forKey: Keys.fontSize))) }
            if d.object(forKey: Keys.maxSubtitleWidth) != nil { maxSubtitleWidth = max(320, min(960, d.double(forKey: Keys.maxSubtitleWidth))) }
            if let sf = d.string(forKey: Keys.subtitleFont), let f = SubtitleFontFamily(rawValue: sf) { subtitleFont = f }
            if d.object(forKey: Keys.backgroundOpacity) != nil { backgroundOpacity = max(0, min(0.85, d.double(forKey: Keys.backgroundOpacity))) }
            if d.object(forKey: Keys.autoAdjustHeight) != nil { autoAdjustHeight = d.bool(forKey: Keys.autoAdjustHeight) }
            if let dp = d.string(forKey: Keys.dockPosition), let dock = DockPosition(rawValue: dp) { dockPosition = dock }
            isLoadingSettings = false
            if savedSchema < 241 { saveSettings() }
        } else {
            // Fresh install migration to v2.4.1 defaults & VAD-gated Metal Qwen3-ASR engine
            asrEngine = QwenASREngine.isModelAvailable() ? .qwen3Metal : .appleNative
            subtitleFont = .system
            fontSize = 16
            maxSubtitleWidth = 400
            backgroundOpacity = 0.24
            textHuggingBackdrop = true
            adaptiveContrast = false
            autoAdjustHeight = true
            dockPosition = .bottom
            clickThrough = true
            avoidBottomPlayerBar = false
            minConfirmedHoldSeconds = 1.0
            silenceFadeSeconds = 4.0
            isLoadingSettings = false
            saveSettings()
        }
    }

    private func saveSettings() {
        guard !isLoadingSettings else { return }
        let d = UserDefaults.standard
        d.set(241, forKey: Keys.schemaVersion)
        d.set(sourceMode.id, forKey: Keys.sourceMode)
        d.set(targetLanguage.rawValue, forKey: Keys.targetLanguage)
        d.set(asrEngine.rawValue, forKey: Keys.asrEngine)
        d.set(audioSource.rawValue, forKey: Keys.audioSource)
        d.set(selectedAppBundleID, forKey: Keys.selectedAppBundleID)
        d.set(translationEngine.rawValue, forKey: Keys.translationEngine)
        d.set(llmBaseURL, forKey: Keys.llmBaseURL)
        d.set(llmModel, forKey: Keys.llmModel)
        d.set(llmAPIKey, forKey: Keys.llmAPIKey)
        d.set(llmHybridFastPreview, forKey: Keys.llmHybridFastPreview)
        d.set(activePreset?.rawValue ?? "", forKey: Keys.activePreset)
        d.set(displayMode.rawValue, forKey: Keys.displayMode)
        d.set(showSourceText, forKey: Keys.showSourceText)
        d.set(clickThrough, forKey: Keys.clickThrough)
        d.set(textHuggingBackdrop, forKey: Keys.textHuggingBackdrop)
        d.set(adaptiveContrast, forKey: Keys.adaptiveContrast)
        d.set(avoidBottomPlayerBar, forKey: Keys.avoidBottomPlayerBar)
        d.set(enableEnergySleep, forKey: Keys.enableEnergySleep)
        d.set(silenceFadeSeconds, forKey: Keys.silenceFadeSeconds)
        d.set(minConfirmedHoldSeconds, forKey: Keys.minConfirmedHoldSeconds)
        d.set(fontSize, forKey: Keys.fontSize)
        d.set(maxSubtitleWidth, forKey: Keys.maxSubtitleWidth)
        d.set(subtitleFont.rawValue, forKey: Keys.subtitleFont)
        d.set(backgroundOpacity, forKey: Keys.backgroundOpacity)
        d.set(autoAdjustHeight, forKey: Keys.autoAdjustHeight)
        d.set(dockPosition.rawValue, forKey: Keys.dockPosition)
    }

    // MARK: Scene Presets & Quick Actions

    func resetToScreenshotDefaults() {
        activePreset = .cinema
        subtitleFont = .system
        fontSize = 16
        maxSubtitleWidth = 400
        backgroundOpacity = 0.24
        textHuggingBackdrop = true
        adaptiveContrast = false
        autoAdjustHeight = true
        dockPosition = .bottom
        clickThrough = true
        avoidBottomPlayerBar = false
        minConfirmedHoldSeconds = 1.0
        silenceFadeSeconds = 4.0
        displayMode = .translated
        overlayController.adjustHeightIfNeeded()
    }

    func cycleDisplayMode() {
        displayMode = displayMode.next()
    }

    func applyLLMPreset(_ preset: LLMProviderPreset) {
        if !preset.hostAndPath.isEmpty {
            llmBaseURL = preset.hostAndPath
        }
        llmModel = preset.defaultModel
        llmTestStatus = nil
    }

    func testLLMTranslation() {
        guard !isTestingLLM else { return }
        isTestingLLM = true
        llmTestStatus = nil
        let cfg = LLMTranslationConfig(baseURL: llmBaseURL, model: llmModel, apiKey: llmAPIKey)
        let target = targetLanguage
        let sample = target == .zh ? "That was a total game changer, honestly." : "这次优化把 GPU 占用直接降到了零。"
        let src: AppLanguage = target == .zh ? .en : .zh
        Task {
            do {
                let res = try await llmTranslator.translate(text: sample, sourceLang: src, targetLang: target, config: cfg, recordHistory: false)
                self.llmTestStatus = String(format: "✅ %.0f ms · %@", res.latencyMs, res.text)
            } catch {
                self.llmTestStatus = "❌ \(error.localizedDescription)"
            }
            self.isTestingLLM = false
        }
    }

    func applyPreset(_ preset: ScenePreset) {
        activePreset = preset
        switch preset {
        case .cinema:
            displayMode = .translated
            subtitleFont = .system
            fontSize = 16
            maxSubtitleWidth = 400
            textHuggingBackdrop = true
            adaptiveContrast = false
            clickThrough = true
            backgroundOpacity = 0.24
            minConfirmedHoldSeconds = 1.0
            silenceFadeSeconds = 4.0
            avoidBottomPlayerBar = false
            autoAdjustHeight = true
            dockPosition = .bottom
        case .learning:
            displayMode = .bilingual
            textHuggingBackdrop = true
            adaptiveContrast = false
            clickThrough = true
            backgroundOpacity = 0.40
            minConfirmedHoldSeconds = 2.0
            silenceFadeSeconds = 7.0
            avoidBottomPlayerBar = false
            autoAdjustHeight = true
        case .meeting:
            displayMode = .bilingual
            textHuggingBackdrop = false
            adaptiveContrast = false
            clickThrough = true
            backgroundOpacity = 0.52
            minConfirmedHoldSeconds = 1.5
            silenceFadeSeconds = 0.0
            avoidBottomPlayerBar = false
            autoAdjustHeight = true
        }
    }

    func cycleDockPosition() {
        dockPosition = dockPosition.next()
    }

    func copyCurrentSubtitle() {
        var lines: [String] = []
        let primary = renderedPrimaryFullText.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondary = renderedSecondaryFullText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty { lines.append(primary) }
        if showSourceText && !secondary.isEmpty && secondary != primary {
            lines.append(secondary)
        }
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copiedFeedback = true
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            self.copiedFeedback = false
        }
    }

    func resetOverlayPosition() {
        overlayController.resetPosition()
    }

    func updateOverlayNormalizedRect(_ rect: CGRect) {
        lastOverlayNormalizedRect = rect
        scDelegate?.updateNormalizedSampleRect(rect)
    }

    // MARK: Permissions & Capturable Apps

    func refreshPermissionStatus() {
        hasScreenCapturePermission = CGPreflightScreenCaptureAccess()
        micPermissionStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func refreshCapturableApps() async {
        let apps = await ScreenCaptureHelper.fetchCapturableApps()
        self.capturableApps = apps
        if selectedAppBundleID.isEmpty, let first = apps.first {
            selectedAppBundleID = first.bundleID
        }
    }

    // MARK: Start / Stop Pipeline

    func toggleRunning() {
        if isRunning { stop() } else { start() }
    }

    func restartIfRunning() {
        guard isRunning else { return }
        stop()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            self.start()
        }
    }

    func start() {
        guard !isRunning else { return }
        errorMessage = nil
        isRunning = true
        isSleeping = false
        isSilenceFaded = false
        if !isOverlayVisible { isOverlayVisible = true }

        confirmedSourceText = ""
        volatileSourceText = ""
        confirmedTranslatedText = ""
        volatileTranslatedText = ""
        incompleteSentencePrefix = ""
        incompleteSentenceUpdatedAt = 0
        lastScores.removeAll()
        recentSnippets.removeAll()
        activeSourceLang = nil
        activeSwitchHoldCount = 0
        silenceGate.reset()

        statusText = "正在初始化原生语音引擎…"
        Task {
            await startPipeline()
        }
    }

    func stop() {
        isRunning = false
        isSleeping = false
        statusText = "已停止（按 ⌥⌘S 开始）"

        volatileThrottleTask?.cancel()
        volatileThrottleTask = nil
        confirmedClearTask?.cancel()
        confirmedClearTask = nil
        confirmedHoldUntil = 0
        incompleteSentencePrefix = ""
        incompleteSentenceUpdatedAt = 0
        pendingVolatileTranslateTask?.cancel()
        pendingVolatileTranslateTask = nil
        queuedVolatileText = nil
        queuedVolatileSourceLang = nil
        lastTranslatedVolatileNorm = ""
        isTranslatingVolatile = false

        if let tap = coreAudioTap {
            coreAudioTap = nil
            tap.stop()
        }

        if let qe = qwenEngine {
            qwenEngine = nil
            Task.detached(priority: .utility) { qe.stop() }
        }

        for t in recognizerTasks { t.cancel() }
        recognizerTasks.removeAll()
        broadcaster?.finishAll()
        broadcaster = nil

        let currentAnalyzers = analyzers
        analyzers.removeAll()
        Task {
            for a in currentAnalyzers {
                try? await a.finalizeAndFinishThroughEndOfInput()
            }
        }

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }

        if let stream = scStream {
            scStream = nil
            scDelegate = nil
            Task { try? await stream.stopCapture() }
        }
    }

    // MARK: Speech + ScreenCaptureKit Pipeline

    private func candidateLanguagesForCurrentMode() -> [AppLanguage] {
        switch sourceMode {
        case .fixed(let lang):
            return [lang]
        case .auto:
            let maxSlots = AssetInventory.maximumReservedLocales // 5 on macOS 27.2
            let others = AppLanguage.allCases.filter { $0 != targetLanguage }
            return Array(others.prefix(maxSlots))
        }
    }

    private func startPipeline() async {
        do {
            if (asrEngine == .qwen3CPU || asrEngine == .qwen3Metal) && QwenASREngine.isModelAvailable() {
                let backend: QwenASREngine.ComputeBackend = (asrEngine == .qwen3CPU) ? .cpuStrict : .metalAuto
                try await startQwenPipeline(backend: backend)
                return
            }
            let candidates = candidateLanguagesForCurrentMode()
            let candidateSet = Set(candidates.map { $0.speechLocale.identifier(.bcp47) })

            // Release unused reserved locales so we never hit the 5-locale limit.
            let currentlyReserved = await AssetInventory.reservedLocales
            for loc in currentlyReserved {
                if !candidateSet.contains(loc.identifier(.bcp47)) {
                    await AssetInventory.release(reservedLocale: loc)
                }
            }

            let broadcaster = AudioBroadcaster()
            self.broadcaster = broadcaster

            for lang in candidates {
                statusText = "正在准备 \(lang.shortName) 离线语音模型…"
                let transcriber = SpeechTranscriber(
                    locale: lang.speechLocale,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: [.transcriptionConfidence]
                )

                if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    statusText = "正在下载 \(lang.displayName) 语音资源…"
                    try await req.downloadAndInstall()
                }

                let analyzer = SpeechAnalyzer(modules: [transcriber])
                guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    continue
                }
                let inputStream = broadcaster.register(targetFormat: bestFormat)
                try await analyzer.start(inputSequence: inputStream)
                self.analyzers.append(analyzer)

                let task = Task { [weak self] in
                    do {
                        for try await result in transcriber.results {
                            guard let self else { break }
                            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { continue }
                            let conf = LanguageScorer.weightedConfidence(from: result.text)
                            self.handleASRResult(lang: lang, text: text, confidence: conf, isFinal: result.isFinal)
                        }
                    } catch {
                        // Normal on cancellation
                    }
                }
                self.recognizerTasks.append(task)
            }

            if case .fixed(let lang) = sourceMode {
                detectedLanguage = lang
                activeSourceLang = lang
                refreshTranslationConfiguration()
            } else {
                let likelySource: AppLanguage = (targetLanguage == .zh) ? .en : .zh
                prewarmTranslationSession(source: likelySource)
            }

            // Start audio capture
            switch audioSource {
            case .systemAudio, .specificApp:
                try await startSystemOrAppCapture(broadcaster: broadcaster)
            case .microphone:
                try await startMicrophoneCapture(broadcaster: broadcaster)
            }

            refreshPermissionStatus()
            statusText = audioSource == .specificApp ? "正在监听指定应用音频…" : "实时监听中…"
        } catch {
            errorMessage = "启动失败：\(error.localizedDescription)"
            statusText = "启动失败"
            stop()
        }
    }

    private func startQwenPipeline(backend: QwenASREngine.ComputeBackend) async throws {
        let modeLabel = (backend == .cpuStrict) ? "零 GPU (CPU/AMX)" : "极速 Metal (VAD 门控)"
        statusText = "正在加载本地 Qwen3-ASR \(modeLabel) 模型…"
        let modelPath = QwenASREngine.defaultModelPath
        let engine = try await Task.detached(priority: .userInitiated) {
            try QwenASREngine(modelPath: modelPath, backend: backend)
        }.value

        guard isRunning else {
            engine.stop()
            return
        }

        engine.onResult = { [weak self] text, detectedLang, isFinal, latencyMs in
            Task { @MainActor in
                self?.handleQwenASRResult(text: text, detectedLang: detectedLang, isFinal: isFinal, latencyMs: latencyMs)
            }
        }
        self.qwenEngine = engine
        Task { await llmTranslator.resetContext() }

        if case .fixed(let lang) = sourceMode {
            detectedLanguage = lang
            activeSourceLang = lang
            refreshTranslationConfiguration()
        } else {
            let likelySource: AppLanguage = (targetLanguage == .zh) ? .en : .zh
            prewarmTranslationSession(source: likelySource)
        }

        let directSink: @Sendable (AVAudioPCMBuffer) -> Void = { buffer in
            engine.ingest(buffer: buffer)
        }

        switch audioSource {
        case .systemAudio, .specificApp:
            try await startSystemOrAppCapture(broadcaster: nil, onAudioBuffer: directSink)
        case .microphone:
            try await startMicrophoneCapture(broadcaster: nil, onAudioBuffer: directSink)
        }

        refreshPermissionStatus()
        let vadTag = engine.usingSileroVAD ? " + Silero VAD" : ""
        statusText = "Qwen3-ASR \(modeLabel)\(vadTag) 监听中…"
    }

    private func handleQwenASRResult(text: String, detectedLang: AppLanguage?, isFinal: Bool, latencyMs: Double) {
        guard isRunning else { return }
        lastASRLatencyMs = latencyMs

        var selectedLang: AppLanguage
        switch sourceMode {
        case .fixed(let fixedLang):
            selectedLang = fixedLang
        case .auto:
            if let d = detectedLang {
                selectedLang = d
            } else {
                selectedLang = activeSourceLang ?? ((targetLanguage == .zh) ? .en : .zh)
            }
            // Script-sanity guard: prevent a brief ASR language-tag glitch from misclassifying
            // foreign text (e.g. English/Korean/Japanese) as targetLanguage and bypassing translation.
            if selectedLang == targetLanguage && !Self.scriptMatchesTarget(text: text, target: targetLanguage) {
                selectedLang = Self.fallbackForeignLanguage(for: text, excluding: targetLanguage)
            }
            if activeSourceLang != selectedLang {
                activeSourceLang = selectedLang
                detectedLanguage = selectedLang
                refreshTranslationConfiguration()
            }
        }

        lastTextActivityDate = Date()
        if isSilenceFaded { isSilenceFaded = false }
        let now = CFAbsoluteTimeGetCurrent()

        // Expire stale incomplete-sentence prefix after 2.4s of silence or once it's already long.
        if !incompleteSentencePrefix.isEmpty && ((now - incompleteSentenceUpdatedAt) > 2.4 || incompleteSentencePrefix.count > 75) {
            incompleteSentencePrefix = ""
        }

        let stitched = incompleteSentencePrefix.isEmpty ? text : Self.stitchClauses(incompleteSentencePrefix, text)
        let trimmed = trimToDisplayWindow(stitched, maxChars: 130)

        if isFinal {
            confirmedClearTask?.cancel()
            confirmedClearTask = nil
            // Keep stitching if the chunk lacks terminal punctuation OR is a tiny premature-period fragment (e.g. "So.", "所以。").
            let isShortFragment = Self.isShortFragment(trimmed)
            if (!Self.endsWithTerminalPunctuation(trimmed) || isShortFragment) && trimmed.count < 72 {
                incompleteSentencePrefix = isShortFragment ? Self.stripTrailingPeriod(trimmed) : trimmed
                incompleteSentenceUpdatedAt = now
            } else {
                incompleteSentencePrefix = ""
            }
            confirmedSourceText = trimmed
            volatileSourceText = ""
            confirmedHoldUntil = now + minConfirmedHoldSeconds
            if selectedLang == targetLanguage {
                confirmedTranslatedText = trimmed
                volatileTranslatedText = ""
                overlayController.adjustHeightIfNeeded()
            } else {
                translateConfirmed(text: trimmed, sourceLang: selectedLang)
            }
        } else {
            if trimmed == volatileSourceText && confirmedSourceText.isEmpty {
                return
            }
            if !incompleteSentencePrefix.isEmpty {
                // Mid-sentence continuation: carry over existing translated text into volatile so the subtitle never blanks out while re-translating!
                confirmedClearTask?.cancel()
                confirmedClearTask = nil
                if !confirmedTranslatedText.isEmpty && volatileTranslatedText.isEmpty {
                    volatileTranslatedText = confirmedTranslatedText
                }
                confirmedSourceText = ""
                confirmedTranslatedText = ""
            } else if !confirmedSourceText.isEmpty {
                let remaining = confirmedHoldUntil - now
                if remaining > 0.05 {
                    // Respect minimum hold time for a completed sentence before replacing with the next sentence.
                    if confirmedClearTask == nil {
                        let delayNs = UInt64(remaining * 1_000_000_000)
                        confirmedClearTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: delayNs)
                            guard let self, !Task.isCancelled, self.isRunning else { return }
                            if !self.volatileSourceText.isEmpty {
                                self.confirmedSourceText = ""
                                self.confirmedTranslatedText = ""
                                self.overlayController.adjustHeightIfNeeded()
                            }
                            self.confirmedClearTask = nil
                        }
                    }
                } else {
                    confirmedSourceText = ""
                    confirmedTranslatedText = ""
                }
            }
            volatileSourceText = trimmed
            if selectedLang == targetLanguage {
                volatileTranslatedText = trimmed
                overlayController.adjustHeightIfNeeded()
            } else {
                scheduleVolatileTranslation(text: trimmed, sourceLang: selectedLang)
            }
        }
    }

    private static func isShortFragment(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let isCJK = t.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
        return isCJK ? (t.count <= 6) : (t.count <= 22)
    }

    private static func stripTrailingPeriod(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = t.last, last == "." || last == "。" {
            t.removeLast()
        }
        return t
    }

    private static func endsWithTerminalPunctuation(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return false }
        if "?!。？！".contains(last) { return true }
        guard last == "." else { return false }
        let lower = t.lowercased()
        let abbrevs = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "u.s.", "u.k.", "vs.", "etc.", "e.g.", "i.e."]
        for abbr in abbrevs where lower.hasSuffix(abbr) { return false }
        return true
    }

    private static func stitchClauses(_ prefix: String, _ next: String) -> String {
        let p = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return n }
        if n.isEmpty { return p }
        if n.lowercased().hasPrefix(p.lowercased()) { return n }

        // Deduplicate 1-3 overlapping words caused by rolling audio overlap
        let pWords = p.split(separator: " ")
        let nWords = n.split(separator: " ")
        if pWords.count >= 2 && nWords.count >= 2 {
            let maxOverlap = min(3, min(pWords.count, nWords.count))
            for k in stride(from: maxOverlap, through: 1, by: -1) {
                let tail = pWords.suffix(k).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
                let head = nWords.prefix(k).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
                if tail == head {
                    let rest = nWords.dropFirst(k).joined(separator: " ")
                    return rest.isEmpty ? p : "\(p) \(rest)"
                }
            }
        }

        let lastScalar = p.unicodeScalars.last?.value ?? 0
        let isCJK = (0x4E00...0x9FFF).contains(lastScalar) || (0x3040...0x30FF).contains(lastScalar)
        return isCJK ? "\(p)\(n)" : "\(p) \(n)"
    }

    private static func scriptCounts(in text: String) -> (han: Int, kana: Int, hangul: Int, latin: Int) {
        var han = 0, kana = 0, hangul = 0, latin = 0
        for s in text.unicodeScalars {
            let v = s.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) { han += 1 }
            else if (0x3040...0x30FF).contains(v) { kana += 1 }
            else if (0xAC00...0xD7AF).contains(v) || (0x3130...0x318F).contains(v) { hangul += 1 }
            else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) || (0x00C0...0x024F).contains(v) { latin += 1 }
        }
        return (han, kana, hangul, latin)
    }

    private static func scriptMatchesTarget(text: String, target: AppLanguage) -> Bool {
        let c = scriptCounts(in: text)
        let total = c.han + c.kana + c.hangul + c.latin
        guard total > 0 else { return true }
        switch target {
        case .zh:
            return c.han > 0 && c.kana == 0 && c.hangul == 0 && c.han >= c.latin
        case .ja:
            return c.kana > 0 || (c.han > 0 && c.hangul == 0 && c.latin == 0)
        case .ko:
            return c.hangul > 0
        case .en, .de, .it:
            return c.latin > 0 && c.han == 0 && c.kana == 0 && c.hangul == 0
        }
    }

    private static func fallbackForeignLanguage(for text: String, excluding target: AppLanguage) -> AppLanguage {
        let c = scriptCounts(in: text)
        if c.hangul > 0 && target != .ko { return .ko }
        if c.kana > 0 && target != .ja { return .ja }
        if c.han > 0 && c.han >= c.latin && target != .zh { return .zh }
        if c.latin > 0 && target != .en { return .en }
        return (target == .zh) ? .en : .zh
    }

    private func startSystemOrAppCapture(broadcaster: AudioBroadcaster?, onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) async throws {
        // Pure-audio Core Audio Process Taps (default when adaptiveContrast is off): zero video frames, zero purple screen-sharing icon.
        if !adaptiveContrast {
            let tap = CoreAudioTapCapture()
            let targetBid: String? = (audioSource == .specificApp && !selectedAppBundleID.isEmpty) ? selectedAppBundleID : nil
            do {
                try tap.start(
                    targetBundleID: targetBid,
                    broadcaster: broadcaster,
                    onAudioBuffer: onAudioBuffer,
                    silenceGate: silenceGate
                )
                self.coreAudioTap = tap
                return
            } catch {
                tap.stop()
                // Fallback cleanly to ScreenCaptureKit if Core Audio Tap is denied or unavailable
            }
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "NativeLiveSubtitle", code: -1, userInfo: [NSLocalizedDescriptionKey: "未检测到显示器"])
        }

        let filter: SCContentFilter
        if audioSource == .specificApp,
           !selectedAppBundleID.isEmpty,
           let matchedApp = content.applications.first(where: { $0.bundleIdentifier == selectedAppBundleID }) {
            filter = SCContentFilter(display: display, including: [matchedApp], exceptingWindows: [])
        } else {
            if audioSource == .specificApp {
                statusText = "所选应用未运行，已回退至系统声音"
            }
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 1
        // Ultra-low-overhead 64x36 @ 2fps video stream for real-time screen luminance sampling
        config.width = 64
        config.height = 36
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 2

        let delegate = SystemAudioAndLumaDelegate(
            broadcaster: broadcaster,
            onAudioBuffer: onAudioBuffer,
            silenceGate: silenceGate,
            onLumaUpdate: { [weak self] luma in
                Task { @MainActor in
                    guard let self else { return }
                    // Smooth EMA to prevent rapid brightness flicker
                    self.adaptiveLuma = self.adaptiveLuma * 0.65 + luma * 0.35
                }
            },
            onError: { [weak self] err in
                Task { @MainActor in
                    self?.errorMessage = "音频流中断：\(err.localizedDescription)"
                    self?.stop()
                }
            }
        )
        delegate.updateNormalizedSampleRect(lastOverlayNormalizedRect)
        self.scDelegate = delegate

        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        let audioQueue = DispatchQueue(label: "com.nativelivesubtitle.audio", qos: .userInteractive)
        let lumaQueue = DispatchQueue(label: "com.nativelivesubtitle.luma", qos: .utility)

        try stream.addStreamOutput(delegate, type: .audio, sampleHandlerQueue: audioQueue)
        if adaptiveContrast {
            try stream.addStreamOutput(delegate, type: .screen, sampleHandlerQueue: lumaQueue)
        }
        try await stream.startCapture()
        self.scStream = stream
    }

    private func startMicrophoneCapture(broadcaster: AudioBroadcaster?, onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) async throws {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refreshPermissionStatus()
        guard granted else {
            throw NSError(domain: "NativeLiveSubtitle", code: -2, userInfo: [NSLocalizedDescriptionKey: "未授予麦克风权限"])
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        let gate = silenceGate

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            if gate.shouldForward(buffer: buffer) {
                if let direct = onAudioBuffer {
                    direct(buffer)
                } else {
                    broadcaster?.yield(buffer)
                }
            }
        }
        engine.prepare()
        try engine.start()
        self.audioEngine = engine
    }

    // MARK: Language Selection & Stabilized Subtitle Rendering

    private func handleASRResult(lang: AppLanguage, text: String, confidence: Double, isFinal: Bool) {
        guard isRunning else { return }

        // Accumulate short context for robust NLLanguageRecognizer scoring
        var history = recentSnippets[lang] ?? []
        if isFinal {
            history.append(text)
            if history.count > 3 { history.removeFirst() }
            recentSnippets[lang] = history
        }
        let contextStr = (history + (isFinal ? [] : [text])).joined(separator: " ")

        let selectedLang: AppLanguage
        switch sourceMode {
        case .fixed(let fixedLang):
            guard lang == fixedLang else { return }
            selectedLang = fixedLang
        case .auto:
            let score = LanguageScorer.score(
                text: text,
                recentContext: contextStr,
                confidence: confidence,
                expected: lang,
                isFinal: isFinal
            )
            lastScores[lang] = score

            if activeSourceLang == nil {
                guard score >= 0.36 else { return }
                activeSourceLang = lang
                detectedLanguage = lang
                refreshTranslationConfiguration()
            } else if activeSourceLang != lang {
                let currentScore = lastScores[activeSourceLang!] ?? 0.0
                if score > currentScore + 0.12 && score >= 0.50 {
                    activeSourceLang = lang
                    detectedLanguage = lang
                    activeSwitchHoldCount = 0
                    confirmedSourceText = ""
                    confirmedTranslatedText = ""
                    refreshTranslationConfiguration()
                } else {
                    return
                }
            } else {
                activeSwitchHoldCount = 0
            }
            selectedLang = activeSourceLang!
        }

        guard lang == selectedLang else { return }

        // Mark speech activity & un-fade immediately
        lastTextActivityDate = Date()
        if isSilenceFaded { isSilenceFaded = false }

        if isFinal {
            // Keep subtitle area concise: keep at most ~90 chars of confirmed tail
            confirmedSourceText = trimToDisplayWindow(text, maxChars: 110)
            volatileSourceText = ""
            if selectedLang == targetLanguage {
                confirmedTranslatedText = confirmedSourceText
                volatileTranslatedText = ""
                overlayController.adjustHeightIfNeeded()
            } else {
                translateConfirmed(text: confirmedSourceText, sourceLang: selectedLang)
            }
        } else {
            volatileSourceText = trimToDisplayWindow(text, maxChars: 110)
            if selectedLang == targetLanguage {
                volatileTranslatedText = volatileSourceText
                overlayController.adjustHeightIfNeeded()
            } else {
                scheduleVolatileTranslation(text: volatileSourceText, sourceLang: selectedLang)
            }
        }
    }

    private func trimToDisplayWindow(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let suffix = String(text.suffix(maxChars))
        if let firstSpace = suffix.firstIndex(of: " "), suffix.distance(from: suffix.startIndex, to: firstSpace) < 18 {
            return String(suffix[suffix.index(after: firstSpace)...])
        }
        return suffix
    }

    // MARK: Translation Session Management (Direct Installed Session + Zero-Delay Coalescing)

    private func sessionFor(source: AppLanguage, target: AppLanguage) -> TranslationSession {
        let key = "\(source.rawValue)->\(target.rawValue)"
        if let cached = directSessionCache[key] {
            return cached
        }
        let direct = TranslationSession(installedSource: source.translationLanguage, target: target.translationLanguage)
        directSessionCache[key] = direct
        return direct
    }

    private func prewarmTranslationSession(source: AppLanguage) {
        guard source != targetLanguage else { return }
        translationSourceLang = source
        translationSession = sessionFor(source: source, target: targetLanguage)
    }

    func refreshTranslationConfiguration() {
        guard let src = detectedLanguage ?? activeSourceLang, src != targetLanguage else {
            translationSession = nil
            translationSourceLang = nil
            return
        }
        translationSourceLang = src
        translationSession = sessionFor(source: src, target: targetLanguage)
    }

    func attachTranslationSession(_ session: TranslationSession) async {
        self.translationSession = session
        do {
            try await session.prepareTranslation()
        } catch {
            // Ignore
        }
        if let pendingC = pendingConfirmedText, !pendingC.isEmpty, let src = detectedLanguage {
            pendingConfirmedText = nil
            translateConfirmed(text: pendingC, sourceLang: src)
        } else if let queuedV = queuedVolatileText, !queuedV.isEmpty, let src = detectedLanguage {
            queuedVolatileText = nil
            scheduleVolatileTranslation(text: queuedV, sourceLang: src)
        }
    }

    private func normalizedForDedup(_ text: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?;:，。！？；：…、\"'“”‘’"))
        return text.trimmingCharacters(in: trimSet).lowercased()
    }

    private func translateConfirmed(text: String, sourceLang: AppLanguage) {
        volatileThrottleTask?.cancel()
        volatileThrottleTask = nil
        pendingVolatileTranslateTask?.cancel()
        queuedVolatileText = nil
        queuedVolatileSourceLang = nil
        isTranslatingVolatile = false

        let norm = normalizedForDedup(text)
        let useLLMForConfirmed = (translationEngine == .openAICompatible && !llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        if !useLLMForConfirmed && !norm.isEmpty && norm == lastTranslatedVolatileNorm && !volatileTranslatedText.isEmpty {
            confirmedTranslatedText = volatileTranslatedText
            volatileTranslatedText = ""
            lastTranslatedVolatileNorm = ""
            overlayController.adjustHeightIfNeeded()
            return
        }
        lastTranslatedVolatileNorm = ""

        if useLLMForConfirmed {
            if !volatileTranslatedText.isEmpty {
                confirmedTranslatedText = volatileTranslatedText
                volatileTranslatedText = ""
                overlayController.adjustHeightIfNeeded()
            }
            let cfg = LLMTranslationConfig(baseURL: llmBaseURL, model: llmModel, apiKey: llmAPIKey)
            let target = targetLanguage
            Task {
                do {
                    let res = try await llmTranslator.translate(text: text, sourceLang: sourceLang, targetLang: target, config: cfg, recordHistory: true)
                    guard self.isRunning else { return }
                    if !res.text.isEmpty {
                        self.confirmedTranslatedText = res.text
                        self.volatileTranslatedText = ""
                        self.errorMessage = nil
                        self.overlayController.adjustHeightIfNeeded()
                    }
                } catch {
                    let session = self.sessionFor(source: sourceLang, target: target)
                    if let fallback = try? await session.translate(text), self.isRunning {
                        self.confirmedTranslatedText = fallback.targetText
                        self.volatileTranslatedText = ""
                        self.overlayController.adjustHeightIfNeeded()
                    }
                }
            }
            return
        }

        let session = sessionFor(source: sourceLang, target: targetLanguage)
        self.translationSession = session
        Task {
            do {
                let response = try await session.translate(text)
                guard self.isRunning else { return }
                self.confirmedTranslatedText = response.targetText
                self.volatileTranslatedText = ""
                self.errorMessage = nil
                self.overlayController.adjustHeightIfNeeded()
            } catch {
                self.pendingConfirmedText = text
                self.translationConfig = TranslationSession.Configuration(
                    source: sourceLang.translationLanguage,
                    target: self.targetLanguage.translationLanguage
                )
                self.errorMessage = "请在系统设置中下载 \(sourceLang.shortName)→\(self.targetLanguage.shortName) 离线翻译语言包"
            }
        }
    }

    private func scheduleVolatileTranslation(text: String, sourceLang: AppLanguage) {
        let norm = normalizedForDedup(text)
        guard !norm.isEmpty, norm != lastTranslatedVolatileNorm else { return }

        queuedVolatileText = text
        queuedVolatileSourceLang = sourceLang

        if isTranslatingVolatile { return }

        // Ultra-responsive volatile translation cadence: 60ms for Apple offline NMT, 250ms for non-hybrid LLM
        let useLLMVolatile = (translationEngine == .openAICompatible && !llmHybridFastPreview && !llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let minInterval: CFAbsoluteTime = useLLMVolatile ? 0.25 : 0.06
        let elapsed = CFAbsoluteTimeGetCurrent() - lastVolatileTranslateDispatchTime
        if elapsed < minInterval {
            let delayNs = UInt64((minInterval - elapsed) * 1_000_000_000)
            volatileThrottleTask?.cancel()
            volatileThrottleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self, !Task.isCancelled, self.isRunning else { return }
                self.startVolatileTranslationLoop()
            }
            return
        }

        startVolatileTranslationLoop()
    }

    private func startVolatileTranslationLoop() {
        guard !isTranslatingVolatile else { return }
        guard let initialText = queuedVolatileText, let initialLang = queuedVolatileSourceLang else { return }
        queuedVolatileText = nil
        queuedVolatileSourceLang = nil

        let initialNorm = normalizedForDedup(initialText)
        guard !initialNorm.isEmpty, initialNorm != lastTranslatedVolatileNorm else { return }

        isTranslatingVolatile = true
        pendingVolatileTranslateTask = Task {
            var currentText = initialText
            var currentLang = initialLang
            while !Task.isCancelled && self.isRunning {
                let norm = self.normalizedForDedup(currentText)
                if norm.isEmpty || norm == self.lastTranslatedVolatileNorm {
                    break
                }
                self.lastVolatileTranslateDispatchTime = CFAbsoluteTimeGetCurrent()
                let useLLMForVolatile = (self.translationEngine == .openAICompatible && !self.llmHybridFastPreview && !self.llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if useLLMForVolatile {
                    let cfg = LLMTranslationConfig(baseURL: self.llmBaseURL, model: self.llmModel, apiKey: self.llmAPIKey)
                    if let res = try? await self.llmTranslator.translate(text: currentText, sourceLang: currentLang, targetLang: self.targetLanguage, config: cfg, recordHistory: false),
                       !Task.isCancelled, self.isRunning, !res.text.isEmpty {
                        self.lastTranslatedVolatileNorm = norm
                        self.volatileTranslatedText = res.text
                        self.errorMessage = nil
                        self.overlayController.adjustHeightIfNeeded()
                    }
                } else {
                    let session = self.sessionFor(source: currentLang, target: self.targetLanguage)
                    self.translationSession = session
                    do {
                        let response = try await session.translate(currentText)
                        guard !Task.isCancelled, self.isRunning else { break }
                        self.lastTranslatedVolatileNorm = norm
                        self.volatileTranslatedText = response.targetText
                        self.errorMessage = nil
                        self.overlayController.adjustHeightIfNeeded()
                    } catch {
                        if self.translationConfig == nil {
                            self.translationConfig = TranslationSession.Configuration(
                                source: currentLang.translationLanguage,
                                target: self.targetLanguage.translationLanguage
                            )
                        }
                    }
                }

                if let next = self.queuedVolatileText, let nextLang = self.queuedVolatileSourceLang {
                    self.queuedVolatileText = nil
                    self.queuedVolatileSourceLang = nil
                    let loopInterval: CFAbsoluteTime = useLLMForVolatile ? 0.25 : 0.06
                    let sinceLast = CFAbsoluteTimeGetCurrent() - self.lastVolatileTranslateDispatchTime
                    if sinceLast < loopInterval {
                        try? await Task.sleep(nanoseconds: UInt64((loopInterval - sinceLast) * 1_000_000_000))
                    }
                    if Task.isCancelled || !self.isRunning { break }
                    currentText = self.queuedVolatileText ?? next
                    currentLang = self.queuedVolatileSourceLang ?? nextLang
                    self.queuedVolatileText = nil
                    self.queuedVolatileSourceLang = nil
                } else {
                    break
                }
            }
            self.isTranslatingVolatile = false
        }
    }

    // MARK: Silence Auto-Fade Timer

    private func startSilenceFadeTimer() {
        silenceFadeTimer?.invalidate()
        silenceFadeTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.isRunning, self.silenceFadeSeconds > 0 else {
                    if self.isSilenceFaded { self.isSilenceFaded = false }
                    return
                }
                let elapsed = Date().timeIntervalSince(self.lastTextActivityDate)
                if elapsed >= self.silenceFadeSeconds && !self.isSilenceFaded {
                    self.isSilenceFaded = true
                }
            }
        }
    }
}

// MARK: - Removed Legacy UI (Moved to SettingsAndMenuUI.swift)
#if false
struct LegacyMenuBarPopoverView: View {
    @ObservedObject var viewModel: SubtitleViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header & Primary Start/Stop
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(viewModel.isRunning ? (viewModel.isSleeping ? Color.orange : Color.green) : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        Text("NativeLiveSubtitle")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(viewModel.statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    viewModel.toggleRunning()
                } label: {
                    Label(viewModel.isRunning ? "停止" : "开始", systemImage: viewModel.isRunning ? "stop.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.isRunning ? .red : .accentColor)
                .controlSize(.small)
            }

            if let err = viewModel.errorMessage {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // One-Click Scene Presets
            VStack(alignment: .leading, spacing: 6) {
                Text("场景预设")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(ScenePreset.allCases) { preset in
                        Button {
                            viewModel.applyPreset(preset)
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(viewModel.activePreset == preset ? .accentColor : .secondary)
                        .controlSize(.small)
                    }
                }
            }

            // Language Pair
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("源语言")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                    Picker("", selection: $viewModel.sourceMode) {
                        ForEach(SourceLanguageMode.allChoices) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                HStack {
                    Text("目标语")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                    Picker("", selection: $viewModel.targetLanguage) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }

            // Audio Source + Per-App Picker
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("音频源")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                    Picker("", selection: $viewModel.audioSource) {
                        ForEach(AudioSourceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }

                if viewModel.audioSource == .specificApp {
                    HStack(spacing: 6) {
                        Picker("应用", selection: $viewModel.selectedAppBundleID) {
                            if viewModel.capturableApps.isEmpty {
                                Text("点击右侧刷新应用列表").tag("")
                            } else {
                                ForEach(viewModel.capturableApps) { app in
                                    Text(app.name).tag(app.bundleID)
                                }
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)

                        Button {
                            Task { await viewModel.refreshCapturableApps() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("刷新正在运行的应用")
                    }
                }
            }

            Divider()

            // Quick Toggles
            VStack(spacing: 6) {
                Toggle("显示双语原文 (⌥⌘B)", isOn: $viewModel.showSourceText)
                Toggle("显示字幕条 (⌥⌘H)", isOn: $viewModel.isOverlayVisible)
                Toggle("鼠标穿透（按住 ⌘ 瞬时拖动）", isOn: $viewModel.clickThrough)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.system(size: 12))

            Divider()

            // Footer Actions
            HStack {
                Button("偏好设置…") {
                    AppDelegate.shared?.openSettingsWindow()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))

                Spacer()

                Button("重置位置") {
                    viewModel.resetOverlayPosition()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

                Text("·").foregroundStyle(.quaternary)

                Button("退出") {
                    viewModel.stop()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 310)
    }
}

// MARK: - Independent Settings Window

struct SettingsView: View {
    @ObservedObject var viewModel: SubtitleViewModel

    var body: some View {
        TabView {
            generalAndPermissionsTab
                .tabItem { Label("通用与权限", systemImage: "slider.horizontal.3") }

            subtitleAppearanceTab
                .tabItem { Label("字幕与无感", systemImage: "captions.bubble") }

            hotkeysAndPowerTab
                .tabItem { Label("快捷键与节能", systemImage: "command") }
        }
        .frame(width: 490, height: 420)
        .onAppear {
            viewModel.refreshPermissionStatus()
        }
    }

    private var generalAndPermissionsTab: some View {
        Form {
            Section("场景预设（一键切换）") {
                ForEach(ScenePreset.allCases) { preset in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.rawValue).font(.headline)
                            Text(preset.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(viewModel.activePreset == preset ? "当前使用" : "应用") {
                            viewModel.applyPreset(preset)
                        }
                        .disabled(viewModel.activePreset == preset)
                    }
                }
            }

            Section("语音识别引擎（本地离线）") {
                Picker("ASR 引擎", selection: $viewModel.asrEngine) {
                    ForEach(ASREngineMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                HStack {
                    let ready = QwenASREngine.isModelAvailable()
                    Image(systemName: ready ? "bolt.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(ready ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ready ? "Qwen3-ASR-0.6B-Q8_0.gguf 已就绪（Metal GPU 加速）" : "未检测到本地 Qwen3-ASR 模型")
                            .font(.caption)
                        Text(QwenASREngine.defaultModelPath)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            Section("系统权限自检") {
                HStack {
                    Image(systemName: viewModel.hasScreenCapturePermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(viewModel.hasScreenCapturePermission ? .green : .orange)
                    VStack(alignment: .leading) {
                        Text("屏幕录制与系统音频捕获")
                        Text(viewModel.hasScreenCapturePermission ? "已授权" : "未授权（捕获系统/应用音频与明暗自适应需要此权限）")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开设置") { viewModel.openScreenRecordingSettings() }
                }

                HStack {
                    let micOK = viewModel.micPermissionStatus == .authorized
                    Image(systemName: micOK ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(micOK ? .green : .secondary)
                    VStack(alignment: .leading) {
                        Text("麦克风权限（仅麦克风模式需要）")
                        Text(micOK ? "已授权" : "未授权或尚未请求")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开设置") { viewModel.openMicrophoneSettings() }
                }

                Button("刷新权限状态") {
                    viewModel.refreshPermissionStatus()
                }
            }
        }
        .formStyle(.grouped)
    }

    private var subtitleAppearanceTab: some View {
        Form {
            Section("字体与底衬") {
                Picker("字体", selection: $viewModel.subtitleFont) {
                    ForEach(SubtitleFontFamily.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }

                HStack {
                    Text("字号：\(Int(viewModel.fontSize)) pt")
                    Slider(value: $viewModel.fontSize, in: 16...46, step: 1)
                }

                HStack {
                    Text("单行最大宽度：\(Int(viewModel.maxSubtitleWidth)) pt（超出自动换行）")
                    Slider(value: $viewModel.maxSubtitleWidth, in: 360...960, step: 20)
                }

                HStack {
                    Text("底衬不透明度：\(Int(viewModel.backgroundOpacity * 100))%")
                    Slider(value: $viewModel.backgroundOpacity, in: 0...0.80, step: 0.02)
                }

                Toggle("贴字紧贴底衬（去大黑条，提高观影沉浸感）", isOn: $viewModel.textHuggingBackdrop)
                Toggle("画面明暗自适应对比度（开启后将启用屏幕采集并显示紫色共享图标）", isOn: $viewModel.adaptiveContrast)
                Toggle("自动适应字幕高度（不截断换行）", isOn: $viewModel.autoAdjustHeight)
            }

            Section("无感交互与停靠位") {
                Picker("停靠位置", selection: $viewModel.dockPosition) {
                    ForEach(DockPosition.allCases) { dock in
                        Text(dock.rawValue).tag(dock)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("默认鼠标穿透（按住 ⌘ Command 瞬时拖动/缩放/操作）", isOn: $viewModel.clickThrough)
                Toggle("底部播放器进度条智能避让（鼠标移至底部自动上移）", isOn: $viewModel.avoidBottomPlayerBar)

                HStack {
                    let holdLabel = viewModel.minConfirmedHoldSeconds <= 0 ? "立即替换" : String(format: "至少 %.1f 秒", viewModel.minConfirmedHoldSeconds)
                    Text("已译定稿停留：\(holdLabel)")
                    Slider(value: $viewModel.minConfirmedHoldSeconds, in: 0...4, step: 0.5)
                }

                HStack {
                    let fadeLabel = viewModel.silenceFadeSeconds <= 0 ? "永不淡出" : "\(Int(viewModel.silenceFadeSeconds)) 秒后淡出"
                    Text("静音自动淡出：\(fadeLabel)")
                    Slider(value: $viewModel.silenceFadeSeconds, in: 0...12, step: 1)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var hotkeysAndPowerTab: some View {
        Form {
            Section("全局快捷键（任意全屏/播放器中可用）") {
                ForEach(GlobalHotkeyAction.allCases, id: \.rawValue) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        Text(action.shortcutLabel)
                            .font(.system(.body, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                    }
                }

                HStack {
                    Text("按住 ⌘ Command 键")
                    Spacer()
                    Text("临时解除穿透并显示迷你工具条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("节能与静默控制") {
                Toggle("静音 10 秒后自动暂停语音识别引擎（检测到声音毫秒级唤醒）", isOn: $viewModel.enableEnergySleep)
            }
        }
        .formStyle(.grouped)
    }
}

#endif

// MARK: - App Delegate & Main Entry

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        SubtitleViewModel.shared.bootstrap { [weak self] in
            self?.openSettingsWindow()
        }
    }

    func openSettingsWindow() {
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: SettingsView(viewModel: SubtitleViewModel.shared))
        let win = NSWindow(contentViewController: hosting)
        win.title = "NativeLiveSubtitle 偏好设置"
        win.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.minSize = NSSize(width: 764, height: 516)
        win.center()
        win.isReleasedWhenClosed = false
        self.settingsWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        SubtitleViewModel.shared.stop()
        SubtitleViewModel.shared.overlayController.teardown()
    }
}

@main
struct NativeLiveSubtitleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var menuBarStatus = SubtitleViewModel.shared.menuBarStatus

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(viewModel: SubtitleViewModel.shared)
        } label: {
            Image(systemName: menuBarStatus.isRunning ? "captions.bubble.fill" : "captions.bubble")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }
}
