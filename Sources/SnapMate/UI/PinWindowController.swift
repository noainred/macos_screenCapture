import AppKit

/// 캡처 이미지를 항상 위에 떠 있는 창으로 고정(핀)한다.
/// 여러 개를 동시에 띄울 수 있으며, 더블 클릭 또는 우클릭 메뉴로 닫는다.
@MainActor
final class PinWindowController: NSObject, NSWindowDelegate {
    /// 열린 핀 컨트롤러 강한 참조 (닫힐 때 해제)
    private static var controllers: [PinWindowController] = []
    /// 지금까지 만든 핀 개수 (겹치지 않게 배치용)
    private static var pinCounter = 0

    /// 원본 픽셀 유지용 캡처 (복사/편집에 사용)
    private let captured: CapturedImage
    private var pinWindow: NSWindow?

    // MARK: - 공개 API

    /// 이미지를 항상 위에 떠 있는 창으로 고정한다.
    static func pin(captured: CapturedImage) {
        let controller = PinWindowController(captured: captured, index: pinCounter)
        pinCounter += 1
        controllers.append(controller)
        controller.pinWindow?.orderFrontRegardless()
    }

    // MARK: - 생성

    private init(captured: CapturedImage, index: Int) {
        self.captured = captured
        super.init()
        buildWindow(index: index)
    }

    private func buildWindow(index: Int) {
        let pointSize = captured.pointSize
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        // 초기 크기: 포인트 크기, 화면 visibleFrame 의 50% 이내로 제한 (비율 유지)
        var scale: CGFloat = 1
        if pointSize.width > 0, pointSize.height > 0 {
            scale = min(1,
                        (visible.width * 0.5) / pointSize.width,
                        (visible.height * 0.5) / pointSize.height)
        }
        let contentSize = CGSize(width: max(pointSize.width * scale, 1),
                                 height: max(pointSize.height * scale, 1))

        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = "고정된 캡처"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovableByWindowBackground = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // 리사이즈 시 이미지 비율 유지
        window.contentAspectRatio = pointSize
        window.delegate = self

        let imageView = PinImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        // 포인트 크기로 NSImage 생성 (레티나 크기 유지)
        imageView.image = NSImage(cgImage: captured.image, size: pointSize)
        imageView.menu = makeContextMenu()
        imageView.onDoubleClick = { [weak self] in
            self?.pinWindow?.close()
        }
        window.contentView = imageView

        // 중앙에서 핀 개수만큼 살짝 어긋나게 배치 (겹침 방지)
        let offset = CGFloat(index % 10) * 24
        window.setFrameOrigin(CGPoint(
            x: visible.midX - contentSize.width / 2 + offset,
            y: visible.midY - contentSize.height / 2 - offset))

        self.pinWindow = window
    }

    // MARK: - 우클릭 메뉴

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()

        let copyItem = NSMenuItem(
            title: "클립보드에 복사",
            action: #selector(copyToClipboard),
            keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let editItem = NSMenuItem(
            title: "편집기에서 열기",
            action: #selector(openInEditor),
            keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(
            title: "닫기",
            action: #selector(closePin),
            keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func copyToClipboard() {
        SaveManager.shared.copyToClipboard(captured)
    }

    @objc private func openInEditor() {
        EditorWindowController.open(captured: captured, savedURL: nil)
        pinWindow?.close()
    }

    @objc private func closePin() {
        pinWindow?.close()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        pinWindow?.delegate = nil
        PinWindowController.controllers.removeAll { $0 === self }
    }
}

// MARK: - 핀 이미지 뷰

/// 더블 클릭으로 닫고, 드래그로 창을 옮길 수 있는 이미지 뷰
private final class PinImageView: NSImageView {
    var onDoubleClick: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            // 이미지 아무 곳이나 잡고 창 이동
            window?.performDrag(with: event)
        }
    }
}
