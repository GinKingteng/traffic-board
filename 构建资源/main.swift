import Cocoa
import WebKit
import Darwin
import CoreImage
import ImageIO
import CoreGraphics
import Security
import IOBluetooth
import IOKit
import Carbon

// 0.10.x：睡眠时关闭蓝牙。这两个是 IOBluetooth 的私有偏好接口（Bluesnooze 同样如此调用），
// 用 @_silgen_name 直接声明，避免额外改编译参数。
@_silgen_name("IOBluetoothPreferenceGetControllerPowerState")
func lgBluetoothPowerGet() -> Int32
@_silgen_name("IOBluetoothPreferenceSetControllerPowerState")
func lgBluetoothPowerSet(_ state: Int32)

let kVersion = "1.2.2"
let kLabel = "com.liuliangkanban.app"
let kHome = NSHomeDirectory()
// 0.10.0：数据目录可用环境变量覆盖（测试隔离用；正常启动不设置）
let kSupport = ProcessInfo.processInfo.environment["LIUGUANG_DATA_DIR"]
    ?? (kHome + "/Library/Application Support/流量看板")
let kDB = kSupport + "/流量记录.db"
let kHTML = kSupport + "/看板.html"
let kCSV = kSupport + "/流量明细.csv"
let kNativeLog = kSupport + "/原生日志.log"
let kPlist = kHome + "/Library/LaunchAgents/" + kLabel + ".plist"
let kOffFlag = kSupport + "/autostart-off"
// 0.9.65：渠道标识统一一处；官网已支持 https
let kChannel = "liuguang"
let kSite = "https://www.jianqingteng.com/qingtengfang"
// 检查更新：接口与下载页集中在这一处，站点契约变化时只改这里
let kUpdateAPI = kSite + "/api/apps?platform=macos&slug=" + kChannel + "&c=" + kChannel
let kDownloadPage = kSite + "/app/" + kChannel + "?c=" + kChannel
let kOfficialSite = kSite + "/?c=" + kChannel
// 联网检查更新开关（默认开：只在用户点「检查更新」时联网，不自动检查）
let kUpdatePrefKey = "liuguang.updateCheckEnabled"
let kUsagePrefKey = "liuguang.usageEnabled"
let kLangPrefKey = "liuguang.language"
// 睡眠时关闭蓝牙（默认关；只在系统进入睡眠时临时关闭，唤醒恢复）
let kBluetoothSleepPrefKey = "liuguang.bluetoothOffOnSleep"   // 旧开关（兼容迁移用）
let kBluetoothOffModeKey = "liuguang.bluetoothOffMode"        // lid / sleep / never

/// macOS 27 上连续在同一轮 RunLoop 里创建多个 NSStatusItem 会拿到重叠位置，
/// 被其它图标或刘海挡住（窗口存在但看不见）。这里统一排队，间隔 0.45 秒创建。
enum StatusItemQueue {
    private static var pending: [() -> Void] = []
    private static var running = false
    private static var lastCreated = Date.distantPast

    static func noteCreated() { lastCreated = Date() }

    static func schedule(_ work: @escaping () -> Void) {
        DispatchQueue.main.async {
            pending.append(work)
            if !running { running = true; pump() }
        }
    }

    private static func pump() {
        guard !pending.isEmpty else { running = false; return }
        let wait = 0.6 - Date().timeIntervalSince(lastCreated)
        if wait > 0.02 {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { pump() }
            return
        }
        let work = pending.removeFirst()
        work()
        lastCreated = Date()
        pump()
    }
}

// 0.10.0：偏好域。App 与 monitor.py 默认用 com.trafficboard.app；测试可用 LIUGUANG_PREF_SUITE 隔离
let kPrefSuite = ProcessInfo.processInfo.environment["LIUGUANG_PREF_SUITE"] ?? "com.trafficboard.app"
let kPrefs: UserDefaults = UserDefaults(suiteName: kPrefSuite) ?? .standard
// v2.6 文件互传：共享目录放在「下载」里，访达一眼能看到；状态文件供 App 与服务端同步
let kShareDir = kHome + "/Downloads/流光拾账-互传"
let kShareState = kSupport + "/文件互传状态.json"
// v2.6.7：「移除 / 清空」只改这份清单，绝不移动、重命名、删除共享文件夹里的文件。
// Mac 端与 Python HTTP 服务共用同一份 JSON，字段与键规则必须保持一致。
let kShareHidden = kSupport + "/不显示清单.json"
// v2.6.4 按需放行：本 App 临时收起的后台服务清单
let kManaged = kSupport + "/按需放行.json"

// ==================== 0.10.0：界面语言（zh-CN / en-US，与 monitor.py / template.html 共用 i18n/*.json） ====================
/// 资源目录：优先 TRAFFICBOARD_RES（测试/构建），否则 Bundle 资源目录
let kResDir: String = {
    if let e = ProcessInfo.processInfo.environment["TRAFFICBOARD_RES"], !e.isEmpty { return e }
    return Bundle.main.resourcePath ?? ""
}()

func normalizeLang(_ raw: String) -> String {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).stripQuotes().lowercased()
    if s.hasPrefix("zh") { return "zh-CN" }
    if s.hasPrefix("en") { return "en-US" }
    return ""
}
extension String {
    func stripQuotes() -> String { trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
}
func systemLanguage() -> String {
    for l in Locale.preferredLanguages {
        let n = normalizeLang(l)
        if !n.isEmpty { return n }
    }
    return "zh-CN"
}
func languagePreference() -> String {
    let raw = kPrefs.string(forKey: kLangPrefKey) ?? "system"
    return ["system", "zh-CN", "en-US"].contains(raw) ? raw : "system"
}
func currentLanguage() -> String {
    if let e = ProcessInfo.processInfo.environment["LIUGUANG_LANG"], !e.isEmpty {
        let n = normalizeLang(e)
        if !n.isEmpty { return n }
    }
    let p = languagePreference()
    if p == "system" { return systemLanguage() }
    return p
}
private let i18nCacheLock = NSLock()
private var swiftDictCache: [String: [String: String]] = [:]
func swiftDict(_ lang: String) -> [String: String] {
    i18nCacheLock.lock(); defer { i18nCacheLock.unlock() }
    if let d = swiftDictCache[lang] { return d }
    var d: [String: String] = [:]
    let path = kResDir + "/i18n/" + lang + ".json"
    if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       let sw = obj["swift"] as? [String: String] {
        d = sw
    }
    swiftDictCache[lang] = d
    return d
}
/// Swift 原生界面（菜单/状态栏/面板/错误提示）的翻译；缺词条回退中文，再回退 key。
func tr(_ key: String, _ args: [String] = []) -> String {
    let d = swiftDict(currentLanguage())
    let fb = swiftDict("zh-CN")
    var s = d[key] ?? fb[key] ?? key
    for (i, a) in args.enumerated() {
        s = s.replacingOccurrences(of: "{\(i)}", with: a)
    }
    return s
}
/// 解码失败时的兜底 JSON 错误串
func jsonErrString(_ msg: String) -> String {
    if let d = try? JSONSerialization.data(withJSONObject: ["ok": false, "msg": msg], options: []),
       let s = String(data: d, encoding: .utf8) { return s }
    return "{\"ok\":false}"
}

// 0.9.62：共享文件缩略图。ImageIO 直接读原图生成小图，HEIC / JPG / PNG 都支持，
// 不用 QuickLook 的异步回调、不 spawn 外部命令。缓存按「名字+大小+修改时间」，
// 文件换了自然会重新生成；写进 App 数据目录，网页用相对路径就能读到。
let kShareThumbDir = kSupport + "/文件缩略图"
private let kThumbRelDir = "文件缩略图"
private let kThumbExts: Set<String> = [
    "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp"]

private func thumbKey(_ name: String, _ size: Int64, _ mtime: Int64) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for b in "\(name)|\(size)|\(mtime)".utf8 {
        h = (h ^ UInt64(b)) &* 0x100000001b3
    }
    return String(format: "%016llx", h)
}

private func thumbRelPath(_ name: String, _ size: Int64, _ mtime: Int64) -> String? {
    guard kThumbExts.contains((name as NSString).pathExtension.lowercased()) else { return nil }
    return kThumbRelDir + "/" + thumbKey(name, size, mtime) + ".jpg"
}

/// 生成一张缩略图，已有缓存直接返回。只在后台队列调用，不占主线程。
private func makeShareThumb(name: String, fullPath: String,
                            size: Int64, mtime: Int64) -> String? {
    guard let rel = thumbRelPath(name, size, mtime) else { return nil }
    let dest = (kSupport as NSString).appendingPathComponent(rel)
    if FileManager.default.fileExists(atPath: dest) { return rel }
    try? FileManager.default.createDirectory(atPath: kShareThumbDir,
                                             withIntermediateDirectories: true)
    guard let src = CGImageSourceCreateWithURL(
            URL(fileURLWithPath: fullPath) as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 128,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
        return nil
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let data = rep.representation(using: .jpeg,
                                        properties: [.compressionFactor: 0.72]) else { return nil }
    try? data.write(to: URL(fileURLWithPath: dest), options: .atomic)
    return FileManager.default.fileExists(atPath: dest) ? rel : nil
}

// 0.9.6：中文右键菜单。WKWebView 在 macOS 上没有公开的自定义右键委托方法
// （contextMenuItemsForElement 只属于旧 WebView），但右键菜单打开前一定会
// 经过 willOpenMenu —— 在这里把英文默认菜单整体换成中文精简版：
// 拷贝/全选走 responder chain（target 为 nil，送达 WebKit 内部文本视图），
// 刷新直接指回自身；不再出现 Look Up / Translate / Speech 等英文项。
final class BoardWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
        let isEN = currentLanguage().hasPrefix("en")
        // 输入框的右键菜单要有剪切/复制/粘贴/全选；以前只有复制/全选，右键没法粘贴。
        // 这些走 responder chain（target = nil）送到 WKWebView 内部文本视图执行。
        let cutItem = NSMenuItem(title: isEN ? "Cut" : "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "")
        cutItem.target = nil
        let copyItem = NSMenuItem(title: tr("context.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "")
        copyItem.target = nil
        let pasteItem = NSMenuItem(title: isEN ? "Paste" : "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        pasteItem.target = nil
        let allItem = NSMenuItem(title: tr("context.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        allItem.target = nil
        let reloadItem = NSMenuItem(title: tr("context.reload"), action: #selector(BoardWebView.boardReload), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(cutItem)
        menu.addItem(copyItem)
        menu.addItem(pasteItem)
        menu.addItem(allItem)
        menu.addItem(.separator())
        menu.addItem(reloadItem)
    }

    @objc func boardReload() { reload() }
}

// 跨线程传值小容器（管道读取线程写、调用线程读，由 DispatchGroup 保证先后）
private final class Box<T> {
    var v: T
    init(_ v: T) { self.v = v }
}

private let nativeLogLock = NSLock()

/// 原生侧日志：只记采集子进程的退出码 / 超时 / 耗时 / stderr（不含用户数据），
/// 写进 App 数据目录的「原生日志.log」，方便排查采样停摆。
private func nativeLog(_ msg: String) {
    let fm = FileManager.default
    try? fm.createDirectory(atPath: kSupport, withIntermediateDirectories: true)
    if let a = try? fm.attributesOfItem(atPath: kNativeLog),
       let sz = (a[.size] as? NSNumber)?.intValue, sz > 1_000_000 {
        try? fm.removeItem(atPath: kNativeLog)   // 超过 1MB 清掉重记，避免无限增长
    }
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = df.string(from: Date()) + " " + msg + "\n"
    nativeLogLock.lock()
    defer { nativeLogLock.unlock() }
    if let h = FileHandle(forWritingAtPath: kNativeLog) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        h.closeFile()
    } else {
        try? line.write(toFile: kNativeLog, atomically: true, encoding: .utf8)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var statusItem: NSStatusItem!
    var calendarStatusItem: NSStatusItem?
    var quickMenuStatusItem: NSStatusItem?
    var window: NSWindow!
    var webView: WKWebView!
    var timer: Timer?
    var tickCount = 0
    // 当前停在哪个标签页；每次重载看板都要把它带回去
    var currentTab = "traffic"
    // 0.9.60：停在软件监控页时攒下的重载，等离开这一页再补，别打断正在看的位置
    var pendingReload = false
    // 用户点了看板页「立即刷新」：等这一轮采完、页面更新完，再恢复按钮并提示「已刷新」
    var pendingUserRefresh = false
    // 0.9.64：一次采样还没跑完时，别被「窗口刚露出来」再叠一次
    var isRefreshing = false
    var refreshStartedAt = Date.distantPast
    // 0.9.63：左键直接开面板，右键只留一个退出口；状态与开关都搬进「设置」页
    var statusMenu: NSMenu!
    // 由 App 自己拉起的常驻子进程；退出时一定停掉，不留后台服务
    var shareProc: Process?
    var shareURL = ""
    var shareToken = ""
    var sharePort = 0
    // 互传启动改为异步：点击后立刻返回「正在启动」，前端每 300ms 轮询；子进程的 stdout/stderr
    // 读回来解析真实失败原因（例如端口全被占用），不再只给一句「服务尚未就绪」。
    var shareStarting = false
    var shareStartAt: Date?
    var shareLastError = ""
    var shareOutBuf = ""
    var shareOutPipe: Pipe?
    // 0.9.67：可重建。采样队列若真的卡住，看门狗换一条新队列继续跑，不再依赖重启。
    var worker = DispatchQueue(label: "com.liuliangkanban.worker", qos: .background)
    var workerGeneration = 0
    // 动作单独一条队列：系统授权窗口可能要等用户输密码，不能挡住 20 秒采样
    let actionQueue = DispatchQueue(label: "com.liuliangkanban.actions", qos: .userInitiated)
    // 自动放行单独一条队列：绝不能被「等用户输入管理员密码」的电源操作挡住
    let releaseQueue = DispatchQueue(label: "com.liuliangkanban.release", qos: .userInitiated)
    var launchObserver: NSObjectProtocol?
    var appWatcher: Timer?
    var lastAppSet: Set<String> = []
    // 0.10.0：匿名使用统计（延迟上报，不阻塞界面）
    var usage: UsageStats!
    // 使用统计 v2：系统睡眠 / 锁屏标记，避免唤醒后屏幕还锁着就误开活跃区间
    var usageSystemAsleep = false
    var usageScreenIsLocked = false
    var pendingDoneSignal = DispatchSemaphore(value: 0)
    // 0.9.67：防并发采样。一次 refresh 最长 = 3 次 runOnce（20 + 75 + 20 秒，各带硬超时），
    // 留足余量；超过这个阈值视为卡死，重建 worker，避免两个 sample 进程同时写库。
    let refreshStaleLimit: TimeInterval = 200

    var res: String {
        if let e = ProcessInfo.processInfo.environment["TRAFFICBOARD_RES"], !e.isEmpty { return e }
        return Bundle.main.resourcePath ?? ""
    }
    var script: String { res + "/monitor.py" }
    var exePath: String { Bundle.main.bundlePath + "/Contents/MacOS/TrafficBoard" }

    /// 子进程环境：数据目录、资源目录、语言与偏好域（测试隔离友好）
    private func childEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TRAFFICBOARD_RES"] = res
        env["TRAFFICBOARD_APP"] = Bundle.main.bundlePath
        env["TRAFFICBOARD_DATA_DIR"] = kSupport
        env["LIUGUANG_LANG"] = currentLanguage()
        env["LIUGUANG_PREF_DOMAIN"] = kPrefSuite
        return env
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        usage = UsageStats(dataDir: kSupport, version: kVersion, prefs: kPrefs,
                           localeProvider: { currentLanguage() })
        // 使用统计 v2：launch 事件入队（上报异步，不阻塞启动与界面）；延迟那次只是兜底
        usage.launch()
        setupMainMenu()
        setupStatusItem()
        setupWindow()
        applyMenuBarVisibility()
        startClamshellWatcher()
        registerQuickPanelHotKey()
        QuickSwitches.shared.startup()
        FeatureRouter.shared.setup()
        setupQuickBarItems()
        // 0.9.64：窗口整晚关着、或者被挪到别的桌面时，页面会停在几小时前。
        // 只要它重新露出来 / 被点中，就先看数据旧不旧，旧了立刻补采一次。
        NotificationCenter.default.addObserver(
            self, selector: #selector(boardBecameActive),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(boardBecameActive),
            name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(boardBecameActive),
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        // 使用统计 v2：窗口 / 应用 / 系统锁屏与睡眠只做「状态通知」，采集、计时与队列都在原生 UsageStats
        let wnc = NotificationCenter.default
        wnc.addObserver(self, selector: #selector(usageWindowWillClose), name: NSWindow.willCloseNotification, object: window)
        wnc.addObserver(self, selector: #selector(usageWindowWillMiniaturize), name: NSWindow.willMiniaturizeNotification, object: window)
        wnc.addObserver(self, selector: #selector(usageWindowDidDeminiaturize), name: NSWindow.didDeminiaturizeNotification, object: window)
        wnc.addObserver(self, selector: #selector(usageAppHidden), name: NSApplication.didHideNotification, object: nil)
        wnc.addObserver(self, selector: #selector(usageAppUnhidden), name: NSApplication.didUnhideNotification, object: nil)
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(usageSystemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(usageSystemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(bluetoothSleepWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(bluetoothSleepDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(usageScreensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(usageScreensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(usageSessionResigned), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(usageSessionBecameActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(usageScreenDidLock), name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(usageScreenDidUnlock), name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
        // 0.9.65：启动时不再自动写登录项 plist。用户可能已在「系统设置 → 登录项」
        // 里关掉了自启，这里再写回等于把系统设置覆盖掉。只在用户主动点击开启时才写。
        reapOrphanShare()   // 上次强退可能留下占端口的互传子进程
        // 上次若是强退 / 崩溃，可能留下「服务被收起、看板却不在了」的半残状态。
        // 启动先把上次代管的全部放回；正常退出时清单本就是空的，这里是空操作。
        releaseQueue.async { _ = self.runAction("restoreManaged", payload: [:]) }
        setupReleaseWatchers()
        refresh()
        // 0.9.65：采样定时器加进 .common 模式。默认模式在 NSSavePanel / 菜单等
        // 模态循环里不触发，会导致 20 秒采样被暂停。.common 在模态期间也照常跑。
        let sampleTimer = Timer(timeInterval: 20, target: self,
                                selector: #selector(tick),
                                userInfo: nil, repeats: true)
        RunLoop.main.add(sampleTimer, forMode: .common)
        timer = sampleTimer
        // 0.10.0：匿名使用统计 —— 启动完成后延迟 2.5 秒再入队并上报，绝不阻塞启动/菜单栏/窗口
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.usage.launch()
        }
        // 仅测试用：LIUGUANG_SELFTEST=/abs/report.json（或 --selftest <path>）才在启动后跑应用内自检；
        // 普通启动（无此环境变量/参数）零变化。
        SelfTest.shared.scheduleStartIfRequested()
        // 启动只驻留菜单栏，不自动弹窗口；点菜单栏图标才打开
    }

    // MARK: - v2.6.4 按需放行
    // 用户自己双击软件图标时，把它被「收工」临时收起的后台服务立刻放回：
    // 不弹密码、不用提前报备、不用手动点「恢复服务」。
    private func hasManagedItems() -> Bool {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: kManaged)),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let items = o["items"] as? [Any] else { return false }
        return !items.isEmpty
    }

    private func currentAppSet() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
    }

    private func releaseNow(payload: [String: Any]) {
        releaseQueue.async {
            _ = self.runAction("releaseServices", payload: payload)
        }
    }

    private func setupReleaseWatchers() {
        // ① 系统一广播「有 App 启动」就立刻放行。不依赖 userInfo 的键名，
        //    由 Python 用 lsappinfo / pgrep 自己判断是哪个软件启动了。
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if self.hasManagedItems() { self.releaseNow(payload: [:]) }
        }
        // ② 命令行启动 / 通知漏掉的兜底：4 秒比对一次运行中的 App 集合，
        //    只有集合变化且确实有代管服务时才起一次 Python，平时零开销。
        lastAppSet = currentAppSet()
        let watcher = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let now = self.currentAppSet()
            if now != self.lastAppSet {
                self.lastAppSet = now
                if self.hasManagedItems() { self.releaseNow(payload: [:]) }
            }
        }
        RunLoop.main.add(watcher, forMode: .common)
        appWatcher = watcher
    }

    // 关掉窗口不退出：菜单栏图标继续在，采集继续跑
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // 点击「流光拾账」自己的 Dock 图标 = 打开/回到看板主窗口。
    // 启动台有独立的程序坞入口（流光启动台.app），不会再占用主应用的 Dock 图标。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 极端退出路径（睡眠/合盖期间被终止）兜底：别把蓝牙留在「被我们关掉」的状态
        restoreBluetoothIfTurnedOffByUs()
        clamshellTimer?.invalidate()
        clamshellTimer = nil
        FeatureRouter.shared.shutdown()
        QuickSwitches.shared.shutdown()
        // 使用统计 v2：退出前写 active_end(quit) + exit 并同步等待本次 flush（有时限，不无限阻塞）
        usage?.recordExit()
        timer?.invalidate()
        appWatcher?.invalidate()
        if let obs = launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        stopShare()
        // 退出（任何一条路径，含注销/关机）= 把代理的进程识别开关还原成看板进来时的样子
        _ = runOnce("stop")
        // 退出看板就把临时收起的服务全部放回：
        // 绝不留「看板已经不在了、服务却还是停的」这种半残状态。
        _ = runAction("restoreManaged", payload: [:])
    }

    // 退出入口在「设置」页或菜单栏右键；系统关机、卸载脚本发的终止事件仍正常放行。
    // 关闭/退出 = 取消丢弃：编辑器里未保存的标注不再阻挡退出，也不弹任何确认或保存面板。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        return .terminateNow
    }

    // MARK: - 最小主菜单（只留关窗；没有「退出」项，⌘Q 不会退出）
    func setupMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        // 故意不放「退出」项：⌘Q 不生效，退出只能走设置页或菜单栏右键
        appMenu.addItem(withTitle: tr("menu.about"),
                        action: #selector(showAbout),
                        keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.addItem(withTitle: tr("menu.official"),
                        action: #selector(openOfficialSite), keyEquivalent: "")
        appMenu.items.last?.target = self
        appItem.submenu = appMenu

        // 顶层「启动台」菜单：菜单栏空间被系统菜单项占满时，状态栏图标可能被系统隐藏，
        // 这个菜单在流光拾账处于前台时始终可见，保证菜单栏里一定找得到启动台入口。
        let isEN = currentLanguage().hasPrefix("en")
        // 编辑菜单：WKWebView 的 ⌘X/⌘C/⌘V/⌘A/⌘Z 需要主菜单里的标准编辑项才能可靠路由到第一响应者。
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: isEN ? "Edit" : "编辑")
        func addEditItem(_ title: String, _ sel: Selector, _ key: String,
                         _ mods: NSEvent.ModifierFlags = [.command]) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods
            it.target = nil
            editMenu.addItem(it)
        }
        addEditItem(isEN ? "Undo" : "撤销", Selector(("undo:")), "z")
        addEditItem(isEN ? "Redo" : "重做", Selector(("redo:")), "z", [.command, .shift])
        editMenu.addItem(.separator())
        addEditItem(isEN ? "Cut" : "剪切", Selector(("cut:")), "x")
        addEditItem(isEN ? "Copy" : "复制", Selector(("copy:")), "c")
        addEditItem(isEN ? "Paste" : "粘贴", Selector(("paste:")), "v")
        addEditItem(isEN ? "Select All" : "全选", Selector(("selectAll:")), "a")
        editItem.submenu = editMenu

        let launcherItem = NSMenuItem()
        main.addItem(launcherItem)
        let launcherMenu = NSMenu(title: isEN ? "Launcher" : "启动台")
        let openLauncher = NSMenuItem(title: (isEN ? "Open Launcher" : "打开启动台") + "  " + HotkeyCenter.shared.label(for: "launcher"),
                                      action: #selector(openLauncherFromMainMenu), keyEquivalent: "")
        openLauncher.target = self
        launcherMenu.addItem(openLauncher)
        launcherItem.submenu = launcherMenu

        let winItem = NSMenuItem()
        main.addItem(winItem)
        let winMenu = NSMenu(title: tr("menu.window"))
        winMenu.addItem(withTitle: tr("menu.closeWindow"),
                        action: #selector(NSWindow.performClose(_:)),
                        keyEquivalent: "w")
        winMenu.addItem(withTitle: tr("menu.openDashboard"),
                        action: #selector(showWindow), keyEquivalent: "o")
        winMenu.items.last?.target = self
        winItem.submenu = winMenu

        NSApp.mainMenu = main
        NSApp.windowsMenu = winMenu
    }

    // MARK: - 菜单栏
    func setupStatusItem() {
        // 固定宽度：流量读数刷新时不再挤动相邻菜单栏项（之前 variableLength 会随数值变宽/变窄）。
        statusItem = NSStatusBar.system.statusItem(withLength: 92)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "arrow.up.arrow.down.circle.fill",
                                 accessibilityDescription: tr("status.loading")) {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "⇅"
            }
            // 0.9.63：左键直接开面板，不再先弹一层菜单。状态、开关、维护入口
            // 全部搬进「设置」页；右键只留退出，守住「关窗不退出」这条约定。
            btn.toolTip = tr("status.tooltip")
            // MB-01：固定可读名称（tooltip 保留）；读数更新时在下方同步带当前读数。
            btn.setAccessibilityLabel(tr("status.ax.traffic"))
            btn.title = " " + tr("status.reading")
            btn.target = self
            btn.action = #selector(statusBarClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        buildStatusMenu()
        applyMenuBarVisibility()
        StatusItemQueue.noteCreated()
    }

    /// 独立的「日历」「流光菜单」两个状态栏图标（与浮引的顶部习惯一致）。
    private func makeIconBarItem(symbol: String, label: String, action: Selector) -> NSStatusItem? {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let btn = item.button else { return item }
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        img?.isTemplate = true
        btn.image = img
        btn.imagePosition = .imageOnly
        btn.toolTip = label
        btn.setAccessibilityLabel(label)
        btn.target = self
        btn.action = action
        btn.sendAction(on: [.leftMouseUp])
        return item
    }

    private var calendarScheduled = false
    private var quickMenuScheduled = false

    private func setupQuickBarItems() {
        if calendarStatusItem == nil && !calendarScheduled {
            calendarScheduled = true
            StatusItemQueue.schedule { [weak self] in
                guard let self = self else { return }
                self.calendarScheduled = false
                if self.calendarStatusItem == nil {
                    self.calendarStatusItem = self.makeIconBarItem(symbol: "calendar", label: "日历（点击打开）", action: #selector(self.calendarStatusClicked(_:)))
                }
                self.applyMenuBarVisibility()
            }
        }
        if quickMenuStatusItem == nil && !quickMenuScheduled {
            quickMenuScheduled = true
            StatusItemQueue.schedule { [weak self] in
                guard let self = self else { return }
                self.quickMenuScheduled = false
                if self.quickMenuStatusItem == nil {
                    self.quickMenuStatusItem = self.makeIconBarItem(symbol: "ellipsis.circle", label: "流光菜单（启动台 / 截图 / 录屏 / 剪贴板 / 翻译）", action: #selector(self.quickMenuStatusClicked(_:)))
                }
                self.applyMenuBarVisibility()
            }
        }
        applyMenuBarVisibility()
    }

    // MARK: - 菜单栏显示开关（默认全部显示）

    private func menuBarPref(_ key: String) -> Bool {
        if kPrefs.object(forKey: key) == nil { return true }
        return kPrefs.bool(forKey: key)
    }

    private func applyMenuBarVisibility() {
        statusItem?.isVisible = menuBarPref("liuguang.menubar.showTraffic")
        calendarStatusItem?.isVisible = menuBarPref("liuguang.menubar.showCalendar")
        quickMenuStatusItem?.isVisible = menuBarPref("liuguang.menubar.showQuickMenu")
    }

    private func menuBarPrefsPayload() -> [String: Any] {
        return ["ok": true,
                "traffic": menuBarPref("liuguang.menubar.showTraffic"),
                "calendar": menuBarPref("liuguang.menubar.showCalendar"),
                "quickmenu": menuBarPref("liuguang.menubar.showQuickMenu")]
    }

    private func setMenuBarPrefAction(_ payload: [String: Any]) -> String {
        guard let key = payload["key"] as? String else {
            return jsonReply(["ok": false, "msg": tr("err.unknownAction")])
        }
        let prefKey: String
        switch key {
        case "traffic": prefKey = "liuguang.menubar.showTraffic"
        case "calendar": prefKey = "liuguang.menubar.showCalendar"
        case "quickmenu": prefKey = "liuguang.menubar.showQuickMenu"
        default: return jsonReply(["ok": false, "msg": tr("err.unknownAction")])
        }
        let on: Bool
        if let b = payload["on"] as? Bool { on = b }
        else if let n = payload["on"] as? NSNumber { on = n.boolValue }
        else { on = true }
        kPrefs.set(on, forKey: prefKey)
        kPrefs.synchronize()
        applyMenuBarVisibility()
        return jsonReply(menuBarPrefsPayload())
    }

    private func hubAnchor() -> NSView? {
        if let b = calendarStatusItem?.button, b.window?.isVisible == true { return b }
        if let b = quickMenuStatusItem?.button, b.window?.isVisible == true { return b }
        if let b = statusItem?.button, b.window?.isVisible == true { return b }
        return nil   // 菜单栏图标都关了：MenuBarHub 会用屏幕顶部的透明锚点
    }

    @objc private func calendarStatusClicked(_ sender: Any?) {
        MenuBarHub.shared.toggle(tab: "calendar", anchor: (sender as? NSStatusBarButton) ?? hubAnchor())
    }

    @objc private func quickMenuStatusClicked(_ sender: Any?) {
        guard let item = quickMenuStatusItem else { return }
        buildStatusMenu()
        item.menu = statusMenu
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func registerQuickPanelHotKey() {
        // 快捷面板快捷键统一由 HotkeyCenter 管理（可在工具箱里改，被占用时自动重试接管）。
        HotkeyCenter.shared.setHandler(id: "quickpanel") { [weak self] in
            guard let self = self else { return }
            // ⌥F 不指定页签：回到上次停留的页签（菜单里的日历/剪贴板/翻译入口仍按指定页打开）。
            MenuBarHub.shared.toggle(tab: "", anchor: self.hubAnchor())
        }
    }

    /// 菜单栏右键菜单：快捷面板（日历/剪贴板/翻译）+ 启动台 + 截图/录屏 + 主窗口 + 退出。
    private func buildStatusMenu() {
        let menu = NSMenu()
        let en = currentLanguage().hasPrefix("en")
        func add(_ title: String, _ sel: Selector) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            menu.addItem(it)
        }
        let hc = HotkeyCenter.shared
        add((en ? "Launcher" : "启动台") + "  " + hc.label(for: "launcher"), #selector(openLauncherFromMainMenu))
        add((en ? "Calendar…" : "日历…") + "  " + hc.label(for: "quickpanel"), #selector(openQuickCalendar))
        add(en ? "Clipboard…" : "剪贴板…", #selector(openQuickClipboard))
        add(en ? "Translate…" : "翻译…", #selector(openQuickTranslate))
        menu.addItem(.separator())
        add((en ? "Screenshot" : "区域截图") + "  " + hc.label(for: "capture.region"), #selector(menuQuickScreenshot))
        add((en ? "Long Capture" : "长截图") + "  " + hc.label(for: "capture.long"), #selector(menuQuickLong))
        add((en ? "Start/Stop Recording" : "开始/停止录屏") + "  " + hc.label(for: "recorder"), #selector(menuToggleRecording))
        menu.addItem(.separator())
        add(en ? "Open Dashboard" : "打开看板主窗口", #selector(menuOpenDashboard))
        add(tr("status.quit"), #selector(quitApp))
        statusMenu = menu
        // 顶层「启动台」菜单里的文字也跟着当前快捷键走（快捷键可在工具箱里改）。
        if let mm = NSApp.mainMenu {
            for item in mm.items {
                let name = item.submenu?.title ?? ""
                if name == "启动台" || name == "Launcher", let first = item.submenu?.items.first {
                    first.title = (en ? "Open Launcher" : "打开启动台") + "  " + hc.label(for: "launcher")
                }
            }
        }
    }

    private func openQuickPanel(_ tab: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MenuBarHub.shared.show(tab: tab, anchor: self?.hubAnchor())
        }
    }
    @objc private func openQuickCalendar() { openQuickPanel("calendar") }
    @objc private func openQuickClipboard() { openQuickPanel("clipboard") }
    @objc private func openQuickTranslate() { openQuickPanel("translate") }
    @objc private func menuQuickScreenshot() {
        _ = FeatureRouter.shared.handleAction("capture.quick", params: ["mode": "region"]) { _ in }
    }
    @objc private func menuQuickLong() {
        _ = FeatureRouter.shared.handleAction("capture.quick", params: ["mode": "long"]) { _ in }
    }
    @objc private func menuToggleRecording() {
        _ = FeatureRouter.shared.handleAction("recorder.toggle", params: [:]) { _ in }
    }
    @objc private func menuOpenDashboard() { showWindow() }

    @objc func openLauncherFromMainMenu() {
        FeatureRouter.shared.reopenFromDock()
    }

    @objc func statusBarClicked(_ sender: Any) {
        guard let btn = statusItem.button else { return }
        if let e = NSApp.currentEvent, e.type == .rightMouseUp {
            NSMenu.popUpContextMenu(statusMenu, with: e, for: btn)
        } else {
            showWindow()
        }
    }

    // MARK: - 原生窗口（WKWebView 嵌在 AppKit 窗口里，不是浏览器标签页）
    func setupWindow() {
        let rect = NSRect(x: 0, y: 0, width: 1180, height: 900)
        window = NSWindow(contentRect: rect,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = tr("window.title")
        window.minSize = NSSize(width: 800, height: 560)
        window.isReleasedWhenClosed = false
        window.center()
        // 关闭重开 / 退出重启后记住上次位置与尺寸；首次启动仍从默认尺寸开始。
        window.setFrameAutosaveName("LiuguangMainWindow")
        // v2.5：注册网页 → 原生的消息桥，让看板按钮能调用本机白名单动作
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "tbBridge")
        // 0.9.6：右键菜单中文。WKWebView 在 macOS 上没有提供自定义右键菜单的
        // 公开委托方法（contextMenuItemsForElement 只存在于旧 WebView），但右键
        // 菜单打开前一定会经过 willOpenMenu —— 在这里把英文默认菜单整体换成中文精简版。
        webView = BoardWebView(frame: NSRect(x: 0, y: 0, width: rect.width, height: rect.height),
                               configuration: config)
        webView.autoresizingMask = [.width, .height]
        window.contentView = webView
    }

    // 正常软件的入口：界面不显示裸路径，想找数据由菜单在访达里定位
    @objc func showAbout() {
        let credits = NSAttributedString(string: tr("about.credits"),
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        let opts: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: tr("about.appName"),
            .applicationVersion: kVersion,
            .credits: credits
        ]
        NSApp.orderFrontStandardAboutPanel(options: opts)
    }

    @objc func openOfficialSite() {
        guard let url = URL(string: kOfficialSite), NSWorkspace.shared.open(url) else {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = tr("about.officialSite")
            a.informativeText = tr("open.fail") + kOfficialSite
            a.runModal()
            return
        }
    }

    @objc func openDataFolder() {
        if FileManager.default.fileExists(atPath: kDB) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: kDB)])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: kSupport))
        }
    }

    @objc func showWindow() {
        let wasVisible = window.isVisible
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // 使用统计 v2：用户亲手打开 / 切回窗口 = 活跃区间开始（重复通知无副作用）
        usageSystemAsleep = false
        usageScreenIsLocked = false
        usage?.launch()
        usage?.becameVisible(reason: wasVisible ? "foreground" : "open")
        loadHTML()
        // 0.9.64：先把旧页面换上去，但立刻检查它是不是几小时前的；
        // 是就当场补采，采完再重载，不让「菜单栏是今天、窗口是昨天」挂在那儿。
        refreshIfStale()
        // 窗口刚立起来时 occlusion 状态可能还没更新，半秒后再看一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshIfStale()
        }
    }

    func loadHTML() {
        guard FileManager.default.fileExists(atPath: kHTML) else { return }
        let url = URL(fileURLWithPath: kHTML)
        // 采集每 60 秒会重载一次页面。把当前标签放在 URL fragment 上，
        // 网页启动时读 location.hash 恢复，就不会被拽回看板首页。
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.fragment = currentTab
        let page = comps?.url ?? url
        webView.loadFileURL(page, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    // MARK: - 采集：由 App 自己的定时器驱动，退出即停止，没有隐藏守护进程
    @objc func tick() {
        // 0.9.67：看门狗。runOnce 已经保证有界，但万一采样队列仍然卡住（或旧版留下的
        // 卡死任务），超时后重建队列重新开始，数据不会无限期停在昨天。
        if isRefreshing && Date().timeIntervalSince(refreshStartedAt) > refreshStaleLimit {
            nativeLog("采样卡住超过 \(Int(refreshStaleLimit))s，重建采样队列")
            workerGeneration += 1
            isRefreshing = false
            worker = DispatchQueue(label: "com.liuliangkanban.worker.\(workerGeneration)",
                                   qos: .background)
        }
        refresh()
        // ③ 最后一层兜底：任何漏掉的信号，20 秒内一定补上
        if hasManagedItems() { releaseNow(payload: [:]) }
    }
    @objc func refreshFromMenu() { pendingUserRefresh = true; refresh(force: true) }

    // 采样每 20 秒一次；但页面只在窗口可见时每 3 次采样（约 60 秒）重载一次，
    // 避免加密采集后网页频繁刷新，打断正在看的标签页 / 滚动位置 / 展开的明细。
    // 0.9：把「现在有哪些 App 在跑、哪个在前台、它们的中文名」交给采集器。
    // 这样 nettop 的 pid 能归回用户装的软件，而不是甩一个截断进程名。
    private func appContextSnapshot() -> [String: Any] {
        let ws = NSWorkspace.shared
        var apps: [String: [String: Any]] = [:]
        var bundles: [String] = []
        var names: [String: String] = [:]
        for app in ws.runningApplications {
            let pid = String(app.processIdentifier)
            let bundle = app.bundleIdentifier ?? ""
            let name = app.localizedName ?? ""
            apps[pid] = ["name": name, "bundle": bundle,
                         "path": app.bundleURL?.path ?? "",
                         "policy": app.activationPolicy.rawValue]
            if !bundle.isEmpty {
                bundles.append(bundle)
                if !name.isEmpty { names[bundle] = name }
            }
        }
        return ["frontPid": ws.frontmostApplication?.processIdentifier ?? 0,
                "apps": apps, "bundles": bundles, "names": names]
    }

    private func writeAppContext(_ ctx: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: ctx, options: []) else { return }
        let p = kSupport + "/应用上下文.json"
        try? data.write(to: URL(fileURLWithPath: p), options: .atomic)
    }

    // 0.9.61：菜单栏标题只认 brief 给的那一个数，不在别处另算一遍
    private func applyBrief(_ s: String) {
        let parts = s.split(separator: "|", omittingEmptySubsequences: false)
        if let first = parts.first, !first.isEmpty {
            statusItem.button?.title = " " + String(first)
        } else {
            statusItem.button?.title = " " + tr("status.loading")
        }
    }

    // 0.9.64：看板 HTML 多久没重写了。窗口关一夜，它就是几小时前的。
    private func htmlAge() -> TimeInterval {
        guard let a = try? FileManager.default.attributesOfItem(atPath: kHTML),
              let d = a[.modificationDate] as? Date else { return 86400 }
        return -d.timeIntervalSinceNow
    }

    @objc func boardBecameActive() {
        if NSApp.isActive { usageSystemAsleep = false; usageScreenIsLocked = false }
        usageSyncVisibility()
        refreshIfStale()
        // P0-4：应用回前台/窗口重新获得焦点时通知页面（截图、录屏页据此自动复检权限与状态）。
        if NSApp.isActive {
            webView.evaluateJavaScript("window.dispatchEvent(new Event('tb-app-active')); true", completionHandler: nil)
        }
    }

    // MARK: - 使用统计 v2：活跃区间的窗口 / 系统状态通知
    // 活跃 = 窗口确实在屏幕上可见（isVisible 且 occlusionState.visible）；
    // 隐藏、最小化、关窗、锁屏、睡眠、注销都会结束当前活跃区间（发 active_end，不发 exit）。
    private func usageSyncVisibility() {
        if usageSystemAsleep || usageScreenIsLocked {
            usage?.becameHidden(reason: usageScreenIsLocked ? "lock" : "suspend")
            return
        }
        if window.isVisible && window.occlusionState.contains(.visible) {
            usage?.becameVisible(reason: NSApp.isActive ? "foreground" : "visible")
        } else if window.isMiniaturized {
            usage?.becameHidden(reason: "minimized")
        } else {
            usage?.becameHidden(reason: "hidden")
        }
    }
    @objc func usageWindowWillClose() { usage?.becameHidden(reason: "window_closed") }
    @objc func usageWindowWillMiniaturize() { usage?.becameHidden(reason: "minimized") }
    @objc func usageWindowDidDeminiaturize() { usageSyncVisibility() }
    @objc func usageAppHidden() { usage?.becameHidden(reason: "hidden") }
    @objc func usageAppUnhidden() { usageSyncVisibility() }
    @objc func usageSystemWillSleep() { usageSystemAsleep = true; usage?.becameHidden(reason: "suspend") }
    @objc func usageSystemDidWake() { usageSystemAsleep = false; usageSyncVisibility() }
    @objc func usageScreensDidSleep() { usage?.becameHidden(reason: "idle") }
    @objc func usageScreensDidWake() { usageSyncVisibility() }
    @objc func usageSessionResigned() { usage?.becameHidden(reason: "logout") }
    @objc func usageSessionBecameActive() { usageSyncVisibility() }
    @objc func usageScreenDidLock() { usageScreenIsLocked = true; usage?.becameHidden(reason: "lock") }
    @objc func usageScreenDidUnlock() { usageScreenIsLocked = false; usageSyncVisibility() }

    // 只在「确实旧了」的时候补采：露一次面就采一次太费，20 秒的定时器本来也在跑。
    // 窗口关一会再打开：数据超过一个采样周期（20 秒）就立刻补一轮，不让用户盯着旧数字等。
    private func refreshIfStale() {
        guard window.isVisible, window.occlusionState.contains(.visible),
              !isRefreshing, htmlAge() > 20 else { return }
        refresh(force: true)
    }

    func refresh(force: Bool = false) {
        // 上一次采样还没回来就别叠。0.9.65：阈值放到 150 秒（runOnce 自身已有
        // 硬超时），避免「放行」时两个 sample 进程并发写库。
        if isRefreshing {
            if Date().timeIntervalSince(refreshStartedAt) < refreshStaleLimit {
                // 被挡掉的这次如果是「现在就要」，记一笔，等这次采完补重载
                if force { pendingReload = true }
                return
            }
            nativeLog("采样卡住超过 \(Int(refreshStaleLimit))s，重建采样队列")
            workerGeneration += 1
            worker = DispatchQueue(label: "com.liuliangkanban.worker.\(workerGeneration)",
                                   qos: .background)
        }
        isRefreshing = true
        refreshStartedAt = Date()
        let ctx = appContextSnapshot()
        // 0.9.67：这次 refresh 所属的队列代号；看门狗重建队列后，旧任务回来不能
        // 清掉新任务的「正在采样」标记。
        let gen = workerGeneration
        warmShareThumbs()   // 0.9.62：缩略图在后台备好，网页只读缓存
        worker.async {
            self.writeAppContext(ctx)
            // 0.9.61：brief 现在只读一份概览文件，毫秒级。先刷一次标题，采样再慢
            // 也不会把菜单栏数字卡在几小时前的旧值上。
            let early = self.runOnce("brief", timeout: 20)
            DispatchQueue.main.async { self.applyBrief(early) }
            let sampleOut = self.runOnce("sample", timeout: 75)
            // sample 重写看板 HTML 的同时写下同一份概览与看板数据；标题和窗口在这里一起更新，
            // 两个显示拿到的是同一批数据。
            let brief = self.runOnce("brief", timeout: 20)
            DispatchQueue.main.async {
                guard gen == self.workerGeneration else { return }
                self.isRefreshing = false
                self.tickCount += 1
                // 看板页（traffic）不再整页重载：每轮采样完成后把新数据喂给页面，只重跑渲染，
                // 滚动位置 / 展开的明细留在原地，更新节奏与 20 秒采样一致。
                // 0.9.60：软件监控页是独立滚动容器，整页重载会把它拽回顶部、
                // 还会收起展开的自启分组。停留期间只攒一笔、不重载；进程 / 自启 /
                // 互传本来由网页每 10 秒走消息桥自己刷新，数据不会因此变旧。
                // 离开这一页后下一次采样立刻补上重载，看板数据照样更新。
                // 0.9.75：独立设置页（process）同样不自动重载，避免停留时被弹回标签页。
                if self.window.isVisible && self.currentTab == "traffic" {
                    self.applyLiveBoardUpdate()
                    self.pendingReload = false
                } else if force {
                    self.loadHTML()
                    self.pendingReload = false
                } else if self.window.isVisible {
                    if self.tickCount % 3 == 0 {
                        // 软件监控页、设置页以及新功能页（工具箱 / 启动台等自定义页）不自动整页重载：
                        // 它们自己有轮询或本地状态，重载会把正在填的内容、当前工具、翻到的页全冲掉。
                        if self.holdsAutomaticReload {
                            self.pendingReload = true
                        } else {
                            self.loadHTML()
                            self.pendingReload = false
                        }
                    } else if self.pendingReload && !self.holdsAutomaticReload {
                        self.loadHTML()
                        self.pendingReload = false
                    }
                }
                // 用户点了「立即刷新」：采完并更新完页面后才恢复按钮、提示结果，不提前说「已刷新」。
                if self.pendingUserRefresh {
                    self.pendingUserRefresh = false
                    let ok = sampleOut.contains("采集完成")
                    self.webView.evaluateJavaScript("window.__tbRefreshDone && window.__tbRefreshDone(\(ok ? "true" : "false"))") { _, _ in }
                }
                self.applyBrief(brief)
            }
        }
    }

    /// 这些页签停留期间不自动整页重载，回到需要重载的页时再补上。
    private var holdsAutomaticReload: Bool {
        let t = currentTab
        return t == "resident" || t == "process" || !["traffic", "files", "quick"].contains(t)
    }

    // 看板页局部更新：读 monitor.py 与看板.html 同一轮写下的「看板数据.json」，交给页面
    // 只重跑渲染，不整页重载（滚动位置、展开的明细、当前选中的日期都留在原地）。
    // 页面还没准备好或数据文件没写成时退回整页重载，保证不会停在旧数据上。
    private func applyLiveBoardUpdate() {
        let p = kSupport + "/看板数据.json"
        guard let raw = try? String(contentsOfFile: p, encoding: .utf8), !raw.isEmpty else {
            loadHTML()
            return
        }
        let js = "(function(){ if(typeof window.__tbLiveUpdate !== 'function') return false; window.__tbLiveUpdate(" + raw + "); return true; })()"
        webView.evaluateJavaScript(js) { [weak self] res, err in
            if err != nil || !((res as? Bool) ?? false) {
                self?.loadHTML()
            }
        }
    }

    func runOnce(_ cmd: String, timeout: TimeInterval = 30) -> String {
        var env = childEnv()
        env["TRAFFICBOARD_NATIVE"] = "1"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script, cmd]
        p.environment = env
        // 0.9.67：改掉 0.9.65/0.9.66 的 Pipe + 后台 reader + waitUntilExit 线程实现。
        // 旧实现每次超时都会漏掉一个卡死在 waitUntilExit 的线程和两个管道 fd；累计到
        // 全局队列线程池上限（几十个）后，连毫秒级的 brief 也会“超时”，采样串行队列
        // 永久卡在 readers.wait()，后台从此不再采样、页面停在昨天（只能重启恢复）。
        // 现在用临时文件承接输出 + terminationHandler 信号量等待：不占线程、不漏 fd，
        // 任何超时路径都能干净收尾。
        let base = NSTemporaryDirectory() + "liuguang-" + cmd + "-" + UUID().uuidString
        let outPath = base + ".out"
        let errPath = base + ".err"
        FileManager.default.createFile(atPath: outPath, contents: nil)
        FileManager.default.createFile(atPath: errPath, contents: nil)
        defer {
            try? FileManager.default.removeItem(atPath: outPath)
            try? FileManager.default.removeItem(atPath: errPath)
        }
        guard let outHandle = FileHandle(forWritingAtPath: outPath),
              let errHandle = FileHandle(forWritingAtPath: errPath) else {
            nativeLog("runOnce \(cmd) 临时输出文件创建失败")
            return ""
        }
        p.standardOutput = outHandle
        p.standardError = errHandle
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        let started = Date()
        do {
            try p.run()
        } catch {
            try? outHandle.close()
            try? errHandle.close()
            nativeLog("runOnce \(cmd) 启动失败: \(error.localizedDescription)")
            return ""
        }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            // monitor.py 在 TRAFFICBOARD_NATIVE 下自成一个进程组，连它拉起的 nettop
            // 等子进程一起收掉；再退回到按 pid 杀。
            kill(-p.processIdentifier, SIGTERM)
            p.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut {
                kill(-p.processIdentifier, SIGKILL)
                kill(p.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 2)
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        try? outHandle.close()
        try? errHandle.close()
        let status = timedOut ? -1 : p.terminationStatus
        let outText = (try? String(contentsOfFile: outPath, encoding: .utf8)) ?? ""
        let errText = ((try? String(contentsOfFile: errPath, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if timedOut || status != 0 {
            nativeLog(String(format: "runOnce %@ 失败 status=%d timeout=%d 耗时=%.1fs stderr=%@",
                             cmd, status, timedOut ? 1 : 0, elapsed,
                             String(errText.prefix(400))))
        }
        return outText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - v2.5 消息桥：网页按钮 → 本机白名单动作
    // 只放行白名单内的预定义动作，绝不把网页传来的字符串当命令执行。
    private let allowedActions: Set<String> = [
        "getProcesses", "stopResidual", "serviceSwitch", "powerMode", "getStatus",
        "getAutostart", "setAutostart", "resetAutostart",
        "fileShareStart", "fileShareStop", "fileShareStatus", "fileShareAdd", "fileShareReveal",
        "fileShareRemove", "fileShareClear", "fileShareRestart", "fileShareRestore", "fileShareCopyFile",
        "releaseServices", "restoreManaged", "residentSwitch",
        "getApps", "uninstallApp",
        "setCurrentTab",
        // 0.9.63：设置页里的本机操作，只放行预定义动作，绝不执行网页传来的字符串
        "refreshNow", "openDataFolder", "quitAppAction", "appAutostartToggle",
        "openOfficialSite", "openUpdateSite",
        // 0.9.65：原生导出、手动检查更新与开机自启真实状态
        "exportCsv", "checkUpdate", "getAppAutostart",
        "getUpdatePref", "setUpdatePref",
        // 0.10.0：语言切换与匿名使用统计开关
        "getLanguage", "setLanguage", "getUsagePref", "setUsagePref", "usageAction",
        // 0.9.71：合盖继续运行（pmset disablesleep）
        "getClamshellPref", "setClamshellPref",
        // 蓝牙关闭场景（合盖 / 睡眠 / 不关）
        "getBluetoothSleepPref", "setBluetoothSleepPref",
        "getBluetoothOffMode", "setBluetoothOffMode",
        // 菜单栏显示开关
        "getMenuBarPrefs", "setMenuBarPref",
        // 快捷开关：预设的白名单系统开关，只接受 key + on，不执行网页传来的命令
        "getQuickStates", "setQuickState",
        // 应用图标：按绝对路径用 NSWorkspace 读真实图标，返回小尺寸 PNG data URL
        "getAppIcons",
        "featureConfig",
        "setTextInputFocus"
    ]
    // 这几个由 Swift 原生处理（要弹选文件面板 / 生成二维码 / 管理进程），不转发给 Python
    private let nativeActions: Set<String> = [
        "fileShareStart", "fileShareStop", "fileShareStatus", "fileShareAdd", "fileShareReveal",
        "fileShareRemove", "fileShareClear", "fileShareRestart", "fileShareRestore", "fileShareCopyFile",
        "setCurrentTab",
        "refreshNow", "openDataFolder", "quitAppAction", "appAutostartToggle",
        // 0.9.65：官网/更新按钮改由原生处理（之前漏进 nativeActions，被转发给
        // Python 后不在其白名单里，返回 ok:false，前端只挂 catch 就静默无反应）
        "openOfficialSite", "openUpdateSite", "exportCsv",
        "getAppAutostart", "getUpdatePref", "setUpdatePref", "checkUpdate",
        "getLanguage", "setLanguage", "getUsagePref", "setUsagePref", "usageAction",
        "getClamshellPref", "setClamshellPref",
        "getBluetoothSleepPref", "setBluetoothSleepPref",
        "getBluetoothOffMode", "setBluetoothOffMode",
        "getMenuBarPrefs", "setMenuBarPref",
        "getQuickStates", "setQuickState",
        "getAppIcons",
        "featureConfig",
        "setTextInputFocus"
    ]

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "tbBridge",
              let body = message.body as? [String: Any],
              let idNum = (body["__rid"] ?? body["id"]) as? NSNumber,
              let action = body["action"] as? String else { return }
        let id = idNum.intValue
        var payload: [String: Any] = [:]
        for (k, v) in body where k != "__rid" && k != "action" {
            payload[k] = v
        }
        // 功能模块（features/*）动作：必须带模块前缀，由模块自己校验参数，先于总白名单路由
        if action.contains(".") {
            let handled = FeatureRouter.shared.handleAction(action, params: payload) { [weak self] result in
                guard let self = self else { return }
                let ok = (result["ok"] as? Bool) != false
                DispatchQueue.main.async {
                    self.reply(id: id, ok: true, text: self.jsonReply(result))
                }
            }
            if handled { return }
            DispatchQueue.main.async {
                self.reply(id: id, ok: false, text: jsonErrString(tr("err.notWhitelisted")))
            }
            return
        }
        guard allowedActions.contains(action) else {
            DispatchQueue.main.async {
                self.reply(id: id, ok: false,
                           text: jsonErrString(tr("err.notWhitelisted")))
            }
            return
        }
        if nativeActions.contains(action) {
            // checkUpdate 要走网络，不能阻塞主线程：异步取数完再回包。
            if action == "checkUpdate" {
                DispatchQueue.main.async {
                    self.checkUpdateAsync(id: id)
                }
                return
            }
            // 0.9.65：导出要先弹 NSSavePanel 再由后台生成/复制，避免卡住 20 秒采样。
            if action == "exportCsv" {
                DispatchQueue.main.async {
                    self.exportCsvAsync(id: id)
                }
                return
            }
            DispatchQueue.main.async {
                let text = self.runNativeAction(action, payload: payload)
                self.reply(id: id, ok: true, text: text)
            }
            return
        }
        actionQueue.async {
            let text = self.runAction(action, payload: payload)
            DispatchQueue.main.async {
                self.reply(id: id, ok: true, text: text)
            }
        }
    }

    private func reply(id: Int, ok: Bool, text: String) {
        // base64 传回，避免中文 / 引号 / 换行破坏 JS 字符串
        let b64 = Data(text.utf8).base64EncodedString()
        let js = "window.__tbCallback(\(id), \(ok ? "true" : "false"), '\(b64)')"
        webView.evaluateJavaScript(js) { _, _ in }
    }

    // MARK: - v2.6 文件互传（原生桥动作）
    private func jsonReply(_ obj: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let str = String(data: d, encoding: .utf8) else {
            return jsonErrString(tr("err.encode"))
        }
        return str
    }

    /// 网页切标签 / 进出设置页时告诉原生当前在哪一页；下次自动重载就带上这个 fragment。
    /// process 现在表示独立设置页（不再是顶层 Tab），仅用于重载后恢复。
    /// 只改内存里的一个字符串，不动文件、不动系统设置。
    private func setCurrentTab(_ payload: [String: Any]) -> String {
        if let t = payload["tab"] as? String,
           (["traffic", "resident", "process", "files", "quick"].contains(t)
            || (t.count <= 32 && t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })) {
            currentTab = t
        }
        return jsonReply(["ok": true])
    }

    // MARK: - v2.6.7 不显示清单：列表 = 目录内容 − 清单，文件实体永不改动
    // 与 monitor.py 共用同一份 JSON；键用「文件名|字节数|整数秒时间戳」，
    // 整数秒是为了避开 Swift / Python 的浮点精度差异，两边算出来必须一致。
    private struct HiddenItem {
        let name: String
        let key: String
        let size: Int64
        let mtime: Int64
    }

    private func hiddenKey(_ name: String, _ size: Int64, _ mtime: Int64) -> String {
        return "\(name)|\(size)|\(mtime)"
    }

    private func hiddenSave(_ items: [HiddenItem]) {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let arr: [[String: Any]] = items.map {
            ["name": $0.name, "size": $0.size, "mtime": $0.mtime]
        }
        let obj: [String: Any] = ["version": 1, "items": arr,
                                  "updated": df.string(from: Date())]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []) else { return }
        // .atomic：先写临时文件再原子替换，Python 服务同时读不会拿到半截 JSON
        try? d.write(to: URL(fileURLWithPath: kShareHidden), options: .atomic)
    }

    private func hiddenLoad() -> [HiddenItem] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: kShareHidden)),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let arr = j["items"] as? [[String: Any]] else { return [] }
        var out: [HiddenItem] = []
        var changed = false
        for x in arr {
            guard let n = x["name"] as? String, !n.isEmpty,
                  !n.hasPrefix("."), !n.contains("/"),
                  (n as NSString).lastPathComponent == n else {
                changed = true
                continue
            }
            let sz = (x["size"] as? NSNumber)?.int64Value ?? -1
            let mt = (x["mtime"] as? NSNumber)?.int64Value ?? -1
            let fp = (kShareDir as NSString).appendingPathComponent(n)
            guard let a = try? FileManager.default.attributesOfItem(atPath: fp),
                  a[.type] as? FileAttributeType == .typeRegular,
                  let s = (a[.size] as? NSNumber)?.int64Value,
                  let dt = a[.modificationDate] as? Date else {
                changed = true       // 文件已不在 → 隐藏标记自动失效
                continue
            }
            let im = Int64(dt.timeIntervalSince1970)
            if s != sz || im != mt {
                changed = true       // 同名文件被替换 → 当成新文件，重新可见
                continue
            }
            out.append(HiddenItem(name: n, key: hiddenKey(n, s, im), size: s, mtime: im))
        }
        if changed { hiddenSave(out) }
        return out
    }

    private func hiddenItem(_ name: String) -> HiddenItem? {
        let safe = (name as NSString).lastPathComponent
        guard !safe.isEmpty, !safe.hasPrefix("."), !safe.hasSuffix(".part") else { return nil }
        let p = (kShareDir as NSString).appendingPathComponent(safe)
        guard let a = try? FileManager.default.attributesOfItem(atPath: p),
              a[.type] as? FileAttributeType == .typeRegular,
              let s = (a[.size] as? NSNumber)?.int64Value,
              let dt = a[.modificationDate] as? Date else { return nil }
        let im = Int64(dt.timeIntervalSince1970)
        return HiddenItem(name: safe, key: hiddenKey(safe, s, im), size: s, mtime: im)
    }

    private func hiddenAdd(_ newItems: [HiddenItem]) -> Int {
        var cur = hiddenLoad()
        var keys = Set(cur.map { $0.key })
        for it in newItems {
            if keys.insert(it.key).inserted { cur.append(it) }
        }
        hiddenSave(cur)
        return cur.count
    }

    private func hiddenDrop(name: String?) -> Int {
        let cur = hiddenLoad()
        let left: [HiddenItem]
        if let n = name { left = cur.filter { $0.name != n } } else { left = [] }
        let removed = cur.count - left.count
        if removed > 0 { hiddenSave(left) }
        return removed
    }

    // MARK: - 0.9.65：官网入口、原生导出、手动检查更新
    private func openSite(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else {
            return jsonReply(["ok": false, "msg": tr("open.invalid")])
        }
        if NSWorkspace.shared.open(url) {
            return jsonReply(["ok": true, "url": urlString])
        }
        return jsonReply(["ok": false, "msg": tr("open.fail") + urlString])
    }

    /// 导出走 NSSavePanel 让用户选位置：后台先让 Python 生成明细再复制到目标路径。
    private func exportCsvAsync(id: Int) {
        let panel = NSSavePanel()
        panel.title = tr("export.panelTitleFull")
        panel.message = tr("export.panelTitle")
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = tr("export.defaultName") + "\(df.string(from: Date())).csv"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if panel.runModal() != .OK {
            reply(id: id, ok: true, text: jsonReply(["ok": true, "canceled": true]))
            return
        }
        guard let dest = panel.url else {
            reply(id: id, ok: true, text: jsonReply(["ok": false, "msg": tr("export.noPath")]))
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            _ = self.runOnce("export", timeout: 60)
            let fm = FileManager.default
            var out: [String: Any]
            if fm.fileExists(atPath: kCSV) {
                do {
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(atPath: dest.path) }
                    try fm.copyItem(atPath: kCSV, toPath: dest.path)
                    let sz = ((try? fm.attributesOfItem(atPath: dest.path)[.size]) as? NSNumber)?.intValue ?? 0
                    out = ["ok": true, "msg": tr("export.ok"), "path": dest.path, "size": sz]
                    self.usage?.recordAction("export_csv")   // 只记动作名，不带路径/文件名
                } catch {
                    out = ["ok": false, "msg": tr("export.writeFail") + error.localizedDescription]
                }
            } else {
                out = ["ok": false, "msg": tr("export.genFail")]
            }
            DispatchQueue.main.async {
                self.reply(id: id, ok: true, text: self.jsonReply(out))
            }
        }
    }

    private func updatePrefEnabled() -> Bool {
        if kPrefs.object(forKey: kUpdatePrefKey) == nil { return true }
        return kPrefs.bool(forKey: kUpdatePrefKey)
    }

    private func setUpdatePref(_ payload: [String: Any]) -> String {
        let enabled: Bool
        if let b = payload["enabled"] as? Bool { enabled = b }
        else if let n = payload["enabled"] as? NSNumber { enabled = n.boolValue }
        else { enabled = false }
        kPrefs.set(enabled, forKey: kUpdatePrefKey)
        kPrefs.synchronize()
        return jsonReply(["ok": true, "enabled": enabled])
    }

    /// 手动检查更新：走官网统一发布清单接口（apps.php?platform=macos&slug=liuguang）。
    /// URL 与字段解析都收在这里，契约变化时只改这一处。
    private func checkUpdateAsync(id: Int) {
        guard updatePrefEnabled() else {
            reply(id: id, ok: true, text: jsonReply([
                "ok": false, "needEnable": true,
                "msg": tr("update.disabled")]))
            return
        }
        guard let url = URL(string: kUpdateAPI) else {
            reply(id: id, ok: true, text: jsonReply(["ok": false, "msg": tr("update.badUrl")]))
            return
        }
        usage?.recordAction("check_update")
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("liuguang/\(kVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            let out = parseUpdatePayload(data, resp, err, currentVersion: kVersion,
                                         channel: kChannel, site: kSite,
                                         downloadPage: kDownloadPage)
            DispatchQueue.main.async {
                self?.reply(id: id, ok: true, text: self?.jsonReply(out) ?? "{\"ok\":false}")
            }
        }.resume()
    }

    /// 扩展模块配置：读取 support/features/manifest.json，并把模块前端脚本与样式内联给 WKWebView。
    private func featureConfigReply() -> String {
        // 与 featureResourceDir 同一规则：包内资源优先（新装/升级都能拿到当前版本的前端），
        // 数据目录副本仅在开发态包内不存在时兜底。以前只读数据目录，全新安装会没有工具模块。
        let bundleDir = kResDir + "/features"
        let fallbackDir = kSupport + "/features"
        let bundleManifest = bundleDir + "/manifest.json"
        let dir = FileManager.default.fileExists(atPath: bundleManifest) ? bundleDir : fallbackDir
        let manifestPath = dir + "/manifest.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: manifestPath)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["modules"] as? [[String: Any]] else {
            return jsonReply(["ok": true, "modules": []])
        }
        var out: [[String: Any]] = []
        for m in items {
            guard let mid = m["id"] as? String else { continue }
            var row: [String: Any] = ["id": mid]
            row["kind"] = (m["kind"] as? String) ?? "tool"
            row["label"] = m["label"] ?? mid
            if let entry = m["entry"] as? String,
               let js = try? String(contentsOfFile: dir + "/" + entry, encoding: .utf8) {
                row["js"] = js
            }
            if let style = m["style"] as? String,
               let css = try? String(contentsOfFile: dir + "/" + style, encoding: .utf8) {
                row["css"] = css
            }
            out.append(row)
        }
        return jsonReply(["ok": true, "modules": out])
    }

    private func runNativeAction(_ name: String, payload: [String: Any]) -> String {
        switch name {
        case "fileShareStart":
            let r = startShare()
            if r.contains("\"ok\":true") { usage?.recordAction("share_start") }
            return r
        case "fileShareStop":
            let wasRunning = shareProc?.isRunning == true
            stopShare()
            if wasRunning { usage?.recordAction("share_stop") }
            return jsonReply(["ok": true, "msg": tr("share.stopped")])
        case "fileShareStatus":  return shareStatus()
        case "fileShareAdd":     return addShareFiles()
        case "fileShareReveal":  return revealShare(payload["name"] as? String)
        case "fileShareCopyFile": return copyShareFile(payload["name"] as? String)
        case "fileShareRemove":  return removeShareFile(payload["name"] as? String)
        case "fileShareClear":   return clearShareFiles()
        case "fileShareRestore": return restoreShareFiles(payload)
        case "fileShareRestart": return restartShare()
        case "setCurrentTab":   return setCurrentTab(payload)
        case "setTextInputFocus":
            HotkeyCenter.shared.setWebTextInputFocused((payload["focused"] as? Bool) ?? false)
            return jsonReply(["ok": true])
        // 0.9.63：原来菜单栏下拉菜单里的操作，现在由「设置」页走桥调用
        case "refreshNow":       refreshFromMenu(); usage?.recordAction("refresh_now"); return jsonReply(["ok": true])
        case "openDataFolder":   openDataFolder();  usage?.recordAction("open_data_folder"); return jsonReply(["ok": true])
        case "quitAppAction":    usage?.recordAction("quit_app"); quitApp();         return jsonReply(["ok": true])
        case "appAutostartToggle":
            let r = appAutostartSwitch()
            if r.contains("\"ok\":true") { usage?.recordAction("app_autostart") }
            return r
        case "openUpdateSite":  usage?.recordAction("open_update_site"); return openSite(kDownloadPage)
        case "openOfficialSite": usage?.recordAction("open_official_site"); return openSite(kOfficialSite)
        case "usageAction":
            // 页面只做「状态通知」：动作名必须命中白名单，不带任何路径/文件名/内容
            let n = (payload["name"] as? String) ?? ""
            usage?.recordAction(n)
            return jsonReply(["ok": true])
        case "getAppAutostart": return jsonReply([
            "ok": true,
            "on": autostartEnabled(),
            "plistExists": FileManager.default.fileExists(atPath: kPlist),
            "msg": autostartEnabled() ? tr("autostart.on") : tr("autostart.off")])
        case "getUpdatePref":   return jsonReply(["ok": true, "enabled": updatePrefEnabled()])
        case "setUpdatePref":   return setUpdatePref(payload)
        case "getLanguage":     return jsonReply(["ok": true, "language": currentLanguage(),
                                                  "preference": languagePreference(),
                                                  "system": systemLanguage()])
        case "setLanguage":     return setLanguage(payload)
        case "getUsagePref":    return jsonReply(["ok": true, "enabled": usage?.isEnabled() ?? UsageStats.prefEnabled(kPrefs)])
        case "setUsagePref":    return setUsagePref(payload)
        case "getClamshellPref": return jsonReply(["ok": true, "enabled": clamshellKeepAwake()])
        case "setClamshellPref": return setClamshellPref(payload)
        case "getBluetoothSleepPref": return jsonReply(["ok": true, "enabled": bluetoothSleepEnabled()])
        case "setBluetoothSleepPref": return setBluetoothSleepPref(payload)
        case "getBluetoothOffMode": return getBluetoothOffModeAction()
        case "setBluetoothOffMode": return setBluetoothOffModeAction(payload)
        case "getMenuBarPrefs": return jsonReply(menuBarPrefsPayload())
        case "setMenuBarPref": return setMenuBarPrefAction(payload)
        case "getQuickStates":
            return jsonReply(["ok": true, "states": QuickSwitches.shared.states()])
        case "getAppIcons": return appIconsReply(payload)
        case "featureConfig": return featureConfigReply()
        case "setQuickState":
            guard let key = payload["key"] as? String else {
                return jsonReply(["ok": false, "code": "bad", "msg": tr("err.unknownAction")])
            }
            let on: Bool
            if let b = payload["on"] as? Bool { on = b }
            else if let n = payload["on"] as? NSNumber { on = n.boolValue }
            else { on = false }
            let r = QuickSwitches.shared.set(key, on: on)
            if (r["ok"] as? Bool) == true { usage?.recordAction("quick_switch") }
            return jsonReply(r)
        default:                 return jsonReply(["ok": false, "msg": tr("err.unknownAction")])
        }
    }

    // MARK: - 0.10.0：语言切换与匿名使用统计开关
    private func applyLanguageToNativeUI() {
        setupMainMenu()
        if let btn = statusItem.button {
            let img = NSImage(systemSymbolName: "arrow.up.arrow.down.circle.fill",
                              accessibilityDescription: tr("status.loading"))
            img?.isTemplate = true
            if img != nil { btn.image = img }
            btn.toolTip = tr("status.tooltip")
            let reading = ["读取中", "Reading…"]
            if btn.title.trimmingCharacters(in: .whitespaces).isEmpty
                || reading.contains(where: { btn.title.contains($0) }) {
                btn.title = " " + tr("status.reading")
            }
        }
        buildStatusMenu()
        setupQuickBarItems()
        window?.title = tr("window.title")
    }

    private func setLanguage(_ payload: [String: Any]) -> String {
        let raw = (payload["language"] as? String) ?? (payload["lang"] as? String) ?? "system"
        let pref = ["system", "zh-CN", "en-US"].contains(raw) ? raw : normalizeLang(raw)
        guard !pref.isEmpty else {
            return jsonReply(["ok": false, "msg": tr("lang.setFail")])
        }
        kPrefs.set(pref, forKey: kLangPrefKey)
        kPrefs.synchronize()
        applyLanguageToNativeUI()
        usage?.recordAction("language_change")
        return jsonReply(["ok": true, "language": currentLanguage(), "preference": pref,
                          "system": systemLanguage()])
    }

    // MARK: - 应用真实图标（NSWorkspace 小尺寸 PNG data URL，按路径缓存）
    // 网页是 file:// 本地页，<img> 读不到任意本地文件；图标在原生侧生成 48px PNG，
    // 经现有 tbBridge 以 data URL 回传，前端直接显示。只读本机图标，不写磁盘、不联网。
    private var appIconCache: [String: String] = [:]

    private func appIconDataURL(_ path: String, px: Int = 48) -> String {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return "" }
        let key = "\(path)|\(px)"
        if let hit = appIconCache[key] { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        guard img.size.width > 0, img.size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return "" }
        let side = CGFloat(px)
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        img.draw(in: NSRect(x: 0, y: 0, width: side, height: side),
                 from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return "" }
        let url = "data:image/png;base64," + png.base64EncodedString()
        appIconCache[key] = url
        return url
    }

    private func appIconsReply(_ payload: [String: Any]) -> String {
        var icons: [String: String] = [:]
        let raw = (payload["paths"] as? [Any]) ?? []
        var looked = 0
        for it in raw {
            if looked >= 80 { break }
            guard let p = it as? String, p.hasPrefix("/"), p.count < 1024,
                  !p.contains(".."), p.lowercased().hasSuffix(".app") else { continue }
            looked += 1
            let u = appIconDataURL(p)
            if !u.isEmpty { icons[p] = u }
        }
        return jsonReply(["ok": true, "icons": icons])
    }

    private func clamshellKeepAwake() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        let txt = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return txt.split(separator: "\n").contains { $0.contains("SleepDisabled") && $0.trimmingCharacters(in: .whitespaces).hasSuffix("1") }
    }

    private func setClamshellPref(_ payload: [String: Any]) -> String {
        let enabled: Bool
        if let b = payload["enabled"] as? Bool { enabled = b }
        else if let n = payload["enabled"] as? NSNumber { enabled = n.boolValue }
        else { return jsonReply(["ok": false, "msg": tr("cs.fail")]) }
        let script = NSAppleScript(source: "do shell script \"/usr/bin/pmset -a disablesleep \(enabled ? 1 : 0)\" with administrator privileges")
        var errInfo: NSDictionary?
        _ = script?.executeAndReturnError(&errInfo)
        let actual = clamshellKeepAwake()
        if actual != enabled {
            return jsonReply(["ok": false, "enabled": actual, "msg": tr("cs.fail")])
        }
        usage?.recordAction("clamshell_keep_awake")
        return jsonReply(["ok": true, "enabled": actual])
    }

    // MARK: - 关闭蓝牙的时机（合盖 / 睡眠 / 不关）
    private var bluetoothSleepWasPoweredOff = false
    private var bluetoothLidWasPoweredOff = false
    private var clamshellTimer: Timer?
    private var lastClamshellClosed: Bool?

    /// 场景："lid" 合盖就关；"sleep" 进入睡眠才关；"never" 不关。
    /// 兼容旧开关 liuguang.bluetoothOffOnSleep：旧值为开 → sleep，否则 never。
    private func bluetoothOffModeValue() -> String {
        if let m = kPrefs.string(forKey: kBluetoothOffModeKey), ["lid", "sleep", "never"].contains(m) { return m }
        return kPrefs.bool(forKey: kBluetoothSleepPrefKey) ? "sleep" : "never"
    }

    private func bluetoothPowerIsOn() -> Bool {
        return lgBluetoothPowerGet() != 0
    }

    /// 读取 IOPMrootDomain 的 AppleClamshellState：合盖为 true（接外接显示器不睡眠时也能读到）。
    private func clamshellClosed() -> Bool {
        guard let matching = IOServiceMatching("IOPMrootDomain") else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return false }
        if let b = prop as? Bool { return b }
        if let n = prop as? NSNumber { return n.boolValue }
        return false
    }

    private func startClamshellWatcher() {
        guard clamshellTimer == nil else { return }
        lastClamshellClosed = clamshellClosed()
        let t = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in self?.pollClamshell() }
        RunLoop.main.add(t, forMode: .common)
        clamshellTimer = t
    }

    private func pollClamshell() {
        let closed = clamshellClosed()
        guard let prev = lastClamshellClosed else { lastClamshellClosed = closed; return }
        if prev == closed { return }
        lastClamshellClosed = closed
        if closed {
            // 只有「合盖时关闭」场景才处理；接外接显示器不睡眠也能触发
            guard bluetoothOffModeValue() == "lid", bluetoothPowerIsOn() else { return }
            lgBluetoothPowerSet(0)
            bluetoothLidWasPoweredOff = true
            NSLog("流光拾账：合盖，已关闭蓝牙")
        } else if bluetoothLidWasPoweredOff {
            bluetoothLidWasPoweredOff = false
            lgBluetoothPowerSet(1)
            NSLog("流光拾账：开盖，已恢复蓝牙")
        }
    }

    @objc func bluetoothSleepWillSleep() {
        let mode = bluetoothOffModeValue()
        if mode == "sleep" {
            // 只有蓝牙此刻开着的才由我们关，并记住唤醒时要恢复
            bluetoothSleepWasPoweredOff = false
            guard bluetoothPowerIsOn() else { return }
            lgBluetoothPowerSet(0)
            bluetoothSleepWasPoweredOff = true
            NSLog("流光拾账：睡眠时关闭蓝牙，唤醒后恢复")
        } else if mode == "lid", clamshellClosed(), bluetoothPowerIsOn() {
            // 合盖一般会直接睡眠：别等轮询，这里立刻关并记住
            lgBluetoothPowerSet(0)
            bluetoothLidWasPoweredOff = true
            NSLog("流光拾账：合盖（进入睡眠），已关闭蓝牙")
        }
    }

    @objc func bluetoothSleepDidWake() {
        var restore = false
        if bluetoothSleepWasPoweredOff {
            bluetoothSleepWasPoweredOff = false
            restore = true
        }
        if bluetoothLidWasPoweredOff, !clamshellClosed() {
            bluetoothLidWasPoweredOff = false
            restore = true
        }
        if restore {
            lgBluetoothPowerSet(1)
            NSLog("流光拾账：唤醒/开盖，恢复蓝牙")
        }
    }

    private func restoreBluetoothIfTurnedOffByUs() {
        if bluetoothSleepWasPoweredOff || bluetoothLidWasPoweredOff {
            bluetoothSleepWasPoweredOff = false
            bluetoothLidWasPoweredOff = false
            lgBluetoothPowerSet(1)
        }
    }

    private func getBluetoothOffModeAction() -> String {
        return jsonReply(["ok": true, "mode": bluetoothOffModeValue()])
    }

    private func setBluetoothOffModeAction(_ payload: [String: Any]) -> String {
        let mode = payload["mode"] as? String ?? ""
        guard ["lid", "sleep", "never"].contains(mode) else {
            return jsonReply(["ok": false, "msg": tr("bt.fail")])
        }
        kPrefs.set(mode, forKey: kBluetoothOffModeKey)
        kPrefs.set(mode == "sleep", forKey: kBluetoothSleepPrefKey)   // 旧键同步
        kPrefs.synchronize()
        // 改场景时，把旧场景由我们关掉的蓝牙恢复，避免卡在关闭状态
        if mode != "sleep" && bluetoothSleepWasPoweredOff {
            bluetoothSleepWasPoweredOff = false
            lgBluetoothPowerSet(1)
        }
        if mode != "lid" && bluetoothLidWasPoweredOff {
            bluetoothLidWasPoweredOff = false
            lgBluetoothPowerSet(1)
        }
        usage?.recordAction("bluetooth_off_on_sleep")
        return jsonReply(["ok": true, "mode": mode])
    }

    // 兼容旧接口：开 = 睡眠时关闭，关 = 不关闭
    private func bluetoothSleepEnabled() -> Bool {
        return bluetoothOffModeValue() == "sleep"
    }

    private func setBluetoothSleepPref(_ payload: [String: Any]) -> String {
        let enabled: Bool
        if let b = payload["enabled"] as? Bool { enabled = b }
        else if let n = payload["enabled"] as? NSNumber { enabled = n.boolValue }
        else { return jsonReply(["ok": false, "msg": tr("bt.fail")]) }
        return setBluetoothOffModeAction(["mode": enabled ? "sleep" : "never"])
    }

    private func setUsagePref(_ payload: [String: Any]) -> String {
        let enabled: Bool
        if let b = payload["enabled"] as? Bool { enabled = b }
        else if let n = payload["enabled"] as? NSNumber { enabled = n.boolValue }
        else { enabled = false }
        if let u = usage {
            // 真开关：关闭即停止采集与发送、清空队列；开启时重新生成 install_id 并立刻入队 launch
            _ = u.setEnabled(enabled)
            if enabled && u.isEnabled() {
                u.launch()
                usageSyncVisibility()
            }
        } else {
            kPrefs.set(enabled, forKey: UsageStats.prefKey)
            kPrefs.synchronize()
        }
        let actual = usage?.isEnabled() ?? UsageStats.prefEnabled(kPrefs)
        return jsonReply(["ok": true, "enabled": actual])
    }

    private func readShareState() -> [String: Any]? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: kShareState)),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              o["ok"] as? Bool == true else { return nil }
        return o
    }


    /// 只清理「确实还占着我们那个端口、且 pid 对得上」的进程，避免 pid 复用误杀。
    private func listeningPID(_ port: Int) -> Int? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let txt = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                         encoding: .utf8) ?? ""
        return txt.split(separator: "\n").first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// 状态文件已丢失、但端口还被旧 serve 占着：按命令行特征精确清理。
    private func killStaleServers() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "Contents/Resources/monitor.py serve"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return }
        p.waitUntilExit()
        let txt = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                         encoding: .utf8) ?? ""
        var killed = 0
        for line in txt.split(separator: "\n") {
            guard let pid = Int(line.trimmingCharacters(in: .whitespaces)),
                  pid > 1 else { continue }
            if kill(pid_t(pid), SIGTERM) == 0 { killed += 1 }
        }
        if killed > 0 { Thread.sleep(forTimeInterval: 0.4) }
    }

    private func reapOrphanShare() {
        let state = readShareState()
        if state == nil { killStaleServers() }
        defer { try? FileManager.default.removeItem(atPath: kShareState) }
        guard let st = state,
              let pidNum = st["pid"] as? NSNumber, pidNum.intValue > 1,
              let portNum = st["port"] as? NSNumber, portNum.intValue > 0 else { return }
        let pid = pidNum.intValue
        if let owner = listeningPID(portNum.intValue), owner == pid {
            kill(pid_t(pid), SIGTERM)
            for _ in 0..<10 {
                if kill(pid_t(pid), 0) != 0 { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    private func currentLanIP() -> String {
        for it in ["en0", "en1"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/ipconfig")
            p.arguments = ["getifaddr", it]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            do { try p.run() } catch { continue }
            p.waitUntilExit()
            let v = (String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if v.contains(".") && !v.hasPrefix("127.") { return v }
        }
        return ""
    }

    private func clearShare() {
        shareURL = ""
        sharePort = 0
        shareToken = ""
        try? FileManager.default.removeItem(atPath: kShareState)
    }

    private func startShare() -> String {
        if shareProc?.isRunning == true && !shareURL.isEmpty { return shareStatus() }
        if shareStarting, shareProc?.isRunning == true { return shareStatus() }
        reapOrphanShare()
        stopShare()
        try? FileManager.default.createDirectory(atPath: kShareDir,
                                                  withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: kSupport,
                                                  withIntermediateDirectories: true)
        // 口令：只用小写字母 + 数字（去掉 i/l/o/0/1 这些容易看混的），6 位好记好输入；校验不区分大小写。
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var token = ""
        for _ in 0..<6 { token.append(chars.randomElement()!) }
        shareToken = token

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script, "serve", token, kShareDir]
        var env = ProcessInfo.processInfo.environment
        env = childEnv()
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        shareOutPipe = pipe
        do {
            try p.run()
        } catch {
            return jsonReply(["ok": false, "msg": tr("share.startFail") + error.localizedDescription])
        }
        shareProc = p
        shareStarting = true
        shareStartAt = Date()
        shareLastError = ""
        shareOutBuf = ""
        // 把子进程 stdout/stderr 读出来（不阻塞主线程）：端口全被占用时 Python 会打印
        // {"ok":false,"msg":"..."} 后退出，之前这些字留在没读的管道里，用户看不到原因。
        let fh = pipe.fileHandleForReading
        fh.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            if let s = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async { self?.handleShareOutput(s) }
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self = self, self.shareProc === proc else { return }
                self.shareProc = nil
                self.shareStarting = false
                self.shareStartAt = nil
                if self.shareURL.isEmpty && self.shareLastError.isEmpty {
                    self.shareLastError = tr("share.notReady")
                }
                self.clearShare()
            }
        }
        // 服务端把实际 IP / 端口写进状态文件（端口被占用时会自动顺延）；前端轮询 shareStatus 取。
        return jsonReply(["ok": true, "starting": true, "msg": tr("share.starting")])
    }

    private func stopShare() {
        if let p = shareProc, p.isRunning { p.terminate() }
        shareProc = nil
        shareStarting = false
        shareStartAt = nil
        shareLastError = ""
        shareOutBuf = ""
        clearShare()
        shareOutPipe = nil
    }

    /// 解析互传子进程输出：真实错误（端口全占用等）与就绪状态 JSON 都在这里。
    private func handleShareOutput(_ chunk: String) {
        shareOutBuf += chunk
        while let nl = shareOutBuf.firstIndex(of: "\n") {
            let line = String(shareOutBuf[shareOutBuf.startIndex..<nl])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            shareOutBuf = String(shareOutBuf[shareOutBuf.index(after: nl)...])
            guard let d = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
            if (obj["ok"] as? Bool) == false, let m = obj["msg"] as? String, !m.isEmpty {
                shareLastError = m
            }
            if let u = obj["url"] as? String {
                shareURL = u
                sharePort = obj["port"] as? Int ?? 0
                shareStarting = false
            }
        }
        if shareOutBuf.count > 4000 { shareOutBuf = String(shareOutBuf.suffix(1000)) }
    }

    private func qrBase64(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage else { return nil }
        let big = ci.transformed(by: CGAffineTransform(scaleX: 9, y: 9))
        guard let cg = CIContext().createCGImage(big, from: big.extent) else { return nil }
        return NSBitmapImageRep(cgImage: cg)
            .representation(using: .png, properties: [:])?.base64EncodedString()
    }

    private func uniquePath(_ path: String) -> String {
        if !FileManager.default.fileExists(atPath: path) { return path }
        let ns = path as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        for i in 2..<1000 {
            let p = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            if !FileManager.default.fileExists(atPath: p) { return p }
        }
        return "\(stem)-\(Int(Date().timeIntervalSince1970)).\(ext)"
    }

    private func addShareFiles() -> String {
        try? FileManager.default.createDirectory(atPath: kShareDir,
                                                  withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = tr("share.addMessage")
        panel.prompt = tr("share.addPrompt")
        guard panel.runModal() == .OK else {
            return jsonReply(["ok": true, "cancelled": true, "msg": tr("share.cancelled")])
        }
        var n = 0
        for u in panel.urls {
            let dst = uniquePath((kShareDir as NSString).appendingPathComponent(u.lastPathComponent))
            if (try? FileManager.default.copyItem(at: u, to: URL(fileURLWithPath: dst))) != nil {
                n += 1
            }
        }
        warmShareThumbs()   // 0.9.62：刚加的文件马上备好缩略图
        return jsonReply(["ok": true, "added": n, "msg": tr("share.added", ["\(n)"])])
    }

    /// 单个移除：只记进不显示清单，磁盘上的文件一个字节都不动。
    private func removeShareFile(_ name: String?) -> String {
        guard let n = name, !n.isEmpty else {
            return jsonReply(["ok": false, "msg": tr("share.noRemove")]) }
        guard let it = hiddenItem(n) else {
            return jsonReply(["ok": false, "msg": tr("share.notInFolder")]) }
        _ = hiddenAdd([it])
        return jsonReply(["ok": true,
                          "msg": tr("share.removedOne")])
    }

    /// 清空：把当前可见条目全部记进不显示清单，已隐藏的不重复记。
    private func clearShareFiles() -> String {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: kShareDir)) ?? []
        let keys = Set(hiddenLoad().map { $0.key })
        var items: [HiddenItem] = []
        for name in names where !name.hasPrefix(".") && !name.hasSuffix(".part") {
            guard let it = hiddenItem(name), !keys.contains(it.key) else { continue }
            items.append(it)
        }
        let total = hiddenAdd(items)
        return jsonReply(["ok": true, "removed": items.count, "hidden": total,
                          "msg": items.count > 0
                            ? tr("share.removedMany", ["\(items.count)"])
                            : tr("share.empty")])
    }

    /// 恢复显示：从清单里摘掉一条或全部，文件本来就没被移动过。
    private func restoreShareFiles(_ payload: [String: Any]) -> String {
        let all = payload["all"] as? Bool ?? false
        let name = payload["name"] as? String
        if !all && (name ?? "").isEmpty {
            return jsonReply(["ok": false, "msg": tr("share.noRestore")]) }
        let n = hiddenDrop(name: all ? nil : name)
        return jsonReply(["ok": true, "restored": n,
                          "msg": n > 0 ? tr("share.restored", ["\(n)"]) : tr("share.nothingRestore")])
    }

    /// 换 WiFi 后旧 IP 失效：一键停掉再用新 IP 起，重新生成二维码。
    private func restartShare() -> String {
        stopShare()
        Thread.sleep(forTimeInterval: 0.4)
        return startShare()
    }

    private func revealShare(_ name: String?) -> String {
        try? FileManager.default.createDirectory(atPath: kShareDir,
                                                  withIntermediateDirectories: true)
        if let n = name, !n.isEmpty {
            let p = (kShareDir as NSString).appendingPathComponent((n as NSString).lastPathComponent)
            if FileManager.default.fileExists(atPath: p) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                return jsonReply(["ok": true])
            }
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: kShareDir))
        return jsonReply(["ok": true])
    }

    /// 拷贝共享文件：把文件本身写进系统剪贴板（等价于访达里对文件按 ⌘C），可在访达任意位置 ⌘V 粘贴出副本。
    private func copyShareFile(_ name: String?) -> String {
        guard let n = name, !n.isEmpty else { return jsonReply(["ok": false, "msg": tr("share.copyFileFail")]) }
        let safe = (n as NSString).lastPathComponent
        let p = (kShareDir as NSString).appendingPathComponent(safe)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue else {
            return jsonReply(["ok": false, "msg": tr("share.copyFileMissing")])
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.writeObjects([URL(fileURLWithPath: p) as NSURL])
        return jsonReply(ok ? ["ok": true, "msg": tr("share.copyFileOk")] : ["ok": false, "msg": tr("share.copyFileFail")])
    }

    /// 0.9.62：后台把共享目录里图片的缩略图备好。网页只读缓存，不生成、不卡顿；
    /// 新加的文件最迟下一次 20 秒刷新就能看到图。
    private func warmShareThumbs() {
        actionQueue.async {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: kShareDir) else {
                return
            }
            for n in names where !n.hasPrefix(".") && !n.hasSuffix(".part") {
                let fp = (kShareDir as NSString).appendingPathComponent(n)
                guard let a = try? FileManager.default.attributesOfItem(atPath: fp),
                      a[.type] as? FileAttributeType == .typeRegular,
                      let sz = a[.size] as? NSNumber,
                      let mt = a[.modificationDate] as? Date else { continue }
                _ = makeShareThumb(name: n, fullPath: fp, size: sz.int64Value,
                                   mtime: Int64(mt.timeIntervalSince1970))
            }
        }
    }

    private func shareStatus() -> String {
        // 子进程把 IP / 端口写进状态文件；前端轮询这里，就绪后立刻能拿到二维码。
        if shareURL.isEmpty, shareProc?.isRunning == true,
           let st = readShareState(), let u = st["url"] as? String {
            shareURL = u
            sharePort = st["port"] as? Int ?? 0
            shareStarting = false
        }
        // 启动超过 12 秒仍没就绪：停止显示「正在启动」，给出可操作的超时原因（进程保留继续等）。
        if shareStarting, let t0 = shareStartAt, Date().timeIntervalSince(t0) > 12 {
            shareStarting = false
            if shareLastError.isEmpty { shareLastError = tr("share.startTimeout") }
        }
        let running = shareProc?.isRunning == true && !shareURL.isEmpty
        var files: [[String: Any]] = []
        var total: Int64 = 0
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        let hidden = hiddenLoad()
        let hiddenKeys = Set(hidden.map { $0.key })
        if let names = try? FileManager.default.contentsOfDirectory(atPath: kShareDir) {
            for n in names where !n.hasPrefix(".") && !n.hasSuffix(".part") {
                let fp = (kShareDir as NSString).appendingPathComponent(n)
                guard let a = try? FileManager.default.attributesOfItem(atPath: fp),
                      a[.type] as? FileAttributeType == .typeRegular,
                      let sz = a[.size] as? NSNumber,
                      let mt = a[.modificationDate] as? Date else { continue }
                let im = Int64(mt.timeIntervalSince1970)
                if hiddenKeys.contains(hiddenKey(n, sz.int64Value, im)) {
                    continue          // 只是不显示，文件仍在磁盘上原处
                }
                total += sz.int64Value
                var row: [String: Any] = ["name": n, "size": sz.int64Value,
                                          "mtime": df.string(from: mt),
                                          "ts": mt.timeIntervalSince1970]
                // 0.9.62：只认后台已经备好的缓存，绝不在主线程临时生成图片
                if let rel = thumbRelPath(n, sz.int64Value, im),
                   FileManager.default.fileExists(
                       atPath: (kSupport as NSString).appendingPathComponent(rel)) {
                    row["thumb"] = rel
                }
                files.append(row)
            }
            files.sort { ($0["ts"] as? Double ?? 0) > ($1["ts"] as? Double ?? 0) }
        }
        var out: [String: Any] = ["ok": true, "running": running, "url": shareURL,
                                  "token": shareToken, "port": sharePort,
                                  "dir": kShareDir, "files": files,
                                  "total": total, "count": files.count,
                                  "hidden": hidden.map {
                                      ["name": $0.name, "size": $0.size] },
                                  "hiddenCount": hidden.count]
        if shareStarting { out["starting"] = true }
        if !shareLastError.isEmpty { out["error"] = shareLastError }
        // XFER-01：12 秒超时（或自检强制）——页面据此显示超时并可点「关闭」清掉半启动服务
        if !running && !shareStarting && shareLastError == tr("share.startTimeout") { out["timedOut"] = true }
        var loopback = false
        if running {
            let st = readShareState()
            let oldIP = st?["ip"] as? String ?? ""
            let curIP = currentLanIP()
            // 只有回环地址 = 没有可用的局域网 / Wi‑Fi：手机扫了也连不上，不能给可用二维码。
            loopback = oldIP.isEmpty || oldIP.hasPrefix("127.") || oldIP == "::1" || oldIP == "localhost"
            if loopback {
                out["loopback"] = true
                out["warning"] = tr("share.warnNoLan")
            } else if let q = qrBase64(shareURL) {
                out["qr"] = q
            }
            if !loopback && !curIP.isEmpty && !oldIP.isEmpty && curIP != oldIP {
                out["stale"] = true
                out["warning"] = tr("share.warnWifi")
            } else if !loopback && st?["tun"] as? Bool == true {
                out["warning"] = tr("share.warnTun")
            }
        }
        return jsonReply(out)
    }

    // MARK: 自检辅助（仅 LIUGUANG_SELFTEST 调用；普通启动不触发）

    /// 自检：直接走 App 自己的白名单动作（与网页按钮同一条 runAction 路径）。
    func selfTestRunAction(_ name: String, _ payload: [String: Any] = [:]) -> [String: Any] {
        // 原生动作（互传/窗口等）走 runNativeAction；纯 python 转发动作走 runAction（与网页按钮同一分发）。
        let s: String
        if nativeActions.contains(name) {
            s = runNativeAction(name, payload: payload)
        } else {
            s = runAction(name, payload: payload)
        }
        let d = s.data(using: .utf8) ?? Data()
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? ["ok": false, "msg": s]
    }

    /// 自检：流量总量状态项的 AX 名称/tooltip（MB-01）。
    func selfTestMenuBarAX() -> [String: Any] {
        var d: [String: Any] = ["expectedLabel": tr("status.ax.traffic")]
        if let b = statusItem.button {
            d["label"] = b.accessibilityLabel() ?? ""
            d["toolTip"] = b.toolTip ?? ""
            d["title"] = b.title
        }
        return d
    }

    /// 自检：强制「启动中且已超过 12 秒」状态，验证原生超时返回 timedOut/error 与页面「可点关闭」。
    func selfTestForceShareStartTimeout() {
        shareStarting = true
        shareStartAt = Date().addingTimeInterval(-13)
        shareLastError = ""
        shareURL = ""
        sharePort = 0
        shareToken = "selftest"
    }

    private func runAction(_ name: String, payload: [String: Any]) -> String {
        var jsonText = "{}"
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
           let s = String(data: data, encoding: .utf8) {
            jsonText = s
        }
        var env = ProcessInfo.processInfo.environment
        env = childEnv()
        env["TRAFFICBOARD_NATIVE"] = "1"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script, "action", name, jsonText]
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
        } catch {
            return jsonErrString(tr("err.startCollector"))
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = (String(data: data, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty
            ? jsonErrString(tr("err.noCollectorData")) : out
    }

    // MARK: - 开机自启（0.9.65：写 plist 只发生在用户主动开启时；状态读真实值）
    private func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 查 launchctl 的 disabled overrides 里本 App 的覆盖状态；nil 表示没有/查不到。
    private func launchdDisabledOverride() -> Bool? {
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        t.arguments = ["print-disabled", "gui/\(getuid())"]
        let pipe = Pipe()
        t.standardOutput = pipe
        t.standardError = Pipe()
        do { try t.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        t.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("\"\(kLabel)\"") {
                if s.contains("=> true") { return true }
                if s.contains("=> false") { return false }
            }
        }
        return nil
    }

    /// 真实状态：plist 存在且未被 launchctl disable 覆盖，才算开启。
    private func autostartEnabled() -> Bool {
        guard FileManager.default.fileExists(atPath: kPlist) else { return false }
        return launchdDisabledOverride() != true
    }

    @discardableResult
    private func runLaunchctl(_ args: [String]) -> Bool {
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        t.arguments = args
        t.standardOutput = Pipe()
        t.standardError = Pipe()
        do { try t.run() } catch { return false }
        t.waitUntilExit()
        return t.terminationStatus == 0
    }

    /// 仅用户主动开启时调用：XML 转义、ProcessType Background、不 bootstrap
    /// （避免当场起第二个实例；下次登录由 launchd 加载生效）。
    private func writeAutostartPlist() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: kSupport, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: (kPlist as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Label</key><string>\(escapeXML(kLabel))</string>
        <key>ProgramArguments</key><array><string>\(escapeXML(exePath))</string></array>
        <key>RunAtLoad</key><true/>
        <key>KeepAlive</key><false/>
        <key>ProcessType</key><string>Background</string>
        <key>LimitLoadToSessionType</key><string>Aqua</string>
        </dict></plist>
        """
        do {
            try xml.write(toFile: kPlist, atomically: true, encoding: .utf8)
            return true
        } catch { return false }
    }

    /// 开启/关闭开机自启并返回操作是否成功。
    private func setAutostart(_ on: Bool) -> Bool {
        let fm = FileManager.default
        let uid = getuid()
        if on {
            _ = runLaunchctl(["enable", "gui/\(uid)/\(kLabel)"])
            let wrote = writeAutostartPlist()
            if wrote { try? fm.removeItem(atPath: kOffFlag) }
            return wrote
        } else {
            _ = runLaunchctl(["bootout", "gui/\(uid)/\(kLabel)"])
            _ = runLaunchctl(["disable", "gui/\(uid)/\(kLabel)"])
            try? fm.removeItem(atPath: kPlist)
            try? "off".write(toFile: kOffFlag, atomically: true, encoding: .utf8)
            return !fm.fileExists(atPath: kPlist)
        }
    }

    @objc func toggleAutostart() {
        _ = setAutostart(!autostartEnabled())
    }

    /// 设置页的开机自启开关走这里；返回切换后的真实状态，不靠前端猜。
    private func appAutostartSwitch() -> String {
        let target = !autostartEnabled()
        let ok = setAutostart(target)
        let nowOn = autostartEnabled()
        let applied = ok && nowOn == target
        return jsonReply([
            "ok": applied,
            "on": nowOn,
            "plistExists": FileManager.default.fileExists(atPath: kPlist),
            "msg": applied
                ? (nowOn ? tr("autostart.enabled") : tr("autostart.disabled"))
                : tr("autostart.fail")])
    }

    @objc func quitApp() {
        // 真正的退出副作用（停定时器 / 还原代理开关 / 停互传）统一放在 applicationWillTerminate，
        // 这样 applicationShouldTerminate 里用户选「继续编辑」取消退出时，App 状态完全不受影响。
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// accessory = 菜单栏工具：不显示 Dock 图标、不出现在 Cmd+Tab
app.setActivationPolicy(.accessory)
app.run()
