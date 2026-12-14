import AppKit
import ChannelMonitorCore

/// 在独立进程中测试实际 AppModel 与窗口，使用临时偏好域和临时库。
@main @MainActor
struct AppLifecycleTests {
    static func main() async throws {
        let start = Date(timeIntervalSince1970: 0)
        for (age, delay) in [(0.0, 5.0), (59.5, 0.5), (60, 60), (121, 59), (3599, 1), (3600, 3600)] {
            precondition(LastCollectionLabel.nextUpdate(from: start, at: start.addingTimeInterval(age)) == delay)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        if CommandLine.arguments.contains("--performance") {
            try await measureWindow()
            return
        }
        if CommandLine.arguments.contains("--preview") {
            try await reviewWindow()
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let database = root.appendingPathComponent("test.sqlite").path
        let name = "AppLifecycleTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let settings = MonitorSettings(defaults: defaults)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(settings: settings, databasePath: database)
        defer { model.shutdown() }
        func launchApp(_ model: AppModel) -> ApplicationDelegate {
            let delegate = ApplicationDelegate(model: model)
            delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            return delegate
        }
        let delegate = launchApp(model)
        precondition(app.activationPolicy() == .regular && model.showInDock)
        try await Task.sleep(for: .milliseconds(400))
        precondition(app.windows.contains { $0.title == Copy.windowTitle && $0.isVisible })
        model.setMonitoring(true)
        await model.maintain(.retain(.days30))
        precondition(!model.consented && !model.isMonitoring && !settings.enabled)
        precondition(!FileManager.default.fileExists(atPath: root.path))
        print("引导窗口可见，同意前无采集、无数据库目录")

        model.beginMonitoring()
        model.launch()
        model.beginMonitoring()
        precondition(model.isMonitoring && settings.enabled)
        for _ in 0..<100 {
            if model.lastResult != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(model.lastResult != nil && model.lastResult?.persistenceError == nil)
        precondition(model.diagnostics.count == CollectorSource.allCases.count)
        for tab in [MainTab.configuration, .timeline, .status] {
            model.tab = tab
            try await Task.sleep(for: .milliseconds(200))
            precondition(model.tab == tab)
        }
        model.showMainWindow(settings: true)
        try await Task.sleep(for: .milliseconds(200))
        precondition(model.tab == .settings && app.windows.filter { $0.title == Copy.windowTitle }.count == 1)
        print("开始监测、五个采集器诊断、页签选择和设置入口通过")

        model.setShowInDock(false)
        try await Task.sleep(for: .milliseconds(200))
        precondition(app.activationPolicy() == .accessory && !settings.showInDock && !model.dockChangeFailed)
        precondition(model.tab == .settings && model.isMonitoring)
        model.setShowInDock(true)
        try await Task.sleep(for: .milliseconds(200))
        precondition(app.activationPolicy() == .regular && settings.showInDock)
        let original = app.windows.first { $0.title == Copy.windowTitle && $0.isVisible }!
        original.close()
        precondition(!delegate.applicationShouldTerminateAfterLastWindowClosed(app) && model.isMonitoring)
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true)
        try await Task.sleep(for: .milliseconds(250))
        let visible = app.windows.filter { $0.title == Copy.windowTitle && $0.isVisible }
        precondition(visible.count == 1 && visible.first !== original && model.tab == .settings)
        model.setShowInDock(false)
        visible.first?.close()
        print("Dock 切换、关窗保留监测、重开与单窗口复用通过")
        model.togglePause()
        await model.maintain(.retain(.none))
        precondition(model.isPaused && settings.retention == .none && model.maintenanceError == nil)
        await model.maintain(.delete)
        let events = try await model.timeline()
        precondition(events.isEmpty && model.historyDeleted && model.lastResult == nil && model.lastEvent == nil)
        precondition(model.indicator == .paused && model.latestSnapshot == nil)
        model.setMonitoring(false)
        precondition(model.indicator == .notMonitoring && !model.isPaused && model.diagnostics.isEmpty)
        model.shutdown()
        print("暂停期间切换策略、删除历史及停止监测通过")

        let next = AppModel(settings: settings, databasePath: database)
        _ = launchApp(next)
        try await Task.sleep(for: .milliseconds(250))
        precondition(!next.showInDock && app.activationPolicy() == .accessory)
        let main = app.windows.first { $0.title == Copy.windowTitle && $0.isVisible }!
        main.close()
        print("已同意且隐藏 Dock 的用户重新启动仍显示主窗口")
        precondition(next.consented && !next.isMonitoring && next.retention == .none)
        next.setMonitoring(true)
        next.setMonitoring(true)
        precondition(next.isMonitoring)
        next.setMonitoring(false)
        try await Task.sleep(for: .milliseconds(300))
        precondition(next.lastResult == nil && next.indicator == .notMonitoring)
        await next.maintain(.delete)
        precondition(next.historyDeleted && !next.isMonitoring)
        next.shutdown()
        let reopened = AppModel(settings: settings, databasePath: database)
        settings.enabled = true
        let automatic = AppModel(settings: settings, databasePath: database)
        settings.showInDock = true
        let automaticDelegate = launchApp(automatic)
        try await Task.sleep(for: .seconds(1))
        precondition(automatic.isMonitoring && !reopened.monitoringEnabled)
        let current = app.windows.filter { $0.title == Copy.windowTitle && $0.isVisible }
        precondition(current.count == 1 && app.activationPolicy() == .regular)
        current[0].miniaturize(nil)
        try await Task.sleep(for: .seconds(1))
        let minimized = current[0].isMiniaturized
        _ = automaticDelegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        try await Task.sleep(for: .seconds(1))
        precondition(current[0].isVisible && !current[0].isMiniaturized)
        print("正常监测启动显示主窗口，最小化后重新打开", minimized ? "通过" : "未实际最小化")
        automatic.setShowInDock(false)
        automatic.setAppearance(.dark)
        automatic.toggleNavigation()
        automatic.showMainWindow(settings: true)
        try await Task.sleep(for: .milliseconds(500))
        await automatic.factoryReset()
        try await Task.sleep(for: .milliseconds(300))
        precondition(automatic.maintenanceError == nil && !automatic.consented && !automatic.isMonitoring)
        precondition(!settings.consented && !settings.enabled && automatic.tab == .status)
        precondition(automatic.showInDock && settings.showInDock && app.activationPolicy() == .regular)
        precondition(automatic.retention == .days7 && automatic.appearance == .system && !automatic.topNavigation)
        precondition(automatic.lastResult == nil && automatic.baseline == nil && automatic.lastEvent == nil)
        precondition(!FileManager.default.fileExists(atPath: database))
        automatic.launch()
        precondition(!automatic.isMonitoring && !FileManager.default.fileExists(atPath: database))
        automatic.beginMonitoring()
        precondition(automatic.isMonitoring && settings.consented)
        automatic.setMonitoring(false)
        await automatic.factoryReset()
        precondition(!automatic.consented && !FileManager.default.fileExists(atPath: database))
        print("运行中与关闭监测时均可恢复出厂设置，重新同意前不建库")
        automatic.shutdown()
        print("重启偏好、重复启停、关闭后删除历史与过期回调隔离通过")
        for window in app.windows where window.title == Copy.windowTitle { window.close() }
    }
}
