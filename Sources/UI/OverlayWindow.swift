import AppKit
import SwiftUI
import Translation

// MARK: - Full-Surface Drag Overlay (Leaves 7pt Edges for Resize & Top Bar for HUD Buttons)

final class DragCatcherView: NSView {
    var shouldPassThroughTopToolbar: () -> Bool = { false }
    var onDragStateChanged: ((Bool) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let inner = bounds.insetBy(dx: 7, dy: 7)
        guard inner.contains(point) else { return nil }
        // Toolbar is anchored at the bottom (AppKit y=0 is bottom); pass through bottom 48pt for HUD button clicks.
        if shouldPassThroughTopToolbar() && point.y <= 48 {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        onDragStateChanged?(true)
        window?.performDrag(with: event)
        onDragStateChanged?(false)
    }

    override func resetCursorRects() {
        let dragRect = bounds.insetBy(dx: 7, dy: 7)
        addCursorRect(dragRect, cursor: .openHand)
    }
}

final class DragOverlayContainerView: NSView {
    let hostingView: NSHostingView<AnyView>
    let dragCatcher: DragCatcherView

    init(
        rootView: AnyView,
        shouldPassThroughTopToolbar: @escaping () -> Bool,
        onDragStateChanged: @escaping (Bool) -> Void
    ) {
        self.hostingView = NSHostingView(rootView: rootView)
        self.hostingView.sizingOptions = []
        self.dragCatcher = DragCatcherView()
        self.dragCatcher.shouldPassThroughTopToolbar = shouldPassThroughTopToolbar
        self.dragCatcher.onDragStateChanged = onDragStateChanged
        super.init(frame: .zero)

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        dragCatcher.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        addSubview(dragCatcher)

        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),

            dragCatcher.leadingAnchor.constraint(equalTo: leadingAnchor),
            dragCatcher.trailingAnchor.constraint(equalTo: trailingAnchor),
            dragCatcher.topAnchor.constraint(equalTo: topAnchor),
            dragCatcher.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Overlay Window Controller (Multi-Monitor Memory, Command Takeover, Player-Bar Avoidance)

@MainActor
final class OverlayWindowController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var viewModel: SubtitleViewModel?
    private var openSettingsAction: (() -> Void)?

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var avoidanceTimer: Timer?

    private var restingFrame: NSRect = .zero
    private var isAvoidingPlayerBar: Bool = false
    private var isProgrammaticFrameChange: Bool = false
    private var isUserDragging: Bool = false
    private var isUserResizing: Bool = false
    private var isSyncingWidthFromPanel: Bool = false
    private var isRawCommandHeld: Bool = false
    private var lastManualMoveTime: Date = .distantPast
    private var lastLayoutSignature: String = ""

    func show(viewModel: SubtitleViewModel, openSettings: @escaping () -> Void) {
        self.viewModel = viewModel
        self.openSettingsAction = openSettings

        if let existing = panel {
            existing.orderFrontRegardless()
            updateMouseInteractivity()
            return
        }

        let screen = NSScreen.main ?? NSScreen.screens.first
        let initialFrame = loadSavedFrame(for: screen) ?? defaultFrame(for: screen, dock: viewModel.dockPosition)
        restingFrame = initialFrame

        let panel = NSPanel(
            contentRect: initialFrame,
            styleMask: [.nonactivatingPanel, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 340, height: 64)
        panel.maxSize = NSSize(width: 1600, height: 420)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self

        let rootView = AnyView(
            SubtitleOverlayView(viewModel: viewModel, openSettings: openSettings)
        )
        let container = DragOverlayContainerView(
            rootView: rootView,
            shouldPassThroughTopToolbar: { [weak viewModel] in
                guard let vm = viewModel else { return false }
                return vm.isCommandPressed || !vm.clickThrough
            },
            onDragStateChanged: { [weak self] dragging in
                Task { @MainActor in
                    guard let self, let panel = self.panel else { return }
                    self.isUserDragging = dragging
                    self.isAvoidingPlayerBar = false
                    self.isProgrammaticFrameChange = false
                    if !dragging {
                        self.restingFrame = panel.frame
                        self.lastManualMoveTime = Date()
                        self.saveFrame(panel.frame, for: panel.screen)
                        self.reportNormalizedRect()
                        self.evaluateCommandTakeover()
                    }
                }
            }
        )
        panel.contentView = container
        panel.orderFrontRegardless()
        self.panel = panel

        syncWidthForMaxSubtitleWidth(expandOnly: true)
        updateMouseInteractivity()
        reportNormalizedRect()
        installCommandKeyMonitors()
        startPlayerBarAvoidanceTimer()
    }

    func setOverlayVisible(_ visible: Bool) {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = visible ? 1.0 : 0.0
        }
        updateMouseInteractivity()
    }

    func updateMouseInteractivity() {
        guard let panel, let vm = viewModel else { return }
        if !vm.isOverlayVisible {
            panel.ignoresMouseEvents = true
            return
        }
        // Command key temporarily overrides click-through so user can drag/resize or click toolbar.
        panel.ignoresMouseEvents = vm.clickThrough && !vm.isCommandPressed
    }

    func applyDockPosition(_ dock: DockPosition) {
        guard let panel else { return }
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let currentSize = restingFrame.size.width > 100 ? restingFrame.size : panel.frame.size
        let target = frameForDock(dock, size: currentSize, on: screen)
        restingFrame = target
        isAvoidingPlayerBar = false

        isProgrammaticFrameChange = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.isProgrammaticFrameChange = false
                self?.saveFrame(target, for: self?.panel?.screen)
                self?.reportNormalizedRect()
            }
        })
    }

    func resetPosition() {
        guard let panel, let vm = viewModel else { return }
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let target = defaultFrame(for: screen, dock: vm.dockPosition)
        restingFrame = target
        isAvoidingPlayerBar = false
        isProgrammaticFrameChange = true
        panel.setFrame(target, display: true, animate: true)
        isProgrammaticFrameChange = false
        saveFrame(target, for: screen)
        reportNormalizedRect()
    }

    func syncWidthForMaxSubtitleWidth(expandOnly: Bool = false) {
        guard let panel, let vm = viewModel else { return }
        guard !isUserDragging, !isUserResizing, !isProgrammaticFrameChange, !isSyncingWidthFromPanel else { return }

        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let baseFrame = isAvoidingPlayerBar ? restingFrame : panel.frame
        let desiredWidth = min(max(392, CGFloat(vm.maxSubtitleWidth) + 72), visibleFrame.width - 40)

        if expandOnly && baseFrame.width >= desiredWidth { return }
        guard abs(desiredWidth - baseFrame.width) >= 2 else { return }

        var newResting = baseFrame
        let centeredX = baseFrame.midX - desiredWidth / 2
        newResting.origin.x = min(max(visibleFrame.minX + 20, centeredX), visibleFrame.maxX - desiredWidth - 20)
        newResting.size.width = desiredWidth
        restingFrame = newResting

        var appliedFrame = newResting
        if isAvoidingPlayerBar {
            appliedFrame.origin.y = min(visibleFrame.maxY - appliedFrame.height - 12, appliedFrame.origin.y + 68)
        }

        lastLayoutSignature = ""
        isProgrammaticFrameChange = true
        panel.setFrame(appliedFrame, display: true, animate: false)
        isProgrammaticFrameChange = false
        saveFrame(newResting, for: panel.screen)
        reportNormalizedRect()
    }

    func adjustHeightIfNeeded() {
        guard let panel, let vm = viewModel, vm.autoAdjustHeight else { return }
        // Never mutate window frame while user is dragging, resizing, holding Command, rolling up, or just finished dragging.
        guard !isUserDragging, !isUserResizing, !vm.isCommandPressed, !isProgrammaticFrameChange, vm.ghostFirstLine.isEmpty else { return }
        guard Date().timeIntervalSince(lastManualMoveTime) > 0.6 else { return }

        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let baseFrame = isAvoidingPlayerBar ? restingFrame : panel.frame
        let contentWidth = min(max(220, baseFrame.width - 72), CGFloat(vm.maxSubtitleWidth))

        let primaryText = vm.renderedPrimaryFullText
        let secondaryText = vm.showSourceText ? vm.renderedSecondaryFullText : ""
        let sig = "\(primaryText)|\(secondaryText)|\(Int(vm.fontSize))|\(vm.subtitleFont.rawValue)|\(Int(contentWidth))"
        if sig == lastLayoutSignature { return }
        lastLayoutSignature = sig

        let primaryFont = vm.subtitleFont.makeNSFont(size: CGFloat(vm.fontSize), weight: .medium)
        let secondaryFont = vm.subtitleFont.makeNSFont(size: CGFloat(max(13, vm.fontSize - 5)), weight: .regular)

        let primaryStyle = NSMutableParagraphStyle()
        primaryStyle.lineSpacing = CGFloat(vm.fontSize) * 0.28

        var totalHeight: CGFloat = 0
        if !primaryText.isEmpty {
            let rect = (primaryText as NSString).boundingRect(
                with: NSSize(width: contentWidth, height: 1000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: primaryFont, .paragraphStyle: primaryStyle]
            )
            totalHeight += ceil(rect.height)
        } else {
            totalHeight += ceil(primaryFont.ascender - primaryFont.descender + 8)
        }

        if !secondaryText.isEmpty {
            let rect = (secondaryText as NSString).boundingRect(
                with: NSSize(width: contentWidth, height: 600),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: secondaryFont]
            )
            totalHeight += ceil(rect.height) + 8
        }

        let hudAllowance: CGFloat = 46
        let verticalPadding: CGFloat = 24
        let targetHeight = min(max(totalHeight + hudAllowance + verticalPadding, 112), min(320, visibleFrame.height * 0.42))

        if abs(targetHeight - baseFrame.height) < 12 { return }

        var newResting = baseFrame
        if vm.dockPosition == .top {
            let topEdge = baseFrame.maxY
            newResting.size.height = targetHeight
            newResting.origin.y = max(visibleFrame.minY + 12, topEdge - targetHeight)
        } else {
            newResting.size.height = targetHeight
            if newResting.maxY > visibleFrame.maxY - 12 {
                newResting.origin.y = max(visibleFrame.minY + 12, visibleFrame.maxY - 12 - targetHeight)
            }
        }
        restingFrame = newResting

        var appliedFrame = newResting
        if isAvoidingPlayerBar {
            appliedFrame.origin.y = min(visibleFrame.maxY - appliedFrame.height - 12, appliedFrame.origin.y + 68)
        }

        isProgrammaticFrameChange = true
        panel.setFrame(appliedFrame, display: true, animate: false)
        isProgrammaticFrameChange = false
        reportNormalizedRect()
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameChange, let panel else { return }
        restingFrame = panel.frame
        isAvoidingPlayerBar = false
        lastManualMoveTime = Date()
        saveFrame(panel.frame, for: panel.screen)
        reportNormalizedRect()
    }

    func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticFrameChange, let panel else { return }
        restingFrame = panel.frame
        isAvoidingPlayerBar = false
        lastManualMoveTime = Date()
        syncMaxSubtitleWidthFromPanel(panel)
        saveFrame(panel.frame, for: panel.screen)
        reportNormalizedRect()
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        isUserResizing = true
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        isUserResizing = false
        guard let panel else { return }
        restingFrame = panel.frame
        isAvoidingPlayerBar = false
        lastManualMoveTime = Date()
        syncMaxSubtitleWidthFromPanel(panel)
        saveFrame(panel.frame, for: panel.screen)
        reportNormalizedRect()
        evaluateCommandTakeover()
    }

    private func syncMaxSubtitleWidthFromPanel(_ panel: NSPanel) {
        guard let vm = viewModel else { return }
        let derived = max(320.0, min(960.0, Double(round(panel.frame.width - 72))))
        guard abs(vm.maxSubtitleWidth - derived) >= 1 else { return }
        isSyncingWidthFromPanel = true
        vm.maxSubtitleWidth = derived
        isSyncingWidthFromPanel = false
    }

    // MARK: - Command Key Instant Takeover (Scoped to Subtitle Area Only)

    private func installCommandKeyMonitors() {
        removeMonitors()

        let handleFlags: (NSEvent.ModifierFlags) -> Void = { [weak self] flags in
            Task { @MainActor in
                guard let self else { return }
                let commandOnly = flags.contains(.command) && !flags.contains(.option) && !flags.contains(.control)
                self.isRawCommandHeld = commandOnly
                self.evaluateCommandTakeover()
            }
        }

        let handleMouseMoved: () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                guard self.isRawCommandHeld || (self.viewModel?.isCommandPressed ?? false) else { return }
                self.evaluateCommandTakeover()
            }
        }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
            handleFlags(event.modifierFlags)
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            handleFlags(event.modifierFlags)
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in
            handleMouseMoved()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            handleMouseMoved()
            return event
        }
    }

    private func evaluateCommandTakeover() {
        guard let panel, let vm = viewModel else { return }
        let shouldTakeOver: Bool
        if !vm.isOverlayVisible {
            shouldTakeOver = false
        } else if isUserDragging || isUserResizing {
            // Keep takeover active throughout an active drag or resize gesture even if the cursor briefly leads the panel edge.
            shouldTakeOver = true
        } else {
            let mouseInSubtitleArea = panel.frame.contains(NSEvent.mouseLocation)
            shouldTakeOver = isRawCommandHeld && mouseInSubtitleArea
        }

        if vm.isCommandPressed != shouldTakeOver {
            vm.isCommandPressed = shouldTakeOver
            if shouldTakeOver {
                // Freeze current position immediately instead of animating back to an old restingFrame.
                isAvoidingPlayerBar = false
                isProgrammaticFrameChange = false
                restingFrame = panel.frame
            }
            updateMouseInteractivity()
        }
    }

    // MARK: - Smart Bottom Player-Bar Avoidance

    private func startPlayerBarAvoidanceTimer() {
        avoidanceTimer?.invalidate()
        avoidanceTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.evaluatePlayerBarAvoidance()
            }
        }
    }

    private func evaluatePlayerBarAvoidance() {
        if isRawCommandHeld || (viewModel?.isCommandPressed ?? false) {
            evaluateCommandTakeover()
        }
        guard let panel, let vm = viewModel, vm.isOverlayVisible, !vm.isSleeping else { return }
        guard vm.avoidBottomPlayerBar, vm.clickThrough else {
            if isAvoidingPlayerBar { restoreFromAvoidance() }
            return
        }
        // Never interfere during or right after a manual drag/resize, or while Command takeover is active.
        guard !isUserDragging, !isUserResizing, !vm.isCommandPressed, !isProgrammaticFrameChange else { return }
        guard Date().timeIntervalSince(lastManualMoveTime) > 1.5 else { return }

        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let isNearBottom = restingFrame.minY < screen.frame.minY + 135
        guard isNearBottom else {
            if isAvoidingPlayerBar { restoreFromAvoidance() }
            return
        }

        let mouse = NSEvent.mouseLocation
        // Never dodge away when the user is hovering the subtitle panel itself or holding Command.
        if panel.frame.contains(mouse) || isRawCommandHeld { return }
        let inScreenX = mouse.x >= screen.frame.minX && mouse.x <= screen.frame.maxX
        let inBottomHotzone = inScreenX && mouse.y >= screen.frame.minY && mouse.y <= screen.frame.minY + 78
        let exitedHotzone = !inScreenX || mouse.y > screen.frame.minY + 102

        if inBottomHotzone && !isAvoidingPlayerBar {
            isAvoidingPlayerBar = true
            var lifted = restingFrame
            lifted.origin.y = min(screen.visibleFrame.maxY - lifted.height - 16, restingFrame.origin.y + 68)
            isProgrammaticFrameChange = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(lifted, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    self?.isProgrammaticFrameChange = false
                    self?.reportNormalizedRect()
                }
            })
        } else if exitedHotzone && isAvoidingPlayerBar {
            restoreFromAvoidance()
        }
    }

    private func restoreFromAvoidance() {
        guard let panel, isAvoidingPlayerBar, !isUserDragging else { return }
        isAvoidingPlayerBar = false
        isProgrammaticFrameChange = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(restingFrame, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.isProgrammaticFrameChange = false
                self?.reportNormalizedRect()
            }
        })
    }

    // MARK: - Multi-Monitor Persistence & Normalized Luma Rect

    private func displayKey(for screen: NSScreen?) -> String {
        guard let screen,
              let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return "NLS.displayFrame.default"
        }
        return "NLS.displayFrame.\(num.uint32Value)"
    }

    private func saveFrame(_ frame: NSRect, for screen: NSScreen?) {
        let key = displayKey(for: screen)
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: key)
    }

    private func loadSavedFrame(for screen: NSScreen?) -> NSRect? {
        let key = displayKey(for: screen)
        guard let str = UserDefaults.standard.string(forKey: key) else { return nil }
        let rect = NSRectFromString(str)
        guard rect.width >= 340, rect.height >= 64 else { return nil }
        if let vf = screen?.visibleFrame, vf.intersects(rect) {
            return rect
        }
        return nil
    }

    private func defaultFrame(for screen: NSScreen?, dock: DockPosition) -> NSRect {
        guard let screen else { return NSRect(x: 220, y: 80, width: 920, height: 130) }
        let w = min(920, screen.visibleFrame.width - 120)
        return frameForDock(dock, size: NSSize(width: w, height: 130), on: screen)
    }

    private func frameForDock(_ dock: DockPosition, size: NSSize, on screen: NSScreen) -> NSRect {
        let vf = screen.visibleFrame
        let x = vf.midX - size.width / 2
        let y: CGFloat
        switch dock {
        case .bottom:
            y = vf.minY + 38
        case .aboveBuiltInSub:
            y = vf.minY + max(135, vf.height * 0.16)
        case .top:
            y = vf.maxY - size.height - 24
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func reportNormalizedRect() {
        guard let panel, let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let sf = screen.frame
        let pf = panel.frame
        guard sf.width > 0, sf.height > 0 else { return }
        let normX = (pf.minX - sf.minX) / sf.width
        let normY = (sf.maxY - pf.maxY) / sf.height
        let normW = pf.width / sf.width
        let normH = pf.height / sf.height
        viewModel?.updateOverlayNormalizedRect(CGRect(x: normX, y: normY, width: normW, height: normH))
    }

    private func removeMonitors() {
        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m); globalFlagsMonitor = nil }
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m); localFlagsMonitor = nil }
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m); localMouseMonitor = nil }
    }

    func teardown() {
        removeMonitors()
        avoidanceTimer?.invalidate()
        avoidanceTimer = nil
        panel?.close()
        panel = nil
    }
}

// MARK: - Immersive Subtitle Overlay View (Also Hosts Persistent `.translationTask`)

struct SubtitleOverlayView: View {
    @ObservedObject var viewModel: SubtitleViewModel
    let openSettings: () -> Void

    private var primaryLineStep: CGFloat {
        let nsFont = viewModel.subtitleFont.makeNSFont(size: CGFloat(viewModel.fontSize), weight: .medium)
        let lineHeight = ceil(nsFont.ascender - nsFont.descender + nsFont.leading)
        let lineSpacing = CGFloat(viewModel.fontSize) * 0.28
        return lineHeight + lineSpacing
    }

    private var showHUD: Bool {
        viewModel.isCommandPressed || !viewModel.clickThrough
    }

    private var effectiveBackdropOpacity: Double {
        var base = viewModel.backgroundOpacity
        if viewModel.adaptiveContrast {
            if viewModel.adaptiveLuma > 0.62 {
                base = min(0.78, base + (viewModel.adaptiveLuma - 0.55) * 0.55)
            } else if viewModel.adaptiveLuma < 0.25 {
                base = max(0.08, base - 0.08)
            }
        }
        return base
    }

    private var contentOpacity: Double {
        if showHUD { return 1.0 }
        if !viewModel.isRunning && viewModel.renderedPrimaryFullText.isEmpty { return 0.0 }
        if viewModel.isSilenceFaded { return 0.0 }
        return 1.0
    }

    var body: some View {
        VStack(spacing: 7) {
            Group {
                if viewModel.autoAdjustHeight {
                    subtitleContent
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            subtitleContent
                                .frame(maxWidth: .infinity)
                            Color.clear.frame(height: 1).id("subtitle-bottom")
                        }
                        .onChange(of: viewModel.renderedPrimaryFullText) { _, _ in
                            proxy.scrollTo("subtitle-bottom", anchor: .bottom)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .opacity(contentOpacity)
            .animation(.easeInOut(duration: 0.35), value: contentOpacity)
            .animation(.easeInOut(duration: 0.30), value: effectiveBackdropOpacity)

            if showHUD {
                hudMiniToolbar
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            } else {
                Spacer().frame(height: 34)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.easeOut(duration: 0.15), value: showHUD)
        .translationTask(viewModel.translationConfig) { session in
            await viewModel.attachTranslationSession(session)
        }
    }

    private var compactDockShortLabel: String {
        switch viewModel.dockPosition {
        case .bottom: return "底部"
        case .aboveBuiltInSub: return "上方"
        case .top: return "顶部"
        }
    }

    private var hudMiniToolbar: some View {
        HStack(spacing: 3) {
            // Primary Play / Stop Action
            Button {
                viewModel.toggleRunning()
            } label: {
                HStack(spacing: 5) {
                    if viewModel.isRunning {
                        Circle()
                            .fill(viewModel.isSleeping ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)
                        Text("停止")
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("开始")
                    }
                }
                .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(HUDPrimaryPillButtonStyle(isRunning: viewModel.isRunning))

            hudDivider

            // Display Mode Cycle (译文 / 双语 / 原文)
            Button {
                viewModel.cycleDisplayMode()
            } label: {
                Text(viewModel.displayMode.rawValue)
                    .font(.system(size: 11.5, weight: viewModel.displayMode != .translated ? .semibold : .medium))
            }
            .buttonStyle(HUDToolbarButtonStyle(isActive: viewModel.displayMode != .translated, tint: .accentColor))
            .help("切换显示模式：译文 / 双语 / 原文 (⌥⌘B)")

            // Copy Current Subtitle
            Button {
                viewModel.copyCurrentSubtitle()
            } label: {
                Image(systemName: viewModel.copiedFeedback ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(HUDToolbarButtonStyle(isActive: viewModel.copiedFeedback, tint: .green))
            .help(viewModel.copiedFeedback ? "已复制当前字幕" : "复制当前字幕")

            // Dock Position Cycle
            Button {
                viewModel.cycleDockPosition()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.up.and.down")
                        .font(.system(size: 10, weight: .semibold))
                    Text(compactDockShortLabel)
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .buttonStyle(HUDToolbarButtonStyle(isActive: false, tint: .accentColor))
            .help("切换停靠位置：\(viewModel.dockPosition.rawValue) (⌥⌘D)")

            // Click-Through Lock
            Button {
                viewModel.clickThrough.toggle()
            } label: {
                Image(systemName: viewModel.clickThrough ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(HUDToolbarButtonStyle(isActive: !viewModel.clickThrough, tint: .orange))
            .help(viewModel.clickThrough ? "鼠标穿透已锁定（悬停按 ⌘ 临时操作）" : "已解锁，可直接拖动字幕")

            // Preferences
            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(HUDToolbarButtonStyle(isActive: false, tint: .accentColor))
            .help("偏好设置")

            hudDivider

            // Compact Non-Clipping Gesture Hint
            Text(viewModel.isCommandPressed ? "松开 ⌘ 穿透" : "拖动移动")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(Color(white: 0.08).opacity(0.68)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.7
                        )
                )
        )
        .shadow(color: .black.opacity(0.32), radius: 12, x: 0, y: 4)
    }

    private var hudDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
    }

    @ViewBuilder
    private var subtitleContent: some View {
        let primaryConfirmed = viewModel.confirmedPrimaryText
        let primaryVolatile = viewModel.volatilePrimaryText
        let lockedPrefix = viewModel.volatilePrimaryLockedPrefix
        let activeTail = viewModel.volatilePrimaryActiveTail
        let hasPrimary = !primaryConfirmed.isEmpty || !primaryVolatile.isEmpty
        let warmWhite = Color(red: 0.965, green: 0.965, blue: 0.949)

        let secondaryText = viewModel.showSourceText ? viewModel.renderedSecondaryFullText : ""
        let stageWidth = CGFloat(viewModel.maxSubtitleWidth)
        let minAnchoredWidth: CGFloat = viewModel.textHuggingBackdrop ? min(stageWidth, 340) : stageWidth

        if !hasPrimary && secondaryText.isEmpty {
            if showHUD {
                Text(viewModel.isRunning ? "正在监听音频，等待语音输入…" : "按 ⌥⌘S 或点击上方「开始」启动实时字幕")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(warmWhite.opacity(0.75))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(backdropShape(opacity: max(0.32, effectiveBackdropOpacity)))
            } else {
                Color.clear.frame(height: 1)
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                if !secondaryText.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let detected = viewModel.detectedLanguage {
                            Text(detected.shortName)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.18), in: Capsule())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        Text(secondaryText)
                            .font(viewModel.subtitleFont.makeFont(size: max(13, viewModel.fontSize - 5), weight: .regular))
                            .foregroundStyle(Color(red: 0.95, green: 0.95, blue: 0.93).opacity(0.76))
                            .lineSpacing(3)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .shadow(color: .black.opacity(0.9), radius: 1.5, x: 0, y: 1)
                    .shadow(color: .black.opacity(0.5), radius: 5, x: 0, y: 2)
                    .transaction { $0.animation = nil }
                }

                if hasPrimary {
                    let lineStep = primaryLineStep
                    let ghostLine = viewModel.ghostFirstLine
                    let progress = viewModel.rollUpProgress
                    let isRolling = !ghostLine.isEmpty
                    let primaryYOffset: CGFloat = isRolling ? lineStep * (1.0 - progress) : 0
                    let ghostYOffset: CGFloat = -lineStep * progress
                    let ghostFade: Double = Double(max(0, 1.0 - progress))

                    ZStack(alignment: .topLeading) {
                        if isRolling {
                            Text(ghostLine)
                                .font(viewModel.subtitleFont.makeFont(size: viewModel.fontSize, weight: .medium))
                                .foregroundStyle(warmWhite.opacity(ghostFade))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .offset(y: ghostYOffset)
                                .shadow(color: .black.opacity(0.95 * ghostFade), radius: 1.4, x: 0, y: 1)
                                .shadow(color: .black.opacity(0.62 * ghostFade), radius: 7, x: 0, y: 2)
                                .allowsHitTesting(false)
                        }

                        buildPageFillPrimaryText(
                            confirmed: primaryConfirmed,
                            volatile: primaryVolatile,
                            lockedPrefix: lockedPrefix,
                            activeTail: activeTail,
                            warmWhite: warmWhite
                        )
                        .font(viewModel.subtitleFont.makeFont(size: viewModel.fontSize, weight: .medium))
                        .lineSpacing(CGFloat(viewModel.fontSize) * 0.28)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: primaryYOffset)
                        .shadow(color: .black.opacity(0.95), radius: 1.4, x: 0, y: 1)
                        .shadow(color: .black.opacity(0.62), radius: 7, x: 0, y: 2)
                    }
                    .transaction { $0.animation = nil }
                    .padding(.vertical, 2)
                    .clipped()
                    .mask(
                        Group {
                            if isRolling {
                                VStack(spacing: 0) {
                                    LinearGradient(
                                        colors: [.clear, .black],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    .frame(height: 8)
                                    Color.black
                                }
                            } else {
                                Color.black
                            }
                        }
                    )
                    .padding(.vertical, -2)
                }
            }
            .frame(minWidth: minAnchoredWidth, maxWidth: stageWidth, alignment: .leading)
            .padding(.horizontal, viewModel.textHuggingBackdrop ? 18 : 22)
            .padding(.vertical, viewModel.textHuggingBackdrop ? 9 : 11)
            .background(backdropShape(opacity: effectiveBackdropOpacity))
            .frame(maxWidth: stageWidth + 44, alignment: .center)
        }
    }

    private func buildPageFillPrimaryText(
        confirmed: String,
        volatile: String,
        lockedPrefix: String,
        activeTail: String,
        warmWhite: Color
    ) -> Text {
        // Keep all settled text (confirmed + locked prefix) in steady warm white so colors
        // never flicker between gray and white; only the actively streaming tail is gently softer.
        if volatile.isEmpty {
            return Text(confirmed).foregroundStyle(warmWhite)
        }
        let volatilePart = buildStabilizedVolatileText(lockedPrefix: lockedPrefix, activeTail: activeTail, warmWhite: warmWhite)
        if confirmed.isEmpty {
            return volatilePart
        }
        let needsSpace: Bool = {
            guard let last = confirmed.last else { return false }
            return !"。！？，；：…".contains(last)
        }()
        let confirmedPart = Text(needsSpace ? "\(confirmed) " : confirmed).foregroundStyle(warmWhite)
        return Text("\(confirmedPart)\(volatilePart)")
    }

    private func buildStabilizedVolatileText(lockedPrefix: String, activeTail: String, warmWhite: Color) -> Text {
        let streamingTint = warmWhite.opacity(0.74)
        if lockedPrefix.isEmpty {
            return Text(activeTail).foregroundStyle(streamingTint)
        }
        let lockedPart = Text(lockedPrefix).foregroundStyle(warmWhite)
        let tailPart = Text(activeTail).foregroundStyle(streamingTint)
        return Text("\(lockedPart)\(tailPart)")
    }

    @ViewBuilder
    private func backdropShape(opacity: Double) -> some View {
        if opacity <= 0.01 {
            Color.clear
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(opacity))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(opacity > 0.2 ? 0.08 : 0.0), lineWidth: 0.5)
                )
        }
    }
}

private struct HUDPrimaryPillButtonStyle: ButtonStyle {
    let isRunning: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.78 : 0.98))
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(isRunning ? Color.red.opacity(configuration.isPressed ? 0.45 : 0.30) : Color.accentColor.opacity(configuration.isPressed ? 0.70 : 0.88))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(isRunning ? Color.red.opacity(0.45) : Color.white.opacity(0.18), lineWidth: 0.6)
                    )
            )
    }
}

private struct HUDToolbarButtonStyle: ButtonStyle {
    let isActive: Bool
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isActive ? .white : .white.opacity(configuration.isPressed ? 0.65 : 0.88))
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isActive
                            ? tint.opacity(configuration.isPressed ? 0.60 : 0.42)
                            : Color.white.opacity(configuration.isPressed ? 0.18 : 0.001)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(isActive ? tint.opacity(0.55) : Color.clear, lineWidth: 0.6)
                    )
            )
    }
}
