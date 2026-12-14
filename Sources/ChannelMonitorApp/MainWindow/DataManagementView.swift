import AppKit
import ChannelMonitorCore
import SwiftUI

struct DataManagementView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [StorePaths.FileEntry] = []
    @State private var revision = 0
    @State private var confirmingReset = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("数据管理").font(.title2.bold())
                Spacer()
                if !entries.isEmpty, let total = try? StorePaths.totalSize(entries) {
                    Text("合计 " + size(total)).monospacedDigit()
                }
                Button { revision += 1 } label: {
                    Label("刷新文件大小", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .help("刷新文件大小")
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(entries) { entry in
                        fileRow(entry)
                        Divider()
                    }
                    Text("大小按文件长度统计。SQLite 辅助文件可能随时生成或移除，系统写入偏好文件可能稍有延迟。")
                        .font(.callout).foregroundStyle(.secondary)
                    if let error = model.maintenanceError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                .padding(18)
                .textSelection(.enabled)
            }
            Divider()
            HStack {
                Button("恢复出厂设置…", role: .destructive) { confirmingReset = true }
                    .alert("恢复出厂设置？", isPresented: $confirmingReset) {
                        Button("停止监测并清除数据", role: .destructive) {
                            Task {
                                await model.factoryReset()
                                if model.consented { revision += 1 }
                            }
                        }
                        Button(Copy.cancel, role: .cancel) {}
                    } message: {
                        Text("将永久删除以下数据库中的全部历史、告警、快照和网络基线，重置应用偏好并返回首次引导。此操作无法撤销，不会卸载应用。\n\n" + model.databasePath)
                    }
                Spacer()
                if model.maintaining { ProgressView().controlSize(.small) }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .frame(width: 510, height: 440)
        .disabled(model.maintaining)
        .interactiveDismissDisabled(model.maintaining)
        .task(id: revision) {
            let path = model.databasePath
            let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
            let files = await Task.detached(priority: .utility) {
                StorePaths.inventory(at: path, preferencesDomain: domain)
            }.value
            if !Task.isCancelled { entries = files }
        }
    }

    private func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false))
    }

    private func fileRow(_ entry: StorePaths.FileEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.title).font(.headline)
                Spacer()
                switch entry.status {
                case .present(let bytes):
                    Text(size(bytes)).monospacedDigit().help("\(bytes) 字节")
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                    } label: {
                        Label(Copy.showInFinder, systemImage: "folder").labelStyle(.iconOnly)
                    }.help(Copy.showInFinder).textSelection(.disabled)
                case .missing: Text("未生成").foregroundStyle(.secondary)
                case .unreadable: Text("无法读取").foregroundStyle(.orange)
                }
            }
            Text(verbatim: entry.path).font(.callout.monospaced()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
