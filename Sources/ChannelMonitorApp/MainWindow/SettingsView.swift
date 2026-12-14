import AppKit
import ChannelMonitorCore
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @State private var more = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 14) {
                        AppMark(size: 84)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(Copy.welcome).font(.system(size: 26, weight: .bold))
                            Text(Copy.localOnly).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        feature(Copy.dataScope, symbol: "network") {
                            Text(Copy.scope)
                            Text(Copy.limits).foregroundStyle(.secondary)
                        }
                        Divider()
                        feature(Copy.localStorage, symbol: "lock.shield") {
                            Text(Copy.retentionIntro)
                            Text(model.databasePath).font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                            if more { Text(Copy.details).foregroundStyle(.secondary) }
                        }
                        Divider()
                        feature(Copy.controlTitle, symbol: "slider.horizontal.3") {
                            Text(Copy.controls)
                        }
                    }
                    .monitorPanel()
                    Text(Copy.disclaimer).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 660)
                .padding(.horizontal, 26).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                Button(more ? Copy.less : Copy.learnMore) { more.toggle() }.buttonStyle(.link)
                Spacer()
                Button(Copy.begin) { model.beginMonitoring() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .frame(maxWidth: 660)
            .padding(.horizontal, 26).padding(.vertical, 16)
        }
        .background(LinearGradient(colors: [Color.blue.opacity(0.10), Color.clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func feature<Content: View>(_ title: String, symbol: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.blue)
                .frame(width: 36, height: 36)
                .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                content()
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var confirmingDelete = false
    @State private var showingFiles = false
    @State private var shorterPolicy: RetentionPolicy?
    @Environment(\.windowVisible) private var visible
    @State private var cacheSize: Int64?

    var body: some View {
        Form {
            Section {
                LabeledContent(Copy.appearance) {
                    Picker(Copy.appearance, selection: Binding(get: { model.appearance }, set: model.setAppearance)) {
                        ForEach(AppAppearance.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .textSelection(.disabled)
                }
                Toggle(Copy.showInDock, isOn: Binding(get: { model.showInDock }, set: model.setShowInDock))
                    .toggleStyle(.switch)
                    .disabled(model.maintaining)
                    .help("隐藏 Dock 图标后，仍可从菜单栏打开主窗口。")
                if model.dockChangeFailed {
                    Text("无法切换 Dock 图标，请重新尝试。").foregroundStyle(.orange)
                }
            }
            Section(Copy.controlTitle) {
                Toggle(Copy.monitor, isOn: Binding(get: { model.monitoringEnabled }, set: model.setMonitoring))
                    .toggleStyle(.switch)
                    .disabled(model.maintaining)
                Text(Copy.monitorHelp).font(.callout).foregroundStyle(.secondary)
                if let error = model.startupError {
                    Text(error)
                    if model.monitoringEnabled {
                        Button(Copy.retryStart) { model.setMonitoring(true) }
                            .disabled(model.maintaining)
                    }
                }
            }
            history
            Section(Copy.diagnostics) {
                if model.isMonitoring {
                    Label(model.indicator.label, systemImage: model.indicator.symbolName)
                        .foregroundStyle(model.indicator.tint)
                    ForEach(model.diagnostics, id: \.source) { diagnostic in
                        DiagnosticRow(item: diagnostic)
                    }
                } else {
                    Text(Copy.stopped).foregroundStyle(.secondary)
                }
            }
            Section(Copy.privacy) {
                Text(Copy.localOnly)
                Text(Copy.details)
                Text(Copy.limits)
                Text(Copy.disclaimer).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task(id: visible && model.isMonitoring) {
            // 静止时 Pipeline 没有新回调，单独刷新诊断，不启动采集或写入快照。
            while visible && model.isMonitoring && !Task.isCancelled {
                model.refreshDiagnostics()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private var history: some View {
        Section(Copy.history) {
            Picker(Copy.retention, selection: Binding(get: { model.retention }, set: select)) {
                ForEach(RetentionPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .alert(Copy.shorten, isPresented: Binding(
                get: { shorterPolicy != nil }, set: { if !$0 { shorterPolicy = nil } }
            ), presenting: shorterPolicy) { policy in
                Button(Copy.apply, role: .destructive) { Task { await model.maintain(.retain(policy)) } }
                Button(Copy.cancel, role: .cancel) {}
            } message: { policy in
                Text(policy.title + "。 " + Copy.shortenHelp + (policy == .none ? Copy.currentOnly : ""))
            }
            Text(model.retention == .none ? Copy.currentOnly : Copy.retentionHelp)
                .foregroundStyle(.secondary)
            storageDetails
            if model.historyDeleted {
                Label(Copy.deleted, systemImage: "checkmark.circle")
            }
            if let error = model.maintenanceError {
                Label(error, systemImage: "exclamationmark.triangle")
            }
        }
        .disabled(model.maintaining)
    }

    private var storageDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(Copy.location)
                Spacer()
                Text(Copy.cacheSize).foregroundStyle(.secondary)
                Text(cacheSize?.formatted(.byteCount(style: .file, spellsOutZero: false)) ?? Copy.unknown)
                    .monospacedDigit()
            }
            Text(verbatim: model.databasePath)
                .font(.callout.monospaced()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.databasePath)])
                } label: {
                    Label(Copy.showInFinder, systemImage: "folder")
                }
                .disabled(!FileManager.default.fileExists(atPath: model.databasePath))
                Button("数据管理…") { showingFiles = true }
                    .sheet(isPresented: $showingFiles) {
                        DataManagementView(model: model)
                    }
                Spacer()
                if model.maintaining {
                    ProgressView().controlSize(.small)
                }
                Button { confirmingDelete = true } label: {
                    Label(Copy.deleteHistory, systemImage: "trash")
                }
                .alert(Copy.deleteTitle, isPresented: $confirmingDelete) {
                    Button(Copy.deleteHistory, role: .destructive) { Task { await model.maintain(.delete) } }
                    Button(Copy.cancel, role: .cancel) {}
                } message: { Text(Copy.deleteHelp) }
            }
            .buttonStyle(.bordered)
            .textSelection(.disabled)
        }
        .task(id: model.timelineRevision) {
            let path = model.databasePath
            let size = await Task.detached(priority: .utility) { try? StorePaths.databaseSize(at: path) }.value
            if !Task.isCancelled { cacheSize = size }
        }
    }

    private func select(_ policy: RetentionPolicy) {
        if policy.days < model.retention.days {
            shorterPolicy = policy
        } else if policy != model.retention {
            Task { await model.maintain(.retain(policy)) }
        }
    }
}

private struct DiagnosticRow: View {
    let item: CollectorDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(Copy.sourceTitle(item.source), systemImage: symbol)
                .font(.headline)
                .foregroundStyle(item.consecutiveFailures > 0 ? Color.orange : Color.primary)
            LabeledContent(Copy.lastSuccess) {
                if let date = item.lastSuccessAt {
                    Text(date, format: .dateTime.month().day().hour().minute().second()).monospacedDigit()
                } else {
                    Text(Copy.noSuccess)
                }
            }
            LabeledContent(Copy.lastError, value: item.lastError.map(Copy.errorReason) ?? Copy.noError)
            if item.consecutiveFailures > 0 {
                LabeledContent(Copy.failures, value: String(item.consecutiveFailures))
            }
        }
    }

    private var symbol: String {
        if item.consecutiveFailures > 0 { return "exclamationmark.triangle" }
        return item.lastSuccessAt == nil ? "clock" : "checkmark.circle"
    }
}
