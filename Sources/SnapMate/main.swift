import AppKit

// 최상위 코드는 메인 스레드에서 실행된다.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
    _ = delegate
}
