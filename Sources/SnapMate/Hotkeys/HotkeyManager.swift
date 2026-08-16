import Carbon.HIToolbox
import Foundation

/// Carbon RegisterEventHotKey 기반 전역 단축키 관리자.
final class HotkeyManager {
    static let shared = HotkeyManager()

    /// 단축키가 눌리면 호출됨 (메인 스레드)
    var handler: ((CaptureKind) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []

    // 'SNAP' fourCC 시그니처
    private static let signature: OSType = {
        var result: OSType = 0
        for byte in "SNAP".utf8 { result = (result << 8) + OSType(byte) }
        return result
    }()

    private init() {}

    // MARK: - 등록 / 해제

    /// 기존 등록 해제 후 settings.hotkeys 전부 등록
    func registerAll(from settings: AppSettings) {
        installEventHandlerIfNeeded()
        unregisterAll()

        for (index, kind) in CaptureKind.allCases.enumerated() {
            guard let hotkey = settings.hotkeys[kind] else { continue }
            let hotKeyID = EventHotKeyID(signature: HotkeyManager.signature,
                                         id: UInt32(index))
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(hotkey.keyCode,
                                             hotkey.carbonModifiers,
                                             hotKeyID,
                                             GetEventDispatcherTarget(),
                                             0,
                                             &ref)
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
            } else {
                NSLog("SnapMate: 단축키 등록 실패 (%@ %@, OSStatus=%d)",
                      kind.title, hotkey.displayString, status)
            }
        }
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    // MARK: - Carbon 이벤트 핸들러

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr else { return status }
            guard hotKeyID.signature == HotkeyManager.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData)
                .takeUnretainedValue()
            manager.hotkeyPressed(id: hotKeyID.id)
            return noErr
        }

        let status = InstallEventHandler(GetEventDispatcherTarget(),
                                         callback,
                                         1,
                                         &eventSpec,
                                         Unmanaged.passUnretained(self).toOpaque(),
                                         &eventHandlerRef)
        if status != noErr {
            NSLog("SnapMate: 단축키 이벤트 핸들러 설치 실패 (OSStatus=%d)", status)
        }
    }

    private func hotkeyPressed(id: UInt32) {
        let kinds = CaptureKind.allCases
        guard Int(id) < kinds.count else { return }
        let kind = kinds[Int(id)]
        DispatchQueue.main.async { [weak self] in
            self?.handler?(kind)
        }
    }

    // MARK: - 충돌 검사

    /// 시스템 심볼릭 단축키(스크린샷, Spotlight 등)와의 충돌 검사.
    /// 충돌 시 한국어 설명 문자열, 없으면 nil.
    static func systemConflict(for hotkey: Hotkey) -> String? {
        var unmanagedArray: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanagedArray) == noErr,
              let array = unmanagedArray?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }

        let modifierMask = UInt32(cmdKey) | UInt32(shiftKey)
            | UInt32(optionKey) | UInt32(controlKey)
        let targetMods = hotkey.carbonModifiers & modifierMask

        for (index, dict) in array.enumerated() {
            guard let enabled = dict[kHISymbolicHotKeyEnabled as String] as? Bool,
                  enabled,
                  let code = dict[kHISymbolicHotKeyCode as String] as? Int,
                  let mods = dict[kHISymbolicHotKeyModifiers as String] as? Int else {
                continue
            }
            guard UInt32(code) == hotkey.keyCode,
                  UInt32(truncatingIfNeeded: mods) & modifierMask == targetMods else {
                continue
            }
            if let name = wellKnownSymbolicHotkeyName(index) {
                return "macOS 시스템 단축키와 충돌합니다 (\(name))"
            }
            return "macOS 시스템 단축키와 충돌합니다"
        }
        return nil
    }

    /// 잘 알려진 심볼릭 단축키 이름 (배열 인덱스 = 심볼릭 단축키 ID)
    private static func wellKnownSymbolicHotkeyName(_ id: Int) -> String? {
        switch id {
        case 28, 29: return "화면을 파일로 캡처"
        case 30, 31: return "선택 영역 캡처"
        case 32, 33: return "Mission Control"
        case 64, 65: return "Spotlight"
        case 160: return "Launchpad"
        default: return nil
        }
    }

    /// 앱 내 다른 캡처 기능과의 충돌 검사. excluding 은 지금 편집 중인 기능.
    static func internalConflict(for hotkey: Hotkey,
                                 excluding kind: CaptureKind,
                                 in hotkeys: [CaptureKind: Hotkey]) -> CaptureKind? {
        for (otherKind, otherHotkey) in hotkeys {
            if otherKind == kind { continue }
            if otherHotkey == hotkey { return otherKind }
        }
        return nil
    }
}
