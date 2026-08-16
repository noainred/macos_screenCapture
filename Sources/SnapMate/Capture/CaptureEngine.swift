import AppKit
import ScreenCaptureKit

/// 캡처 과정에서 발생할 수 있는 오류
enum CaptureError: LocalizedError {
    case permissionDenied
    case noDisplay
    case noWindow
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "화면 기록 권한이 필요합니다. 시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음에서 SnapMate 를 허용한 뒤 다시 시도해 주세요."
        case .noDisplay:
            return "캡처할 디스플레이를 찾지 못했습니다."
        case .noWindow:
            return "캡처할 활성 창을 찾지 못했습니다."
        case .failed(let message):
            return "캡처에 실패했습니다: \(message)"
        }
    }
}

/// ScreenCaptureKit 기반 스크린샷 엔진
final class CaptureEngine {
    static let shared = CaptureEngine()

    private init() {}

    // MARK: - 권한

    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    // MARK: - 공개 캡처 API

    /// 마우스 커서가 있는 디스플레이 전체를 캡처
    func captureFullScreen() async throws -> CapturedImage {
        let content = try await shareableContent()
        guard !content.displays.isEmpty else { throw CaptureError.noDisplay }

        // Cocoa 마우스 좌표 → CG 전역 좌표로 변환해 해당 디스플레이 탐색
        let mouseCG = ScreenMath.cgPoint(fromCocoa: NSEvent.mouseLocation)
        let display = content.displays.first { $0.frame.contains(mouseCG) }
            ?? content.displays[0]
        let scale = CaptureEngine.scale(for: display)

        let filter = SCContentFilter(display: display,
                                     excludingWindows: ownWindows(in: content))
        let config = baseConfiguration()
        config.width = max(1, Int(CGFloat(display.width) * scale))
        config.height = max(1, Int(CGFloat(display.height) * scale))

        let image = try await capture(filter: filter, configuration: config)
        return CapturedImage(image: image, scale: scale)
    }

    /// 최전면 앱(자기 자신 제외)의 최전면 일반 창을 캡처 (그림자 제외, 투명 배경)
    func captureActiveWindow() async throws -> CapturedImage {
        let content = try await shareableContent()
        let myPID = ProcessInfo.processInfo.processIdentifier

        // 최전면 앱 결정 (자기 자신이면 다른 활성 일반 앱을 찾는다)
        var targetPID: pid_t?
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != myPID {
            targetPID = front.processIdentifier
        } else {
            targetPID = NSWorkspace.shared.runningApplications.first {
                $0.activationPolicy == .regular
                    && $0.isActive
                    && $0.processIdentifier != myPID
            }?.processIdentifier
        }

        func isCandidate(_ window: SCWindow, pid: pid_t?) -> Bool {
            guard let owner = window.owningApplication else { return false }
            if owner.processID == myPID { return false }
            if let pid, owner.processID != pid { return false }
            return window.isOnScreen
                && window.windowLayer == 0
                && window.frame.width >= 40
                && window.frame.height >= 40
        }

        // windows 배열은 앞쪽 창이 먼저 온다
        var window = content.windows.first { isCandidate($0, pid: targetPID) }
        if window == nil {
            // 대상 앱에서 못 찾으면 자기 자신을 제외한 최전면 일반 창으로 폴백
            window = content.windows.first { isCandidate($0, pid: nil) }
        }
        guard let window else { throw CaptureError.noWindow }
        return try await captureWindow(window)
    }

    /// 클릭 선택용 후보 창 목록 (최전면 순서, 자기 자신 제외, 일반 레이어, 40×40 이상)
    func windowCandidates() async throws -> [SCWindow] {
        let content = try await shareableContent()
        let myPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter { window in
            guard let owner = window.owningApplication else { return false }
            return owner.processID != myPID
                && window.isOnScreen
                && window.windowLayer == 0
                && window.frame.width >= 40
                && window.frame.height >= 40
        }
    }

    /// 지정한 창 하나를 캡처 (그림자 제외, 투명 배경)
    func captureWindow(_ window: SCWindow) async throws -> CapturedImage {
        // 창 중심점이 속한 화면의 배율 사용 (CG → Cocoa 변환 후 NSScreen 탐색)
        let centerCG = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let centerCocoa = CGPoint(x: centerCG.x,
                                  y: ScreenMath.primaryScreenHeight - centerCG.y)
        let scale = NSScreen.screens
            .first { $0.frame.contains(centerCocoa) }?.backingScaleFactor ?? 2.0

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = baseConfiguration()
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.ignoreShadowsSingleWindow = true
        config.backgroundColor = .clear

        let image = try await capture(filter: filter, configuration: config)
        return CapturedImage(image: image, scale: scale)
    }

    /// CG 전역 좌표(포인트)의 rect 를 캡처. 여러 디스플레이에 걸치면 조각을 캡처해 합성한다.
    func captureRect(_ rect: CGRect) async throws -> CapturedImage {
        let content = try await shareableContent()
        guard !content.displays.isEmpty else { throw CaptureError.noDisplay }

        // rect 와 실제로 겹치는 디스플레이들
        let intersecting = content.displays.filter {
            let piece = $0.frame.intersection(rect)
            return !piece.isNull && piece.width >= 1 && piece.height >= 1
        }
        if intersecting.count > 1 {
            return try await captureSpanningRect(rect, displays: intersecting,
                                                 content: content)
        }

        // 단일 디스플레이 경로
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let display = intersecting.first
            ?? content.displays.first { $0.frame.contains(center) }
            ?? content.displays[0]
        let scale = CaptureEngine.scale(for: display)

        // 디스플레이 frame 과 교집합으로 클램프
        let clamped = rect.intersection(display.frame)
        guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else {
            throw CaptureError.failed("선택한 영역이 화면 밖에 있습니다.")
        }

        // 디스플레이 로컬 좌표(포인트)로 변환
        let local = CGRect(x: clamped.origin.x - display.frame.origin.x,
                           y: clamped.origin.y - display.frame.origin.y,
                           width: clamped.width,
                           height: clamped.height)

        let filter = SCContentFilter(display: display,
                                     excludingWindows: ownWindows(in: content))
        let config = baseConfiguration()
        config.sourceRect = local
        config.width = max(1, Int(clamped.width * scale))
        config.height = max(1, Int(clamped.height * scale))

        let image = try await capture(filter: filter, configuration: config)
        return CapturedImage(image: image, scale: scale)
    }

    /// 여러 디스플레이에 걸친 rect: 디스플레이별 조각을 캡처해 하나로 합성
    private func captureSpanningRect(_ rect: CGRect,
                                     displays: [SCDisplay],
                                     content: SCShareableContent) async throws -> CapturedImage {
        let outScale = displays.map(CaptureEngine.scale(for:)).max() ?? 2.0
        let pxWidth = max(1, Int(rect.width * outScale))
        let pxHeight = max(1, Int(rect.height * outScale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pxWidth, height: pxHeight,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            throw CaptureError.failed("합성 컨텍스트를 만들지 못했습니다.")
        }
        ctx.interpolationQuality = .high

        let excluded = ownWindows(in: content)
        for display in displays {
            let piece = rect.intersection(display.frame)
            guard piece.width >= 1, piece.height >= 1 else { continue }
            let scale = CaptureEngine.scale(for: display)
            let local = CGRect(x: piece.origin.x - display.frame.origin.x,
                               y: piece.origin.y - display.frame.origin.y,
                               width: piece.width, height: piece.height)
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            let config = baseConfiguration()
            config.sourceRect = local
            config.width = max(1, Int(piece.width * scale))
            config.height = max(1, Int(piece.height * scale))
            let image = try await capture(filter: filter, configuration: config)

            // rect 내 위치(top-left 기준 포인트) → 컨텍스트(bottom-left 원점) 좌표
            let dx = (piece.origin.x - rect.origin.x) * outScale
            let dTop = (piece.origin.y - rect.origin.y) * outScale
            let dw = piece.width * outScale
            let dh = piece.height * outScale
            let dy = CGFloat(pxHeight) - dTop - dh
            ctx.draw(image, in: CGRect(x: dx, y: dy, width: dw, height: dh))
        }
        guard let composite = ctx.makeImage() else {
            throw CaptureError.failed("이미지 합성에 실패했습니다.")
        }
        return CapturedImage(image: composite, scale: outScale)
    }

    // MARK: - 내부 구현

    /// 공유 가능 콘텐츠 조회 (실패는 권한 문제로 매핑)
    private func shareableContent() async throws -> SCShareableContent {
        guard CaptureEngine.hasScreenRecordingPermission() else {
            throw CaptureError.permissionDenied
        }
        do {
            return try await SCShareableContent
                .excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.permissionDenied
        }
    }

    /// 자기 자신(SnapMate)의 창 목록 — 전체/영역 캡처에서 제외 (편집기·설정 창이 찍히지 않도록)
    private func ownWindows(in content: SCShareableContent) -> [SCWindow] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter { $0.owningApplication?.processID == myPID }
    }

    private func baseConfiguration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.captureResolution = .best
        return config
    }

    private func capture(filter: SCContentFilter,
                         configuration: SCStreamConfiguration) async throws -> CGImage {
        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration)
        } catch let error as CaptureError {
            throw error
        } catch {
            throw CaptureError.failed(error.localizedDescription)
        }
    }

    /// SCDisplay ↔ NSScreen 매칭으로 backingScaleFactor 획득 (못 찾으면 2.0)
    private static func scale(for display: SCDisplay) -> CGFloat {
        for screen in NSScreen.screens {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            if let number = screen.deviceDescription[key] as? NSNumber,
               number.uint32Value == display.displayID {
                return screen.backingScaleFactor
            }
        }
        return 2.0
    }
}
