import Foundation
import AppKit
import Darwin

/// 实时网速模块。
/// - 原生侧每 1 秒用 getifaddrs 读取 AF_LINK 计数器（只统计 en*/pdp_ip*，排除 lo0/utun 等，避免重复计算）；
/// - 可选在系统菜单栏创建本模块自己的 NSStatusItem，显示紧凑速率（↑12K ↓1.2M），点击弹出小菜单；
/// - 看板前端通过 netspeed.get 每秒轮询（页面隐藏时前端停止轮询，但原生采集继续）。
final class NetSpeedModule: NSObject, FeatureModule, NSMenuDelegate {
    static let shared = NetSpeedModule()

    var id: String { "netspeed" }

    // MARK: - 常量
    private let sampleInterval: TimeInterval = 1.0
    private let historyLimit = 60
    private let prefsFileName = "prefs.json"

    // MARK: - 采集状态（lock 保护）
    private let lock = NSLock()
    private var up: Double = 0
    private var down: Double = 0
    private var totalUp: Double = 0
    private var totalDown: Double = 0
    private var history: [[String: Any]] = []
    private var updatedAt: Int = 0
    private var interfaceName: String = ""
    private var activeInterfaces: [String] = []
    private var available: Bool = false
    private var lastSampleAt: TimeInterval = 0
    private var previousCounters: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var baselineSet = false

    // MARK: - 偏好与菜单栏 UI（仅主线程访问）
    private var showInMenuBar = true
    private var prefsLoaded = false
    private var started = false
    private var statusItemScheduled = false
    private var timer: Timer?
    private var statusItem: NSStatusItem?
    private var menu: NSMenu?
    private var headerItem: NSMenuItem?
    private var openItem: NSMenuItem?
    private var toggleItem: NSMenuItem?
    private var quitItem: NSMenuItem?

    // MARK: - 生命周期

    func startup() {
        ensureStarted()
    }

    func shutdown() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.shutdown() }
            return
        }
        timer?.invalidate()
        timer = nil
        removeStatusItem()
        started = false
    }

    private func ensureStarted() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.ensureStarted() }
            return
        }
        if started { return }
        started = true
        loadPrefsIfNeeded()
        if showInMenuBar { createStatusItem() }
        // 先采一次基线，随后每秒一次
        sample()
        let t = Timer(timeInterval: sampleInterval, repeats: true) { [weak self] _ in
            self?.sample()
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: - 偏好

    private func prefsPath() -> String {
        return featureDataDir("netspeed") + "/" + prefsFileName
    }

    private func loadPrefsIfNeeded() {
        guard !prefsLoaded else { return }
        prefsLoaded = true
        var want = true
        if let data = try? Data(contentsOf: URL(fileURLWithPath: prefsPath())),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let v = Self.boolValue(obj["showInMenuBar"]) {
            want = v
        }
        showInMenuBar = want
    }

    @discardableResult
    private func persistPrefs() -> Bool {
        let obj: [String: Any] = [
            "showInMenuBar": showInMenuBar,
            "updatedAt": Int(Date().timeIntervalSince1970)
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                                      options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        do {
            try FileManager.default.createDirectory(atPath: featureDataDir("netspeed"),
                                                    withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: prefsPath()), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    // MARK: - 菜单栏状态项

    private func createStatusItem() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.createStatusItem() }
            return
        }
        loadPrefsIfNeeded()
        if statusItem != nil || statusItemScheduled { return }
        statusItemScheduled = true
        StatusItemQueue.schedule { [weak self] in
            guard let self = self else { return }
            self.statusItemScheduled = false
            guard self.showInMenuBar, self.statusItem == nil else { return }
            self.makeStatusItemNow()
        }
    }

    private func makeStatusItemNow() {
        // 固定宽度：网速读数刷新不再挤动相邻菜单栏项；等宽数字减少视觉抖动。
        let item = NSStatusBar.system.statusItem(withLength: 96)
        let m = NSMenu(title: "netspeed")
        m.delegate = self
        m.autoenablesItems = false
        buildMenuItems(m)
        item.menu = m
        if let btn = item.button {
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            btn.imagePosition = .noImage
            btn.title = compactTitle()
            btn.toolTip = tooltipText()
            btn.setAccessibilityLabel(L("实时网速", "Live Network Speed"))
        }
        statusItem = item
        menu = m
    }

    private func removeStatusItem() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.removeStatusItem() }
            return
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
        menu = nil
        headerItem = nil
        openItem = nil
        toggleItem = nil
        quitItem = nil
    }

    private func buildMenuItems(_ m: NSMenu) {
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.isEnabled = false
        m.addItem(header)
        m.addItem(.separator())

        let open = NSMenuItem(title: "", action: #selector(openMainWindowAction), keyEquivalent: "")
        open.target = self
        m.addItem(open)

        let toggle = NSMenuItem(title: "", action: #selector(toggleMenuBarAction), keyEquivalent: "")
        toggle.target = self
        m.addItem(toggle)

        m.addItem(.separator())
        let quit = NSMenuItem(title: "", action: #selector(quitAction), keyEquivalent: "")
        quit.target = self
        m.addItem(quit)

        headerItem = header
        openItem = open
        toggleItem = toggle
        quitItem = quit
        refreshMenuTexts()
    }

    private func refreshMenuTexts() {
        let upNow = currentValues().up
        let downNow = currentValues().down
        let zh = currentLanguage().hasPrefix("zh")
        if zh {
            headerItem?.title = "实时网速  ↑\(compactRate(upNow))  ↓\(compactRate(downNow))"
        } else {
            headerItem?.title = "Live Speed  ↑\(compactRate(upNow))  ↓\(compactRate(downNow))"
        }
        openItem?.title = L("打开流光拾账主窗口", "Open Dashboard")
        toggleItem?.title = L("隐藏菜单栏网速", "Hide Menu Bar Speed")
        toggleItem?.state = .on
        quitItem?.title = L("退出流光拾账", "Quit")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshMenuTexts()
    }

    @objc private func openMainWindowAction() {
        openMainWindow()
    }

    @objc private func toggleMenuBarAction() {
        // 菜单只在状态项可见时可打开，因此这里永远是「隐藏」
        applyShowInMenuBar(false)
        loadPrefsIfNeeded()
        showInMenuBar = false
        _ = persistPrefs()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    /// 打开主窗口：优先调用 AppDelegate 的 showWindow（main.swift 中 @objc 暴露），
    /// 不直接依赖全局 delegate 符号；失败时退化为激活应用并前置主窗口。
    private func openMainWindow() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.openMainWindow() }
            return
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let sel = Selector(("showWindow"))
        if let d = NSApp.delegate as? NSObject, d.responds(to: sel) {
            _ = d.perform(sel)
            return
        }
        // 兜底：找第一个带标题栏的普通窗口前置
        if let w = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && $0.canBecomeKey }) {
            w.makeKeyAndOrderFront(nil)
        }
    }

    private func applyShowInMenuBar(_ show: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.applyShowInMenuBar(show) }
            return
        }
        loadPrefsIfNeeded()
        showInMenuBar = show
        if show {
            createStatusItem()
        } else {
            removeStatusItem()
        }
        refreshStatusBar()
    }

    // MARK: - 每秒采样

    private func sample() {
        let now = Date().timeIntervalSince1970
        guard let snap = readLinkCounters() else {
            // getifaddrs 失败：速率归零并标记不可用，不修改累计
            lock.lock()
            up = 0
            down = 0
            available = false
            updatedAt = Int(now)
            if baselineSet {
                appendHistoryLocked(t: Int(now), up: 0, down: 0)
            }
            lock.unlock()
            refreshStatusBar()
            return
        }

        lock.lock()
        let hadBaseline = baselineSet
        var newUp = 0.0
        var newDown = 0.0
        var perInterface: [(name: String, delta: UInt64)] = []
        if hadBaseline {
            let dt = max(0.15, min(10.0, now - lastSampleAt))
            var totalRx = 0.0
            var totalTx = 0.0
            for (name, cur) in snap.counters {
                guard let prev = previousCounters[name] else { continue }
                let drx = UInt64(wrapDelta(prev.rx, cur.rx))
                let dtx = UInt64(wrapDelta(prev.tx, cur.tx))
                totalRx += Double(drx)
                totalTx += Double(dtx)
                perInterface.append((name, drx + dtx))
            }
            newUp = totalTx / dt
            newDown = totalRx / dt
            totalUp += totalTx
            totalDown += totalRx
        }
        previousCounters = snap.counters
        baselineSet = true
        lastSampleAt = now
        available = true
        up = newUp
        down = newDown
        updatedAt = Int(now)
        activeInterfaces = snap.names

        // 主网卡：本秒增量最大的接口；没有增量时优先 en0，再退回第一个活动接口
        perInterface.sort { a, b in
            if a.delta != b.delta { return a.delta > b.delta }
            return a.name < b.name
        }
        var primary = ""
        if let top = perInterface.first(where: { $0.delta > 0 }) {
            primary = top.name
        } else if snap.names.contains("en0") {
            primary = "en0"
        } else {
            primary = snap.names.first ?? ""
        }
        interfaceName = primary

        // 首帧（仅建立基线）不写入趋势，避免出现假 0 点
        if hadBaseline {
            appendHistoryLocked(t: Int(now), up: newUp, down: newDown)
        }
        lock.unlock()
        refreshStatusBar()
    }

    private struct LinkSample {
        var counters: [String: (rx: UInt32, tx: UInt32)]
        var names: [String]
    }

    /// 只统计 en*/pdp_ip*（Wi-Fi、有线、USB 网卡、蜂窝），排除 lo0、utun 等虚拟接口，避免重复计算。
    private func isCountedInterface(_ name: String) -> Bool {
        return name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private func readLinkCounters() -> LinkSample? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var counters: [String: (rx: UInt32, tx: UInt32)] = [:]
        var names: [String] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let ifa = cur.pointee
            defer { ptr = ifa.ifa_next }
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let dataPtr = ifa.ifa_data else { continue }
            let name = String(cString: ifa.ifa_name)
            guard isCountedInterface(name) else { continue }
            // 只统计已启用（UP）的接口；down 时不读取，避免旧计数造成跳变
            guard (ifa.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            counters[name] = (data.ifi_ibytes, data.ifi_obytes)
            if !names.contains(name) { names.append(name) }
        }
        return LinkSample(counters: counters, names: names.sorted())
    }

    /// 接口计数器是 32 位（约 4GB 回绕）。用无符号回绕差值；接近 2^32 或单秒超过 1GB 视为接口重置，不计入。
    private func wrapDelta(_ old: UInt32, _ new: UInt32) -> UInt32 {
        let delta = new &- old
        if delta > 1_000_000_000 { return 0 }
        return delta
    }

    private func appendHistoryLocked(t: Int, up upV: Double, down downV: Double) {
        history.append([
            "t": t,
            "up": (upV * 100).rounded() / 100,
            "down": (downV * 100).rounded() / 100
        ])
        if history.count > historyLimit {
            history.removeFirst(history.count - historyLimit)
        }
    }

    private func currentValues() -> (up: Double, down: Double, totalUp: Double, totalDown: Double, iface: String, updatedAt: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (up, down, totalUp, totalDown, interfaceName, updatedAt)
    }

    // MARK: - 状态栏刷新

    private func refreshStatusBar() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.refreshStatusBar() }
            return
        }
        let v = currentValues()
        guard let btn = statusItem?.button else { return }
        let title = "↑\(compactRate(v.up)) ↓\(compactRate(v.down))"
        if btn.title != title { btn.title = title }
        let tip = tooltipText()
        if btn.toolTip != tip { btn.toolTip = tip }
    }

    private func compactTitle() -> String {
        let v = currentValues()
        return "↑\(compactRate(v.up)) ↓\(compactRate(v.down))"
    }

    private func tooltipText() -> String {
        let v = currentValues()
        let zh = currentLanguage().hasPrefix("zh")
        let iface = v.iface.isEmpty ? (zh ? "无活动网卡" : "No active interface") : v.iface
        if zh {
            return "实时网速\n上传 \(rateText(v.up)) · 下载 \(rateText(v.down))\n本次运行累计：↑\(bytesText(v.totalUp))  ↓\(bytesText(v.totalDown))\n网卡：\(iface)"
        }
        return "Live Network Speed\nUpload \(rateText(v.up)) · Download \(rateText(v.down))\nSession totals: ↑\(bytesText(v.totalUp))  ↓\(bytesText(v.totalDown))\nInterface: \(iface)"
    }


    // MARK: - 文案/格式化

    private func L(_ zh: String, _ en: String) -> String {
        return currentLanguage().hasPrefix("zh") ? zh : en
    }

    private func compactRate(_ bps: Double) -> String {
        let v = max(0, bps)
        if v < 1024 { return "\(Int(v.rounded()))B" }
        let k = v / 1024
        if k < 1024 { return compactNumber(k) + "K" }
        let m = k / 1024
        if m < 1024 { return compactNumber(m) + "M" }
        let g = m / 1024
        if g < 1024 { return compactNumber(g) + "G" }
        return compactNumber(g / 1024) + "T"
    }

    private func compactNumber(_ x: Double) -> String {
        if x < 9.95 { return String(format: "%.1f", x) }
        return String(format: "%.0f", x)
    }

    private func rateText(_ bps: Double) -> String {
        return bytesText(bps) + "/s"
    }

    private func bytesText(_ bytes: Double) -> String {
        let v = max(0, bytes)
        if v < 1024 { return "\(Int(v.rounded())) B" }
        let k = v / 1024
        if k < 1024 { return numText(k) + " KB" }
        let m = k / 1024
        if m < 1024 { return numText(m) + " MB" }
        let g = m / 1024
        if g < 1024 { return numText(g) + " GB" }
        return numText(g / 1024) + " TB"
    }

    private func numText(_ x: Double) -> String {
        if x >= 100 { return String(format: "%.0f", x) }
        if x >= 10 { return String(format: "%.1f", x) }
        return String(format: "%.2f", x)
    }

    // MARK: - 动作

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        guard action.hasPrefix("netspeed.") else { return false }
        switch action {
        case "netspeed.get":
            DispatchQueue.main.async {
                self.ensureStarted()
                reply(featureReply(self.snapshot()))
            }
            return true

        case "netspeed.getPrefs":
            DispatchQueue.main.async {
                self.ensureStarted()
                reply(["ok": true, "showInMenuBar": self.showInMenuBar])
            }
            return true

        case "netspeed.setPrefs":
            guard let want = Self.boolValue(params["showInMenuBar"]) else {
                DispatchQueue.main.async {
                    reply(["ok": false, "showInMenuBar": self.showInMenuBar,
                           "msg": self.L("参数 showInMenuBar 无效", "Invalid parameter showInMenuBar")])
                }
                return true
            }
            DispatchQueue.main.async {
                self.ensureStarted()
                self.applyShowInMenuBar(want)
                let saved = self.persistPrefs()
                if saved {
                    reply(["ok": true, "showInMenuBar": self.showInMenuBar])
                } else {
                    reply(["ok": false, "showInMenuBar": self.showInMenuBar,
                           "msg": self.L("偏好已切换，但保存失败", "Preference applied but failed to save")])
                }
            }
            return true

        case "netspeed.reset":
            DispatchQueue.main.async {
                self.ensureStarted()
                self.lock.lock()
                self.up = 0
                self.down = 0
                self.totalUp = 0
                self.totalDown = 0
                self.history.removeAll()
                self.updatedAt = Int(Date().timeIntervalSince1970)
                self.lock.unlock()
                self.refreshStatusBar()
                reply(["ok": true])
            }
            return true

        default:
            DispatchQueue.main.async {
                reply(["ok": false,
                       "msg": self.L("不支持的操作：\(action)", "Unsupported action: \(action)")])
            }
            return true
        }
    }

    private func snapshot() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return [
            "up": up,
            "down": down,
            "totalUp": totalUp,
            "totalDown": totalDown,
            "history": history,
            "interface": interfaceName,
            "interfaces": activeInterfaces,
            "available": available,
            "updatedAt": updatedAt,
            "historyLimit": historyLimit
        ]
    }
}

func makeNetSpeedModule() -> FeatureModule {
    return NetSpeedModule.shared
}
