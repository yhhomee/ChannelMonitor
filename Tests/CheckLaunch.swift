// 仅观测指定进程的窗口尺寸及激活策略，不读取窗口标题或截屏。
// 启动后窗口可能很快被切到另一个桌面，按启动过程检查，不依赖某一帧。
import AppKit

let pid = pid_t(CommandLine.arguments[1])!
let expected: NSApplication.ActivationPolicy = CommandLine.arguments[2] == "YES" ? .regular : .accessory
let deadline = ProcessInfo.processInfo.systemUptime + 5
repeat {
    if let app = NSRunningApplication(processIdentifier: pid), app.isFinishedLaunching,
       app.activationPolicy == expected {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let main = windows.filter { item in
            guard item[kCGWindowOwnerPID as String] as? pid_t == pid,
                  item[kCGWindowLayer as String] as? Int == 0,
                  let frame = item[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (frame["Width"] ?? 0) >= 550 && (frame["Height"] ?? 0) >= 390
        }
        if main.count == 1 {
            print("启动时主窗口可见，Dock 显示", CommandLine.arguments[2])
            exit(0)
        }
    }
    Thread.sleep(forTimeInterval: 0.1)
} while ProcessInfo.processInfo.systemUptime < deadline
print("未检测到指定 Dock 模式下的可见主窗口")
exit(1)
