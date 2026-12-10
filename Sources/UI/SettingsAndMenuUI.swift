import AppKit
import AVFoundation
import SwiftUI

// MARK: - Compact Control-Center Style Menu Bar Popover

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: SubtitleViewModel

    private var statusColor: Color {
        if !viewModel.isRunning { return .secondary.opacity(0.45) }
        return viewModel.isSleeping ? .orange : .green
    }

    private var compactStatusSubtitle: String {
        if !viewModel.isRunning { return "已停止 · 按 ⌥⌘S 开始" }
        if viewModel.isSleeping { return "静音休眠中 · 有声自动唤醒" }
        return viewModel.audioSource == .specificApp ? "正在监听指定应用音频" : "正在实时监听音频"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 1. Crisp Header + Circular Start/Stop Button
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text("LiveSubtitle")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(viewModel.asrEngine.shortLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.13), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(compactStatusSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 13)
                }

                Spacer(minLength: 4)

                Button {
                    viewModel.toggleRunning()
                } label: {
                    ZStack {
                        Circle()
                            .fill(viewModel.isRunning ? Color.red : Color.accentColor)
                            .frame(width: 30, height: 30)
                            .shadow(color: (viewModel.isRunning ? Color.red : Color.accentColor).opacity(0.28), radius: 5, x: 0, y: 2)
                        Image(systemName: viewModel.isRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: viewModel.isRunning ? 0 : 0.8)
                    }
                }
                .buttonStyle(.plain)
                .help(viewModel.isRunning ? "停止监听 (⌥⌘S)" : "开始监听 (⌥⌘S)")
            }

            if let err = viewModel.errorMessage {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            // 2. Unified Control Card (Language Icons + Display Mode + Edge-to-Edge Audio Source)
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    // Paired Language Selector Pill
                    HStack(spacing: 2) {
                        Menu {
                            ForEach(SourceLanguageMode.allChoices) { mode in
                                Button {
                                    viewModel.sourceMode = mode
                                } label: {
                                    Text("\(mode.compactIcon)  \(mode.displayName)")
                                }
                            }
                        } label: {
                            Text(viewModel.sourceMode.compactIcon)
                                .font(.system(size: 14.5))
                                .frame(width: 28, height: 24)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("源语言：\(viewModel.sourceMode.displayName)")

                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.8))

                        Menu {
                            ForEach(AppLanguage.allCases) { lang in
                                Button {
                                    viewModel.targetLanguage = lang
                                } label: {
                                    Text("\(lang.flagEmoji)  \(lang.displayName)")
                                }
                            }
                        } label: {
                            Text(viewModel.targetLanguage.flagEmoji)
                                .font(.system(size: 14.5))
                                .frame(width: 28, height: 24)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("目标语言：\(viewModel.targetLanguage.displayName)")
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    )

                    Spacer(minLength: 4)

                    // Single 3-Way Display Mode Button (译文 / 双语 / 原文)
                    Button {
                        viewModel.cycleDisplayMode()
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: viewModel.displayMode.iconName)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(viewModel.displayMode.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(viewModel.displayMode != .translated ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.055))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(viewModel.displayMode != .translated ? Color.accentColor.opacity(0.40) : Color.clear, lineWidth: 0.7)
                        )
                        .foregroundStyle(viewModel.displayMode != .translated ? Color.accentColor : Color.primary.opacity(0.88))
                    }
                    .buttonStyle(.plain)
                    .help("点击切换显示模式：译文 / 双语 / 原文 (⌥⌘B)")
                }

                // Full-Width Custom Segmented Audio Source Selector
                HStack(spacing: 2) {
                    ForEach(AudioSourceMode.allCases) { mode in
                        let active = viewModel.audioSource == mode
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                viewModel.audioSource = mode
                            }
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? Color.accentColor : Color.clear)
                                )
                                .foregroundStyle(active ? Color.white : Color.primary.opacity(0.78))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )

                if viewModel.audioSource == .specificApp {
                    HStack(spacing: 5) {
                        Picker("", selection: $viewModel.selectedAppBundleID) {
                            Text("请选择应用").tag("")
                            if !viewModel.selectedAppBundleID.isEmpty,
                               !viewModel.capturableApps.contains(where: { $0.bundleID == viewModel.selectedAppBundleID }) {
                                Text("所选应用未运行").tag(viewModel.selectedAppBundleID)
                            }
                            ForEach(viewModel.capturableApps) { app in
                                Text(app.name).tag(app.bundleID)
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
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.6)
                    )
            )

            // 3. Unified Scene Presets Row
            HStack(spacing: 5) {
                ForEach(ScenePreset.allCases) { preset in
                    let selected = viewModel.activePreset == preset
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            viewModel.applyPreset(preset)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: preset.iconName)
                                .font(.system(size: 10.5, weight: .medium))
                            Text(preset.rawValue)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor.opacity(0.40) : Color.clear, lineWidth: 0.7)
                        )
                        .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.78))
                    }
                    .buttonStyle(.plain)
                }
            }

            // 4. Clean Minimal Footer
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.6)

            HStack {
                Button {
                    AppDelegate.shared?.openSettingsWindow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 11))
                        Text("偏好设置…")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.primary.opacity(0.82))
                }
                .buttonStyle(.plain)

                Spacer()

                Button("退出") {
                    viewModel.stop()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .padding(12)
        .frame(width: 274)
    }
}

// MARK: - Modern macOS Pro-App Settings Window (Seamless Split + Bento Grid)

enum SettingsSection: String, CaseIterable, Identifiable {
    case appearance = "字幕外观"
    case engineAndTranslation = "引擎与翻译"
    case interaction = "交互与停靠"
    case permissionsAndHotkeys = "快捷与权限"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .appearance: return "captions.bubble.fill"
        case .engineAndTranslation: return "cpu.fill"
        case .interaction: return "slider.horizontal.below.rectangle"
        case .permissionsAndHotkeys: return "command"
        }
    }

    var subtitle: String {
        switch self {
        case .appearance: return "字号、底衬与预览"
        case .engineAndTranslation: return "语种、ASR 与译文"
        case .interaction: return "停靠、穿透与节奏"
        case .permissionsAndHotkeys: return "热键与音频权限"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var viewModel: SubtitleViewModel

    var body: some View {
        HStack(spacing: 0) {
            sidebarRail
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            detailCanvas
        }
        .frame(width: 764, height: 516)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            viewModel.refreshPermissionStatus()
        }
    }

    // MARK: Seamless Translucent Sidebar Rail (Clean Single-Line macOS Pro Style)

    private var sidebarRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact App Brand Header (Clears macOS Traffic Lights, Never Wraps)
            HStack(spacing: 8) {
                if let appIcon = NSApp.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 26, height: 26)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("LiveSubtitle")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text("v2.4")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 38)
            .padding(.bottom, 16)

            // Crisp Single-Line Navigation Items (Zero Redundant Subtitle Noise)
            VStack(spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    let active = viewModel.selectedSettingsSection == section
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            viewModel.selectedSettingsSection = section
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: section.iconName)
                                .font(.system(size: 13, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                                .frame(width: 18, alignment: .center)
                            Text(section.rawValue)
                                .font(.system(size: 13, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.80))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? Color.accentColor.opacity(0.12) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Minimal Live Status Footer with Circular Play/Stop Control
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.6)
                .padding(.horizontal, 12)

            HStack(spacing: 7) {
                Circle()
                    .fill(viewModel.isRunning ? (viewModel.isSleeping ? Color.orange : Color.green) : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(viewModel.isRunning ? (viewModel.isSleeping ? "休眠中" : "监听中") : "已停止")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    viewModel.toggleRunning()
                } label: {
                    ZStack {
                        Circle()
                            .fill(viewModel.isRunning ? Color.red : Color.accentColor)
                            .frame(width: 24, height: 24)
                        Image(systemName: viewModel.isRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: viewModel.isRunning ? 0 : 0.7)
                    }
                }
                .buttonStyle(.plain)
                .help(viewModel.isRunning ? "停止监听 (⌥⌘S)" : "开始监听 (⌥⌘S)")
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
        }
        .frame(width: 162)
        .background(.ultraThinMaterial)
    }

    // MARK: Detail Content Canvas

    private var detailCanvas: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                switch viewModel.selectedSettingsSection {
                case .appearance:
                    appearancePage
                case .engineAndTranslation:
                    engineAndTranslationPage
                case .interaction:
                    interactionPage
                case .permissionsAndHotkeys:
                    permissionsAndHotkeysPage
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Page 1 — Appearance (Cinema Stage + 2-Column Bento)

    private var appearancePage: some View {
        VStack(alignment: .leading, spacing: 13) {
            pageHeader(title: "字幕外观", subtitle: "实时同步预览，调整即生效") {
                Button("恢复默认") {
                    viewModel.resetToScreenshotDefaults()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // Cinema Live Preview Stage
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.055, green: 0.070, blue: 0.115),
                        Color(red: 0.105, green: 0.095, blue: 0.165),
                        Color(red: 0.040, green: 0.048, blue: 0.075)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    colors: [Color.accentColor.opacity(0.20), Color.clear],
                    center: .top,
                    startRadius: 8,
                    endRadius: 200
                )

                VStack(spacing: 0) {
                    HStack {
                        HStack(spacing: 5) {
                            Circle().fill(Color.green.opacity(0.9)).frame(width: 5.5, height: 5.5)
                            Text("\(viewModel.subtitleFont.rawValue) · \(Int(viewModel.fontSize))pt · \(Int(viewModel.maxSubtitleWidth))pt · \(Int(viewModel.backgroundOpacity * 100))%")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())

                        Spacer()

                        Picker("", selection: $viewModel.displayMode) {
                            ForEach(SubtitleDisplayMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.mini)
                        .frame(width: 132)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 9)

                    Spacer(minLength: 6)

                    let previewMaxWidth: CGFloat = {
                        let ratio = max(0, min(1, (viewModel.maxSubtitleWidth - 320) / (960 - 320)))
                        return 220 + CGFloat(ratio) * 300
                    }()

                    VStack(spacing: 3) {
                        if viewModel.displayMode == .bilingual {
                            Text("So I just wanted to ask if this feels much smoother to follow as captions wrap.")
                                .font(viewModel.subtitleFont.makeFont(size: max(11.5, viewModel.fontSize - 4), weight: .regular))
                                .foregroundStyle(Color.white.opacity(0.75))
                                .multilineTextAlignment(.center)
                        }
                        Text(viewModel.displayMode == .sourceOnly
                             ? "So I just wanted to ask if this feels much smoother to follow as captions wrap."
                             : "所以，我只是想问问这样一整句连贯显示，在调整单行最大宽度时折行是不是顺畅多了。")
                            .font(viewModel.subtitleFont.makeFont(size: viewModel.fontSize, weight: .medium))
                            .foregroundStyle(Color(red: 0.965, green: 0.965, blue: 0.949))
                            .multilineTextAlignment(.center)
                            .lineSpacing(CGFloat(viewModel.fontSize) * 0.25)
                            .shadow(color: .black.opacity(0.9), radius: 1.4, x: 0, y: 1)
                    }
                    .padding(.horizontal, viewModel.textHuggingBackdrop ? 14 : 20)
                    .padding(.vertical, viewModel.textHuggingBackdrop ? 7 : 9)
                    .frame(maxWidth: viewModel.textHuggingBackdrop ? nil : previewMaxWidth)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(viewModel.backgroundOpacity))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(viewModel.backgroundOpacity > 0.2 ? 0.11 : 0), lineWidth: 0.5)
                            )
                    )
                    .frame(maxWidth: previewMaxWidth)
                    .padding(.bottom, 13)
                    .padding(.horizontal, 14)
                }
            }
            .frame(height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
            )

            // 2-Column Bento Controls (Zero Scroll)
            HStack(alignment: .top, spacing: 12) {
                bentoCard(title: "排版与尺寸") {
                    HStack {
                        Text("字体")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Picker("", selection: $viewModel.subtitleFont) {
                            ForEach(SubtitleFontFamily.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 156)
                    }
                    .padding(.vertical, 6)

                    hairlineDivider

                    stackedSliderRow(
                        title: "字号",
                        valueLabel: "\(Int(viewModel.fontSize)) pt",
                        value: $viewModel.fontSize,
                        range: 14...46,
                        step: 1
                    )

                    hairlineDivider

                    stackedSliderRow(
                        title: "单行最大宽度",
                        valueLabel: "\(Int(viewModel.maxSubtitleWidth)) pt",
                        value: $viewModel.maxSubtitleWidth,
                        range: 320...960,
                        step: 20
                    )

                    hairlineDivider

                    stackedSliderRow(
                        title: "底衬不透明度",
                        valueLabel: "\(Int(viewModel.backgroundOpacity * 100))%",
                        value: $viewModel.backgroundOpacity,
                        range: 0...0.80,
                        step: 0.02
                    )
                }

                bentoCard(title: "场景与沉浸") {
                    // Quick Scene Preset Strip
                    HStack(spacing: 6) {
                        ForEach(ScenePreset.allCases) { preset in
                            let selected = viewModel.activePreset == preset
                            Button {
                                viewModel.applyPreset(preset)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: preset.iconName)
                                        .font(.system(size: 10.5))
                                    Text(preset.rawValue)
                                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.045))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 0.8)
                                )
                                .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)

                    hairlineDivider

                    denseToggleRow(
                        title: "贴字紧贴底衬",
                        subtitle: "宽度随内容自适应，去多余黑条",
                        isOn: $viewModel.textHuggingBackdrop
                    )

                    hairlineDivider

                    denseToggleRow(
                        title: "自动适应高度",
                        subtitle: "多行自动生长，不截断译文",
                        isOn: $viewModel.autoAdjustHeight
                    )

                    hairlineDivider

                    denseToggleRow(
                        title: "明暗自适应对比度",
                        subtitle: "开启后将显示系统紫色共享图标",
                        isOn: $viewModel.adaptiveContrast
                    )
                }
            }
        }
    }

    // MARK: Page 2 — Engine & Translation (High-Density Pro Dashboard)

    private var engineAndTranslationPage: some View {
        VStack(alignment: .leading, spacing: 13) {
            pageHeader(title: "引擎与翻译", subtitle: "语言路由、语音识别与译文后端") {
                let ready = viewModel.isQwenRuntimeReady
                let vadOK = viewModel.isQwenVADAvailable
                let badgeText: String = {
                    if ready { return vadOK ? "Qwen3 + VAD 就绪" : "Qwen3 就绪" }
                    if !viewModel.isQwenLibraryAvailable { return "缺少动态库 · Apple 引擎" }
                    return "未选模型 · Apple 引擎"
                }()
                HStack(spacing: 5) {
                    Circle().fill(ready ? Color.green : Color.orange).frame(width: 6, height: 6)
                    Text(badgeText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.045), in: Capsule())
            }

            // Compact Language & Audio Source Bar
            bentoCard(title: "语言与音频源") {
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Picker("", selection: $viewModel.sourceMode) {
                            ForEach(SourceLanguageMode.allChoices) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 112)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Picker("", selection: $viewModel.targetLanguage) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 96)
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.09))
                        .frame(width: 1, height: 18)

                    Picker("", selection: $viewModel.audioSource) {
                        ForEach(AudioSourceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                }
                .padding(.vertical, 8)

                if viewModel.audioSource == .specificApp {
                    hairlineDivider
                    HStack(spacing: 8) {
                        Text("目标应用")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $viewModel.selectedAppBundleID) {
                            Text("请选择应用").tag("")
                            if !viewModel.selectedAppBundleID.isEmpty,
                               !viewModel.capturableApps.contains(where: { $0.bundleID == viewModel.selectedAppBundleID }) {
                                Text("所选应用未运行").tag(viewModel.selectedAppBundleID)
                            }
                            ForEach(viewModel.capturableApps) { app in
                                Text(app.name).tag(app.bundleID)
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
                    }
                    .padding(.vertical, 7)
                }
            }

            // 3-Column Visual ASR Engine Selector
            VStack(alignment: .leading, spacing: 6) {
                sectionEyebrow("语音识别引擎 (ASR)")

                HStack(spacing: 10) {
                    ForEach(ASREngineMode.allCases) { mode in
                        let selected = viewModel.asrEngine == mode
                        let qwenMissing = (mode == .qwen3CPU || mode == .qwen3Metal) && !viewModel.isQwenRuntimeReady
                        Button {
                            if !qwenMissing { viewModel.asrEngine = mode }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(mode.hardwareBadge)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            (mode == .qwen3Metal ? Color.accentColor : Color.green).opacity(0.14),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(mode == .qwen3Metal ? Color.accentColor : .green)
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.35))
                                }

                                Text(mode.shortLabel)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)

                                Text(asrCardSummary(for: mode))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.032))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: selected ? 1.3 : 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(qwenMissing)
                        .opacity(qwenMissing ? 0.45 : 1.0)
                    }
                }
            }

            // Local Offline Resource Paths (Models & Runtime Dylibs)
            bentoCard(title: "本地离线资源（Qwen3-ASR 可选）") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.isQwenModelAvailable ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text("模型目录")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 56, alignment: .leading)
                    Text(viewModel.effectiveModelsDirectoryDisplay)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !viewModel.localModelDirectory.isEmpty {
                        Button("重置") { viewModel.resetLocalModelDirectory() }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Button("选择…") { viewModel.chooseLocalModelDirectory() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.vertical, 7)

                hairlineDivider

                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.isQwenLibraryAvailable ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text("动态库")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 56, alignment: .leading)
                    Text(viewModel.effectiveRuntimeLibDisplay)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !viewModel.localRuntimeLibDirectory.isEmpty {
                        Button("重置") { viewModel.resetLocalRuntimeLibDirectory() }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Button("选择…") { viewModel.chooseLocalRuntimeLibDirectory() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.vertical, 7)
            }

            // Translation Engine Card
            bentoCard(title: "翻译引擎") {
                VStack(alignment: .leading, spacing: 9) {
                    Picker("", selection: $viewModel.translationEngine) {
                        ForEach(TranslationEngineMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)

                    if viewModel.translationEngine == .appleOffline {
                        HStack(spacing: 8) {
                            metricChip(icon: "bolt.fill", title: "延迟", value: "~25 ms")
                            metricChip(icon: "cpu", title: "GPU 占用", value: "0% (ANE)")
                            metricChip(icon: "lock.shield", title: "隐私", value: "完全本地离线")
                        }
                    } else {
                        // Compact 2-Column LLM Config
                        HStack(spacing: 5) {
                            ForEach(LLMProviderPreset.allCases) { preset in
                                Button {
                                    viewModel.applyLLMPreset(preset)
                                } label: {
                                    Text(preset.rawValue.replacingOccurrences(of: "本地 ", with: ""))
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("API 地址").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                TextField("localhost:8080/v1", text: $viewModel.llmBaseURLDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit { viewModel.applyLLMAddress() }
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("模型名称").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                TextField("HY-MT2-1.8B", text: $viewModel.llmModel)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                            }
                            .frame(width: 176)
                        }

                        HStack(spacing: 8) {
                            SecureField("API 密钥（本地模型可留空）", text: Binding(
                                get: { viewModel.hasUnappliedLLMAddress ? "" : viewModel.llmAPIKey },
                                set: { viewModel.updateLLMAPIKey($0) }
                            ))
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .disabled(viewModel.hasUnappliedLLMAddress)

                            if viewModel.hasUnappliedLLMAddress {
                                Button("应用地址") { viewModel.applyLLMAddress() }
                                    .controlSize(.small)
                            } else if viewModel.hasUnassignedLLMAPIKey && viewModel.llmAPIKey.isEmpty {
                                Button("使用旧密钥") { viewModel.useUnassignedLLMAPIKey() }
                                    .controlSize(.small)
                            }

                            Button {
                                viewModel.testLLMTranslation()
                            } label: {
                                if viewModel.isTestingLLM {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text("测试连通")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(viewModel.isTestingLLM)
                        }

                        if let error = viewModel.llmCredentialError {
                            Text(error)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.red)
                        }
                        Text("翻译时会将字幕原文及最近两句原文和译文发送到此 API。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        HStack {
                            Toggle("混合加速：Apple 离线草稿预览 + LLM 定稿润色", isOn: $viewModel.llmHybridFastPreview)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .font(.system(size: 11.5))
                            Spacer()
                            if let status = viewModel.llmTestStatus {
                                Text(status)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(status.hasPrefix("✅") ? .green : .red)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .padding(.vertical, 9)
            }
        }
    }

    private func asrCardSummary(for mode: ASREngineMode) -> String {
        switch mode {
        case .qwen3Metal:
            return "多语种精度高，VAD 静音门控，日常混听首选"
        case .qwen3CPU:
            return "全程 0% GPU，适合游戏或剪辑时零显存抢占"
        case .appleNative:
            return "真流式 ANE 推理，最省电，适合固定单语种"
        }
    }

    // MARK: Page 3 — Interaction & Docking (Mini-Desktop + 2-Column Bento)

    private var interactionPage: some View {
        VStack(alignment: .leading, spacing: 13) {
            pageHeader(title: "交互与停靠", subtitle: "停靠位、穿透手势与字幕停留节奏") {
                Button("重置字幕位置") {
                    viewModel.resetOverlayPosition()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // 3-Column Mini-Desktop Dock Selector
            VStack(alignment: .leading, spacing: 6) {
                sectionEyebrow("屏幕停靠位置")
                HStack(spacing: 10) {
                    ForEach(DockPosition.allCases) { dock in
                        let selected = viewModel.dockPosition == dock
                        Button {
                            viewModel.dockPosition = dock
                        } label: {
                            VStack(spacing: 7) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [Color(red: 0.12, green: 0.15, blue: 0.22), Color(red: 0.08, green: 0.09, blue: 0.14)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(height: 68)

                                    VStack(spacing: 0) {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.14))
                                            .frame(height: 5)
                                        VStack {
                                            if dock == .top {
                                                dockPreviewBar(active: selected)
                                                Spacer()
                                            } else if dock == .aboveBuiltInSub {
                                                Spacer()
                                                dockPreviewBar(active: selected)
                                                Spacer().frame(height: 15)
                                            } else {
                                                Spacer()
                                                dockPreviewBar(active: selected)
                                            }
                                        }
                                        .padding(7)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
                                )

                                HStack(spacing: 4) {
                                    if selected {
                                        Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                                    }
                                    Text(dock.rawValue)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.032))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: selected ? 1.3 : 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 2-Column Bento Controls
            HStack(alignment: .top, spacing: 12) {
                bentoCard(title: "鼠标与避让") {
                    denseToggleRow(
                        title: "默认鼠标穿透",
                        subtitle: "悬停字幕区按住 ⌘ 瞬时操作与拖动",
                        isOn: $viewModel.clickThrough
                    )

                    hairlineDivider

                    denseToggleRow(
                        title: "底部进度条避让",
                        subtitle: "鼠标靠近屏幕最底端时字幕自动上移",
                        isOn: $viewModel.avoidBottomPlayerBar
                    )

                    hairlineDivider

                    HStack(spacing: 7) {
                        Image(systemName: "hand.draw")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.accentColor)
                        Text("拖动任意字幕区域即可自由定位，按显示器独立记忆。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 9)
                }

                bentoCard(title: "阅读节奏与节能") {
                    stackedSliderRow(
                        title: "完整句停留时长",
                        valueLabel: viewModel.minConfirmedHoldSeconds <= 0 ? "立即" : String(format: "%.1f 秒", viewModel.minConfirmedHoldSeconds),
                        value: $viewModel.minConfirmedHoldSeconds,
                        range: 0...4,
                        step: 0.5
                    )

                    hairlineDivider

                    stackedSliderRow(
                        title: "静音自动淡出",
                        valueLabel: viewModel.silenceFadeSeconds <= 0 ? "不淡出" : "\(Int(viewModel.silenceFadeSeconds)) 秒",
                        value: $viewModel.silenceFadeSeconds,
                        range: 0...12,
                        step: 1
                    )

                    hairlineDivider

                    denseToggleRow(
                        title: "静音 10 秒休眠引擎",
                        subtitle: "无声时暂停推理，检测到人声毫秒唤醒",
                        isOn: $viewModel.enableEnergySleep
                    )
                }
            }
        }
    }

    // MARK: Page 4 — Hotkeys & Permissions (2-Column Keycap Matrix + Side-by-Side Cards)

    private var permissionsAndHotkeysPage: some View {
        VStack(alignment: .leading, spacing: 13) {
            pageHeader(title: "快捷与权限", subtitle: "全屏播放器与任意桌面均可用的全局热键") {
                Button {
                    viewModel.refreshPermissionStatus()
                } label: {
                    Label("刷新权限", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // 2-Column Tactile Keycap Matrix
            VStack(alignment: .leading, spacing: 6) {
                sectionEyebrow("全局快捷键")

                let hotkeyItems: [(title: String, keys: String)] =
                    GlobalHotkeyAction.allCases.map { ($0.title, $0.shortcutLabel) } +
                    [("悬停临时呼出工具栏与拖动", "⌘")]

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                    ForEach(Array(hotkeyItems.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            Text(item.title)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            keycapSequence(item.keys)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.032))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
                                )
                        )
                    }
                }
            }

            // Side-by-Side Permission Cards
            VStack(alignment: .leading, spacing: 6) {
                sectionEyebrow("系统权限状态")

                HStack(spacing: 10) {
                    permissionCard(
                        title: "系统音频捕获",
                        granted: viewModel.hasScreenCapturePermission,
                        statusLine: viewModel.hasScreenCapturePermission
                            ? "已授权 · 默认 Core Audio Tap 纯音频捕获（无紫色图标）"
                            : "未授权 · 捕获系统或指定应用音频需要开启",
                        action: { viewModel.openScreenRecordingSettings() }
                    )

                    let micOK = viewModel.micPermissionStatus == .authorized
                    permissionCard(
                        title: "麦克风权限",
                        granted: micOK,
                        statusLine: micOK
                            ? "已授权 · 可随时切换至麦克风现场收音"
                            : "未授权 · 仅在切换至麦克风音频源时需要",
                        action: { viewModel.openMicrophoneSettings() }
                    )
                }
            }
        }
    }

    // MARK: Refined Reusable Design Components

    private func pageHeader<Trailing: View>(title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
        .padding(.bottom, 2)
    }

    private func sectionEyebrow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }

    private func bentoCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionEyebrow(title)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(0.032))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
                    )
            )
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 0.7)
    }

    private func stackedSliderRow(title: String, valueLabel: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(valueLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.10), in: Capsule())
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.mini)
        }
        .padding(.vertical, 7)
    }

    private func denseToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.vertical, 8)
    }

    private func metricChip(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.065), lineWidth: 0.6)
                )
        )
    }

    private func permissionCard(title: String, granted: Bool, statusLine: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(granted ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                Spacer()
                Button("前往设置", action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            Text(statusLine)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.032))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
                )
        )
    }

    private func dockPreviewBar(active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(active ? Color.accentColor : Color.white.opacity(0.45))
            .frame(width: 58, height: 7.5)
            .shadow(color: active ? Color.accentColor.opacity(0.55) : .clear, radius: 4, x: 0, y: 0)
    }

    private func keycapSequence(_ shortcut: String) -> some View {
        HStack(spacing: 2.5) {
            ForEach(Array(shortcut.enumerated()), id: \.offset) { _, ch in
                Text(String(ch))
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.86))
                    .frame(minWidth: 20, minHeight: 19)
                    .padding(.horizontal, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7)
                            )
                            .shadow(color: .black.opacity(0.07), radius: 0.5, x: 0, y: 1)
                    )
            }
        }
    }
}
