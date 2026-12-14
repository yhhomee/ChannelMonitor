import ChannelMonitorCore
import Combine
import SwiftUI

struct EventTimelineView: View {
    @ObservedObject var model: AppModel
    @Binding var kind: ContentKind?
    @Binding var filter: EventFilter
    @State private var events: [EventItem]?
    @State private var readError: String?
    @State private var actionError: String?
    @State private var retry = 0
    @State private var saving = false
    @Environment(\.windowVisible) private var visible
    @StateObject private var clock = EventClock()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker(Copy.kindFilter, selection: $kind) {
                    Text(Copy.allKinds).tag(ContentKind?.none)
                    ForEach(ContentKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Picker(Copy.statusFilter, selection: $filter) {
                    ForEach(EventFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if kind != nil || filter != .all {
                    Button { kind = nil; filter = .all } label: {
                        Label(Copy.resetFilters, systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(Copy.resetFilters)
                }
                Spacer()
                Button { actionError = nil; retry += 1 } label: {
                    Label(Copy.retry, systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .help(Copy.retry)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            if let message = model.startupError ?? readError {
                ContentUnavailableView(Copy.readError, systemImage: "exclamationmark.triangle",
                                       description: Text(message))
            } else if let events {
                if let message = actionError ?? model.lastResult?.persistenceError.map({ Copy.historyUnavailable + "：" + $0 }) {
                    Label(message, systemImage: "exclamationmark.triangle").padding(10)
                }
                if !model.isMonitoring {
                    Text(Copy.stopped).foregroundStyle(.secondary).padding(8)
                }
                timeline(events)
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
        .task(id: [model.timelineRevision, retry]) {
            do {
                let items = try await model.timeline()
                guard !Task.isCancelled else { return }
                events = items
                readError = nil
            } catch {
                guard !Task.isCancelled else { return }
                readError = String(describing: error)
            }
        }
    }

    @ViewBuilder
    private func timeline(_ events: [EventItem]) -> some View {
        let rows = EventTimeline.rows(events, kind: kind, filter: filter)
        if events.isEmpty {
            ContentUnavailableView(Copy.emptyTimeline, systemImage: "clock.arrow.circlepath",
                                   description: Text(Copy.timelineHint))
        } else if rows.isEmpty {
            ContentUnavailableView {
                Label(Copy.noMatches, systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button(Copy.resetFilters) { kind = nil; filter = .all }
            }
        } else {
            let ticking = visible && model.isMonitoring && !model.isPaused && rows.contains { $0.isOpen }
            List(rows) { event in
                EventRow(event: event, clock: clock, pausedAt: model.isMonitoring ? model.pausedAt : event.lastSeenAt,
                         canMark: model.isMonitoring && !model.maintaining && !saving && model.lastResult?.persistenceError == nil) { action in
                    saving = true
                    actionError = nil
                    Task {
                        defer { saving = false }
                        do {
                            try await model.markEvent(event.id, action: action)
                        } catch {
                            actionError = Copy.actionError + "：" + String(describing: error)
                            retry += 1
                        }
                    }
                }
            }
            .task(id: ticking) {
                guard ticking else { return }
                while !Task.isCancelled {
                    clock.tick.send(Date())
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 8)
        }
    }
}

private struct EventRow: View {
    let event: EventItem
    let clock: EventClock
    let pausedAt: Date?
    let canMark: Bool
    let mark: (EventAction) -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let before = event.previousFacts, !before.isEmpty {
                    facts(Copy.beforeChange, before)
                }
                facts(Copy.latestFacts, event.facts)
                if event.isOpen && event.action == nil {
                    Divider()
                    Text(Copy.actionHint).font(.callout).foregroundStyle(.secondary)
                    HStack {
                        ForEach(EventAction.allCases, id: \.self) { action in
                            Button(action.rawValue) { expanded = false; mark(action) }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canMark)
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: event.isOpen ? "circle.fill" : "circle")
                        .font(.system(size: 8))
                        .foregroundStyle(event.isOpen && event.action == nil ? Color.blue : .secondary)
                    Text(event.displayTitle).font(.headline)
                    Spacer()
                    if let action = event.action {
                        Label(action.label, systemImage: action == .ignore ? "bell.slash" : "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    Label(event.lifecycle.rawValue, systemImage: event.isOpen ? "clock" : "checkmark.circle")
                        .foregroundStyle(event.isOpen && event.action == nil ? Color.accentColor : .secondary)
                }
                EventDateLayout {
                    dates
                    EventDuration(start: event.startedAt, end: event.endedAt ?? pausedAt, clock: clock)
                }
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.vertical, 9)
        }
    }

    private var dates: some View {
        HStack {
            Text(event.kind.title)
            Text(event.startedAt, format: .dateTime.month().day().hour().minute().second())
                .accessibilityLabel(Copy.started + " " + event.startedAt.formatted())
            if let end = event.endedAt {
                Image(systemName: "arrow.right")
                Text(end, format: .dateTime.month().day().hour().minute().second())
                    .accessibilityLabel(Copy.ended + " " + end.formatted())
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func facts(_ title: String, _ values: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(values.keys.sorted(), id: \.self) { key in
                Text(key + "：" + (values[key] ?? ""))
            }
        }
    }
}

// 一个列表只发出一个节拍。直接更新可选择的原生标签，不让秒数触发 SwiftUI 行布局。
private final class EventClock: ObservableObject {
    let tick = PassthroughSubject<Date, Never>()
}

private struct EventDuration: NSViewRepresentable {
    let start: Date
    let end: Date?
    let clock: EventClock

    final class Coordinator {
        var subscription: AnyCancellable?
        var minimumWidth: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextField {
        // 预留三位小时，跨过 10 和 100 小时也无需改变行布局。
        let sample = Duration.seconds(999 * 3600).formatted(.time(pattern: .hourMinuteSecond))
        let label = NSTextField(labelWithString: Copy.duration + " " + sample)
        label.isSelectable = true
        label.alignment = .right
        let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        label.textColor = .secondaryLabelColor
        context.coordinator.minimumWidth = ceil(label.intrinsicContentSize.width)
        return label
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        return CGSize(width: max(context.coordinator.minimumWidth, size.width), height: size.height)
    }

    func updateNSView(_ label: NSTextField, context: Context) {
        let update: (Date) -> Void = { [weak label, start] date in
            guard let label else { return }
            let elapsed = Duration.seconds(max(0, date.timeIntervalSince(start)))
            let value = Copy.duration + " " + elapsed.formatted(.time(pattern: .hourMinuteSecond))
            if label.stringValue != value { label.stringValue = value }
        }
        update(end ?? Date())
        context.coordinator.subscription = nil
        if end == nil {
            context.coordinator.subscription = clock.tick.sink { [weak label] date in
                guard let label, !label.visibleRect.isEmpty, label.currentEditor() == nil else { return }
                update(date)
            }
        }
    }
}

// 同一对日期和时长视图随可用宽度换行，避免创建两套动态标签。
private struct EventDateLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let dates = subviews[0].sizeThatFits(.unspecified)
        let duration = subviews[1].sizeThatFits(.unspecified)
        let ideal = dates.width + 8 + duration.width
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        return CGSize(width: width, height: width >= ideal ? max(dates.height, duration.height)
                                                           : dates.height + 4 + duration.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let dates = subviews[0].sizeThatFits(.unspecified)
        let duration = subviews[1].sizeThatFits(.unspecified)
        let fits = bounds.width >= dates.width + 8 + duration.width
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
        let origin = CGPoint(x: fits ? bounds.maxX - duration.width : bounds.minX,
                             y: fits ? bounds.minY : bounds.minY + dates.height + 4)
        subviews[1].place(at: origin, proposal: .unspecified)
    }
}
