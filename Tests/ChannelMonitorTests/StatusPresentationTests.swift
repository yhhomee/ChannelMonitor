import ChannelMonitorCore
import Foundation

// M2-2 Task 1：状态页文案与展示模型（纯函数；规格 §8.4/§10，设计 §5.5）。
// 与 main.swift 的 check/checkEquals 共享；由 main.swift 在 runAppFoundationTests() 之后调用。

func testSuggestionsAndInferences() {
    checkEquals(Copy.suggestion(forRuleID: "R-P0-102"), "前往系统设置 → 网络 → 代理，检查并关闭对应代理", "R-P0-102 建议（规格 §8.4 verbatim）")
    checkEquals(Copy.suggestion(forRuleID: "R-P0-103"), "检查该应用是否仍在运行，或关闭系统代理配置", "R-P0-103 建议（规格 §8.4 verbatim）")
    checkEquals(
        Copy.inference(forRuleID: "R-P0-102"),
        Inference(text: "代理软件可能已退出，但配置未恢复", basis: "端口无监听 + 基线对比"),
        "R-P0-102 疑似判断（规格 §8.4 verbatim）"
    )
    checkEquals(
        Copy.inference(forRuleID: "R-P0-103"),
        Inference(text: "代理软件仍在后台运行", basis: "配置启用 + 进程正在监听"),
        "R-P0-103 疑似判断（规格 §8.4 verbatim）"
    )
    check(Copy.suggestion(forRuleID: "R-P0-999") == nil, "未知规则无建议")
    for rule in RuleTable.all {
        check(Copy.suggestion(forRuleID: rule.id) != nil, "每条规则都有建议操作：\(rule.id)")
        if rule.id != "R-P0-102" && rule.id != "R-P0-103" {
            check(Copy.inference(forRuleID: rule.id) == nil, "规格未给出推断的规则不编造：\(rule.id)")
        }
    }
}

func testCopyBannedWords() {
    var texts = [Copy.historyUnavailable, Copy.lastCollectedPrefix, Copy.notCollected, Copy.pausedHint,
                 Copy.noAlerts, Copy.noData, Copy.cannotConfirmPrefix, Copy.keyEvidenceLabel,
                 Copy.inferenceLabel, Copy.basisLabel, Copy.suggestionLabel, Copy.detailsLabel,
                 Copy.windowTitle, Copy.statusTab, Copy.configTab, Copy.openMainWindow]
    for source in CollectorSource.allCases { texts.append(Copy.sourceTitle(source)) }
    for rule in RuleTable.all {
        if let suggestion = Copy.suggestion(forRuleID: rule.id) { texts.append(suggestion) }
        if let inference = Copy.inference(forRuleID: rule.id) { texts.append(inference.text); texts.append(inference.basis) }
    }
    for text in texts {
        for word in RuleTable.bannedWords {
            check(!text.contains(word), "文案不含禁词「\(word)」：\(text)")
        }
    }
}

func testErrorReasonAndSourceTitles() {
    checkEquals(Copy.errorReason(.unavailable(reason: "networksetup 不可用")), "networksetup 不可用", "错误原因取 reason 原文")
    checkEquals(Copy.errorReason(.parseFailed(reason: "第 3 行格式未知")), "第 3 行格式未知", "解析错误取 reason 原文")
    checkEquals(Copy.sourceTitle(.proxy), "代理配置", "proxy 标题")
    checkEquals(Copy.sourceTitle(.dns), "DNS 设置", "dns 标题")
    checkEquals(Copy.sourceTitle(.processes), "进程与监听端口", "processes 标题")
}

func testStatusCards() {
    let t = Date(timeIntervalSince1970: 1_000_000)
    func alert(_ ruleID: String, _ key: String, affects: Bool, evidence: [Evidence]) -> Alert {
        Alert(ruleID: ruleID, ruleVersion: 1, level: .attention, title: ruleID, subjectKey: key,
              evidence: evidence, createdAt: t, affectsOverallStatus: affects)
    }
    let dns = alert("R-P0-107", "dns:global", affects: false,
                    evidence: (1...7).map { Evidence(label: "e\($0)", value: "v\($0)") })
    let listening = alert("R-P0-103", "proxy:global:listening", affects: true,
                          evidence: [Evidence(label: "代理端口", value: "7892")])
    let cards = StatusPresentation.cards(from: [dns, listening])
    checkEquals(cards.map(\.alert.id), [listening.id, dns.id], "影响总体状态的告警在前（设计 §5.5）")
    checkEquals(cards[1].evidence.map(\.label), ["e1", "e2", "e3", "e4", "e5"], "单告警证据封顶 5 条且保持声明顺序")
    checkEquals(cards[1].suggestion, Copy.suggestion(forRuleID: "R-P0-107"), "卡片带上对应规则的建议")
    check(cards[1].inference == nil, "R-P0-107 没有推断")
    checkEquals(cards[0].inference, Copy.inference(forRuleID: "R-P0-103"), "卡片带上对应规则的推断")
    let sameTier = StatusPresentation.cards(from: [dns, alert("R-P0-107", "dns:wifi", affects: false, evidence: [])])
    checkEquals(sameTier.map(\.alert.subjectKey), ["dns:global", "dns:wifi"], "同 tier 保持传入顺序")
    checkEquals(StatusPresentation.cards(from: []).count, 0, "无告警时无卡片")
}

func testRelativeTime() {
    let now = Date(timeIntervalSince1970: 100_000)
    func text(_ seconds: TimeInterval) -> String { Copy.relativeTime(from: now.addingTimeInterval(-seconds), to: now) }
    checkEquals(text(0), "0 秒前", "0 秒")
    checkEquals(text(59), "59 秒前", "59 秒")
    checkEquals(text(60), "1 分钟前", "60 秒进位")
    checkEquals(text(3599), "59 分钟前", "59 分钟")
    checkEquals(text(3600), "1 小时前", "3600 秒进位")
    checkEquals(text(5400), "1 小时前", "不足 2 小时取整")
    checkEquals(Copy.relativeTime(from: now.addingTimeInterval(30), to: now), "0 秒前", "时钟回拨不出现负数")
}

func runStatusPresentationTests() {
    testSuggestionsAndInferences()
    testCopyBannedWords()
    testErrorReasonAndSourceTitles()
    testStatusCards()
    testRelativeTime()
}
