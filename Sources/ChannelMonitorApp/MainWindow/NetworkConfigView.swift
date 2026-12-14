import ChannelMonitorCore
import SwiftUI

// 设计 §5.5，M2-2 Task 4：主窗口“网络配置”页（规格 §8.2）。
// - 数据源是 AppModel 上的快照 / 基线 / 采集诊断；分组、排序与文案全部由 Core 的
//   `NetworkConfigPresentation` 产出，视图层不自拼任何文案。
// - 分层表达（设计 §9.4）：当前值（事实）用主文本色；基线对比与不确定项用次要色，
//   且始终“图标 + 文字”；不出现红色。

struct NetworkConfigView: View {
    @ObservedObject var model: AppModel
    @Binding var collapsed: Set<String>

    var body: some View {
        let groups = NetworkConfigPresentation.groups(
            snapshot: model.latestSnapshot,
            baseline: model.baseline,
            diagnostics: model.diagnostics
        )
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let error = model.startupError {
                    Text(error)
                }
                HStack {
                    LastCollectionLabel(capturedAt: model.latestSnapshot?.capturedAt, paused: model.isPaused)
                    Spacer()
                    Button(collapsed.isEmpty ? Copy.collapseAll : Copy.expandAll) {
                        collapsed = collapsed.isEmpty ? Set(groups.map(\.id)) : []
                    }.buttonStyle(.link)
                }
                if let error = model.lastResult?.persistenceError {
                    Label(Copy.historyUnavailable + "：" + error, systemImage: "exclamationmark.triangle")
                }
                ForEach(groups) { group in
                    ConfigGroupCard(group: group, collapsed: $collapsed)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }
}

/// 一个分组：标题 → 采集失败说明 → 各行；无行时显示 `Copy.noData`。
private struct ConfigGroupCard: View {
    let group: ConfigGroup

    @Binding var collapsed: Set<String>
    private var icon: String {
        switch group.id {
        case "interfaces": return "network"
        case "routes": return "arrow.triangle.branch"
        case "proxy": return "arrow.left.arrow.right"
        case "pac": return "doc.text"
        case "dns": return "globe"
        default: return "cable.connector"
        }
    }

    var body: some View {
        let closed = collapsed.contains(group.id)
        VStack(alignment: .leading, spacing: 12) {
            Button {
                if closed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon).foregroundStyle(.blue).frame(width: 20)
                    Text(group.title).font(.headline)
                    Text(String(group.rows.count)).font(.caption.monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.secondary.opacity(0.1), in: Capsule())
                    Spacer()
                    Image(systemName: closed ? "chevron.right" : "chevron.down")
                        .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textSelection(.disabled)
            .accessibilityValue(closed ? Copy.collapsed : Copy.expanded)
            if let note = group.note {
                Label(note, systemImage: "questionmark.circle").foregroundStyle(.secondary)
            }
            if !closed {
                if group.rows.isEmpty { Text(Copy.noData).foregroundStyle(.secondary) }
                ForEach(group.rows) { row in
                    Divider()
                    ConfigRowView(row: row)
                }
            }
        }.monitorPanel()
    }
}

/// 一行：标题 + 右对齐当前值 → 基线对比 → 不确定项 → 可展开的详细字段。
private struct ConfigRowView: View {
    let row: ConfigRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.title).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(row.value).monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let comparison = row.baselineComparison {
                Label {
                    Text(comparison)
                } icon: {
                    Image(systemName: Self.comparisonSymbol(comparison))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if let uncertainty = row.uncertainty {
                Label {
                    Text(Copy.cannotConfirmPrefix + uncertainty)
                } icon: {
                    Image(systemName: "questionmark.circle")
                }
                .foregroundStyle(.secondary)
            }

            if !row.details.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(row.details.enumerated()), id: \.offset) { _, detail in
                            Text(detail.label + "：" + detail.value)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 2)
                } label: {
                    Text(Copy.detailsLabel)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// 一致 → 对勾；相对基线有变化 → 循环箭头；尚未建立基线 → 时钟。
    private static func comparisonSymbol(_ comparison: String) -> String {
        if comparison == BaselineText.same { return "checkmark.circle" }
        if comparison == BaselineText.none { return "clock" }
        return "arrow.triangle.2.circlepath"
    }
}
