import AppKit
import Foundation
import ImageIO

/// 캡처 히스토리 항목 (저장된 파일 경로 + 저장 시각)
struct HistoryItem: Codable, Equatable {
    let path: String
    let date: Date
}

/// 최근 저장된 캡처 파일 히스토리. UserDefaults 에 JSON 으로 영속화.
@MainActor
final class HistoryStore {
    static let shared = HistoryStore()

    private static let storageKey = "snapmate.history"
    private static let maxCount = 20

    private var storage: [HistoryItem] = []
    private let cache = NSCache<NSString, NSImage>()

    /// 최신순, 최대 20개. 존재하지 않는 파일은 접근 시 정리.
    private(set) var items: [HistoryItem] {
        get {
            pruneMissingFiles()
            return storage
        }
        set {
            storage = newValue
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: HistoryStore.storageKey),
           let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            storage = Array(decoded.prefix(HistoryStore.maxCount))
        }
    }

    /// 저장 성공 시 호출. 같은 path 가 있으면 맨 앞으로 이동. UserDefaults("snapmate.history") 에 JSON 영속화.
    func record(url: URL) {
        let path = url.path
        var updated = storage.filter { $0.path != path }
        updated.insert(HistoryItem(path: path, date: Date()), at: 0)
        if updated.count > HistoryStore.maxCount {
            updated = Array(updated.prefix(HistoryStore.maxCount))
        }
        storage = updated
        persist()
    }

    /// 메뉴 썸네일용 NSImage (최대 한 변 size pt, 캐시 NSCache 사용). 실패 nil.
    func thumbnail(for item: HistoryItem, size: CGFloat) -> NSImage? {
        guard size > 0 else { return nil }
        let key = "\(item.path)#\(Int(size.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let source = NSImage(contentsOfFile: item.path) else { return nil }
        let sourceSize = source.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

        // 다운스케일만 수행 (업스케일 안 함)
        let ratio = min(size / sourceSize.width, size / sourceSize.height, 1)
        let targetSize = NSSize(width: max(1, sourceSize.width * ratio),
                                height: max(1, sourceSize.height * ratio))

        let thumb = NSImage(size: targetSize)
        thumb.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(origin: .zero, size: targetSize),
                    from: NSRect(origin: .zero, size: sourceSize),
                    operation: .copy,
                    fraction: 1.0)
        thumb.unlockFocus()

        cache.setObject(thumb, forKey: key)
        return thumb
    }

    /// 파일에서 CapturedImage 복원. DPI 메타데이터(72×scale)로 scale 을 역산 (없으면 1). 실패 nil.
    static func loadCaptured(from url: URL) -> CapturedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        var scale: CGFloat = 1
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue,
           dpi > 0 {
            scale = min(max(CGFloat(dpi) / 72.0, 1), 4)
        }
        return CapturedImage(image: cgImage, scale: scale)
    }

    // MARK: - 내부

    /// 존재하지 않는 파일 항목을 정리하고, 변경이 있으면 다시 저장한다.
    private func pruneMissingFiles() {
        let fm = FileManager.default
        let alive = storage.filter { fm.fileExists(atPath: $0.path) }
        if alive.count != storage.count {
            storage = alive
            persist()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(storage) {
            UserDefaults.standard.set(data, forKey: HistoryStore.storageKey)
        }
    }
}
