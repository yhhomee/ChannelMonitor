import AppKit
import ChannelMonitorCore
import SwiftUI

struct MenuBarContent: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Text("状态：\(model.indicator.label)")
        if let error = model.startupError {
            Text(error).foregroundStyle(.secondary)
        }
        if model.isMonitoring, model.lastResult != nil {
            Text("注意告警：\(model.alertCount) 条")
            if model.latestEventReadFailed {
                Text(Copy.readError)
            } else if let event = model.lastEvent {
                Text(Copy.lastEventPrefix + "：\(event.displayTitle)（\(Copy.relativeTime(from: event.lastSeenAt, to: Date()))）")
            } else {
                Text(Copy.emptyTimeline)
            }
        }
        Divider()
        Button(Copy.openMainWindow) { model.showMainWindow() }
        if model.consented {
            Button(model.isPaused ? Copy.resume : Copy.pause) { model.togglePause() }
                .disabled(!model.isMonitoring || model.maintaining)
            Button(Copy.settingsMenu) { model.showMainWindow(settings: true) }
                .keyboardShortcut(",", modifiers: .command)
        }
        Divider()
        Button("退出") {
            model.shutdown()
            NSApp.terminate(nil)
        }
    }
}
