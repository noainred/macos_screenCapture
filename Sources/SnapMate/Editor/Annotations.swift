import AppKit
import CoreGraphics

/// 편집기 도구 종류
enum EditorTool: String, CaseIterable, Identifiable {
    case select
    case arrow
    case line
    case rect
    case ellipse
    case text
    case pen
    case highlighter
    case pixelate
    case badge
    case crop

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .pen: return "scribble"
        case .highlighter: return "highlighter"
        case .pixelate: return "checkerboard.rectangle"
        case .badge: return "1.circle"
        case .crop: return "crop"
        }
    }

    var tooltip: String {
        switch self {
        case .select: return "선택/이동 (Delete: 삭제)"
        case .arrow: return "화살표"
        case .line: return "직선"
        case .rect: return "사각형"
        case .ellipse: return "타원"
        case .text: return "텍스트"
        case .pen: return "펜"
        case .highlighter: return "형광펜"
        case .pixelate: return "픽셀화(모자이크)"
        case .badge: return "순번 배지"
        case .crop: return "자르기 (Return: 적용, ESC: 취소)"
        }
    }
}

/// 주석 하나. 캔버스 좌표(포인트, top-left 원점, y 아래로 증가) 기준.
struct Annotation: Identifiable {
    enum Shape {
        case arrow(from: CGPoint, to: CGPoint)
        case line(from: CGPoint, to: CGPoint)
        case rect(CGRect)
        case ellipse(CGRect)
        case text(origin: CGPoint, string: String, fontSize: CGFloat)
        case pen([CGPoint])
        case highlighter([CGPoint])
        case pixelate(CGRect)
        case badge(center: CGPoint, number: Int)
    }

    let id: UUID
    var shape: Shape
    var color: NSColor
    var lineWidth: CGFloat

    init(shape: Shape, color: NSColor, lineWidth: CGFloat) {
        self.id = UUID()
        self.shape = shape
        self.color = color
        self.lineWidth = lineWidth
    }

    // MARK: - 그리기 (텍스트 계열은 NSGraphicsContext.current 가 flipped 로 설정돼 있어야 함)

    func draw(in ctx: CGContext, canvasSize: CGSize, baseImage: CGImage) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch shape {
        case .arrow(let from, let to):
            drawArrow(in: ctx, from: from, to: to)

        case .line(let from, let to):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: from)
            ctx.addLine(to: to)
            ctx.strokePath()

        case .rect(let r):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            ctx.stroke(r)

        case .ellipse(let r):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: r)

        case .text(let origin, let string, let fontSize):
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: fontSize),
                .foregroundColor: color,
            ]
            (string as NSString).draw(at: origin, withAttributes: attrs)

        case .pen(let points):
            strokePolyline(in: ctx, points: points,
                           color: color.cgColor, width: lineWidth)

        case .highlighter(let points):
            strokePolyline(in: ctx, points: points,
                           color: color.withAlphaComponent(0.35).cgColor,
                           width: lineWidth * 4)

        case .pixelate(let r):
            drawPixelate(in: ctx, rect: r, canvasSize: canvasSize, baseImage: baseImage)

        case .badge(let center, let number):
            drawBadge(in: ctx, center: center, number: number)
        }
    }

    private func drawArrow(in ctx: CGContext, from: CGPoint, to: CGPoint) {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }

        let headLength = min(max(12, lineWidth * 4), length)
        let headWidth = headLength * 0.8
        let ux = dx / length
        let uy = dy / length
        // 화살촉 밑변 중심
        let base = CGPoint(x: to.x - ux * headLength, y: to.y - uy * headLength)
        let px = -uy
        let py = ux

        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: from)
        ctx.addLine(to: base)
        ctx.strokePath()

        // 채운 삼각형 화살촉
        ctx.setFillColor(color.cgColor)
        ctx.move(to: to)
        ctx.addLine(to: CGPoint(x: base.x + px * headWidth / 2, y: base.y + py * headWidth / 2))
        ctx.addLine(to: CGPoint(x: base.x - px * headWidth / 2, y: base.y - py * headWidth / 2))
        ctx.closePath()
        ctx.fillPath()
    }

    private func strokePolyline(in ctx: CGContext, points: [CGPoint],
                                color: CGColor, width: CGFloat) {
        guard let first = points.first else { return }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if points.count == 1 {
            ctx.setFillColor(color)
            let r = width / 2
            ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r,
                                       width: width, height: width))
            return
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.move(to: first)
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath()
    }

    private func drawPixelate(in ctx: CGContext, rect: CGRect,
                              canvasSize: CGSize, baseImage: CGImage) {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        // 소스와 대상이 같은 영역을 가리키도록, 캔버스 밖으로 나간 부분은 먼저 잘라낸다
        let clamped = rect.intersection(CGRect(origin: .zero, size: canvasSize))
        guard clamped.width >= 1, clamped.height >= 1 else { return }
        // 캔버스 포인트 → base 이미지 픽셀 좌표 (CGImage.cropping 은 top-left 원점)
        let sx = CGFloat(baseImage.width) / canvasSize.width
        let sy = CGFloat(baseImage.height) / canvasSize.height
        var pixelRect = CGRect(x: clamped.minX * sx, y: clamped.minY * sy,
                               width: clamped.width * sx,
                               height: clamped.height * sy).integral
        pixelRect = pixelRect.intersection(
            CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))
        guard pixelRect.width >= 1, pixelRect.height >= 1,
              let small = Annotation.pixelatedImage(from: baseImage, pixelRect: pixelRect)
        else { return }

        // flipped 좌표계에서 이미지가 뒤집히지 않도록 로컬 flip
        ctx.saveGState()
        ctx.clip(to: clamped)
        ctx.interpolationQuality = .none
        ctx.translateBy(x: 0, y: clamped.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(small, in: CGRect(x: clamped.minX, y: 0,
                                   width: clamped.width, height: clamped.height))
        ctx.restoreGState()
    }

    private func drawBadge(in ctx: CGContext, center: CGPoint, number: Int) {
        let radius = badgeRadius
        let circle = CGRect(x: center.x - radius, y: center.y - radius,
                            width: radius * 2, height: radius * 2)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: circle)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: max(12, radius * 1.05)),
            .foregroundColor: NSColor.white,
        ]
        let str = "\(number)" as NSString
        let size = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: center.x - size.width / 2,
                             y: center.y - size.height / 2),
                 withAttributes: attrs)
    }

    private var badgeRadius: CGFloat { 10 + lineWidth * 1.5 }

    /// base 이미지의 pixelRect 영역을 1/12 로 축소한 이미지 (모자이크 소스)
    static func pixelatedImage(from base: CGImage, pixelRect: CGRect) -> CGImage? {
        guard let cropped = base.cropping(to: pixelRect),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let sw = max(1, Int(pixelRect.width / 12))
        let sh = max(1, Int(pixelRect.height / 12))
        guard let ctx = CGContext(data: nil, width: sw, height: sh,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        return ctx.makeImage()
    }

    // MARK: - hitTest / move / bounds

    func hitTest(_ point: CGPoint) -> Bool {
        let tol = max(6, lineWidth + 3)
        switch shape {
        case .arrow(let a, let b):
            if Annotation.distance(point, toSegment: a, b) <= tol { return true }
            // 화살촉 날개는 선분 축에서 headWidth/2 만큼 벌어지므로 끝점 주변을 추가 판정
            let length = hypot(b.x - a.x, b.y - a.y)
            let headLength = min(max(12, lineWidth * 4), max(length, 1))
            let headRadius = headLength * 0.5 + 3
            return hypot(point.x - b.x, point.y - b.y) <= max(tol, headRadius)
        case .line(let a, let b):
            return Annotation.distance(point, toSegment: a, b) <= tol
        case .rect(let r):
            return Annotation.nearRectBorder(point, rect: r, tolerance: tol)
        case .ellipse(let r):
            return Annotation.nearEllipseBorder(point, rect: r, tolerance: tol)
        case .text:
            return boundingRect.insetBy(dx: -4, dy: -4).contains(point)
        case .pen(let pts):
            return Annotation.nearPolyline(point, points: pts, tolerance: tol)
        case .highlighter(let pts):
            return Annotation.nearPolyline(point, points: pts,
                                           tolerance: max(tol, lineWidth * 2 + 4))
        case .pixelate(let r):
            return r.contains(point)
        case .badge(let center, _):
            return hypot(point.x - center.x, point.y - center.y) <= badgeRadius + 3
        }
    }

    mutating func move(by delta: CGPoint) {
        func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + delta.x, y: p.y + delta.y) }
        switch shape {
        case .arrow(let a, let b): shape = .arrow(from: shift(a), to: shift(b))
        case .line(let a, let b): shape = .line(from: shift(a), to: shift(b))
        case .rect(let r): shape = .rect(r.offsetBy(dx: delta.x, dy: delta.y))
        case .ellipse(let r): shape = .ellipse(r.offsetBy(dx: delta.x, dy: delta.y))
        case .text(let o, let s, let f): shape = .text(origin: shift(o), string: s, fontSize: f)
        case .pen(let pts): shape = .pen(pts.map(shift))
        case .highlighter(let pts): shape = .highlighter(pts.map(shift))
        case .pixelate(let r): shape = .pixelate(r.offsetBy(dx: delta.x, dy: delta.y))
        case .badge(let c, let n): shape = .badge(center: shift(c), number: n)
        }
    }

    /// 선택 하이라이트용 대략적 경계 사각형
    var boundingRect: CGRect {
        switch shape {
        case .arrow(let a, let b), .line(let a, let b):
            return Annotation.rect(from: a, to: b).insetBy(dx: -lineWidth, dy: -lineWidth)
        case .rect(let r), .ellipse(let r), .pixelate(let r):
            return r
        case .text(let origin, let string, let fontSize):
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: fontSize)
            ]
            let size = (string as NSString).size(withAttributes: attrs)
            return CGRect(origin: origin, size: size)
        case .pen(let pts):
            return Annotation.bounds(of: pts).insetBy(dx: -lineWidth, dy: -lineWidth)
        case .highlighter(let pts):
            let w = lineWidth * 2
            return Annotation.bounds(of: pts).insetBy(dx: -w, dy: -w)
        case .badge(let c, _):
            let r = badgeRadius
            return CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        }
    }

    // MARK: - 기하 유틸

    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    static func bounds(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 < 0.0001 { return hypot(p.x - a.x, p.y - a.y) }
        var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2
        t = max(0, min(1, t))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func nearPolyline(_ p: CGPoint, points: [CGPoint], tolerance: CGFloat) -> Bool {
        if points.count == 1 {
            return hypot(p.x - points[0].x, p.y - points[0].y) <= tolerance
        }
        for i in 0..<(points.count - 1) {
            if distance(p, toSegment: points[i], points[i + 1]) <= tolerance { return true }
        }
        return false
    }

    static func nearRectBorder(_ p: CGPoint, rect r: CGRect, tolerance: CGFloat) -> Bool {
        let outer = r.insetBy(dx: -tolerance, dy: -tolerance)
        let inner = r.insetBy(dx: tolerance, dy: tolerance)
        if !outer.contains(p) { return false }
        if inner.width <= 0 || inner.height <= 0 { return true }
        return !inner.contains(p)
    }

    static func nearEllipseBorder(_ p: CGPoint, rect r: CGRect, tolerance: CGFloat) -> Bool {
        let rx = r.width / 2
        let ry = r.height / 2
        guard rx > 0.5, ry > 0.5 else {
            return nearRectBorder(p, rect: r, tolerance: tolerance)
        }
        let nx = (p.x - r.midX) / rx
        let ny = (p.y - r.midY) / ry
        let v = sqrt(nx * nx + ny * ny) // 1 이면 테두리 위
        // 정중앙 근처: 가장 가까운 테두리까지의 거리는 min(rx, ry)
        guard v > 0.001 else { return min(rx, ry) <= tolerance }
        // 중심→p 실제 거리 d 기준 테두리까지의 근사 거리 = d·|v-1|/v (장축 방향 과대 판정 방지)
        let d = hypot(nx * rx, ny * ry)
        return d * abs(v - 1) / v <= tolerance
    }
}
