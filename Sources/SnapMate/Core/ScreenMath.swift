import AppKit

/// Cocoa 좌표계(원점: 주 화면 좌하단, y 위로 증가)와
/// CoreGraphics/ScreenCaptureKit 전역 좌표계(원점: 주 화면 좌상단, y 아래로 증가) 변환 유틸.
enum ScreenMath {
    /// 주 화면(원점 (0,0)을 포함하는 화면)의 높이
    static var primaryScreenHeight: CGFloat {
        // NSScreen.screens 의 첫 번째 원소가 주 화면이다.
        NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
    }

    /// Cocoa 전역 rect → CG 전역 rect (top-left origin)
    static func cgRect(fromCocoa r: CGRect) -> CGRect {
        CGRect(x: r.origin.x,
               y: primaryScreenHeight - r.maxY,
               width: r.width,
               height: r.height)
    }

    /// CG 전역 rect → Cocoa 전역 rect
    static func cocoaRect(fromCG r: CGRect) -> CGRect {
        CGRect(x: r.origin.x,
               y: primaryScreenHeight - r.maxY,
               width: r.width,
               height: r.height)
    }

    /// Cocoa 전역 point → CG 전역 point
    static func cgPoint(fromCocoa p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: primaryScreenHeight - p.y)
    }
}

/// 캡처 결과. image 는 픽셀 단위, scale 은 캡처된 디스플레이의 배율(Retina=2 등).
struct CapturedImage {
    let image: CGImage
    let scale: CGFloat

    /// 포인트 단위 크기 (Shottr 처럼 "451×858pt" 표시용)
    var pointSize: CGSize {
        CGSize(width: CGFloat(image.width) / scale,
               height: CGFloat(image.height) / scale)
    }
}
