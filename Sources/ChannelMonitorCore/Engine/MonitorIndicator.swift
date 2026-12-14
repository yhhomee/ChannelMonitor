// 菜单栏指示器五态（设计文档 §5.4）：由 App 层的监测/暂停标志与 pipeline 总体状态映射而来。
// Core 只存 SF Symbol 名字符串，不 import SwiftUI/AppKit。

/// 五态优先级：未监测 > 已暂停 > 总体状态（首轮结果未到按数据不足处理）。
public enum MonitorIndicator: String, Sendable, Equatable {
    case normal
    case attention
    case dataInsufficient
    case paused
    case notMonitoring

    /// - `!isMonitoring` → 未开始监测
    /// - `isPaused` → 已暂停（暂停优先于总体状态）
    /// - 否则 → `overallState`；首轮结果未到（nil）时为数据不足（数据确实不足，语义诚实）
    public static func resolve(isMonitoring: Bool, isPaused: Bool, overallState: OverallState?) -> MonitorIndicator {
        switch (isMonitoring, isPaused) {
        case (false, _): return .notMonitoring
        case (true, true): return .paused
        case (true, false): return overallState.map(MonitorIndicator.init(state:)) ?? .dataInsufficient
        }
    }

    private init(state: OverallState) {
        switch state {
        case .normal: self = .normal
        case .attention: self = .attention
        case .dataInsufficient: self = .dataInsufficient
        case .paused: self = .paused
        }
    }

    /// 五态文案（设计 §5.4，verbatim）。
    public var label: String {
        switch self {
        case .normal: return "正常"
        case .attention: return "注意"
        case .dataInsufficient: return "数据不足"
        case .paused: return "已暂停"
        case .notMonitoring: return "未开始监测"
        }
    }

    /// 五态 SF Symbol 名（设计 §5.4，verbatim）。
    public var symbolName: String {
        switch self {
        case .normal: return "checkmark.shield"
        case .attention: return "exclamationmark.shield"
        case .dataInsufficient: return "questionmark.circle"
        case .paused: return "pause.circle"
        case .notMonitoring: return "circle.dashed"
        }
    }
}
