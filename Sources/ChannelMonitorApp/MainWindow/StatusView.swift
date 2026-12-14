import ChannelMonitorCore
import SwiftUI

extension MonitorIndicator {
    var tint: Color {
        switch self {
        case .normal: return Color(nsColor: .systemGreen)
        case .attention: return .orange
        case .paused: return .indigo
        case .dataInsufficient, .notMonitoring: return .secondary
        }
    }
}

struct StatusView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    banner
                    if let error = model.startupError {
                        problem(error)
                    }
                    if let result = model.lastResult {
                        if let error = result.persistenceError { problem(Copy.historyUnavailable + "：" + error) }
                        ForEach(CollectorSource.allCases, id: \.self) { source in
                            if let error = result.errors[source.rawValue] {
                                problem(Copy.collectionErrorLine(source: source, error: error))
                            }
                        }
                        if let snapshot = model.latestSnapshot { overview(snapshot) }
                        let cards = StatusPresentation.cards(from: result.alerts)
                        if !cards.isEmpty {
                            ForEach(cards) { card in AlertCard(card: card) }
                        }
                        recentEvent
                    } else if model.isMonitoring {
                        ProgressView(Copy.collecting).frame(maxWidth: .infinity).padding()
                    }
                }
                .padding(20)
            }
            Divider()
            Text(Copy.disclaimer)
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    private var banner: some View {
        let tint = model.indicator.tint
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: model.indicator.symbolName)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 60, height: 60)
                    .background(tint.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.indicator.label).font(.system(size: 25, weight: .bold))
                    LastCollectionLabel(capturedAt: model.lastResult?.capturedAt, paused: false)
                }
                Spacer()
                if model.isMonitoring {
                    Button { model.togglePause() } label: {
                        Label(model.isPaused ? Copy.resume : Copy.pause,
                              systemImage: model.isPaused ? "play.fill" : "pause.fill")
                    }
                    .disabled(model.maintaining)
                } else {
                    Button(Copy.settingsTab) { model.tab = .settings }
                }
            }
            if let result = model.lastResult {
                if result.persistenceError != nil || !result.errors.isEmpty {
                    Button(Copy.partial) { model.tab = .settings }.buttonStyle(.link)
                } else if result.alerts.contains(where: \.affectsOverallStatus) {
                    Text(Copy.review)
                } else if result.openEvents.contains(where: { $0.action != nil }) {
                    Button(Copy.markedActive) { model.tab = .timeline }.buttonStyle(.link)
                } else if result.alerts.isEmpty {
                    Text(Copy.noAlerts)
                }
            } else if !model.isMonitoring && model.startupError == nil {
                Text(Copy.stopped)
            }
        }
        .padding(20)
        .background(LinearGradient(colors: [tint.opacity(0.12), tint.opacity(0.025)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint.opacity(0.22)))
    }

    private func overview(_ snapshot: NetworkSnapshot) -> some View {
        let enabled = snapshot.proxy.global.isAnyEnabled ||
            snapshot.proxy.services.contains { !$0.inheritsGlobal && $0.settings.isAnyEnabled }
        let route = snapshot.errors["routes"] == nil ? snapshot.defaultRoute?.interface : nil
        let proxy = snapshot.errors["proxy"] == nil ? (enabled ? Copy.on : Copy.off) : Copy.unknown
        return VStack(alignment: .leading, spacing: 14) {
            heading(Copy.snapshotTitle, link: Copy.configTab, tab: .configuration)
            HStack(spacing: 12) {
                metric(Copy.routeTitle, "arrow.triangle.branch", route ?? Copy.unknown)
                Divider()
                metric(Copy.proxyTitle, "arrow.left.arrow.right", proxy)
                Divider()
                metric(Copy.baselineTitle, "square.stack.3d.up", model.baseline == nil ? Copy.missing : Copy.established)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .monitorPanel()
    }

    private func metric(_ title: String, _ icon: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ title: String, link: String, tab: MainTab) -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Button { model.tab = tab } label: {
                HStack(spacing: 5) {
                    Text(link)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
            }
            .buttonStyle(.link)
        }
    }

    private var recentEvent: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(Copy.lastEventPrefix, link: Copy.moreEvents, tab: .timeline)
            if model.latestEventReadFailed {
                Text(Copy.readError)
            } else if let event = model.lastEvent {
                HStack {
                    Label(event.displayTitle, systemImage: "clock")
                    Spacer()
                    Text(event.lifecycle.rawValue)
                    Text(event.lastSeenAt, format: .dateTime.month().day().hour().minute())
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            } else {
                Label(Copy.timelineHint, systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
            }
        }.monitorPanel()
    }

    private func problem(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .monitorPanel()
    }
}

private struct AlertCard: View {
    let card: StatusCard

    var body: some View {
        let primary = card.alert.affectsOverallStatus
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: primary ? "exclamationmark.circle.fill" : "info.circle.fill")
                    .foregroundStyle(primary ? Color.orange : Color.blue)
                Text(card.alert.title).font(.headline)
                Spacer()
                Text(primary ? Copy.alertsTitle : Copy.auxiliary).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text(Copy.keyEvidenceLabel).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            evidenceGrid
            if let inference = card.inference {
                Text("\(Copy.inferenceLabel)：\(inference.text)（\(Copy.basisLabel)：\(inference.basis)）")
                    .foregroundStyle(.secondary)
            }
            if let suggestion = card.suggestion {
                Text(Copy.suggestionLabel + "：" + suggestion)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .monitorPanel()
    }

    private var evidenceGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(Array(card.evidence.enumerated()), id: \.offset) { _, item in
                GridRow {
                    Text(item.label).foregroundStyle(.secondary)
                    Text(item.value).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
