import AppKit

/// 캡처 한 사이클(캡처 → 저장 → 클립보드/소리 → 편집기)을 담당한다.
@MainActor
enum CaptureFlow {
    static func perform(_ kind: CaptureKind) {
        Task { @MainActor in
            // 영역 선택 진행 중에는 다른 캡처/알림을 무시한다
            // (오버레이 아래에 알림이 깔리거나 디밍이 캡처에 찍히는 것 방지)
            if kind != .selection, SelectionController.shared.isSelecting { return }
            do {
                let captured: CapturedImage
                switch kind {
                case .fullScreen:
                    // 메뉴가 닫힐 시간을 준다
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    captured = try await CaptureEngine.shared.captureFullScreen()
                case .activeWindow:
                    // 클릭해서 창 선택 (마우스 아래 창 하이라이트)
                    let candidates = try await CaptureEngine.shared.windowCandidates()
                    guard let window = await WindowPickerController.shared
                        .pickWindow(from: candidates) else { return }
                    captured = try await CaptureEngine.shared.captureWindow(window)
                case .selection:
                    guard let rect = await SelectionController.shared.beginSelection() else {
                        return // 사용자가 ESC 로 취소
                    }
                    captured = try await CaptureEngine.shared.captureRect(rect)
                case .repeatLast:
                    guard let rect = SelectionController.shared.lastSelectionRect else {
                        showInfo(title: "이전 선택 영역이 없습니다",
                                 message: "먼저 \"영역 선택 캡처\"로 영역을 한 번 선택해 주세요.")
                        return
                    }
                    // 메뉴가 닫힐 시간을 준다
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    captured = try await CaptureEngine.shared.captureRect(rect)
                case .scrollCapture:
                    guard let stitched = await ScrollCaptureController.shared.begin() else {
                        return
                    }
                    captured = stitched
                }
                finish(captured)
            } catch {
                showError(error)
            }
        }
    }

    /// 캡처 성공 후 공통 처리
    static func finish(_ captured: CapturedImage) {
        let settings = AppSettings.shared
        var savedURL: URL?
        do {
            savedURL = try SaveManager.shared.save(captured, settings: settings)
        } catch {
            showError(error)
        }
        if settings.copyToClipboard {
            SaveManager.shared.copyToClipboard(captured)
        }
        if settings.playSound {
            NSSound(named: "Pop")?.play()
        }
        switch settings.afterCapturePreview {
        case .editor:
            EditorWindowController.open(captured: captured, savedURL: savedURL)
        case .thumbnail:
            let url = savedURL
            ThumbnailController.shared.show(captured: captured) {
                EditorWindowController.open(captured: captured, savedURL: url)
            }
        case .off:
            break
        }
    }

    /// 영역 선택 → OCR 텍스트 인식 → 클립보드 복사 + 결과 창
    static func performOCRSelection() {
        Task { @MainActor in
            guard !SelectionController.shared.isSelecting else { return }
            guard let rect = await SelectionController.shared.beginSelection() else { return }
            do {
                let captured = try await CaptureEngine.shared.captureRect(rect)
                let text = try await OCRService.recognizeText(in: captured.image)
                guard !text.isEmpty else {
                    showInfo(title: "인식된 텍스트가 없습니다",
                             message: "선택한 영역에서 텍스트를 찾지 못했습니다.")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                OCRResultWindowController.show(text: text)
            } catch {
                showError(error)
            }
        }
    }

    static func showError(_ error: Error) {
        // 권한 문제는 시스템 설정으로 바로 안내
        if case CaptureError.permissionDenied = error {
            showPermissionAlert()
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "캡처 실패"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "확인")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// 화면 기록 권한 안내 + 시스템 설정 바로 열기
    static func showPermissionAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "화면 기록 권한이 필요합니다"
        alert.informativeText = """
        시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음에서 \
        SnapMate 를 켜 주세요. 목록에 없으면 + 버튼으로 SnapMate.app 을 추가하세요.

        중요: 권한을 허용한 뒤에는 SnapMate 를 완전히 종료했다가 다시 실행해야 적용됩니다.
        """
        alert.addButton(withTitle: "시스템 설정 열기")
        alert.addButton(withTitle: "나중에")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openScreenRecordingSettings()
        }
    }

    static func openScreenRecordingSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: pane) {
            NSWorkspace.shared.open(url)
        }
    }

    static func showInfo(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
