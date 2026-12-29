import AppKit

/// 流光拾账的独立「启动台」入口应用：同时提供程序坞图标与菜单栏「启动台」文字入口。
/// 它没有普通窗口，只负责把点击/快捷键请求转成主应用的启动台浮层打开请求。
final class LauncherEntryDelegate: NSObject, NSApplicationDelegate {
    private let mainBundleID = "com.trafficboard.app"
    private let openNote = Notification.Name("com.trafficboard.launcher.open")
    private let prefShowMenuBarKey = "liuguang.launcher.showMenuBarIcon"
    private var statusItem: NSStatusItem?
    private var prefsTimer: Timer?
    private var lastShowMenuBar = true

    private var mainAppURL: URL {
        var url = Bundle.main.bundleURL
        for _ in 0..<4 { url = url.deletingLastPathComponent() }
        if FileManager.default.fileExists(atPath: url.path) { return url }
        return URL(fileURLWithPath: "/Applications/流光拾账.app")
    }

    private func mainRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: mainBundleID).isEmpty
    }

    private func postOpenRequest() {
        DistributedNotificationCenter.default().postNotificationName(
            openNote, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private func launchMain(openLauncher: Bool) {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: mainAppURL, configuration: cfg) { [weak self] app, _ in
            guard openLauncher, app != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self?.postOpenRequest() }
        }
    }

    // MARK: - 菜单栏「启动台」文字入口

    private func prefShowMenuBar() -> Bool {
        guard let d = UserDefaults(suiteName: "com.trafficboard.app") else { return true }
        if d.object(forKey: prefShowMenuBarKey) == nil { return true }
        return d.bool(forKey: prefShowMenuBarKey)
    }

    private func createStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            let img = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "启动台")
            img?.isTemplate = true
            btn.image = img
            btn.imagePosition = .imageOnly
            btn.setAccessibilityLabel("启动台")
            btn.toolTip = "启动台：点击打开/收起，右键更多"
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            _ = btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func removeStatusItem() {
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
    }

    private func refreshStatusItem() {
        let show = prefShowMenuBar()
        if show != lastShowMenuBar || (show && statusItem == nil) || (!show && statusItem != nil) {
            lastShowMenuBar = show
            if show { createStatusItem() } else { removeStatusItem() }
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let ev = NSApp.currentEvent
        let right = ev?.type == .rightMouseUp || (ev?.modifierFlags.contains(.control) ?? false)
        if right {
            let menu = NSMenu()
            let open = NSMenuItem(title: "打开启动台", action: #selector(openLauncherFromMenu), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
            let dash = NSMenuItem(title: "打开流光拾账主窗口", action: #selector(openDashboardFromMenu), keyEquivalent: "")
            dash.target = self
            menu.addItem(dash)
            menu.addItem(.separator())
            let hide = NSMenuItem(title: "隐藏菜单栏图标", action: #selector(hideMenuBarIcon), keyEquivalent: "")
            hide.target = self
            menu.addItem(hide)
            if let item = statusItem {
                item.menu = menu
                item.button?.performClick(nil)
                item.menu = nil
            }
        } else {
            if mainRunning() { postOpenRequest() } else { launchMain(openLauncher: true) }
        }
    }

    @objc private func openLauncherFromMenu() {
        if mainRunning() { postOpenRequest() } else { launchMain(openLauncher: true) }
    }

    @objc private func openDashboardFromMenu() {
        launchMain(openLauncher: false)
    }

    @objc private func hideMenuBarIcon() {
        UserDefaults(suiteName: "com.trafficboard.app")?.set(false, forKey: prefShowMenuBarKey)
        removeStatusItem()
    }

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !mainRunning() { launchMain(openLauncher: true) }
        lastShowMenuBar = prefShowMenuBar()
        if lastShowMenuBar { createStatusItem() }
        prefsTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            self?.refreshStatusItem()
        }
        if let t = prefsTimer { RunLoop.main.add(t, forMode: .common) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if mainRunning() { postOpenRequest() } else { launchMain(openLauncher: true) }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let open = NSMenuItem(title: "打开启动台", action: #selector(openLauncherFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let dash = NSMenuItem(title: "打开流光拾账主窗口", action: #selector(openDashboardFromMenu), keyEquivalent: "")
        dash.target = self
        menu.addItem(dash)
        return menu
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

let entryApp = NSApplication.shared
let entryDelegate = LauncherEntryDelegate()
entryApp.delegate = entryDelegate
entryApp.setActivationPolicy(.regular)
entryApp.run()
