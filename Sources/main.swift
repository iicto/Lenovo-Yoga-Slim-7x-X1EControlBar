import AppKit

/// 应用委托：以菜单栏常驻应用模式（无 Dock 图标）启动控制台，防止重复实例运行
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = AppController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 演示模式或离线截图自测模式允许独立运行，常规模式严格防重复实例
        let args = ProcessInfo.processInfo.arguments
        let isStandalone = args.contains("--demo")
            || args.contains("--snapshot")
            || ProcessInfo.processInfo.environment["X1E_DEMO_MODE"] == "1"
        if !isStandalone, let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            let others = running.filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.prepareForTermination()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
