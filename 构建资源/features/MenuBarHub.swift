import AppKit
import WebKit

/// 菜单栏「快捷面板」：点一下顶部的菜单栏项，直接弹出日历 / 剪贴板 / 翻译，
/// 不用先打开流光拾账主窗口。模块前端通过 hubBridge 走 FeatureRouter 调原生动作。
final class MenuBarHub: NSObject, WKScriptMessageHandler, NSPopoverDelegate, WKUIDelegate {
    static let shared = MenuBarHub()

    private var popover: NSPopover?
    private var webView: WKWebView?
    /// 上次打开的页签：⌥F（无指定页）重开时回到上次的页签；显式菜单入口仍按指定页。
    private var currentTab: String {
        get {
            let t = UserDefaults.standard.string(forKey: "liuguang.hub.lastTab") ?? "calendar"
            return ["calendar", "clipboard", "translate"].contains(t) ? t : "calendar"
        }
        set {
            let t = ["calendar", "clipboard", "translate"].contains(newValue) ? newValue : "calendar"
            UserDefaults.standard.set(t, forKey: "liuguang.hub.lastTab")
        }
    }
    private var fallbackWindow: NSWindow?
    private var escMonitor: Any?
    /// 截图/选区进行中：popover 保持打开、Esc 不关面板。
    private var captureHold = false
    func setCaptureHold(_ on: Bool) { captureHold = on }
    var popoverWindowForCapture: NSWindow? {
        guard popover?.isShown == true else { return nil }
        return popover?.contentViewController?.view.window
    }
    private var savedPolicy: NSApplication.ActivationPolicy?
    private var globalEscMonitor: Any?
    /// 用户 2026-12-30 要求：三个页签统一用日历面板的尺寸（760×480），切换页签窗口不再变大小；
    /// 剪贴板/翻译在这个尺寸内适配（内容滚动），不再各自设置窗口大小。
    private static let panelSize = NSSize(width: 760, height: 480)
    private func size(for tab: String) -> NSSize { return MenuBarHub.panelSize }

    private override init() { super.init() }

    private func hubURL(tab: String) -> URL? {
        let lang = currentLanguage().hasPrefix("en") ? "en" : "zh"
        let candidates = [
            featureResourceDir("hub") + "/hub.html",
            kResDir + "/features/hub/hub.html",
            kSupport + "/构建资源/features/hub/hub.html"
        ]
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        var comps = URLComponents(url: URL(fileURLWithPath: path), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "tab", value: tab), URLQueryItem(name: "lang", value: lang)]
        return comps?.url
    }

    private func buildIfNeeded() -> Bool {
        if popover != nil { return true }
        guard let url = hubURL(tab: currentTab) else { return false }
        let config = WKWebViewConfiguration()
        let ucc = config.userContentController
        ucc.add(self, name: "hubBridge")
        let sz0 = size(for: currentTab)
        let wv = WKWebView(frame: NSRect(origin: .zero, size: sz0), configuration: config)
        wv.autoresizingMask = [.width, .height]
        // 快捷面板模块里的 window.confirm（清空剪贴板、删除日程）必须有原生确认框，
        // 否则 WKWebView 默认直接按取消处理，危险操作表现成「点了没反应」。
        wv.uiDelegate = self
        webView = wv
        let vc = NSViewController()
        vc.view = wv
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = vc
        pop.contentSize = sz0
        pop.delegate = self
        popover = pop
        // 允许加载 features/hub/ 下的页面访问同级的模块 js/css
        let readRoot = URL(fileURLWithPath: url.path).deletingLastPathComponent().deletingLastPathComponent()
        wv.loadFileURL(url, allowingReadAccessTo: readRoot)
        return true
    }

    private func normalizedTab(_ tab: String) -> String {
        return ["calendar", "clipboard", "translate"].contains(tab) ? tab : "calendar"
    }

    /// 面板已显示时切页：不关闭、不重载，保留各模块已输入的内容；只改尺寸并通知页面激活对应页签。
    private func switchTab(_ wanted: String) {
        currentTab = wanted
        // 尺寸固定为日历面板大小，切页只换内容，不改窗口尺寸/页面帧。
        NSApp.activate(ignoringOtherApps: true)
        webView?.evaluateJavaScript("window.__hubActivate && window.__hubActivate('\(wanted)'); true", completionHandler: nil)
    }

    /// 启动台要打开时先把快捷面板收起（G-04 互斥）。
    func closePanel() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.closePanel() }
            return
        }
        if let pop = popover, pop.isShown { pop.performClose(nil) }
        if let p = savedPolicy { savedPolicy = nil; _ = NSApp.setActivationPolicy(p) }
    }

    func show(tab: String, anchor: NSView?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.show(tab: tab, anchor: anchor) }
            return
        }
        // G-04：打开面板前先关启动台（立即收起，面板才能显示在屏幕最上层）。
        LauncherModule.shared.dismissImmediatelyForHub()
        let explicit = !(tab.isEmpty || tab == "last")
        let requested = explicit ? tab : currentTab
        let wanted = normalizedTab(requested)
        // G-06：已显示时，指向别的页→切页不关不重载；指向当前页→关；未指定→保持当前（不重载）。
        if let pop = popover, pop.isShown {
            if !explicit { return }
            if wanted == currentTab { pop.performClose(nil) } else { switchTab(wanted) }
            return
        }
        if !buildIfNeeded() {
            // SET-01：本地化、无内部路径、仅「好」；细节只写日志。
            NSLog("MenuBarHub: quick panel page missing (hub.html not found in resources)")
            let en = currentLanguage().hasPrefix("en")
            let a = NSAlert()
            a.messageText = en ? "Quick Panel resources are missing. Reinstall Liuguang Shizhang."
                               : "快捷面板资源缺失，请重新安装流光拾账"
            a.informativeText = ""
            a.addButton(withTitle: en ? "OK" : "好")
            a.runModal()
            return
        }
        currentTab = wanted
        if let url = hubURL(tab: wanted), let wv = webView {
            let readRoot = url.deletingLastPathComponent().deletingLastPathComponent()
            wv.loadFileURL(url, allowingReadAccessTo: readRoot)
        }
        guard let pop = popover else { return }
        var anchorView: NSView? = anchor
        if anchorView == nil || anchorView?.window == nil || anchorView?.window?.isVisible != true {
            anchorView = fallbackAnchorView()
        }
        guard let host = anchorView else { return }
        if pop.isShown { pop.performClose(nil) }
        // 2026-12-31（实录验证后改）：先降级 accessory 并激活（当前 Space 生效），再弹出 popover；
        // 否则（regular 后台 App）面板/窗口会被系统放到 App 起始桌面 Space。
        if savedPolicy == nil {
            let prev = NSApp.activationPolicy()
            if prev != .accessory { savedPolicy = prev; _ = NSApp.setActivationPolicy(.accessory) }
        }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        pop.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
        // 让弹出面板拿到键盘焦点：否则 Esc / 输入会落在别的窗口，用户以为界面卡住。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            if let win = self?.webView?.window {
                win.makeKey()
                win.makeFirstResponder(self?.webView)
            }
        }
        if escMonitor == nil {
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53, let self = self, !self.captureHold, self.popover?.isShown == true {
                    // G-05 / P1：Esc 先交给页面逐层消费（确认框 → 搜索清空/输入失焦），页面说没消费才关面板。
                    self.handleEscapeKey()
                    return nil
                }
                return event
            }
        }
        // 菜单栏弹出的面板不一定抢到键盘焦点；浮层显示期间在全系统层面监听 Esc 才能稳定关闭。
        if globalEscMonitor == nil {
            globalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    DispatchQueue.main.async {
                        guard let self = self, !self.captureHold, self.popover?.isShown == true else { return }
                        self.handleEscapeKey()
                    }
                }
            }
        }
    }

    /// Esc 逐层：先问页面 `window.__hubEscape()`（确认框/搜索/输入框等局部层）；返回 true 表示已消费，不关面板。
    /// 页面没有消费（或尚未加载）才 `performClose`。由本地/全局 Esc 监听调用；页面内 window keydown 用同一套逻辑。
    private func handleEscapeKey() {
        guard let pop = popover, pop.isShown else { return }
        guard let wv = webView else { pop.performClose(nil); return }
        wv.evaluateJavaScript("(window.__hubEscape && window.__hubEscape()) ? true : false") { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let handled = (result as? Bool) ?? ((result as? NSNumber)?.boolValue ?? false)
                if !handled { self.popover?.performClose(nil) }
            }
        }
    }

    private func fallbackAnchorView() -> NSView? {
        if let w = fallbackWindow {
            w.orderFrontRegardless()
            return w.contentView
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let f = screen.frame
        let w = NSWindow(contentRect: NSRect(x: f.midX - 1, y: f.maxY - 34, width: 2, height: 2),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .statusBar
        w.ignoresMouseEvents = true
        w.isMovable = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        w.contentView = v
        w.orderFrontRegardless()
        fallbackWindow = w
        return v
    }

    /// 点击菜单栏图标：正在显示时收起，否则打开。
    func toggle(tab: String, anchor: NSView?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.toggle(tab: tab, anchor: anchor) }
            return
        }
        if let pop = popover, pop.isShown {
            let explicit = !(tab.isEmpty || tab == "last")
            if !explicit { pop.performClose(nil); return }
            let wanted = normalizedTab(tab)
            if wanted == currentTab { pop.performClose(nil) } else { switchTab(wanted) }
            return
        }
        // 未显示：未指定（⌥F）→ 打开上次页签；指定 → 打开指定页。
        show(tab: tab, anchor: anchor)
    }

    // MARK: - 自检辅助（仅 LIUGUANG_SELFTEST / --selftest）

    var selfTestIsShown: Bool { popover?.isShown == true }
    var selfTestCurrentTab: String { currentTab }
    /// 仅自检：快捷面板内容尺寸与 WebView 帧尺寸（用于验证切换页签不变大小）。
    var selfTestPanelSize: [Double] {
        let sz = popover?.contentSize ?? .zero
        return [Double(sz.width), Double(sz.height)]
    }
    var selfTestWebFrameSize: [Double] {
        let f = webView?.frame.size ?? .zero
        return [Double(f.width), Double(f.height)]
    }
    func selfTestWebView() -> WKWebView? { webView }
    func selfTestShow(tab: String) { show(tab: tab, anchor: nil) }
    func selfTestToggle(tab: String) { toggle(tab: tab, anchor: nil) }
    func selfTestEscape() { handleEscapeKey() }
    func selfTestClose() { closePanel() }

    private func reply(id: Int, result: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: result, options: [])) ?? Data("{\"ok\":false}".utf8)
        let b64 = data.base64EncodedString()
        let js = "window.__hubReply && window.__hubReply(\(id), true, '\(b64)')"
        DispatchQueue.main.async { [weak self] in self?.webView?.evaluateJavaScript(js, completionHandler: nil) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // 输入焦点上报：面板里的搜索/翻译/日历输入框聚焦时，原生热键不再触发。
        if message.name == "hubBridge", let body = message.body as? [String: Any],
           (body["action"] as? String) == "setTextInputFocus" {
            HotkeyCenter.shared.setWebTextInputFocused((body["focused"] as? Bool) ?? false, source: "hub")
            return
        }
        guard message.name == "hubBridge",
              let body = message.body as? [String: Any],
              let idNum = (body["__rid"] ?? body["id"]) as? NSNumber,
              let action = body["action"] as? String else { return }
        var params = body
        params.removeValue(forKey: "__rid")
        params.removeValue(forKey: "action")
        let id = idNum.intValue
        if action == "hub.close" {
            DispatchQueue.main.async { [weak self] in
                self?.popover?.performClose(nil)
                self?.reply(id: id, result: ["ok": true])
            }
            return
        }
        if action == "hub.tab" {
            let tab = (params["tab"] as? String) ?? "calendar"
            let wanted = ["calendar", "clipboard", "translate"].contains(tab) ? tab : "calendar"
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.currentTab = wanted
                // 切页不改窗口尺寸（统一 760×480），只回复 ok。
                self.reply(id: id, result: ["ok": true])
            }
            return
        }
        let handled = FeatureRouter.shared.handleAction(action, params: params) { [weak self] result in
            self?.reply(id: id, result: result)
        }
        if !handled { reply(id: id, result: ["ok": false, "msg": "模块没有处理该动作：" + action]) }
    }

    func popoverDidClose(_ notification: Notification) {
        if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
        if let m = globalEscMonitor { NSEvent.removeMonitor(m); globalEscMonitor = nil }
        if let p = savedPolicy { savedPolicy = nil; _ = NSApp.setActivationPolicy(p) }
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "hub")
        webView?.evaluateJavaScript("window.__hubHide && window.__hubHide()", completionHandler: nil)
    }

    /// 截图/长截图/整屏/录屏会话期间禁止 transient 自动关闭：AppKit 在点击 popover 外部（如截图遮罩）时
    /// 会先询问此方法；hold 返回 false 保持面板显示，正常状态返回 true 保持点外部自动收起。
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        return !CaptureHold.active
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let en = currentLanguage().hasPrefix("en")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        // 危险操作的确认（清空剪贴板 / 删除日程）：默认按钮永远是「取消」，
        // 回车不执行不可恢复的操作；要执行必须明确点第二个按钮。
        alert.addButton(withTitle: en ? "Cancel" : "取消")
        alert.addButton(withTitle: en ? "OK" : "确定")
        completionHandler(alert.runModal() == .alertSecondButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let en = currentLanguage().hasPrefix("en")
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: en ? "OK" : "好")
        alert.runModal()
        completionHandler()
    }
}
