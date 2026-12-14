import AppKit
import ChannelMonitorCore
import SwiftUI

// 设计 §5.2/§5.5，M2-2 Task 3：AppKit 托管的主窗口（规格 §8.2）。
// 启动、Dock 再次打开和菜单栏入口共用同一个主窗口。
// - 关闭时丢弃窗口和视图树，保留会话内的筛选、折叠和窗口位置。
// - 关闭窗口不触碰监测会话：会话生命周期只由 AppModel.shutdown 管理。

@MainActor
final class WindowPresentation: ObservableObject {
    @Published var visible = false
    @Published var kind: ContentKind?
    @Published var filter = EventFilter.all
    @Published var collapsed: Set<String> = ["interfaces", "listeners"]
}

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let presentation = WindowPresentation()
    private var lastFrame: NSRect?
    private weak var hostingView: NSView?
    private static let frameAutosaveName = "ChannelMonitorMainWindow"
    static let sidebarWidth: CGFloat = 168
    private static let minimumContent = NSSize(width: 560, height: 400)

    private var window: NSWindow?
    private var previousCompactWidth: CGFloat?

    func show(model: AppModel) {
        if window == nil {
            window = makeWindow(model: model)
            applyAppearance(model.appearance)
            updateMinimumSize(topNavigation: model.topNavigation)
        }
        // makeKeyAndOrderFront 不会把最小化的窗口还原，需先 deminiaturize。
        if let window, window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateVisibility()
    }

    private func updateVisibility() {
        guard let window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        if presentation.visible != visible { presentation.visible = visible }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { presentation.visible = false }
    func windowDidDeminiaturize(_ notification: Notification) { updateVisibility() }

    func windowWillClose(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        window.delegate = nil
        presentation.visible = false
        lastFrame = window.frame
        hostingView?.removeFromSuperview()
        self.window = nil
    }

    func resetPresentation() {
        window?.setFrameAutosaveName("")
        NSWindow.removeFrame(usingName: Self.frameAutosaveName)
        previousCompactWidth = nil
        lastFrame = nil
        presentation.kind = nil
        presentation.filter = .all
        presentation.collapsed = ["interfaces", "listeners"]
        applyAppearance(.system)
        updateMinimumSize(topNavigation: false)
        window?.setContentSize(NSSize(width: 920, height: 640))
        window?.center()
    }

    func applyAppearance(_ mode: AppAppearance) {
        switch mode {
        case .system: window?.appearance = nil
        case .light: window?.appearance = NSAppearance(named: .aqua)
        case .dark: window?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // 保留正文的最小宽度。仅当侧栏需要额外空间时加宽，切回顶部导航时还原。
    func updateMinimumSize(topNavigation: Bool) {
        guard let window else { return }
        var size = window.contentRect(forFrameRect: window.frame).size
        let sidebarMinimum = Self.minimumContent.width + Self.sidebarWidth + 1
        var minimum = Self.minimumContent
        if !topNavigation { minimum.width = sidebarMinimum }
        window.contentMinSize = minimum
        if topNavigation {
            defer { previousCompactWidth = nil }
            guard let width = previousCompactWidth, size.width == sidebarMinimum else { return }
            size.width = width
        } else {
            guard size.width < sidebarMinimum else { return }
            previousCompactWidth = size.width
            size.width = sidebarMinimum
        }
        window.setContentSize(size)
    }

    private func makeWindow(model: AppModel) -> NSWindow {
        let window = MonitorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: MainWindowView(model: model, presentation: presentation))
        self.hostingView = hostingView
        window.delegate = self
        // 保留 AppKit 的内容容器，让窗口维护最小尺寸，避免 SwiftUI 切换布局时重设它。
        hostingView.sizingOptions = []
        hostingView.safeAreaRegions = []
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        if let container = window.contentView {
            hostingView.frame = container.bounds
            hostingView.autoresizingMask = [.width, .height]
            container.addSubview(hostingView)
        }
        window.title = Copy.windowTitle
        window.contentMinSize = Self.minimumContent
        // 生命周期由 ARC 管理，windowWillClose 中清除控制器持有的引用。
        window.isReleasedWhenClosed = false
        // 上次关闭时保存过位置就沿用（居中会盖掉用户自己摆的位置）；没有保存过才居中。
        guard model.consented else {
            window.center()
            return window
        }
        let hadSavedFrame = window.setFrameUsingName(Self.frameAutosaveName, force: false)
        window.setFrameAutosaveName(Self.frameAutosaveName)
        if let lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(lastFrame) }) {
            window.setFrame(lastFrame, display: false)
        } else if !hadSavedFrame {
            window.center()
        }
        return window
    }
}

// 菜单栏应用没有常规的“编辑”菜单。把 ⌘C 交给本窗口的当前文本选区。
private final class MonitorWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c",
           firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: self) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
