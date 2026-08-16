import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 캡처 주석 편집기 창. 여러 창 동시 오픈 가능.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    /// 열린 편집기 컨트롤러 강한 참조 (닫힐 때 해제)
    private static var controllers: [EditorWindowController] = []

    /// 캡처 직후 편집기 창을 연다. savedURL 은 자동 저장된 파일 경로(덮어쓰기 대상, nil 가능).
    static func open(captured: CapturedImage, savedURL: URL?) {
        let controller = EditorWindowController(captured: captured, savedURL: savedURL)
        controllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let canvas = controller.canvasView {
            controller.window?.makeFirstResponder(canvas)
        }
    }

    private let state: EditorState
    private var savedURL: URL?
    private var canvasView: EditorCanvasView!
    private var scrollView: NSScrollView!
    private var keyMonitor: Any?
    private var subtitleResetWork: DispatchWorkItem?
    private let toolbarHeight: CGFloat = 44
    /// 창 크기를 마지막으로 맞춘 캔버스 크기 (크롭 등 실제 변경 시에만 창 리사이즈)
    private var lastCanvasSize: CGSize = .zero

    private init(captured: CapturedImage, savedURL: URL?) {
        self.state = EditorState(captured: captured)
        self.savedURL = savedURL
        super.init(window: nil)
        buildWindow()
        wireActions()
        installKeyMonitor()
    }

    required init?(coder: NSCoder) {
        fatalError("사용하지 않음")
    }

    // MARK: - 창 구성

    private func buildWindow() {
        canvasView = EditorCanvasView(state: state)

        scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .underPageBackgroundColor
        scrollView.documentView = canvasView

        let toolbar = NSHostingView(rootView: EditorToolbarView(state: state))
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(toolbar)
        content.addSubview(separator)
        content.addSubview(scrollView)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: toolbarHeight),

            separator.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        let win = NSWindow(
            contentRect: CGRect(origin: .zero, size: idealContentSize()),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        win.contentView = content
        win.title = savedURL?.lastPathComponent ?? "캡처 편집"
        win.subtitle = sizeSubtitle
        win.minSize = CGSize(width: 720, height: 300)
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.delegate = self
        win.setContentSize(idealContentSize())
        win.center()
        self.window = win
        lastCanvasSize = state.canvasSize
    }

    private func wireActions() {
        state.onContentChanged = { [weak self] in self?.contentDidChange() }
        state.saveAction = { [weak self] in self?.performSave() }
        state.saveAsAction = { [weak self] in self?.performSaveAs() }
        state.copyAction = { [weak self] in self?.performCopy() }
        state.ocrAction = { [weak self] in self?.performOCR() }
        state.pinAction = { [weak self] in self?.performPin() }
        state.undoAction = { [weak self] in
            self?.canvasView.commitTextEditingIfNeeded()
            self?.state.undo()
        }
        state.redoAction = { [weak self] in
            self?.canvasView.commitTextEditingIfNeeded()
            self?.state.redo()
        }
    }

    /// 창 크기: 이미지 100% 기준, 화면 visibleFrame 의 90% 로 제한
    private func idealContentSize() -> CGSize {
        let screenSize = (window?.screen ?? NSScreen.main)?.visibleFrame.size
            ?? CGSize(width: 1440, height: 900)
        let maxW = screenSize.width * 0.9
        let maxH = screenSize.height * 0.9
        let width = min(max(state.canvasSize.width, 720), maxW)
        let height = min(max(state.canvasSize.height + toolbarHeight + 1, 300), maxH)
        return CGSize(width: width, height: height)
    }

    private var sizeSubtitle: String {
        "\(Int(round(state.canvasSize.width)))×\(Int(round(state.canvasSize.height)))pt"
    }

    /// crop/undo/redo 후 캔버스·창 크기 갱신
    private func contentDidChange() {
        canvasView.setFrameSize(state.canvasSize)
        canvasView.needsDisplay = true
        subtitleResetWork?.cancel()
        window?.subtitle = sizeSubtitle
        // 캔버스 크기가 실제로 변한 경우(크롭 등)에만 창 크기를 조정한다
        // — 주석만 바뀐 undo/redo 에서 사용자의 수동 창 크기를 보존
        if state.canvasSize != lastCanvasSize {
            window?.setContentSize(idealContentSize())
            lastCanvasSize = state.canvasSize
        }
    }

    // MARK: - 키보드 (⌘Z / ⇧⌘Z / ⌘S / ⇧⌘S — 이 창에 한정)

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let mods = event.modifierFlags
                .intersection([.command, .shift, .option, .control])
            guard let key = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            if mods == .command, key == "s" {
                self.performSave()
                return nil
            }
            if mods == [.command, .shift], key == "s" {
                self.performSaveAs()
                return nil
            }
            // 텍스트 편집 중에는 필드 에디터의 복사/undo 를 방해하지 않는다
            if self.window?.firstResponder is NSTextView { return event }
            if mods == .command, key == "c" {
                // 수정한 이미지(주석 포함)를 클립보드에 복사
                self.performCopy()
                return nil
            }
            if mods == .command, key == "z" {
                self.state.undo()
                return nil
            }
            if mods == [.command, .shift], key == "z" {
                self.state.redo()
                return nil
            }
            return event
        }
    }

    // MARK: - 저장 / 복사

    private static func format(forExtension ext: String) -> ImageFormat {
        switch ext.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "heic": return .heic
        case "tif", "tiff": return .tiff
        default: return .png
        }
    }

    private func performSave() {
        canvasView.commitTextEditingIfNeeded()
        let flat = state.flatten()
        let settings = AppSettings.shared
        do {
            if let url = savedURL {
                try SaveManager.shared.write(
                    flat, to: url,
                    format: Self.format(forExtension: url.pathExtension),
                    jpegQuality: settings.jpegQuality)
            } else {
                let url = try SaveManager.shared.save(flat, settings: settings)
                savedURL = url
                window?.title = url.lastPathComponent
            }
            showTransientSubtitle("저장됨 ✓")
        } catch {
            presentSaveError(error)
        }
    }

    private func performSaveAs() {
        canvasView.commitTextEditingIfNeeded()
        guard let window else { return }
        let settings = AppSettings.shared
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
        panel.canCreateDirectories = true
        let dir = settings.targetDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        panel.directoryURL = dir
        panel.nameFieldStringValue =
            settings.filename() + "." + settings.imageFormat.fileExtension

        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let flat = self.state.flatten()
            do {
                try SaveManager.shared.write(
                    flat, to: url,
                    format: Self.format(forExtension: url.pathExtension),
                    jpegQuality: settings.jpegQuality)
                self.savedURL = url
                self.window?.title = url.lastPathComponent
                self.showTransientSubtitle("저장됨 ✓")
                HistoryStore.shared.record(url: url)
            } catch {
                self.presentSaveError(error)
            }
        }
    }

    private func performCopy() {
        canvasView.commitTextEditingIfNeeded()
        SaveManager.shared.copyToClipboard(state.flatten())
        showTransientSubtitle("복사됨 ✓")
    }

    /// 현재 편집 상태(주석 포함)에서 텍스트 인식
    private func performOCR() {
        canvasView.commitTextEditingIfNeeded()
        let image = state.flatten().image
        showTransientSubtitle("텍스트 인식 중…")
        Task { @MainActor in
            do {
                let text = try await OCRService.recognizeText(in: image)
                if text.isEmpty {
                    showTransientSubtitle("인식된 텍스트 없음")
                } else {
                    showTransientSubtitle("인식 완료 ✓")
                    OCRResultWindowController.show(text: text)
                }
            } catch {
                presentSaveError(error)
            }
        }
    }

    /// 현재 편집 상태를 항상-위 창으로 고정
    private func performPin() {
        canvasView.commitTextEditingIfNeeded()
        PinWindowController.pin(captured: state.flatten())
        showTransientSubtitle("고정됨 ✓")
    }

    /// 부제목에 잠깐 상태 표시 후 원래 크기 표시로 복원
    private func showTransientSubtitle(_ text: String) {
        subtitleResetWork?.cancel()
        window?.subtitle = text
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.window?.subtitle = self.sizeSubtitle
        }
        subtitleResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func presentSaveError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "저장 실패"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "확인")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        subtitleResetWork?.cancel()
        EditorWindowController.controllers.removeAll { $0 === self }
    }
}
