import AppKit
import ScreenCaptureKit

/// 마우스로 캡처할 창을 고르는 전체 화면 오버레이 컨트롤러.
/// 마우스 아래 창을 하이라이트하고, 클릭하면 해당 SCWindow 를 반환한다.
@MainActor
final class WindowPickerController {
    static let shared = WindowPickerController()

    private var windows: [WindowPickerOverlayWindow] = []
    private var keyMonitor: Any?
    private var moveMonitor: Any?
    private var continuation: CheckedContinuation<SCWindow?, Never>?

    /// 최전면 순서(앞쪽 창이 먼저)의 후보 창 목록
    private var candidates: [SCWindow] = []
    /// 현재 마우스 아래에 있는 후보 창
    private var hoveredWindow: SCWindow?

    /// 창 선택 진행 중 여부 (오버레이 활성)
    var isPicking: Bool { continuation != nil }

    private init() {}

    /// 창 선택 오버레이. candidates 는 최전면 순서의 SCWindow 목록 (호출자가 필터링 완료).
    /// 마우스 아래 창을 하이라이트, 클릭 → 해당 창 반환, ESC → nil.
    /// 반환 시점에 오버레이 창은 모두 닫혀 있어야 한다.
    func pickWindow(from candidates: [SCWindow]) async -> SCWindow? {
        // 이미 선택 진행 중이면 중복 진입 금지
        if continuation != nil { return nil }
        // 후보가 없으면 오버레이 없이 즉시 종료
        if candidates.isEmpty { return nil }

        self.candidates = candidates
        return await withCheckedContinuation { (cont: CheckedContinuation<SCWindow?, Never>) in
            self.continuation = cont
            self.showOverlays()
        }
    }

    // MARK: - 오버레이 표시

    private func showOverlays() {
        let mouse = NSEvent.mouseLocation
        var mouseScreenWindow: WindowPickerOverlayWindow?

        for screen in NSScreen.screens {
            let win = WindowPickerOverlayWindow(contentRect: screen.frame,
                                                styleMask: .borderless,
                                                backing: .buffered,
                                                defer: false)
            win.setFrame(screen.frame, display: false)
            win.screenFrame = screen.frame
            win.level = .screenSaver
            win.backgroundColor = .clear
            win.isOpaque = false
            win.hasShadow = false
            win.ignoresMouseEvents = false
            win.isReleasedWhenClosed = false
            win.acceptsMouseMovedEvents = true
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let view = WindowHighlightView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onClick = { [weak self] in
                self?.handleClick()
            }
            view.onHover = { [weak self] in
                self?.updateHover()
            }
            win.contentView = view
            win.onCancel = { [weak self] in
                self?.finish(with: nil)
            }

            windows.append(win)
            win.orderFrontRegardless()
            win.makeFirstResponder(view)
            if screen.frame.contains(mouse) { mouseScreenWindow = win }
        }

        NSApp.activate(ignoringOtherApps: true)
        (mouseScreenWindow ?? windows.first)?.makeKeyAndOrderFront(nil)
        NSCursor.pointingHand.set()

        // ESC 취소용 로컬 키 모니터 (창 keyDown 의 백업)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event } // 53 = ESC
            self?.finish(with: nil)
            return nil
        }

        // 마우스 이동 추적용 로컬 모니터 (뷰 mouseMoved 의 백업)
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.updateHover()
            return event
        }

        // 현재 마우스 위치 기준으로 초기 하이라이트 반영
        updateHover()
    }

    // MARK: - 호버 추적

    /// 마우스 아래 창을 다시 계산하고 각 화면 오버레이의 하이라이트를 갱신한다.
    private func updateHover() {
        guard continuation != nil else { return }

        // Cocoa 전역 마우스 좌표 → CG 전역 좌표 (SCWindow.frame 과 동일한 좌표계)
        let mouseCG = ScreenMath.cgPoint(fromCocoa: NSEvent.mouseLocation)
        // 배열 순서 = 최전면 우선 → 커서를 포함하는 첫 후보가 호버 대상
        hoveredWindow = candidates.first { $0.frame.contains(mouseCG) }

        // 호버 창의 중심이 속한 화면의 오버레이에만 하이라이트를 그린다
        var targetWindow: WindowPickerOverlayWindow?
        var cocoaFrame = CGRect.zero
        if let hovered = hoveredWindow {
            cocoaFrame = ScreenMath.cocoaRect(fromCG: hovered.frame)
            let center = CGPoint(x: cocoaFrame.midX, y: cocoaFrame.midY)
            targetWindow = windows.first { $0.screenFrame.contains(center) }
                ?? windows.first { $0.screenFrame.intersects(cocoaFrame) }
        }

        for win in windows {
            guard let view = win.contentView as? WindowHighlightView else { continue }
            if let hovered = hoveredWindow, win === targetWindow {
                // Cocoa 전역 rect → 오버레이 창 로컬 rect
                let local = win.convertFromScreen(cocoaFrame)
                view.highlight = WindowHighlightView.Highlight(rect: local,
                                                               label: WindowPickerController.label(for: hovered))
            } else {
                view.highlight = nil
            }
        }
        NSCursor.pointingHand.set()
    }

    /// 하이라이트 배지에 표시할 "앱이름 — 창제목" 문자열
    private static func label(for window: SCWindow) -> String {
        let app = window.owningApplication?.applicationName ?? ""
        let title = window.title ?? ""
        switch (app.isEmpty, title.isEmpty) {
        case (false, false): return "\(app) — \(title)"
        case (false, true):  return app
        case (true, false):  return title
        case (true, true):   return "제목 없는 창"
        }
    }

    // MARK: - 클릭 처리

    private func handleClick() {
        // 클릭 시점의 마우스 위치 기준으로 다시 계산
        updateHover()
        // 호버 중인 창이 없으면 무시하고 계속 대기
        guard let hovered = hoveredWindow else { return }
        finish(with: hovered)
    }

    // MARK: - 종료 처리

    /// window: 선택된 창 (ESC 취소면 nil). resume 전에 오버레이/모니터/커서를 모두 정리한다.
    private func finish(with window: SCWindow?) {
        // continuation 이중 resume 방지 가드
        guard let cont = continuation else { return }
        continuation = nil

        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = moveMonitor {
            NSEvent.removeMonitor(monitor)
            moveMonitor = nil
        }
        NSCursor.arrow.set()

        // resume 전에 오버레이 창을 완전히 내린다 (캡처에 찍히면 안 됨)
        for win in windows {
            win.onCancel = nil
            win.contentView = nil
            win.orderOut(nil)
        }
        windows.removeAll()
        candidates.removeAll()
        hoveredWindow = nil

        cont.resume(returning: window)
    }
}

// MARK: - 오버레이 창

/// ESC 키 입력을 받기 위해 canBecomeKey 를 켠 borderless 창
private final class WindowPickerOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?
    /// 이 오버레이가 덮는 NSScreen 의 frame (Cocoa 전역 좌표)
    var screenFrame: CGRect = .zero

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

// MARK: - 하이라이트 뷰

/// 어두운 반투명 배경 위에 호버 중인 창 영역과 "앱이름 — 창제목" 배지를 그리는 뷰
private final class WindowHighlightView: NSView {
    struct Highlight {
        var rect: CGRect
        var label: String
    }

    /// 이 화면에 그릴 하이라이트 (없으면 어두운 배경만)
    var highlight: Highlight? {
        didSet { needsDisplay = true }
    }

    /// 클릭 시 호출 (컨트롤러가 호버 여부를 판단)
    var onClick: (() -> Void)?
    /// 마우스 이동 시 호출
    var onHover: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    // MARK: 마우스

    override func mouseMoved(with event: NSEvent) {
        onHover?()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    // MARK: 그리기

    override func draw(_ dirtyRect: NSRect) {
        // 전체를 알파 0.2 검정으로 덮고, 하이라이트 영역은 even-odd 로 뚫는다
        let dimPath = NSBezierPath(rect: bounds)
        if let h = highlight, h.rect.width > 0, h.rect.height > 0 {
            dimPath.append(NSBezierPath(roundedRect: h.rect, xRadius: 8, yRadius: 8))
            dimPath.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.2).setFill()
        dimPath.fill()

        guard let h = highlight, h.rect.width > 0, h.rect.height > 0 else { return }

        // 강조 채우기 (악센트 파랑, 알파 0.25) + 2pt 흰 테두리, 모서리 반경 8
        let shape = NSBezierPath(roundedRect: h.rect, xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
        shape.fill()
        NSColor.white.setStroke()
        shape.lineWidth = 2
        shape.stroke()

        drawBadge(h.label, centeredIn: h.rect)
    }

    /// 하이라이트 중앙에 어두운 둥근 배지 + 흰색 라벨
    private func drawBadge(_ text: String, centeredIn rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ]
        let padX: CGFloat = 12
        let padY: CGFloat = 6

        var textSize = (text as NSString).size(withAttributes: attrs)
        // 배지가 창 영역/화면을 넘지 않도록 폭 제한 (넘치면 말줄임)
        let maxTextWidth = max(40, min(rect.width - padX * 2 - 8, bounds.width - padX * 2 - 8))
        textSize.width = min(ceil(textSize.width), maxTextWidth)
        textSize.height = ceil(textSize.height)

        let badge = CGRect(x: rect.midX - textSize.width / 2 - padX,
                           y: rect.midY - textSize.height / 2 - padY,
                           width: textSize.width + padX * 2,
                           height: textSize.height + padY * 2)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()

        (text as NSString).draw(in: CGRect(x: badge.minX + padX,
                                           y: badge.minY + padY,
                                           width: textSize.width,
                                           height: textSize.height),
                                withAttributes: attrs)
    }
}
