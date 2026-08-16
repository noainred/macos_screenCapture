import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        buildMainMenu()
        setupStatusItem()

        // 전역 단축키 등록
        HotkeyManager.shared.handler = { kind in
            CaptureFlow.perform(kind)
        }
        HotkeyManager.shared.registerAll(from: AppSettings.shared)

        // 화면 기록 권한 확인 (최초 1회 시스템 프롬프트)
        if !CaptureEngine.hasScreenRecordingPermission() {
            CaptureEngine.requestPermission()
        }

        // 첫 실행 시 로그인 자동 시작 여부 질문
        askLaunchAtLoginIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.unregisterAll()
    }

    // MARK: - 메인 메뉴 (Edit 메뉴가 없으면 텍스트 필드에서 ⌘V/⌘A 등이 동작하지 않음)

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "SnapMate 종료",
                                   action: #selector(NSApplication.terminate(_:)),
                                   keyEquivalent: "q"))
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "편집")
        editMenu.addItem(NSMenuItem(title: "실행 취소",
                                    action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "다시 실행",
                                  action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "오려두기",
                                    action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "복사",
                                    action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "붙여넣기",
                                    action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "전체 선택",
                                    action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - 상태바 메뉴

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.viewfinder",
                                   accessibilityDescription: "SnapMate")
        }
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        rebuildMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        statusMenu.removeAllItems()
        let settings = AppSettings.shared

        for kind in CaptureKind.allCases {
            let item = NSMenuItem(title: kind.title,
                                  action: #selector(captureAction(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            item.image = NSImage(systemSymbolName: kind.menuSymbolName,
                                 accessibilityDescription: nil)
            if let hotkey = settings.hotkeys[kind], let char = hotkey.keyEquivalentChar {
                item.keyEquivalent = char
                item.keyEquivalentModifierMask = hotkey.nsModifierFlags
            }
            if kind == .repeatLast && SelectionController.shared.lastSelectionRect == nil {
                item.isEnabled = false
                item.action = nil
            }
            statusMenu.addItem(item)
        }

        statusMenu.addItem(.separator())

        // 영역 텍스트 인식 (OCR)
        let ocr = NSMenuItem(title: "영역 텍스트 인식 (OCR)",
                             action: #selector(ocrAction),
                             keyEquivalent: "")
        ocr.target = self
        ocr.image = NSImage(systemSymbolName: "text.viewfinder",
                            accessibilityDescription: nil)
        statusMenu.addItem(ocr)

        // 최근 캡처 서브메뉴
        let historyItem = NSMenuItem(title: "최근 캡처", action: nil, keyEquivalent: "")
        historyItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath",
                                    accessibilityDescription: nil)
        historyItem.submenu = buildHistoryMenu()
        statusMenu.addItem(historyItem)

        statusMenu.addItem(.separator())

        let openFolder = NSMenuItem(title: "저장 폴더 열기",
                                    action: #selector(openSaveFolder),
                                    keyEquivalent: "")
        openFolder.target = self
        openFolder.image = NSImage(systemSymbolName: "folder",
                                   accessibilityDescription: nil)
        statusMenu.addItem(openFolder)

        let prefs = NSMenuItem(title: "설정…",
                               action: #selector(openSettings),
                               keyEquivalent: ",")
        prefs.keyEquivalentModifierMask = [.command]
        prefs.target = self
        prefs.image = NSImage(systemSymbolName: "gearshape",
                              accessibilityDescription: nil)
        statusMenu.addItem(prefs)

        statusMenu.addItem(.separator())

        let quit = NSMenuItem(title: "SnapMate 종료",
                              action: #selector(NSApplication.terminate(_:)),
                              keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command]
        statusMenu.addItem(quit)
    }

    @objc private func captureAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let kind = CaptureKind(rawValue: raw) else { return }
        CaptureFlow.perform(kind)
    }

    @objc private func ocrAction() {
        CaptureFlow.performOCRSelection()
    }

    // MARK: - 최근 캡처

    private func buildHistoryMenu() -> NSMenu {
        let menu = NSMenu()
        let items = HistoryStore.shared.items
        if items.isEmpty {
            let empty = NSMenuItem(title: "최근 캡처 없음", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        for item in items.prefix(15) {
            let url = URL(fileURLWithPath: item.path)
            let title = "\(url.lastPathComponent)  (\(formatter.string(from: item.date)))"
            let menuItem = NSMenuItem(title: title,
                                      action: #selector(openHistoryItem(_:)),
                                      keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.path
            if let thumb = HistoryStore.shared.thumbnail(for: item, size: 40) {
                menuItem.image = thumb
            }
            menu.addItem(menuItem)
        }
        return menu
    }

    @objc private func openHistoryItem(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        guard let captured = HistoryStore.loadCaptured(from: url) else {
            CaptureFlow.showInfo(title: "파일을 열 수 없습니다",
                                 message: "이미지가 이동되었거나 삭제된 것 같습니다.")
            return
        }
        EditorWindowController.open(captured: captured, savedURL: url)
    }

    @objc private func openSaveFolder() {
        let dir = AppSettings.shared.targetDirectory()
        let fm = FileManager.default
        let target = fm.fileExists(atPath: dir.path) ? dir : AppSettings.shared.saveDirectoryURL
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        NSWorkspace.shared.open(target)
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    // MARK: - 로그인 시 자동 시작 (첫 실행 질문)

    private func askLaunchAtLoginIfNeeded() {
        let settings = AppSettings.shared
        guard !settings.askedLaunchAtLogin else { return }
        // 화면 기록 권한 프롬프트가 떠 있는 최초 실행에서는 질문을 다음 실행으로 미룬다
        // (두 대화상자가 겹쳐 권한 프롬프트를 놓치는 것 방지)
        guard CaptureEngine.hasScreenRecordingPermission() else { return }
        settings.askedLaunchAtLogin = true

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "로그인 시 자동으로 시작할까요?"
        alert.informativeText = "Mac 에 로그인할 때 SnapMate 를 자동으로 실행합니다. 나중에 설정에서 변경할 수 있습니다."
        alert.addButton(withTitle: "자동 시작")
        alert.addButton(withTitle: "나중에")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            do {
                try LaunchAtLogin.setEnabled(true)
            } catch {
                CaptureFlow.showInfo(
                    title: "자동 시작을 설정하지 못했습니다",
                    message: "앱 번들(SnapMate.app)로 실행한 경우에만 사용할 수 있습니다.\n\(error.localizedDescription)")
            }
        }
    }
}
