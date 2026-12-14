import Foundation

public enum AppAppearance: String, CaseIterable, Sendable {
    case system, light, dark

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public enum RetentionPolicy: String, CaseIterable, Sendable {
    case hours24, days7, days30, none

    public var days: Int {
        switch self {
        case .hours24: return 1
        case .days7: return 7
        case .days30: return 30
        case .none: return 0
        }
    }

    public var title: String {
        switch self {
        case .hours24: return "24 小时"
        case .days7: return "7 天"
        case .days30: return "30 天"
        case .none: return "不保存历史"
        }
    }
}

/// 初始化只读取设置。即使旧版已有数据库，也不能据此推断用户同意采集。
public struct MonitorSettings {
    private let defaults: UserDefaults
    private enum Key {
        static let consent = "CMOnboardingComplete"
        static let enabled = "CMMonitoringEnabled"
        static let retention = "CMRetentionPolicy"
        static let topNavigation = "CMTopNavigation"
        static let appearance = "CMAppearance"
        static let showInDock = "CMShowInDock"
    }

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var consented: Bool { defaults.bool(forKey: Key.consent) }
    public var appearance: AppAppearance {
        get { defaults.string(forKey: Key.appearance).flatMap(AppAppearance.init) ?? .system }
        nonmutating set {
            guard consented else { return }
            defaults.set(newValue.rawValue, forKey: Key.appearance)
        }
    }
    public var showInDock: Bool {
        get { defaults.object(forKey: Key.showInDock) == nil || defaults.bool(forKey: Key.showInDock) }
        nonmutating set {
            guard consented else { return }
            defaults.set(newValue, forKey: Key.showInDock)
        }
    }
    public var topNavigation: Bool {
        get { defaults.bool(forKey: Key.topNavigation) }
        nonmutating set {
            guard consented else { return }
            defaults.set(newValue, forKey: Key.topNavigation)
        }
    }
    public var enabled: Bool {
        get { consented && defaults.bool(forKey: Key.enabled) }
        nonmutating set {
            guard consented else { return }
            defaults.set(newValue, forKey: Key.enabled)
        }
    }
    public var retention: RetentionPolicy {
        get { defaults.string(forKey: Key.retention).flatMap(RetentionPolicy.init) ?? .days7 }
        nonmutating set {
            guard consented else { return }
            defaults.set(newValue.rawValue, forKey: Key.retention)
        }
    }

    public func reset() {
        for key in [Key.consent, Key.enabled, Key.retention, Key.topNavigation, Key.appearance, Key.showInDock] {
            defaults.removeObject(forKey: key)
        }
    }

    public func accept() {
        guard !consented else { return }
        defaults.set(true, forKey: Key.consent)
        enabled = true
    }
}

public extension Copy {
    static let appearance = "外观"
    static let showInDock = "在 Dock 中显示图标"
    static let settingsTab = "设置"
    static let settingsMenu = "设置…"
    static let welcome = "欢迎使用 ChannelMonitor"
    static let begin = "开始监测"
    static let learnMore = "了解详情"
    static let less = "收起详情"
    static let scope = "检查代理、PAC、网络接口、路由、DNS 和本地监听端口，记录配置变化。"
    static let limits = "不做应用连接归因或流量分析，无法判断某个应用访问了哪些网站。"
    static let privacy = "隐私与数据"
    static let localOnly = "数据仅在本机处理和存储，不上传。无需系统扩展授权。"
    static let details = "记录可能包含 IP 地址、端口、进程名称和路径。不读取通信内容、文件内容或凭据，不修改网络配置。"
    static let controls = "可从菜单栏暂停或恢复监测，在设置中关闭监测、调整保留期限或删除全部历史。"
    static let retentionIntro = "默认保留 7 天，最多保存 500 份快照。"
    static let location = "存储位置"
    static let cacheSize = "缓存大小"
    static let showInFinder = "在访达中显示"
    static let monitor = "启用监测"
    static let monitorHelp = "开启后，应用下次启动时会自动监测。菜单栏暂停只对本次运行有效。"
    static let history = "本地历史"
    static let retention = "保留期限"
    static let retentionHelp = "到期清理已结束的事件、已恢复的告警和过期快照。最多保留 500 份快照。"
    static let currentOnly = "仅保留当前快照、持续中的事件、未恢复的告警和网络基线。"
    static let shorten = "缩短历史保留期限？"
    static let shortenHelp = "超出新期限的历史记录将立即删除，无法撤销。"
    static let apply = "确认更改"
    static let deleteHistory = "删除全部历史"
    static let deleteTitle = "确定删除全部历史？"
    static let deleteHelp = "将删除全部事件、告警、快照和采集错误，保留网络基线与设置。此操作无法撤销。监测开启时，后续采集会重新记录当前配置。"
    static let cancel = "取消"
    static let deleted = "已删除全部历史"
    static let maintenanceError = "历史维护失败"
    static let diagnostics = "采集诊断"
    static let lastSuccess = "最近成功"
    static let noSuccess = "尚未成功采集"
    static let failures = "连续失败次数"
    static let lastError = "最近错误"
    static let noError = "无"
    static let stopped = "监测已关闭。开启后可查看实时采集状态。"
    static let startError = "无法启动监测"
    static let retryStart = "重试启动"
}
