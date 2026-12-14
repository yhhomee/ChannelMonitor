import AppKit
import SwiftUI
import ChannelMonitorCore

// 拦截测试窗口的复制动作，避免覆盖用户剪贴板。
private final class CopyProbe: NSTextView {
    var copiedText: String?

    override func copy(_ sender: Any?) {
        copiedText = (string as NSString).substring(with: selectedRange())
    }
}

@MainActor
private func checkCopy(in window: NSWindow) {
    let probe = CopyProbe(frame: .zero)
    probe.isEditable = false
    probe.isSelectable = true
    probe.string = "本地历史 events.sqlite"
    let previous = window.firstResponder
    window.contentView?.addSubview(probe)
    defer {
        window.makeFirstResponder(previous)
        probe.removeFromSuperview()
    }
    precondition(window.makeFirstResponder(probe))
    probe.setSelectedRange(NSRange(location: 2, length: 2))
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
    precondition(window.performKeyEquivalent(with: event))
    precondition(probe.copiedText == "历史")
    print("⌘C 复制选区通过")
}

@MainActor
private func durationField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.stringValue.hasPrefix(Copy.duration) { return field }
    for child in view.subviews {
        if let field = durationField(in: child) { return field }
    }
    return nil
}

// 所有视图预览使用测试采集器。只渲染本进程的内容视图，不读取屏幕。
private final class ReviewCapture {
    var proxy = ProxySnapshot.none
    var extraInterfaces: [NetworkInterface] = []

    func sample(_ source: CollectorSource, proxy: ProxySnapshot) -> CollectorResult {
        let value: SnapshotSection
        switch source {
        case .proxy: value = .proxy(self.proxy)
        case .dns: value = .dns(DNSSnapshot(globalServers: ["192.0.2.1"]))
        case .interfaces:
            let wifi = NetworkInterface(name: "en0", kind: .wifi, isUp: true, isRunning: true,
                                        ipv4: [IPv4AddressInfo(address: "192.0.2.10")], mtu: 1500)
            value = .interfaces(InterfaceSnapshot(interfaces: [wifi] + extraInterfaces, vpnServices: []))
        case .routes:
            let json = """
            {"defaultRoute":{"destination":"default","gateway":"192.0.2.1","flags":"UG","interface":"en0"},
             "virtualInterfaceRoutes":[],"otherNotableRoutes":[],"ipv6Routes":[]}
            """
            value = .routes(try! JSONDecoder().decode(RouteSnapshot.self, from: Data(json.utf8)))
        case .processes:
            let attribution = ProcessPortCollector.computeAttribution(proxy: proxy, listeners: [])
            value = .processes(ProcessPortSnapshot(listeners: [], attribution: attribution))
        }
        return CollectorResult(source: source, capturedAt: Date(), value: value, errors: [])
    }
}

@MainActor
func reviewWindow() async throws {
    let files = FileManager.default
    let folder = URL(fileURLWithPath: "build/preview", isDirectory: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let name = "ChannelMonitor.Review." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    let capture = ReviewCapture()
    let model = AppModel(settings: MonitorSettings(defaults: defaults),
                         databasePath: root.appendingPathComponent("events.sqlite").path, capture: capture.sample)
    defer {
        model.shutdown()
        defaults.removePersistentDomain(forName: name)
        try? files.removeItem(at: root)
    }
    NSApp.applicationIconImage = NSImage(contentsOfFile: "Assets/ChannelMonitor.icns")
    model.launch()
    model.showMainWindow()
    guard let window = NSApp.windows.first(where: { $0.title == Copy.windowTitle }),
          let view = window.contentView else { throw CocoaError(.fileReadUnknown) }
    precondition(model.appearance == .system && window.appearance == nil)
    func selectAppearance(_ mode: AppAppearance, expected: NSAppearance.Name?) async throws {
        func picker(in node: NSView) -> NSSegmentedControl? {
            if let control = node as? NSSegmentedControl,
               control.segmentCount == AppAppearance.allCases.count { return control }
            for child in node.subviews {
                if let control = picker(in: child) { return control }
            }
            return nil
        }
        guard let control = picker(in: view),
              let index = AppAppearance.allCases.firstIndex(of: mode) else {
            throw CocoaError(.fileReadUnknown)
        }
        control.selectedSegment = index
        precondition(control.sendAction(control.action, to: control.target))
        try await Task.sleep(for: .milliseconds(150))
        precondition(model.appearance == mode && window.appearance?.name == expected)
        precondition(MonitorSettings(defaults: defaults).appearance == mode)
        precondition(model.tab == .settings && model.isMonitoring)
    }
    // 鼠标事件仅交给本测试进程的窗口，验证左上角的切换按钮。
    func clickLayoutButton() async throws {
        let wasTop = model.topNavigation
        let tab = model.tab
        let point = NSPoint(x: 102, y: view.bounds.height - 23)
        if let zoom = window.standardWindowButton(.zoomButton) {
            precondition(zoom.convert(zoom.bounds, to: nil).maxX < 88)
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                          clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(150))
        precondition(model.topNavigation != wasTop && model.tab == tab)
        precondition(MonitorSettings(defaults: defaults).topNavigation == model.topNavigation)
    }
    func save(_ name: String, selectable texts: String...) async throws {
        try await Task.sleep(for: .milliseconds(400))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        // 同时渲染本测试窗口的标题栏，核对与系统窗口按钮的间距。
        let frame = view.superview ?? view
        guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appendingPathComponent(name + ".png"))
        print(name, bitmap.pixelsWide, bitmap.pixelsHigh, "窗口最小宽度", window.contentMinSize.width)
        for text in texts {
            func selectableField(in node: NSView) -> Bool {
                if let field = node as? NSTextField, field.isSelectable, field.stringValue == text {
                    return true
                }
                return node.subviews.contains { selectableField(in: $0) }
            }
            if !selectableField(in: view) {
                throw NSError(domain: "WindowReview", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "\(name) 未找到可选择的文本：\(text)"])
            }
        }
    }
    try await save("welcome", selectable: Copy.scope)
    precondition(!files.fileExists(atPath: root.path))
    model.beginMonitoring()
    model.setAppearance(.light)
    try await save("status", selectable: Copy.noAlerts)
    precondition(model.indicator == .normal)
    model.togglePause()
    var settings = ProxySettings.none
    settings.socks = ProxyEndpoint(host: "127.0.0.1", port: 7892)
    capture.proxy = ProxySnapshot(global: settings, services: [])
    model.togglePause()
    try await save("attention", selectable: "127.0.0.1:7892")
    precondition(model.indicator == .attention)
    model.tab = .configuration
    try await save("configuration", selectable: "默认路由")
    model.tab = .timeline
    try await save("timeline", selectable: "SOCKS 代理")
    let items = try await model.timeline()
    guard let active = items.first(where: { $0.kind == .proxy }) else { throw CocoaError(.fileReadUnknown) }
    try await model.markEvent(active.id, action: .handle)
    model.showMainWindow(settings: true)
    let size = try StorePaths.databaseSize(at: model.databasePath)
    precondition(size > 0)
    try await save("settings", selectable: model.databasePath, Copy.cacheSize,
                   size.formatted(.byteCount(style: .file, spellsOutZero: false)))
    let filesView = NSHostingView(rootView: DataManagementView(model: model)
        .background(.background).clipShape(RoundedRectangle(cornerRadius: 12)))
    filesView.frame = NSRect(x: 205, y: 90, width: 510, height: 440)
    view.addSubview(filesView)
    try await save("data-management", selectable: model.databasePath + "-wal", model.databasePath + "-shm")
    filesView.removeFromSuperview()
    checkCopy(in: window)
    precondition(model.indicator == .normal)
    precondition(!model.topNavigation)
    try await clickLayoutButton()
    try await save("top-settings", selectable: Copy.cacheSize)
    precondition(model.topNavigation && view.bounds.width == 920)
    try await selectAppearance(.dark, expected: .darkAqua)
    try await save("dark-settings", selectable: Copy.cacheSize)
    try await selectAppearance(.system, expected: nil)
    try await selectAppearance(.light, expected: .aqua)
    try await selectAppearance(.dark, expected: .darkAqua)
    print("外观选择控件、窗口即时切换与偏好保存通过")
    window.setContentSize(NSSize(width: 560, height: 400))
    for tab in MainTab.allCases {
        model.tab = tab
        try await save("compact-\(tab)")
        if tab == .timeline {
            let field = durationField(in: view)!
            precondition(field.font?.pointSize == NSFont.preferredFont(forTextStyle: .callout).pointSize)
            let original = field.stringValue
            let width = field.bounds.width
            for seconds in [359999, 360000] {
                let time = Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
                field.stringValue = Copy.duration + " " + time
                print("窄窗口", time, "所需宽度", field.intrinsicContentSize.width, "可用宽度", width)
                precondition(field.intrinsicContentSize.width <= width)
            }
            field.stringValue = original
        }
    }
    precondition(model.topNavigation && view.bounds.width == 560)
    try await clickLayoutButton()
    try await save("sidebar-settings", selectable: Copy.cacheSize)
    precondition(!model.topNavigation && view.bounds.width == window.contentMinSize.width,
                 "侧栏宽度检查：实际 \(view.bounds.width)，最小 \(window.contentMinSize.width)")
    try await clickLayoutButton()
    precondition(model.topNavigation && view.bounds.width == 560)
    func presentation(in window: NSWindow) -> WindowPresentation {
        window.contentView!.subviews.compactMap { ($0 as? NSHostingView<MainWindowView>)?.rootView.presentation }.first!
    }
    let state = presentation(in: window)
    state.filter = .active
    state.kind = .proxy
    state.collapsed = ["listeners"]
    let frame = window.frame
    window.close()
    precondition(!window.isVisible && !state.visible && model.isMonitoring)
    precondition(!view.subviews.contains { $0 is NSHostingView<MainWindowView> })
    model.showMainWindow()
    try await Task.sleep(for: .milliseconds(300))
    let reopened = NSApp.windows.first { $0.title == Copy.windowTitle && $0.isVisible }!
    precondition(reopened !== window && model.topNavigation && reopened.appearance?.name == .darkAqua)
    precondition(reopened.frame == frame && model.tab == .settings)
    let restored = presentation(in: reopened)
    precondition(restored.filter == .active && restored.kind == .proxy && restored.collapsed == ["listeners"])
    print("手动切换、窗口重建、页面、筛选、尺寸和外观保留通过")
    reopened.close()
}

// 使用隔离库和模拟采集器，只测当前测试进程，不把快照渲染到位图。
@MainActor
func measureWindow() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let name = "ChannelMonitor.Performance." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    let capture = ReviewCapture()
    let model = AppModel(settings: MonitorSettings(defaults: defaults),
                         databasePath: root.appendingPathComponent("events.sqlite").path, capture: capture.sample)
    defer {
        model.shutdown()
        defaults.removePersistentDomain(forName: name)
        try? files.removeItem(at: root)
    }
    NSApp.applicationIconImage = NSImage(contentsOfFile: "Assets/ChannelMonitor.icns")
    model.launch()
    model.beginMonitoring()
    try await Task.sleep(for: .seconds(1))
    precondition(model.lastResult != nil)
    model.togglePause()
    capture.extraInterfaces = (10..<42).map {
        NetworkInterface(name: "utun\($0)", kind: .utun, isUp: true, isRunning: true)
    }
    model.togglePause()
    try await Task.sleep(for: .seconds(1))
    let count = try await model.timeline().filter(\.isOpen).count
    print("持续事件", count)
    precondition(count >= 30)

    func usage() -> (cpu: Double, peak: Double) {
        var r = rusage()
        precondition(getrusage(RUSAGE_SELF, &r) == 0)
        let time = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) +
            Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
        return (time, Double(r.ru_maxrss) / 1e6)
    }
    func measure(_ phase: String, seconds: Int = 6) async throws {
        try await Task.sleep(for: .seconds(1))
        let start = usage()
        let then = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for: .seconds(seconds))
        let end = usage()
        let elapsed = ProcessInfo.processInfo.systemUptime - then
        print(phase, String(format: "CPU %.3f%%，累计峰值 RSS %.2f MB",
                            100 * (end.cpu - start.cpu) / elapsed, end.peak))
        fflush(stdout)
    }
    func currentWindow() -> NSWindow {
        NSApp.windows.first { $0.title == Copy.windowTitle && $0.isVisible }!
    }
    try await measure("未打开")
    model.showMainWindow()
    weak var target = currentWindow()
    target?.setContentSize(NSSize(width: 920, height: 640))
    target?.level = .floating
    target?.orderFrontRegardless()
    let state = target!.contentView!.subviews.compactMap {
        ($0 as? NSHostingView<MainWindowView>)?.rootView.presentation
    }.first!
    try await measure("状态")
    model.tab = .configuration
    try await measure("配置", seconds: 2)
    model.tab = .settings
    try await measure("设置")
    model.tab = .timeline
    try await Task.sleep(for: .seconds(1))
    let first = durationField(in: target!.contentView!)?.stringValue
    try await measure("时间线", seconds: 10)
    let last = durationField(in: target!.contentView!)?.stringValue
    if state.visible {
        precondition(first != nil && last != nil && first != last, "可见时间线应更新时长")
        print("时长变化", first!, last!)
    } else {
        print("时间线受遮挡，忽略前台读数")
    }
    target?.level = .normal
    target?.miniaturize(nil)
    try await Task.sleep(for: .seconds(1))
    if target?.isMiniaturized == true {
        try await measure("最小化")
        precondition(!state.visible)
    } else {
        print("未进入最小化，跳过该项")
    }
    model.showMainWindow()
    try await Task.sleep(for: .seconds(1))
    target?.orderOut(nil)
    try await measure("隐藏")
    precondition(!state.visible)
    model.showMainWindow()
    try await Task.sleep(for: .seconds(1))
    currentWindow().close()
    try await measure("关窗")
    precondition(model.isMonitoring && target == nil)

    let windows = NSHashTable<NSWindow>.weakObjects()
    for _ in 1...20 {
        model.showMainWindow()
        try await Task.sleep(for: .milliseconds(300))
        windows.add(currentWindow())
        currentWindow().close()
        try await Task.sleep(for: .milliseconds(100))
    }
    try await measure("重复开关 20 次后")
    precondition(windows.allObjects.isEmpty && model.isMonitoring)
    print("20 个窗口均已释放，监测仍在运行")
}
