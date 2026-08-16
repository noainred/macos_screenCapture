import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - 설정 창 컨트롤러

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    /// 창 생성(1회) + makeKeyAndOrderFront + NSApp.activate
    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            let win = NSWindow(contentViewController: hosting)
            win.styleMask = [.titled, .closable, .miniaturizable]
            win.title = "SnapMate 설정"
            win.level = .normal
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 520, height: 480))
            win.center()
            window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - 루트 뷰 (일반 / 단축키 탭)

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                GeneralSettingsTab(settings: settings)
                    .tabItem { Label("일반", systemImage: "gearshape") }
                HotkeySettingsTab(settings: settings)
                    .tabItem { Label("단축키", systemImage: "keyboard") }
            }
            .frame(width: 520, height: 452)

            // 하단 버전 표시
            Text("\(AppInfo.name) \(AppInfo.displayVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .frame(width: 520, height: 480)
    }
}

// MARK: - 일반 탭

private struct GeneralSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("저장 위치") {
                HStack {
                    Text(settings.saveDirectoryPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("변경…") { chooseFolder() }
                }
            }

            Section("파일 형식") {
                Picker("형식", selection: $settings.imageFormat) {
                    ForEach(ImageFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                if settings.imageFormat == .jpeg || settings.imageFormat == .heic {
                    HStack {
                        Slider(value: $settings.jpegQuality, in: 0.3...1.0) {
                            Text("품질")
                        }
                        Text("\(Int(settings.jpegQuality * 100))%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }

            Section("파일 이름 형식") {
                HStack {
                    TextField("템플릿", text: $settings.filenameTemplate)
                        .textFieldStyle(.roundedBorder)
                    Button("기본값") {
                        settings.filenameTemplate = AppSettings.defaultFilenameTemplate
                    }
                }
                Text("미리보기: \(AppSettings.expandTemplate(settings.filenameTemplate, date: Date())).\(settings.imageFormat.fileExtension)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("사용 가능 토큰: yyyy MM dd HH mm ss — 예: 스크린샷 yyyy-MM-dd")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("날짜별 폴더 정리") {
                Picker("정리 방식", selection: $settings.folderOrganization) {
                    ForEach(FolderOrganization.allCases) { org in
                        Text(org.displayName).tag(org)
                    }
                }
                Text("저장 경로: \(settings.targetDirectory(for: Date()).path)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Section("캡처 후") {
                Picker("미리보기", selection: $settings.afterCapturePreview) {
                    ForEach(AfterCapturePreview.allCases) { preview in
                        Text(preview.displayName).tag(preview)
                    }
                }
                Toggle("클립보드에 복사", isOn: $settings.copyToClipboard)
                Toggle("소리 재생", isOn: $settings.playSound)
            }

            Section("시작") {
                Toggle("로그인 시 자동 시작", isOn: launchAtLoginBinding)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
        }
    }

    /// LaunchAtLogin 과 동기화되는 바인딩. 실패 시 상태 복원 + 알림.
    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                do {
                    try LaunchAtLogin.setEnabled(newValue)
                    if newValue, LaunchAtLogin.requiresApproval {
                        // 시스템이 로그인 항목 승인을 요구하는 상태 — 실제로는 아직 꺼져 있음
                        launchAtLogin = false
                        let alert = NSAlert()
                        alert.alertStyle = .informational
                        alert.messageText = "시스템 설정에서 승인이 필요합니다"
                        alert.informativeText = "시스템 설정 → 일반 → 로그인 항목에서 SnapMate 를 허용해 주세요. (설정 화면이 열렸습니다)"
                        alert.addButton(withTitle: "확인")
                        alert.runModal()
                    } else {
                        launchAtLogin = newValue
                    }
                } catch {
                    launchAtLogin = LaunchAtLogin.isEnabled
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "자동 시작을 설정하지 못했습니다"
                    alert.informativeText = "앱 번들로 실행해야 합니다.\n\(error.localizedDescription)"
                    alert.addButton(withTitle: "확인")
                    alert.runModal()
                }
            }
        )
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.saveDirectoryURL
        panel.prompt = "선택"
        panel.message = "캡처 이미지를 저장할 폴더를 선택하세요"
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveDirectoryPath = url.path
        }
    }
}

// MARK: - 단축키 탭

private struct HotkeySettingsTab: View {
    @ObservedObject var settings: AppSettings
    /// 현재 녹화 중인 행 (탭 전체에서 최대 1개)
    @State private var recordingKind: CaptureKind?

    var body: some View {
        Form {
            Section {
                Toggle("단축키 지정 시 충돌 점검", isOn: $settings.checkHotkeyConflicts)
            }

            Section("단축키") {
                ForEach(CaptureKind.allCases) { kind in
                    HStack {
                        Text(kind.title)
                        Spacer()
                        HotkeyRecorderButton(kind: kind, settings: settings,
                                             recordingKind: $recordingKind)
                    }
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("기본값으로 복원") { restoreDefaults() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func restoreDefaults() {
        // 녹화 진행 중이면 먼저 종료 (각 행의 onChange 가 모니터를 제거함)
        recordingKind = nil
        for kind in CaptureKind.allCases {
            settings.hotkeys[kind] = kind.defaultHotkey
        }
        HotkeyManager.shared.registerAll(from: settings)
    }
}

// MARK: - 단축키 레코더 버튼

struct HotkeyRecorderButton: View {
    let kind: CaptureKind
    @ObservedObject var settings: AppSettings
    /// 탭 전체에서 공유 — 최대 1개의 레코더만 활성
    @Binding var recordingKind: CaptureKind?

    @State private var monitor: Any?

    private var isRecording: Bool { recordingKind == kind }

    var body: some View {
        Button(action: toggleRecording) {
            Text(isRecording
                 ? "키를 누르세요… (ESC 취소)"
                 : (settings.hotkeys[kind]?.displayString ?? "없음"))
                .frame(minWidth: 110)
        }
        .onChange(of: recordingKind) { _, newValue in
            // 다른 행이 녹화를 시작하면 이 행의 모니터만 제거
            // (전역 단축키 해제/복원은 새로 녹화하는 행이 관리한다)
            if newValue != kind, monitor != nil {
                removeMonitor()
            }
        }
        .onDisappear { stopRecording() }
    }

    private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        recordingKind = kind
        // 녹화 중에는 자체 전역 단축키를 일시 해제한다.
        // Carbon 에 등록된 조합은 keyDown 으로 전달되지 않아 녹화할 수 없기 때문.
        HotkeyManager.shared.unregisterAll()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKeyDown(event)
            return nil // 이벤트를 소비한다
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    /// 어떤 경로로 끝나든 모니터 제거 + 전역 단축키 재등록
    private func stopRecording() {
        let wasRecording = monitor != nil
        removeMonitor()
        if recordingKind == kind { recordingKind = nil }
        if wasRecording {
            HotkeyManager.shared.registerAll(from: settings)
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        stopRecording()

        // ESC → 취소
        if Int(event.keyCode) == kVK_Escape {
            return
        }

        guard let newHotkey = Hotkey(event: event) else {
            showMessage(title: "단축키를 지정할 수 없습니다",
                        message: "수정자 키(⌘⌥⌃⇧)와 함께 눌러주세요")
            return
        }

        if settings.checkHotkeyConflicts {
            // 시스템/내부 충돌을 각각 독립적으로 검사한다
            if let systemDesc = HotkeyManager.systemConflict(for: newHotkey) {
                guard confirmConflict(hotkey: newHotkey, description: systemDesc) else { return }
            }
            if let other = HotkeyManager.internalConflict(
                for: newHotkey, excluding: kind, in: settings.hotkeys) {
                guard confirmConflict(
                    hotkey: newHotkey,
                    description: "앱 내 다른 기능 \"\(other.title)\" 과 충돌합니다. 계속하면 해당 기능의 단축키는 해제됩니다.")
                else { return }
                settings.hotkeys.removeValue(forKey: other)
            }
        } else if let other = HotkeyManager.internalConflict(
            for: newHotkey, excluding: kind, in: settings.hotkeys) {
            // 점검을 껐어도 같은 키 이중 등록은 불가능하므로 기존 기능에서 해제한다
            settings.hotkeys.removeValue(forKey: other)
        }

        settings.hotkeys[kind] = newHotkey
        HotkeyManager.shared.registerAll(from: settings)
    }

    /// 충돌 확인. "그래도 사용" 선택 시 true.
    private func confirmConflict(hotkey: Hotkey, description: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "단축키 충돌"
        alert.informativeText = "\(hotkey.displayString): \(description)"
        alert.addButton(withTitle: "그래도 사용")
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showMessage(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }
}
