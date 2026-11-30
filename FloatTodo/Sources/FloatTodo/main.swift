import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 入口
// 不用 @main / SwiftUI App 生命周期：这里要一个纯 accessory 的 AppKit app，
// 由 NSStatusItem 常驻菜单栏，面板想显示才显示。

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.run()

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 挂在窗口 contentView 上的鼠标进出监听。用 .activeAlways，
/// 这样面板失去 key 状态（切到别的 app）时依然能收到悬停事件。
/// 不直接判定进/出，交给 AppDelegate 统一算「鼠标是否还落在本 App 任意窗口内」。
final class HoverTracker: NSResponder {
    var onChange: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { onChange?() }
    override func mouseExited(with event: NSEvent) { onChange?() }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = TodoStore()
    private var statusItem: NSStatusItem!
    private var panel: FloatingPanel!
    private var toggleObserver: NSObjectProtocol?
    private var hoverTracker: HoverTracker?
    private var hoverTimer: Timer?
    private var lastHoverState = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupPanel()

        toggleObserver = NotificationCenter.default.addObserver(
            forName: .floatTodoTogglePanel,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.togglePanel() }

        HotKeyManager.shared.setEnabled(store.data.settings.hotKeyEnabled)
        if store.data.settings.panelVisible { showPanel() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.data.settings.panelVisible = panel?.isVisible ?? true
        store.saveNow()
    }

    // MARK: - 菜单栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "FloatTodo")
        button.image?.size = NSSize(width: 16, height: 16)
        button.image?.isTemplate = true
        button.toolTip = "FloatTodo — 左键显示/隐藏，右键菜单，⌃⌥T 全局唤出"
        button.target = self
        button.action = #selector(statusClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp {
            presentStatusMenu(with: event, for: sender)
        } else {
            togglePanel()
        }
    }

    private func presentStatusMenu(with event: NSEvent, for view: NSView) {
        let menu = NSMenu()

        let toggle = NSMenuItem(
            title: panel.isVisible ? "隐藏面板" : "显示面板",
            action: #selector(togglePanelAction),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())

        let top = NSMenuItem(title: "始终置顶", action: #selector(toggleAlwaysOnTop), keyEquivalent: "")
        top.target = self
        top.state = store.data.settings.alwaysOnTop ? .on : .off
        menu.addItem(top)

        let hotKey = NSMenuItem(title: "全局快捷键 ⌃⌥T", action: #selector(toggleHotKey), keyEquivalent: "")
        hotKey.target = self
        hotKey.state = store.data.settings.hotKeyEnabled ? .on : .off
        menu.addItem(hotKey)

        let glass = NSMenuItem(title: "空闲时半透明", action: #selector(toggleIdleTranslucent), keyEquivalent: "")
        glass.target = self
        glass.state = store.data.settings.idleTranslucent ? .on : .off
        glass.toolTip = "鼠标不在面板上时半透明，可以看到后面的屏幕内容；悬停时恢复不透明"
        menu.addItem(glass)
        menu.addItem(.separator())

        let reveal = NSMenuItem(title: "在 Finder 中显示数据文件", action: #selector(revealDataFile), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)

        let backup = NSMenuItem(title: "导出备份…", action: #selector(exportBackup), keyEquivalent: "")
        backup.target = self
        menu.addItem(backup)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 FloatTodo", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func togglePanelAction() { togglePanel() }

    @objc private func toggleAlwaysOnTop() {
        store.data.settings.alwaysOnTop.toggle()
        applyPanelLevel()
    }

    @objc private func toggleHotKey() {
        store.data.settings.hotKeyEnabled.toggle()
        HotKeyManager.shared.setEnabled(store.data.settings.hotKeyEnabled)
    }

    @objc private func toggleIdleTranslucent() {
        store.data.settings.idleTranslucent.toggle()
        store.saveNow()
    }

    @objc private func revealDataFile() {
        let url = TodoStore.dataFileURL()
        store.saveNow()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func exportBackup() {
        store.saveNow()
        let save = NSSavePanel()
        save.title = "导出 FloatTodo 数据"
        save.nameFieldStringValue = "FloatTodo-backup.json"
        save.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard save.runModal() == .OK, let url = save.url else { return }
        store.writeBackup(to: url)
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    // MARK: - 悬浮面板

    private func setupPanel() {
        let p = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 356, height: 548),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.title = "FloatTodo"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false               // 阴影交给 SwiftUI 画，避免直角窗口阴影
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false       // 切到别的 app 时继续保持悬浮
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.minSize = NSSize(width: 300, height: 340)
        p.maxSize = NSSize(width: 640, height: 1200)
        applyPanelLevel(to: p)

        let hadSavedFrame = UserDefaults.standard.string(forKey: "NSWindow Frame FloatTodoPanel") != nil
        p.setFrameAutosaveName("FloatTodoPanel")
        if !hadSavedFrame { p.center() }

        let root = RootView(
            store: store,
            onHide: { [weak self] in self?.hidePanel() },
            onTopChanged: { [weak self] value in
                guard let self else { return }
                self.store.data.settings.alwaysOnTop = value
                self.applyPanelLevel()
            },
            onHotKeyChanged: { [weak self] value in
                guard let self else { return }
                self.store.data.settings.hotKeyEnabled = value
                HotKeyManager.shared.setEnabled(value)
            },
            onRevealData: { [weak self] in self?.revealDataFile() },
            onExport: { [weak self] in self?.exportBackup() },
            onQuit: { [weak self] in self?.quitApp() }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.wantsLayer = true
        hosting.layer?.isOpaque = false
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = hosting
        panel = p

        // tracking area 挂在 contentView 上（它是所有子视图的祖先），
        // 比 SwiftUI 的 .onHover 在透明/非激活窗口里更可靠。
        let tracker = HoverTracker()
        tracker.onChange = { [weak self] in self?.refreshHoverState() }
        hoverTracker = tracker
        hosting.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: tracker,
            userInfo: nil
        ))
    }

    private func applyPanelLevel(to p: FloatingPanel? = nil) {
        let level: NSWindow.Level = store.data.settings.alwaysOnTop ? .floating : .normal
        if let p {
            p.level = level
        } else {
            panel?.level = level
        }
    }

    private func showPanel() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // 面板出现时鼠标可能已经停在窗口位置上，tracking area 不会补发 entered，手动同步一次
        refreshHoverState()
        startHoverTimer()
        // 唤出后自动聚焦输入框，直接打字就能记；稍等视图完成 appear
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            NotificationCenter.default.post(name: .floatTodoFocusInput, object: nil)
        }
    }

    // MARK: - 悬停状态（含弹层）

    /// 弹层（已完成 / 回收站 / 「…」/ 日期选择）是独立窗口，鼠标移进去时
    /// 主面板会收到 mouseExited。所以判定标准是「鼠标是否落在本 App 任意可见窗口内」，
    /// 而不是「是否只在主面板内」。
    private func mouseInsideAnyAppWindow() -> Bool {
        let point = NSEvent.mouseLocation
        return NSApp.windows.contains { $0.isVisible && $0.frame.contains(point) }
    }

    private func refreshHoverState() {
        guard panel?.isVisible == true else { return }
        let inside = mouseInsideAnyAppWindow()
        guard inside != lastHoverState else { return }
        lastHoverState = inside
        NotificationCenter.default.post(
            name: inside ? .floatTodoMouseEntered : .floatTodoMouseExited,
            object: nil
        )
    }

    /// 鼠标在弹层里移动不会产生主面板的 tracking 事件，用低频定时器兜底；
    /// 加到 .common 让菜单跟踪期间也能刷新。只在面板可见时运行。
    private func startHoverTimer() {
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.refreshHoverState()
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func stopHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        lastHoverState = false
    }

    private func hidePanel() {
        panel.orderOut(nil)
        stopHoverTimer()
        NotificationCenter.default.post(name: .floatTodoMouseExited, object: nil)
    }

    private func togglePanel() {
        if panel.isVisible { hidePanel() } else { showPanel() }
    }
}
