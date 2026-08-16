import AppKit

/// 스크롤 캡처 컨트롤러.
///
/// 영역을 선택한 뒤 사용자가 대상 창을 스크롤하면서 "캡처 추가"를 누를 때마다
/// 같은 영역을 다시 캡처하고, 이전 조각과의 세로 겹침(overlap)을 자동으로 찾아
/// 하나의 긴 이미지로 이어붙인다.
@MainActor
final class ScrollCaptureController {
    static let shared = ScrollCaptureController()

    private init() {}

    // MARK: - 상수

    /// 겹침 탐색 최소/가장자리 여유 (풀스케일 픽셀)
    private static let minOverlapPx = 8
    /// 다운샘플 그레이스케일 최대 가로 픽셀
    private static let downsampleMaxWidth = 64
    /// "신뢰할 수 있는 겹침 없음" 판정 MAD 임계값 (0~255 평균)
    private static let madThreshold: Double = 12.0
    /// "동일 조각(스크롤 안 함)" 판정 MAD 임계값
    private static let identicalMADThreshold: Double = 0.8
    /// 합성 이미지 최대 높이 (픽셀)
    private static let maxCompositeHeight = 30_000

    private static let defaultHelpText = "창을 스크롤한 뒤 '캡처 추가'를 누르세요"

    // MARK: - 세션 상태

    private var isActive = false
    private var sessionID = 0
    private var selectionRect: CGRect?      // CG 전역 좌표(포인트)
    private var pieces: [CGImage] = []      // 캡처 조각 (픽셀)
    private var overlaps: [Int] = []        // overlaps[i] = 조각 i-1 과 i 의 겹침(픽셀), overlaps[0] = 0
    private var scale: CGFloat = 2.0        // 첫 조각의 디스플레이 배율

    private var panel: ScrollControlPanel?
    private var titleLabel: NSTextField?
    private var helpLabel: NSTextField?
    private var addButton: NSButton?
    private var keyMonitor: Any?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var isCapturing = false
    private var flashGeneration = 0

    // MARK: - 공개 API

    /// 스크롤 캡처 세션: 영역 선택 → 사용자가 스크롤하며 조각을 추가 → 세로로 이어붙인 합성 이미지 반환. 취소 시 nil.
    func begin() async -> CapturedImage? {
        // 재진입 방지
        if isActive { return nil }
        isActive = true
        sessionID &+= 1
        defer { resetSession() } // 모든 경로에서 패널/모니터/상태 정리 보장

        // 1) 영역 선택
        guard let rect = await SelectionController.shared.beginSelection() else { return nil }

        // 2) 첫 조각 즉시 캡처 (captureRect 는 자기 창을 제외하므로 패널은 찍히지 않음)
        let first: CapturedImage
        do {
            first = try await CaptureEngine.shared.captureRect(rect)
        } catch {
            NSLog("SnapMate 스크롤 캡처: 첫 캡처 실패 — %@", error.localizedDescription)
            return nil
        }

        selectionRect = rect
        pieces = [first.image]
        overlaps = [0]
        scale = first.scale

        // 3) 컨트롤 패널 표시 + ESC 모니터
        showPanel(for: rect)

        // 4) 완료(true) / 취소(false) 대기
        let done = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            self.continuation = cont
        }
        teardownPanel() // finish() 에서 이미 닫았지만 안전하게 한 번 더

        guard done else { return nil }
        guard let composite = makeComposite() else { return nil }
        return CapturedImage(image: composite, scale: scale)
    }

    // MARK: - 세션 종료/정리

    /// done = true → 완료, false → 취소. CheckedContinuation 은 정확히 한 번만 resume.
    private func finish(_ done: Bool) {
        let cont = continuation
        continuation = nil
        teardownPanel()
        cont?.resume(returning: done)
    }

    private func teardownPanel() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let p = panel {
            p.onEsc = nil
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
        titleLabel = nil
        helpLabel = nil
        addButton = nil
    }

    private func resetSession() {
        teardownPanel()
        pieces = []
        overlaps = []
        selectionRect = nil
        isCapturing = false
        flashGeneration &+= 1
        isActive = false
    }

    // MARK: - 컨트롤 패널

    private func showPanel(for rect: CGRect) {
        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        titleLabel = title

        let help = NSTextField(labelWithString: ScrollCaptureController.defaultHelpText)
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        helpLabel = help

        let add = NSButton(title: "＋ 캡처 추가", target: self, action: #selector(addCaptureTapped))
        let done = NSButton(title: "완료", target: self, action: #selector(doneTapped))
        let cancel = NSButton(title: "취소", target: self, action: #selector(cancelTapped))
        for button in [add, done, cancel] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
        }
        addButton = add

        let buttonRow = NSStackView(views: [add, done, cancel])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let stack = NSStackView(views: [title, help, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true

        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        stack.layoutSubtreeIfNeeded()
        var size = stack.fittingSize
        if size.width < 240 { size.width = 240 }
        if size.height < 70 { size.height = 70 }

        let panel = ScrollControlPanel(contentRect: CGRect(origin: .zero, size: size),
                                       styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered,
                                       defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = effect
        panel.onEsc = { [weak self] in self?.finish(false) }
        self.panel = panel

        panel.setFrameOrigin(panelOrigin(for: rect, panelSize: size))
        panel.makeKeyAndOrderFront(nil) // nonactivating 이므로 다른 앱의 활성 상태를 뺏지 않음

        updateTitle()

        // ESC 취소용 로컬 키 모니터
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event } // 53 = ESC
            self?.finish(false)
            return nil
        }
    }

    /// 선택 영역 바로 아래(공간 없으면 위)에 패널을 배치. 화면 visibleFrame 안으로 클램프.
    /// rect 는 CG 전역 좌표 → 창 배치는 Cocoa 좌표로 변환해 계산.
    private func panelOrigin(for rect: CGRect, panelSize: CGSize) -> CGPoint {
        let cocoaSel = ScreenMath.cocoaRect(fromCG: rect)
        let screen = NSScreen.screens.first { $0.frame.intersects(cocoaSel) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame
            ?? CGRect(x: cocoaSel.minX, y: cocoaSel.minY - 200,
                      width: max(cocoaSel.width, panelSize.width),
                      height: cocoaSel.height + 400)
        let gap: CGFloat = 8

        var origin = CGPoint(x: cocoaSel.midX - panelSize.width / 2,
                             y: cocoaSel.minY - gap - panelSize.height) // 시각적으로 영역 '아래'
        if origin.y < visible.minY {
            origin.y = cocoaSel.maxY + gap // 아래에 공간이 없으면 '위'
        }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - panelSize.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - panelSize.height - 8)
        return origin
    }

    private func updateTitle() {
        let heightPt = Int((CGFloat(currentTotalPixels()) / max(scale, 0.01)).rounded())
        titleLabel?.stringValue = "스크롤 캡처 — \(pieces.count)장 (높이 \(heightPt) pt)"
    }

    /// 도움말 라벨에 경고 메시지를 잠깐 표시했다가 원래 문구로 되돌린다.
    private func flashHelp(_ message: String) {
        flashGeneration &+= 1
        let generation = flashGeneration
        helpLabel?.stringValue = message
        helpLabel?.textColor = .systemOrange
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.flashGeneration == generation, let label = self.helpLabel else { return }
            label.stringValue = ScrollCaptureController.defaultHelpText
            label.textColor = .secondaryLabelColor
        }
    }

    // MARK: - 버튼 액션

    @objc private func addCaptureTapped() {
        guard continuation != nil, !isCapturing, let rect = selectionRect else { return }
        isCapturing = true
        addButton?.isEnabled = false
        let sid = sessionID
        Task { @MainActor [weak self] in
            guard let self else { return }
            var captured: CapturedImage?
            do {
                captured = try await CaptureEngine.shared.captureRect(rect)
            } catch {
                captured = nil
            }
            // 캡처 중 세션이 끝났거나 새 세션이 시작됐으면 무시
            guard self.sessionID == sid else { return }
            self.isCapturing = false
            self.addButton?.isEnabled = true
            guard self.continuation != nil else { return }
            if let captured {
                self.appendPiece(captured.image)
            } else {
                self.flashHelp("캡처에 실패했습니다. 다시 시도하세요")
            }
        }
    }

    @objc private func doneTapped() {
        finish(true)
    }

    @objc private func cancelTapped() {
        finish(false)
    }

    // MARK: - 스티칭 (모든 계산은 픽셀 단위)

    private func appendPiece(_ new: CGImage) {
        guard let prev = pieces.last else { return }
        let result = ScrollCaptureController.bestOverlap(prev: prev, next: new)
        if result.isIdentical {
            // 사용자가 스크롤하지 않음 → 추가하지 않음
            flashHelp("스크롤 후 다시 시도하세요")
            return
        }
        pieces.append(new)
        overlaps.append(result.overlap)
        updateTitle()
    }

    /// 현재까지의 합성 높이 (픽셀, 캡 미적용)
    private func currentTotalPixels() -> Int {
        var total = 0
        for (i, piece) in pieces.enumerated() {
            total += piece.height - (i == 0 ? 0 : overlaps[i])
        }
        return max(total, 0)
    }

    /// 조각들을 겹침만큼 물리며 위에서 아래로 이어붙인 합성 이미지 생성.
    /// 총 높이가 캡을 넘으면 그 이후 조각은 무시한다.
    private func makeComposite() -> CGImage? {
        guard let first = pieces.first else { return nil }
        if pieces.count == 1 { return first }

        // 각 조각의 '합성 이미지 상단으로부터의 오프셋(top)' 계산 + 높이 캡 적용
        var placements: [(image: CGImage, top: Int)] = [(first, 0)]
        var total = first.height
        for i in 1..<pieces.count {
            let piece = pieces[i]
            let top = total - overlaps[i]
            let newTotal = max(total, top + piece.height)
            if newTotal > ScrollCaptureController.maxCompositeHeight { break }
            placements.append((piece, top))
            total = newTotal
        }
        if placements.count == 1 { return first }

        let width = first.width
        guard width >= 1, total >= 1,
              let ctx = CGContext(data: nil,
                                  width: width,
                                  height: total,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return first
        }
        ctx.interpolationQuality = .none

        // CGContext 원점은 좌하단 → top 오프셋을 y 로 변환해 그린다
        for placement in placements {
            let h = placement.image.height
            let y = total - placement.top - h
            ctx.draw(placement.image,
                     in: CGRect(x: 0, y: y,
                                width: placement.image.width, height: h))
        }
        return ctx.makeImage() ?? first
    }

    // MARK: - 겹침 탐색

    private struct OverlapResult {
        let overlap: Int      // 풀스케일 픽셀
        let mad: Double       // 최적 후보의 평균 절대 차이 (0~255)
        let isIdentical: Bool // 이전 조각과 사실상 동일 (스크롤 안 함)
    }

    private struct GrayData {
        let data: [UInt8]  // row-major, 첫 행 = 이미지 최상단
        let width: Int
        let height: Int
    }

    /// 이전 조각의 '아래 o 행'과 새 조각의 '위 o 행'의 MAD 가 최소가 되는 겹침 o 를 찾는다.
    /// 후보 범위: o ∈ [8, min(prevH, newH) - 8] (풀스케일 픽셀). 다운샘플(가로 ≤ 64) 그레이스케일에서 비교.
    private static func bestOverlap(prev: CGImage, next: CGImage) -> OverlapResult {
        let noOverlap = OverlapResult(overlap: 0, mad: .infinity, isIdentical: false)

        guard prev.width == next.width, prev.width >= 1 else { return noOverlap }
        let fullMin = min(prev.height, next.height)
        let minO = minOverlapPx
        let maxO = fullMin - minOverlapPx
        guard maxO >= minO,
              let a = grayscale(prev, maxWidth: downsampleMaxWidth),
              let b = grayscale(next, maxWidth: downsampleMaxWidth),
              a.width == b.width, a.width >= 1
        else { return noOverlap }

        let w = a.width
        let factor = Double(w) / Double(prev.width) // 다운샘플 배율 (행/픽셀 동일 비율)

        // 조각 전체가 동일한지 검사 (스크롤 안 함)
        if a.height == b.height {
            var sum = 0.0
            let count = w * a.height
            for i in 0..<count {
                sum += abs(Double(a.data[i]) - Double(b.data[i]))
            }
            let wholeMAD = sum / Double(count)
            if wholeMAD < identicalMADThreshold {
                return OverlapResult(overlap: fullMin, mad: wholeMAD, isIdentical: true)
            }
        }

        var bestO = 0
        var bestMAD = Double.infinity
        let maxODs = min(a.height, b.height)
        if maxODs >= 1 {
            for oDs in 1...maxODs {
                let fullO = Int((Double(oDs) / factor).rounded())
                guard fullO >= minO, fullO <= maxO else { continue }
                let aStart = (a.height - oDs) * w // prev 의 아래 oDs 행 시작
                var sum = 0.0
                for i in 0..<(oDs * w) {
                    sum += abs(Double(a.data[aStart + i]) - Double(b.data[i]))
                }
                let mad = sum / Double(oDs * w)
                // 동률이면 더 큰 겹침을 선호 (중복 이어붙임 방지)
                if mad <= bestMAD {
                    bestMAD = mad
                    bestO = fullO
                }
            }
        }

        // 신뢰할 수 있는 겹침 없음 → 통째로 이어붙임 (o = 0)
        if bestO == 0 || bestMAD > madThreshold {
            return OverlapResult(overlap: 0, mad: bestMAD, isIdentical: false)
        }
        // 거의 전체 높이가 겹치고 MAD ≈ 0 → 스크롤 안 한 것으로 간주
        let nearFullMargin = max(16, Int((2.0 / factor).rounded()))
        if bestMAD < identicalMADThreshold, bestO >= fullMin - nearFullMargin {
            return OverlapResult(overlap: bestO, mad: bestMAD, isIdentical: true)
        }
        return OverlapResult(overlap: bestO, mad: bestMAD, isIdentical: false)
    }

    /// 이미지를 가로 maxWidth 이하 그레이스케일로 다운샘플해 픽셀 바이트를 읽는다.
    private static func grayscale(_ image: CGImage, maxWidth: Int) -> GrayData? {
        guard image.width >= 1, image.height >= 1 else { return nil }
        let w = min(maxWidth, image.width)
        let h = max(1, Int((Double(image.height) * Double(w) / Double(image.width)).rounded()))
        var data = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(data: base,
                                      width: w,
                                      height: h,
                                      bitsPerComponent: 8,
                                      bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            return true
        }
        guard drawn else { return nil }
        return GrayData(data: data, width: w, height: h)
    }
}

// MARK: - 컨트롤 패널 창

/// 앱을 활성화하지 않고도 키 입력(ESC)을 받을 수 있는 떠 있는 패널
private final class ScrollControlPanel: NSPanel {
    var onEsc: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            onEsc?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEsc?()
    }
}
