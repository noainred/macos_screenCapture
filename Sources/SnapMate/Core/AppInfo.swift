import Foundation

/// 앱 이름/버전 정보. 번들(Info.plist) 값이 있으면 우선, `swift run` 등 비번들 실행이면 코드 상수 사용.
enum AppInfo {
    static let name = "SnapMate"

    private static let fallbackVersion = "1.1.0"
    private static let fallbackBuild = "2"

    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? fallbackVersion
    }

    static var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
            ?? fallbackBuild
    }

    /// "버전 1.0.0 (1)"
    static var displayVersion: String { "버전 \(version) (\(build))" }

    /// "v1.0.0"
    static var shortVersion: String { "v\(version)" }
}
