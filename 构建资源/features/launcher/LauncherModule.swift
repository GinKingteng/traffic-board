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

    /// 无边框窗口默认不能成为 key window，这里放开；Esc 由窗口取消操作与本地事件监听兜底。
    private final class OverlayWindow: NSWindow {
        var onEscape: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        override func cancelOperation(_ sender: Any?) { onEscape?() }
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

    // 菜单栏图标
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var launcherOpenObserver: NSObjectProtocol?
    private var helperLaunched = false

    private var originalPolicy: NSApplication.ActivationPolicy?
    private var started = false

    override init() {
        super.init()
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
        guard action.hasPrefix("launcher.") else { return false }
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                _ = self?.handle(action: action, params: params, reply: reply)
            }
            return true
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
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if let error = error {
                        reply(["ok": false, "msg": self.lgText("打开失败：", "Failed to open: ") + error.localizedDescription])
                        return
                    }
                    self.recordRecent(path: url.path)
                    reply(["ok": true, "msg": self.lgText("已打开 ", "Opened ") + name, "path": url.path])
                    if fromOverlay { self.hideOverlay() }
                }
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

    /// Dock 图标偏好开启、或浮层可见时需要 regular；否则恢复主应用原本的 accessory。
    private func applyActivationPolicy() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.applyActivationPolicy() }
            return
        }
        let target: NSApplication.ActivationPolicy = (prefShowDock() || isOverlayVisible) ? .regular : .accessory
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

    private func repositionOverlay() {
        guard let win = overlayWindow, let f = overlayTargetScreen()?.frame else { return }
        if win.frame != f { win.setFrame(f, display: true) }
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
            return
        }
        if !force, let img = overlayBgImage, info.key == overlayBgKey {
            overlayBgView?.layer?.contents = img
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
            "bgViewHasContents": overlayBgView?.layer?.contents != nil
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
        let win = OverlayWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        // 对齐 LaunchOS 实机：整屏盖住菜单栏(24)与程序坞(20)。用 .screenSaver 级别（1000），
        // 高于菜单栏/程序坞/普通窗口；collectionBehavior 仍保持所有 Space 可用、全屏附属。
        win.level = .screenSaver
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

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "launcherBridge")
        let wv = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: config)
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

    private func showOverlay() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showOverlay() }
            return
        }
        if overlayWindow == nil { buildOverlayWindow() }
        guard let win = overlayWindow else { return }
        repositionOverlay()
        if let s = overlayTargetScreen() { scheduleOverlayBackground(for: s) }
        // 浮层显示期间强制 regular，保证 App 被激活、浮层置前
        if NSApp.activationPolicy() != .regular { _ = NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        // 打开：窗口 alpha 0→1（.15s easeOut）与网页内容 is-open（.18s 淡入+微缩放）同时进行
        overlayFadeGeneration += 1
        let gen = overlayFadeGeneration
        let restartFade = !win.isVisible || overlayFadingOut || win.alphaValue < 0.99
        overlayFadingOut = false
        if restartFade { win.alphaValue = 0 }
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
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
        overlayReady = false
        overlayFadeGeneration += 1
        overlayFadingOut = false
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "launcher")
    }

    // MARK: - 浮层消息桥（launcherBridge）

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // 启动台搜索框的输入焦点上报（独立浮层 WKWebView）：聚焦时热键不触发、字符正常输入。
        if message.name == "launcherBridge", let body = message.body as? [String: Any],
           (body["action"] as? String) == "setTextInputFocus" {
            HotkeyCenter.shared.setWebTextInputFocused((body["focused"] as? Bool) ?? false, source: "launcher")
            return
        }
        guard message.name == "launcherBridge",
              let body = message.body as? [String: Any],
              let idNum = (body["__rid"] ?? body["id"]) as? NSNumber,
              let action = body["action"] as? String else { return }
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
        if overlayWindow?.isVisible == true { refreshOverlay() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === overlayWindow else { return }
        // 用户点了别的应用 / 打开了被启动的应用：浮层自动收起（留一点余量避免激活过程中的瞬时 resign）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self = self, let win = self.overlayWindow, win.isVisible, !win.isKeyWindow else { return }
            if Date().timeIntervalSince1970 - self.shownAt < 0.3 { return }
            self.hideOverlay()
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

func makeLauncherModule() -> FeatureModule {
    LauncherModule.shared
}
