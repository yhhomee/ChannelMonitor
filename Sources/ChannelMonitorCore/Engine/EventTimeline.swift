import Foundation

public enum EventAction: String, CaseIterable, Sendable {
    case ignore = "忽略此事件"
    case handle = "标记已处理"

    public var label: String { self == .ignore ? "已忽略" : "已处理" }
}

public enum EventFilter: String, CaseIterable, Sendable {
    case all = "全部状态"
    case active = "持续中"
    case recovered = "已恢复"
    case ignored = "已忽略"
    case handled = "已处理"

    func matches(_ event: EventItem) -> Bool {
        switch self {
        case .all: return true
        case .active: return event.isOpen
        case .recovered: return !event.isOpen
        case .ignored: return event.ignoredAt != nil
        case .handled: return event.handledAt != nil
        }
    }
}

extension ContentKind {
    public var title: String {
        switch self {
        case .proxy: return "代理与 PAC"
        case .interface: return "网络接口"
        case .route: return "路由"
        case .dns: return "DNS"
        case .listener: return "监听端口"
        }
    }
}

public extension EventItem {
    var action: EventAction? {
        if ignoredAt != nil { return .ignore }
        if handledAt != nil { return .handle }
        return nil
    }

    var displayTitle: String {
        let qualifier = kind == .interface ? facts["名称"] : facts["服务"]
        return qualifier.map { subjectLabel + " · " + $0 } ?? subjectLabel
    }

    var lifecycle: EventFilter { isOpen ? .active : .recovered }

    /// 101 汇总全部代理，102/103 仅汇总手动代理端口。PAC、WPAD 及其他告警逐键关联。
    func contributes(to alert: Alert) -> Bool {
        switch alert.ruleID {
        case "R-P0-101":
            return kind == .proxy && subjectKey.hasPrefix("proxy:")
        case "R-P0-102", "R-P0-103":
            guard kind == .proxy, [":http", ":https", ":socks"].contains(where: subjectKey.hasSuffix) else { return false }
            guard alert.ruleVersion >= 2 else { return true }
            guard let host = facts["host"], let port = facts["port"].flatMap(Int.init) else { return false }
            let address = ProxyEndpoint(host: host, port: port).displayAddress
            return alert.evidence.contains { $0.label == ProxyEndpoint.evidenceLabel && $0.value == address }
        default:
            return subjectKey == alert.subjectKey
        }
    }
}

extension ProxyEndpoint {
    static let evidenceLabel = "本地代理端点"
}

public enum EventTimeline {
    public static func rows(_ events: [EventItem], kind: ContentKind?, filter: EventFilter) -> [EventItem] {
        events.filter { (kind == nil || $0.kind == kind) && filter.matches($0) }
            .sorted {
                if $0.isOpen != $1.isOpen { return $0.isOpen }
                if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
    }
}

public extension Copy {
    static let timelineTab = "事件时间线"
    static let allKinds = "全部类型"
    static let kindFilter = "事件类型"
    static let statusFilter = "事件状态"
    static let emptyTimeline = "暂无事件"
    static let noMatches = "没有符合筛选条件的事件"
    static let readError = "无法读取事件"
    static let actionError = "无法更新事件"
    static let retry = "重新加载"
    static let resetFilters = "清除筛选"
    static let actionHint = "仅停止本次事件的提醒，仍会记录变化。其他未处理的事件可能继续触发同一告警。"
    static let beforeChange = "变化前"
    static let latestFacts = "最近记录"
    static let duration = "持续时间"
    static let started = "开始"
    static let ended = "结束"
}
