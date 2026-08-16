import AppKit
import Carbon.HIToolbox

/// 드래그로 캡처 영역을 선택하는 전체 화면 오버레이 컨트롤러.
/// - 프리즈 프레임 돋보기(8배 확대, 픽셀 그리드)
/// - 스페이스 바: 드래그 중 rect 전체 이동 (⌘⇧4 스타일)
/// - 화살표 키: 커서 1pt 미세 이동 (Shift: 10pt)
@MainActor
final class SelectionController {
    static let shared = SelectionController()

    /// 마지막으로 선택한 영역 (CG 전역 좌표, 포인트)
    private(set) var lastSelectionRect: CGRect?

    private static let defaultsKey = "snapmate.lastSelectionRect"

    private var windows: [SelectionOverlayWindow] = []
    private var keyMonitor: Any?
    private var continuation: CheckedContinuation<CGRect?, Never>?
    /// 돋보기용 프리즈 프레임 캡처가 진행 중인 준비 단계 여부
    private var isPreparing = false

    /// 선택 진행 중 여부 (프리즈 프레임 준비 단계 포함)
    var isSelecting: Bool { isPreparing || continuation != nil }

    private init() {
        // UserDefaults 에서 마지막 선택 영역 복원
        let ud = UserDefaults.standard
        if let arr = ud.array(forKey: SelectionController.defaultsKey) as? [Double],
           arr.count == 4, arr[2] > 0, arr[3] > 0 {
            lastSelectionRect = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
        } else if let str = ud.string(forKey: SelectionController.defaultsKey) {
            let r = NSRectFromString(str)
            if r.width > 0, r.height > 0 { lastSelectionRect = r }
        }
    }

    /// 오버레이를 띄우고 드래그 선택을 기다린다. 반환 시점에는 오버레이가 모두 닫혀 있다.
    /// ESC 또는 3×3pt 미만 드래그 → nil.
    func beginSelection() async -> CGRect? {
        // 이미 선택(또는 준비) 진행 중이면 중복 진입 금지
        if isSelecting { return nil }

        // 돋보기용 프리즈 프레임을 오버레이 표시 전에 화면별로 병렬 캡처한다.
        // (오버레이가 뜨기 전이므로 디밍이 찍히지 않은 깨끗한 화면이 잡힌다)
        isPreparing = true
        let screens = NSScreen.screens
        let frozenFrames = await SelectionController.captureFrozenFrames(for: screens)
        isPreparing = false

        return await withCheckedContinuation { (cont: CheckedContinuation<CGRect?, Never>) in
            self.continuation = cont
            self.showOverlays(screens: screens, frozenFrames: frozenFrames)
        }
    }

    // MARK: - 프리즈 프레임 캡처 (돋보기 소스)

    /// 각 화면의 전체 프레임을 한 번씩 병렬 캡처한다. 실패한 화면은 nil → 해당 화면은 돋보기 없음.
    private static func captureFrozenFrames(for screens: [NSScreen]) async -> [CapturedImage?] {
        // NSScreen 접근은 메인 스레드에서 미리 끝낸다
        let rects = screens.map { ScreenMath.cgRect(fromCocoa: $0.frame) }
        return await withTaskGroup(of: (Int, CapturedImage?).self,
                                   returning: [CapturedImage?].self) { group in
            for (index, rect) in rects.enumerated() {
                group.addTask {
                    (index, try? await CaptureEngine.shared.captureRect(rect))
                }
            }
            var results = [CapturedImage?](repeating: nil, count: rects.count)
            for await (index, image) in group {
                results[index] = image
            }
            return results
        }
    }

    // MARK: - 오버레이 표시

    private func showOverlays(screens: [NSScreen], frozenFrames: [CapturedImage?]) {
        // 화면이 하나도 없으면 오버레이를 만들 수 없으므로 즉시 취소
        // (continuation 이 영원히 resume 되지 않는 교착 방지)
        guard !screens.isEmpty else {
            finish(with: nil)
            return
        }

        let mouse = NSEvent.mouseLocation
        var mouseScreenWindow: SelectionOverlayWindow?

        for (index, screen) in screens.enumerated() {
            let win = SelectionOverlayWindow(contentRect: screen.frame,
                                             styleMask: .borderless,
                                             backing: .buffered,
                                             defer: false)
            win.setFrame(screen.frame, display: false)
            win.level = .screenSaver
            win.backgroundColor = .clear
            win.isOpaque = false
            win.hasShadow = false
            win.ignoresMouseEvents = false
            win.isReleasedWhenClosed = false
            win.acceptsMouseMovedEvents = true
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let view = SelectionDragView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.frozenFrame = index < frozenFrames.count ? frozenFrames[index] : nil
            view.onFinish = { [weak self] cocoaRect in
                self?.finish(with: cocoaRect)
            }
            win.contentView = view
            win.onCancel = { [weak self] in
                self?.finish(with: nil)
            }
            win.onSpaceChange = { [weak self] held in
                self?.setSpaceHeld(held)
            }

            windows.append(win)
            win.orderFrontRegardless()
            win.makeFirstResponder(view)
            if screen.frame.contains(mouse) { mouseScreenWindow = win }
        }

        // 어떤 이유로든 창이 만들어지지 않았으면 즉시 취소 (교착 방지)
        guard !windows.isEmpty else {
            finish(with: nil)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        (mouseScreenWindow ?? windows.first)?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.set()

        // 최초 표시 시점의 커서 위치로 돋보기 갱신
        refreshViews(at: NSEvent.mouseLocation)

        // 로컬 키 모니터: ESC 취소, 스페이스 이동 모드(keyDown/keyUp), 화살표 미세 이동
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    // MARK: - 키 입력 처리

    /// 오버레이 활성 중의 키 이벤트. 소비한 이벤트는 nil 반환.
    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            switch Int(event.keyCode) {
            case kVK_Escape:
                finish(with: nil)
                return nil
            case kVK_Space:
                // 스페이스는 이동 모드 토글일 뿐, 취소/확정을 일으키지 않는다
                setSpaceHeld(true)
                return nil
            case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
                nudgeCursor(keyCode: Int(event.keyCode),
                            big: event.modifierFlags.contains(.shift))
                return nil
            default:
                return event
            }
        case .keyUp:
            if Int(event.keyCode) == kVK_Space {
                setSpaceHeld(false)
                return nil
            }
            return event
        default:
            return event
        }
    }

    /// 모든 오버레이 뷰에 스페이스 키 상태 전달
    private func setSpaceHeld(_ held: Bool) {
        for win in windows {
            (win.contentView as? SelectionDragView)?.spaceHeld = held
        }
    }

    /// 화살표 키: 커서를 1pt(Shift: 10pt) 워프시키고 화면 상태를 수동 갱신한다.
    /// CGWarpMouseCursorPosition 은 마우스 이벤트를 만들지 않으므로 뷰 갱신도 직접 한다.
    private func nudgeCursor(keyCode: Int, big: Bool) {
        let step: CGFloat = big ? 10 : 1
        var dx: CGFloat = 0
        var dy: CGFloat = 0 // CG 좌표계 (y 아래로 증가)
        switch keyCode {
        case kVK_LeftArrow:  dx = -step
        case kVK_RightArrow: dx = step
        case kVK_UpArrow:    dy = -step
        case kVK_DownArrow:  dy = step
        default: return
        }

        let cocoaMouse = NSEvent.mouseLocation
        let cg = ScreenMath.cgPoint(fromCocoa: cocoaMouse)
        let target = CGPoint(x: cg.x + dx, y: cg.y + dy)
        CGWarpMouseCursorPosition(target)
        _ = CGAssociateMouseAndMouseCursorPosition(1)

        // 새 커서 위치 (Cocoa 좌표: y 위로 증가 → dy 부호 반전)
        let newCocoa = CGPoint(x: cocoaMouse.x + dx, y: cocoaMouse.y - dy)
        refreshViews(at: newCocoa)
    }

    /// 모든 오버레이 뷰의 커서 종속 상태(돋보기, 드래그 중 rect)를 갱신
    private func refreshViews(at globalCocoaPoint: CGPoint) {
        for win in windows {
            (win.contentView as? SelectionDragView)?
                .refreshCursor(globalCocoaPoint: globalCocoaPoint)
        }
    }

    // MARK: - 종료 처리

    /// cocoaRect: 드래그 결과(Cocoa 전역 좌표). nil 또는 3×3pt 미만이면 취소.
    private func finish(with cocoaRect: CGRect?) {
        // continuation 이중 resume 방지 가드
        guard let cont = continuation else { return }
        continuation = nil

        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        NSCursor.arrow.set()

        // resume 전에 오버레이 창을 완전히 내린다 (캡처에 찍히면 안 됨)
        for win in windows {
            win.onCancel = nil
            win.onSpaceChange = nil
            win.contentView = nil
            win.orderOut(nil)
        }
        windows.removeAll()

        var result: CGRect?
        if let r = cocoaRect, r.width >= 3, r.height >= 3 {
            let cg = ScreenMath.cgRect(fromCocoa: r)
            lastSelectionRect = cg
            persistLastRect(cg)
            result = cg
        }
        cont.resume(returning: result)
    }

    private func persistLastRect(_ r: CGRect) {
        let arr: [Double] = [Double(r.origin.x), Double(r.origin.y),
                             Double(r.width), Double(r.height)]
        UserDefaults.standard.set(arr, forKey: SelectionController.defaultsKey)
    }
}

// MARK: - 오버레이 창

/// ESC/스페이스 키 입력을 받기 위해 canBecomeKey 를 켠 borderless 창
private final class SelectionOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?
    /// 스페이스 키 상태 변경 전달 (키 모니터가 없을 때의 예비 경로)
    var onSpaceChange: ((Bool) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            onCancel?()
        case kVK_Space:
            // 스페이스는 이동 모드 토글일 뿐, 아무것도 취소/확정하지 않는다
            onSpaceChange?(true)
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space {
            onSpaceChange?(false)
        } else {
            super.keyUp(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

// MARK: - 드래그 뷰

/// 어두운 배경 + 선택 영역 하이라이트 + 크기 라벨 + 프리즈 프레임 돋보기를 그리는 뷰
private final class SelectionDragView: NSView {
    /// 드래그 완료 시 Cocoa 전역 좌표 rect 전달 (취소면 nil)
    var onFinish: ((CGRect?) -> Void)?

    /// 이 화면의 프리즈 프레임 (돋보기 소스). 캡처 실패 시 nil → 돋보기 없음.
    var frozenFrame: CapturedImage?

    /// 스페이스 키가 눌린 동안 드래그는 크기 조절 대신 rect 전체 이동
    var spaceHeld = false

    private var startPoint: CGPoint?
    private var lastDragPoint: CGPoint?
    private var currentRect: CGRect? {
        didSet { needsDisplay = true }
    }
    /// 커서 위치 (뷰 좌표). 커서가 이 화면 위에 없으면 nil → 돋보기 숨김.
    private var cursorPoint: CGPoint? {
        didSet { needsDisplay = true }
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: 추적 영역 (mouseMoved 가 뷰까지 확실히 도달하도록)

    private var loupeTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = loupeTrackingArea {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.activeAlways, .mouseMoved,
                                            .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        loupeTrackingArea = area
    }

    // MARK: 마우스

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        startPoint = p
        lastDragPoint = p
        currentRect = CGRect(origin: p, size: .zero)
        cursorPoint = p
        NSCursor.crosshair.set()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        applyDrag(to: p)
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        cursorPoint = onScreenPoint(p)
    }

    override func mouseEntered(with event: NSEvent) {
        cursorPoint = onScreenPoint(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        cursorPoint = nil
    }

    override func mouseUp(with event: NSEvent) {
        guard startPoint != nil else {
            onFinish?(nil)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        applyDrag(to: p) // 스페이스 이동 중이었다면 마지막 이동분까지 반영
        let r = currentRect ?? CGRect(origin: p, size: .zero)
        startPoint = nil
        lastDragPoint = nil
        currentRect = nil

        guard r.width >= 3, r.height >= 3, let window = window else {
            onFinish?(nil) // 클릭만 하고 드래그 없음 → 취소
            return
        }
        let windowRect = convert(r, to: nil)
        let cocoaGlobalRect = window.convertToScreen(windowRect)
        onFinish?(cocoaGlobalRect)
    }

    /// 드래그 갱신. spaceHeld 면 rect 전체를 커서 이동량만큼 평행 이동,
    /// 아니면 시작점(앵커) 기준으로 크기 조절.
    /// 이동 시 앵커도 함께 옮기므로 스페이스를 떼면 새 geometry 에서 크기 조절이 이어진다.
    private func applyDrag(to p: CGPoint) {
        guard let s = startPoint else { return }
        if spaceHeld, let last = lastDragPoint {
            let dx = p.x - last.x
            let dy = p.y - last.y
            startPoint = CGPoint(x: s.x + dx, y: s.y + dy)
        }
        lastDragPoint = p
        if let anchor = startPoint {
            currentRect = SelectionDragView.rect(from: anchor, to: p)
        }
        cursorPoint = onScreenPoint(p)
    }

    /// 전역 Cocoa 좌표 기준으로 커서 종속 상태(돋보기/드래그 rect)를 수동 갱신.
    /// 화살표 키 워프처럼 마우스 이벤트가 발생하지 않는 이동 후에 호출된다.
    func refreshCursor(globalCocoaPoint: CGPoint) {
        guard let window else { return }
        let p = convert(window.convertPoint(fromScreen: globalCocoaPoint), from: nil)
        if startPoint != nil {
            applyDrag(to: p)
        } else {
            cursorPoint = onScreenPoint(p)
        }
    }

    /// p 가 이 화면(뷰) 위에 있으면 그대로, 아니면 nil (가장자리 오차 2pt 허용)
    private func onScreenPoint(_ p: CGPoint) -> CGPoint? {
        bounds.insetBy(dx: -2, dy: -2).contains(p) ? p : nil
    }

    // MARK: 키보드 (예비 경로 — 기본은 컨트롤러의 로컬 키 모니터가 처리)

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            onFinish?(nil)
        case kVK_Space:
            spaceHeld = true
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space {
            spaceHeld = false
        } else {
            super.keyUp(with: event)
        }
    }

    // MARK: 그리기

    override func draw(_ dirtyRect: NSRect) {
        // 전체를 알파 0.25 검정으로 덮고, 선택 영역은 even-odd 로 뚫는다
        let dimPath = NSBezierPath(rect: bounds)
        if let r = currentRect, r.width > 0, r.height > 0 {
            dimPath.append(NSBezierPath(rect: r))
            dimPath.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.25).setFill()
        dimPath.fill()

        if let r = currentRect, r.width > 0, r.height > 0 {
            // 1px 흰 테두리
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()

            drawSizeLabel(for: r)
        }

        drawLoupe()
    }

    /// 선택 영역 우하단 근처에 "W×H" 포인트 크기 라벨
    private func drawSizeLabel(for r: CGRect) {
        let text = "\(Int(round(r.width)))×\(Int(round(r.height)))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 6
        let padY: CGFloat = 3
        var box = CGRect(x: r.maxX - textSize.width - padX * 2,
                         y: r.minY - textSize.height - padY * 2 - 4,
                         width: textSize.width + padX * 2,
                         height: textSize.height + padY * 2)
        // 화면 밖이면 선택 영역 안쪽으로 이동
        if box.minY < bounds.minY + 2 {
            box.origin.y = r.minY + 4
        }
        if box.minX < bounds.minX + 2 {
            box.origin.x = r.minX + 4
        }
        if box.maxX > bounds.maxX - 2 {
            box.origin.x = bounds.maxX - box.width - 2
        }

        let bg = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        bg.fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + padX, y: box.minY + padY),
                                withAttributes: attrs)
    }

    // MARK: 돋보기 (프리즈 프레임 루페)

    private static let loupeSide: CGFloat = 120
    private static let loupeZoom: CGFloat = 8
    private static let loupeOffset: CGFloat = 24
    private static let loupeRadius: CGFloat = 10

    /// 커서 근처에 8배 확대 돋보기 + 좌표/크기 라벨을 그린다.
    private func drawLoupe() {
        guard let frozen = frozenFrame,
              let cursor = cursorPoint,
              let ctx = NSGraphicsContext.current?.cgContext else { return }

        let side = SelectionDragView.loupeSide
        let zoom = SelectionDragView.loupeZoom
        let offset = SelectionDragView.loupeOffset
        let radius = SelectionDragView.loupeRadius
        let gap: CGFloat = 6
        let margin: CGFloat = 8

        // 라벨 텍스트/크기를 먼저 계산 (배치에 필요)
        let labelText = loupeLabelText(for: cursor)
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let labelSize = (labelText as NSString).size(withAttributes: labelAttrs)
        let labelBox = CGSize(width: labelSize.width + 12, height: labelSize.height + 6)

        // 기본 위치: 커서 우하단 24pt. 화면 가장자리에서는 좌상단으로 반전.
        var origin = CGPoint(x: cursor.x + offset,
                             y: cursor.y - offset - side)
        if origin.x + side > bounds.maxX - margin {
            origin.x = cursor.x - offset - side
        }
        if origin.y - gap - labelBox.height < bounds.minY + margin {
            origin.y = cursor.y + offset
        }
        origin.x = max(bounds.minX + margin,
                       min(origin.x, bounds.maxX - margin - side))
        origin.y = max(bounds.minY + margin + gap + labelBox.height,
                       min(origin.y, bounds.maxY - margin - side))
        let loupeRect = CGRect(x: origin.x, y: origin.y, width: side, height: side)
        let center = CGPoint(x: loupeRect.midX, y: loupeRect.midY)
        let roundedPath = { NSBezierPath(roundedRect: loupeRect,
                                         xRadius: radius, yRadius: radius) }

        // 그림자 + 바탕 (이미지 밖 영역은 검정으로 남는다)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8,
                      color: NSColor.black.withAlphaComponent(0.45).cgColor)
        NSColor.black.setFill()
        roundedPath().fill()
        ctx.restoreGState()

        // 프리즈 프레임을 8배 확대해 그린다. 보간 없음 → 픽셀 그리드가 보인다.
        // 픽셀 이미지는 scale 로 나눈 포인트 크기로 그려서 커서 포인트 ↔ 픽셀 좌표를 일치시킨다.
        ctx.saveGState()
        roundedPath().addClip()
        ctx.interpolationQuality = .none
        let scale = max(frozen.scale, 1)
        let imagePointSize = CGSize(width: CGFloat(frozen.image.width) / scale,
                                    height: CGFloat(frozen.image.height) / scale)
        // 커서 지점(뷰 좌표)이 루페 중앙에 오도록 변환 후 화면 전체 이미지를 그린다
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -cursor.x, y: -cursor.y)
        ctx.draw(frozen.image, in: CGRect(origin: .zero, size: imagePointSize))
        ctx.restoreGState()

        // 중앙 십자선 (1px)
        ctx.saveGState()
        roundedPath().addClip()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        let cross = NSBezierPath()
        cross.lineWidth = 1
        cross.move(to: CGPoint(x: loupeRect.minX, y: center.y))
        cross.line(to: CGPoint(x: loupeRect.maxX, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: loupeRect.minY))
        cross.line(to: CGPoint(x: center.x, y: loupeRect.maxY))
        cross.stroke()
        ctx.restoreGState()

        // 흰 테두리
        NSColor.white.setStroke()
        let border = NSBezierPath(roundedRect: loupeRect.insetBy(dx: 0.5, dy: 0.5),
                                  xRadius: radius, yRadius: radius)
        border.lineWidth = 1.5
        border.stroke()

        // 루페 아래 라벨: 커서 좌표 (CG 전역, 포인트) + 드래그 중이면 W×H
        var labelRect = CGRect(x: loupeRect.midX - labelBox.width / 2,
                               y: loupeRect.minY - gap - labelBox.height,
                               width: labelBox.width,
                               height: labelBox.height)
        labelRect.origin.x = max(bounds.minX + 2,
                                 min(labelRect.origin.x,
                                     bounds.maxX - 2 - labelRect.width))
        let bg = NSBezierPath(roundedRect: labelRect, xRadius: 4, yRadius: 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        bg.fill()
        (labelText as NSString).draw(at: CGPoint(x: labelRect.minX + 6,
                                                 y: labelRect.minY + 3),
                                     withAttributes: labelAttrs)
    }

    /// "X, Y" (CG 전역 좌표, 포인트). 드래그 중이면 "  W×H" 추가.
    private func loupeLabelText(for cursor: CGPoint) -> String {
        var cg = CGPoint.zero
        if let window {
            let screenPoint = window.convertPoint(toScreen: convert(cursor, to: nil))
            cg = ScreenMath.cgPoint(fromCocoa: screenPoint)
        }
        var text = "\(Int(round(cg.x))), \(Int(round(cg.y)))"
        if startPoint != nil, let r = currentRect {
            text += "  \(Int(round(r.width)))×\(Int(round(r.height)))"
        }
        return text
    }

    private static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x),
               y: min(a.y, b.y),
               width: abs(a.x - b.x),
               height: abs(a.y - b.y))
    }
}
