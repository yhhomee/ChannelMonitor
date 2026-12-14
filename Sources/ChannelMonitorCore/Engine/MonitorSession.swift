import Foundation
import SystemConfiguration

// 实施规格书 §3：采集调度（M2-0 重写）。
// - 分采集器节奏：Proxy/DNS 推送为主 + 兜底 30s、Interfaces 10s、Routes 5s（静默 2 分钟
//   退避 15s）、Processes 10s（存在活跃“注意”时 5s）；全部经会话串行队列，天然单飞。
// - 失败模型（§2.6）：RunningSnapshot 保留上次成功 section，失败源不参与 diff → 不产生
//   假“恢复/消失”事件；核心源连续 3 次失败（或无兜底数据的失败）→ “数据不足”。
// - pipeline 为变化驱动：静止系统零数据库写入（M3 空闲 CPU 目标）。
// - 观察窗口（§3/§10/§9.7）：暂停/恢复与睡眠/唤醒共用 beginGap/endGap；窗口内的变化在
//   恢复轮标注“暂停期间变化/睡眠期间变化”，事件时间戳一律用真实采集时间。
//
// 注意：onUpdate 在会话串行队列回调；AppModel 等调用方不得在回调内同步调用本类的
// 公共方法（queue.sync 会死锁），应切回自己的队列/主线程后再交互。

public final class MonitorSession {
    public typealias UpdateHandler = (PipelineResult) -> Void
    public typealias Capture = (CollectorSource, ProxySnapshot) -> CollectorResult

    public let store: SQLiteEventStore
    private let cadenceScale: Double
    private let capture: Capture
    private var retention: RetentionPolicy

    private let queue = DispatchQueue(label: "channelmonitor.session")
    private var timers: [CollectorSource: DispatchSourceTimer] = [:]
    private var dynamicStore: SCDynamicStore?
    private var selfPointer: UnsafeMutableRawPointer?
    private var onUpdate: UpdateHandler?

    // 采集与失败状态（仅会话队列访问）
    private var running = RunningSnapshot()
    private var tracker = FailureTracker()
    private var routeBackoff = RouteBackoffTracker()
    private var lastPipelined: NetworkSnapshot?
    private var lastCleanState = false
    private var lastStreak = 0
    private var persistenceFailed = false
    private var hasAttention = false
    // 上一次成功轮的开放告警/事件：落库失败轮沿用（仅成功轮更新）
    private var lastOpenAlerts: [Alert] = []
    private var lastOpenEvents: [EventItem] = []
    private var pendingSources: Set<CollectorSource> = []
    private var drainScheduled = false

    // 观察窗口（暂停/睡眠）：boundary 为窗口起点时的运行快照
    private var activeGap: (label: String, from: Date, boundary: NetworkSnapshot)?

    private var _isRunning = false
    private var _isPaused = false

    /// SCDynamicStore 通知模式（规格书 §2.1 变更通知）
    private static let notificationPatterns: [String] = [
        "State:/Network/Global/Proxies",
        "State:/Network/Service/.+/Proxies",
        "State:/Network/Global/DNS",
        "State:/Network/Service/.+/DNS",
        "State:/Network/Interface/.+/IPv4",
        "State:/Network/Interface/.+/IPv6",
    ]

    /// - cadenceScale：兜底节奏统一缩放（1 = 规格默认 §3；测试用 0.2）。
    /// - capture：按源采集的可注入闭包（默认真实采集分发）。
    public init(path: String, cadenceScale: Double = 1, retention: RetentionPolicy = .days7,
                capture: @escaping Capture = SourceCapture.capture) throws {
        self.store = try SQLiteEventStore(path: path)
        self.cadenceScale = max(0.05, cadenceScale)
        self.capture = capture
        self.retention = retention
    }

    deinit { stopLocked() }

    // MARK: - 生命周期

    public var isRunning: Bool { queue.sync { _isRunning } }
    public var isPaused: Bool { queue.sync { _isPaused } }

    /// 启动：立即全量采集一次，随后各源独立节奏 + 推送驱动。
    public func start(onUpdate: @escaping UpdateHandler) {
        queue.sync {
            precondition(!_isRunning, "MonitorSession 已运行")
            _isRunning = true
            self.onUpdate = onUpdate
            selfPointer = Unmanaged.passRetained(self).toOpaque()
            createDynamicStore()
        }
        queue.async { [weak self] in
            guard let self, self._isRunning else { return }
            self.captureAll()
            self.pipelineIfNeeded()
            self.startScheduling()
        }
    }

    public func stop() {
        queue.sync { stopLocked() }
    }

    /// 仅在持有/释放上下文线程一致时使用（deinit 走此路径，避免 queue.sync 死锁）。
    private func stopLocked() {
        guard _isRunning else { return }
        _isRunning = false
        _isPaused = false
        stopScheduling()
        activeGap = nil
        pendingSources.removeAll()
        if let storedPointer = selfPointer {
            Unmanaged<MonitorSession>.fromOpaque(storedPointer).release()
            selfPointer = nil
        }
        onUpdate = nil
    }

    // MARK: - 暂停/恢复与观察窗口

    /// 暂停监测（§3）：停掉所有 timer、释放 SCDynamicStore，开启“暂停期间变化”窗口；
    /// 暂停期间不产生任何新事件（§9.7）。
    public func pause() {
        queue.sync {
            guard _isRunning, !_isPaused else { return }
            _isPaused = true
            stopScheduling()
            beginGapLocked(label: ObservationGap.pauseLabel)
        }
    }

    /// 恢复监测（§3）：先做一次全量采集并与暂停前快照 diff（窗口标注），再重启调度。
    public func resume() {
        queue.sync {
            guard _isPaused else { return }
            _isPaused = false
            createDynamicStore()
            endGapLocked()
            startScheduling()
        }
    }

    /// 观察窗口开启（App 层在 willSleep 时调用，label = “睡眠期间变化”）；调度不停。
    public func beginGap(label: String) {
        queue.sync { beginGapLocked(label: label) }
    }

    /// 观察窗口收口（App 层在 didWake 时调用）：全量采集 + 与边界快照 diff + 窗口标注（§10）。
    public func endGap() {
        queue.sync { endGapLocked() }
    }

    private func beginGapLocked(label: String) {
        // 已有窗口（如暂停窗口）时不覆盖：暂停中的睡眠通知并入暂停窗口，由 resume 统一收口
        guard _isRunning, activeGap == nil else { return }
        activeGap = (label: label, from: Date(), boundary: running.merged(capturedAt: Date()))
    }

    private func endGapLocked() {
        // 暂停中的唤醒不采集不落库（§9.7），窗口留给 resume()；停止后的 endGap 为空操作
        guard _isRunning, !_isPaused else { return }
        let gap = activeGap
        activeGap = nil
        captureAll()
        guard let gap else {
            pipelineIfNeeded()
            return
        }
        runPipeline(gap: ObservationGap(label: gap.label, from: gap.from, to: Date()), previous: gap.boundary)
    }

    /// 与采集串行执行。标记仅重算展示结果，不触发额外采集、快照或基线写入。
    public func markEvent(id: UUID, action: EventAction) throws {
        try queue.sync {
            guard _isRunning, let snapshot = lastPipelined, !persistenceFailed else {
                throw SQLiteEventStore.StoreError.staleEvent
            }
            let (alerts, events) = try store.transaction {
                try store.markEvent(id: id, action: action)
                return (try store.openAlerts().map(\.alert), try store.openEvents())
            }
            let state = OverallStatusEngine.status(snapshot: snapshot, openAlerts: alerts, coreFailureStreak: lastStreak)
            let result = PipelineResult(
                capturedAt: snapshot.capturedAt, overallState: state.userReadable,
                cleanState: lastCleanState, baselineEstablished: false,
                hasCoreErrors: snapshot.hasCoreErrors, alertCount: alerts.count, openEventCount: events.count,
                alerts: alerts, openEvents: events, errors: snapshot.errors, disclaimer: Copy.disclaimer
            )
            publish(result)
        }
    }

    /// 清理成功后才切换策略，暂停期间也允许清理，不额外触发采集。
    public func updateRetention(_ policy: RetentionPolicy) throws {
        try queue.sync {
            try store.applyRetention(policy)
            retention = policy
        }
    }

    public func deleteHistory() throws {
        try queue.sync {
            var compactError: Error?
            do { try store.deleteAll() }
            catch let error as SQLiteEventStore.StoreError {
                guard case .compactionFailed = error else { throw error }
                compactError = error
            }
            lastPipelined = nil
            lastOpenAlerts = []
            lastOpenEvents = []
            persistenceFailed = false
            hasAttention = false
            // 丢弃删除前的观察窗口，恢复后按新一轮首次采集处理。
            activeGap = nil
            if let compactError { throw compactError }
        }
    }

    // MARK: - 诊断

    /// 各采集器最近成功时间 / 最近错误 / 连续失败计数（设置页诊断数据源）。
    public func diagnostics() -> [CollectorDiagnostic] {
        queue.sync { tracker.diagnostics() }
    }

    // MARK: - 调度（仅会话队列）

    private func startScheduling() {
        for source in CollectorSource.allCases {
            scheduleNext(for: source)
        }
    }

    private func stopScheduling() {
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        if let dynamicStore {
            SCDynamicStoreSetDispatchQueue(dynamicStore, nil)
            SCDynamicStoreSetNotificationKeys(dynamicStore, nil, nil)
            self.dynamicStore = nil
        }
    }

    /// 单源一次性 timer：每次触发后按当前间隔重排（路由退避 / 注意加频自然生效）。
    private func scheduleNext(for source: CollectorSource) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval(for: source))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.timers[source] = nil
            guard self._isRunning, !self._isPaused else { return }
            self.captureSource(source)
            self.pipelineIfNeeded()
            self.scheduleNext(for: source)
        }
        timer.resume()
        timers[source] = timer
    }

    private func interval(for source: CollectorSource) -> TimeInterval {
        let base: TimeInterval
        switch source {
        case .routes: base = routeBackoff.interval(at: Date())
        default: base = Cadence.interval(for: source, routesQuietFor: 0, hasAttention: hasAttention)
        }
        return Cadence.scaled(base, scale: cadenceScale)
    }

    private func createDynamicStore() {
        guard let context = selfPointer else { return }
        var dynamicStoreContext = SCDynamicStoreContext(
            version: 0, info: context, retain: nil, release: nil, copyDescription: nil
        )
        if let store = SCDynamicStoreCreate(nil, "ChannelMonitorWatch" as CFString, Self.onDynamicStoreChange, &dynamicStoreContext) {
            let patterns = Self.notificationPatterns as CFArray
            SCDynamicStoreSetNotificationKeys(store, nil, patterns)
            SCDynamicStoreSetDispatchQueue(store, queue)
            dynamicStore = store
        }
    }

    private static let onDynamicStoreChange: SCDynamicStoreCallBack = { _, changedKeys, context in
        guard let context else { return }
        let session = Unmanaged<MonitorSession>.fromOpaque(context).takeUnretainedValue()
        var sources: Set<CollectorSource> = []
        if let keys = changedKeys as? [String] {
            for key in keys {
                if key.contains("Proxies") { sources.insert(.proxy) }
                else if key.contains("DNS") { sources.insert(.dns) }
                else if key.contains("Interface") { sources.insert(.interfaces) }
            }
        }
        session.enqueueCapture(sources)   // 已在会话队列上
    }

    /// 推送事件合并（pendingSources 集合，一次 drain 统一处理），防通知风暴堆积采集。
    private func enqueueCapture(_ sources: Set<CollectorSource>) {
        guard !sources.isEmpty else { return }
        pendingSources.formUnion(sources)
        guard !drainScheduled else { return }
        drainScheduled = true
        queue.async { [weak self] in
            guard let self else { return }
            self.drainScheduled = false
            self.drainPending()
        }
    }

    private func drainPending() {
        guard _isRunning, !_isPaused else {
            pendingSources.removeAll()
            return
        }
        let sources = pendingSources
        pendingSources.removeAll()
        for source in sources.sorted(by: { $0.rawValue < $1.rawValue }) {
            captureSource(source)
        }
        pipelineIfNeeded()
    }

    // MARK: - 采集（仅会话队列）

    private func captureAll() {
        // 顺序 §2：proxy/dns → interfaces → routes → processes（进程归因依赖代理端口）
        for source in [CollectorSource.proxy, .dns, .interfaces, .routes, .processes] {
            captureSource(source)
        }
    }

    private func captureSource(_ source: CollectorSource) {
        let previousRoutes: RouteSnapshot? = (source == .routes) ? running.currentRoutes : nil
        let result = capture(source, running.currentProxy)
        running.apply(result)
        if result.errors.isEmpty {
            tracker.recordSuccess(source, at: result.capturedAt)
            if source == .routes, running.currentRoutes != previousRoutes {
                // 首次成功采集也计为变化（此前 nil → 有数据），避免首轮调度按“已静默”退避
                routeBackoff.recordChange(at: result.capturedAt)
            }
        } else {
            tracker.recordFailure(source, error: result.errors.first ?? .unavailable(reason: "未知错误"), at: result.capturedAt)
        }
    }

    // MARK: - Pipeline（变化驱动）

    private func pipelineIfNeeded() {
        // 窗口开启期间（睡眠/暂停）不落库：变化累积在 running 里，由 endGap 轮统一与边界
        // diff 并打窗口标注——否则先到的 timer 轮会把恢复事件提前落库、永久丢失标注（§5.3）
        guard _isRunning, activeGap == nil else { return }
        let merged = running.merged(capturedAt: Date())
        let streak = tracker.effectiveCoreFailureStreak(availableData: running.knownSources)

        // 触发条件：首轮 / 内容变化 / 有效失败连击变化（失败不改内容但要更新状态与诊断）
        let hasChanges: Bool
        if let lastPipelined {
            // 代理配置与进程采集不同步。即使监听端口列表没变，归因结果也可能刚更新。
            hasChanges = persistenceFailed || lastPipelined.errors != merged.errors
                || lastPipelined.attribution != merged.attribution
                || !DiffEngine.diff(previous: lastPipelined, current: merged).isEmpty
        } else {
            hasChanges = true
        }
        guard hasChanges || streak != lastStreak else { return }
        runPipeline(gap: nil, previous: nil, snapshot: merged, streak: streak)
    }

    private func runPipeline(
        gap: ObservationGap?,
        previous: NetworkSnapshot?,
        snapshot: NetworkSnapshot? = nil,
        streak: Int? = nil
    ) {
        let merged = snapshot ?? running.merged(capturedAt: Date())
        let effectiveStreak = streak ?? tracker.effectiveCoreFailureStreak(availableData: running.knownSources)
        do {
            let result = try Pipeline.run(
                store: store, snapshot: merged,
                coreFailureStreak: effectiveStreak, gap: gap, previous: previous, retention: retention
            )
            lastPipelined = merged
            lastStreak = effectiveStreak
            persistenceFailed = false
            lastCleanState = result.cleanState
            publish(result)
        } catch {
            persistenceFailed = true
            // 落库失败不终止监测；该周期跳过（lastPipelined 不动 → 下次采集时重试）。
            // 失败轮不得显示为“正常”（§10）：沿用上次成功轮的告警/事件，状态为“注意”或“数据不足”。
            let state = OverallStatusEngine.status(
                snapshot: merged, openAlerts: lastOpenAlerts, coreFailureStreak: effectiveStreak
            )
            onUpdate?(PipelineResult(
                capturedAt: merged.capturedAt,
                overallState: (state == .normal ? OverallState.dataInsufficient : state).userReadable,
                cleanState: false, baselineEstablished: false,
                hasCoreErrors: merged.hasCoreErrors,
                alertCount: lastOpenAlerts.count, openEventCount: lastOpenEvents.count,
                alerts: lastOpenAlerts, openEvents: lastOpenEvents, errors: merged.errors,
                disclaimer: Copy.disclaimer,
                persistenceError: "\(error)"
            ))
        }
    }

    private func publish(_ result: PipelineResult) {
        lastOpenAlerts = result.alerts
        lastOpenEvents = result.openEvents
        let attention = result.alertCount > 0
        if attention != hasAttention {
            hasAttention = attention
            rescheduleProcesses()
        }
        onUpdate?(result)
    }

    private func rescheduleProcesses() {
        if let timer = timers[.processes] {
            timer.cancel()
            timers[.processes] = nil
            scheduleNext(for: .processes)
        }
    }
}