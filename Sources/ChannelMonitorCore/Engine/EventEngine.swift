import Foundation

// 实施规格书 §6.2/§8.1：事件生命周期（active / recovered + 忽略 / 已处理标记）。
// 事件在配置变化时随 diff 创建、随恢复结束；相同问题只更新原事件，避免重复告警。

public struct EventItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let kind: ContentKind
    public let subjectKey: String
    public let subjectLabel: String
    public var startedAt: Date
    public var lastSeenAt: Date
    public var endedAt: Date?              // nil = 持续中
    public var facts: [String: String]
    public var previousFacts: [String: String]?
    public var ignoredAt: Date?           // “忽略此事件”：不再提醒，客观记录继续
    public var handledAt: Date?           // “我已处理”：降级展示

    public init(
        id: UUID = UUID(),
        kind: ContentKind,
        subjectKey: String,
        subjectLabel: String,
        startedAt: Date,
        lastSeenAt: Date,
        endedAt: Date? = nil,
        facts: [String: String],
        previousFacts: [String: String]? = nil,
        ignoredAt: Date? = nil,
        handledAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.subjectKey = subjectKey
        self.subjectLabel = subjectLabel
        self.startedAt = startedAt
        self.lastSeenAt = lastSeenAt
        self.endedAt = endedAt
        self.facts = facts
        self.previousFacts = previousFacts
        self.ignoredAt = ignoredAt
        self.handledAt = handledAt
    }

    public var isOpen: Bool { endedAt == nil }
}

public enum EventMutation: Sendable, Equatable {
    case start(EventItem)
    case update(EventItem)
    case recover(EventItem)

    public var item: EventItem {
        switch self {
        case .start(let item), .update(let item), .recover(let item): return item
        }
    }
}

public enum EventEngine {

    /// 由 diff 变化驱动事件生命周期（纯函数）。
    public static func apply(changes: [NetworkChange], open: [EventItem], at date: Date) -> [EventMutation] {
        var openByKey: [String: EventItem] = [:]
        for item in open where item.isOpen && openByKey[item.subjectKey] == nil {
            openByKey[item.subjectKey] = item
        }

        var mutations: [EventMutation] = []
        for change in changes.sorted(by: { $0.subjectKey < $1.subjectKey }) {
            switch change.kind {
            case .appeared, .changed:
                if let existing = openByKey[change.subjectKey] {
                    // 更新同一事件，保留用户标记。
                    var updated = existing
                    updated.facts = change.facts
                    if !change.previousFacts.isEmpty { updated.previousFacts = change.previousFacts }
                    Self.preserveObservationGap(from: existing, into: &updated.facts)
                    updated.lastSeenAt = max(updated.lastSeenAt, date)
                    mutations.append(.update(updated))
                } else {
                    let item = EventItem(
                        kind: change.contentKind,
                        subjectKey: change.subjectKey,
                        subjectLabel: change.subjectLabel,
                        startedAt: date,
                        lastSeenAt: date,
                        facts: change.facts,
                        previousFacts: change.previousFacts.isEmpty ? nil : change.previousFacts
                    )
                    mutations.append(.start(item))
                }

            case .disappeared:
                if let existing = openByKey[change.subjectKey] {
                    var updated = existing
                    updated.endedAt = date
                    updated.lastSeenAt = max(updated.lastSeenAt, date)
                    mutations.append(.recover(updated))
                }
            }
        }
        return mutations
    }

    /// 对仍然存在的 subject 刷新 lastSeenAt（进化版“持续观察”更新）。
    public static func touch(open: [EventItem], presentKeys: Set<String>, at date: Date) -> [EventItem] {
        open.map { item in
            guard item.isOpen, presentKeys.contains(item.subjectKey), date > item.lastSeenAt else { return item }
            var updated = item
            updated.lastSeenAt = date
            return updated
        }
    }

    /// 采集失败不得结束事件（规格书 §6.2）。
    public static func noneOnFailures() -> [EventMutation] { [] }

    /// “观察窗口”标注在事件后续 facts 更新中保留（设计 §5.3）。
    /// .disappeared 不改 facts，天然保留；此处覆盖会覆盖 facts 的更新路径。
    private static func preserveObservationGap(from existing: EventItem, into facts: inout [String: String]) {
        if facts["观察窗口"] == nil, let value = existing.facts["观察窗口"] {
            facts["观察窗口"] = value
        }
    }
}