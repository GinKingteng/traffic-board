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

// ==================== 0.10.0：匿名使用统计 ====================
// 只记录 open / exit 两个事件；本地队列 + 原子写；失败静默保留、下次补报；
// 不阻塞主线程/菜单栏/窗口；关闭开关即清空队列并停止采集。
final class UsageStats {
    static let prefKey = "liuguang.usageEnabled"
    static let defaultEndpoint = "https://www.jianqingteng.com/qingtengfang/api/usage.php"

    let dataDir: String
    let version: String
    let prefs: UserDefaults
    let localeProvider: () -> String
    let sessionId: String
    let launchDate: Date

    let maxQueue = 200
    let ttlSeconds: TimeInterval = 30 * 24 * 3600
    let maxBatch = 100
    let maxBodyBytes = 65536
    let maxDailyRequests = 20
    let httpTimeout: TimeInterval = 8
    var retryDelay: TimeInterval = 30

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.trafficboard.usage", qos: .utility)
    private var openRecorded = false
    private var exitRecorded = false
    private var retryUsed = false
    private var inFlight = false
    private var stoppedThisRun = false
    private var budgetInMemory = 0

    init(dataDir: String, version: String, prefs: UserDefaults, localeProvider: @escaping () -> String) {
        self.dataDir = dataDir
        self.version = version
        self.prefs = prefs
        self.localeProvider = localeProvider
        self.sessionId = UsageStats.randomHex(6)   // 12 位 hex
        self.launchDate = Date()
        // 仅测试用：缩短延时重试等待，生产默认 30 秒
        if let e = ProcessInfo.processInfo.environment["LIUGUANG_USAGE_RETRY_DELAY"],
           let v = Double(e), v >= 0 { self.retryDelay = v }
    }

    // ---- 匿名统计开关 ----
    static func prefEnabled(_ prefs: UserDefaults) -> Bool {
        if prefs.object(forKey: prefKey) == nil { return true }
        return prefs.bool(forKey: prefKey)
    }
    func isEnabled() -> Bool {
        if ProcessInfo.processInfo.environment["LIUGUANG_USAGE_DISABLED"] == "1" { return false }
        if stoppedThisRun { return false }
        return UsageStats.prefEnabled(prefs)
    }
    @discardableResult
    func setEnabled(_ on: Bool) -> Bool {
        prefs.set(on, forKey: UsageStats.prefKey)
        prefs.synchronize()
        if !on {
            stoppedThisRun = true
            clearQueue()
        }
        return on
    }
    func clearQueue() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(atPath: queuePath)
    }

    // ---- 路径 ----
    private var queuePath: String { (dataDir as NSString).appendingPathComponent("usage-queue.json") }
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

    static func archName() -> String {
#if arch(arm64)
        return "arm64"
#elseif arch(x86_64)
        return "x64"
#else
        return "unknown"
#endif
    }

    // ---- 安装 ID：32 位随机 hex，存 usage-install-id ----
    private func installIdLocked() -> String? {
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

    // ---- 队列读写 ----
    private func readQueueLocked() -> [[String: Any]] {
        let fm = FileManager.default
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: queuePath)) else { return [] }
        guard let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else {
            try? fm.removeItem(atPath: queuePath)   // 损坏自动重建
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
        if out.count != arr.count {
            // 过期 / 无效 / 超上限的事件顺手从磁盘清掉，TTL 与上限不只是读取时过滤
            writeQueueLocked(out)
        }
        return out
    }

    private func writeQueueLocked(_ q: [[String: Any]]) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: q, options: [])
            let tmp = queuePath + ".tmp." + UsageStats.randomHex(4)
            try data.write(to: URL(fileURLWithPath: tmp), options: [])
            let ok = tmp.withCString { src in
                queuePath.withCString { dst in Darwin.rename(src, dst) == 0 }
            }
            if !ok { try? fm.removeItem(atPath: tmp) }
        } catch {
            // 静默失败
        }
    }

    private func makeEvent(type: String, at date: Date, duration: Int? = nil) -> [String: Any] {
        var ev: [String: Any] = [
            "eid": UsageStats.randomHex(8),   // 16 位 hex（16–32 位范围内）
            "type": type,
            "t": Int(date.timeIntervalSince1970),
            "version": version,
            "session": sessionId
        ]
        if let d = duration, type == "exit" {
            ev["duration_s"] = max(0, min(86400, d))
        }
        return ev
    }

    // ---- 每日请求上限（持久化 state 文件） ----
    private func consumeRequestBudgetLocked() -> Bool {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: Date())
        var count = 0
        if let d = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let dd = o["day"] as? String, dd == day,
           let cc = o["count"] as? NSNumber {
            count = cc.intValue
        }
        if count >= maxDailyRequests { return false }
        count += 1
        budgetInMemory = count
        if let data = try? JSONSerialization.data(withJSONObject: ["day": day, "count": count], options: []) {
            try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: statePath), options: .atomic)
        }
        return true
    }

    // ---- 启动：入队 open 并异步上报（从不阻塞调用线程） ----
    func launch() {
        guard isEnabled() else { return }
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            if self.openRecorded || !self.isEnabled() { self.lock.unlock(); return }
            self.openRecorded = true
            var q = self.readQueueLocked()
            q.append(self.makeEvent(type: "open", at: Date()))
            if q.count > self.maxQueue { q.removeFirst(q.count - self.maxQueue) }
            self.writeQueueLocked(q)
            self.lock.unlock()
            self.flushNow()
        }
    }

    // ---- 退出：同步写本地队列，不联网 ----
    func recordExit() {
        guard isEnabled() else { return }
        lock.lock(); defer { lock.unlock() }
        if exitRecorded || !isEnabled() { return }
        exitRecorded = true
        var q = readQueueLocked()
        let dur = Int(max(0, Date().timeIntervalSince(launchDate)))
        q.append(makeEvent(type: "exit", at: Date(), duration: dur))
        if q.count > maxQueue { q.removeFirst(q.count - maxQueue) }
        writeQueueLocked(q)
    }

    // ---- 组包与上报 ----
    private func buildPayload(installId: String, events: [[String: Any]]) -> [String: Any] {
        let pv = ProcessInfo.processInfo.operatingSystemVersion
        let osVer = "\(pv.majorVersion).\(pv.minorVersion).\(pv.patchVersion)"
        return [
            "schema": 1,
            "app": "liuguang",
            "install_id": installId,
            "version": version,
            "platform": "macos",
            "arch": UsageStats.archName(),
            "os_version": osVer,
            "locale": localeProvider(),
            "channel": "liuguang",
            "tz_offset": TimeZone.current.secondsFromGMT() / 60,
            "events": events
        ]
    }

    func flushNow() {
        guard isEnabled() else { return }
        lock.lock()
        if inFlight { lock.unlock(); return }
        let q = readQueueLocked()
        if q.isEmpty { lock.unlock(); return }
        guard let iid = installIdLocked() else { lock.unlock(); return }
        if !consumeRequestBudgetLocked() { lock.unlock(); return }
        var batch: [[String: Any]] = []
        var body = Data()
        let upper = min(maxBatch, q.count)
        if upper > 0 {
            for n in stride(from: upper, through: 1, by: -1) {
                let candidate = Array(q.prefix(n))
                let payload = buildPayload(installId: iid, events: candidate)
                if let d = try? JSONSerialization.data(withJSONObject: payload, options: []),
                   d.count <= maxBodyBytes {
                    batch = candidate
                    body = d
                    break
                }
            }
        }
        if batch.isEmpty { lock.unlock(); return }
        guard let url = URL(string: endpoint) else {
            inFlight = false
            lock.unlock()
            scheduleRetry()
            return
        }
        inFlight = true
        lock.unlock()

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = httpTimeout
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("liuguang/\(version)", forHTTPHeaderField: "User-Agent")
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            self.ioQueue.async {
                self.handleResponse(sent: batch, data: data, response: resp, error: err)
            }
        }.resume()
    }

    private func scheduleRetry() {
        if !isEnabled() || retryUsed { return }
        retryUsed = true
        ioQueue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            self?.flushNow()
        }
    }

    private func handleResponse(sent: [[String: Any]], data: Data?, response: URLResponse?, error: Error?) {
        lock.lock()
        inFlight = false
        if !isEnabled() { lock.unlock(); return }
        var drop = false
        var retry = false
        if error != nil {
            retry = true
        } else if let http = response as? HTTPURLResponse {
            if (200..<300).contains(http.statusCode) {
                drop = true
            } else if http.statusCode == 429 {
                retry = true
            } else if (400..<500).contains(http.statusCode) {
                drop = true            // 4xx（429 除外）丢弃该批
            } else {
                retry = true
            }
        } else {
            retry = true
        }
        if drop {
            let sentIds = Set(sent.compactMap { $0["eid"] as? String })
            var q = readQueueLocked()
            q.removeAll { ev in
                guard let e = ev["eid"] as? String else { return false }
                return sentIds.contains(e)
            }
            writeQueueLocked(q)
            lock.unlock()
            return
        }
        lock.unlock()
        if retry { scheduleRetry() }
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
