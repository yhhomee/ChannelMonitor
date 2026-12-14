import ChannelMonitorCore
import Foundation

@main
struct ChannelMonitorCLI {
    static let usage = """
    用法：
      channelmon snapshot [--pretty]                  输出 JSON 快照
      channelmon evaluate [--db <path>]               评估并保存结果
      channelmon watch [--db <path>] [--interval <s>] 持续监测（默认 5 秒，Ctrl-C 停止）
      channelmon wipe [--db <path>] [--yes]           清空历史，保留网络基线
    --db 和 --interval 支持用等号传值。清理默认库需输入 yes，非交互时须指定 --yes。
    -h, --help  显示帮助
    """

    static func usageError(_ message: String) -> Never {
        var err = StderrStream()
        print(message, usage, separator: "\n", to: &err)
        exit(64)
    }

    static func main() {
        var args = CommandLine.arguments.dropFirst()
        guard let command = args.popFirst() else { usageError("缺少子命令") }
        let help = ["-h", "--help"]
        if help.contains(command), args.isEmpty { print(usage); return }
        let allowed = [
            "snapshot": ["--pretty"], "evaluate": ["--db"],
            "watch": ["--db", "--interval"], "wipe": ["--db", "--yes"]
        ]
        guard let options = allowed[command] else { usageError("未知子命令") }
        var seen = Set<String>()
        var database: String?
        var interval = 5.0
        var showHelp = false
        while let arg = args.popFirst() {
            if help.contains(arg) { showHelp = true; continue }
            let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, options.contains(String(first)) else { usageError("未知参数") }
            let key = String(first)
            guard seen.insert(key).inserted else { usageError("重复参数：\(key)") }
            if key == "--yes" || key == "--pretty" {
                guard parts.count == 1 else { usageError("\(key) 不接受值") }
                continue
            }
            guard let value = parts.count == 2 ? String(parts[1]) : args.popFirst(),
                  !value.hasPrefix("-"), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { usageError("\(key) 缺少有效值") }
            if key == "--db" {
                database = value
            } else {
                guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
                    usageError("--interval 必须是有限正数")
                }
                interval = seconds
            }
        }
        if showHelp { print(usage); return }
        #if CLI_TEST
        let defaultPath = FileManager.default.currentDirectoryPath + "/default.sqlite"
        #else
        let defaultPath = StorePaths.defaultDatabasePath()
        #endif
        let path = database ?? defaultPath
        switch command {
        case "snapshot": runSnapshot(pretty: seen.contains("--pretty"))
        case "evaluate": runEvaluate(dbPath: path)
        case "watch": runWatch(dbPath: path, interval: interval)
        case "wipe":
            if !seen.contains("--yes"), isDefaultDatabase(path, defaultPath) {
                guard isatty(STDIN_FILENO) == 1 else { usageError("非交互清理默认库需要 --yes") }
                var err = StderrStream()
                print("将永久清空历史（保留基线）：\(path)\n输入 yes 确认：", terminator: "", to: &err)
                guard readLine() == "yes" else { fail("已取消") }
            }
            runWipe(dbPath: path)
        default: usageError("未知子命令")
        }
    }

    // 即使显式传入默认路径的相对路径、符号链接或硬链接，也不能跳过确认。
    static func isDefaultDatabase(_ path: String, _ defaultPath: String) -> Bool {
        if URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL ==
            URL(fileURLWithPath: defaultPath).resolvingSymlinksInPath().standardizedFileURL { return true }
        var a = stat(), b = stat()
        return stat(path, &a) == 0 && stat(defaultPath, &b) == 0 &&
            a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    // MARK: - snapshot

    static func runSnapshot(pretty: Bool) {
        let snapshot = SnapshotAssembler.capture()
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(snapshot)
            print(String(data: data, encoding: .utf8)!)
        } catch {
            fail("编码快照失败：\(error)")
        }
    }

    // MARK: - evaluate

    static func runEvaluate(dbPath: String) {
        do {
            let store = try SQLiteEventStore(path: dbPath)
            // 一次性评估无会话兜底数据：核心失败立即“数据不足”（§10），不依赖 3 周期计数
            let snapshot = SnapshotAssembler.capture()
            let result = try Pipeline.run(store: store, snapshot: snapshot, coreFailureStreak: snapshot.hasCoreErrors ? 3 : 0)
            printJSON(result)
        } catch {
            fail("evaluate 失败：\(error)")
        }
    }

    // MARK: - watch

    static func runWatch(dbPath: String, interval: Double) {
        // --interval 为兜底节奏的统一缩放：5 = 规格默认节奏（§3）；1 → 0.2 倍（调试）
        guard let session = try? MonitorSession(path: dbPath, cadenceScale: max(0.2, interval / 5)) else {
            fail("watch 启动失败：无法打开数据库 \(dbPath)")
        }

        session.start { result in
            let time = Self.formatter.string(from: result.capturedAt)
            let alerts = result.alerts.map(\.ruleID).joined(separator: ",")
            let baseline = result.baselineEstablished ? "（基线已建立）" : ""
            let persistence = result.persistenceError == nil ? "" : " 历史无法保存"
            print("[\(time)] 状态=\(result.overallState) 告警=\(result.alertCount)\(alerts.isEmpty ? "" : " [\(alerts)]") 事件=\(result.openEventCount)\(baseline)\(persistence)")
        }

        // Ctrl-C 停止
        watchShouldStop = false
        signal(SIGINT) { _ in
            watchShouldStop = true
        }

        while !watchShouldStop {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.2))
        }
        session.stop()
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: - wipe

    static func runWipe(dbPath: String) {
        do {
            let store = try SQLiteEventStore(path: dbPath)
            try store.deleteAll()
            print("已删除全部本地历史：\(dbPath)")
        } catch {
            fail("wipe 失败：\(error)")
        }
    }

    // MARK: - 工具

    static func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            print(String(data: try encoder.encode(value), encoding: .utf8)!)
        } catch {
            fail("编码输出失败：\(error)")
        }
    }

    static func fail(_ message: String) -> Never {
        var err = StderrStream()
        print(message, to: &err)
        exit(1)
    }
}

/// watch 的 Ctrl-C 标志（@main 文件内全局，供 signal handler 使用）
private var watchShouldStop = false

private struct StderrStream: TextOutputStream, Sendable {
    mutating func write(_ string: String) {
        if let data = string.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}