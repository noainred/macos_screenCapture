# SnapMate 모듈 계약 명세

macOS 메뉴바 상주형 화면 캡처 앱. Swift Package (swift-tools-version 5.9, macOS 14+, Swift 5 언어 모드).
실행 타깃: `Sources/SnapMate`. UI 문자열은 모두 한국어.

## 공통 규칙
- 이미 작성된 핵심 파일을 반드시 읽고 그 시그니처에 맞춰 구현할 것:
  - `Sources/SnapMate/Core/AppSettings.swift` — `AppSettings`, `ImageFormat`, `FolderOrganization`
  - `Sources/SnapMate/Core/Hotkey.swift` — `Hotkey`, `CaptureKind`
  - `Sources/SnapMate/Core/ScreenMath.swift` — `ScreenMath`, `CapturedImage`
  - `Sources/SnapMate/CaptureFlow.swift`, `AppDelegate.swift`, `main.swift`
- 빌드하지 말 것 (통합 단계에서 빌드함). 컴파일 가능한 정확한 코드를 작성할 것.
- 좌표 규약: 화면 전역 rect 는 **CG 좌표계(주 화면 좌상단 원점, y 아래로 증가), 포인트 단위**.
  `SCDisplay.frame`, `SCWindow.frame` 과 동일한 좌표계. Cocoa(NSWindow/NSScreen/NSEvent) 좌표는
  `ScreenMath.cgRect(fromCocoa:)` 로 변환한다.
- 캡처 결과는 `CapturedImage(image: CGImage(픽셀), scale: 디스플레이 배율)`.
- 동시성: UI 코드는 `@MainActor`. Swift 5 모드이므로 엄격 검사 아님.

---

## 모듈 A — CaptureEngine (`Sources/SnapMate/Capture/CaptureEngine.swift`)

ScreenCaptureKit 기반 캡처 엔진. `import ScreenCaptureKit`.

```swift
enum CaptureError: LocalizedError {
    case permissionDenied   // "화면 기록 권한이 필요합니다..." 안내 포함
    case noDisplay
    case noWindow           // "캡처할 활성 창을 찾지 못했습니다."
    case failed(String)
    // errorDescription 은 한국어로
}

final class CaptureEngine {
    static let shared = CaptureEngine()
    /// 마우스 커서가 있는 디스플레이 전체를 캡처
    func captureFullScreen() async throws -> CapturedImage
    /// 최전면 앱(자기 자신 제외)의 최전면 일반 창을 캡처 (창 그림자 제외, 투명 배경)
    func captureActiveWindow() async throws -> CapturedImage
    /// CG 전역 좌표(포인트)의 rect 를 캡처
    func captureRect(_ rect: CGRect) async throws -> CapturedImage
    static func hasScreenRecordingPermission() -> Bool   // CGPreflightScreenCaptureAccess()
    static func requestPermission()                       // CGRequestScreenCaptureAccess()
}
```

구현 지침:
- `SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)` 로 콘텐츠 조회.
- 스크린샷은 `SCScreenshotManager.captureImage(contentFilter:configuration:)` (macOS 14+).
- 디스플레이 배율: `SCDisplay.displayID` ↔ `NSScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]` 매칭으로 `backingScaleFactor` 를 얻고, 못 찾으면 2.0.
- fullScreen: `NSEvent.mouseLocation`(Cocoa) → `ScreenMath.cgPoint(fromCocoa:)` → 해당 점을 포함하는 SCDisplay (없으면 첫 디스플레이). 필터 `SCContentFilter(display:excludingWindows: [])`. config.width/height = display.width/height × scale.
- captureRect: rect 중심점을 포함하는 SCDisplay 를 찾고 rect 를 디스플레이 frame 과 교집합으로 클램프. `config.sourceRect` = rect 를 디스플레이 로컬 좌표로 변환(rect.origin - display.frame.origin, 포인트). config.width/height = 클램프된 rect 크기 × scale (Int, 최소 1).
- activeWindow: `NSWorkspace.shared.frontmostApplication` 이 자기 자신이면 `NSRunningApplication` 중 `.activationPolicy == .regular` 이며 active 인 다른 앱 탐색. SCWindow 중 `owningApplication?.processID` 일치, `isOnScreen`, `windowLayer == 0`, frame 크기가 40×40 이상인 것 중 windows 배열에서 가장 앞의 것. 필터 `SCContentFilter(desktopIndependentWindow:)`. config.width/height = window.frame 크기 × scale, `config.ignoreShadowsSingleWindow = true`, `config.backgroundColor = .clear`(투명 PNG).
- 공통 config: `showsCursor = false`, `captureResolution = .best`.
- 권한 없으면 `CaptureError.permissionDenied` throw. SCShareableContent 호출이 실패하면 permissionDenied 로 매핑.

---

## 모듈 B — SelectionController (`Sources/SnapMate/Capture/SelectionOverlay.swift`)

드래그로 영역을 선택하는 전체 화면 오버레이. Shottr 스타일: 어두운 반투명 배경, 선택 영역은 밝게, 크기(포인트) 라벨 표시, 십자 커서.

```swift
@MainActor
final class SelectionController {
    static let shared = SelectionController()
    /// 마지막으로 선택한 영역 (CG 전역 좌표, 포인트). UserDefaults("snapmate.lastSelectionRect")에 영속화.
    private(set) var lastSelectionRect: CGRect?
    /// 오버레이를 띄우고 사용자가 드래그로 영역을 선택할 때까지 대기.
    /// 반환 시점에는 오버레이 창이 모두 닫혀 있어야 한다(캡처에 오버레이가 찍히면 안 됨).
    /// ESC 또는 클릭만 하고 드래그 없음(3×3pt 미만) → nil.
    /// 성공 시 lastSelectionRect 갱신 + 영속화 후 rect 반환.
    func beginSelection() async -> CGRect?
}
```

구현 지침:
- `NSScreen.screens` 각각에 borderless `NSWindow` (styleMask .borderless, level: .screenSaver, backgroundColor .clear, isOpaque false, ignoresMouseEvents false, collectionBehavior [.canJoinAllSpaces, .fullScreenAuxiliary]).
- 콘텐츠 뷰: 전체를 알파 0.25 검정으로 덮고, 드래그 중인 rect 는 clear 로 뚫고 1px 흰 테두리 + 우하단에 "W×H" pt 라벨.
- 마우스 다운→드래그→업. 업 시점 rect 를 Cocoa 전역 좌표로 만들고 `ScreenMath.cgRect(fromCocoa:)` 변환 후 continuation resume.
- ESC 키(로컬 keyDown 모니터 or keyDown override) → 취소. 창이 키 입력을 받도록 `canBecomeKey` override 한 NSWindow 서브클래스 사용, `makeKeyAndOrderFront`, `NSApp.activate`.
- `NSCursor.crosshair` 적용. 종료 시 커서/모니터/창 정리. 여러 화면에 걸친 드래그는 시작한 화면 기준으로만 처리해도 됨.
- CheckedContinuation 이중 resume 방지 가드 필수.
- init 에서 UserDefaults 의 lastSelectionRect 복원 (x,y,w,h 배열 또는 NSStringFromRect 문자열).

---

## 모듈 C — HotkeyManager (`Sources/SnapMate/Hotkeys/HotkeyManager.swift`)

Carbon `RegisterEventHotKey` 기반 전역 단축키. `import Carbon.HIToolbox`.

```swift
final class HotkeyManager {
    static let shared = HotkeyManager()
    /// 단축키가 눌리면 호출됨 (메인 스레드)
    var handler: ((CaptureKind) -> Void)?
    /// 기존 등록 해제 후 settings.hotkeys 전부 등록
    func registerAll(from settings: AppSettings)
    func unregisterAll()

    /// 시스템 심볼릭 단축키(스크린샷, Spotlight 등)와의 충돌 검사.
    /// 충돌 시 한국어 설명 문자열("macOS 시스템 단축키와 충돌합니다 (예: 화면 캡처)"), 없으면 nil.
    static func systemConflict(for hotkey: Hotkey) -> String?
    /// 앱 내 다른 캡처 기능과의 충돌 검사. excluding 은 지금 편집 중인 기능.
    static func internalConflict(for hotkey: Hotkey,
                                 excluding kind: CaptureKind,
                                 in hotkeys: [CaptureKind: Hotkey]) -> CaptureKind?
}
```

구현 지침:
- `InstallEventHandler(GetEventDispatcherTarget(), ...)` 로 kEventClassKeyboard/kEventHotKeyPressed 핸들러 1회 설치. hotKeyID.id 에 CaptureKind.allCases 인덱스를 넣어 매핑. C 콜백에서 UnsafeMutableRawPointer(userData) → HotkeyManager 복원 후 DispatchQueue.main 에서 handler 호출.
- EventHotKeyRef 배열 보관, unregisterAll 에서 `UnregisterEventHotKey`.
- systemConflict: `CopySymbolicHotKeys(&unmanagedArray)` 결과 배열의 각 dict 에서 kHISymbolicHotKeyCode/kHISymbolicHotKeyModifiers/kHISymbolicHotKeyEnabled 를 읽어, enabled 이고 keyCode/modifiers(cmd|shift|opt|ctrl 마스크만 비교) 가 일치하면 충돌. 잘 알려진 심볼릭 키(스크린샷 계열 28~31 등)는 이름을 붙여주면 좋지만 일반 메시지도 허용.
- 등록 실패(RegisterEventHotKey 반환 OSStatus != noErr)는 조용히 무시하지 말고 NSLog.

---

## 모듈 D — SaveManager (`Sources/SnapMate/Saving/SaveManager.swift`)

인코딩/저장/클립보드. `import ImageIO, UniformTypeIdentifiers, AppKit`.

```swift
enum SaveError: LocalizedError {
    case encodingFailed
    case writeFailed(String)
    // 한국어 설명
}

final class SaveManager {
    static let shared = SaveManager()
    /// 포맷으로 인코딩. DPI 메타데이터 = 72 × captured.scale (레티나 포인트 크기 유지).
    func encode(_ captured: CapturedImage, format: ImageFormat, jpegQuality: Double) -> Data?
    /// 설정 기준: targetDirectory(날짜별 폴더 생성) + 템플릿 파일명 + 중복 시 " 2", " 3" 부여 후 저장.
    @discardableResult
    func save(_ captured: CapturedImage, settings: AppSettings, date: Date = Date()) throws -> URL
    /// 지정된 URL 로 저장 (편집기 "다른 이름으로 저장"용). 확장자로 포맷 판단, 모르면 PNG.
    func write(_ captured: CapturedImage, to url: URL, format: ImageFormat, jpegQuality: Double) throws
    /// 클립보드에 이미지 복사 (NSImage, 포인트 크기 지정)
    func copyToClipboard(_ captured: CapturedImage)
}
```

구현 지침:
- CGImageDestination + UTType (.png/.jpeg/.heic/.tiff). 속성: kCGImageDestinationLossyCompressionQuality (jpeg/heic), kCGImagePropertyDPIWidth/Height = 72×scale, kCGImagePropertyPixelWidth/Height 는 자동.
- save: `FileManager.createDirectory(withIntermediateDirectories: true)` 로 폴더 생성. 파일명은 `settings.filename(for: date)` + 확장자. 존재하면 "이름 2.png", "이름 3.png" … (최대 9999).
- copyToClipboard: NSImage(cgImage:size: pointSize) → `NSPasteboard.general.clearContents()` + `writeObjects([image])`.

---

## 모듈 E — 설정 UI (`Sources/SnapMate/Settings/SettingsWindow.swift`, `Sources/SnapMate/Settings/LaunchAtLogin.swift`)

SwiftUI 설정 창 (NSWindow + NSHostingView). 탭: 일반 / 단축키.

```swift
// LaunchAtLogin.swift
enum LaunchAtLogin {
    static var isEnabled: Bool { get }          // SMAppService.mainApp.status == .enabled
    static func setEnabled(_ enabled: Bool) throws  // register()/unregister(). import ServiceManagement
}

// SettingsWindow.swift
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    func show()   // 창 생성(1회) + makeKeyAndOrderFront + NSApp.activate
}
```

일반 탭 (`AppSettings.shared` 를 `@ObservedObject` 로):
- 저장 위치: 현재 경로 표시 + "변경…" 버튼(NSOpenPanel, canChooseDirectories).
- 파일 형식: Picker (PNG/JPEG/HEIC/TIFF). JPEG/HEIC 선택 시 품질 Slider(0.3~1.0, %표시).
- 파일 이름 형식: TextField(filenameTemplate) + 실시간 미리보기(`AppSettings.expandTemplate` 현재 시각) + "기본값" 버튼 + 토큰 도움말 Text("사용 가능 토큰: yyyy MM dd HH mm ss — 예: 스크린샷 yyyy-MM-dd").
- 날짜별 폴더 정리: Picker(FolderOrganization.allCases, displayName) + 결과 경로 미리보기.
- 캡처 후: Toggle 3개 (편집기 열기 / 클립보드에 복사 / 소리 재생).
- 시작: Toggle("로그인 시 자동 시작") — LaunchAtLogin 과 동기화, setEnabled 실패 시 Alert("앱 번들로 실행해야 합니다").

단축키 탭:
- Toggle("단축키 지정 시 충돌 점검", isOn: $settings.checkHotkeyConflicts)
- CaptureKind.allCases 별 행: 제목 + HotkeyRecorderButton(현재 displayString 표시).
  - 클릭 → "키를 누르세요…" 상태, `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` 로 다음 keyDown 캡처, ESC 는 취소.
  - `Hotkey(event:)` 로 변환 실패(수정자 없음) 시 안내.
  - `settings.checkHotkeyConflicts` 가 켜져 있으면 `HotkeyManager.systemConflict` / `internalConflict` 검사.
    충돌 시 NSAlert: 메시지에 충돌 상대 표시, 버튼 "그래도 사용" / "취소".
  - 확정 시 `settings.hotkeys[kind] = newHotkey` 후 `HotkeyManager.shared.registerAll(from: settings)` 재등록.
  - "기본값으로 복원" 버튼: 모든 단축키를 defaultHotkey 로 되돌리고 재등록.
- 창 크기 대략 520×480, 제목 "SnapMate 설정".

---

## 모듈 F — 편집기 (`Sources/SnapMate/Editor/` 아래 여러 파일)

Shottr 스타일 주석 편집기. 파일 분할 자유 (예: `EditorWindowController.swift`, `EditorState.swift`, `Annotations.swift`, `EditorCanvasView.swift`, `EditorToolbarView.swift`).

**외부에 노출해야 하는 유일한 진입점 (CaptureFlow 가 호출):**
```swift
@MainActor
final class EditorWindowController: NSWindowController /* 상속은 자유 */ {
    /// 캡처 직후 편집기 창을 연다. savedURL 은 자동 저장된 파일 경로(덮어쓰기 저장 대상, nil 가능).
    static func open(captured: CapturedImage, savedURL: URL?)
}
```

도구 (Shottr 툴바 참고): 선택/이동, 화살표, 직선, 사각형, 타원, 텍스트, 펜(자유곡선), 형광펜(반투명 굵은 선), 픽셀화(모자이크), 순번 배지(①②③), 자르기(crop).
공통 컨트롤: 색상(ColorPicker 또는 프리셋+NSColorWell), 선 굵기(2/4/6/8), 실행 취소/다시 실행(⌘Z/⇧⌘Z), 저장(⌘S), 다른 이름으로 저장(⇧⌘S), 클립보드 복사 버튼.

구현 지침:
- 창: NSWindow(titled/closable/miniaturizable/resizable) + 상단 툴바는 SwiftUI(NSHostingView) HStack, 캔버스는 AppKit NSView 서브클래스(NSScrollView 안). 창 제목: 파일명 또는 "캡처 편집", 부제목 "W×Hpt".
- 캔버스는 **포인트 단위** (captured.pointSize) 로 표시. 그릴 때 base CGImage 를 캔버스 bounds 에 draw.
- 주석 모델: enum/struct 배열. 각 주석은 색/굵기/geometry 보유, `draw(in ctx: CGContext, canvasSize: CGSize, baseImage: CGImage)` 와 `hitTest(_ point: CGPoint) -> Bool`, `move(by delta: CGPoint)` 구현.
- 화살표: 끝점에 채운 삼각형 화살촉. 형광펜: 알파 0.35, 굵기 = lineWidth×4, round cap. 펜: 포인트 배열 path.
- 픽셀화: base 이미지의 해당 영역을 잘라 1/12 로 축소 후 interpolation .none 으로 확대해 그리기 (CGContext.interpolationQuality = .none). base 이미지 좌표 변환 시 scale 주의.
- 순번 배지: 클릭 시 현재 색 원 + 흰색 숫자. 번호는 기존 배지 최대값+1.
- 텍스트: 클릭 → 그 위치에 NSTextField(또는 NSTextView) 오버레이로 편집, Enter/포커스 아웃 시 주석으로 확정. 폰트 크기 = 14 + lineWidth×2. 선택 색 적용.
- 자르기: 드래그로 rect 표시 → Return 으로 적용/ESC 취소. 적용 시 base CGImage 를 픽셀 좌표로 crop 하고 모든 주석 좌표를 -origin 이동, 창/캔버스 크기 갱신.
- 선택 도구: 최상위 주석 hitTest → 클릭 선택(점선 하이라이트), 드래그 이동, Delete 키 삭제, ESC 선택 해제.
- 실행 취소: 상태 스냅샷(주석 배열 + baseImage 참조) 스택, 최대 50. 크롭 포함 모든 변경 전에 push.
- 저장(⌘S): 평탄화(flatten) → savedURL 있으면 그 URL 에 SaveManager.write (확장자→포맷), 없으면 SaveManager.save. 저장 후 창 부제목에 "저장됨 ✓" 잠깐 표시.
- 다른 이름으로 저장: NSSavePanel (allowedContentTypes = png/jpeg/heic/tiff, 기본 디렉터리 = 설정 저장 폴더, 기본 이름 = 설정 템플릿). SaveManager.write 사용.
- 클립보드 복사: 평탄화 후 SaveManager.copyToClipboard.
- 평탄화: 픽셀 크기 CGContext 생성(scale CTM 적용) → base + 주석 draw → CGImage → `CapturedImage(image:, scale: captured.scale)`.
- 여러 편집 창 동시 오픈 허용 (open 마다 새 컨트롤러, 강한 참조 유지 배열 + windowWillClose 시 해제).
- ESC 로 창을 닫지 않도록 주의 (도구 취소에만 사용).

---

## 모듈 G — 패키징/문서 (`scripts/build_app.sh`, `Resources/Info.plist`, `README.md`)

- `Resources/Info.plist`: CFBundleName SnapMate, CFBundleDisplayName SnapMate, CFBundleIdentifier `com.noainred.snapmate`, CFBundleShortVersionString 1.0.0, CFBundleVersion 1, CFBundleExecutable SnapMate, CFBundlePackageType APPL, LSMinimumSystemVersion 14.0, **LSUIElement true**, NSHighResolutionCapable true.
- `scripts/build_app.sh` (bash, `set -euo pipefail`):
  1. `swift build -c release`
  2. `dist/SnapMate.app/Contents/{MacOS,Resources}` 생성
  3. 바이너리 복사, Info.plist 복사
  4. `codesign --force --deep --sign - dist/SnapMate.app` (ad-hoc)
  5. 완료 메시지 + "화면 기록 권한을 허용하세요" 안내 출력
- `README.md` (한국어): 기능 소개(전체/활성 창/영역/이전 영역 캡처, 포맷/폴더/파일명 템플릿/날짜별 정리, 단축키+충돌 점검, 로그인 자동 시작, 편집기 도구 목록), 빌드 방법(`swift run` 개발용 / `scripts/build_app.sh` 배포용), 최초 실행 시 화면 기록 권한 안내(시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음), 기본 단축키 표(⌘⇧7/8/9/0), 파일명 토큰 표.
