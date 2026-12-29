import Foundation
import Security

// ==================== 0.10.0：版本比较（semver 语义） ====================
// 预发布段按「点分段」逐段比较，数字段按数值比较（beta.10 > beta.9），
// 同号时正式版 > 预发布版；构建元数据（+xxx）忽略。
func compareVersions(_ a: String, _ b: String) -> Int {
    func strip(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        if let i = t.firstIndex(of: "+") { t = String(t[..<i]) }
        return t
    }
    func parts(_ s: String) -> (core: [Int], pre: [String]) {
        let t = strip(s)
        let segs = t.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let coreStr = segs.first ?? ""
        let preStr = segs.count > 1 ? segs[1] : ""
        let core = coreStr.split(separator: ".").map { Int($0) ?? 0 }
        let pre = preStr.isEmpty ? [] : preStr.split(separator: ".").map(String.init)
        return (core, pre)
    }
    func cmpPre(_ x: [String], _ y: [String]) -> Int {
        if x.isEmpty && y.isEmpty { return 0 }
        if x.isEmpty { return 1 }      // 正式版 > 预发布
        if y.isEmpty { return -1 }
        let n = max(x.count, y.count)
        for i in 0..<n {
            if i >= x.count { return -1 }   // 前缀相同，短的小
            if i >= y.count { return 1 }
            let p = x[i], q = y[i]
            let pn = Int(p), qn = Int(q)
            switch (pn, qn) {
            case let (l?, r?):
                if l != r { return l > r ? 1 : -1 }
            case (_?, nil): return -1          // 数字标识符 < 字母标识符
            case (nil, _?): return 1
            case (nil, nil):
                if p != q { return p < q ? -1 : 1 }
            }
        }
        return 0
    }
    let pa = parts(a), pb = parts(b)
    let n = max(pa.core.count, pb.core.count)
    for i in 0..<n {
        let x = i < pa.core.count ? pa.core[i] : 0
        let y = i < pb.core.count ? pb.core[i] : 0
        if x != y { return x > y ? 1 : -1 }
    }
    return cmpPre(pa.pre, pb.pre)
}

// ==================== 使用统计 v2：匿名使用统计（schema 2） ====================
// 原生负责采集与队列持久化，页面只通知「活跃状态」。真开关（prefs key，缺省开启）：
// 关闭即停止采集与发送并清空本地队列；重新开启时生成新的 install_id 与 session。
// 事件：launch / active_start / heartbeat / active_end / action / exit（schema 2）。
// 兼容：仅当服务端返回 2xx 但既无 supported_events 也无 results（老实现）时，
// 退回 v1 的 open / exit；同一时刻只发一种口径，绝不双计数。
final class UsageStats {
    static let prefKey = "liuguang.usageEnabled"
    static let defaultEndpoint = "https://www.jianqingteng.com/qingtengfang/api/usage.php"
    static let schemaVersion = 2
    static let legacyProbeSeconds: TimeInterval = 24 * 3600

    /// 传输层注入点（测试用假 transport，生产用 URLSession）。
    typealias Transport = (URLRequest, @escaping (Data?, URLResponse?, Error?) -> Void) -> URLSessionDataTask?
    typealias Clock = () -> Double

    /// action 白名单：只允许这些动作名，绝不允许路径 / 文件名 / 内容。
    static let allowedActions: Set<String> = [
        "open_settings", "share_start", "share_stop", "share_add", "share_reveal",
        "export_csv", "refresh_now", "check_update",
        "open_update_site", "open_official_site", "open_data_folder",
        "quit_app", "uninstall_app", "stop_residual", "service_switch",
        "power_mode", "app_autostart", "clamshell_keep_awake", "language_change",
        "bluetooth_off_on_sleep", "quick_switch"
    ]

    let dataDir: String
    let version: String
    let prefs: UserDefaults
    let localeProvider: () -> String
    let launchDate: Date
    var sessionId: String

    let maxQueue = 5000
    let ttlSeconds: TimeInterval = 14 * 24 * 3600
    let maxBatch = 100
    let maxBodyBytes = 65536
    let maxDailyRequests = 500
    let httpTimeout: TimeInterval = 8
    var retryDelay: TimeInterval = 30
    let heartbeatInterval: TimeInterval = 45
    let maxActiveIntervalSeconds = 86400
    /// 进程退出前等待一次 flush 的上限，避免无限阻塞退出。
    var exitFlushWait: TimeInterval = 1.5
    /// 日志出口（只记 ID / 原因，不记任何用户内容）。
    var logHandler: (String) -> Void = { line in NSLog("[usage] %@", line) }

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.trafficboard.usage", qos: .utility)
    private let clock: Clock
    private let transport: Transport
    private let processStartMono: Double

    private var generation = 0

    // 本进程事件去重
    private var launchRecorded = false
    private var exitRecorded = false
    private var legacyOpenRecorded = false
    private var legacyExitRecorded = false

    // 活跃会话（aid + 区间起点单调时钟 + 已发出的最大 seq）
    private struct Active {
        let aid: String
        let startMono: Double
        var seq: Int
    }
    private var active: Active?
    private var heartbeatTimer: DispatchSourceTimer?

    // 上报状态
    private var inFlight = false
    private var inFlightTask: URLSessionDataTask?
    private var failures = 0
    private var retryNotBefore: TimeInterval = 0
    private var retryWorkItem: DispatchWorkItem?
    private var debounceWorkItem: DispatchWorkItem?
    private var waiters: [DispatchSemaphore] = []

    // 旧服务端降级（持久化在 usage-state.json 的 legacy / legacyUntil 字段）
    private var serverLegacy = false
    private var legacyUntil: TimeInterval = 0

    init(dataDir: String, version: String, prefs: UserDefaults,
         localeProvider: @escaping () -> String,
         clock: @escaping Clock = UsageStats.systemMonotonic,
         transport: Transport? = nil) {
        self.dataDir = dataDir
        self.version = version
        self.prefs = prefs
        self.localeProvider = localeProvider
        self.clock = clock
        self.sessionId = UsageStats.randomHex(6)   // 12 位 hex
        self.launchDate = Date()
        self.processStartMono = clock()
        self.transport = transport ?? { req, completion in
            let task = URLSession.shared.dataTask(with: req, completionHandler: completion)
            task.resume()
            return task
        }
        // 仅测试用：缩短重试等待，生产默认 30 秒
        if let e = ProcessInfo.processInfo.environment["LIUGUANG_USAGE_RETRY_DELAY"],
           let v = Double(e), v >= 0 { self.retryDelay = v }
        if let e = ProcessInfo.processInfo.environment["LIUGUANG_USAGE_EXIT_WAIT"],
           let v = Double(e), v >= 0 { self.exitFlushWait = v }
        let st = (dataDir as NSString).appendingPathComponent("usage-state.json")
        if let d = try? Data(contentsOf: URL(fileURLWithPath: st)),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let leg = o["legacy"] as? NSNumber, leg.boolValue {
            let until = (o["legacyUntil"] as? NSNumber)?.doubleValue ?? 0
            if until > Date().timeIntervalSince1970 {
                self.serverLegacy = true
                self.legacyUntil = until
            }
        }
    }

    // ---- 开关（真开关：prefs 持久化；缺省开启） ----
    static func prefEnabled(_ prefs: UserDefaults) -> Bool {
        if prefs.object(forKey: prefKey) == nil { return true }
        return prefs.bool(forKey: prefKey)
    }

    func isEnabled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return enabledLocked()
    }

    private func enabledLocked() -> Bool {
        if ProcessInfo.processInfo.environment["LIUGUANG_USAGE_DISABLED"] == "1" { return false }
        return UsageStats.prefEnabled(prefs)
    }

    /// 切换统计开关。关闭：停止采集/发送（取消定时器、重试、在途请求）并清空队列与状态。
    /// 开启：若此前是关闭状态，生成新的 install_id 与 session 并清空旧状态。
    @discardableResult
    func setEnabled(_ on: Bool) -> Bool {
        lock.lock()
        let wasOn = UsageStats.prefEnabled(prefs)
        prefs.set(on, forKey: UsageStats.prefKey)
        prefs.synchronize()
        if !on {
            generation += 1
            active = nil
            heartbeatTimer?.cancel(); heartbeatTimer = nil
            retryWorkItem?.cancel(); retryWorkItem = nil
            debounceWorkItem?.cancel(); debounceWorkItem = nil
            inFlightTask?.cancel(); inFlightTask = nil
            inFlight = false
            failures = 0
            retryNotBefore = 0
            serverLegacy = false
            legacyUntil = 0
            launchRecorded = false
            exitRecorded = false
            legacyOpenRecorded = false
            legacyExitRecorded = false
            clearQueueLocked()
            removeStateLocked()
            signalWaitersLocked()
            lock.unlock()
            return isEnabled()
        }
        if !wasOn {
            rotateInstallIdLocked()
            sessionId = UsageStats.randomHex(6)
            launchRecorded = false
            exitRecorded = false
            legacyOpenRecorded = false
            legacyExitRecorded = false
            failures = 0
            retryNotBefore = 0
            serverLegacy = false
            legacyUntil = 0
            removeStateLocked()
        }
        lock.unlock()
        return isEnabled()
    }

    func clearQueue() {
        lock.lock(); defer { lock.unlock() }
        clearQueueLocked()
    }

    private func clearQueueLocked() {
        let fm = FileManager.default
        try? fm.removeItem(atPath: queuePath)
        try? fm.removeItem(atPath: legacyQueuePath)
    }

    private func removeStateLocked() {
        try? FileManager.default.removeItem(atPath: statePath)
    }

    // ---- 路径 ----
    private var queuePath: String { (dataDir as NSString).appendingPathComponent("usage-queue.json") }
    private var legacyQueuePath: String { (dataDir as NSString).appendingPathComponent("usage-queue-v1.json") }
    private var installIdPath: String { (dataDir as NSString).appendingPathComponent("usage-install-id") }
    private var statePath: String { (dataDir as NSString).appendingPathComponent("usage-state.json") }

    var endpoint: String {
        if let e = ProcessInfo.processInfo.environment["LIUGUANG_USAGE_ENDPOINT"], !e.isEmpty { return e }
        return UsageStats.defaultEndpoint
    }

    // ---- 随机十六进制 ----
    static func randomHex(_ bytes: Int) -> String {
        var buf = [UInt8](repeating: 0, count: bytes)
        let status = buf.withUnsafeMutableBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return SecRandomCopyBytes(kSecRandomDefault, bytes, base)
        }
        if status != errSecSuccess {
            for i in 0..<bytes { buf[i] = UInt8.random(in: 0...255) }
        }
        return buf.map { String(format: "%02x", $0) }.joined()
    }

    /// 跨应用共享匿名设备 ID（随机 32 位 hex；只做同机多应用归并，不采集硬件信息）。
    static func sharedDeviceId() -> String {
        let fm = FileManager.default
        guard let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return "" }
        let dir = appSup.appendingPathComponent("QingTengFang", isDirectory: true)
        let file = dir.appendingPathComponent("device-id")
        if let raw = try? String(contentsOf: file, encoding: .utf8) {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t.count == 32 && t.allSatisfy({ $0.isHexDigit }) { return t }
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for i in 0..<16 { bytes[i] = UInt8.random(in: 0...255) }
        }
        let id = bytes.map { String(format: "%02x", $0) }.joined()
        let tmp = dir.appendingPathComponent("device-id.\(ProcessInfo.processInfo.processIdentifier).tmp")
        do {
            try id.write(to: tmp, atomically: false, encoding: .utf8)
            _ = try fm.replaceItemAt(file, withItemAt: tmp)
        } catch {
            try? id.write(to: file, atomically: true, encoding: .utf8)
        }
        if let raw = try? String(contentsOf: file, encoding: .utf8) {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t.count == 32 && t.allSatisfy({ $0.isHexDigit }) { return t }
        }
        return id
    }

    static func archName() -> String {
#if arch(arm64)
        return "arm64"
#elseif arch(x86_64)
        return "x64"
#else
        return "unknown"
#endif
    }

    /// 单调时钟（秒）：DispatchTime.uptimeNanoseconds 在 macOS 上不包含睡眠时间。
    static func systemMonotonic() -> Double {
        return Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }

    // ---- 安装 ID：32 位随机 hex，存 usage-install-id ----
    private func ensureInstallIdLocked() -> String? {
        let fm = FileManager.default
        if let s = try? String(contentsOfFile: installIdPath, encoding: .utf8) {
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if v.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil { return v }
        }
        let v = UsageStats.randomHex(16)   // 32 位 hex
        do {
            try fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            try v.write(toFile: installIdPath, atomically: true, encoding: .utf8)
        } catch {
            // 写不进去也返回本次生成的 ID，下次再试
        }
        return v
    }

    private func rotateInstallIdLocked() {
        let v = UsageStats.randomHex(16)
        do {
            try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            try v.write(toFile: installIdPath, atomically: true, encoding: .utf8)
        } catch {
            // 写失败时退回旧值/下次生成
        }
    }

    // ---- 状态文件（每日请求预算 + 旧服务端降级标记） ----
    private func readStateLocked() -> [String: Any] {
        if let d = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return o }
        return [:]
    }

    private func writeStateLocked(_ s: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: s, options: []) {
            try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: statePath), options: .atomic)
        }
    }

    private func persistLegacyLocked() {
        var s = readStateLocked()
        if serverLegacy {
            s["legacy"] = true
            s["legacyUntil"] = Int(legacyUntil)
        } else {
            s.removeValue(forKey: "legacy")
            s.removeValue(forKey: "legacyUntil")
        }
        writeStateLocked(s)
    }

    private func consumeRequestBudgetLocked() -> Bool {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: Date())
        var s = readStateLocked()
        var count = 0
        if let dd = s["day"] as? String, dd == day, let cc = s["count"] as? NSNumber {
            count = cc.intValue
        }
        if count >= maxDailyRequests { return false }
        s["day"] = day
        s["count"] = count + 1
        writeStateLocked(s)
        return true
    }

    // ---- 队列读写 ----
    private static let v2Types: Set<String> = ["launch", "active_start", "heartbeat", "active_end", "exit", "action"]

    /// 原子写：临时文件 + rename（同目录，同一文件系统）。
    @discardableResult
    private func atomicWriteLocked(_ data: Data, to path: String) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            let tmp = path + ".tmp." + UsageStats.randomHex(4)
            try data.write(to: URL(fileURLWithPath: tmp), options: [])
            let ok = tmp.withCString { src in path.withCString { dst in Darwin.rename(src, dst) == 0 } }
            if !ok { try? fm.removeItem(atPath: tmp) }
            return ok
        } catch {
            return false
        }
    }

    @discardableResult
    private func writeQueueLocked(_ q: [[String: Any]]) -> Bool {
        let obj: [String: Any] = ["schema": UsageStats.schemaVersion, "version": version, "events": q]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []) else { return false }
        return atomicWriteLocked(data, to: queuePath)
    }

    @discardableResult
    private func writeLegacyQueueLocked(_ q: [[String: Any]]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: q, options: []) else { return false }
        return atomicWriteLocked(data, to: legacyQueuePath)
    }

    /// eid：16 位小写 hex（randomHex(8)）。
    static func isValidEid(_ e: String) -> Bool {
        return e.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil
    }

    /// v2 队列：{"schema":2,"version":..,"events":[...]}。读到旧版数组（v1）时迁移到 v1 队列。
    private func readQueueLocked() -> [[String: Any]] {
        let fm = FileManager.default
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: queuePath)) else { return [] }
        guard let obj = try? JSONSerialization.jsonObject(with: d) else {
            try? fm.removeItem(atPath: queuePath)   // 损坏自动重建
            return []
        }
        var raw: [[String: Any]] = []
        if let dict = obj as? [String: Any] {
            guard let arr = dict["events"] as? [[String: Any]] else {
                try? fm.removeItem(atPath: queuePath)
                return []
            }
            raw = arr
        } else if let arr = obj as? [[String: Any]] {
            migrateV1ArrayLocked(arr)
            try? fm.removeItem(atPath: queuePath)
            return []
        } else {
            try? fm.removeItem(atPath: queuePath)
            return []
        }
        let now = Date().timeIntervalSince1970
        var out: [[String: Any]] = []
        for ev in raw {
            guard let type = ev["type"] as? String, UsageStats.v2Types.contains(type),
                  let t = ev["t"] as? NSNumber,
                  let eid = ev["eid"] as? String, UsageStats.isValidEid(eid) else { continue }
            if now - t.doubleValue > ttlSeconds { continue }
            out.append(ev)
        }
        if out.count > maxQueue { out.removeFirst(out.count - maxQueue) }
        if out.count != raw.count { writeQueueLocked(out) }
        return out
    }

    /// v1 队列：事件数组（open / exit）。旧客户端升级后遗留的队列也迁到这里，用 schema 1 补发。
    private func readLegacyQueueLocked() -> [[String: Any]] {
        let fm = FileManager.default
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: legacyQueuePath)) else { return [] }
        guard let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else {
            try? fm.removeItem(atPath: legacyQueuePath)
            return []
        }
        let now = Date().timeIntervalSince1970
        var out: [[String: Any]] = []
        for ev in arr {
            guard let type = ev["type"] as? String, type == "open" || type == "exit",
                  let t = ev["t"] as? NSNumber,
                  let eid = ev["eid"] as? String, !eid.isEmpty else { continue }
            if now - t.doubleValue > ttlSeconds { continue }
            out.append(ev)
        }
        if out.count > maxQueue { out.removeFirst(out.count - maxQueue) }
        if out.count != arr.count { writeLegacyQueueLocked(out) }
        return out
    }

    private func migrateV1ArrayLocked(_ arr: [[String: Any]]) {
        let now = Date().timeIntervalSince1970
        var v1 = readLegacyQueueLocked()
        var seen = Set(v1.compactMap { $0["eid"] as? String })
        for ev in arr {
            guard let type = ev["type"] as? String, type == "open" || type == "exit",
                  let t = ev["t"] as? NSNumber,
                  let eid = ev["eid"] as? String, !eid.isEmpty, !seen.contains(eid) else { continue }
            if now - t.doubleValue > ttlSeconds { continue }
            v1.append(ev)
            seen.insert(eid)
        }
        if v1.count > maxQueue { v1.removeFirst(v1.count - maxQueue) }
        writeLegacyQueueLocked(v1)
    }

    @discardableResult
    private func enqueueLocked(_ events: [[String: Any]]) -> Bool {
        var q = readQueueLocked()
        q.append(contentsOf: events)
        if q.count > maxQueue { q.removeFirst(q.count - maxQueue) }
        return writeQueueLocked(q)
    }

    @discardableResult
    private func enqueueLegacyLocked(_ events: [[String: Any]]) -> Bool {
        var q = readLegacyQueueLocked()
        q.append(contentsOf: events)
        if q.count > maxQueue { q.removeFirst(q.count - maxQueue) }
        return writeLegacyQueueLocked(q)
    }

    // ---- 事件构造（schema 2 公共字段：eid / type / t / version / session） ----
    private func baseEvent(type: String) -> [String: Any] {
        return [
            "eid": UsageStats.randomHex(8),   // 16 位 hex
            "type": type,
            "t": Int(Date().timeIntervalSince1970),
            "version": version,
            "session": sessionId
        ]
    }

    // ---- action props 清洗：只留短键、string/number/bool，总大小 ≤ 512 字节；带路径形态的丢弃 ----
    static func sanitizeProps(_ props: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (k, v) in props {
            guard k.count >= 1, k.count <= 32,
                  k.range(of: "^[A-Za-z0-9_.-]{1,32}$", options: .regularExpression) != nil else { continue }
            if let s = v as? String {
                // 拒绝路径分隔符、盘符/协议冒号、~ 以及像文件名的后缀（secret.txt / data.csv）
                let pathLike = s.contains("/") || s.contains("\\") || s.contains("~") || s.contains(":")
                    || s.range(of: "\\.[A-Za-z0-9]{1,8}$", options: .regularExpression) != nil
                if s.count <= 64 && !pathLike {
                    out[k] = s
                }
            } else if let n = v as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() {
                    out[k] = n.boolValue
                } else if let d = v as? Double {
                    if d.isFinite { out[k] = d }
                } else {
                    out[k] = n.doubleValue
                }
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: []), data.count <= 512 else {
            return [:]
        }
        return out
    }

    // ---- launch：每次进程启动一次（入队成功才算记下） ----
    func launch() {
        lock.lock()
        guard enabledLocked() else { lock.unlock(); return }
        maybeEndLegacyProbeLocked()
        if launchRecorded { lock.unlock(); return }
        if serverLegacy {
            if legacyOpenRecorded {
                launchRecorded = true
            } else if enqueueLegacyLocked([baseEvent(type: "open")]) {
                legacyOpenRecorded = true
                launchRecorded = true
            }
        } else {
            if enqueueLocked([baseEvent(type: "launch")]) {
                launchRecorded = true
            }
        }
        lock.unlock()
        flushNow()
    }

    private func maybeEndLegacyProbeLocked() {
        guard serverLegacy, legacyUntil > 0, Date().timeIntervalSince1970 > legacyUntil else { return }
        serverLegacy = false
        legacyUntil = 0
        persistLegacyLocked()
    }

    // ---- 活跃区间：becameVisible → active_start；becameHidden → active_end（不发 exit） ----
    func becameVisible(reason: String) {
        let allowed = ["open", "foreground", "visible"]
        let r = allowed.contains(reason) ? reason : "visible"
        lock.lock()
        guard enabledLocked() else { lock.unlock(); return }
        if serverLegacy || active != nil { lock.unlock(); return }
        let aid = UsageStats.randomHex(8)   // 16 位 hex
        active = Active(aid: aid, startMono: clock(), seq: 0)
        var ev = baseEvent(type: "active_start")
        ev["aid"] = aid
        ev["reason"] = r
        _ = enqueueLocked([ev])
        scheduleHeartbeatLocked()
        lock.unlock()
        flushNow()
    }

    func becameHidden(reason: String) {
        let allowed = ["idle", "hidden", "minimized", "window_closed", "suspend", "lock", "quit", "logout", "page_hidden", "other"]
        let r = allowed.contains(reason) ? reason : "other"
        lock.lock()
        guard enabledLocked() else { lock.unlock(); return }
        guard let a = active else { lock.unlock(); return }
        let elapsed = clock() - a.startMono
        let secs = max(0, min(maxActiveIntervalSeconds, Int(elapsed.rounded(.down))))
        active = nil
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        var ev = baseEvent(type: "active_end")
        ev["aid"] = a.aid
        ev["seq"] = a.seq + 1
        ev["active_s"] = secs
        ev["reason"] = r
        _ = enqueueLocked([ev])
        lock.unlock()
        flushNow()
    }

    private func scheduleHeartbeatLocked() {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        let interval = heartbeatInterval
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.heartbeatTick() }
        heartbeatTimer = timer
        timer.resume()
    }

    /// 30–60s 心跳（默认 45s，由单调时钟计算累计活跃秒）。internal 便于单测直接驱动。
    func heartbeatTick() {
        lock.lock()
        guard enabledLocked(), var a = active else {
            heartbeatTimer?.cancel(); heartbeatTimer = nil
            lock.unlock()
            return
        }
        let elapsed = clock() - a.startMono
        if elapsed >= Double(maxActiveIntervalSeconds) {
            // 跨天：结束当前区间并续开新区间（不休息，不丢活跃时间）
            var endEv = baseEvent(type: "active_end")
            endEv["aid"] = a.aid
            endEv["seq"] = a.seq + 1
            endEv["active_s"] = maxActiveIntervalSeconds
            endEv["reason"] = "other"
            let aid2 = UsageStats.randomHex(8)
            active = Active(aid: aid2, startMono: clock(), seq: 0)
            var startEv = baseEvent(type: "active_start")
            startEv["aid"] = aid2
            startEv["reason"] = "visible"
            _ = enqueueLocked([endEv, startEv])
            maybeFlushAfterBulkLocked()
            lock.unlock()
            return
        }
        a.seq += 1
        active = a
        let secs = max(0, min(maxActiveIntervalSeconds, Int(elapsed.rounded(.down))))
        var ev = baseEvent(type: "heartbeat")
        ev["aid"] = a.aid
        ev["seq"] = a.seq
        ev["active_s"] = secs
        _ = enqueueLocked([ev])
        maybeFlushAfterBulkLocked()
        lock.unlock()
    }

    private func maybeFlushAfterBulkLocked() {
        let pending = readQueueLocked().count + readLegacyQueueLocked().count
        scheduleDebouncedFlushLocked(after: pending >= 15 ? 1 : 25)
    }

    private func scheduleDebouncedFlushLocked(after delay: TimeInterval) {
        if debounceWorkItem != nil { return }
        let gen = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            self.debounceWorkItem = nil
            let ok = self.generation == gen
            self.lock.unlock()
            if ok { self.flushNow() }
        }
        debounceWorkItem = item
        ioQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // ---- 动作事件：白名单 + 无路径/文件名/内容 ----
    func recordAction(_ name: String, props: [String: Any] = [:]) {
        guard UsageStats.allowedActions.contains(name) else { return }
        lock.lock()
        guard enabledLocked(), !serverLegacy else { lock.unlock(); return }
        var ev = baseEvent(type: "action")
        ev["action"] = name
        let safe = UsageStats.sanitizeProps(props)
        if !safe.isEmpty { ev["props"] = safe }
        _ = enqueueLocked([ev])
        maybeFlushAfterBulkLocked()
        lock.unlock()
    }

    // ---- 退出：进程退出前唯一 exit 事件；先写队列，再同步等待本次 flush（有上限） ----
    func recordExit() {
        lock.lock()
        guard enabledLocked(), !exitRecorded else { lock.unlock(); return }
        exitRecorded = true
        let uptime = max(0, Int((clock() - processStartMono).rounded(.down)))
        if serverLegacy {
            guard !legacyExitRecorded else { lock.unlock(); return }
            legacyExitRecorded = true
            var ev = baseEvent(type: "exit")
            ev["duration_s"] = uptime
            ev["uptime_s"] = uptime
            _ = enqueueLegacyLocked([ev])
        } else {
            if let a = active {
                let elapsed = clock() - a.startMono
                let secs = max(0, min(maxActiveIntervalSeconds, Int(elapsed.rounded(.down))))
                active = nil
                heartbeatTimer?.cancel(); heartbeatTimer = nil
                var ev = baseEvent(type: "active_end")
                ev["aid"] = a.aid
                ev["seq"] = a.seq + 1
                ev["active_s"] = secs
                ev["reason"] = "quit"
                _ = enqueueLocked([ev])
            }
            var ev = baseEvent(type: "exit")
            ev["uptime_s"] = uptime
            ev["duration_s"] = uptime   // 兼容旧字段命名
            _ = enqueueLocked([ev])
        }
        debounceWorkItem?.cancel(); debounceWorkItem = nil
        retryWorkItem?.cancel(); retryWorkItem = nil
        lock.unlock()
        flushAndWait(timeout: exitFlushWait)
    }

    // ---- 组包与上报 ----
    private func buildPayload(installId: String, events: [[String: Any]], schema: Int, batchVersion: String) -> [String: Any] {
        let pv = ProcessInfo.processInfo.operatingSystemVersion
        let osVer = "\(pv.majorVersion).\(pv.minorVersion).\(pv.patchVersion)"
        return [
            "schema": schema,
            "app": "liuguang",
            "install_id": installId,
            "version": batchVersion,
            "platform": "macos",
            "arch": UsageStats.archName(),
            "os_version": osVer,
            "locale": localeProvider(),
            "channel": "liuguang",
            "tz_offset": TimeZone.current.secondsFromGMT() / 60,
            "device_id": UsageStats.sharedDeviceId(),
            "events": events
        ]
    }

    @discardableResult
    private func dropEidsLocked(_ eids: [String], schema: Int) -> Bool {
        if eids.isEmpty { return false }
        let ids = Set(eids)
        if schema == 1 {
            let q = readLegacyQueueLocked()
            let keep = q.filter { ev in
                guard let e = ev["eid"] as? String else { return true }
                return !ids.contains(e)
            }
            if keep.count == q.count { return false }
            writeLegacyQueueLocked(keep)
            return true
        }
        let q = readQueueLocked()
        let keep = q.filter { ev in
            guard let e = ev["eid"] as? String else { return true }
            return !ids.contains(e)
        }
        if keep.count == q.count { return false }
        writeQueueLocked(keep)
        return true
    }

    private func takeWaitersLocked() -> [DispatchSemaphore] {
        let ws = waiters
        waiters = []
        return ws
    }

    private func signalWaitersLocked() {
        for w in takeWaitersLocked() { w.signal() }
    }

    private func nextBackoffLocked() -> TimeInterval {
        failures += 1
        let exp = Double(min(failures - 1, 5))
        return min(retryDelay * pow(2.0, exp), 600)
    }

    private func scheduleRetryLocked(after delay: TimeInterval) {
        retryWorkItem?.cancel()
        retryNotBefore = Date().timeIntervalSince1970 + delay
        let gen = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            self.retryWorkItem = nil
            let ok = self.generation == gen
            self.lock.unlock()
            if ok { self.flushNow() }
        }
        retryWorkItem = item
        ioQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    static func parseRetryAfter(_ value: String?, now: TimeInterval) -> TimeInterval? {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        if let secs = Double(v) { return secs }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = f.date(from: v) { return max(0, d.timeIntervalSince1970 - now) }
        return nil
    }

    /// 立即（或在退避限制内尽快）上报一批。返回 true 表示本次启动/等待了一个在途请求（调用方应等 sem）。
    @discardableResult
    func flushNow(waitingOn sem: DispatchSemaphore? = nil) -> Bool {
        lock.lock()
        guard enabledLocked() else {
            sem?.signal()
            lock.unlock()
            return false
        }
        if inFlight {
            if let sem = sem { waiters.append(sem) }
            lock.unlock()
            return true
        }
        let now = Date().timeIntervalSince1970
        if now < retryNotBefore {
            sem?.signal()
            lock.unlock()
            return false
        }
        // 选择队列：v2 优先；legacy 模式（或 v2 为空）时补发 v1 队列
        var schema = 2
        var batch: [[String: Any]] = []
        let q2 = readQueueLocked()
        if !q2.isEmpty && !serverLegacy {
            batch = Array(q2.prefix(maxBatch))
            schema = 2
        } else {
            let q1 = readLegacyQueueLocked()
            if !q1.isEmpty {
                batch = Array(q1.prefix(maxBatch))
                schema = 1
            }
        }
        if batch.isEmpty {
            sem?.signal()
            lock.unlock()
            return false
        }
        guard let iid = ensureInstallIdLocked() else {
            sem?.signal()
            lock.unlock()
            return false
        }
        if !consumeRequestBudgetLocked() {
            sem?.signal()
            lock.unlock()
            return false
        }
        let batchVersion = (batch.first?["version"] as? String) ?? version
        var chosen: [[String: Any]] = []
        var body = Data()
        for n in stride(from: min(batch.count, maxBatch), through: 1, by: -1) {
            let candidate = Array(batch.prefix(n))
            if let d = try? JSONSerialization.data(withJSONObject: buildPayload(installId: iid, events: candidate, schema: schema, batchVersion: batchVersion), options: []),
               d.count <= maxBodyBytes {
                chosen = candidate
                body = d
                break
            }
        }
        if chosen.isEmpty {
            sem?.signal()
            lock.unlock()
            return false
        }
        guard let url = URL(string: endpoint) else {
            scheduleRetryLocked(after: retryDelay)
            sem?.signal()
            lock.unlock()
            return false
        }
        inFlight = true
        let gen = generation
        if let sem = sem { waiters.append(sem) }
        lock.unlock()

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = httpTimeout
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("liuguang/\(batchVersion)", forHTTPHeaderField: "User-Agent")
        req.httpBody = body
        let task = transport(req) { [weak self] data, resp, err in
            guard let self = self else { return }
            self.handleResponse(sent: chosen, schema: schema, generation: gen,
                                data: data, response: resp, error: err)
        }
        lock.lock()
        if generation == gen && enabledLocked() {
            inFlightTask = task
        } else {
            task?.cancel()
        }
        lock.unlock()
        return true
    }

    /// 进程退出前的尽力同步 flush：每批等回执（有总时限），队列还有剩且没有进入退避就继续下一批。
    private func flushAndWait(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let sem = DispatchSemaphore(value: 0)
            let wait = flushNow(waitingOn: sem)
            if !wait { break }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            _ = sem.wait(timeout: .now() + remaining)
            lock.lock()
            let pending = readQueueLocked().count + readLegacyQueueLocked().count
            lock.unlock()
            if pending == 0 { break }
        }
    }

    private func handleResponse(sent: [[String: Any]], schema: Int, generation gen: Int,
                                data: Data?, response: URLResponse?, error: Error?) {
        var logs: [String] = []
        lock.lock()
        inFlight = false
        inFlightTask = nil
        if gen != generation || !enabledLocked() {
            // 开关已关闭 / 代际已变：不碰队列，只唤醒等待者
            signalWaitersLocked()
            lock.unlock()
            return
        }
        let sentIds = sent.compactMap { $0["eid"] as? String }
        let http = response as? HTTPURLResponse
        let now = Date().timeIntervalSince1970
        var retryAfter: TimeInterval? = nil
        var removedAny = false
        var nextDelay: TimeInterval? = nil

        if error != nil {
            retryAfter = nextBackoffLocked()
        } else if let http = http, (200..<300).contains(http.statusCode) {
            var obj: [String: Any] = [:]
            if let data = data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { obj = o }
            let okFalse: Bool = {
                if let b = obj["ok"] as? Bool { return !b }
                if let n = obj["ok"] as? NSNumber { return !n.boolValue }
                return false
            }()
            if okFalse {
                retryAfter = nextBackoffLocked()
                logs.append("server returned ok=false; will retry")
            } else if obj["supported_events"] != nil {
                // 新服务端：按每事件回执删除
                failures = 0
                if let results = obj["results"] as? [[String: Any]] {
                    var byEid: [String: [String: Any]] = [:]
                    for r in results {
                        if let e = r["eid"] as? String { byEid[e] = r }
                    }
                    var remove: [String] = []
                    var missing = 0
                    for eid in sentIds {
                        guard let r = byEid[eid] else { missing += 1; continue }
                        let st = (r["status"] as? String) ?? ""
                        if st == "accepted" || st == "duplicate" {
                            remove.append(eid)
                        } else if st == "rejected" {
                            remove.append(eid)   // 带原因记日志丢弃，不静默吞掉
                            logs.append("rejected \(eid): \((r["reason"] as? String) ?? "unknown")")
                        } else {
                            missing += 1
                        }
                    }
                    removedAny = dropEidsLocked(remove, schema: schema)
                    if missing > 0 {
                        // 没拿到回执的事件保留待重发（服务端按 eid 去重）
                        retryAfter = nextBackoffLocked()
                        logs.append("\(missing) event(s) without receipt; will retry")
                    }
                } else {
                    // 新服务端但无 results：按整体计数判断是否全部落库
                    let accepted = (obj["accepted"] as? NSNumber)?.intValue ?? 0
                    let duplicates = (obj["duplicates"] as? NSNumber)?.intValue ?? 0
                    if accepted + duplicates >= sentIds.count && !sentIds.isEmpty {
                        removedAny = dropEidsLocked(sentIds, schema: schema)
                    } else {
                        retryAfter = nextBackoffLocked()
                    }
                }
            } else {
                // 2xx 但没有 supported_events：老服务端
                if schema == 2 {
                    switchToLegacyLocked(now: now, logs: &logs)
                } else {
                    // schema 1 发老服务端：2xx 即接受
                    failures = 0
                    removedAny = dropEidsLocked(sentIds, schema: 1)
                }
            }
        } else if let http = http, http.statusCode == 429 {
            let ra = UsageStats.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: now) ?? 60
            retryAfter = min(max(ra, 1), 86400)
            logs.append("HTTP 429; Retry-After \(Int(retryAfter!))s")
        } else if let http = http, http.statusCode == 404 || http.statusCode == 405 || http.statusCode == 410 {
            // 接口还没部署 / 下线：保留队列（受上限约束），6 小时后再试
            logs.append("endpoint unavailable: HTTP \(http.statusCode)")
            retryNotBefore = now + 6 * 3600
        } else if let http = http, (400..<500).contains(http.statusCode) {
            // 请求级错误（429 已处理）：丢这一批避免卡死队列
            failures = 0
            removedAny = dropEidsLocked(sentIds, schema: schema)
            logs.append("dropped batch after HTTP \(http.statusCode)")
        } else {
            retryAfter = nextBackoffLocked()
        }

        _ = removedAny
        if let delay = retryAfter {
            scheduleRetryLocked(after: delay)
        } else if nextDelay == nil {
            nextDelay = 0.3
        }
        if retryAfter == nil, let d = nextDelay {
            let pending2 = readQueueLocked().count
            let pending1 = readLegacyQueueLocked().count
            if pending2 + pending1 > 0 { scheduleDebouncedFlushLocked(after: d) }
        }
        let ws = takeWaitersLocked()
        lock.unlock()
        for line in logs { logHandler(line) }
        for w in ws { w.signal() }
    }

    /// 老服务端只认 schema 1 的 open / exit：清掉它不会接收的 v2 事件，停掉活跃区间，
    /// 改发 v1 open（本进程一次），24 小时后再探测 v2。
    private func switchToLegacyLocked(now: TimeInterval, logs: inout [String]) {
        logs.append("server has no v2 support; switching to legacy open/exit")
        serverLegacy = true
        legacyUntil = now + UsageStats.legacyProbeSeconds
        persistLegacyLocked()
        active = nil
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        retryWorkItem?.cancel(); retryWorkItem = nil
        debounceWorkItem?.cancel(); debounceWorkItem = nil
        retryNotBefore = 0
        failures = 0
        try? FileManager.default.removeItem(atPath: queuePath)
        if !legacyOpenRecorded {
            if enqueueLegacyLocked([baseEvent(type: "open")]) { legacyOpenRecorded = true }
        }
    }
}

// ==================== 0.10.0：官网更新清单解析（独立函数便于单测） ====================
func parseUpdatePayload(_ data: Data?, _ response: URLResponse?, _ error: Error?,
                        currentVersion: String, channel: String, site: String,
                        downloadPage: String) -> [String: Any] {
    if let error = error {
        return ["ok": false, "msg": tr("update.netFail") + error.localizedDescription]
    }
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
        return ["ok": false, "msg": tr("update.badResp")]
    }
    guard let data = data,
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        return ["ok": false, "msg": tr("update.badData")]
    }
    var appObj: [String: Any]?
    if let arr = root["apps"] as? [[String: Any]] {
        appObj = arr.first { ($0["slug"] as? String) == channel }
    } else if let dict = root["apps"] as? [String: Any] {
        appObj = dict[channel] as? [String: Any]
    } else if root["slug"] as? String == channel {
        appObj = root
    }
    guard let app = appObj else {
        return ["ok": false, "msg": tr("update.noRelease")]
    }
    // 兼容 versions.macos / versions 数组 / 平铺字段三种形态
    var ver: [String: Any] = app
    if let dict = app["versions"] as? [String: Any] {
        if let mac = dict["macos"] as? [String: Any] { ver = mac }
        else if let first = dict.values.first as? [String: Any] { ver = first }
    } else if let arr = app["versions"] as? [[String: Any]] {
        let macs = arr.filter { (($0["platform"] as? String) ?? "macos") == "macos" }
        if let pick = macs.max(by: { compareVersions(($0["version"] as? String) ?? "", ($1["version"] as? String) ?? "") < 0 }) {
            ver = pick
        } else if let pick = arr.first {
            ver = pick
        }
    }
    let latest = (ver["version"] as? String) ?? (app["version"] as? String) ?? ""
    guard !latest.isEmpty else {
        return ["ok": false, "msg": tr("update.noVersion")]
    }
    let notes = (ver["notes"] as? String) ?? (app["notes"] as? String) ?? ""
    var url = (ver["url"] as? String) ?? (ver["download"] as? String) ?? (ver["file"] as? String) ?? ""
    if url.isEmpty { url = downloadPage }
    // 契约：url 已是绝对 URL，直接用不重复拼 host；旧版相对路径兜底补域名。
    if url.hasPrefix("/") {
        url = "https://www.jianqingteng.com" + url
    } else if !url.hasPrefix("http://") && !url.hasPrefix("https://") {
        url = site + "/" + url
    }
    let hasUpdate = compareVersions(latest, currentVersion) > 0
    var out: [String: Any] = [
        "ok": true,
        "hasUpdate": hasUpdate,
        "current": currentVersion,
        "latest": latest,
        "notes": notes,
        "date": (ver["date"] as? String) ?? "",
        "minSystem": (ver["minSystem"] as? String) ?? "",
        "sha256": (ver["sha256"] as? String) ?? "",
        "url": url,
        "downloadPage": downloadPage,
        "msg": hasUpdate ? tr("update.hasUpdate", [latest]) : tr("update.latest", [currentVersion])
    ]
    if let sz = ver["size"] as? NSNumber { out["size"] = sz.intValue }
    return out
}
