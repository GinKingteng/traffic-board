import Foundation
import AppKit
import WebKit
import Carbon
import QuartzCore
import CoreImage

/// 流光拾账 · 启动台模块
/// - 枚举 /Applications、~/Applications、/System/Applications 下的 .app，返回真实图标
/// - 打开 / 优雅退出 / 访达显示 / 移到废纸篓（仅第三方、仅可卸载位置、禁止系统应用与运行中应用）
/// - 分组、组内顺序、应用顺序、最近使用持久化在 featureDataDir("launcher")/launcher.json
/// - 独立无边框毛玻璃浮层（launcher-overlay.html + JS/CSS），使用独立 launcherBridge 消息处理器
/// 只处理 launcher.* 前缀动作；不修改共享文件与系统设置（开机自启只写本应用自己的 LaunchAgent）。
final class LauncherModule: NSObject, FeatureModule, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {

    static let shared = LauncherModule()
    let id = "launcher"

    // MARK: - 数据类型

    private struct LauncherState: Codable {
        struct Group: Codable {
            var id: String
            var name: String
            var apps: [String]

            init(id: String, name: String, apps: [String]) {
                self.id = id
                self.name = name
                self.apps = apps
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
                name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
                apps = (try? c.decodeIfPresent([String].self, forKey: .apps)) ?? []
            }
        }

        var version: Int = 1
        var sortMode: String = "name"
        var groups: [Group] = []
        var order: [String] = []
        var recent: [String: Double] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            sortMode = (try? c.decodeIfPresent(String.self, forKey: .sortMode)) ?? "name"
            groups = (try? c.decodeIfPresent([Group].self, forKey: .groups)) ?? []
            order = (try? c.decodeIfPresent([String].self, forKey: .order)) ?? []
            recent = (try? c.decodeIfPresent([String: Double].self, forKey: .recent)) ?? [:]
        }
    }

    /// 启动台浮层：nonactivating NSPanel（方案 A，2026-12-31）。
    /// - 面板可成为 key 接收键盘事件，但不会激活本 App、不抢菜单栏、不切 Space；
    /// - Esc 由窗口取消操作与本地事件监听兜底。
    private final class OverlayWindow: NSPanel {
        var onEscape: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        override func cancelOperation(_ sender: Any?) { onEscape?() }
        override func mouseDown(with event: NSEvent) {
            lgDebugLog("OverlayWindow.mouseDown key=\(isKeyWindow) active=\(NSApp.isActive)")
            super.mouseDown(with: event)
        }
    }

    /// 承载浮层网页的 WKWebView：接受首次点击。
    /// NSView.acceptsFirstMouse 默认返回 false，非 key / 非激活状态下第一次 mousedown 会被 AppKit
    /// 吞掉用于激活窗口，体感就是「要双击才能打开/关闭应用」；返回 true 让首击直接送达网页。
    private final class FirstMouseWebView: WKWebView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { lgDebugLog("FirstMouseWebView.acceptsFirstMouse"); return true }
        override func mouseDown(with event: NSEvent) { lgDebugLog("FirstMouseWebView.mouseDown"); super.mouseDown(with: event) }
        override func mouseUp(with event: NSEvent) { lgDebugLog("FirstMouseWebView.mouseUp"); super.mouseUp(with: event) }
    }

    // MARK: - 常量与状态

    private let prefShowDockKey = "liuguang.launcher.showDockIcon"
    private let prefShowMenuBarKey = "liuguang.launcher.showMenuBarIcon"
    private let loginLabel = "com.liuliangkanban.app"
    private var loginPlist: String { NSHomeDirectory() + "/Library/LaunchAgents/" + loginLabel + ".plist" }
    private var stateFile: String { featureDataDir("launcher") + "/launcher.json" }

    private let stateLock = NSLock()
    private var stateLoaded = false
    private var state = LauncherState()
    private let workQueue = DispatchQueue(label: "liuliangkanban.launcher.work", qos: .userInitiated)

    // 图标缓存：key = path|mtime，值 = dataURL（仅主线程访问）
    private var iconCache: [String: String] = [:]

    // 浮层
    private var overlayWindow: OverlayWindow?
    private var overlayWebView: WKWebView?
    private var overlayReady = false
    // 背景色标：真实桌面壁纸模糊 + 参考拟合的色彩分级（CGImage 缓存在内存，壁纸/屏幕变化才重算）
    private var overlayBgView: NSView?
    private var overlayEffectView: NSVisualEffectView? // 回退毛玻璃；色标图就绪时隐藏，少一层全屏 behindWindow 合成
    private var overlayBgImage: CGImage?      // 最近一次成功生成的背景（只留一张，替换即释放旧图）
    private var overlayBgKey = ""
    private var overlayBgPendingKey = ""
    private var overlayBgGeneration = 0       // 每次调度/重建自增；只有最新代际的结果能落地（R1）
    private var overlayBgPollTimer: Timer?    // 壁纸变化轮询（NSWorkspace 没有公开的换壁纸通知，macOS 27 亦然）
    private var overlayBgLastSeenKey = ""     // 上一次轮询看到的壁纸 key
    private var shownAt: TimeInterval = 0
    // 透明度动画代际：快速开关时旧动画的 completion 不得把新打开的窗口收起
    private var overlayFadeGeneration = 0
    private var overlayFadingOut = false
    // 当前屏幕 visibleFrame 相对整屏 frame 的上下内缩量（菜单栏高度 / 程序坞高度），已注入网页的 CSS 变量
    private var overlayInsetTop: CGFloat = 0
    private var overlayInsetBottom: CGFloat = 0

    // 菜单栏图标
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var launcherOpenObserver: NSObjectProtocol?
    // 方案 A 退场观察者：别的 App 被激活 / 本 App 失活时立即让位
    private var workspaceActivateObserver: NSObjectProtocol?
    private var appResignActiveObserver: NSObjectProtocol?
    private var spaceChangeObserver: NSObjectProtocol?
    /// 启动台显示期间：全局鼠标按下监听（点在 Dock/菜单栏 — 它们层级高于启动台 — 时收起启动台让点击生效）
    private var outsideClickMonitor: Any?
    /// 方案 C：启动台横向手势分层（原生 NSEvent phase 闸门 + JS 单次 transform 收尾；JS 默认关闭，上报后生效）
    private var pagingScrollMonitor: Any?
    private var pagingState = LauncherPagingState()
    private var overlayPagingEnabled = false
    /// 截图/选区进行中：暂停自动收起（界面要保持原样被截进去）。
    private var captureHold = false
    func setCaptureHold(_ on: Bool) { captureHold = on }
    /// 截图模块用：当前是否显示着启动台浮层窗口（窗口号会被登记进 CaptureHold）。
    var overlayWindowForCapture: NSWindow? { overlayWindow }
    private var helperLaunched = false

    private var originalPolicy: NSApplication.ActivationPolicy?
    private var started = false

    override init() {
        super.init()
    }

    deinit {
        if let m = pagingScrollMonitor { NSEvent.removeMonitor(m) }
    }

    // MARK: - 本地化小工具

    private func lgText(_ zh: String, _ en: String) -> String {
        currentLanguage().hasPrefix("en") ? en : zh
    }

    private func fail(_ msg: String, extra: [String: Any] = [:]) -> [String: Any] {
        var d = extra
        d["ok"] = false
        d["msg"] = msg
        return d
    }

    // MARK: - 状态持久化

    private func sanitizeLocked() {
        if !["name", "recent", "custom"].contains(state.sortMode) { state.sortMode = "name" }
        state.version = 1

        var seenIds = Set<String>()
        var seenApps = Set<String>()
        var groups: [LauncherState.Group] = []
        for g in state.groups.prefix(80) {
            var gid = g.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if gid.isEmpty || seenIds.contains(gid) {
                repeat {
                    gid = "g_" + String(UUID().uuidString.prefix(8)).lowercased()
                } while seenIds.contains(gid)
            }
            seenIds.insert(gid)
            var name = g.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = "未命名分组" }
            if name.count > 40 { name = String(name.prefix(40)) }
            var apps: [String] = []
            for p in g.apps where !p.isEmpty {
                if seenApps.contains(p) { continue }
                seenApps.insert(p)
                apps.append(p)
            }
            groups.append(LauncherState.Group(id: gid, name: name, apps: apps))
        }
        state.groups = groups

        var seenOrder = Set<String>()
        var order: [String] = []
        for p in state.order where !p.isEmpty {
            // 分页占位可以重复出现（迁移来的布局靠多个 #s 保留 LaunchOS 的页断点）
            if p == "#s" { order.append(p); continue }
            if seenOrder.insert(p).inserted { order.append(p) }
        }
        state.order = order

        if state.recent.count > 500 {
            let top = state.recent.sorted { $0.value > $1.value }.prefix(300)
            var d: [String: Double] = [:]
            for (k, v) in top { d[k] = v }
            state.recent = d
        }
    }

    private func ensureStateLoadedLocked() {
        guard !stateLoaded else { return }
        stateLoaded = true
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: stateFile)),
              let decoded = try? JSONDecoder().decode(LauncherState.self, from: data) else {
            return
        }
        state = decoded
        sanitizeLocked()
    }

    private func persistLocked() -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return false }
        do {
            let dir = (stateFile as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: stateFile), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func snapshotState() -> LauncherState {
        stateLock.lock()
        defer { stateLock.unlock() }
        ensureStateLoadedLocked()
        return state
    }

    @discardableResult
    private func updateState(_ body: (inout LauncherState) -> Void) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        ensureStateLoadedLocked()
        body(&state)
        sanitizeLocked()
        return persistLocked()
    }

    private func stateDict(_ s: LauncherState) -> [String: Any] {
        return [
            "groups": groupsArray(s),
            "order": s.order,
            "sortMode": s.sortMode,
            "recent": s.recent
        ]
    }

    private func groupsArray(_ s: LauncherState) -> [[String: Any]] {
        return s.groups.map { ["id": $0.id, "name": $0.name, "apps": $0.apps] }
    }

    // MARK: - 偏好

    private func prefShowDock() -> Bool {
        if kPrefs.object(forKey: prefShowDockKey) == nil { return true }
        return kPrefs.bool(forKey: prefShowDockKey)
    }

    private func prefShowMenuBar() -> Bool {
        if kPrefs.object(forKey: prefShowMenuBarKey) == nil { return true }
        return kPrefs.bool(forKey: prefShowMenuBarKey)
    }

    private func loginItemEnabled() -> Bool {
        FileManager.default.fileExists(atPath: loginPlist)
    }

    private func prefsDict() -> [String: Any] {
        return [
            "showDockIcon": prefShowDock(),
            "showMenuBarIcon": prefShowMenuBar(),
            "openAtLogin": loginItemEnabled()
        ]
    }

    // MARK: - 动作分发

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        // 启动台浮层的底部冲突引导条（L-09 方案 A）复用工具箱热键桥：只放行这三个动作，
        // 不放宽 LauncherModule 自己的 launcher.* 范围，也不暴露 reset/pause/resume。
        let hotkeysBridge = action == "hotkeys.get" || action == "hotkeys.set" || action == "hotkeys.setLaunchOSChoice"
        guard action.hasPrefix("launcher.") || hotkeysBridge else { return false }
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                _ = self?.handle(action: action, params: params, reply: reply)
            }
            return true
        }
        if hotkeysBridge {
            return HotkeyModule().handle(action: action, params: params, reply: reply)
        }
        switch action {
        case "launcher.list":
            handleList(params: params, reply: reply)
        case "launcher.open":
            handleOpen(params: params, reply: reply)
        case "launcher.quit":
            handleQuit(params: params, reply: reply)
        case "launcher.reveal":
            handleReveal(params: params, reply: reply)
        case "launcher.addToDock":
            handleAddToDock(params: params, reply: reply)
        case "launcher.uninstall":
            handleUninstall(params: params, reply: reply)
        case "launcher.groups.get", "launcher.state.get":
            let snap = snapshotState()
            var resp = featureReply(["state": stateDict(snap), "groups": groupsArray(snap), "order": snap.order,
                                     "sortMode": snap.sortMode, "recent": snap.recent, "prefs": prefsDict()])
            resp["msg"] = ""
            reply(resp)
        case "launcher.groups.set", "launcher.state.set":
            handleGroupsSet(params: params, reply: reply)
        case "launcher.prefs.get":
            reply(featureReply(["prefs": prefsDict(), "msg": ""]))
        case "launcher.prefs.set":
            handlePrefsSet(params: params, reply: reply)
        case "launcher.overlay.open":
            reply(featureReply(["msg": lgText("已打开启动台", "Launcher opened")]))
            DispatchQueue.main.async { self.showOverlay() }
        case "launcher.overlay.close":
            reply(featureReply(["msg": ""]))
            DispatchQueue.main.async { self.hideOverlay() }
        case "launcher.overlay.toggle":
            reply(featureReply(["msg": ""]))
            DispatchQueue.main.async { self.toggleOverlay() }
        case "launcher.overlay.state":
            reply(featureReply(["visible": self.isOverlayVisible, "msg": ""]))
        default:
            reply(fail("未知动作：" + action))
        }
        return true
    }

    // MARK: - launcher.list

    private func handleList(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let snap = snapshotState()
        let wantIcons = (params["icons"] as? Bool) ?? true
        let requested = (params["sort"] as? String) ?? snap.sortMode
        let sort = ["name", "recent", "custom"].contains(requested) ? requested : snap.sortMode
        let running = runningSnapshot()
        let lang = currentLanguage().hasPrefix("en") ? "en" : "zh"
        workQueue.async { [weak self] in
            guard let self = self else { return }
            var apps = self.scanApplications()
            for i in apps.indices {
                let path = (apps[i]["path"] as? String) ?? ""
                let bid = (apps[i]["bundleId"] as? String) ?? ""
                var info: [String: Any]?
                if !bid.isEmpty, let r = running[bid] { info = r }
                else if let r = running[path] { info = r }
                if let r = info {
                    apps[i]["running"] = true
                    apps[i]["pid"] = r["pid"]
                    apps[i]["active"] = r["active"]
                    apps[i]["hidden"] = r["hidden"]
                } else {
                    apps[i]["running"] = false
                }
            }
            let sorted = self.sortApps(apps, sort: sort, order: snap.order, recent: snap.recent)
            let scanned = sorted.count
            // 图标生成 / 磁盘缓存读取放到后台队列：首次把图标画成 PNG 再 base64 很贵，不能在主线程做（会卡整窗）
            var out: [[String: Any]] = []
            out.reserveCapacity(sorted.count)
            for var a in sorted {
                let p = (a["path"] as? String) ?? ""
                let mt = (a["_mtime"] as? Double) ?? 0
                a.removeValue(forKey: "_mtime")
                if wantIcons, let ic = self.iconDataURL(forPath: p, mtime: mt) {
                    a["icon"] = ic
                }
                out.append(a)
            }
            DispatchQueue.main.async {
                var resp = featureReply([
                    "apps": out,
                    "count": out.count,
                    "scanned": scanned,
                    "sort": sort,
                    "state": self.stateDict(snap),
                    "groups": self.groupsArray(snap),
                    "order": snap.order,
                    "sortMode": snap.sortMode,
                    "recent": snap.recent,
                    "prefs": self.prefsDict(),
                    "lang": lang
                ])
                resp["msg"] = ""
                reply(resp)
            }
        }
    }

    /// 当前运行中的应用：同时以 bundleId 与路径作为键，方便命中（Safari 等可能在 Cryptex 路径运行）。
    private func runningSnapshot() -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for app in NSWorkspace.shared.runningApplications {
            let info: [String: Any] = [
                "pid": Int(app.processIdentifier),
                "active": app.isActive,
                "hidden": app.isHidden
            ]
            if let bid = app.bundleIdentifier, !bid.isEmpty { out[bid] = info }
            if let u = app.bundleURL {
                out[u.standardizedFileURL.path] = info
                out[u.resolvingSymlinksInPath().standardizedFileURL.path] = info
            }
        }
        return out
    }

    private func isSelfApp(bundleId: String, path: String) -> Bool {
        if let myBid = Bundle.main.bundleIdentifier, !myBid.isEmpty, bundleId == myBid { return true }
        let myPath = Bundle.main.bundleURL.standardizedFileURL.path
        return !myPath.isEmpty && myPath == path
    }

    /// 扫描三个应用目录；/System/Applications 下再下探一层（Utilities 等）。
    private func scanApplications() -> [[String: Any]] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let roots: [(String, String)] = [
            ("/Applications", "applications"),
            (home + "/Applications", "user"),
            ("/System/Applications", "system")
        ]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let homeAppsResolved = URL(fileURLWithPath: home + "/Applications").resolvingSymlinksInPath().standardizedFileURL.path
        let allowedUninstallParents: Set<String> = ["/Applications", homeAppsResolved]

        var out: [[String: Any]] = []
        var seenPaths = Set<String>()
        var seenBundleIds = Set<String>()

        for (root, source) in roots {
            var rootIsDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &rootIsDir), rootIsDir.boolValue else { continue }
            // 不能用 .skipsHiddenFiles：/Applications/Safari.app 是带 hidden 标志的符号链接，
            // 会被整条漏掉；后面逐个用 isAppLink / isHidden 规则筛选。
            guard let entries = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root),
                                                            includingPropertiesForKeys: Array(keys),
                                                            options: []) else { continue }
            var candidates: [URL] = []
            for u in entries {
                if u.pathExtension.lowercased() == "app" { candidates.append(u); continue }
                // 子目录再下探一层：既覆盖 /System/Applications/Utilities 这类系统文件夹，
                // 也覆盖 BorisFX/Sapphire 2024 Photoshop/*.app、CrossOver/Steam/*.app 这类容器目录。
                let rv = try? u.resourceValues(forKeys: keys)
                let uname = u.lastPathComponent.lowercased()
                if rv?.isDirectory == true, rv?.isSymbolicLink != true, rv?.isHidden != true,
                   !(uname.hasSuffix(".bundle") || uname.hasSuffix(".framework") || uname.hasSuffix(".plugin") || uname.hasSuffix(".appex")),
                   let subs = try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: Array(keys),
                                                          options: [.skipsHiddenFiles]) {
                    for s in subs {
                        if s.pathExtension.lowercased() == "app" { candidates.append(s); continue }
                        let sname = s.lastPathComponent.lowercased()
                        if sname.hasSuffix(".bundle") || sname.hasSuffix(".framework") || sname.hasSuffix(".plugin") || sname.hasSuffix(".appex") { continue }
                        let srv = try? s.resourceValues(forKeys: keys)
                        if srv?.isDirectory == true, srv?.isSymbolicLink != true, srv?.isHidden != true,
                           let ss = try? fm.contentsOfDirectory(at: s, includingPropertiesForKeys: Array(keys),
                                                                options: [.skipsHiddenFiles]) {
                            for t in ss where t.pathExtension.lowercased() == "app" { candidates.append(t) }
                        }
                    }
                }
            }
            candidates.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for u in candidates {
                let rawName = u.deletingPathExtension().lastPathComponent
                if rawName.hasPrefix(".") { continue }
                let path = u.standardizedFileURL.path
                if seenPaths.contains(path) { continue }
                let rv = try? u.resourceValues(forKeys: keys)
                // Safari 在 /Applications 下是指向系统 preboot 的符号链接：
                // 资源值会把它标成非目录/隐藏，但它是正常能打开的应用，照常收录。
                let isAppLink = u.pathExtension.lowercased() == "app" && (rv?.isSymbolicLink == true)
                if rv?.isHidden == true && !isAppLink { continue }
                if !isAppLink { guard rv?.isDirectory == true else { continue } }
                guard let bundle = Bundle(path: path), bundle.infoDictionary != nil else { continue }
                let info = bundle.infoDictionary ?? [:]
                let bid = ((info["CFBundleIdentifier"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let exec = (info["CFBundleExecutable"] as? String) ?? ""
                guard !exec.isEmpty else { continue }
                let execPath = path + "/Contents/MacOS/" + exec
                guard fm.isExecutableFile(atPath: execPath) else { continue }
                let pkgType = (info["CFBundlePackageType"] as? String) ?? ""
                // 系统「密码」是 XPC! 类型但仍是可打开的应用，照常收录；其它非 APPL 类型继续排除。
                let pkgUpper = pkgType.uppercased()
                if !pkgType.isEmpty && pkgUpper != "APPL" && pkgUpper != "XPC!" { continue }
                if !bid.isEmpty && seenBundleIds.contains(bid) { continue }

                let loc = bundle.localizedInfoDictionary ?? [:]
                var display = (loc["CFBundleDisplayName"] as? String)
                    ?? (loc["CFBundleName"] as? String)
                    ?? (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? ""
                display = display.trimmingCharacters(in: .whitespacesAndNewlines)
                if display.isEmpty { display = rawName }

                let shortV = (info["CFBundleShortVersionString"] as? String) ?? ""
                let buildV = (info["CFBundleVersion"] as? String) ?? ""
                let version = shortV.isEmpty ? buildV : shortV

                let isSystem = source == "system" || path.hasPrefix("/System/") || bid.hasPrefix("com.apple.")
                let selfApp = isSelfApp(bundleId: bid, path: path)
                let resolved = u.resolvingSymlinksInPath().standardizedFileURL
                let parentOK = allowedUninstallParents.contains(u.deletingLastPathComponent().standardizedFileURL.path)
                    && allowedUninstallParents.contains(resolved.deletingLastPathComponent().path)
                let canUninstall = (source == "applications" || source == "user") && !isSystem && !selfApp && parentOK

                let mtime = (rv?.contentModificationDate ?? Date.distantPast).timeIntervalSince1970
                out.append([
                    "path": path,
                    "name": display,
                    "bundleId": bid,
                    "version": version,
                    "source": source,
                    "system": isSystem,
                    "uninstallable": canUninstall,
                    "running": false,
                    "_mtime": mtime
                ])
                seenPaths.insert(path)
                if !bid.isEmpty { seenBundleIds.insert(bid) }
            }
        }
        return out
    }

    private func sortApps(_ apps: [[String: Any]], sort: String, order: [String], recent: [String: Double]) -> [[String: Any]] {
        func pathOf(_ a: [String: Any]) -> String { (a["path"] as? String) ?? "" }
        func nameLess(_ a: [String: Any], _ b: [String: Any]) -> Bool {
            let na = (a["name"] as? String) ?? ""
            let nb = (b["name"] as? String) ?? ""
            let r = na.localizedStandardCompare(nb)
            if r == .orderedSame { return pathOf(a) < pathOf(b) }
            return r == .orderedAscending
        }
        switch sort {
        case "custom":
            var idx: [String: Int] = [:]
            for (i, p) in order.enumerated() where idx[p] == nil { idx[p] = i }
            return apps.sorted { a, b in
                let ia = idx[pathOf(a)] ?? Int.max
                let ib = idx[pathOf(b)] ?? Int.max
                if ia != ib { return ia < ib }
                return nameLess(a, b)
            }
        case "recent":
            return apps.sorted { a, b in
                let ra = recent[pathOf(a)] ?? 0
                let rb = recent[pathOf(b)] ?? 0
                if ra != rb { return ra > rb }
                return nameLess(a, b)
            }
        default:
            return apps.sorted(by: nameLess)
        }
    }

    // MARK: - 图标

    private var iconDiskDir: String { kSupport + "/feature_data/launcher-icons" }

    /// 稳定的短哈希（FNV-1a），做磁盘缓存文件名；不能用 String.hashValue（每次进程启动随机种子）。
    private static func stableKey(_ s: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h ^= UInt64(b); h = h &* 1099511628211 }
        return String(h, radix: 16)
    }

    private func iconDataURL(forPath path: String, mtime: Double) -> String? {
        // 启动台格子里图标显示 96pt（Retina 192px）；以前一律生成 256px，base64 体积多 44% 左右。
        let side = 192
        let key = path + "|\(Int64(mtime))|\(side)"
        if let cached = iconCache[key] { return cached }
        let dir = iconDiskDir
        let file = dir + "/" + LauncherModule.stableKey(key) + ".png"
        // 进程重启后也有磁盘缓存：第二次启动不再逐个重画图标（这是「启动时有加载」的主要来源）
        if let data = try? Data(contentsOf: URL(fileURLWithPath: file)) {
            let url = "data:image/png;base64," + data.base64EncodedString()
            iconCache[key] = url
            return url
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        guard let data = LauncherModule.pngData(from: img, side: side) else { return nil }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: file), options: .atomic)
        let url = "data:image/png;base64," + data.base64EncodedString()
        iconCache[key] = url
        if iconCache.count > 800 { iconCache.removeAll(keepingCapacity: true) }
        return url
    }

    /// 图标磁盘缓存只增不减：启动时清理一次，只保留最近 400 个且 30 天内的文件；
    /// 本进程正在用的图标文件（iconCache 里的 key）永不删除，缺了也能按需重新生成。
    private func pruneIconDiskCache() {
        let dir = iconDiskDir
        let active = Set(iconCache.keys.map { LauncherModule.stableKey($0) + ".png" })
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            var files: [(name: String, date: Date)] = []
            for n in names where n.hasSuffix(".png") {
                guard let attrs = try? fm.attributesOfItem(atPath: dir + "/" + n),
                      let d = attrs[.modificationDate] as? Date else { continue }
                files.append((n, d))
            }
            files.sort { $0.date > $1.date }
            let now = Date()
            let maxAge: TimeInterval = 30 * 24 * 3600
            for (i, f) in files.enumerated() {
                if active.contains(f.name) { continue }
                if i >= 400 || now.timeIntervalSince(f.date) > maxAge {
                    try? fm.removeItem(atPath: dir + "/" + f.name)
                }
            }
        }
    }

    /// NSWorkspace 给的图标四周带约 10% 的透明留白；直接画到图标框里会比 LaunchOS 小一圈。
    /// 先把留白裁掉，再把内容缩放到 side×side（LaunchOS 的图标是撑满格子的）。
    private static func pngData(from image: NSImage, side: Int) -> Data? {
        guard side > 0 else { return nil }
        func makeRep(_ px: Int) -> NSBitmapImageRep? {
            return NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        }
        // 1) 先画一张大图（2×），量出内容（alpha > 16）的包围盒
        let big = side * 2
        guard let tmp = makeRep(big) else { return nil }
        tmp.size = NSSize(width: big, height: big)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: tmp) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            image.draw(in: NSRect(x: 0, y: 0, width: big, height: big),
                       from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let base = tmp.cgImage else { return nil }
        var cropRect = CGRect(x: 0, y: 0, width: big, height: big)
        if let actx = CGContext(data: nil, width: big, height: big, bitsPerComponent: 8, bytesPerRow: big,
                                space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
           let raw = actx.data {
            actx.draw(base, in: CGRect(x: 0, y: 0, width: big, height: big))
            let px = raw.bindMemory(to: UInt8.self, capacity: big * big)
            var minX = big, minY = big, maxX = -1, maxY = -1
            for y in 0..<big {
                for x in 0..<big where px[y * big + x] > 16 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
            if maxX >= minX && maxY >= minY {
                cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            }
        }
        let croppedImage: NSImage
        if let cut = base.cropping(to: cropRect) {
            croppedImage = NSImage(cgImage: cut, size: NSSize(width: cut.width, height: cut.height))
        } else {
            croppedImage = image
        }
        // 2) 裁好的内容画满 side×side 输出
        guard let out = makeRep(side) else { return nil }
        out.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: out) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            croppedImage.draw(in: NSRect(x: 0, y: 0, width: side, height: side),
                              from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }

    // MARK: - launcher.open

    private func handleOpen(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let raw = params["path"] as? String, !raw.isEmpty else {
            reply(fail(lgText("缺少应用路径", "Missing app path")))
            return
        }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            reply(fail(lgText("应用不存在或不是有效的 .app", "App not found or not a valid .app")))
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        let fromOverlay = (params["_fromOverlay"] as? Bool) ?? false
        // 启动台里点应用：**立刻**收起浮层，不等系统 openApplication 的完成回调——
        // 冷启动的应用可能要几秒，等待回调节点会让浮层继续盖在屏幕上，用户会以为「点了没反应/没打开」。
        // 打开失败时（罕见）再给系统级提示。
        if fromOverlay {
            self.hideOverlay()
            // 立刻 orderOut 浮层（不等 0.11s 淡出）：否则目标 App 已启动/激活，窗口还被启动台浮层盖着，像"点了没反应"。
            self.overlayWindow?.orderOut(nil)
            self.overlayFadingOut = false
            self.overlayWindow?.alphaValue = 1
            HotkeyCenter.shared.setWebTextInputFocused(false, source: "launcher")
            self.applyActivationPolicy()
        }
        // NSWorkspace 是 AppKit API：必须在主线程调用。之前在 global 队列调用，偶发不回调/打开失败（"有时启动应用失败"）。
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [weak self] _, error in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if let error = error {
                        NSLog("[launcher.open] FAILED path=%@ err=%@", url.path, error.localizedDescription)
                        let msg = self.lgText("打开失败：", "Failed to open: ") + error.localizedDescription
                        reply(["ok": false, "msg": msg])
                        if fromOverlay {
                            let alert = NSAlert()
                            alert.alertStyle = .warning
                            alert.messageText = self.lgText("无法打开「", "Could not open “") + name + self.lgText("」", "”")
                            alert.informativeText = error.localizedDescription
                            alert.addButton(withTitle: self.lgText("好", "OK"))
                            alert.runModal()
                        }
                        return
                    }
                    NSLog("[launcher.open] opened path=%@", url.path)
                    self.recordRecent(path: url.path)
                    reply(["ok": true, "msg": self.lgText("已打开 ", "Opened ") + name, "path": url.path])
                }
            }
    }

    private func recordRecent(path: String) {
        let now = Date().timeIntervalSince1970
        _ = updateState { s in
            s.recent[path] = now
            if s.recent.count > 400 {
                let top = s.recent.sorted { $0.value > $1.value }.prefix(300)
                var d: [String: Double] = [:]
                for (k, v) in top { d[k] = v }
                s.recent = d
            }
        }
    }

    // MARK: - launcher.quit

    private func handleQuit(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let raw = (params["path"] as? String) ?? ""
        let bidParam = (params["bundleId"] as? String) ?? ""
        let path = raw.isEmpty ? "" : URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
        let running = NSWorkspace.shared.runningApplications
        let matches = running.filter { app in
            if !bidParam.isEmpty, app.bundleIdentifier == bidParam { return true }
            if !path.isEmpty, let u = app.bundleURL, u.standardizedFileURL.path == path { return true }
            return false
        }
        guard let app = matches.first(where: { $0.activationPolicy != .prohibited }) ?? matches.first else {
            reply(fail(lgText("应用当前未在运行", "App is not running")))
            return
        }
        let name = app.localizedName ?? (path.isEmpty ? lgText("应用", "App") : URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
        // 不从这里退出流光拾账自身：启动台就住在它里面
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || (Bundle.main.bundleIdentifier != nil && app.bundleIdentifier == Bundle.main.bundleIdentifier) {
            reply(fail(lgText("不能从启动台退出流光拾账自身（请在菜单栏退出）", "Cannot quit 流光拾账 from the launcher itself (use the menu bar item)")))
            return
        }
        if app.terminate() {
            reply(["ok": true, "msg": lgText("已请求退出 ", "Asked to quit ") + name])
        } else {
            reply(fail(lgText("退出请求失败：应用可能无响应或需要更高权限", "Quit request failed: the app may be unresponsive or require higher privileges")))
        }
    }

    // MARK: - launcher.reveal

    private func handleReveal(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let raw = params["path"] as? String, !raw.isEmpty else {
            reply(fail(lgText("缺少应用路径", "Missing app path")))
            return
        }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            reply(fail(lgText("应用不存在或已被移除", "App does not exist or was removed")))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        reply(["ok": true, "msg": lgText("已在访达中显示", "Revealed in Finder")])
    }


    /// 右键「添加到程序坞」：写 com.apple.dock persistent-apps（file-tile，带 bookmark），再重启 Dock。
    /// 已存在则直接返回「已在程序坞中」。仅添加到程序坞，不改 Dock 其他偏好。
    private func handleAddToDock(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let raw = params["path"] as? String, !raw.isEmpty else {
            reply(fail(lgText("缺少应用路径", "Missing app path")))
            return
        }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            reply(fail(lgText("应用不存在", "App not found")))
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        guard let dock = UserDefaults(suiteName: "com.apple.dock") else {
            reply(fail(lgText("无法访问程序坞设置", "Cannot access Dock settings")))
            return
        }
        var apps = dock.array(forKey: "persistent-apps") as? [[String: Any]] ?? []
        for tile in apps {
            if let td = tile["tile-data"] as? [String: Any],
               let fd = td["file-data"] as? [String: Any],
               let s = fd["_CFURLString"] as? String,
               let u = URL(string: s)?.standardizedFileURL,
               u.path == url.path {
                reply(featureReply(["already": true, "msg": lgText("「\(name)」已在程序坞中", "“\(name)” is already in the Dock")]))
                return
            }
        }
        var td: [String: Any] = [:]
        var fd: [String: Any] = ["_CFURLStringType": 15]
        var absStr = url.absoluteString
        if !absStr.hasSuffix("/") { absStr += "/" }
        fd["_CFURLString"] = absStr
        td["file-data"] = fd
        td["file-label"] = name
        td["file-type"] = 41
        td["dock-extra"] = 0
        if let bid = Bundle(url: url)?.bundleIdentifier { td["bundle-identifier"] = bid }
        if let book = try? url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil) {
            td["book"] = book
        }
        let tile: [String: Any] = ["tile-type": "file-tile", "tile-data": td, "GUID": Int.random(in: 100000...999999)]
        apps.append(tile)
        dock.set(apps, forKey: "persistent-apps")
        dock.synchronize()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
        p.waitUntilExit()
        reply(featureReply(["msg": lgText("已添加到程序坞：", "Added to Dock: ") + name]))
    }

    // MARK: - launcher.uninstall

    private func handleUninstall(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let raw = params["path"] as? String, !raw.isEmpty else {
            reply(fail(lgText("缺少应用路径", "Missing app path")))
            return
        }
        var runBundles = Set<String>()
        var runPaths = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let b = app.bundleIdentifier, !b.isEmpty { runBundles.insert(b) }
            if let u = app.bundleURL {
                runPaths.insert(u.standardizedFileURL.path)
                runPaths.insert(u.resolvingSymlinksInPath().standardizedFileURL.path)
            }
        }
        let std = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let result = self.performUninstall(raw: raw, runBundles: runBundles, runPaths: runPaths)
            DispatchQueue.main.async {
                if (result["ok"] as? Bool) == true {
                    _ = self.updateState { s in
                        s.order.removeAll { $0 == std }
                        s.recent.removeValue(forKey: std)
                        for i in s.groups.indices { s.groups[i].apps.removeAll { $0 == std } }
                    }
                }
                reply(result)
            }
        }
    }

    /// 安全校验 + 移到废纸篓（可恢复）。绝不使用 removeItem，绝不触碰 /System 与系统自带应用。
    private func performUninstall(raw: String, runBundles: Set<String>, runPaths: Set<String>) -> [String: Any] {
        let fm = FileManager.default
        let expanded = (raw as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        func no(_ zh: String, _ en: String) -> [String: Any] { fail(lgText(zh, en)) }

        guard url.pathExtension.lowercased() == "app", resolved.pathExtension.lowercased() == "app" else {
            return no("只能卸载 .app 应用", "Only .app bundles can be uninstalled")
        }
        let homeApps = URL(fileURLWithPath: NSHomeDirectory() + "/Applications").resolvingSymlinksInPath().standardizedFileURL.path
        let allowedParents: Set<String> = ["/Applications", homeApps]
        let urlParent = url.deletingLastPathComponent().standardizedFileURL.path
        let urlParentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedParent = resolved.deletingLastPathComponent().path
        guard (allowedParents.contains(urlParent) || allowedParents.contains(urlParentResolved)),
              allowedParents.contains(resolvedParent) else {
            return no("只允许卸载 /Applications 或 ~/Applications 下的第三方应用，系统目录和其它位置不受支持",
                      "Only third-party apps directly inside /Applications or ~/Applications can be uninstalled; system and other locations are not allowed")
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else {
            return no("应用不存在或已被移除", "App does not exist or was already removed")
        }
        guard let bundle = Bundle(path: resolved.path), bundle.infoDictionary != nil else {
            return no("不是有效的应用，已取消卸载", "Not a valid app bundle; nothing was moved")
        }
        let bid = (bundle.infoDictionary?["CFBundleIdentifier"] as? String) ?? bundle.bundleIdentifier ?? ""
        if resolved.path.hasPrefix("/System/") || url.path.hasPrefix("/System/") || bid.hasPrefix("com.apple.") {
            return no("系统自带应用受保护，不能卸载", "System apps are protected and cannot be uninstalled")
        }
        if isSelfApp(bundleId: bid, path: url.path) || isSelfApp(bundleId: bid, path: resolved.path) {
            return no("不能卸载流光拾账自身", "Cannot uninstall 流光拾账 itself")
        }
        if (!bid.isEmpty && runBundles.contains(bid)) || runPaths.contains(url.path) || runPaths.contains(resolved.path) {
            return no("应用正在运行，请先退出后再卸载", "The app is running; quit it before uninstalling")
        }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        var trashed: NSURL?
        do {
            try fm.trashItem(at: resolved, resultingItemURL: &trashed)
            return [
                "ok": true,
                "msg": lgText("已将 ", "Moved ") + name + lgText(" 移到废纸篓，可在废纸篓中恢复", " to the Trash. You can restore it from the Trash."),
                "trashedTo": trashed?.path ?? "",
                "path": url.path
            ]
        } catch {
            return ["ok": false, "msg": lgText("移到废纸篓失败：", "Could not move to the Trash: ") + error.localizedDescription]
        }
    }

    // MARK: - launcher.groups.set

    private func handleGroupsSet(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        var newGroups: [LauncherState.Group]?
        if let raw = params["groups"] as? [[String: Any]] {
            var list: [LauncherState.Group] = []
            for (i, g) in raw.prefix(80).enumerated() {
                let gid = (g["id"] as? String) ?? ""
                let name = (g["name"] as? String) ?? ""
                let apps: [String]
                if let a = g["apps"] as? [String] {
                    apps = a
                } else if let a = g["apps"] as? [Any] {
                    apps = a.compactMap { $0 as? String }
                } else {
                    apps = []
                }
                list.append(LauncherState.Group(id: gid.isEmpty ? "g_tmp_\(i)" : gid, name: name, apps: apps))
            }
            newGroups = list
        }
        var newOrder: [String]?
        if let raw = params["order"] {
            if let a = raw as? [String] { newOrder = a }
            else if let a = raw as? [Any] { newOrder = a.compactMap { $0 as? String } }
        }
        let sortRaw = (params["sort"] as? String) ?? (params["sortMode"] as? String)
        let ok = updateState { s in
            if let g = newGroups { s.groups = g }
            if let o = newOrder { s.order = o }
            if let sr = sortRaw, ["name", "recent", "custom"].contains(sr) { s.sortMode = sr }
        }
        let snap = snapshotState()
        var resp = featureReply([
            "state": stateDict(snap),
            "groups": groupsArray(snap),
            "order": snap.order,
            "sortMode": snap.sortMode,
            "recent": snap.recent,
            "prefs": prefsDict()
        ])
        resp["msg"] = ok ? "" : lgText("保存失败，请检查数据目录写入权限", "Failed to save; check write permission for the data directory")
        if !ok { resp["ok"] = false }
        reply(resp)
    }

    // MARK: - launcher.prefs.set

    private func handlePrefsSet(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        if let v = params["showDockIcon"] as? Bool {
            kPrefs.set(v, forKey: prefShowDockKey)
            applyActivationPolicy()
        }
        if let v = params["showMenuBarIcon"] as? Bool {
            // 菜单栏入口由独立入口 App 读取这个偏好并显示/隐藏（它每秒刷新一次）。
            kPrefs.set(v, forKey: prefShowMenuBarKey)
        }
        if let v = params["openAtLogin"] as? Bool {
            workQueue.async { [weak self] in
                guard let self = self else { return }
                let ok = self.setOpenAtLogin(v)
                DispatchQueue.main.async {
                    var resp = featureReply(["prefs": self.prefsDict()])
                    if ok {
                        resp["msg"] = v ? self.lgText("已开启开机自动启动", "Open at login enabled")
                            : self.lgText("已关闭开机自动启动", "Open at login disabled")
                    } else {
                        resp["ok"] = false
                        resp["msg"] = v
                            ? self.lgText("设置开机自启失败：请确认应用位于 .app 包内且可写入 ~/Library/LaunchAgents",
                                          "Could not enable open at login: the app must run from a .app bundle and ~/Library/LaunchAgents must be writable")
                            : self.lgText("关闭开机自启失败，请重试", "Could not disable open at login; please retry")
                    }
                    reply(resp)
                }
            }
            return
        }
        reply(featureReply(["prefs": prefsDict(), "msg": lgText("设置已保存", "Settings saved")]))
    }

    // MARK: - 开机自启（与主应用共用同一条 LaunchAgent，行为与 main.swift 保持一致）

    @discardableResult
    private func runLaunchctl(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private func setOpenAtLogin(_ on: Bool) -> Bool {
        let fm = FileManager.default
        let uid = getuid()
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else { return false }
        let exe = Bundle.main.executablePath ?? (Bundle.main.bundlePath + "/Contents/MacOS/TrafficBoard")
        if on {
            _ = runLaunchctl(["enable", "gui/\(uid)/\(loginLabel)"])
            let dir = (loginPlist as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>Label</key><string>\(xmlEscape(loginLabel))</string>
            <key>ProgramArguments</key><array><string>\(xmlEscape(exe))</string></array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key><false/>
            <key>ProcessType</key><string>Background</string>
            <key>LimitLoadToSessionType</key><string>Aqua</string>
            </dict></plist>
            """
            do {
                try xml.write(toFile: loginPlist, atomically: true, encoding: .utf8)
                try? fm.removeItem(atPath: kSupport + "/autostart-off")
            } catch {
                return false
            }
            return loginItemEnabled()
        } else {
            _ = runLaunchctl(["bootout", "gui/\(uid)/\(loginLabel)"])
            _ = runLaunchctl(["disable", "gui/\(uid)/\(loginLabel)"])
            try? fm.removeItem(atPath: loginPlist)
            try? fm.createDirectory(atPath: kSupport, withIntermediateDirectories: true)
            try? "off".write(toFile: kSupport + "/autostart-off", atomically: true, encoding: .utf8)
            return !loginItemEnabled()
        }
    }

    // MARK: - 激活策略 / Dock 图标

    private var isOverlayVisible: Bool { (overlayWindow?.isVisible ?? false) && (overlayWindow?.alphaValue ?? 0) > 0.02 }

    /// 只按「显示 Dock 图标」偏好决定策略。方案 A：浮层的显示/隐藏都不改 activationPolicy，
    /// 显示时用 nonactivating NSPanel，不抢前台、不抢菜单栏、不切 Space。
    /// H-04（onOwnSpace 回归修复）：恢复 .regular 前必须确认主界面主窗口（AppDelegate.window）就在当前 Space。
    /// 不再遍历 NSApp.windows 里的任意窗口：任何可见窗口都算的旧判定会被跨 Space 常驻/辅助窗口污染。
    /// 纯值判定，供 applyActivationPolicy 与 SelfTest T28 共用。
    static func windowCountsAsOwnSpace(isVisible: Bool, isOnScreen: Bool, isOnActiveSpace: Bool,
                                       isPanel: Bool, isMiniaturized: Bool,
                                       levelIsNormal: Bool, joinsAllSpaces: Bool,
                                       movesToActiveSpace: Bool, isFullScreenAuxiliary: Bool) -> Bool {
        // isOnScreen 由 NSWindow.occlusionState.contains(.visible) 提供（NSWindow 没有 isOnScreen 成员）。
        guard isVisible, isOnScreen, isOnActiveSpace, !isMiniaturized, !isPanel, levelIsNormal else { return false }
        guard !joinsAllSpaces, !movesToActiveSpace, !isFullScreenAuxiliary else { return false }
        return true
    }

    /// 2027-01-01 翻页重构任务 2：native 手势轴分类（纯函数，判定单一真源仍在 JS，这里只做 native 输入滤波）。
    /// 未分类期入参是「自 .began 起的净累计」dxAcc/dyAcc：
    ///   横：|dxAcc| ≥ 10 且 |dxAcc| ≥ 1.2×|dyAcc|；纵：|dyAcc| ≥ 10 且 |dyAcc| ≥ 1.2×|dxAcc|；否则 unknown。
    /// locked 非 unknown 时原样返回（判后不改判；先竖后横列已知边界，按纵向处理）。SelfTest T31 覆盖全部向量。
    enum PagingAxis { case unknown, horizontal, vertical }
    /// C3（2027-01-01 返工）：NSEvent.timestamp 是秒，换算为毫秒（单调时基，不用 Date）。产品与 T31 共用此函数。
    static func gestureElapsedMs(began: TimeInterval, ended: TimeInterval) -> Double {
        guard began > 0, ended >= began else { return 0 }
        return (ended - began) * 1000.0
    }

    static func classifyAxis(dxAcc: CGFloat, dyAcc: CGFloat, locked: PagingAxis = .unknown) -> PagingAxis {
        if locked != .unknown { return locked }
        let ax = abs(dxAcc), ay = abs(dyAcc)
        if ax >= 10 && ax >= 1.2 * ay { return .horizontal }
        if ay >= 10 && ay >= 1.2 * ax { return .vertical }
        return .unknown
    }

    /// 判定一个窗口能否作为「本 App 在当前 Space 有主界面窗口」的证据。调用方只传入主窗口
    /// （AppDelegate.window，即看板主界面窗口），因此下列辅助窗口不参与判定（一律不算证据）：
    /// - MenuBarHub.fallbackAnchorView() 的 2×2 透明锚点：非 panel 的 NSWindow，level=.statusBar、
    ///   collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]、orderFrontRegardless 后不关闭；
    /// - 钉图/贴图等 CapturePinPanel：NSPanel + canJoinAllSpaces/fullScreenAuxiliary/stationary；
    /// - 启动台 OverlayWindow：NSPanel + canJoinAllSpaces/fullScreenAuxiliary（淡出期间仍 isVisible）；
    /// - 菜单栏面板/浮层等辅助窗口：NSPanel 或非 normal 层级；
    /// - 截图编辑器等普通辅助窗口（不是主窗口，也不进入这个判定）。
    /// 主窗口本身：在别的 Space（isOnActiveSpace=false）、不可见、不在屏（isOnScreen=false）或最小化 → 不算。
    private static func isOwnSpaceWindow(_ w: NSWindow) -> Bool {
        let b = w.collectionBehavior
        return windowCountsAsOwnSpace(isVisible: w.isVisible,
                                      isOnScreen: w.occlusionState.contains(.visible),
                                      isOnActiveSpace: w.isOnActiveSpace,
                                      isPanel: w is NSPanel,
                                      isMiniaturized: w.isMiniaturized,
                                      levelIsNormal: w.level == .normal,
                                      joinsAllSpaces: b.contains(.canJoinAllSpaces),
                                      movesToActiveSpace: b.contains(.moveToActiveSpace),
                                      isFullScreenAuxiliary: b.contains(.fullScreenAuxiliary))
    }

    private func applyActivationPolicy() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.applyActivationPolicy() }
            return
        }
        let target: NSApplication.ActivationPolicy = prefShowDock() ? .regular : .accessory
        lgDebugLog("applyPolicy target=\(target.rawValue) cur=\(NSApp.activationPolicy().rawValue) stack=" + Thread.callStackSymbols.prefix(9).joined(separator: " <- ").replacingOccurrences(of: "\n", with: " "))
        // 2026-12-31 14:56 实测：在其他 App 的全屏 Space 里按 Esc 收起启动台后，恢复 .regular 会把用户
        // 拉回流光拾账主窗口所在的起始桌面（Safari 全屏被离开）。所以只有在当前 Space 上真有本 App 的
        // 主界面普通窗口时才恢复 .regular；否则保持 .accessory，等 Space 切回（activeSpaceDidChange）
        // 或 App 再次激活时再恢复。
        // 2027-01-01 H-04 回归修复：旧判定「任何 isVisible && isOnActiveSpace 的窗口」会被
        // MenuBarHub.fallbackAnchorView() 的 2×2 锚点（level=.statusBar、canJoinAllSpaces、
        // fullScreenAuxiliary、orderFrontRegardless 后从不关闭）和钉图（CapturePinPanel）等常驻窗口
        // 永久置真，保护失效。现在只认主界面主窗口（AppDelegate.window）本身，且必须可见、在屏、
        // 在当前 Space、未最小化；不遍历 NSApp.windows，锚点/钉图/菜单栏面板/启动台浮层/编辑器都不参与。
        if target == .regular && NSApp.activationPolicy() != .regular {
            guard let mainWindow = (NSApp.delegate as? AppDelegate)?.window,
                  LauncherModule.isOwnSpaceWindow(mainWindow) else { return }
        }
        if NSApp.activationPolicy() != target {
            _ = NSApp.setActivationPolicy(target)
        }
    }

    // MARK: - 菜单栏图标

    private func ensureStatusItem() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.ensureStatusItem() }
            return
        }
        guard statusItem == nil else { return }
        // 固定宽度 84：纯文字入口。系统对 variableLength + 纯文字的项不一定重算宽度，
        // 之前会出现「创建成功但状态栏里宽度为 0、看不到」的情况。
        let item = NSStatusBar.system.statusItem(withLength: 84)
        if let btn = item.button {
            btn.imagePosition = .noImage
            btn.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            btn.title = lgText("启动台", "Launcher")
            btn.sizeToFit()
            btn.setAccessibilityLabel(lgText("启动台", "Launcher"))
            btn.toolTip = lgText("启动台：点击打开/收起浮层，右键更多", "Launcher: click to open/toggle, right-click for more")
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            _ = btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func removeStatusItem() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.removeStatusItem() }
            return
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        statusMenu = nil
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let ev = NSApp.currentEvent
        let isRight = ev?.type == .rightMouseUp || (ev?.modifierFlags.contains(.control) ?? false)
        if isRight { showStatusMenu() } else { toggleOverlay() }
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: lgText("打开启动台", "Open Launcher"),
                              action: #selector(openLauncherFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let hide = NSMenuItem(title: lgText("隐藏菜单栏图标", "Hide menu bar icon"),
                              action: #selector(hideMenuBarIconAction), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        statusMenu = menu
        if let item = statusItem {
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        }
    }

    @objc private func openLauncherFromMenu() { showOverlay() }

    @objc private func hideMenuBarIconAction() {
        kPrefs.set(false, forKey: prefShowMenuBarKey)
    }

    // MARK: - 浮层窗口

    private func toggleOverlay() {
        lgDebugLog("toggleOverlay called visible=\(isOverlayVisible) policy=\(NSApp.activationPolicy().rawValue) active=\(NSApp.isActive) key=\(NSApp.keyWindow != nil) mainKey=\(NSApp.mainWindow?.isKeyWindow ?? false)")
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.toggleOverlay() }
            return
        }
        if isOverlayVisible { hideOverlay() } else { showOverlay() }
    }

    private func overlayTargetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let s = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) { return s }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// 整屏窗口（frame）里被菜单栏 / 程序坞占掉的高度，取自当前屏幕的 visibleFrame。
    /// 启动台窗口层级 19 低于 Dock(20) 与菜单栏(24)：这两块会画在窗口之上；网页按这两个内缩量安排
    /// 搜索框与分页点，避免被菜单栏或放大后的 Dock 挡住（窗口仍是整屏 frame，模糊壁纸继续铺到两者背后）。
    private func overlayScreenInsets(for screen: NSScreen) -> (top: CGFloat, bottom: CGFloat) {
        let f = screen.frame, v = screen.visibleFrame
        return (max(0, f.maxY - v.maxY), max(0, v.minY - f.minY))
    }

    /// 把当前屏幕 visibleFrame 的上下内缩量交给网页（CSS 变量 --lo-inset-top / --lo-inset-bottom）。
    private func applyOverlayInsets(for screen: NSScreen) {
        let ins = overlayScreenInsets(for: screen)
        overlayInsetTop = ins.top
        overlayInsetBottom = ins.bottom
        guard overlayReady, let wv = overlayWebView else { return }
        wv.evaluateJavaScript("window.__launcherSetInsets && window.__launcherSetInsets(\(Double(ins.top)), \(Double(ins.bottom)));", completionHandler: nil)
    }

    private func repositionOverlay() {
        guard let win = overlayWindow, let s = overlayTargetScreen() else { return }
        let f = s.frame
        if win.frame != f { win.setFrame(f, display: true) }
        applyOverlayInsets(for: s)
    }

    // MARK: - 浮层背景（真实桌面壁纸的模糊 + 色彩分级）

    /// 参考（LaunchOS 2.3.1 实机 1610×1043）离线拟合：桌面壁纸按屏幕比例居中裁切 → 高斯模糊
    /// σ≈24px@1610（1920 宽基准为 28.6px）→ 饱和度 ×1.58、对比度 ×0.768、亮度 -0.121 →
    /// RGB 增益 (0.961, 0.910, 0.877)。拟合后背景区域 RMSE≈2.0，8 个关键点色差 ≤4.5/255（实测整窗截图均值误差 ≤2）。
    /// 只替换 overlay 的背景层；主窗口页签版（.lp-tab 的不透明渐变）完全不受影响。
    private func overlayBgInfo(for screen: NSScreen) -> (key: String, url: URL, size: CGSize)? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = screen.frame.size
        let key = "\(url.path)|\(mtime)|\(Int(size.width))x\(Int(size.height))"
        return (key, url, size)
    }

    private static func renderOverlayBackground(url: URL, size: CGSize) -> CGImage? {
        guard size.width > 10, size.height > 10, var ci = CIImage(contentsOf: url) else { return nil }
        let W = size.width, H = size.height
        // 与系统桌面一致：等比铺满（aspect fill），居中裁切
        let scale = max(W / ci.extent.width, H / ci.extent.height)
        ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ox = (ci.extent.width - W) / 2, oy = (ci.extent.height - H) / 2
        ci = ci.cropped(to: CGRect(x: ci.extent.minX + ox, y: ci.extent.minY + oy, width: W, height: H))
        let rect = CGRect(x: ci.extent.minX, y: ci.extent.minY, width: W, height: H)
        let radius = 28.6 * W / 1920.0
        ci = ci.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: rect)
        ci = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.58,
                                                                kCIInputContrastKey: 0.768,
                                                                kCIInputBrightnessKey: -0.121])
        ci = ci.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.961, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.910, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.877, w: 0)
        ])
        ci = ci.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CIContext(options: [.workingColorSpace: cs, .outputColorSpace: cs])
        return ctx.createCGImage(ci, from: rect, format: .RGBA8, colorSpace: cs)
    }

    /// 生成任务（R1：每次自增代际，旧任务回来发现代际变了就丢弃，旧图不能覆盖新图；
    /// R2：失败保留旧图，没有旧图则露出 NSVisualEffectView；R3：只保留一张图，旧图随替换释放）。
    private func startOverlayBackgroundGeneration(url: URL, size: CGSize, key: String) {
        overlayBgGeneration += 1
        let gen = overlayBgGeneration
        overlayBgPendingKey = key
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let img = LauncherModule.renderOverlayBackground(url: url, size: size)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard gen == self.overlayBgGeneration else { return } // 过期结果直接丢
                if self.overlayBgPendingKey == key { self.overlayBgPendingKey = "" }
                if let img = img {
                    self.overlayBgImage = img
                    self.overlayBgKey = key
                    self.overlayBgView?.layer?.contents = img
                } else if let old = self.overlayBgImage {
                    self.overlayBgView?.layer?.contents = old // 失败：保留旧图
                } else {
                    self.overlayBgView?.layer?.contents = nil // 没有旧图：露出 NSVisualEffectView 回退
                }
                // 不透明色标图已盖满整窗时，底下的 behindWindow 毛玻璃在视觉上完全被遮住；
                // 保持它可见只会让窗口每帧多合成一层全屏虚化。有图即隐藏，无图（动态壁纸/生成失败）再露出。
                self.overlayEffectView?.isHidden = self.overlayBgView?.layer?.contents != nil
            }
        }
    }

    /// 有缓存就立即换上；没有就后台生成（生成前先显示 NSVisualEffectView 作为回退）
    private func scheduleOverlayBackground(for screen: NSScreen, force: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.scheduleOverlayBackground(for: screen, force: force) }
            return
        }
        guard let info = overlayBgInfo(for: screen) else {
            // 动态壁纸 / 读不到壁纸：回退到 NSVisualEffectView（清掉色标层）
            overlayBgGeneration += 1
            overlayBgPendingKey = ""
            overlayBgView?.layer?.contents = nil
            overlayEffectView?.isHidden = false
            return
        }
        if !force, let img = overlayBgImage, info.key == overlayBgKey {
            overlayBgView?.layer?.contents = img
            overlayEffectView?.isHidden = true
            return
        }
        if !force, info.key == overlayBgPendingKey { return } // 同一个 key 正在生成
        startOverlayBackgroundGeneration(url: info.url, size: info.size, key: info.key)
    }

    /// 换壁纸：立即强制重建（旧图先留着，新图成功才替换；失败继续用旧图/回退效果视图）
    private func handleDesktopChanged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleDesktopChanged() }
            return
        }
        if let s = overlayTargetScreen() { scheduleOverlayBackground(for: s, force: true) }
    }

    /// 壁纸变化监听：NSWorkspace 没有公开的「换壁纸」通知（didChangeDesktopNotification 在 macOS 27 SDK 中不存在），
    /// 改为每 1 秒轮询 desktopImageURL 的路径+mtime；变化后调 handleDesktopChanged（打开时也会即时比对 key）。
    private func startOverlayBgWatcher() {
        guard overlayBgPollTimer == nil else { return }
        overlayBgLastSeenKey = overlayBgLastSeenKey.isEmpty
            ? (overlayTargetScreen().flatMap { overlayBgInfo(for: $0)?.key } ?? "")
            : overlayBgLastSeenKey
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.pollDesktopChange() }
        RunLoop.main.add(t, forMode: .common)
        overlayBgPollTimer = t
    }

    private func pollDesktopChange() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.pollDesktopChange() }
            return
        }
        let key = overlayTargetScreen().flatMap { overlayBgInfo(for: $0)?.key } ?? "none"
        if overlayBgLastSeenKey.isEmpty { overlayBgLastSeenKey = key; return }
        if key != overlayBgLastSeenKey {
            overlayBgLastSeenKey = key
            handleDesktopChanged()
        }
        // Dock 大小 / 自动隐藏 / 菜单栏高度变化：可见区上下内缩量变了就重新交给网页（浮层显示期间生效）
        if let win = overlayWindow, win.isVisible, let s = win.screen {
            let ins = overlayScreenInsets(for: s)
            if ins.top != overlayInsetTop || ins.bottom != overlayInsetBottom { applyOverlayInsets(for: s) }
        }
    }

    // MARK: - 自检辅助（仅 LIUGUANG_SELFTEST / --selftest 调用；普通启动不走）

    func selfTestOverlayInfo() -> [String: Any] {
        return [
            "visible": isOverlayVisible,
            "windowExists": overlayWindow != nil,
            "windowVisible": overlayWindow?.isVisible ?? false,
            "webViewReady": overlayReady,
            "hasWebView": overlayWebView != nil,
            "bgHasImage": overlayBgImage != nil,
            "bgKey": overlayBgKey,
            "bgGeneration": overlayBgGeneration,
            "bgPending": overlayBgPendingKey,
            "bgViewHasContents": overlayBgView?.layer?.contents != nil,
            "insetTop": Double(overlayInsetTop),
            "insetBottom": Double(overlayInsetBottom)
        ]
    }
    func selfTestShowOverlay() { showOverlay() }
    func selfTestEscapeOverlay() { handleOverlayEscape() }
    func selfTestOverlayWebView() -> WKWebView? { overlayWebView }
    func selfTestOverlayWindow() -> NSWindow? { overlayWindow }
    func selfTestTriggerDesktopChanged() { handleDesktopChanged() }
    /// 模拟轮询发现壁纸变化：把 lastSeen 置为过期值，下一拍（≤1s）轮询会触发 handleDesktopChanged
    func selfTestSimulateWallpaperChange() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.selfTestSimulateWallpaperChange() }
            return
        }
        overlayBgLastSeenKey = "__selftest_stale_wallpaper_key__"
    }
    func selfTestScheduleBadBackground() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.selfTestScheduleBadBackground() }
            return
        }
        let size = overlayTargetScreen()?.frame.size ?? CGSize(width: 1920, height: 1243)
        startOverlayBackgroundGeneration(url: URL(fileURLWithPath: "/tmp/ll-launcher-selftest-missing-wallpaper.heic"),
                                         size: size,
                                         key: "selftest-bad|0|\(Int(size.width))x\(Int(size.height))")
    }

    private func buildOverlayWindow() {
        let frame = overlayTargetScreen()?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // 方案 A：nonactivatingPanel 仅在初始化时设定（运行中改 styleMask 有 AppKit bug）；
        // 之后不再改 styleMask。
        let win = OverlayWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        // 2026-12-31（对照用户参考截图）：启动台整屏窗口用 level 19 —— 低于 Dock(20) 与菜单栏(24)、高于普通窗口：
        // 菜单栏与 Dock 显示在启动台之上保持可见；整屏 frame 让模糊壁纸继续铺到两者背后（参考图两者背后都是虚化壁纸）。
        // 原来的 .screenSaver(1000) 会把菜单栏与 Dock 一起盖住，已弃用。网页内容按 visibleFrame 内缩量让位
        // （见 overlayScreenInsets / applyOverlayInsets 与 launcher-overlay.css 的 --lo-inset-*）。
        win.level = NSWindow.Level(rawValue: 19)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isMovable = false
        win.isMovableByWindowBackground = false
        win.isReleasedWhenClosed = false
        win.hidesOnDeactivate = false
        win.acceptsMouseMovedEvents = true
        win.appearance = NSAppearance(named: .darkAqua)
        win.title = lgText("启动台", "Launcher")
        win.isRestorable = false
        win.animationBehavior = .none
        win.delegate = self
        win.onEscape = { [weak self] in self?.handleOverlayEscape() }

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        // 回退背景（背景色标图未就绪 / 壁纸不可读时）：hudWindow + darkAqua 的桌面虚化。
        // 正式显示用上面的 bgView（按参考拟合的真实壁纸模糊+色彩分级），见 renderOverlayBackground。
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.autoresizingMask = [.width, .height]

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.autoresizingMask = [.width, .height]
        container.addSubview(effect)

        // 背景色标层（在毛玻璃之上、网页之下）：真实壁纸模糊 + 参考拟合分级。
        // 图片异步生成；未就绪或壁纸不可读（动态壁纸）时回退到下面的 NSVisualEffectView。
        let bgView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        bgView.autoresizingMask = [.width, .height]
        bgView.wantsLayer = true
        bgView.layer?.contentsGravity = .resize
        bgView.layer?.masksToBounds = true
        if let img = overlayBgImage, let s = overlayTargetScreen(),
           overlayBgInfo(for: s)?.key == overlayBgKey {
            bgView.layer?.contents = img
        }
        container.addSubview(bgView)
        overlayBgView = bgView
        overlayEffectView = effect
        // 已有可用的满窗色标图 → 隐藏底层毛玻璃（省一层全屏合成）；没有则保留它做回退。
        effect.isHidden = bgView.layer?.contents != nil

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "launcherBridge")
        let wv = FirstMouseWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: config)
        wv.autoresizingMask = [.width, .height]
        wv.navigationDelegate = self
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsMagnification = false
        wv.appearance = NSAppearance(named: .darkAqua)
        // 让 WKWebView 透明，露出背后的 NSVisualEffectView 毛玻璃
        // macOS 27 起公开的 setDrawsBackground: 不再对外暴露（responds(to:) == false），但私有 `_setDrawsBackground:`
        // 仍在，KVC 的 setValue(false, forKey: "drawsBackground") 会落到它上面（实测生效）。两种系统都走这一句。
        if wv.responds(to: NSSelectorFromString("setDrawsBackground:")) || wv.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            wv.setValue(false, forKey: "drawsBackground")
        }
        if #available(macOS 12.0, *) {
            wv.underPageBackgroundColor = .clear
        }
        container.addSubview(wv)
        win.contentView = container

        overlayWindow = win
        overlayWebView = wv
        overlayReady = false
        loadOverlayHTML()
    }

    private func overlayHTMLURL() -> URL? {
        let candidates = [
            featureResourceDir("launcher") + "/launcher-overlay.html",
            kResDir + "/features/launcher/launcher-overlay.html",
            kSupport + "/构建资源/features/launcher/launcher-overlay.html"
        ]
        for p in candidates where FileManager.default.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    private func loadOverlayHTML() {
        guard let wv = overlayWebView else { return }
        if let url = overlayHTMLURL() {
            wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            return
        }
        let msg = lgText("启动台界面资源缺失，请重新安装应用。按 Esc 关闭。",
                         "Launcher UI files are missing. Reinstall the app. Press Esc to close.")
        let html = "<!DOCTYPE html><html><head><meta charset='utf-8'></head><body style='margin:0;padding:48px;background:transparent;color:#fff;font-family:-apple-system,\"PingFang SC\",sans-serif;font-size:16px'>\(msg)</body></html>"
        wv.loadHTMLString(html, baseURL: nil)
    }

    /// G-04：快捷面板要打开时立即收起启动台（不走 0.11s 淡出，否则面板会被屏幕级浮层压住）。
    func dismissImmediatelyForHub() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.dismissImmediatelyForHub() }
            return
        }
        guard let win = overlayWindow, win.isVisible else { return }
        overlayFadeGeneration += 1
        overlayFadingOut = false
        overlayWebView?.evaluateJavaScript("window.__launcherHide && window.__launcherHide();", completionHandler: nil)
        removePagingScrollMonitor()
        win.orderOut(nil)
        win.alphaValue = 1
        applyActivationPolicy()
    }

    /// 方案 A：别的 App 被激活 / 本 App 失活 / 窗口失 key 的兜底——立即 orderOut 不等淡出，
    /// 并复位淡出状态（递增代际让旧的淡出 completion 失效），保证下次还能正常打开。
    private func dismissOverlayImmediately() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.dismissOverlayImmediately() }
            return
        }
        guard let win = overlayWindow else { return }
        overlayFadeGeneration += 1
        overlayFadingOut = false
        if let wv = overlayWebView {
            wv.evaluateJavaScript("window.__launcherHide && window.__launcherHide();", completionHandler: nil)
        }
        removePagingScrollMonitor()
        win.orderOut(nil)
        win.alphaValue = 1
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "launcher")
        applyActivationPolicy()
    }

    private func showOverlay() {
        lgDebugLog("showOverlay enter winExists=\(overlayWindow != nil) ready=\(overlayReady) policy=\(NSApp.activationPolicy().rawValue) active=\(NSApp.isActive)")
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showOverlay() }
            return
        }
        // G-04：启动台打开前先收起快捷面板，同一时刻只保留一个浮层。
        MenuBarHub.shared.closePanel()
        if overlayWindow == nil { buildOverlayWindow() }
        guard let win = overlayWindow else { return }
        repositionOverlay()
        if let s = overlayTargetScreen() { scheduleOverlayBackground(for: s) }
        // 方案 A（2026-12-31）：nonactivating NSPanel 显示期间不激活本 App、不改 activationPolicy，
        // 只 orderFrontRegardless + makeKey（非激活面板可成为 key 接收键盘事件，但不抢菜单栏、
        // 不把用户从当前 Space 切回 App 起始桌面）。首击由 FirstMouseWebView 保证送达网页。
        // 打开：窗口 alpha 0→1（.15s easeOut）与网页内容 is-open（.18s 淡入+微缩放）同时进行
        overlayFadeGeneration += 1
        let gen = overlayFadeGeneration
        let restartFade = !win.isVisible || overlayFadingOut || win.alphaValue < 0.99
        overlayFadingOut = false
        if restartFade { win.alphaValue = 0 }
        // 2026-12-31 14:25 实测补充：纯 nonactivating（不激活 App、不改 policy）时启动台打开期间顶部菜单栏会消失（空白）。
        // 参考 LaunchOS：它是 LSUIElement（accessory），不激活自己，菜单栏保留前一个活跃应用的菜单。
        // 我们平时是 regular（有 Dock 图标），所以显示期间临时降为 accessory 再 activate（94 实测顺序：
        // 先激活再前置窗口，浮层落在当前 Space、不切回起始桌面），菜单栏保持显示（前一个活跃应用的菜单）；
        // 隐藏时 applyActivationPolicy() 按用户「显示 Dock 图标」偏好恢复策略。
        if NSApp.activationPolicy() != .accessory { _ = NSApp.setActivationPolicy(.accessory) }
        // 2026-12-31 15:15 实测结论（变体 B）：从别的 App 全屏 Space 触发时 NSApp.activate()/activate(ignoringOtherApps:)
        // 都可能不生效（日志 active=false key=false → 2.5s 后失 key 被兜底收起），且激活权移交会触发
        // didActivateApplication 把刚打开的启动台误收起。改为：显示期间只把策略降为 accessory（accessory 无自有
        // 菜单栏、不抢菜单栏归属、不切 Space），**不调用任何 activate**；窗口 nonactivatingPanel 只需
        // orderFrontRegardless + makeKey 即可显示并接收点击/键盘。菜单栏保持显示当前活跃应用的菜单
        // （与 LaunchOS 一致：它 LSUIElement、不激活自己，参考图里的「流光拾账」是前一个活跃应用）。
        win.orderFrontRegardless()
        win.makeMain()
        win.makeKey()
        installPagingScrollMonitor()
        let reinforceKey: () -> Void = { [weak self, weak win] in
            guard let self = self, let win = win, win === self.overlayWindow, win.isVisible else { return }
            // 只补 key，不激活 App、不抢前台
            if !win.isKeyWindow { win.orderFrontRegardless(); win.makeKey() }
            if let wv = self.overlayWebView, win.firstResponder !== wv { win.makeFirstResponder(wv) }
        }
        DispatchQueue.main.async(execute: reinforceKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: reinforceKey)
        if restartFade {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                win.animator().alphaValue = 1
            }, completionHandler: { [weak self] in
                guard let self = self, self.overlayFadeGeneration == gen, self.overlayWindow === win else { return }
                if win.isVisible { win.alphaValue = 1 }
            })
        }
        lgDebugLog("showOverlay shown vis=\(win.isVisible) alpha=\(win.alphaValue) key=\(win.isKeyWindow) active=\(NSApp.isActive) policy=\(NSApp.activationPolicy().rawValue)")
        shownAt = Date().timeIntervalSince1970
        if let wv = overlayWebView { win.makeFirstResponder(wv) }
        if overlayReady { refreshOverlay() }
    }

    /// 浮层 Esc：先交给网页处理（清空搜索、关闭文件夹/菜单），网页不需要处理时再由原生兜底关闭。
    private func handleOverlayEscape() {
        guard let wv = overlayWebView, overlayReady else {
            hideOverlay()
            return
        }
        wv.evaluateJavaScript("window.__launcherEscape ? window.__launcherEscape() : false") { [weak self] result, _ in
            guard let self = self else { return }
            let handled = (result as? Bool) ?? ((result as? NSNumber)?.boolValue ?? false)
            if !handled { self.hideOverlay() }
        }
    }

    private func hideOverlay() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.hideOverlay() }
            return
        }
        guard let win = overlayWindow else { return }
        if win.isVisible && !overlayFadingOut {
            removePagingScrollMonitor()
            // 关闭：网页内容同步淡出，窗口 alpha 1→0（.11s easeIn）后再 orderOut；
            // Esc / 点外部 / 打开应用都走这里，淡出很短所以仍然“立即关”。
            overlayFadingOut = true
            overlayFadeGeneration += 1
            let gen = overlayFadeGeneration
            if let wv = overlayWebView {
                wv.evaluateJavaScript("window.__launcherHide && window.__launcherHide();", completionHandler: nil)
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                win.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self = self, self.overlayFadeGeneration == gen, self.overlayWindow === win else { return }
                self.overlayFadingOut = false
                win.orderOut(nil)
                win.alphaValue = 1   // 复位，下一次打开从 0 淡入，避免残影
                HotkeyCenter.shared.setWebTextInputFocused(false, source: "launcher")
                // 关闭后：Dock 图标偏好关闭则恢复 accessory
                self.applyActivationPolicy()
            })
        } else if !win.isVisible {
            applyActivationPolicy()
        }
    }

    private func refreshOverlay() {
        guard overlayReady, let wv = overlayWebView else { return }
        wv.evaluateJavaScript("window.__launcherShow && window.__launcherShow();", completionHandler: nil)
    }

    private func teardownOverlay() {
        removePagingScrollMonitor()
        if let wv = overlayWebView {
            wv.navigationDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "launcherBridge")
        }
        overlayWindow?.delegate = nil
        overlayWindow?.onEscape = nil
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        overlayWebView = nil
        overlayBgView = nil
        overlayEffectView = nil
        overlayReady = false
        overlayFadeGeneration += 1
        overlayFadingOut = false
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "launcher")
    }

    // MARK: - 方案 C：启动台横向手势闸门（原生 phase + 丢惯性 + 松手一次 JS 收尾）

    private func installPagingScrollMonitor() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.installPagingScrollMonitor() }
            return
        }
        guard pagingScrollMonitor == nil else { return }
        pagingScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self = self else { return event }
            return self.handlePagingScrollEvent(event)
        }
        lgDebugLog("paging monitor installed")
    }

    private func removePagingScrollMonitor() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.removePagingScrollMonitor() }
            return
        }
        if let m = pagingScrollMonitor {
            NSEvent.removeMonitor(m)
            pagingScrollMonitor = nil
            lgDebugLog("paging monitor removed")
        }
        pagingState = LauncherPagingState()
    }

    /// 异步 evaluateJavaScript（每手势最多 2 次：首个横向 changed 的 Begin + ended 的 End）；不阻塞事件分发。
    private func evalOverlayPagingJS(_ js: String) {
        guard let wv = overlayWebView else { return }
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 本地 NSEvent 监视器回调（主线程；AppKit 在 -[NSApplication sendEvent:] 之前调用，返回 nil 丢弃该事件）。
    /// 闸门：overlay 可见且未淡出 + 事件窗口是 overlay + 指针在 overlayWebView 内 + JS 上报 pagingEnabled。
    /// 2027-01-01 翻页重构任务 2：
    /// - began/changed/ended/cancelled 一律放行给 WebKit 原生跟手，不再按本地 lock 吞相位事件；横向 momentum 仍丢弃；
    /// - 轴分类「净累计 + 10pt 阈值 + 1.2 倍领先」，判定后本手势不改判（classifyAxis 纯函数，T31 覆盖）；
    /// - 首次判横时调一次 JS __lpGestureBegin（不再依赖 began 的 delta 预分类）；
    /// - elapsedMs = (ended.timestamp − began.timestamp) × 1000（NSEvent.timestamp 为秒，单调时基，不用 Date）；
    /// - lock 仅在 phase==[] 经典滚轮路径作冷却/去重与状态上报（该分支保持原样）；纵向手势/未分类手势整段放行。
    private func handlePagingScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard let win = overlayWindow, win.isVisible, !overlayFadingOut,
              let wv = overlayWebView, wv.window === win else {
            pagingState.resetGesture()
            return event
        }
        // 指针必须在 overlay（webView）区域内
        let loc = wv.convert(event.locationInWindow, from: nil)
        guard wv.bounds.contains(loc) else { return event }
        // 网页上报混合分页已启用（开关打开 + 根分页 + 多页 + 非文件夹/弹窗/菜单）
        guard overlayPagingEnabled else { return event }

        let now = Date().timeIntervalSince1970
        if pagingState.lock && now > pagingState.lockUntil {
            pagingState.lock = false
            pagingState.lockUntil = 0
        }

        let phase = event.phase
        let momentum = event.momentumPhase
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        // 1) 惯性流（momentumPhase 非空、phase 为空）：横向手势之后的惯性全部丢弃；纵向惯性照常放行。
        if momentum != [] {
            if pagingState.lastGestureHorizontal || (pagingState.tracking && pagingState.horizontal) {
                if momentum.contains(.ended) || momentum.contains(.cancelled) {
                    pagingState.lastGestureHorizontal = false
                }
                return nil
            }
            return event
        }

        // 2) 无 phase 的经典滚轮：横向档位离散步进（混合模式下已无原生吸附，由 JS 从 pendingTarget 收尾）；
        //    纵向档位照常放行给现有 JS 垂直滚轮逻辑。lock 仅在此路径作冷却/去重（保持现状）。
        if phase == [] {
            if abs(dx) > abs(dy) && abs(dx) > 0.5 {
                guard !pagingState.lock else { return nil }
                guard now >= pagingState.wheelCooldownUntil else { return nil }
                pagingState.wheelCooldownUntil = now + 0.14
                pagingState.lastGestureHorizontal = false
                let dir = dx > 0 ? 1 : -1
                pagingState.lock = true
                pagingState.lockUntil = now + 0.6
                evalOverlayPagingJS("window.__lpWheelStep && window.__lpWheelStep(\(dir));")
                return nil
            }
            pagingState.lastGestureHorizontal = false
            return event
        }

        // 3) 触控板 / 精确手势（phase 非空）。轨迹阶段只放行/丢弃，不逐事件调用 JS。
        if phase.contains(.began) {
            pagingState.tracking = true
            // C3：NSEvent.timestamp 是自系统启动以来的秒（单调时基）；elapsed 用 ended-began 的秒差×1000，
            // 不再把 Date() 墙钟与 event.timestamp 混减。
            pagingState.gestureStartAt = event.timestamp
            pagingState.classified = false
            pagingState.horizontal = false
            pagingState.sentBegin = false
            // 未分类期净累计：.began 的非零 delta 也计入（Minor c）
            pagingState.dxAcc = dx
            pagingState.dyAcc = dy
            // 2027-01-01 翻页重构任务 0（仪表，不改判定）：手势开始时记录激活态/键窗口/分页开关，供真机日志归因。
            lgDebugLog("paging gesture began active=\(NSApp.isActive) key=\(win.isKeyWindow) enabled=\(overlayPagingEnabled)")
            return event   // 不再按 lock 吞 began
        }

        guard phase.contains(.changed) || phase.contains(.ended) || phase.contains(.cancelled) else {
            return event   // mayBegin 等预备阶段：忽略
        }

        // 轴分类：未分类期净累计 dxAcc/dyAcc；判横/判纵后本手势不改判（先竖后横列已知边界，按纵向处理）。
        if !pagingState.classified {
            pagingState.dxAcc += dx
            pagingState.dyAcc += dy
            let axis = LauncherModule.classifyAxis(dxAcc: pagingState.dxAcc, dyAcc: pagingState.dyAcc)
            if axis != .unknown {
                pagingState.classified = true
                pagingState.horizontal = (axis == .horizontal)
                if pagingState.horizontal {
                    pagingState.lastGestureHorizontal = true
                    if !pagingState.sentBegin {
                        pagingState.sentBegin = true
                        evalOverlayPagingJS("window.__lpGestureBegin && window.__lpGestureBegin();")
                    }
                }
            }
        } else if pagingState.horizontal {
            // 分类后：横向手势只累计横向分量；纵向手势不累计（不改判）
            pagingState.dxAcc += dx
        }
        if !pagingState.classified || !pagingState.horizontal {
            // 未分类 / 纵向：整段放行给 WebKit（不调 Begin/End、不翻页）；ended/cancelled 时复位本段状态
            if phase.contains(.ended) || phase.contains(.cancelled) {
                pagingState.resetGesture()
                pagingState.lastGestureHorizontal = false   // Minor b：未分类/纵向结束复位惯性归属
            }
            return event
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            let cancelled = phase.contains(.cancelled)
            let dir = pagingState.dxAcc > 0 ? 1 : (pagingState.dxAcc < 0 ? -1 : 0)
            let dxText = String(format: "%.3f", Double(pagingState.dxAcc))
            let cancelledText = cancelled ? "true" : "false"
            let locked = pagingState.lock
            // C3：elapsedMs = (ended.timestamp − began.timestamp) × 1000；NSEvent.timestamp 单位是秒（TimeInterval），
            // 单调时基，不混用 Date()；不再依赖首个横向 changed 的 __lpGestureBegin 时刻。
            let elapsedMs = LauncherModule.gestureElapsedMs(began: pagingState.gestureStartAt, ended: event.timestamp)
            let elapsedText = String(format: "%.0f", elapsedMs)
            // 复位本次手势（保留 lastGestureHorizontal 供随后 momentum 流丢弃）
            pagingState.resetGesture()
            // 2027-01-01 诊断（48 号评审 4.3）：仅记录 ended 时刻/方向/累计位移/耗时，不改判定与返回值
            lgDebugLog("paging gesture ended dir=\(dir) dx=\(dxText) cancelled=\(cancelledText) elapsedMs=\(elapsedText) locked=\(locked)")
            evalOverlayPagingJS("window.__lpGestureEnd && window.__lpGestureEnd(\(dir), \(dxText), \(cancelledText), \(elapsedText));")
            // 不再本地锁/吞 ended：放行给 WebKit（delta≈0）；随后 momentum 由 lastGestureHorizontal 丢弃。
            // 动画期的锁由 JS pagingState(locked=true/false) 上报维护，native 不再用它吞相位事件。
            return event
        }

        // changed（已判横）：不再按 lock 吞；Begin 已在首次判横时发过一次 → 放行给 WebKit 原生跟手
        return event
    }

    // MARK: - 浮层消息桥（launcherBridge）

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // 2027-01-01 翻页重构任务 0（仪表）：JS 侧翻页诊断回传，仅调试开关打开时写盘；在任何 action 处理之前拦截，不进 handle(action:)。
        if message.name == "launcherBridge", let body = message.body as? [String: Any],
           (body["action"] as? String) == "pagingLog" {
            if lgDebugLogEnabled { lgDebugLog("pagingLog " + ((body["text"] as? String) ?? "")) }
            return
        }
        // 启动台搜索框的输入焦点上报（独立浮层 WKWebView）：聚焦时热键不触发、字符正常输入。
        if message.name == "launcherBridge", let body = message.body as? [String: Any],
           (body["action"] as? String) == "setTextInputFocus" {
            HotkeyCenter.shared.setWebTextInputFocused((body["focused"] as? Bool) ?? false, source: "launcher")
            return
        }
        // 方案 C：网页上报「混合分页是否启用 / 动画是否锁定 / 目标页」——原生只缓存，不反向阻塞。
        if message.name == "launcherBridge", let body = message.body as? [String: Any],
           (body["action"] as? String) == "pagingState" {
            overlayPagingEnabled = (body["enabled"] as? Bool) ?? false
            if (body["locked"] as? Bool) == false {
                pagingState.lock = false
                pagingState.lockUntil = 0
            }
            pagingState.pendingTarget = (body["target"] as? NSNumber)?.intValue
            lgDebugLog("pagingState enabled=\(overlayPagingEnabled) locked=\((body["locked"] as? Bool) ?? false) target=\(String(describing: pagingState.pendingTarget))")
            return
        }
        guard message.name == "launcherBridge",
              let body = message.body as? [String: Any],
              let idNum = (body["__rid"] ?? body["id"]) as? NSNumber,
              let action = body["action"] as? String else { return }
        lgDebugLog("bridge action=\(action)" + (action == "launcher.debugClick" ? " m=" + String(describing: body["m"] ?? "") : ""))
        let id = idNum.intValue
        var params: [String: Any] = [:]
        for (k, v) in body where k != "__rid" && k != "action" { params[k] = v }
        params["_fromOverlay"] = true
        let handled = handle(action: action, params: params) { [weak self] resp in
            self?.deliverOverlayReply(id: id, resp: resp)
        }
        if !handled {
            deliverOverlayReply(id: id, resp: ["ok": false, "msg": "未知动作：" + action])
        }
    }

    private func deliverOverlayReply(id: Int, resp: [String: Any]) {
        let work = { [weak self] in
            guard let self = self, let wv = self.overlayWebView else { return }
            guard JSONSerialization.isValidJSONObject(resp),
                  let data = try? JSONSerialization.data(withJSONObject: resp, options: []) else { return }
            let b64 = data.base64EncodedString()
            let js = "window.__launcherCallback && window.__launcherCallback(\(id), '\(b64)');"
            wv.evaluateJavaScript(js, completionHandler: nil)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: - WKNavigationDelegate / NSWindowDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === overlayWebView else { return }
        overlayReady = true
        // 2027-01-01 翻页重构任务 0（仪表）：仅在原生调试日志开关打开时打开 JS 诊断开关（JS 才会经 launcherBridge 回传 pagingLog）。
        if lgDebugLogEnabled {
            webView.evaluateJavaScript("window.__lpPagingDebugLog && window.__lpPagingDebugLog(true)", completionHandler: nil)
        }
        if overlayWindow?.isVisible == true {
            if let s = overlayWindow?.screen ?? overlayTargetScreen() { applyOverlayInsets(for: s) }
            refreshOverlay()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === overlayWindow else { return }
        // 辅助让位路径（主路径是 didActivateApplicationNotification）：用户点了别的应用 / 打开了被启动的
        // 应用时，失 key 后很快确认仍非 key 就立即收起（不等淡出）；留一点余量避免激活过程中的瞬时 resign。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self, !self.captureHold, let win = self.overlayWindow, win.isVisible, !win.isKeyWindow else { return }
            if Date().timeIntervalSince1970 - self.shownAt < 0.3 { return }
            self.dismissOverlayImmediately()
        }
    }

    private func registerLauncherHotKey() {
        // 启动台快捷键统一由 HotkeyCenter 管理（可在工具箱里改，被占用时自动重试接管）。
        HotkeyCenter.shared.setHandler(id: "launcher") { [weak self] in
            self?.toggleOverlay()
        }
    }

    // MARK: - 独立程序坞入口 / 外部打开请求

    /// 监听独立「流光启动台」程序坞入口的点击，以及主窗口内的打开请求。
    private func registerLauncherOpenObserver() {
        guard launcherOpenObserver == nil else { return }
        launcherOpenObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.trafficboard.launcher.open"),
            object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                if Thread.isMainThread { self.toggleOverlay() }
                else { DispatchQueue.main.async { self.toggleOverlay() } }
            }
    }

    /// 方案 A：监听前台应用切换（必须用 NSWorkspace.shared.notificationCenter，官方文档要求）。
    /// 别的 App 被激活 → 立即收起启动台，让目标 App 的窗口浮到最前；同时注册本 App 失活兜底。
    private func registerWorkspaceActivationObserver() {
        if workspaceActivateObserver == nil {
            workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil, queue: .main) { [weak self] note in
                    guard let self = self,
                          let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    self.otherAppDidActivate(app)
                }
        }
        if appResignActiveObserver == nil {
            appResignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil, queue: .main) { [weak self] _ in
                    guard let self = self, !self.captureHold, self.overlayWindow?.isVisible == true else { return }
                    self.dismissOverlayImmediately()
                }
        }
        if spaceChangeObserver == nil {
            spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil, queue: .main) { [weak self] _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.applyActivationPolicy() }
                }
        }
        // 2026-12-31 16:46 用户实测：启动台开着时点 Dock 图标打不开应用（LaunchOS 可以）。
        // 根因：变体 B 下启动台不激活本 App → 当前活跃 App（例如 DSH）仍是前台；点它自己的 Dock 图标
        // 系统不会再发 didActivateApplicationNotification（活跃 App 没变）→ 我们的 otherAppDidActivate
        // 收不到 → 启动台不收起，把目标 App 的窗口盖住，看起来就是“点了没反应”。
        // Dock(20)/菜单栏(24) 层级高于启动台(19)，点击会落在它们身上；用全局鼠标按下监听：
        // 点在「可见区(visibleFrame)之外」= Dock 或菜单栏带 → 立刻收起启动台，让这次点击照常生效。
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self, let win = self.overlayWindow, win.isVisible, !self.captureHold else { return }
                    // 2026-12-31 17:04 用户实测：从顶部菜单栏「启动台」项点开要按两次。
                    // 原因：点菜单栏状态项时先来 mouseDown → 本监听把刚显示的启动台收起 → mouseUp 时
                    // statusItemClicked 的 toggleOverlay 又把它重新打开（第一次点击等于白点）。
                    // 处理：① 打开后 0.35s 内的点击不收起；② 点在本 App 菜单栏状态项上的不收起，交给 toggleOverlay。
                    if Date().timeIntervalSince1970 - self.shownAt < 0.35 { return }
                    let p = NSEvent.mouseLocation
                    let inVisible = NSScreen.screens.contains { $0.visibleFrame.contains(p) }
                    if inVisible { return }
                    if let btn = self.statusItem?.button, let bw = btn.window {
                        let sr = bw.convertToScreen(btn.convert(btn.bounds, to: nil))
                        if sr.insetBy(dx: -6, dy: -6).contains(p) { return }
                    }
                    self.dismissOverlayImmediately()
                }
            }
        }
    }

    private func unregisterWorkspaceActivationObserver() {
        if let ob = workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(ob)
            workspaceActivateObserver = nil
        }
        if let ob = appResignActiveObserver {
            NotificationCenter.default.removeObserver(ob)
            appResignActiveObserver = nil
        }
        if let ob = spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(ob)
            spaceChangeObserver = nil
        }
        if let m = outsideClickMonitor {
            NSEvent.removeMonitor(m)
            outsideClickMonitor = nil
        }
    }

    /// 新激活的应用不是流光拾账自己、也不是独立启动台 helper（com.trafficboard.launcherentry）时立即让位。
    private func otherAppDidActivate(_ app: NSRunningApplication) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.otherAppDidActivate(app) }
            return
        }
        guard !captureHold else { return }
        guard let win = overlayWindow, win.isVisible else { return }
        lgDebugLog("otherAppDidActivate name=\(app.localizedName ?? "?") pid=\(app.processIdentifier) bid=\(app.bundleIdentifier ?? "nil") selfpid=\(ProcessInfo.processInfo.processIdentifier) selfbid=\(Bundle.main.bundleIdentifier ?? "nil")")
        // 2026-12-31 15:07 实测：本 App 原本是 active 的 regular，showOverlay 把策略降为 accessory 时，
        // 系统会把激活权移交给上一个活跃 App（这里通知里是 DeepSeek Harness），我们刚打开的启动台
        // 被这条通知当成「别的 App 被激活」立刻 dismissOverlayImmediately 收起 —— 表现为 Esc 关闭后
        // 再按 ⌥Space 打不开。切换后 0.35s 内的这条通知是移交噪声：忽略并把自己重新激活回来。
        let sinceShown = Date().timeIntervalSince1970 - shownAt
        if sinceShown >= 0 && sinceShown < 0.35 {
            lgDebugLog("otherAppDidActivate ignored (policy handover transient \(String(format: "%.3f", sinceShown))s)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self = self, let w = self.overlayWindow, w.isVisible else { return }
                w.orderFrontRegardless()
                w.makeKey()
            }
            return
        }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
        let bid = app.bundleIdentifier ?? ""
        if bid == Bundle.main.bundleIdentifier || bid == "com.trafficboard.launcherentry" { return }
        dismissOverlayImmediately()
    }

    /// 随主程序启动独立启动台入口 App：它常驻程序坞，有自己的图标与名称，点它打开浮层。
    private func launchDockEntryApp() {
        guard !helperLaunched else { return }
        let path = Bundle.main.bundlePath + "/Contents/Library/Helpers/流光启动台.app"
        guard FileManager.default.fileExists(atPath: path) else { return }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.trafficboard.launcherentry").first,
           !running.isTerminated {
            helperLaunched = true
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false          // 只亮出程序坞图标，不抢当前窗口焦点
        helperLaunched = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: cfg) { [weak self] app, _ in
            if app == nil {
                DispatchQueue.main.async { self?.helperLaunched = false }
            }
        }
    }

    // MARK: - FeatureModule

    func startup() {
        let work = { [weak self] in
            guard let self = self, !self.started else { return }
            self.started = true
            if self.originalPolicy == nil { self.originalPolicy = NSApp.activationPolicy() }
            _ = self.snapshotState() // 预加载 launcher.json
            self.pruneIconDiskCache()
            self.applyActivationPolicy()
            // 菜单栏「启动台」入口由独立的 流光启动台.app 提供（主程序启动时拉起它）。
            self.registerLauncherOpenObserver()
            self.registerWorkspaceActivationObserver()
            self.launchDockEntryApp()
            // 全局快捷键 ⌥Space：打开/收起全屏启动台（与 LaunchOS 一致）
            self.registerLauncherHotKey()
            // 预生成启动台背景（真实壁纸模糊+色标），首次打开无需等待
            if let s = self.overlayTargetScreen() { self.scheduleOverlayBackground(for: s) }
            // 换壁纸轮询：变化后强制重建（旧图先留着，新图成功才替换；失败回退旧图/效果视图）
            self.startOverlayBgWatcher()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func shutdown() {
        let work = { [weak self] in
            guard let self = self else { return }
            if let ob = self.launcherOpenObserver {
                DistributedNotificationCenter.default().removeObserver(ob)
                self.launcherOpenObserver = nil
            }
            self.unregisterWorkspaceActivationObserver()
            self.overlayBgPollTimer?.invalidate()
            self.overlayBgPollTimer = nil
            self.overlayBgGeneration += 1  // 使在飞背景任务失效
            self.overlayBgPendingKey = ""
            self.removeStatusItem()
            self.teardownOverlay()
            if let orig = self.originalPolicy {
                self.originalPolicy = nil
                _ = NSApp.setActivationPolicy(orig)
            }
            self.started = false
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// 点 Dock 图标时由主代理在 AppDelegate 的 applicationShouldHandleReopen 里调用。
    func reopenFromDock() {
        if Thread.isMainThread { showOverlay() }
        else { DispatchQueue.main.async { self.showOverlay() } }
    }
}

/// 方案 C 原生手势状态（仅主线程访问；monitor 回调与事件处理都在主线程）。
private struct LauncherPagingState {
    var tracking = false              // 当前手势（began…ended/cancelled）跟踪中
    var gestureStartAt: TimeInterval = 0 // 当前手势 .began 时刻（event.timestamp，秒，单调时基；ended/cancelled 时算 elapsedMs 传 JS）
    var classified = false            // 横/纵已判定
    var horizontal = false            // 本次手势为横向
    var sentBegin = false             // 已通知 JS __lpGestureBegin
    var dxAcc: CGFloat = 0            // 累计横向 scrollingDeltaX
    var dyAcc: CGFloat = 0
    var lastGestureHorizontal = false // 上一手势为横向（用于丢弃随后的 momentum 流）
    var lock = false                  // JS 动画进行中（原生本地锁，不等 JS 回报立即生效，带超时兜底）
    var lockUntil: TimeInterval = 0
    var wheelCooldownUntil: TimeInterval = 0 // 无 phase 的鼠标横向滚轮冷却
    var pendingTarget: Int? = nil     // JS 上报的当前目标页（仅缓存）

    mutating func resetGesture() {
        tracking = false
        gestureStartAt = 0
        classified = false
        horizontal = false
        sentBegin = false
        dxAcc = 0
        dyAcc = 0
    }
}

func makeLauncherModule() -> FeatureModule {
    LauncherModule.shared
}


/// 启动台调试日志开关：**默认关闭**（2027-01-01 P1 修复：交付构建默认静默，不写文件；@autoclosure 让关闭时
/// 调用点参数零求值——不再每次 mouseDown/Up/策略切换构造字符串、不再做 Thread.callStackSymbols 等开销）。
/// 仍可主动开启排查：启动前设置环境变量 `LIUGUANG_LAUNCHER_DEBUG_LOG=1`，日志仍写 /tmp/launcher_click_debug.log。
/// 注意：翻页调试日志 PAGING_DEBUG_LOG / __lpPagingDebugLog 是另一套机制，行为未改。
private let lgDebugLogEnabled: Bool = ProcessInfo.processInfo.environment["LIUGUANG_LAUNCHER_DEBUG_LOG"] == "1"

/// 临时调试日志（启动台点击/策略排查用，仅调试会话按需开启；交付构建默认静默零开销）。
func lgDebugLog(_ s: @autoclosure () -> String) {
    guard lgDebugLogEnabled else { return }
    let p = "/tmp/launcher_click_debug.log"
    let line = "\(Date().timeIntervalSince1970) \(s())\n"
    if let d = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: p), let fh = FileHandle(forWritingAtPath: p) {
            fh.seekToEndOfFile(); fh.write(d); fh.closeFile()
        } else { try? d.write(to: URL(fileURLWithPath: p)) }
    }
}
