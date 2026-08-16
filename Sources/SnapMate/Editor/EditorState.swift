import AppKit
import Combine
import CoreGraphics

/// 편집기 창 하나의 상태 (도구/색/주석/실행 취소 스택/베이스 이미지)
@MainActor
final class EditorState: ObservableObject {
    /// 실행 취소용 스냅샷
    struct Snapshot {
        let annotations: [Annotation]
        let baseImage: CGImage
        let canvasSize: CGSize
    }

    @Published var tool: EditorTool = .arrow {
        didSet { if tool != oldValue { onToolChanged?() } }
    }
    @Published var color: NSColor = .systemRed
    @Published var lineWidth: CGFloat = 4
    @Published var annotations: [Annotation] = []
    @Published var selectedID: UUID?
    @Published private(set) var baseImage: CGImage
    @Published private(set) var canvasSize: CGSize
    let scale: CGFloat

    @Published private(set) var undoStack: [Snapshot] = []
    @Published private(set) var redoStack: [Snapshot] = []
    private let maxUndoDepth = 50

    /// undo/redo/crop 등으로 캔버스 내용·크기가 바뀐 뒤 호출 (컨트롤러가 설정)
    var onContentChanged: (() -> Void)?
    /// 도구 전환 시 호출 (캔버스가 설정)
    var onToolChanged: (() -> Void)?

    // 툴바 버튼 → 창 컨트롤러 액션
    var saveAction: (() -> Void)?
    var saveAsAction: (() -> Void)?
    var copyAction: (() -> Void)?
    var ocrAction: (() -> Void)?
    var pinAction: (() -> Void)?
    /// 편집 중인 텍스트 확정 후 undo/redo (컨트롤러가 설정; nil 이면 즉시 undo/redo)
    var undoAction: (() -> Void)?
    var redoAction: (() -> Void)?

    init(captured: CapturedImage) {
        baseImage = captured.image
        scale = captured.scale
        canvasSize = captured.pointSize
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var selectedIndex: Int? {
        guard let id = selectedID else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    var selectedAnnotation: Annotation? {
        guard let i = selectedIndex else { return nil }
        return annotations[i]
    }

    /// 기존 배지 최대 번호 + 1
    var nextBadgeNumber: Int {
        var maxNumber = 0
        for a in annotations {
            if case .badge(_, let n) = a.shape { maxNumber = max(maxNumber, n) }
        }
        return maxNumber + 1
    }

    // MARK: - 실행 취소

    /// 모든 변경 직전에 호출
    func pushUndo() {
        undoStack.append(Snapshot(annotations: annotations,
                                  baseImage: baseImage,
                                  canvasSize: canvasSize))
        if undoStack.count > maxUndoDepth { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(Snapshot(annotations: annotations,
                                  baseImage: baseImage,
                                  canvasSize: canvasSize))
        restore(snapshot)
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(Snapshot(annotations: annotations,
                                  baseImage: baseImage,
                                  canvasSize: canvasSize))
        restore(snapshot)
    }

    private func restore(_ snapshot: Snapshot) {
        annotations = snapshot.annotations
        baseImage = snapshot.baseImage
        canvasSize = snapshot.canvasSize
        selectedID = nil
        onContentChanged?()
    }

    // MARK: - 주석 조작

    func addAnnotation(_ annotation: Annotation) {
        pushUndo()
        annotations.append(annotation)
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        pushUndo()
        annotations.remove(at: i)
        selectedID = nil
    }

    /// 선택 주석 이동 (드래그 시작 시 pushUndo 는 호출자가 담당)
    func moveSelected(by delta: CGPoint) {
        guard let i = selectedIndex else { return }
        annotations[i].move(by: delta)
    }

    // MARK: - 자르기

    /// 캔버스 포인트 좌표의 rect 로 base 이미지를 자른다.
    func applyCrop(_ rectInPoints: CGRect) {
        let clamped = rectInPoints.intersection(CGRect(origin: .zero, size: canvasSize))
        guard clamped.width >= 2, clamped.height >= 2 else { return }

        // 포인트 → 픽셀 (CGImage.cropping 은 top-left 원점 픽셀 좌표)
        var pixelRect = CGRect(x: clamped.minX * scale,
                               y: clamped.minY * scale,
                               width: clamped.width * scale,
                               height: clamped.height * scale).integral
        pixelRect = pixelRect.intersection(
            CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))
        guard pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = baseImage.cropping(to: pixelRect) else { return }

        pushUndo()
        baseImage = cropped
        canvasSize = CGSize(width: pixelRect.width / scale,
                            height: pixelRect.height / scale)
        let delta = CGPoint(x: -pixelRect.minX / scale, y: -pixelRect.minY / scale)
        for i in annotations.indices { annotations[i].move(by: delta) }
        selectedID = nil
        onContentChanged?()
    }

    // MARK: - 평탄화

    /// base + 주석을 픽셀 크기 비트맵으로 합성해 CapturedImage 반환
    func flatten() -> CapturedImage {
        let pw = baseImage.width
        let ph = baseImage.height
        // 원본 색공간 유지 (P3 캡처가 sRGB 로 강제 변환돼 색이 깎이는 것 방지)
        let baseSpace = baseImage.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard pw > 0, ph > 0,
              let space = baseSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return CapturedImage(image: baseImage, scale: scale)
        }

        // 사용자 공간 = 캔버스 포인트 좌표 (top-left 원점, y 아래로 증가)
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)

        // base 이미지 (flip 해제 후 그리기)
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: canvasSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(baseImage, in: CGRect(origin: .zero, size: canvasSize))
        ctx.restoreGState()

        // 텍스트 그리기를 위해 NSGraphicsContext 설정
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for annotation in annotations {
            annotation.draw(in: ctx, canvasSize: canvasSize, baseImage: baseImage)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let image = ctx.makeImage() else {
            return CapturedImage(image: baseImage, scale: scale)
        }
        return CapturedImage(image: image, scale: scale)
    }
}
