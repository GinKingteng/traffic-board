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
    private var globalEscMonitor: Any?
    /// 每个页签用自己的紧凑尺寸：日历对齐浮引的 760×480，剪贴板/翻译略高一点放列表。
    private func size(for tab: String) -> NSSize {
        switch tab {
        case "clipboard": return NSSize(width: 760, height: 520)
        case "translate": return NSSize(width: 760, height: 480)
        default: return NSSize(width: 760, height: 480)
        }
    }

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

    func show(tab: String, anchor: NSView?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.show(tab: tab, anchor: anchor) }
            return
        }
        let requested = (tab.isEmpty || tab == "last") ? currentTab : tab
        let wanted = ["calendar", "clipboard", "translate"].contains(requested) ? requested : "calendar"
        if !buildIfNeeded() {
            let a = NSAlert(); a.messageText = "找不到快捷面板页面"; a.informativeText = "请重新安装应用，features/hub/hub.html 缺失。"; a.runModal()
            return
        }
        currentTab = wanted
        let sz = size(for: wanted)
        if let wv = webView { wv.frame = NSRect(origin: .zero, size: sz) }
        popover?.contentSize = sz
        if let url = hubURL(tab: wanted), let wv = webView {
            let readRoot = url.deletingLastPathComponent().deletingLastPathComponent()
            wv.loadFileURL(url, allowingReadAccessTo: readRoot)
        }
        guard let pop = popover else { return }
        NSApp.activate(ignoringOtherApps: true)
        // 菜单栏里的图标可能都被用户隐藏了；这时在屏幕顶部放一个 2×2 透明锚点，让快捷面板照样能弹出。
        var anchorView: NSView? = anchor
        if anchorView == nil || anchorView?.window == nil || anchorView?.window?.isVisible != true {
            anchorView = fallbackAnchorView()
        }
        guard let host = anchorView else { return }
        if pop.isShown { pop.performClose(nil) }
        pop.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
        // 让弹出面板拿到键盘焦点：否则 Esc / 输入会落在别的窗口，用户以为界面卡住。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            if let win = self?.webView?.window {
                win.makeKey()
                win.makeFirstResponder(self?.webView)
            }
        }
        if escMonitor == nil {
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53, let self = self, self.popover?.isShown == true {
                    self.popover?.performClose(nil)
                    return nil
                }
                return event
            }
        }
        // 菜单栏弹出的面板不一定抢到键盘焦点；浮层显示期间在全系统层面监听 Esc 才能稳定关闭。
        if globalEscMonitor == nil {
            globalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    DispatchQueue.main.async { if self?.popover?.isShown == true { self?.popover?.performClose(nil) } }
                }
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
            pop.performClose(nil)
            return
        }
        show(tab: tab, anchor: anchor)
    }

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
                let sz = self.size(for: wanted)
                self.popover?.contentSize = sz
                self.webView?.frame = NSRect(origin: .zero, size: sz)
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
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "hub")
        webView?.evaluateJavaScript("window.__hubHide && window.__hubHide()", completionHandler: nil)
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
