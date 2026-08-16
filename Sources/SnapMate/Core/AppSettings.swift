import AppKit
import Combine
import Foundation

/// 저장 이미지 포맷
enum ImageFormat: String, CaseIterable, Codable, Identifiable {
    case png
    case jpeg
    case heic
    case tiff

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }
}

/// 날짜별 폴더 정리 방식
enum FolderOrganization: String, CaseIterable, Codable, Identifiable {
    case none
    case byYear
    case byMonth
    case byDay

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "정리 안 함"
        case .byYear: return "연도별 (예: 2026)"
        case .byMonth: return "연-월별 (예: 2026/08)"
        case .byDay: return "연-월-일별 (예: 2026/08/16)"
        }
    }

    /// 저장 폴더 아래에 추가할 하위 경로. none 이면 nil.
    func subpath(for date: Date) -> String? {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        switch self {
        case .none: return nil
        case .byYear: return String(format: "%04d", y)
        case .byMonth: return String(format: "%04d/%02d", y, m)
        case .byDay: return String(format: "%04d/%02d/%02d", y, m, d)
        }
    }
}

/// 캡처 직후 미리보기 방식
enum AfterCapturePreview: String, CaseIterable, Codable, Identifiable {
    case editor
    case thumbnail
    case off

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .editor: return "편집기 열기"
        case .thumbnail: return "플로팅 썸네일"
        case .off: return "표시 안 함"
        }
    }
}

/// 앱 전체 설정. UserDefaults 에 JSON 스냅샷으로 저장된다.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let defaultFilenameTemplate = "yyyy-MM-dd-HH-mm-ss"

    @Published var saveDirectoryPath: String { didSet { persist() } }
    @Published var imageFormat: ImageFormat { didSet { persist() } }
    @Published var jpegQuality: Double { didSet { persist() } }
    /// 파일 이름 템플릿. 토큰: yyyy(연) MM(월) dd(일) HH(시) mm(분) ss(초). 나머지는 그대로 사용.
    @Published var filenameTemplate: String { didSet { persist() } }
    @Published var folderOrganization: FolderOrganization { didSet { persist() } }
    /// (구버전 호환용 — UI/플로우는 afterCapturePreview 를 사용)
    @Published var openEditorAfterCapture: Bool { didSet { persist() } }
    @Published var afterCapturePreview: AfterCapturePreview { didSet { persist() } }
    @Published var copyToClipboard: Bool { didSet { persist() } }
    @Published var playSound: Bool { didSet { persist() } }
    /// 단축키 지정 시 기존 단축키(시스템/앱 내부)와의 충돌 점검 여부
    @Published var checkHotkeyConflicts: Bool { didSet { persist() } }
    @Published var hotkeys: [CaptureKind: Hotkey] { didSet { persist() } }

    /// 로그인 시 자동 시작 여부를 이미 물어봤는지 (첫 실행 안내용)
    var askedLaunchAtLogin: Bool {
        get { UserDefaults.standard.bool(forKey: "askedLaunchAtLogin") }
        set { UserDefaults.standard.set(newValue, forKey: "askedLaunchAtLogin") }
    }

    private var isLoading = true
    private static let storageKey = "snapmate.settings.v1"

    private struct Snapshot: Codable {
        var saveDirectoryPath: String
        var imageFormat: ImageFormat
        var jpegQuality: Double
        var filenameTemplate: String
        var folderOrganization: FolderOrganization
        var openEditorAfterCapture: Bool
        var copyToClipboard: Bool
        var playSound: Bool
        var checkHotkeyConflicts: Bool
        var hotkeys: [String: Hotkey]
        // 이후 버전에서 추가된 필드 (구버전 데이터 호환을 위해 Optional)
        var afterCapturePreview: AfterCapturePreview?
        /// 사용자가 명시적으로 해제한 단축키의 kind 목록
        var disabledHotkeys: [String]?
    }

    private init() {
        let defaultDir = FileManager.default
            .urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Desktop")

        var defaultHotkeys: [CaptureKind: Hotkey] = [:]
        for kind in CaptureKind.allCases { defaultHotkeys[kind] = kind.defaultHotkey }

        saveDirectoryPath = defaultDir
        imageFormat = .png
        jpegQuality = 0.9
        filenameTemplate = AppSettings.defaultFilenameTemplate
        folderOrganization = .none
        openEditorAfterCapture = true
        afterCapturePreview = .editor
        copyToClipboard = true
        playSound = true
        checkHotkeyConflicts = true
        hotkeys = defaultHotkeys

        if let data = UserDefaults.standard.data(forKey: AppSettings.storageKey),
           let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
            saveDirectoryPath = snap.saveDirectoryPath
            imageFormat = snap.imageFormat
            jpegQuality = snap.jpegQuality
            filenameTemplate = snap.filenameTemplate
            folderOrganization = snap.folderOrganization
            openEditorAfterCapture = snap.openEditorAfterCapture
            afterCapturePreview = snap.afterCapturePreview
                ?? (snap.openEditorAfterCapture ? .editor : .off)
            copyToClipboard = snap.copyToClipboard
            playSound = snap.playSound
            checkHotkeyConflicts = snap.checkHotkeyConflicts

            // 단축키 복원: 스냅샷에 명시된 것 우선.
            // 스냅샷에 없는 kind 는 (1) 사용자가 해제한 것이면 비워 두고
            // (2) 새로 추가된 기능이면 기본값이 기존 지정과 중복되지 않을 때만 채운다.
            var restored: [CaptureKind: Hotkey] = [:]
            for (key, value) in snap.hotkeys {
                if let kind = CaptureKind(rawValue: key) { restored[kind] = value }
            }
            let disabled = Set(snap.disabledHotkeys ?? [])
            for kind in CaptureKind.allCases where restored[kind] == nil {
                guard !disabled.contains(kind.rawValue) else { continue }
                let def = kind.defaultHotkey
                if !restored.values.contains(def) { restored[kind] = def }
            }
            hotkeys = restored
        }
        isLoading = false
    }

    private func persist() {
        guard !isLoading else { return }
        var hotkeyDict: [String: Hotkey] = [:]
        for (kind, hk) in hotkeys { hotkeyDict[kind.rawValue] = hk }
        let snap = Snapshot(
            saveDirectoryPath: saveDirectoryPath,
            imageFormat: imageFormat,
            jpegQuality: jpegQuality,
            filenameTemplate: filenameTemplate,
            folderOrganization: folderOrganization,
            openEditorAfterCapture: openEditorAfterCapture,
            copyToClipboard: copyToClipboard,
            playSound: playSound,
            checkHotkeyConflicts: checkHotkeyConflicts,
            hotkeys: hotkeyDict,
            afterCapturePreview: afterCapturePreview,
            disabledHotkeys: CaptureKind.allCases
                .filter { hotkeys[$0] == nil }
                .map(\.rawValue)
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: AppSettings.storageKey)
        }
    }

    // MARK: - 파일 이름 / 경로

    var saveDirectoryURL: URL {
        URL(fileURLWithPath: (saveDirectoryPath as NSString).expandingTildeInPath,
            isDirectory: true)
    }

    /// 날짜별 폴더 정리 옵션을 반영한 실제 저장 폴더
    func targetDirectory(for date: Date = Date()) -> URL {
        var dir = saveDirectoryURL
        if let sub = folderOrganization.subpath(for: date) {
            dir.appendPathComponent(sub, isDirectory: true)
        }
        return dir
    }

    /// 템플릿의 날짜 토큰(yyyy, MM, dd, HH, mm, ss)을 치환해 파일 이름(확장자 제외)을 만든다.
    static func expandTemplate(_ template: String, date: Date = Date()) -> String {
        let c = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        var result = template
        let replacements: [(String, String)] = [
            ("yyyy", String(format: "%04d", c.year ?? 0)),
            ("MM", String(format: "%02d", c.month ?? 0)),
            ("dd", String(format: "%02d", c.day ?? 0)),
            ("HH", String(format: "%02d", c.hour ?? 0)),
            ("mm", String(format: "%02d", c.minute ?? 0)),
            ("ss", String(format: "%02d", c.second ?? 0)),
        ]
        for (token, value) in replacements {
            result = result.replacingOccurrences(of: token, with: value)
        }
        // 파일 이름에 쓸 수 없는 문자 정리
        result = result.replacingOccurrences(of: "/", with: "-")
        result = result.replacingOccurrences(of: ":", with: "-")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty {
            result = expandTemplate(defaultFilenameTemplate, date: date)
        }
        return result
    }

    /// 현재 설정 기준 파일 이름(확장자 제외)
    func filename(for date: Date = Date()) -> String {
        AppSettings.expandTemplate(filenameTemplate, date: date)
    }
}
