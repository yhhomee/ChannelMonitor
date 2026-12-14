import Foundation

// M2-2 Task 1：状态页“当前状态”的展示模型（设计 §5.5）。
// 纯函数：只做排序、截取与文案装配，不含 UI；文案一律取自 `Copy`。

/// 状态页上的一张告警卡片。
public struct StatusCard: Equatable, Sendable, Identifiable {
    public let alert: Alert
    /// 按声明顺序，最多 `StatusPresentation.evidenceLimit` 条
    public let evidence: [Evidence]
    public let inference: Inference?
    public let suggestion: String?

    public var id: UUID { alert.id }

    public init(alert: Alert, evidence: [Evidence], inference: Inference?, suggestion: String?) {
        self.alert = alert
        self.evidence = evidence
        self.inference = inference
        self.suggestion = suggestion
    }
}

public enum StatusPresentation {
    public static let evidenceLimit = 5

    /// affectsOverallStatus 的告警在前（各自保持传入顺序）；证据截取前 evidenceLimit 条。
    public static func cards(from alerts: [Alert]) -> [StatusCard] {
        let ordered = alerts.filter { $0.affectsOverallStatus } + alerts.filter { !$0.affectsOverallStatus }
        return ordered.map { alert in
            StatusCard(
                alert: alert,
                evidence: Array(alert.evidence.prefix(evidenceLimit)),
                inference: Copy.inference(forRuleID: alert.ruleID),
                suggestion: Copy.suggestion(forRuleID: alert.ruleID)
            )
        }
    }
}
