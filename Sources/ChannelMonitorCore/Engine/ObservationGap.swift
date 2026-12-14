import Foundation

// 观察窗口（暂停/睡眠）收口信息（设计文档 §5.3；规格 §3/§10）。
// 暂停 = 停调度并记录边界；恢复/唤醒 = 全量采集 + 与边界快照 diff，
// 窗口内产生的变更标注为“暂停期间变化/睡眠期间变化”，时间戳一律用真实采集时间。

public struct ObservationGap: Sendable, Equatable {
    /// 暂停窗口标签（`pause()` 使用）。
    public static let pauseLabel = "暂停期间变化"
    /// 睡眠窗口标签（App 层 willSleep 接线使用）。
    public static let sleepLabel = "睡眠期间变化"

    public let label: String     // “暂停期间变化” / “睡眠期间变化”
    public let from: Date
    public let to: Date

    public init(label: String, from: Date, to: Date) {
        self.label = label
        self.from = from
        self.to = to
    }

    /// facts["观察窗口"] 的值，如 `暂停期间变化（10:00:00–10:00:05）`（本地时区）。
    public var factValue: String {
        "\(label)（\(Self.timeFormatter.string(from: from))–\(Self.timeFormatter.string(from: to))）"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}