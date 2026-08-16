import Foundation
import ServiceManagement

/// 로그인 시 자동 시작 (SMAppService 기반, 앱 번들로 실행 시에만 동작)
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// macOS 가 로그인 항목 승인을 요구하는 상태 (시스템 설정에서 사용자가 켜야 함)
    static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
            if requiresApproval {
                // 시스템 설정 → 일반 → 로그인 항목 화면으로 안내
                SMAppService.openSystemSettingsLoginItems()
            }
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
