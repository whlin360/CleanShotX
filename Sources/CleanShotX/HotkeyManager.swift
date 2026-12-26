import AppKit
import Carbon
import Foundation

// MARK: - Global Carbon Hotkey Manager

enum HotkeyAction: UInt32, CaseIterable {
    case allInOne       = 1   // ⌥⇧A : 全能捕获面板
    case captureArea    = 2   // ⌥⇧4 : 区域截屏
    case captureFull    = 3   // ⌥⇧3 : 全屏截屏
    case captureWindow  = 4   // ⌥⇧W : 窗口截屏
    case prevArea       = 5   // ⌥⇧R : 恢复上次选区
    case scrolling      = 6   // ⌥⇧S : 滚动长截图
    case ocrText        = 7   // ⌥⇧O : 屏幕取字 OCR
    case pinScreen      = 8   // ⌥⇧P : 选区贴图置顶
    case recordScreen   = 9   // ⌥⇧V : 录屏 / GIF
    case toggleDesktop  = 10  // ⌥⇧D : 隐藏/显示桌面图标
    case openHistory    = 11  // ⌥⇧H : 打开历史记录画廊

    var keyCode: UInt32 {
        switch self {
        case .allInOne:      return UInt32(kVK_ANSI_A)
        case .captureArea:   return UInt32(kVK_ANSI_4)
        case .captureFull:   return UInt32(kVK_ANSI_3)
        case .captureWindow: return UInt32(kVK_ANSI_W)
        case .prevArea:      return UInt32(kVK_ANSI_R)
        case .scrolling:     return UInt32(kVK_ANSI_S)
        case .ocrText:       return UInt32(kVK_ANSI_O)
        case .pinScreen:     return UInt32(kVK_ANSI_P)
        case .recordScreen:  return UInt32(kVK_ANSI_V)
        case .toggleDesktop: return UInt32(kVK_ANSI_D)
        case .openHistory:   return UInt32(kVK_ANSI_H)
        }
    }

    var modifiers: UInt32 {
        UInt32(optionKey | shiftKey)
    }

    var displayShortcut: String {
        switch self {
        case .allInOne:      return "⌥⇧A"
        case .captureArea:   return "⌥⇧4"
        case .captureFull:   return "⌥⇧3"
        case .captureWindow: return "⌥⇧W"
        case .prevArea:      return "⌥⇧R"
        case .scrolling:     return "⌥⇧S"
        case .ocrText:       return "⌥⇧O"
        case .pinScreen:     return "⌥⇧P"
        case .recordScreen:  return "⌥⇧V"
        case .toggleDesktop: return "⌥⇧D"
        case .openHistory:   return "⌥⇧H"
        }
    }

    var title: String {
        switch self {
        case .allInOne:      return "全能捕获坞 (All-In-One)"
        case .captureArea:   return "区域截屏"
        case .captureFull:   return "全屏截屏"
        case .captureWindow: return "窗口截屏"
        case .prevArea:      return "恢复上次选区截屏"
        case .scrolling:     return "滚动长截图"
        case .ocrText:       return "屏幕取字 (OCR)"
        case .pinScreen:     return "贴图置顶 (Pin)"
        case .recordScreen:  return "录制屏幕 / GIF"
        case .toggleDesktop: return "隐藏 / 显示桌面图标"
        case .openHistory:   return "捕获历史画廊"
        }
    }
}

final class HotkeyManager {
    static let shared = HotkeyManager()

    var onTrigger: ((HotkeyAction) -> Void)?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var eventHandlerRef: EventHandlerRef?

    private init() {}

    func registerAllHotkeys() {
        unregisterAll()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef = eventRef else { return noErr }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr, let action = HotkeyAction(rawValue: hkID.id) {
                DispatchQueue.main.async {
                    HotkeyManager.shared.onTrigger?(action)
                }
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )

        let signature: OSType = 0x43535850 // 'CSXP'
        for action in HotkeyAction.allCases {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: signature, id: action.rawValue)
            let err = RegisterEventHotKey(
                action.keyCode,
                action.modifiers,
                hkID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if err == noErr {
                hotKeyRefs.append(ref)
            }
        }
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            if let r = ref {
                UnregisterEventHotKey(r)
            }
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
