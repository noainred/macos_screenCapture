import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 저장 관련 오류
enum SaveError: LocalizedError {
    case encodingFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "이미지를 인코딩하지 못했습니다."
        case .writeFailed(let reason):
            return "파일을 저장하지 못했습니다: \(reason)"
        }
    }
}

/// 인코딩 / 파일 저장 / 클립보드 복사 담당
final class SaveManager {
    static let shared = SaveManager()

    private init() {}

    /// 확장자 → 포맷 (모르면 PNG)
    static func format(forFileExtension ext: String) -> ImageFormat {
        switch ext.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "heic": return .heic
        case "tif", "tiff": return .tiff
        default: return .png
        }
    }

    private func utType(for format: ImageFormat) -> UTType {
        switch format {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    /// 포맷으로 인코딩. DPI = 72 × scale 로 레티나 포인트 크기를 유지한다.
    func encode(_ captured: CapturedImage, format: ImageFormat, jpegQuality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            utType(for: format).identifier as CFString,
            1,
            nil
        ) else { return nil }

        let dpi = 72.0 * Double(captured.scale)
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] =
                min(max(jpegQuality, 0.0), 1.0)
        }

        // JPEG 은 알파를 지원하지 않아 투명 영역이 검게 저장되므로 흰 배경에 합성
        var image = captured.image
        if format == .jpeg, imageHasAlpha(image),
           let flattened = flattenOntoWhite(image) {
            image = flattened
        }

        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 설정 기준 자동 저장: 폴더 생성 + 템플릿 파일명 + 중복 시 " 2", " 3" … 부여
    @discardableResult
    func save(_ captured: CapturedImage, settings: AppSettings, date: Date = Date()) throws -> URL {
        let directory = settings.targetDirectory(for: date)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
        } catch {
            throw SaveError.writeFailed(error.localizedDescription)
        }

        let baseName = settings.filename(for: date)
        let ext = settings.imageFormat.fileExtension
        let url = uniqueURL(in: directory, baseName: baseName, ext: ext)

        try write(captured, to: url,
                  format: settings.imageFormat,
                  jpegQuality: settings.jpegQuality)
        Task { @MainActor in
            HistoryStore.shared.record(url: url)
        }
        return url
    }

    /// 지정 URL 로 저장 (편집기 "다른 이름으로 저장"용)
    func write(_ captured: CapturedImage, to url: URL,
               format: ImageFormat, jpegQuality: Double) throws {
        guard let data = encode(captured, format: format, jpegQuality: jpegQuality) else {
            throw SaveError.encodingFailed
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw SaveError.writeFailed(error.localizedDescription)
        }
    }

    /// 클립보드에 이미지 복사 (포인트 크기로 넣어 레티나 크기 유지)
    func copyToClipboard(_ captured: CapturedImage) {
        let image = NSImage(cgImage: captured.image, size: captured.pointSize)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    private func imageHasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }

    /// 알파가 있는 이미지를 흰 배경 위에 합성 (JPEG 저장용)
    private func flattenOntoWhite(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil,
                                  width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    /// 중복되지 않는 파일 URL: "이름.png" → "이름 2.png" → … (최대 9999)
    private func uniqueURL(in directory: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var url = directory.appendingPathComponent(baseName).appendingPathExtension(ext)
        var counter = 2
        while fm.fileExists(atPath: url.path) && counter <= 9999 {
            url = directory
                .appendingPathComponent("\(baseName) \(counter)")
                .appendingPathExtension(ext)
            counter += 1
        }
        return url
    }
}
