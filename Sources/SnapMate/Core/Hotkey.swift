import AppKit
import Carbon.HIToolbox

/// 전역 단축키 하나를 표현한다. keyCode/carbonModifiers 는 Carbon 가상 키코드/수정자 값.
struct Hotkey: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// keyDown NSEvent 로부터 생성. 수정자 없는 일반 키는 F1~F20 만 허용한다.
    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        let code = UInt32(event.keyCode)
        if mods == 0 && !Hotkey.isFunctionKey(code) { return nil }
        self.init(keyCode: code, carbonModifiers: mods)
    }

    var nsModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }

    /// "⌃⌥⇧⌘7" 형태의 표시 문자열
    var displayString: String {
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Hotkey.keyName(for: keyCode)
    }

    /// NSMenuItem.keyEquivalent 에 넣을 수 있는 단일 문자 (가능한 경우)
    var keyEquivalentChar: String? {
        if Int(keyCode) == kVK_Space { return " " }
        let name = Hotkey.keyName(for: keyCode)
        if name.count == 1 { return name.lowercased() }
        return nil
    }

    static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        switch Int(keyCode) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9,
             kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17,
             kVK_F18, kVK_F19, kVK_F20:
            return true
        default:
            return false
        }
    }

    static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        case kVK_ANSI_KeypadEnter: return "⌤"
        default: return "Key\(keyCode)"
        }
    }
}

/// 캡처 종류
enum CaptureKind: String, CaseIterable, Codable, Identifiable {
    case fullScreen
    case activeWindow
    case selection
    case repeatLast
    // 주의: Carbon EventHotKeyID 가 allCases 인덱스를 사용하므로 새 case 는 항상 마지막에 추가
    case scrollCapture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullScreen: return "전체 화면 캡처"
        case .activeWindow: return "활성 창 캡처"
        case .selection: return "영역 선택 캡처"
        case .repeatLast: return "이전 영역 다시 캡처"
        case .scrollCapture: return "스크롤 캡처"
        }
    }

    var menuSymbolName: String {
        switch self {
        case .fullScreen: return "macwindow.on.rectangle"
        case .activeWindow: return "macwindow"
        case .selection: return "rectangle.dashed"
        case .repeatLast: return "arrow.counterclockwise.square"
        case .scrollCapture: return "arrow.down.square"
        }
    }

    var defaultHotkey: Hotkey {
        let mods = UInt32(cmdKey) | UInt32(shiftKey)
        switch self {
        case .fullScreen: return Hotkey(keyCode: UInt32(kVK_ANSI_7), carbonModifiers: mods)
        case .activeWindow: return Hotkey(keyCode: UInt32(kVK_ANSI_8), carbonModifiers: mods)
        case .selection: return Hotkey(keyCode: UInt32(kVK_ANSI_9), carbonModifiers: mods)
        case .repeatLast: return Hotkey(keyCode: UInt32(kVK_ANSI_0), carbonModifiers: mods)
        case .scrollCapture: return Hotkey(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: mods)
        }
    }
}
