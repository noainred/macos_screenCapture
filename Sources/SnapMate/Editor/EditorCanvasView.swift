import AppKit
import Carbon.HIToolbox

/// 주석 편집 캔버스. 포인트 단위, flipped(top-left 원점) 좌표계.
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    private let state: EditorState

    // 진행 중인 드래그 상태
    private var dragStart: CGPoint?
    private var draft: Annotation?
    private var cropRect: CGRect?
    private var isDraggingSelection = false
    private var didPushUndoForDrag = false
    private var lastDragPoint: CGPoint = .zero

    // 인라인 텍스트 편집
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    private var textFontSize: CGFloat = 22
    /// 편집 시작 시점의 색 (도중에 색을 바꿔도 화면 표시와 커밋 색이 일치하도록)
    private var textEditingColor: NSColor = .systemRed
    private var isEndingTextEditing = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(state: EditorState) {
        self.state = state
        super.init(frame: CGRect(origin: .zero, size: state.canvasSize))
        wantsLayer = true
        state.onToolChanged = { [weak self] in self?.toolDidChange() }
    }

    required init?(coder: NSCoder) {
        fatalError("사용하지 않음")
    }

    private func toolDidChange() {
        endTextEditing(commit: true)
        dragStart = nil
        draft = nil
        if state.tool != .crop { cropRect = nil }
        if state.tool != .select { state.selectedID = nil }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func resetCursorRects() {
        discardCursorRects()
        let cursor: NSCursor
        switch state.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    /// 저장/복사 직전 등, 편집 중인 텍스트를 확정한다.
    func commitTextEditingIfNeeded() {
        endTextEditing(commit: true)
    }

    // MARK: - 그리기

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let canvasSize = state.canvasSize
        let base = state.baseImage

        // 베이스 이미지 (flipped 뷰에서 뒤집히지 않도록 로컬 flip)
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: canvasSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(base, in: CGRect(origin: .zero, size: canvasSize))
        ctx.restoreGState()

        for annotation in state.annotations {
            annotation.draw(in: ctx, canvasSize: canvasSize, baseImage: base)
        }
        draft?.draw(in: ctx, canvasSize: canvasSize, baseImage: base)

        // 선택 하이라이트 (점선)
        if let selected = state.selectedAnnotation {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(selected.boundingRect.insetBy(dx: -4, dy: -4))
            ctx.restoreGState()
        }

        // 자르기 오버레이
        if let crop = cropRect, crop.width > 0, crop.height > 0 {
            drawCropOverlay(in: ctx, crop: crop)
        }
    }

    private func drawCropOverlay(in ctx: CGContext, crop: CGRect) {
        ctx.saveGState()
        // 바깥 어둡게 (even-odd)
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(crop)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.fillPath(using: .evenOdd)

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        ctx.stroke(crop)
        ctx.restoreGState()

        // 크기 + 안내 라벨
        let label = "\(Int(crop.width))×\(Int(crop.height))pt   ↩ 적용 · ⎋ 취소"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = label as NSString
        let size = str.size(withAttributes: attrs)
        var origin = CGPoint(x: crop.minX + 4, y: crop.maxY + 6)
        if origin.y + size.height > bounds.maxY - 2 {
            origin.y = max(2, crop.minY - size.height - 6)
        }
        origin.x = min(max(2, origin.x), max(2, bounds.maxX - size.width - 6))
        let bg = CGRect(x: origin.x - 4, y: origin.y - 2,
                        width: size.width + 8, height: size.height + 4)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.65).cgColor)
        let rounded = CGPath(roundedRect: bg, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.addPath(rounded)
        ctx.fillPath()
        ctx.restoreGState()
        str.draw(at: origin, withAttributes: attrs)
    }

    // MARK: - 마우스

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        endTextEditing(commit: true)
        let p = clamp(convert(event.locationInWindow, from: nil))

        switch state.tool {
        case .select:
            var hit: Annotation?
            for annotation in state.annotations.reversed() where annotation.hitTest(p) {
                hit = annotation
                break
            }
            state.selectedID = hit?.id
            isDraggingSelection = (hit != nil)
            didPushUndoForDrag = false
            lastDragPoint = p

        case .text:
            beginTextEditing(at: p)

        case .badge:
            let annotation = Annotation(
                shape: .badge(center: p, number: state.nextBadgeNumber),
                color: state.color, lineWidth: state.lineWidth)
            state.addAnnotation(annotation)

        case .crop:
            dragStart = p
            cropRect = CGRect(origin: p, size: .zero)

        case .pen:
            dragStart = p
            draft = Annotation(shape: .pen([p]),
                               color: state.color, lineWidth: state.lineWidth)

        case .highlighter:
            dragStart = p
            draft = Annotation(shape: .highlighter([p]),
                               color: state.color, lineWidth: state.lineWidth)

        case .arrow, .line, .rect, .ellipse, .pixelate:
            dragStart = p
            draft = nil
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = clamp(convert(event.locationInWindow, from: nil))

        switch state.tool {
        case .select:
            guard isDraggingSelection, state.selectedIndex != nil else { return }
            if !didPushUndoForDrag {
                state.pushUndo()
                didPushUndoForDrag = true
            }
            state.moveSelected(by: CGPoint(x: p.x - lastDragPoint.x,
                                           y: p.y - lastDragPoint.y))
            lastDragPoint = p

        case .crop:
            guard let start = dragStart else { return }
            cropRect = Annotation.rect(from: start, to: p)

        case .pen, .highlighter:
            appendDraftPoint(p)

        case .arrow, .line, .rect, .ellipse, .pixelate:
            guard let start = dragStart else { return }
            draft = makeDraft(from: start, to: p)

        case .text, .badge:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = clamp(convert(event.locationInWindow, from: nil))

        switch state.tool {
        case .select:
            isDraggingSelection = false

        case .crop:
            if let crop = cropRect, crop.width < 4 || crop.height < 4 {
                cropRect = nil
            }

        case .pen, .highlighter:
            if let draft { state.addAnnotation(draft) }
            self.draft = nil

        case .arrow, .line:
            if let start = dragStart,
               hypot(p.x - start.x, p.y - start.y) >= 3,
               let final = makeDraft(from: start, to: p) {
                state.addAnnotation(final)
            }
            draft = nil

        case .rect, .ellipse, .pixelate:
            // 축 정렬 드래그로 생기는 0폭/0높이 도형(보이지 않고 선택 불가) 방지:
            // 대각선 길이가 아니라 양쪽 변 길이를 모두 검사한다
            if let start = dragStart {
                let r = Annotation.rect(from: start, to: p)
                if r.width >= 3, r.height >= 3,
                   let final = makeDraft(from: start, to: p) {
                    state.addAnnotation(final)
                }
            }
            draft = nil

        case .text, .badge:
            break
        }
        dragStart = nil
        needsDisplay = true
    }

    private func makeDraft(from start: CGPoint, to end: CGPoint) -> Annotation? {
        let shape: Annotation.Shape
        switch state.tool {
        case .arrow: shape = .arrow(from: start, to: end)
        case .line: shape = .line(from: start, to: end)
        case .rect: shape = .rect(Annotation.rect(from: start, to: end))
        case .ellipse: shape = .ellipse(Annotation.rect(from: start, to: end))
        case .pixelate: shape = .pixelate(Annotation.rect(from: start, to: end))
        default: return nil
        }
        return Annotation(shape: shape, color: state.color, lineWidth: state.lineWidth)
    }

    private func appendDraftPoint(_ p: CGPoint) {
        guard var current = draft else { return }
        switch current.shape {
        case .pen(var pts):
            pts.append(p)
            current.shape = .pen(pts)
        case .highlighter(var pts):
            pts.append(p)
            current.shape = .highlighter(pts)
        default:
            return
        }
        draft = current
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, p.x), state.canvasSize.width),
                y: min(max(0, p.y), state.canvasSize.height))
    }

    // MARK: - 키보드

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete:
            if state.selectedID != nil {
                state.deleteSelected()
                needsDisplay = true
                return
            }

        case kVK_Escape:
            // ESC 는 창을 닫지 않고 현재 동작만 취소
            if cropRect != nil {
                cropRect = nil
            } else if draft != nil {
                draft = nil
                dragStart = nil
            } else if state.selectedID != nil {
                state.selectedID = nil
            }
            needsDisplay = true
            return

        case kVK_Return, kVK_ANSI_KeypadEnter:
            if state.tool == .crop, let crop = cropRect {
                cropRect = nil
                state.applyCrop(crop)
                return
            }

        default:
            break
        }
        super.keyDown(with: event)
    }

    // MARK: - 인라인 텍스트 편집

    private func beginTextEditing(at p: CGPoint) {
        endTextEditing(commit: true)
        let fontSize = 14 + state.lineWidth * 2
        textFontSize = fontSize
        textOrigin = p
        textEditingColor = state.color

        let field = NSTextField(frame: CGRect(x: p.x, y: p.y,
                                              width: 200, height: fontSize + 10))
        field.font = .boldSystemFont(ofSize: fontSize)
        field.textColor = state.color
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.6)
        field.focusRingType = .default
        field.placeholderString = "텍스트 입력"
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
    }

    private func endTextEditing(commit: Bool) {
        guard let field = textField, !isEndingTextEditing else { return }
        isEndingTextEditing = true
        defer { isEndingTextEditing = false }
        textField = nil
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        window?.makeFirstResponder(self)

        if commit, !string.isEmpty {
            let annotation = Annotation(
                shape: .text(origin: textOrigin, string: string, fontSize: textFontSize),
                color: textEditingColor, lineWidth: state.lineWidth)
            state.addAnnotation(annotation)
        }
        needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = textField else { return }
        // 입력에 맞춰 폭 조절
        let width = max(80, field.intrinsicContentSize.width + 20)
        var frame = field.frame
        frame.size.width = width
        field.frame = frame
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endTextEditing(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endTextEditing(commit: false)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endTextEditing(commit: true)
            return true
        }
        return false
    }
}
