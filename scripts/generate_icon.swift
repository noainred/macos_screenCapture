// SnapMate 앱 아이콘 생성기
// 1024 기준 벡터 드로잉을 각 크기로 렌더링해 .iconset 폴더를 만든다.
// 사용: swift scripts/generate_icon.swift <출력 iconset 경로>
import AppKit
import ImageIO
import UniformTypeIdentifiers

let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "build/AppIcon.iconset"

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

func makeContext(_ px: Int) -> CGContext {
    CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
              bytesPerRow: 0, space: sRGB,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// 좌표는 1024 기준, 원점 좌하단(CG 기본)
func drawIcon(px: Int, ctx: CGContext) {
    let S = CGFloat(px) / 1024.0
    ctx.scaleBy(x: S, y: S)

    // ── 배경 스쿼클 (macOS 아이콘 그리드: 1024 중 824, 모서리 ~22.4%)
    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: iconRect, cornerWidth: 186,
                          cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 하늘색 → 인디고 세로 그라데이션
    let bg = CGGradient(colorsSpace: sRGB,
                        colors: [color(0.16, 0.72, 0.98),
                                 color(0.23, 0.33, 0.89)] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924),
                           end: CGPoint(x: 512, y: 100), options: [])

    // 상단 은은한 광택
    let gloss = CGGradient(colorsSpace: sRGB,
                           colors: [color(1, 1, 1, 0.20),
                                    color(1, 1, 1, 0.0)] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(gloss, start: CGPoint(x: 512, y: 924),
                           end: CGPoint(x: 512, y: 540), options: [])
    ctx.restoreGState()

    // ── 글리프: 뷰파인더 브래킷 + 셔터 링/도트 (흰색, 부드러운 그림자)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -9 * S), blur: 20 * S,
                  color: color(0.02, 0.08, 0.35, 0.35))

    let cx: CGFloat = 512, cy: CGFloat = 512
    let half: CGFloat = 236   // 뷰파인더 반너비 (모서리 위치)
    let arm: CGFloat = 128    // 브래킷 팔 길이
    let bw: CGFloat = 50      // 브래킷 두께

    ctx.setStrokeColor(color(1, 1, 1))
    ctx.setLineWidth(bw)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    for (sx, sy) in [(-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)] {
        let px0 = cx + CGFloat(sx) * half
        let py0 = cy + CGFloat(sy) * half
        ctx.move(to: CGPoint(x: px0 - CGFloat(sx) * arm, y: py0))
        ctx.addLine(to: CGPoint(x: px0, y: py0))
        ctx.addLine(to: CGPoint(x: px0, y: py0 - CGFloat(sy) * arm))
    }
    ctx.strokePath()

    // 셔터: 링 + 중앙 도트
    ctx.setLineWidth(32)
    ctx.strokeEllipse(in: CGRect(x: cx - 98, y: cy - 98, width: 196, height: 196))
    ctx.setFillColor(color(1, 1, 1))
    ctx.fillEllipse(in: CGRect(x: cx - 46, y: cy - 46, width: 92, height: 92))
    ctx.restoreGState()
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "icon", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

let entries: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

try FileManager.default.createDirectory(
    atPath: outDir, withIntermediateDirectories: true)
for (name, px) in entries {
    let ctx = makeContext(px)
    drawIcon(px: px, ctx: ctx)
    guard let img = ctx.makeImage() else { fatalError("렌더링 실패: \(name)") }
    try writePNG(img, to: URL(fileURLWithPath: outDir)
        .appendingPathComponent(name + ".png"))
}
print("아이콘 렌더링 완료: \(outDir)")
