import AppKit

/// 텍스트 인식(OCR) 결과를 보여주는 창.
/// 편집 가능한 NSTextView + 하단 "복사" 버튼 + 글자 수 표시.
@MainActor
final class OCRResultWindowController: NSObject, NSWindowDelegate {
    /// 여러 창 동시 오픈을 허용하기 위한 강한 참조 배열. windowWillClose 에서 해제.
    private static var activeControllers: [OCRResultWindowController] = []

    private let window: NSWindow
    private let textView: NSTextView
    private let copyButton: NSButton
    private let countLabel: NSTextField
    private var restoreTitleWorkItem: DispatchWorkItem?

    /// 인식된 텍스트를 보여주는 창을 연다.
    static func show(text: String) {
        let controller = OCRResultWindowController(text: text)
        // 이미 열린 창이 있으면 살짝 겹치지 않게 이동
        let offset = CGFloat(activeControllers.count % 8) * 24
        if offset > 0 {
            var origin = controller.window.frame.origin
            origin.x += offset
            origin.y -= offset
            controller.window.setFrameOrigin(origin)
        }
        activeControllers.append(controller)
        NSApp.activate(ignoringOtherApps: true)
        controller.window.makeKeyAndOrderFront(nil)
    }

    private init(text: String) {
        // MARK: 창
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "텍스트 인식 결과"
        window.minSize = NSSize(width: 320, height: 220)
        window.isReleasedWhenClosed = false
        window.center()

        // MARK: 텍스트 뷰 (편집 가능, 자동 줄바꿈)
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 316))
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 13)
        textView.string = text
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0,
                                                       height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView

        // MARK: 하단 바 (글자 수 + 복사 버튼)
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let bottomBar = NSView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        let countLabel = NSTextField(labelWithString: "\(text.count)자 인식됨")
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor

        let copyButton = NSButton(title: "복사", target: nil, action: nil)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        copyButton.bezelStyle = .rounded

        bottomBar.addSubview(countLabel)
        bottomBar.addSubview(copyButton)

        let content = NSView()
        content.addSubview(scrollView)
        content.addSubview(separator)
        content.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor),

            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 44),

            countLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 12),
            countLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            countLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: copyButton.leadingAnchor, constant: -8),

            copyButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -12),
            copyButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
        ])

        window.contentView = content

        self.window = window
        self.textView = textView
        self.copyButton = copyButton
        self.countLabel = countLabel
        super.init()

        window.delegate = self
        copyButton.target = self
        copyButton.action = #selector(copyPressed(_:))
    }

    // MARK: - 동작

    @objc private func copyPressed(_ sender: NSButton) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textView.string, forType: .string)

        copyButton.title = "복사됨 ✓"
        restoreTitleWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.copyButton.title = "복사"
        }
        restoreTitleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        restoreTitleWorkItem?.cancel()
        Self.activeControllers.removeAll { $0 === self }
    }
}
