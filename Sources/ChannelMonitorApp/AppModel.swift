import AppKit
import ChannelMonitorCore
import Combine
import Foundation

enum MainTab: Hashable, CaseIterable { case status, configuration, timeline, settings }

@MainActor
final class AppModel: ObservableObject {
    @Published var tab: MainTab = .status
    @Published private(set) var showInDock: Bool
    @Published private(set) var dockChangeFailed = false
    @Published private(set) var topNavigation: Bool
    @Published private(set) var appearance: AppAppearance
    @Published private(set) var consented: Bool
    @Published private(set) var retention: RetentionPolicy
    @Published private(set) var monitoringEnabled: Bool
    @Published private(set) var isMonitoring = false
    @Published private(set) var isPaused = false
    private(set) var pausedAt: Date?
    @Published private(set) var indicator = MonitorIndicator.notMonitoring
    @Published private(set) var lastResult: PipelineResult?
    var alertCount: Int { lastResult?.alertCount ?? 0 }
    @Published private(set) var lastEvent: EventItem?
    @Published private(set) var latestEventReadFailed = false
    @Published private(set) var timelineRevision = 0
    @Published private(set) var latestSnapshot: NetworkSnapshot?
    @Published private(set) var baseline: Baseline?
    @Published private(set) var diagnostics: [CollectorDiagnostic] = []
    @Published private(set) var startupError: String?
    @Published private(set) var maintaining = false
    @Published private(set) var maintenanceError: String?
    @Published private(set) var historyDeleted = false

    let databasePath: String
    private let settings: MonitorSettings
    private let capture: MonitorSession.Capture
    private var session: MonitorSession?
    private var store: SQLiteEventStore?
    private let mainWindowController = MainWindowController()
    private var cleanupTask: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var launched = false

    init(settings: MonitorSettings = MonitorSettings(), databasePath: String = StorePaths.resolvedDatabasePath(),
         capture: @escaping MonitorSession.Capture = SourceCapture.capture) {
        self.capture = capture
        self.settings = settings
        self.databasePath = databasePath
        showInDock = settings.showInDock
        topNavigation = settings.topNavigation
        appearance = settings.appearance
        consented = settings.consented
        retention = settings.retention
        monitoringEnabled = settings.enabled
    }

    /// 首次启动只读偏好。已有旧版数据库不能替代明确同意。
    func launch() {
        guard !launched else { return }
        launched = true
        guard consented else { return }
        configure()
    }

    func beginMonitoring() {
        guard !consented else { return }
        settings.accept()
        consented = true
        monitoringEnabled = true
        configure()
    }

    private func configure() {
        observeSystemEvents()
        if monitoringEnabled {
            start()
        } else if FileManager.default.fileExists(atPath: databasePath) {
            // 监测关闭时仍允许查看和删除已有历史，不启动采集器。
            do {
                let history = try SQLiteEventStore(path: databasePath)
                store = history
                try history.applyRetention(retention)
                refreshHistory()
            } catch { startupError = Copy.maintenanceError + "：" + String(describing: error) }
        }
        cleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                guard let self else { return }
                await self.maintain(.retain(self.retention))
            }
        }
    }

    func setMonitoring(_ enabled: Bool) {
        guard consented, !maintaining else { return }
        settings.enabled = enabled
        monitoringEnabled = enabled
        if enabled { start() } else { stopMonitoring() }
    }

    private func start() {
        guard consented, monitoringEnabled, session == nil else { return }
        startupError = nil
        do {
            let current = try MonitorSession(path: databasePath, retention: retention, capture: capture)
            try current.updateRetention(retention)
            session = current
            store = current.store
            isMonitoring = true
            updateIndicator()
            current.start { [weak self, weak current] result in
                // 会话队列内不能同步调用 diagnostics() 等方法。忽略已关闭会话的迟到结果。
                Task { @MainActor in
                    guard let self, let current, self.session === current else { return }
                    self.apply(result, session: current)
                }
            }
        } catch {
            startupError = Copy.startError + "：" + String(describing: error)
        }
    }

    private func stopMonitoring() {
        session?.stop()
        session = nil
        isMonitoring = false
        isPaused = false
        pausedAt = nil
        diagnostics = []
        startupError = nil
        clearPresentation()
    }

    func togglePause() {
        guard let session, !maintaining else { return }
        if isPaused {
            session.resume()
            pausedAt = nil
        } else {
            session.pause()
            pausedAt = Date()
        }
        isPaused.toggle()
        updateIndicator()
    }

    func showMainWindow(settings: Bool = false) {
        if settings && consented { tab = .settings }
        mainWindowController.show(model: self)
    }

    func factoryReset() async {
        guard consented, launched, !maintaining else { return }
        maintaining = true
        defer { maintaining = false }
        maintenanceError = nil
        historyDeleted = false
        // 先排空采集队列。异步回调仍受 session 身份检查保护。
        stopMonitoring()
        store = nil
        let path = databasePath
        do {
            try await Task.detached(priority: .userInitiated) {
                try SQLiteEventStore.removeForReset(at: path)
            }.value
        } catch {
            settings.enabled = false
            monitoringEnabled = false
            maintenanceError = "重置未完成，监测已关闭。请检查数据库或退出其他实例后重试。\n" + String(describing: error)
            return
        }
        shutdown()
        settings.reset()
        applyDockPreference()
        consented = false
        monitoringEnabled = false
        tab = .status
        appearance = .system
        topNavigation = false
        retention = .days7
        mainWindowController.resetPresentation()
        launch()
    }

    func applyDockPreference() {
        applyDockPolicy(settings.showInDock)
    }

    func setShowInDock(_ enabled: Bool) {
        guard consented, !maintaining else { return }
        applyDockPolicy(enabled)
        guard !dockChangeFailed else { return }
        settings.showInDock = enabled
        // 切到菜单栏模式时系统可能隐藏现有窗口，保留当前设置页面。
        showMainWindow()
    }

    private func applyDockPolicy(_ enabled: Bool) {
        let policy: NSApplication.ActivationPolicy = enabled ? .regular : .accessory
        dockChangeFailed = NSApp.activationPolicy() != policy && !NSApp.setActivationPolicy(policy)
        showInDock = dockChangeFailed ? NSApp.activationPolicy() == .regular : enabled
    }

    func setAppearance(_ mode: AppAppearance) {
        guard consented, appearance != mode else { return }
        appearance = mode
        settings.appearance = mode
        mainWindowController.applyAppearance(mode)
    }

    func toggleNavigation() {
        guard consented else { return }
        topNavigation.toggle()
        settings.topNavigation = topNavigation
        mainWindowController.updateMinimumSize(topNavigation: topNavigation)
    }

    func shutdown() {
        cleanupTask?.cancel()
        cleanupTask = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        stopMonitoring()
        store = nil
        launched = false
    }

    func timeline() async throws -> [EventItem] {
        guard let store else { return [] }
        return try await Task.detached(priority: .userInitiated) { try store.allEvents() }.value
    }

    func markEvent(_ id: UUID, action: EventAction) async throws {
        guard let session, !maintaining else { throw SQLiteEventStore.StoreError.noOpenDB }
        try await Task.detached(priority: .userInitiated) {
            try session.markEvent(id: id, action: action)
        }.value
    }

    enum Maintenance { case retain(RetentionPolicy), delete }

    /// 手动和定时清理走相同路径。启用监测时与采集串行，VACUUM 不阻塞主线程。
    func maintain(_ operation: Maintenance) async {
        guard consented, !maintaining else { return }
        maintaining = true
        maintenanceError = nil
        historyDeleted = false
        defer { maintaining = false }
        let current = session
        let history = store
        let path = databasePath
        do {
            let opened = try await Task.detached {
                var database = history
                if database == nil, FileManager.default.fileExists(atPath: path) {
                    database = try SQLiteEventStore(path: path)
                }
                switch operation {
                case .retain(let policy):
                    if let current { try current.updateRetention(policy) }
                    else { try database?.applyRetention(policy) }
                case .delete:
                    if let current { try current.deleteHistory() }
                    else { try database?.deleteAll() }
                }
                return database
            }.value
            guard launched else { return }
            store = opened
            switch operation {
            case .retain(let policy):
                if policy != retention {
                    settings.retention = policy
                    retention = policy
                }
                refreshHistory()
            case .delete:
                clearPresentation()
                historyDeleted = true
            }
        } catch {
            if case SQLiteEventStore.StoreError.compactionFailed = error { clearPresentation() }
            maintenanceError = Copy.maintenanceError + "：" + String(describing: error)
        }
    }

    func refreshDiagnostics() {
        diagnostics = session?.diagnostics() ?? []
    }

    private func observeSystemEvents() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let sleep = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.beginGap(label: ObservationGap.sleepLabel) }
        }
        let wake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.endGap() }
        }
        let quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
        observers = [(center, sleep), (center, wake), (.default, quit)]
    }

    private func updateIndicator() {
        let state = lastResult.flatMap { OverallState(userReadable: $0.overallState) }
        indicator = .resolve(isMonitoring: isMonitoring, isPaused: isPaused, overallState: state)
    }

    private func clearPresentation() {
        lastResult = nil
        latestSnapshot = nil
        baseline = nil
        lastEvent = nil
        latestEventReadFailed = false
        timelineRevision += 1
        updateIndicator()
    }

    private func refreshHistory() {
        do {
            lastEvent = try store?.latestEvents(limit: 1).first
            latestEventReadFailed = false
        } catch {
            lastEvent = nil
            latestEventReadFailed = true
        }
        timelineRevision += 1
    }

    private func apply(_ result: PipelineResult, session: MonitorSession) {
        lastResult = result
        updateIndicator()
        refreshHistory()
        latestSnapshot = try? session.store.latestSnapshot()
        baseline = try? session.store.loadBaseline()
        refreshDiagnostics()
    }
}
