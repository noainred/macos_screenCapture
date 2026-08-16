import AppKit

/// 캡처 직후 화면 우하단에 잠깐 표시되는 플로팅 썸네일.
/// 클릭하면 onOpen() 을 호출하고 닫힌다. 6초 후 자동으로 사라진다(호버 시 일시 정지).
@MainActor
final class ThumbnailController {
    static let shared = ThumbnailController()

    private init() {}

    // MARK: - 상수

    /// 썸네일 최대 크기 (포인트)
    private static let maxThumbnailSize = CGSize(width: 260, height: 200)
    /// 화면 가장자리 여백
    private static let edgeMargin: CGFloat = 16
    /// 자동 닫힘 대기 시간
    private static let displayDuration: TimeInterval = 6.0

    // MARK: - 상태

    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?
    private var onOpen: (() -> Void)?

    // MARK: - 공개 API

    /// 캡처 직후 화면 우하단에 플로팅 썸네일을 띄운다. 클릭 → onOpen() 호출 후 닫기.
    func show(captured: CapturedImage, onOpen: @escaping () -> Void) {
        // 이미 떠 있는 썸네일은 즉시 교체
        dismiss(animated: false)
        self.onOpen = onOpen

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        let fitted = Self.aspectFit(captured.pointSize, into: Self.maxThumbnailSize)
        let visible = screen.visibleFrame
        let finalFrame = CGRect(
            x: visible.maxX - Self.edgeMargin - fitted.width,
            y: visible.minY + Self.edgeMargin,
            width: fitted.width,
            height: fitted.height)

        let view = ThumbnailView(frame: CGRect(origin: .zero, size: fitted))
        // 포인트 크기로 NSImage 생성 (레티나 크기 유지)
        view.image = NSImage(cgImage: captured.image, size: captured.pointSize)
        view.onClick = { [weak self] in self?.openAndClose() }
        view.onCloseButton = { [weak self] in self?.dismiss(animated: true) }
        view.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            if hovering {
                self.cancelDismissTimer()          // 호버 중에는 사라지지 않음
            } else {
                self.scheduleDismiss()             // 벗어나면 새로 6초
            }
        }

        let panel = NSPanel(
            contentRect: finalFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
        self.panel = panel

        // 오른쪽에서 슬라이드 인 + 페이드 인
        var startFrame = finalFrame
        startFrame.origin.x += fitted.width * 0.35 + Self.edgeMargin
        panel.setFrame(startFrame, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(finalFrame, display: true)
            panel.animator().alphaValue = 1
        }

        scheduleDismiss()
    }

    // MARK: - 내부 동작

    /// 클릭: 즉시 닫고 onOpen() 호출
    private func openAndClose() {
        let handler = onOpen
        dismiss(animated: false)
        handler?()
    }

    private func scheduleDismiss() {
        cancelDismissTimer()
        let work = DispatchWorkItem { [weak self] in
            self?.dismiss(animated: true)
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.displayDuration, execute: work)
    }

    private func cancelDismissTimer() {
        dismissWork?.cancel()
        dismissWork = nil
    }

    private func dismiss(animated: Bool) {
        cancelDismissTimer()
        onOpen = nil
        guard let panel else { return }
        self.panel = nil
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
            })
        } else {
            panel.orderOut(nil)
        }
    }

    /// size 를 비율 유지한 채 maxSize 안에 맞춘다 (확대는 하지 않음)
    private static func aspectFit(_ size: CGSize, into maxSize: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else {
            return CGSize(width: 120, height: 90)
        }
        let ratio = min(maxSize.width / size.width,
                        maxSize.height / size.height,
                        1)
        return CGSize(width: max(size.width * ratio, 1),
                      height: max(size.height * ratio, 1))
    }
}

// MARK: - 썸네일 뷰

/// 둥근 모서리 + 테두리를 가진 썸네일 콘텐츠 뷰.
/// 클릭/호버/닫기 버튼 이벤트를 클로저로 전달한다.
@MainActor
private final class ThumbnailView: NSView {
    var onClick: (() -> Void)?
    var onCloseButton: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    var image: NSImage? {
        didSet { imageView.image = image }
    }

    private let imageView = PassthroughImageView()
    private let closeButton = NSButton()
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)

        // 좌상단 ✕ 닫기 버튼 (호버 시에만 표시)
        let buttonSize: CGFloat = 18
        closeButton.frame = CGRect(
            x: 6,
            y: bounds.height - buttonSize - 6,
            width: buttonSize,
            height: buttonSize)
        closeButton.autoresizingMask = [.minYMargin]
        closeButton.isBordered = false
        closeButton.wantsLayer = true
        closeButton.layer?.backgroundColor =
            NSColor.black.withAlphaComponent(0.55).cgColor
        closeButton.layer?.cornerRadius = buttonSize / 2
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        closeButton.attributedTitle = NSAttributedString(
            string: "✕",
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .paragraphStyle: style,
            ])
        closeButton.toolTip = "닫기"
        closeButton.isHidden = true
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) {
        fatalError("사용하지 않음")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        closeButton.isHidden = false
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        closeButton.isHidden = true
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    @objc private func closePressed() {
        onCloseButton?()
    }
}

/// 클릭을 가로채지 않고 컨테이너 뷰로 넘기는 이미지 뷰
private final class PassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
