import AppKit

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel

    override init() {
        model = AppModel()
        super.init()
    }

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        model.applyDockPreference()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 等 SwiftUI 的启动与场景恢复完成，再把唯一的主窗口前置。
        DispatchQueue.main.async { [model] in
            model.showMainWindow()
            model.launch()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 其他窗口可见时主窗口仍可能最小化。让控制器统一处理还原、重建和前置。
        model.showMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
