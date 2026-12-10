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
            if oldValue != targetLanguage { resetTranslationContext() }
            saveSettings()
            refreshTranslationConfiguration()
            if isRunning && sourceMode == .auto { restartIfRunning() }
        }
    }
    @Published var asrEngine: ASREngineMode = QwenASREngine.isRuntimeReady() ? .qwen3Metal : .appleNative { didSet { saveSettings(); restartIfRunning() } }
    @Published var localModelDirectory: String = "" { didSet { saveSettings(); restartIfRunning() } }
    @Published var localRuntimeLibDirectory: String = "" { didSet { saveSettings(); restartIfRunning() } }
    @Published var audioSource: AudioSourceMode = .systemAudio { didSet { saveSettings(); restartIfRunning() } }
    @Published var selectedAppBundleID: String = "" { didSet { saveSettings(); if audioSource == .specificApp { restartIfRunning() } } }
    @Published var capturableApps: [CapturableApp] = []

    // MARK: Translation Engine Settings
    @Published var translationEngine: TranslationEngineMode = .appleOffline {
        didSet {
            if oldValue != translationEngine { resetTranslationContext() }
            saveSettings()
        }
    }
    @Published private(set) var llmBaseURL: String = LLMProviderPreset.llamaServerLocal.hostAndPath {
        didSet {
            if !isLoadingSettings && LLMTranslationConfig.endpoint(for: oldValue) != llmEndpoint {
                resetTranslationContext()
                llmTestStatus = nil
                loadLLMAPIKey()
            }
            saveSettings()
        }
    }
    @Published var llmBaseURLDraft: String = LLMProviderPreset.llamaServerLocal.hostAndPath {
        didSet {
            if oldValue != llmBaseURLDraft {
                resetTranslationContext()
                llmTestStatus = nil
            }
        }
    }
    @Published var llmModel: String = LLMProviderPreset.llamaServerLocal.defaultModel {
        didSet {
            if oldValue != llmModel { resetTranslationContext() }
            saveSettings()
        }
    }
    @Published private(set) var llmAPIKey: String = ""
    @Published private(set) var hasUnassignedLLMAPIKey = false
    @Published private(set) var llmCredentialError: String?
    @Published var llmHybridFastPreview: Bool = true {
        didSet {
            if oldValue != llmHybridFastPreview { resetTranslationContext() }
            saveSettings()
        }
    }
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
    @Published var maxSubtitleWidth: Double = 400 {
        didSet {
            saveSettings()
            overlayController.syncWidthForMaxSubtitleWidth()
            overlayController.adjustHeightIfNeeded()
        }
    }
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

    // Stabilized rendering: top slot (confirmed previous) vs bottom slot (locked prefix + active tail)
    @Published var confirmedSourceText: String = ""
    @Published var volatileSourceText: String = ""
    @Published var confirmedTranslatedText: String = ""
    @Published var volatileTranslatedText: String = ""
    @Published var lockedVolatileTranslatedPrefix: String = ""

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
    private var confirmedLLMTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingVolatileTranslateTask: Task<Void, Never>?
    private var incompleteSentencePrefix: String = ""
    private var incompleteSentenceUpdatedAt: CFAbsoluteTime = 0
    private var previousVolatileCandidate: String = ""
    private var lastVolatileRawTranslation: String = ""

    private let llmTranslator = OpenAICompatibleTranslator()
    private let llmCredentials = LLMCredentialStore()
    private var llmContextID = UUID()

    // Core controllers & engines
    let overlayController = OverlayWindowController()
    private let hotkeyManager = GlobalHotkeyManager()
    private let silenceGate = SilenceSleepGate()

    private var startupTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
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
        if displayMode == .sourceOnly || isSameLanguageAsTarget {
            return Self.stripPrematureVolatilePeriod(volatileSourceText)
        }
        // Never flash raw source audio text while translation is in flight.
        return volatileTranslatedText
    }

    var volatilePrimaryLockedPrefix: String {
        if displayMode == .sourceOnly || isSameLanguageAsTarget { return "" }
        let full = volatileTranslatedText
        let locked = lockedVolatileTranslatedPrefix
        guard !locked.isEmpty, full.hasPrefix(locked) else { return "" }
        return locked
    }

    var volatilePrimaryActiveTail: String {
        let full = volatilePrimaryText
        let locked = volatilePrimaryLockedPrefix
        guard !locked.isEmpty, full.hasPrefix(locked) else { return full }
        return String(full.dropFirst(locked.count))
    }

    var renderedPrimaryFullText: String {
        let v = volatilePrimaryText
        return v.isEmpty ? confirmedPrimaryText : v
    }

    var renderedSecondaryFullText: String {
        if displayMode == .bilingual && !isSameLanguageAsTarget {
            // Keep bilingual source line synchronized with the active translation so both switch in lockstep.
            return volatileTranslatedText.isEmpty ? confirmedSourceText : volatileSourceText
        }
        return volatileSourceText.isEmpty ? confirmedSourceText : volatileSourceText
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
        static let localModelDirectory = "NLS2.localModelDirectory"
        static let localRuntimeLibDirectory = "NLS2.localRuntimeLibDirectory"
        static let audioSource = "NLS2.audioSource"
        static let selectedAppBundleID = "NLS2.selectedAppBundleID"
        static let translationEngine = "NLS2.translationEngine"
        static let llmBaseURL = "NLS2.llmBaseURL"
        static let llmModel = "NLS2.llmModel"
        static let legacyLLMAPIKey = "NLS2.llmAPIKey"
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
        if let md = d.string(forKey: Keys.localModelDirectory) { localModelDirectory = md }
        if let ld = d.string(forKey: Keys.localRuntimeLibDirectory) { localRuntimeLibDirectory = ld }
        if let asrc = d.string(forKey: Keys.audioSource), let mode = AudioSourceMode(rawValue: asrc) {
            audioSource = mode
        }
        if let bid = d.string(forKey: Keys.selectedAppBundleID) {
            selectedAppBundleID = bid
        }
        if let te = d.string(forKey: Keys.translationEngine), let mode = TranslationEngineMode(rawValue: te) {
            translationEngine = mode
        }
        if let u = d.string(forKey: Keys.llmBaseURL) {
            llmBaseURL = u
            llmBaseURLDraft = u
        }
        if let m = d.string(forKey: Keys.llmModel), !m.isEmpty { llmModel = m }
        loadLLMAPIKey()
        migrateLegacyLLMAPIKey(from: d)
        if d.object(forKey: Keys.llmHybridFastPreview) != nil { llmHybridFastPreview = d.bool(forKey: Keys.llmHybridFastPreview) }

        let qwenReady = QwenASREngine.isRuntimeReady(modelDir: localModelDirectory, libDir: localRuntimeLibDirectory)
        if savedSchema >= 230 {
            if savedSchema >= 240, let eng = d.string(forKey: Keys.asrEngine), let mode = ASREngineMode(rawValue: eng) {
                let needsQwen = (mode == .qwen3CPU || mode == .qwen3Metal)
                asrEngine = (needsQwen && !qwenReady) ? .appleNative : mode
            } else {
                // v2.4 upgrade: switch default ASR to ultra-low-latency VAD-gated Metal while preserving user appearance settings
                asrEngine = qwenReady ? .qwen3Metal : .appleNative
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
            asrEngine = qwenReady ? .qwen3Metal : .appleNative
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
        d.set(localModelDirectory, forKey: Keys.localModelDirectory)
        d.set(localRuntimeLibDirectory, forKey: Keys.localRuntimeLibDirectory)
        d.set(audioSource.rawValue, forKey: Keys.audioSource)
        d.set(selectedAppBundleID, forKey: Keys.selectedAppBundleID)
        d.set(translationEngine.rawValue, forKey: Keys.translationEngine)
        d.set(llmBaseURL, forKey: Keys.llmBaseURL)
        d.set(llmModel, forKey: Keys.llmModel)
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

    // MARK: Local Offline Resource Selection

    var isQwenModelAvailable: Bool {
        QwenASREngine.isModelAvailable(customDir: localModelDirectory)
    }

    var isQwenVADAvailable: Bool {
        QwenASREngine.isVADAvailable(customDir: localModelDirectory)
    }

    var isQwenLibraryAvailable: Bool {
        QwenASREngine.isLibraryAvailable(customDir: localRuntimeLibDirectory)
    }

    var isQwenRuntimeReady: Bool {
        isQwenModelAvailable && isQwenLibraryAvailable
    }

    var effectiveModelsDirectoryDisplay: String {
        let path = QwenASREngine.effectiveModelsDirectory(customDir: localModelDirectory)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    var effectiveRuntimeLibDisplay: String {
        if let resolved = QwenASREngine.resolveLibraryDirectory(customDir: localRuntimeLibDirectory) {
            if let fw = Bundle.main.privateFrameworksPath, resolved == fw {
                return "应用内置 Frameworks（已就绪）"
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return resolved.hasPrefix(home) ? "~" + resolved.dropFirst(home.count) : resolved
        }
        if !localRuntimeLibDirectory.isEmpty {
            return localRuntimeLibDirectory
        }
        return "未检测到 libtranscribe.dylib"
    }

    func chooseLocalModelDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择本地 GGUF 模型目录"
        panel.message = "请选择包含 Qwen3-ASR 与 Silero VAD (.gguf) 模型的文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: QwenASREngine.effectiveModelsDirectory(customDir: localModelDirectory))
        if panel.runModal() == .OK, let url = panel.url {
            localModelDirectory = url.path
            if !isQwenRuntimeReady && (asrEngine == .qwen3Metal || asrEngine == .qwen3CPU) {
                asrEngine = .appleNative
            }
        }
    }

    func resetLocalModelDirectory() {
        localModelDirectory = ""
    }

    func chooseLocalRuntimeLibDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择 libtranscribe 动态库目录"
        panel.message = "请选择包含 libtranscribe.dylib 与 libggml*.dylib 的文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let current = QwenASREngine.resolveLibraryDirectory(customDir: localRuntimeLibDirectory) {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        if panel.runModal() == .OK, let url = panel.url {
            localRuntimeLibDirectory = url.path
            if !isQwenRuntimeReady && (asrEngine == .qwen3Metal || asrEngine == .qwen3CPU) {
                asrEngine = .appleNative
            }
        }
    }

    func resetLocalRuntimeLibDirectory() {
        localRuntimeLibDirectory = ""
    }

    private var llmEndpoint: URL? { LLMTranslationConfig.endpoint(for: llmBaseURL) }

    private var llmConfiguration: LLMTranslationConfig? {
        llmEndpoint.map { LLMTranslationConfig(endpoint: $0, model: llmModel, apiKey: llmAPIKey) }
    }

    private var liveLLMConfiguration: LLMTranslationConfig? {
        translationEngine == .openAICompatible && !hasUnappliedLLMAddress ? llmConfiguration : nil
    }

    var hasUnappliedLLMAddress: Bool { llmBaseURLDraft != llmBaseURL }

    @discardableResult
    func applyLLMAddress() -> Bool {
        let address = llmBaseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.isEmpty || LLMTranslationConfig.endpoint(for: address) != nil else {
            llmTestStatus = "❌ 请输入 HTTPS 地址或本机 HTTP 地址"
            return false
        }
        llmBaseURL = address
        llmBaseURLDraft = address
        return true
    }

    private func loadLLMAPIKey() {
        llmAPIKey = ""
        llmCredentialError = nil
        guard let endpoint = llmEndpoint else { return }
        do {
            llmAPIKey = try llmCredentials.load(for: endpoint.absoluteString) ?? ""
        } catch {
            llmCredentialError = "无法读取此 API 地址的钥匙串密钥"
        }
    }

    private func migrateLegacyLLMAPIKey(from defaults: UserDefaults) {
        do {
            let account = LLMCredentialStore.unassignedAccount
            if let legacyKey = defaults.string(forKey: Keys.legacyLLMAPIKey) {
                if !legacyKey.isEmpty {
                    try llmCredentials.save(legacyKey, for: account)
                }
                defaults.removeObject(forKey: Keys.legacyLLMAPIKey)
            }
            hasUnassignedLLMAPIKey = try llmCredentials.load(for: account) != nil
        } catch {
            llmCredentialError = "无法迁移旧版 API 密钥，请检查钥匙串权限后重启"
        }
    }

    func updateLLMAPIKey(_ key: String) {
        guard !hasUnappliedLLMAddress, let endpoint = llmEndpoint else {
            llmCredentialError = "请先输入有效的 API 地址"
            return
        }
        do {
            try llmCredentials.save(key, for: endpoint.absoluteString)
            llmAPIKey = key
            resetTranslationContext()
            llmCredentialError = nil
        } catch {
            llmCredentialError = "无法将密钥保存到钥匙串"
        }
    }

    func useUnassignedLLMAPIKey() {
        guard !hasUnappliedLLMAddress, let endpoint = llmEndpoint, llmAPIKey.isEmpty else { return }
        let account = LLMCredentialStore.unassignedAccount
        do {
            if let key = try llmCredentials.load(for: account) {
                try llmCredentials.save(key, for: endpoint.absoluteString)
                llmAPIKey = key
                resetTranslationContext()
                try llmCredentials.save("", for: account)
            }
            hasUnassignedLLMAPIKey = false
            llmCredentialError = nil
        } catch {
            llmCredentialError = "无法将旧密钥关联到此 API 地址"
        }
    }

    func applyLLMPreset(_ preset: LLMProviderPreset) {
        if !preset.hostAndPath.isEmpty {
            llmBaseURL = preset.hostAndPath
            llmBaseURLDraft = preset.hostAndPath
        }
        llmModel = preset.defaultModel
        llmTestStatus = nil
    }

    func testLLMTranslation() {
        guard !isTestingLLM, applyLLMAddress() else { return }
        guard let config = llmConfiguration else {
            llmTestStatus = "❌ 请输入 HTTPS 地址或本机 HTTP 地址"
            return
        }
        isTestingLLM = true
        llmTestStatus = nil
        let target = targetLanguage
        let sample = target == .zh ? "That was a total game changer, honestly." : "这次优化把 GPU 占用直接降到了零。"
        let src: AppLanguage = target == .zh ? .en : .zh
        Task {
            defer { self.isTestingLLM = false }
            do {
                let res = try await llmTranslator.translate(text: sample, sourceLang: src, targetLang: target, config: config, recordHistory: false)
                guard !self.hasUnappliedLLMAddress, config == self.llmConfiguration else { return }
                self.llmTestStatus = String(format: "✅ %.0f ms · %@", res.latencyMs, res.text)
            } catch {
                guard !self.hasUnappliedLLMAddress, config == self.llmConfiguration else { return }
                self.llmTestStatus = "❌ \(error.localizedDescription)"
            }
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
        capturableApps = await ScreenCaptureHelper.fetchCapturableApps()
    }

    // MARK: Start / Stop Pipeline

    func toggleRunning() {
        if isRunning || restartTask != nil { stop() } else { start() }
    }

    func restartIfRunning() {
        guard isRunning else { return }
        stop()
        restartTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self.start()
        }
    }

    func start() {
        guard !isRunning else { return }
        restartTask?.cancel()
        restartTask = nil
        errorMessage = nil
        isRunning = true
        isSleeping = false
        isSilenceFaded = false
        if !isOverlayVisible { isOverlayVisible = true }

        confirmedSourceText = ""
        volatileSourceText = ""
        confirmedTranslatedText = ""
        volatileTranslatedText = ""
        lockedVolatileTranslatedPrefix = ""
        previousVolatileCandidate = ""
        lastVolatileRawTranslation = ""
        incompleteSentencePrefix = ""
        incompleteSentenceUpdatedAt = 0
        lastScores.removeAll()
        recentSnippets.removeAll()
        activeSourceLang = nil
        activeSwitchHoldCount = 0
        silenceGate.reset()

        statusText = "正在初始化原生语音引擎…"
        startupTask = Task {
            guard !Task.isCancelled else { return }
            await startPipeline()
            if !Task.isCancelled { startupTask = nil }
        }
    }

    func stop() {
        restartTask?.cancel()
        restartTask = nil
        startupTask?.cancel()
        startupTask = nil
        resetTranslationContext()
        isRunning = false
        isSleeping = false
        statusText = "已停止（按 ⌥⌘S 开始）"

        confirmedClearTask?.cancel()
        confirmedClearTask = nil
        confirmedHoldUntil = 0
        lockedVolatileTranslatedPrefix = ""
        previousVolatileCandidate = ""
        lastVolatileRawTranslation = ""
        incompleteSentencePrefix = ""
        incompleteSentenceUpdatedAt = 0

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
            scDelegate?.setForwarding(false)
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
            if (asrEngine == .qwen3CPU || asrEngine == .qwen3Metal) && isQwenRuntimeReady {
                let backend: QwenASREngine.ComputeBackend = (asrEngine == .qwen3CPU) ? .cpuStrict : .metalAuto
                try await startQwenPipeline(backend: backend)
                return
            }
            let candidates = candidateLanguagesForCurrentMode()
            let candidateSet = Set(candidates.map { $0.speechLocale.identifier(.bcp47) })

            // Release unused reserved locales so we never hit the 5-locale limit.
            let currentlyReserved = await AssetInventory.reservedLocales
            try Task.checkCancellation()
            for loc in currentlyReserved {
                if !candidateSet.contains(loc.identifier(.bcp47)) {
                    await AssetInventory.release(reservedLocale: loc)
                    try Task.checkCancellation()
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

                let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
                try Task.checkCancellation()
                if let req = request {
                    statusText = "正在下载 \(lang.displayName) 语音资源…"
                    try await req.downloadAndInstall()
                    try Task.checkCancellation()
                }

                let analyzer = SpeechAnalyzer(modules: [transcriber])
                let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
                try Task.checkCancellation()
                guard let bestFormat = format else { continue }
                let inputStream = broadcaster.register(targetFormat: bestFormat)
                try await analyzer.start(inputSequence: inputStream)
                if Task.isCancelled {
                    try? await analyzer.finalizeAndFinishThroughEndOfInput()
                    throw CancellationError()
                }
                self.analyzers.append(analyzer)

                let task = Task { [weak self] in
                    do {
                        for try await result in transcriber.results {
                            guard let self, !Task.isCancelled else { break }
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

            try Task.checkCancellation()
            refreshPermissionStatus()
            statusText = audioSource == .specificApp ? "正在监听指定应用音频…" : "实时监听中…"
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "启动失败：\(error.localizedDescription)"
            stop()
            statusText = "启动失败"
        }
    }

    private func startQwenPipeline(backend: QwenASREngine.ComputeBackend) async throws {
        let modeLabel = (backend == .cpuStrict) ? "零 GPU (CPU/AMX)" : "极速 Metal (VAD 门控)"
        statusText = "正在加载本地 Qwen3-ASR \(modeLabel) 模型…"
        let modelPath = QwenASREngine.resolveModelPath(customDir: localModelDirectory)
        let vadPath = QwenASREngine.resolveVADModelPath(customDir: localModelDirectory)
        let libDir = localRuntimeLibDirectory.isEmpty ? nil : localRuntimeLibDirectory
        let engine = try await Task.detached(priority: .userInitiated) {
            try QwenASREngine(modelPath: modelPath, vadModelPath: vadPath, libraryDir: libDir, backend: backend)
        }.value

        guard !Task.isCancelled else {
            engine.stop()
            throw CancellationError()
        }

        engine.onResult = { [weak self, weak engine] text, detectedLang, isFinal, latencyMs in
            Task { @MainActor in
                guard let self, let engine, self.qwenEngine === engine else { return }
                self.handleQwenASRResult(text: text, detectedLang: detectedLang, isFinal: isFinal, latencyMs: latencyMs)
            }
        }
        self.qwenEngine = engine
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

        try Task.checkCancellation()
        refreshPermissionStatus()
        let vadTag = engine.usingSileroVAD ? " + Silero VAD" : ""
        statusText = "Qwen3-ASR \(modeLabel)\(vadTag) 监听中…"
    }

    private func handleQwenASRResult(text: String, detectedLang: AppLanguage?, isFinal: Bool, latencyMs: Double) {
        guard isRunning else { return }
        lastASRLatencyMs = latencyMs

        let now = CFAbsoluteTimeGetCurrent()

        // Expire stale incomplete-sentence prefix after 2.4s of silence or once it's already long.
        // Promote any pending short fragment from the bottom slot to the top slot before starting a fresh sentence.
        if !incompleteSentencePrefix.isEmpty && ((now - incompleteSentenceUpdatedAt) > 2.4 || incompleteSentencePrefix.count > 75) {
            if !volatileSourceText.isEmpty {
                confirmedSourceText = volatileSourceText
                let promotedTranslation = lastVolatileRawTranslation.isEmpty ? volatileTranslatedText : lastVolatileRawTranslation
                if !promotedTranslation.isEmpty {
                    confirmedTranslatedText = promotedTranslation
                }
                volatileSourceText = ""
                volatileTranslatedText = ""
                resetVolatilePrefixStabilizer()
            }
            incompleteSentencePrefix = ""
        }

        let stitched = incompleteSentencePrefix.isEmpty ? text : Self.stitchClauses(incompleteSentencePrefix, text)
        let trimmed = trimToDisplayWindow(stitched, maxChars: Self.recommendedDisplayMaxChars(for: stitched))

        // Reject isolated 1-char/1-word noise pops BEFORE updating detectedLanguage,
        // so a stray noise hallucination (e.g. "是。" / "嗯。") cannot flip the language badge
        // or revert the previous finalized translation back to raw source text.
        if Self.isNoiseOrIsolatedFragment(trimmed) {
            if isFinal {
                confirmedClearTask?.cancel()
                confirmedClearTask = nil
                volatileSourceText = ""
                volatileTranslatedText = ""
                resetVolatilePrefixStabilizer()
                incompleteSentencePrefix = ""
                overlayController.adjustHeightIfNeeded()
            }
            return
        }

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
            if selectedLang == targetLanguage && !Self.scriptMatchesTarget(text: trimmed, target: targetLanguage) {
                selectedLang = Self.fallbackForeignLanguage(for: trimmed, excluding: targetLanguage)
            }
            if activeSourceLang != selectedLang {
                activeSourceLang = selectedLang
                detectedLanguage = selectedLang
                refreshTranslationConfiguration()
            }
        }

        lastTextActivityDate = Date()
        if isSilenceFaded { isSilenceFaded = false }

        if isFinal {
            confirmedClearTask?.cancel()
            confirmedClearTask = nil

            // Keep short fragments anchored in the bottom volatile slot while awaiting continuation
            // so the previous full sentence stays uninterrupted in the top slot.
            let isShortFragment = Self.isShortFragment(trimmed)
            if isShortFragment && trimmed.count < 40 {
                incompleteSentencePrefix = Self.stripTrailingPeriod(trimmed)
                incompleteSentenceUpdatedAt = now
                volatileSourceText = trimmed
                if selectedLang == targetLanguage {
                    volatileTranslatedText = Self.stripPrematureVolatilePeriod(trimmed)
                    overlayController.adjustHeightIfNeeded()
                } else {
                    scheduleVolatileTranslation(text: trimmed, sourceLang: selectedLang)
                }
                return
            }

            incompleteSentencePrefix = ""
            confirmedSourceText = trimmed
            volatileSourceText = ""
            resetVolatilePrefixStabilizer()
            let holdDuration = adaptiveHoldDuration(for: trimmed)
            confirmedHoldUntil = now + holdDuration
            if selectedLang == targetLanguage {
                confirmedTranslatedText = trimmed
                volatileTranslatedText = ""
                overlayController.adjustHeightIfNeeded()
            } else {
                translateConfirmed(text: trimmed, sourceLang: selectedLang)
            }
        } else {
            if Self.isNoiseOrIsolatedFragment(trimmed) {
                return
            }
            if trimmed == volatileSourceText && !volatileTranslatedText.isEmpty {
                return
            }
            // Keep the previous finalized sentence anchored in the top slot as context while the new sentence streams below.
            volatileSourceText = trimmed
            if selectedLang == targetLanguage {
                volatileTranslatedText = Self.stripPrematureVolatilePeriod(trimmed)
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
        let targetBundleID: String?
        if audioSource == .specificApp {
            guard !selectedAppBundleID.isEmpty else {
                throw NSError(domain: "LiveSubtitle", code: -3, userInfo: [NSLocalizedDescriptionKey: "请选择要监听的应用"])
            }
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: selectedAppBundleID).isEmpty else {
                throw NSError(domain: "LiveSubtitle", code: -4, userInfo: [NSLocalizedDescriptionKey: "所选应用未运行"])
            }
            targetBundleID = selectedAppBundleID
        } else {
            targetBundleID = nil
        }

        // Pure-audio Core Audio Process Taps (default when adaptiveContrast is off): zero video frames, zero purple screen-sharing icon.
        if !adaptiveContrast {
            let tap = CoreAudioTapCapture()
            do {
                try tap.start(
                    targetBundleID: targetBundleID,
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
        try Task.checkCancellation()
        guard let display = content.displays.first else {
            throw NSError(domain: "LiveSubtitle", code: -1, userInfo: [NSLocalizedDescriptionKey: "未检测到显示器"])
        }

        let filter: SCContentFilter
        if let targetBundleID {
            guard let matchedApp = content.applications.first(where: { $0.bundleIdentifier == targetBundleID }) else {
                throw NSError(domain: "LiveSubtitle", code: -4, userInfo: [NSLocalizedDescriptionKey: "屏幕录制无法访问所选应用"])
            }
            filter = SCContentFilter(display: display, including: [matchedApp], exceptingWindows: [])
        } else {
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
            onError: { [weak self] stream, err in
                Task { @MainActor in
                    guard let self, self.scStream === stream else { return }
                    self.errorMessage = "音频流中断：\(err.localizedDescription)"
                    self.stop()
                }
            }
        )
        delegate.updateNormalizedSampleRect(lastOverlayNormalizedRect)
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        let audioQueue = DispatchQueue(label: "com.livesubtitle.audio", qos: .userInteractive)
        let lumaQueue = DispatchQueue(label: "com.livesubtitle.luma", qos: .utility)

        try stream.addStreamOutput(delegate, type: .audio, sampleHandlerQueue: audioQueue)
        if adaptiveContrast {
            try stream.addStreamOutput(delegate, type: .screen, sampleHandlerQueue: lumaQueue)
        }
        self.scDelegate = delegate
        self.scStream = stream
        do {
            try await stream.startCapture()
            try Task.checkCancellation()
            delegate.setForwarding(true)
        } catch {
            if Task.isCancelled { try? await stream.stopCapture() }
            throw error
        }
    }

    private func startMicrophoneCapture(broadcaster: AudioBroadcaster?, onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) async throws {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        try Task.checkCancellation()
        refreshPermissionStatus()
        guard granted else {
            throw NSError(domain: "LiveSubtitle", code: -2, userInfo: [NSLocalizedDescriptionKey: "未授予麦克风权限"])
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

        let trimmed = trimToDisplayWindow(text, maxChars: Self.recommendedDisplayMaxChars(for: text))
        if isFinal {
            confirmedClearTask?.cancel()
            confirmedClearTask = nil
            if Self.isNoiseOrIsolatedFragment(trimmed) {
                volatileSourceText = ""
                volatileTranslatedText = ""
                resetVolatilePrefixStabilizer()
                overlayController.adjustHeightIfNeeded()
                return
            }
            confirmedSourceText = trimmed
            volatileSourceText = ""
            resetVolatilePrefixStabilizer()
            let holdDuration = adaptiveHoldDuration(for: trimmed)
            confirmedHoldUntil = CFAbsoluteTimeGetCurrent() + holdDuration
            if selectedLang == targetLanguage {
                confirmedTranslatedText = trimmed
                volatileTranslatedText = ""
                overlayController.adjustHeightIfNeeded()
            } else {
                translateConfirmed(text: trimmed, sourceLang: selectedLang)
            }
        } else {
            if Self.isNoiseOrIsolatedFragment(trimmed) {
                return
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

    private static func isMostlyCJK(_ text: String) -> Bool {
        let c = scriptCounts(in: text)
        return (c.han + c.kana + c.hangul) >= c.latin
    }

    private static func recommendedDisplayMaxChars(for text: String) -> Int {
        isMostlyCJK(text) ? 56 : 100
    }

    private static let isolatedNoiseWords: Set<String> = [
        "a", "an", "the", "it", "its", "it's", "is", "at", "et", "in", "on", "of", "to",
        "for", "and", "or", "but", "so", "uh", "um", "oh", "ah", "hm", "hmm", "er",
        "yes", "yeah", "no", "one", "two", "four", "well", "okay", "ok", "that", "this"
    ]

    private static let danglingTrailingWords: Set<String> = [
        "a", "an", "the", "of", "in", "on", "at", "to", "for", "with", "by", "from",
        "into", "about", "as", "and", "or", "but", "if", "when", "while", "that",
        "which", "who", "where", "is", "are", "was", "were", "be", "have", "has",
        "had", "will", "would", "can", "could", "should", "very", "most", "more",
        "right", "left", "this", "these", "those", "their", "your", "our", "its"
    ]

    /// Filters out 1-char CJK or standalone 1-word non-interrogative/non-exclamatory Latin pops
    /// (e.g. "是。", "四。", "Et.", "Often.", "Languages.") so they never overwrite a finalized sentence or pollute the next clause.
    private static func isNoiseOrIsolatedFragment(_ text: String) -> Bool {
        let rawTrimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        let stripped = rawTrimmed.trimmingCharacters(in: trimSet)
        guard !stripped.isEmpty else { return true }
        if isMostlyCJK(stripped) {
            return stripped.count <= 1
        }
        let words = stripped.split(whereSeparator: { $0.isWhitespace })
        guard words.count <= 1 else { return false }
        if let last = rawTrimmed.last, "?！!？".contains(last), stripped.count > 3 {
            return false
        }
        return true
    }

    private static func endsWithDanglingModifier(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !isMostlyCJK(t), !endsWithClauseOrTerminalPunctuation(t) else { return false }
        let words = t.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 2, let lastRaw = words.last else { return false }
        let last = String(lastRaw).lowercased().trimmingCharacters(in: .punctuationCharacters)
        return danglingTrailingWords.contains(last)
    }

    private static func isTinyInitialFragment(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        if isMostlyCJK(t) { return t.count < 4 }
        return t.split(whereSeparator: { $0.isWhitespace }).count < 3
    }

    private static func endsWithClauseOrTerminalPunctuation(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return false }
        return ",.;!?，。；！？、".contains(last)
    }

    private func adaptiveHoldDuration(for text: String) -> Double {
        if minConfirmedHoldSeconds <= 0.05 { return 0.45 }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let rate = Self.isMostlyCJK(trimmed) ? 13.0 : 18.0
        let computed = 0.9 + Double(trimmed.count) / rate
        return min(3.8, max(max(minConfirmedHoldSeconds, 1.0), computed))
    }

    private func scheduleConfirmedHoldExpiry(after delay: Double) {
        confirmedClearTask?.cancel()
        let delayNs = UInt64(max(0.1, delay) * 1_000_000_000)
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

    private func resetVolatilePrefixStabilizer() {
        lockedVolatileTranslatedPrefix = ""
        previousVolatileCandidate = ""
        lastVolatileRawTranslation = ""
    }

    /// Removes a premature trailing period (`。` / `.`) from still-streaming volatile drafts
    /// while preserving ellipses (`...` / `……`), abbreviations (`Mr.`, `U.S.`), and `?` / `!`.
    private static func stripPrematureVolatilePeriod(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return t }
        if t.hasSuffix("...") || t.hasSuffix("……") || t.hasSuffix("..") {
            return t
        }
        if let last = t.last, last == "。" {
            t.removeLast()
        } else if let last = t.last, last == "." {
            let lower = t.lowercased()
            let abbrevs = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "u.s.", "u.k.", "vs.", "etc.", "e.g.", "i.e."]
            if !abbrevs.contains(where: { lower.hasSuffix($0) }) {
                t.removeLast()
            }
        }
        return t
    }

    private func applyVolatileTranslation(_ newText: String) {
        let rawClipped = trimToDisplayWindow(newText, maxChars: Self.recommendedDisplayMaxChars(for: newText))
        lastVolatileRawTranslation = rawClipped
        let clipped = Self.stripPrematureVolatilePeriod(rawClipped)
        let prev = previousVolatileCandidate
        previousVolatileCandidate = clipped

        if prev.isEmpty {
            if !lockedVolatileTranslatedPrefix.isEmpty && !clipped.hasPrefix(lockedVolatileTranslatedPrefix) {
                lockedVolatileTranslatedPrefix = ""
            }
        } else {
            let agreed = Self.stableCommonPrefix(prev, clipped)
            if lockedVolatileTranslatedPrefix.isEmpty {
                lockedVolatileTranslatedPrefix = agreed
            } else if clipped.hasPrefix(lockedVolatileTranslatedPrefix) {
                if agreed.count > lockedVolatileTranslatedPrefix.count {
                    lockedVolatileTranslatedPrefix = agreed
                }
            } else {
                let shared = Self.stableCommonPrefix(lockedVolatileTranslatedPrefix, clipped)
                if shared.count * 2 >= lockedVolatileTranslatedPrefix.count {
                    lockedVolatileTranslatedPrefix = shared.count >= agreed.count ? shared : agreed
                } else {
                    lockedVolatileTranslatedPrefix = ""
                }
            }
        }
        volatileTranslatedText = clipped
    }

    private static func stableCommonPrefix(_ a: String, _ b: String) -> String {
        let prefix = String(zip(a, b).prefix(while: { $0 == $1 }).map { $0.0 })
        guard !prefix.isEmpty else { return "" }
        if isMostlyCJK(prefix) {
            return prefix
        }
        if a.count == prefix.count || b.count == prefix.count {
            return prefix
        }
        if let lastSpace = prefix.lastIndex(of: " ") {
            return String(prefix[...lastSpace])
        }
        return ""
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

    private func resetTranslationContext() {
        llmContextID = UUID()
        for task in confirmedLLMTasks.values { task.cancel() }
        confirmedLLMTasks.removeAll()
        volatileThrottleTask?.cancel()
        volatileThrottleTask = nil
        pendingVolatileTranslateTask?.cancel()
        pendingVolatileTranslateTask = nil
        queuedVolatileText = nil
        queuedVolatileSourceLang = nil
        lastTranslatedVolatileNorm = ""
        lockedVolatileTranslatedPrefix = ""
        previousVolatileCandidate = ""
        lastVolatileRawTranslation = ""
        isTranslatingVolatile = false
        pendingConfirmedText = nil
        translationConfig = nil
    }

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
        guard isRunning else { return }
        let contextID = llmContextID
        self.translationSession = session
        do {
            try await session.prepareTranslation()
        } catch {
            // Ignore
        }
        guard isRunning, !Task.isCancelled, contextID == llmContextID else { return }
        if let pendingC = pendingConfirmedText, !pendingC.isEmpty, liveLLMConfiguration == nil,
           let src = detectedLanguage {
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
        let config = liveLLMConfiguration
        let contextID = llmContextID

        if config == nil && !norm.isEmpty && norm == lastTranslatedVolatileNorm && !volatileTranslatedText.isEmpty {
            let sourceForFinal = lastVolatileRawTranslation.isEmpty ? volatileTranslatedText : lastVolatileRawTranslation
            let finalized = trimToDisplayWindow(sourceForFinal, maxChars: Self.recommendedDisplayMaxChars(for: sourceForFinal))
            confirmedTranslatedText = finalized
            volatileTranslatedText = ""
            resetVolatilePrefixStabilizer()
            lastTranslatedVolatileNorm = ""
            let hold = adaptiveHoldDuration(for: finalized)
            confirmedHoldUntil = CFAbsoluteTimeGetCurrent() + hold
            overlayController.adjustHeightIfNeeded()
            return
        }
        lastTranslatedVolatileNorm = ""

        if let config {
            if !volatileTranslatedText.isEmpty {
                let sourceForFinal = lastVolatileRawTranslation.isEmpty ? volatileTranslatedText : lastVolatileRawTranslation
                confirmedTranslatedText = sourceForFinal
                volatileTranslatedText = ""
                resetVolatilePrefixStabilizer()
                overlayController.adjustHeightIfNeeded()
            }
            let target = targetLanguage
            let requestID = UUID()
            confirmedLLMTasks[requestID] = Task {
                defer { self.confirmedLLMTasks.removeValue(forKey: requestID) }
                guard !Task.isCancelled, self.isRunning, contextID == self.llmContextID else { return }
                do {
                    let res = try await llmTranslator.translate(text: text, sourceLang: sourceLang, targetLang: target, config: config, contextID: contextID, recordHistory: true)
                    guard self.isRunning, contextID == self.llmContextID else { return }
                    if !res.text.isEmpty {
                        let finalized = self.trimToDisplayWindow(res.text, maxChars: Self.recommendedDisplayMaxChars(for: res.text))
                        self.confirmedTranslatedText = finalized
                        self.volatileTranslatedText = ""
                        self.resetVolatilePrefixStabilizer()
                        let hold = self.adaptiveHoldDuration(for: finalized)
                        self.confirmedHoldUntil = CFAbsoluteTimeGetCurrent() + hold
                        self.errorMessage = nil
                        self.overlayController.adjustHeightIfNeeded()
                    }
                } catch {
                    guard self.isRunning, contextID == self.llmContextID else { return }
                    let session = self.sessionFor(source: sourceLang, target: target)
                    if let fallback = try? await session.translate(text), self.isRunning, contextID == self.llmContextID {
                        let finalized = self.trimToDisplayWindow(fallback.targetText, maxChars: Self.recommendedDisplayMaxChars(for: fallback.targetText))
                        self.confirmedTranslatedText = finalized
                        self.volatileTranslatedText = ""
                        self.resetVolatilePrefixStabilizer()
                        let hold = self.adaptiveHoldDuration(for: finalized)
                        self.confirmedHoldUntil = CFAbsoluteTimeGetCurrent() + hold
                        self.overlayController.adjustHeightIfNeeded()
                    }
                }
            }
            return
        }

        let session = sessionFor(source: sourceLang, target: targetLanguage)
        self.translationSession = session
        Task {
            guard self.isRunning, contextID == self.llmContextID else { return }
            do {
                let response = try await session.translate(text)
                guard self.isRunning, contextID == self.llmContextID else { return }
                let finalized = self.trimToDisplayWindow(response.targetText, maxChars: Self.recommendedDisplayMaxChars(for: response.targetText))
                self.confirmedTranslatedText = finalized
                self.volatileTranslatedText = ""
                self.resetVolatilePrefixStabilizer()
                let hold = self.adaptiveHoldDuration(for: finalized)
                self.confirmedHoldUntil = CFAbsoluteTimeGetCurrent() + hold
                self.errorMessage = nil
                self.overlayController.adjustHeightIfNeeded()
            } catch {
                guard self.isRunning, contextID == self.llmContextID else { return }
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
        guard !Self.isNoiseOrIsolatedFragment(text) else { return }
        let norm = normalizedForDedup(text)
        guard !norm.isEmpty, norm != lastTranslatedVolatileNorm else { return }

        queuedVolatileText = text
        queuedVolatileSourceLang = sourceLang

        if isTranslatingVolatile { return }

        // Semantic micro-buffering:
        // 1) Hold tiny sentence starts for 220ms and drop them if they remain isolated noise.
        // 2) Hold dangling English modifiers (e.g. "at the right", "of the") for 380ms so the next content word lands first.
        // 3) Flush immediately at clause punctuation; pace steady updates at 160ms (Apple NMT) / 250ms (LLM).
        let useLLMVolatile = !llmHybridFastPreview && liveLLMConfiguration != nil
        let hasPunctuation = Self.endsWithClauseOrTerminalPunctuation(text)
        if volatileTranslatedText.isEmpty && Self.isTinyInitialFragment(text) && !hasPunctuation {
            volatileThrottleTask?.cancel()
            volatileThrottleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard let self, !Task.isCancelled, self.isRunning else { return }
                if let q = self.queuedVolatileText, Self.isNoiseOrIsolatedFragment(q) {
                    self.queuedVolatileText = nil
                    self.queuedVolatileSourceLang = nil
                    return
                }
                self.startVolatileTranslationLoop()
            }
            return
        }

        if !hasPunctuation && Self.endsWithDanglingModifier(text) {
            volatileThrottleTask?.cancel()
            volatileThrottleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 380_000_000)
                guard let self, !Task.isCancelled, self.isRunning else { return }
                self.startVolatileTranslationLoop()
            }
            return
        }

        let minInterval: CFAbsoluteTime = hasPunctuation ? 0.02 : (useLLMVolatile ? 0.25 : 0.16)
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

        let contextID = llmContextID
        isTranslatingVolatile = true
        pendingVolatileTranslateTask = Task {
            var currentText = initialText
            var currentLang = initialLang
            while !Task.isCancelled && self.isRunning && contextID == self.llmContextID {
                let norm = self.normalizedForDedup(currentText)
                if norm.isEmpty || norm == self.lastTranslatedVolatileNorm {
                    break
                }
                self.lastVolatileTranslateDispatchTime = CFAbsoluteTimeGetCurrent()
                let config = self.llmHybridFastPreview ? nil : self.liveLLMConfiguration
                if let config {
                    if let res = try? await self.llmTranslator.translate(text: currentText, sourceLang: currentLang, targetLang: self.targetLanguage, config: config, contextID: contextID, recordHistory: false),
                       !Task.isCancelled, self.isRunning, contextID == self.llmContextID, !res.text.isEmpty {
                        self.lastTranslatedVolatileNorm = norm
                        self.applyVolatileTranslation(res.text)
                        self.errorMessage = nil
                        self.overlayController.adjustHeightIfNeeded()
                    }
                } else {
                    let session = self.sessionFor(source: currentLang, target: self.targetLanguage)
                    self.translationSession = session
                    do {
                        let response = try await session.translate(currentText)
                        guard !Task.isCancelled, self.isRunning, contextID == self.llmContextID else { break }
                        self.lastTranslatedVolatileNorm = norm
                        self.applyVolatileTranslation(response.targetText)
                        self.errorMessage = nil
                        self.overlayController.adjustHeightIfNeeded()
                    } catch {
                        guard !Task.isCancelled, self.isRunning, contextID == self.llmContextID else { break }
                        if self.translationConfig == nil {
                            self.translationConfig = TranslationSession.Configuration(
                                source: currentLang.translationLanguage,
                                target: self.targetLanguage.translationLanguage
                            )
                        }
                    }
                }

                guard !Task.isCancelled, self.isRunning, contextID == self.llmContextID else { break }
                if let next = self.queuedVolatileText, let nextLang = self.queuedVolatileSourceLang {
                    self.queuedVolatileText = nil
                    self.queuedVolatileSourceLang = nil
                    let loopInterval: CFAbsoluteTime = config == nil ? 0.14 : 0.25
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
            if !Task.isCancelled, contextID == self.llmContextID {
                self.isTranslatingVolatile = false
            }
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
        win.title = "LiveSubtitle 偏好设置"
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
struct LiveSubtitleApp: App {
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
