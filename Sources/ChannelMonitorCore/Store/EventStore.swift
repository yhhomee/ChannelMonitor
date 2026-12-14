import Foundation

// 实施规格书 §5.2：事件存储协议。
// M1 先提供内存实现供引擎单测；SQLite 实现随 M1-2 接入（系统 sqlite3 C API，ADR-5/6）。

public protocol EventStore: AnyObject {
    /// 新事件（start / recover 的终结状态）
    func insert(_ event: EventItem) throws
    /// 更新事件（facts / lastSeen / endedAt / ignored / handled）
    func update(_ event: EventItem) throws
    /// 当前未结束事件（ended_at IS NULL）
    func openEvents() throws -> [EventItem]
    /// 全量事件（时间倒序）
    func allEvents() throws -> [EventItem]
    /// 删除全部（“删除历史”，随后应 VACUUM——由 SQLite 实现处理）
    func deleteAll() throws
}

public final class InMemoryEventStore: EventStore {
    private var events: [EventItem] = []

    public init() {}

    public func insert(_ event: EventItem) throws {
        events.append(event)
    }

    public func update(_ event: EventItem) throws {
        if let index = events.firstIndex(where: { $0.id == event.id }) {
            events[index] = event
        }
    }

    public func openEvents() throws -> [EventItem] {
        events.filter(\.isOpen)
    }

    public func allEvents() throws -> [EventItem] {
        events.sorted { $0.startedAt > $1.startedAt }
    }

    public func deleteAll() throws {
        events.removeAll()
    }
}