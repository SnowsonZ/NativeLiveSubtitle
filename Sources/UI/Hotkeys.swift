import Carbon
import Foundation

enum GlobalHotkeyAction: UInt32, CaseIterable {
    case toggleRunning = 1      // ⌥⌘S
    case toggleVisibility = 2   // ⌥⌘H
    case toggleBilingual = 3    // ⌥⌘B
    case toggleClickThrough = 4 // ⌥⌘L
    case cycleDockPosition = 5  // ⌥⌘↑

    var keyCode: UInt32 {
        switch self {
        case .toggleRunning: return UInt32(kVK_ANSI_S)
        case .toggleVisibility: return UInt32(kVK_ANSI_H)
        case .toggleBilingual: return UInt32(kVK_ANSI_B)
        case .toggleClickThrough: return UInt32(kVK_ANSI_L)
        case .cycleDockPosition: return UInt32(kVK_UpArrow)
        }
    }

    var shortcutLabel: String {
        switch self {
        case .toggleRunning: return "⌥⌘S"
        case .toggleVisibility: return "⌥⌘H"
        case .toggleBilingual: return "⌥⌘B"
        case .toggleClickThrough: return "⌥⌘L"
        case .cycleDockPosition: return "⌥⌘↑"
        }
    }

    var title: String {
        switch self {
        case .toggleRunning: return "开始 / 停止字幕"
        case .toggleVisibility: return "隐藏 / 显示字幕条"
        case .toggleBilingual: return "切换双语原文"
        case .toggleClickThrough: return "锁定 / 解锁鼠标穿透"
        case .cycleDockPosition: return "切换停靠位（底/中/顶）"
        }
    }
}

/// Registers system-wide macOS hotkeys via Carbon without needing Accessibility permission.
@MainActor
final class GlobalHotkeyManager {
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var onAction: ((GlobalHotkeyAction) -> Void)?

    private static var sharedInstance: GlobalHotkeyManager?

    func register(handler: @escaping (GlobalHotkeyAction) -> Void) {
        unregister()
        self.onAction = handler
        GlobalHotkeyManager.sharedInstance = self

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if status == noErr, let action = GlobalHotkeyAction(rawValue: hotKeyID.id) {
                Task { @MainActor in
                    GlobalHotkeyManager.sharedInstance?.onAction?(action)
                }
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        let modifiers = UInt32(cmdKey | optionKey)
        let signature: OSType = 0x4E4C5354 // 'NLST'

        for action in GlobalHotkeyAction.allCases {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: signature, id: action.rawValue)
            let status = RegisterEventHotKey(
                action.keyCode,
                modifiers,
                hkID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    func unregister() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
