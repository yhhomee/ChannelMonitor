import ChannelMonitorCore
import SwiftUI

extension MainTab {
    var title: String {
        switch self {
        case .status: return Copy.statusTab
        case .configuration: return Copy.configTab
        case .timeline: return Copy.timelineTab
        case .settings: return Copy.settingsTab
        }
    }
    var symbol: String {
        switch self {
        case .status: return "waveform.path.ecg"
        case .configuration: return "network"
        case .timeline: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var presentation: WindowPresentation

    var body: some View {
        if model.consented {
            let sidebar = !model.topNavigation
            let layout = sidebar ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                navigation(sidebar: sidebar)
                if sidebar { Divider() }
                VStack(spacing: 0) {
                    if sidebar {
                        HStack {
                            Text(model.tab.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                            Spacer()
                        }
                        .padding(.horizontal, 22)
                        .frame(height: 46)
                    }
                    switch model.tab {
                    case .status: StatusView(model: model)
                    case .configuration: NetworkConfigView(model: model, collapsed: $presentation.collapsed)
                    case .timeline: EventTimelineView(model: model, kind: $presentation.kind, filter: $presentation.filter)
                    case .settings: SettingsView(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .textSelection(.enabled)
                .environment(\.windowVisible, presentation.visible)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        } else {
            OnboardingView(model: model)
                .padding(.top, 24)
                .textSelection(.enabled)
        }
    }

    private func navigation(sidebar: Bool) -> some View {
        let layout = sidebar ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                             : AnyLayout(HStackLayout(spacing: 2))
        return layout {
            navigationHeader(sidebar: sidebar)
            ForEach(Array(MainTab.allCases.enumerated()), id: \.element) { index, tab in
                let selected = model.tab == tab
                Button {
                    model.tab = tab
                } label: {
                    HStack(spacing: 8) {
                        if sidebar { Image(systemName: tab.symbol).frame(width: 19) }
                        Text(tab.title).lineLimit(1)
                    }
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .padding(.horizontal, sidebar ? 12 : 1)
                    .frame(maxWidth: .infinity, minHeight: sidebar ? 36 : 30, alignment: sidebar ? .leading : .center)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .background(selected ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, sidebar ? 10 : 0)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            if sidebar {
                Spacer()
                Divider().padding(.horizontal, 12)
                Label(Copy.localStorage, systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .padding(.trailing, sidebar ? 0 : 8)
        .frame(width: sidebar ? MainWindowController.sidebarWidth : nil)
        .background(.thinMaterial)
    }

    private func navigationHeader(sidebar: Bool) -> some View {
        let title = sidebar ? Copy.useTopNavigation : Copy.useSidebar
        return HStack(spacing: 5) {
            Button(action: model.toggleNavigation) {
                RoundedRectangle(cornerRadius: 2.5)
                    .strokeBorder(lineWidth: 1.4)
                    .frame(width: 15, height: 12)
                    .overlay(alignment: .leading) {
                        Rectangle().frame(width: 1.3, height: 10).padding(.leading, 5)
                    }
                    .frame(width: 28, height: 28)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .help(title)
            AppMark(size: 25)
            if !sidebar {
                Text(Copy.windowTitle).font(.system(size: 13, weight: .semibold))
            }
        }
        .fixedSize()
        .padding(.leading, 88) // 让出原生关闭、最小化和缩放按钮
        .padding(.trailing, sidebar ? 0 : 10)
        .frame(height: 46)
    }
}

struct AppMark: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().interpolation(.high).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension View {
    func monitorPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return self.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.09)))
    }
}

private struct WindowVisibleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var windowVisible: Bool {
        get { self[WindowVisibleKey.self] }
        set { self[WindowVisibleKey.self] = newValue }
    }
}

struct LastCollectionLabel: View {
    let capturedAt: Date?
    let paused: Bool
    @Environment(\.windowVisible) private var visible
    @State private var now = Date()

    // 按显示值的下一次变化对齐，避免在整分钟、整小时之间重复刷新。
    static func nextUpdate(from date: Date, at now: Date) -> TimeInterval {
        let age = now.timeIntervalSince(date)
        guard age >= 0 else { return 1 }
        let step: TimeInterval = age < 60 ? 5 : (age < 3600 ? 60 : 3600)
        return step - age.truncatingRemainder(dividingBy: step)
    }

    var body: some View {
        let value = capturedAt.map {
            Copy.lastCollectedPrefix + " " + Copy.relativeTime(from: $0, to: now)
        } ?? Copy.notCollected
        Text((paused ? Copy.pausedHint + "，" : "") + value)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .task(id: visible ? capturedAt : nil) {
                guard visible, let capturedAt else { return }
                while !Task.isCancelled {
                    now = Date()
                    do { try await Task.sleep(for: .seconds(Self.nextUpdate(from: capturedAt, at: now))) }
                    catch { return }
                }
            }
    }
}
