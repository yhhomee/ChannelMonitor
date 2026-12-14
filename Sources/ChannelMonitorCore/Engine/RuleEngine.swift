import Foundation

// 实施规格书 §7：P0 规则引擎。风险等级上限为“注意”（ADR-4）。
// 每条告警必须可序列化证据；事实/推断/不确定分层在 UI 表达，规则层只产出事实证据。

/// 统一免责声明（规格书 §7.2）。所有告警附近必须展示。
/// 同时承载状态页/配置页的固定文案与展示用纯函数（M2-2）：App 层只引用不另写。
public enum Copy {
    public static let disclaimer = "本结果仅表示本机网络配置或连接的技术风险，不构成违法行为认定。"
    public static let historyUnavailable = "历史无法保存"   // 规格 §10

    // MARK: 固定文案（值 verbatim）

    public static let lastCollectedPrefix = "最后采集于"
    public static let notCollected = "尚未采集"
    public static let pausedHint = "监测已暂停"
    public static let noAlerts = "未发现需要关注的网络配置变化"
    public static let noData = "暂无数据"
    public static let cannotConfirmPrefix = "无法确认："
    public static let keyEvidenceLabel = "关键证据"
    public static let inferenceLabel = "疑似判断"
    public static let basisLabel = "依据"
    public static let suggestionLabel = "建议"
    public static let detailsLabel = "详细字段"
    public static let windowTitle = "ChannelMonitor"
    public static let statusTab = "当前状态"
    public static let configTab = "网络配置"
    public static let openMainWindow = "打开主窗口"
    public static let lastEventPrefix = "最近事件"   // 菜单栏“最近事件：<摘要>”的前缀，不含冒号

    // MARK: 按规则的文案（规格 §8.4）

    /// 建议操作：按规则 ID；未知 ID 返回 nil。
    public static func suggestion(forRuleID ruleID: String) -> String? {
        switch ruleID {
        case "R-P0-101":
            return "前往系统设置 → 网络 → 代理，确认该代理是否为你主动开启；不需要时关闭对应代理配置"
        case "R-P0-102":
            return "前往系统设置 → 网络 → 代理，检查并关闭对应代理"
        case "R-P0-103":
            return "检查该应用是否仍在运行，或关闭系统代理配置"
        case "R-P0-104":
            return "确认该虚拟接口是否为你正在使用的 VPN 或隧道；不需要时断开对应的 VPN 连接"
        case "R-P0-105":
            return "确认该虚拟接口的来源（VPN 或其他软件）；不是你开启的，可检查已安装的 VPN 或代理类应用"
        case "R-P0-106":
            return "前往系统设置 → 网络 → 代理，检查自动代理配置（PAC）是否为你主动设置；不需要时关闭"
        case "R-P0-107":
            return "确认 DNS 服务器的变化是否来自你连接的网络或你主动修改的配置；不需要时恢复为自动获取"
        default:
            return nil
        }
    }

    /// 疑似判断：规格 §8.4 只给了 102/103 两条；其余规则返回 nil（不编造推断）。
    public static func inference(forRuleID ruleID: String) -> Inference? {
        switch ruleID {
        case "R-P0-102":
            return Inference(text: "代理软件可能已退出，但配置未恢复", basis: "端口无监听 + 基线对比")
        case "R-P0-103":
            return Inference(text: "代理软件仍在后台运行", basis: "配置启用 + 进程正在监听")
        default:
            return nil
        }
    }

    // MARK: 展示用纯函数

    /// 相对时间："X 秒前" / "X 分钟前" / "X 小时前"；date 晚于 now（时钟回拨）→ "0 秒前"。
    public static func relativeTime(from date: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date).rounded(.down)))
        if seconds < 60 { return "\(seconds) 秒前" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        return "\(minutes / 60) 小时前"
    }

    /// 采集错误原因：取 reason 原文。
    public static func errorReason(_ error: CollectionError) -> String {
        switch error {
        case .unavailable(let reason), .parseFailed(let reason), .permissionDenied(let reason):
            return reason
        }
    }

    /// 采集错误的统一说明：“无法确认：<采集源>采集失败（<原因>）”，状态页与配置页共用。
    public static func collectionErrorLine(source: CollectorSource, error: CollectionError) -> String {
        cannotConfirmPrefix + sourceTitle(source) + "采集失败（" + errorReason(error) + "）"
    }

    /// 采集源标题。
    public static func sourceTitle(_ source: CollectorSource) -> String {
        switch source {
        case .proxy: return "代理配置"
        case .interfaces: return "网络接口"
        case .routes: return "路由表"
        case .dns: return "DNS 设置"
        case .processes: return "进程与监听端口"
        }
    }
}

/// 规则层之外的“疑似判断”：text 为判断，basis 为依据；与事实证据分层展示。
public struct Inference: Equatable, Sendable {
    public let text: String
    public let basis: String

    public init(text: String, basis: String) {
        self.text = text
        self.basis = basis
    }
}

public enum Severity: String, Codable, Sendable {
    case attention   // P0 唯一等级，无 high
}

public struct Evidence: Codable, Sendable, Equatable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct Alert: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let ruleID: String
    public let ruleVersion: Int
    public let level: Severity
    public let title: String
    public let subjectKey: String
    public let evidence: [Evidence]
    public let createdAt: Date
    /// false 的规则（DNS）不改变总体状态（规格书 §2.4）
    public let affectsOverallStatus: Bool

    public init(
        id: UUID = UUID(),
        ruleID: String,
        ruleVersion: Int,
        level: Severity,
        title: String,
        subjectKey: String,
        evidence: [Evidence],
        createdAt: Date,
        affectsOverallStatus: Bool
    ) {
        self.id = id
        self.ruleID = ruleID
        self.ruleVersion = ruleVersion
        self.level = level
        self.title = title
        self.subjectKey = subjectKey
        self.evidence = evidence
        self.createdAt = createdAt
        self.affectsOverallStatus = affectsOverallStatus
    }

    public var aggregationKey: String { "\(ruleID)::\(subjectKey)" }
}

// MARK: - 规则表

public struct RuleDefinition: Sendable {
    public let id: String
    public let version: Int
    public let title: String
    /// false 的规则只产辅助事件，不参与总体状态
    public let affectsOverallStatus: Bool

    public init(id: String, version: Int, title: String, affectsOverallStatus: Bool) {
        self.id = id
        self.version = version
        self.title = title
        self.affectsOverallStatus = affectsOverallStatus
    }
}

public enum RuleTable {
    public static let all: [RuleDefinition] = [
        .init(id: "R-P0-101", version: 1, title: "系统代理已启用", affectsOverallStatus: true),
        .init(id: "R-P0-102", version: 2, title: "代理配置残留", affectsOverallStatus: true),
        .init(id: "R-P0-103", version: 2, title: "代理服务仍在运行", affectsOverallStatus: true),
        .init(id: "R-P0-104", version: 1, title: "默认路由指向虚拟接口", affectsOverallStatus: true),
        .init(id: "R-P0-105", version: 1, title: "新增虚拟接口", affectsOverallStatus: true),
        .init(id: "R-P0-106", version: 1, title: "PAC 配置启用", affectsOverallStatus: true),
        .init(id: "R-P0-107", version: 1, title: "DNS 配置变化", affectsOverallStatus: false),
    ]

    public static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// 自动结论文案禁词（规格书 §11.3 文案单测）。免责声明为唯一例外。
    public static let bannedWords = ["违法", "非法", "翻墙"]
}

// MARK: - 规则求值

public enum RuleEngine {

    public static func evaluate(
        snapshot: NetworkSnapshot,
        baseline: Baseline?,
        openEvents: [EventItem]
    ) -> [Alert] {
        var alerts: [Alert] = []
        let at = snapshot.capturedAt

        func rule(_ id: String) -> RuleDefinition {
            RuleTable.byID[id]!
        }
        func duration(_ subjectKey: String) -> String? {
            guard let event = openEvents.first(where: { $0.subjectKey == subjectKey }) else { return nil }
            return "已持续 \(Int(at.timeIntervalSince(event.startedAt))) 秒"
        }
        func make(_ id: String, subjectKey: String, evidence: [Evidence]) -> Alert {
            let def = rule(id)
            return Alert(
                ruleID: def.id, ruleVersion: def.version, level: .attention,
                title: def.title, subjectKey: subjectKey, evidence: evidence,
                createdAt: at, affectsOverallStatus: def.affectsOverallStatus
            )
        }

        let proxyEnabled = snapshot.proxy.global.isAnyEnabled
            || snapshot.proxy.services.contains { !$0.inheritsGlobal && $0.settings.isAnyEnabled }

        // R-P0-101 系统代理已启用
        if proxyEnabled {
            var evidence: [Evidence] = []
            let global = snapshot.proxy.global
            if let e = global.http { evidence.append(.init(label: "HTTP 代理", value: "\(e.host):\(e.port)")) }
            if let e = global.https { evidence.append(.init(label: "HTTPS 代理", value: "\(e.host):\(e.port)")) }
            if let e = global.socks { evidence.append(.init(label: "SOCKS 代理", value: "\(e.host):\(e.port)")) }
            if let pac = global.pacURL { evidence.append(.init(label: "PAC", value: pac)) }
            if global.autoDiscoveryEnabled { evidence.append(.init(label: "WPAD", value: "启用")) }
            for service in snapshot.proxy.services where !service.inheritsGlobal && service.settings.isAnyEnabled {
                evidence.append(.init(label: "来源服务", value: service.serviceName))
            }
            if baseline == nil {
                evidence.append(.init(label: "基线", value: "尚未建立基线"))
            }
            if let d = duration("proxy:global:socks") {
                evidence.append(.init(label: "持续时间", value: d))
            }
            if !evidence.isEmpty {
                alerts.append(make("R-P0-101", subjectKey: "proxy:global", evidence: evidence))
            }
        }

        // 按端点分组，同一轮可同时有残留和仍在监听的本地配置。
        if proxyEnabled, let endpoints = snapshot.attribution.endpoints {
            let absent = endpoints.filter { $0.state == .notListening }
            if !absent.isEmpty {
                let evidence = absent.map { Evidence(label: ProxyEndpoint.evidenceLabel, value: $0.endpoint.displayAddress) }
                alerts.append(make("R-P0-102", subjectKey: "proxy:global:notlistening",
                                   evidence: evidence + [Evidence(label: "端口监听", value: "无进程监听")]))
            }
            let active = endpoints.filter { $0.state == .listening || $0.state == .partiallyVisible }
            if !active.isEmpty {
                var evidence: [Evidence] = []
                for item in active {
                    evidence.append(Evidence(label: ProxyEndpoint.evidenceLabel, value: item.endpoint.displayAddress))
                    for match in item.matches {
                        evidence.append(Evidence(label: "监听进程", value: "\(match.processName ?? "未知进程")(PID \(match.pid ?? 0))"))
                        if let path = match.executablePath { evidence.append(Evidence(label: "进程路径", value: path)) }
                    }
                    if item.state == .partiallyVisible {
                        evidence.append(Evidence(label: "归属", value: "端口在监听但归属无法确认"))
                    }
                }
                alerts.append(make("R-P0-103", subjectKey: "proxy:global:listening", evidence: evidence))
            }
        }

        // R-P0-104 默认路由指向虚拟接口（需基线参照）
        if let route = snapshot.defaultRoute, InterfaceClassifier.isVirtual(route.interface) {
            var evidence = [
                Evidence(label: "默认路由接口", value: route.interface),
                Evidence(label: "网关", value: route.gateway),
            ]
            if let baseline, let baseIface = baseline.defaultRouteInterface {
                evidence.append(Evidence(label: "基线接口", value: baseIface))
                if baseline.defaultRouteInterface != route.interface {
                    alerts.append(make("R-P0-104", subjectKey: "route:default", evidence: evidence))
                }
            } else {
                evidence.append(Evidence(label: "基线", value: "尚未建立基线"))
                alerts.append(make("R-P0-104", subjectKey: "route:default", evidence: evidence))
            }
        }

        // R-P0-105 新增虚拟接口（基线差集；无基线时不告警，避免默认 utun0-3 首启刷屏）
        if let baseline {
            for iface in snapshot.interfaces where iface.isVirtual && !baseline.virtualInterfaceNames.contains(iface.name) {
                var evidence = [
                    Evidence(label: "接口", value: iface.name),
                    Evidence(label: "类型", value: iface.kind.displayName),
                ]
                if let addr = iface.ipv4.map(\.address).joinedOptional {
                    evidence.append(Evidence(label: "IP", value: addr))
                }
                if let vpn = iface.vpnServiceName {
                    evidence.append(Evidence(label: "VPN", value: vpn))
                } else {
                    evidence.append(Evidence(label: "来源", value: "未知来源（无已注册 VPN 服务）"))
                }
                alerts.append(make("R-P0-105", subjectKey: "if:\(iface.name)", evidence: evidence))
            }
        }

        // R-P0-106 PAC 配置启用
        let global = snapshot.proxy.global
        if let pac = global.pacURL {
            alerts.append(make("R-P0-106", subjectKey: "proxy:global:pac", evidence: [
                Evidence(label: "PAC URL", value: pac)
            ]))
        }
        if global.autoDiscoveryEnabled {
            alerts.append(make("R-P0-106", subjectKey: "proxy:global:wpad", evidence: [
                Evidence(label: "WPAD", value: "启用自动发现")
            ]))
        }

        // R-P0-107 DNS 配置变化（辅助，不改变总体状态）
        if let baseline {
            let currentServers = snapshot.dns.globalServers
            if baseline.dnsServers != currentServers {
                alerts.append(make("R-P0-107", subjectKey: "dns:global", evidence: [
                    Evidence(label: "当前 DNS", value: currentServers.joined(separator: ", ")),
                    Evidence(label: "基线 DNS", value: baseline.dnsServers.joined(separator: ", ")),
                ]))
            }
        }

        return alerts
    }
}

extension Array where Element == String {
    /// ["a","b"] -> "a, b"；空数组 -> nil
    fileprivate var joinedOptional: String? {
        isEmpty ? nil : joined(separator: ", ")
    }
}

// MARK: - 告警聚合与恢复（规格书 §7.3）

public enum AlertEngine {

    /// 同类告警聚合：同一 rule_id + subject_key 未恢复期间只有一条。
    /// 返回需要新建的告警，以及已消失、应当恢复的开放告警 id。
    public static func reconcile(current: [Alert], open: [Alert]) -> (toCreate: [Alert], toResolve: [Alert]) {
        let currentKeys = Set(current.map(\.aggregationKey))
        let created = current.filter { alert in
            !open.contains { $0.aggregationKey == alert.aggregationKey && $0.affectsOverallStatus == alert.affectsOverallStatus }
        }
        let resolved = open.filter { !currentKeys.contains($0.aggregationKey) }
        return (created, resolved)
    }
}

// MARK: - 总体状态（规格书 §7.1/§2.6）

public enum OverallState: String, Codable, Sendable, CaseIterable {
    case normal, attention, dataInsufficient
    case paused   // 用户暂停监测时由 App 层强制
    // P0 不存在“高风险”状态（ADR-4），不提供该 case，UI 也无法显示。

    /// 由 `userReadable` 文案还原枚举（`PipelineResult.overallState` 为中文字符串）；未知文案返回 nil。
    public init?(userReadable: String) {
        guard let match = Self.allCases.first(where: { $0.userReadable == userReadable }) else { return nil }
        self = match
    }

    public var userReadable: String {
        switch self {
        case .normal: return "正常"
        case .attention: return "注意"
        case .dataInsufficient: return "数据不足"
        case .paused: return "已暂停"
        }
    }
}

public enum OverallStatusEngine {

    /// - 代理/接口/路由任一核心采集连续 3 周期失败 → 数据不足（规格书 §2.6）
    /// - 存在未忽略、未处理且影响状态的注意告警 → 注意
    /// - 否则 → 正常
    public static func status(
        snapshot: NetworkSnapshot,
        openAlerts: [Alert],
        coreFailureStreak: Int = 0,
        paused: Bool = false
    ) -> OverallState {
        if paused { return .paused }
        // §2.6：核心采集器连续 3 周期失败才“数据不足”（M2-0）；
        // 单次失败经 hasCoreErrors/采集诊断暴露，不直接改总体状态。
        if coreFailureStreak >= 3 {
            return .dataInsufficient
        }
        let visible = openAlerts.filter { $0.affectsOverallStatus }
            .filter { $0.ruleID != "" }
        if !visible.isEmpty {
            return .attention
        }
        return .normal
    }
}