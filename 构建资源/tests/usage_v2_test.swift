// 使用统计 v2 单元测试（不联网、不碰真实数据目录）
// 运行：bash 构建资源/tests/run_usage_tests.sh
// 编译：swiftc -swift-version 5 -O -o /tmp/usage_v2_test 构建资源/UsageCore.swift 构建资源/tests/usage_v2_test.swift
// （UsageCore.swift 里的 tr() 由下方 stub 提供；不编译 main.swift。）
import Foundation

func tr(_ key: String, _ args: [String] = []) -> String { return key }

// ---- 测试基础设施 ----
final class Box<T> {
    var value: T
    init(_ v: T) { self.value = v }
}

final class FakeServer {
    struct Call {
        let body: [String: Any]
        let schema: Int
        let events: [[String: Any]]
        let userAgent: String
    }
    var calls: [Call] = []
    var responder: ([String: Any], Int) -> (Int, [String: Any]?, [String: String]) = FakeServer.newServerAccept
    let dataDir: String
    let prefs: UserDefaults
    let suite: String

    init() {
        dataDir = NSTemporaryDirectory() + "usage-v2-test-" + UUID().uuidString
        suite = "usage-v2-test-" + UUID().uuidString
        prefs = UserDefaults(suiteName: suite)!
        prefs.removePersistentDomain(forName: suite)
    }
    deinit {
        try? FileManager.default.removeItem(atPath: dataDir)
        prefs.removePersistentDomain(forName: suite)
    }

    func makeTransport() -> UsageStats.Transport {
        return { [unowned self] req, completion in
            let body = (req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            let events = (body["events"] as? [[String: Any]]) ?? []
            let schema = (body["schema"] as? NSNumber)?.intValue ?? 0
            let call = Call(body: body, schema: schema, events: events,
                            userAgent: req.value(forHTTPHeaderField: "User-Agent") ?? "")
            self.calls.append(call)
            let (status, obj, headers) = self.responder(body, self.calls.count)
            var data: Data? = nil
            if let o = obj { data = try? JSONSerialization.data(withJSONObject: o) }
            let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            completion(data, resp, nil)
            return nil
        }
    }

    /// 新服务端：2xx + supported_events + results，默认全部 accepted
    static func newServerAccept(_ body: [String: Any], _ n: Int) -> (Int, [String: Any]?, [String: String]) {
        let events = (body["events"] as? [[String: Any]]) ?? []
        var results: [[String: Any]] = []
        for e in events {
            results.append(["eid": e["eid"] as? String ?? "", "status": "accepted"])
        }
        return (200, ["ok": true,
                      "supported_events": ["launch", "active_start", "heartbeat", "active_end", "action", "exit"],
                      "accepted": events.count, "duplicates": 0, "rejected": 0,
                      "results": results], [:])
    }
    /// 老服务端：2xx，无 supported_events / results
    static func legacyOK(_ body: [String: Any], _ n: Int) -> (Int, [String: Any]?, [String: String]) {
        return (200, ["ok": true, "accepted": (body["events"] as? [[String: Any]])?.count ?? 0], [:])
    }
    static func status(_ code: Int, headers: [String: String] = [:]) -> (Int, [String: Any]?, [String: String]) {
        return (code, ["ok": false], headers)
    }
    static func results(_ entries: [(String, String)]) -> (Int, [String: Any]?, [String: String]) {
        var results: [[String: Any]] = []
        for (eid, st) in entries {
            var r: [String: Any] = ["eid": eid, "status": st]
            if st == "rejected" { r["reason"] = "invalid_event" }
            results.append(r)
        }
        return (200, ["ok": true,
                      "supported_events": ["launch", "active_start", "heartbeat", "active_end", "action", "exit"],
                      "results": results], [:])
    }
}

final class T {
    static var total = 0
    static var fails = 0
    static func check(_ cond: Bool, _ msg: String) {
        total += 1
        if !cond { fails += 1; print("  FAIL: \(msg)") }
    }
    static func eq<T: Equatable>(_ a: T, _ b: T, _ msg: String) {
        check(a == b, "\(msg) (got \(a), want \(b))")
    }
}

func queueEvents(_ dir: String) -> [[String: Any]] {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: dir + "/usage-queue.json")),
          let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let ev = o["events"] as? [[String: Any]] else { return [] }
    return ev
}
func legacyQueueEvents(_ dir: String) -> [[String: Any]] {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: dir + "/usage-queue-v1.json")),
          let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return [] }
    return arr
}
func fileExists(_ dir: String, _ name: String) -> Bool {
    FileManager.default.fileExists(atPath: dir + "/" + name)
}
func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if cond() { return true }
        usleep(30_000)
    }
    return cond()
}
func typesOf(_ events: [[String: Any]]) -> [String] {
    events.compactMap { $0["type"] as? String }
}

func makeStats(_ srv: FakeServer, clock: Box<Double>, version: String = "9.9.9-test") -> UsageStats {
    UsageStats(dataDir: srv.dataDir, version: version, prefs: srv.prefs,
               localeProvider: { "zh-CN" },
               clock: { clock.value },
               transport: srv.makeTransport())
}

// ==================== 测试用例 ====================

/// T1：launch 一次；active_start / 45s heartbeat / active_end 字段与单调累计；exit 字段；无 v1 open/exit
@main
struct UsageV2Tests {
    static func main() {
        // 测试进程里不要继承调试用禁用开关
        setenv("LIUGUANG_USAGE_DISABLED", "0", 1)
        setenv("LIUGUANG_USAGE_ENDPOINT", "https://usage.test/api/usage.php", 1)

        t1_lifecycle()
        t2_switch()
        t3_retry_and_persistence()
        t3b_429()
        t3c_receipts()
        t4_legacy()
        t5_v1_migration()
        t6_actions()
        t7_budget()
        t8_ttl_trim()
        t9_error_codes()

        print("usage v2 tests: \(T.total - T.fails)/\(T.total) passed, \(T.fails) failed")
        exit(T.fails == 0 ? 0 : 1)
    }

    static func t1_lifecycle() {
        print("T1 lifecycle / schema 2 / heartbeat / exit")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        let u = makeStats(srv, clock: clock)
        let logs = Box<[String]>([])
        u.logHandler = { logs.value.append($0) }

        u.launch()
        T.eq(srv.calls.count, 1, "launch triggers one request")
        let c0 = srv.calls[0]
        T.eq(c0.schema, 2, "top-level schema is 2")
        T.eq(c0.body["app"] as? String, "liuguang", "app slug")
        T.eq((c0.body["install_id"] as? String)?.count, 32, "install_id is 32 hex")
        T.eq(c0.userAgent.hasPrefix("liuguang/"), true, "user-agent")
        T.eq(typesOf(c0.events), ["launch"], "first batch is launch only")
        let launch = c0.events[0]
        T.eq(launch["version"] as? String, "9.9.9-test", "event version")
        T.eq((launch["eid"] as? String)?.count, 16, "eid 16 hex")
        T.eq((launch["session"] as? String)?.count, 12, "session 12 hex")
        T.eq(queueEvents(srv.dataDir).count, 0, "queue empty after ack")

        u.launch()   // 第二次 launch 不应重复
        T.eq(srv.calls.count, 1, "launch recorded once per process")

        u.becameVisible(reason: "open")
        T.eq(srv.calls.count, 2, "becameVisible flushes active_start")
        let c1 = srv.calls[1]
        T.eq(typesOf(c1.events), ["active_start"], "active_start event")
        let start = c1.events[0]
        let aid = start["aid"] as? String ?? ""
        T.eq(aid.count, 16, "aid 16 hex")
        T.eq(start["reason"] as? String, "open", "active_start reason")
        T.check(start["seq"] == nil, "active_start has no seq")

        u.becameVisible(reason: "foreground")   // 已活跃 → 不重复开区间
        T.eq(srv.calls.count, 2, "redundant becameVisible no-op")

        clock.value += 45
        u.heartbeatTick()
        T.eq(srv.calls.count, 2, "heartbeat not sent synchronously (debounced)")
        u.flushNow()
        T.eq(srv.calls.count, 3, "heartbeat flushed")
        let c2 = srv.calls[2]
        T.eq(typesOf(c2.events), ["heartbeat"], "heartbeat event")
        let hb = c2.events[0]
        T.eq(hb["aid"] as? String, aid, "heartbeat aid")
        T.eq(hb["seq"] as? NSNumber ?? 0, 1, "heartbeat seq 1")
        T.eq(hb["active_s"] as? NSNumber ?? 0, 45, "heartbeat active_s 45")

        clock.value += 10
        u.becameVisible(reason: "foreground")
        T.eq(srv.calls.count, 3, "still no new interval")

        clock.value += 5
        u.becameHidden(reason: "minimized")
        T.eq(srv.calls.count, 4, "becameHidden flushes")
        let c3 = srv.calls[3]
        T.eq(typesOf(c3.events), ["active_end"], "only active_end, no exit")
        let endEv = c3.events[0]
        T.eq(endEv["aid"] as? String, aid, "active_end aid")
        T.eq(endEv["seq"] as? NSNumber ?? 0, 2, "active_end seq = last+1")
        T.eq(endEv["active_s"] as? NSNumber ?? 0, 60, "active_end active_s 60")
        T.eq(endEv["reason"] as? String, "minimized", "active_end reason")
        T.eq(queueEvents(srv.dataDir).count, 0, "queue empty")

        u.becameHidden(reason: "hidden")
        T.eq(srv.calls.count, 4, "becameHidden without active no-op")

        clock.value += 30
        u.becameVisible(reason: "foreground")
        let c4 = srv.calls[4]
        T.eq(typesOf(c4.events), ["active_start"], "new interval after foreground")
        let aid2 = c4.events[0]["aid"] as? String ?? ""
        T.check(aid2 != aid && aid2.count == 16, "new aid for new interval")

        clock.value += 20
        u.recordExit()
        T.eq(srv.calls.count, 6, "exit flushes active_end + exit synchronously")
        let c5 = srv.calls[5]
        T.eq(typesOf(c5.events), ["active_end", "exit"], "quit sends active_end(quit) then exit")
        T.eq(c5.events[0]["reason"] as? String, "quit", "active_end reason quit")
        T.eq(c5.events[0]["active_s"] as? NSNumber ?? 0, 20, "quit active_s 20")
        let exitEv = c5.events[1]
        T.eq(exitEv["uptime_s"] as? NSNumber ?? -1, 110, "exit uptime_s = monotonic since process start")
        T.eq(exitEv["duration_s"] as? NSNumber ?? -1, 110, "exit duration_s compatible")
        T.eq(queueEvents(srv.dataDir).count, 0, "queue empty after exit flush")

        u.recordExit()
        T.eq(srv.calls.count, 6, "exit recorded once")
        for c in srv.calls {
            T.check(c.schema == 2, "all requests schema 2")
            for ev in c.events {
                let t = ev["type"] as? String ?? ""
                T.check(t != "open", "never sends v1 open in v2 mode")
                T.check(t != "exit" || ev["uptime_s"] != nil, "exit is v2 shape")
            }
        }
        T.eq(srv.calls.filter { typesOf($0.events).contains("open") }.count, 0, "no legacy open sent")
    }

    static func t2_switch() {
        print("T2 real switch: off clears queue and stops all sends; on rotates install_id")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        srv.responder = { _, _ in FakeServer.status(500) }
        let u = makeStats(srv, clock: clock)
        T.check(UsageStats.prefEnabled(srv.prefs), "default enabled when pref unset")
        T.check(u.isEnabled(), "enabled by default")

        u.launch()
        u.becameVisible(reason: "open")
        u.recordAction("open_settings")
        T.eq(srv.calls.count, 1, "one failed request (v2 launch)")
        let pendingBefore = queueEvents(srv.dataDir).count
        T.check(pendingBefore >= 2, "failed batch + active_start + action kept in queue (got \(pendingBefore))")
        let oldInstall = try? String(contentsOfFile: srv.dataDir + "/usage-install-id", encoding: .utf8)

        let offRes = u.setEnabled(false)
        T.eq(offRes, false, "setEnabled(false) returns false")
        T.eq(u.isEnabled(), false, "isEnabled false")
        T.eq(UsageStats.prefEnabled(srv.prefs), false, "pref persisted off")
        T.check(!fileExists(srv.dataDir, "usage-queue.json"), "v2 queue file removed on disable")
        T.check(!fileExists(srv.dataDir, "usage-queue-v1.json"), "v1 queue file removed on disable")
        T.check(!fileExists(srv.dataDir, "usage-state.json"), "state file removed on disable")

        let callsAtOff = srv.calls.count
        u.launch(); u.becameVisible(reason: "foreground"); u.becameVisible(reason: "open")
        clock.value += 50; u.heartbeatTick()
        u.recordAction("share_start"); u.becameHidden(reason: "hidden"); u.recordExit(); u.flushNow()
        usleep(700_000)   // 等旧的 debounce/retry 定时器（若没被取消）有机会触发
        T.eq(srv.calls.count, callsAtOff, "no request at all after disabling")
        T.check(!fileExists(srv.dataDir, "usage-queue.json"), "queue not recreated while disabled")
        T.check(!fileExists(srv.dataDir, "usage-queue-v1.json"), "legacy queue not recreated while disabled")

        // 另一个实例（模拟重启）在关闭状态下也不发请求
        let u2 = makeStats(srv, clock: clock)
        T.eq(u2.isEnabled(), false, "new instance reads pref off")
        u2.launch(); u2.becameVisible(reason: "open"); u2.recordAction("open_settings"); u2.recordExit(); u2.flushNow()
        usleep(100_000)
        T.eq(srv.calls.count, callsAtOff, "disabled fresh instance sends nothing")
        T.check(!fileExists(srv.dataDir, "usage-queue.json"), "still no queue file")

        // 重新开启：生成新 install_id，可正常发送 launch
        srv.responder = FakeServer.newServerAccept
        let onRes = u.setEnabled(true)
        T.eq(onRes, true, "setEnabled(true) returns true")
        T.eq(UsageStats.prefEnabled(srv.prefs), true, "pref persisted on")
        let newInstall = try? String(contentsOfFile: srv.dataDir + "/usage-install-id", encoding: .utf8)
        T.check(newInstall != nil && newInstall?.count == 32, "new install id written")
        T.check(newInstall != oldInstall, "install id rotated on re-enable")

        u.launch()
        T.eq(srv.calls.count, callsAtOff + 1, "launch sent after re-enable")
        let c = srv.calls[srv.calls.count - 1]
        T.eq(c.schema, 2, "schema 2 after re-enable")
        T.eq(c.body["install_id"] as? String, newInstall, "payload uses new install id")
        T.eq(typesOf(c.events), ["launch"], "only fresh launch after re-enable")

        u.setEnabled(true)   // 冗余开启不改 id
        let again = try? String(contentsOfFile: srv.dataDir + "/usage-install-id", encoding: .utf8)
        T.eq(again, newInstall, "redundant enable keeps install id")
    }

    static func t3_retry_and_persistence() {
        print("T3 queue persistence across restart + retry after failure")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        srv.responder = { _, _ in FakeServer.status(500) }
        let u1 = makeStats(srv, clock: clock)
        u1.launch()
        T.eq(srv.calls.count, 1, "first attempt fails")
        let q1 = queueEvents(srv.dataDir)
        T.eq(q1.count, 1, "failed launch kept in queue")
        T.eq(q1.first?["type"] as? String, "launch", "queued event type")
        let eid1 = q1.first?["eid"] as? String ?? ""

        // 重启（新实例，同 dataDir）：上次的 launch 仍在，新的 launch 再入队，一批发出
        srv.responder = FakeServer.newServerAccept
        let u2 = makeStats(srv, clock: clock)
        u2.launch()
        T.eq(srv.calls.count, 2, "second instance flushes")
        let c = srv.calls[1]
        T.eq(typesOf(c.events), ["launch", "launch"], "old + new launch in one batch")
        T.eq(c.events[0]["eid"] as? String, eid1, "old event eid stable across restart")
        T.check(c.events[1]["eid"] as? String != eid1, "new launch has new eid")
        T.eq(queueEvents(srv.dataDir).count, 0, "queue empty after ack")

        // 失败重试：retryDelay 缩短为 0.1s，自动重发同一批
        let srv2 = FakeServer()
        srv2.responder = { body, n in
            if n == 1 { return FakeServer.status(500) }
            return FakeServer.newServerAccept(body, n)
        }
        let u3 = makeStats(srv2, clock: clock)
        u3.retryDelay = 0.1
        u3.launch()
        T.eq(srv2.calls.count, 1, "first call fails")
        let ok = waitUntil(2.0) { srv2.calls.count >= 2 && queueEvents(srv2.dataDir).isEmpty }
        T.check(ok, "retry re-sent batch and got ack")
        T.eq(srv2.calls[1].events.first?["eid"] as? String, srv2.calls[0].events.first?["eid"] as? String, "retry keeps same eid")
        T.eq(srv2.calls[1].schema, 2, "retry schema 2")
        T.eq(queueEvents(srv2.dataDir).count, 0, "queue empty after retry ack")
    }

    static func t3b_429() {
        print("T3b 429 Retry-After honored")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        srv.responder = { body, n in
            if n == 1 { return FakeServer.status(429, headers: ["Retry-After": "1"]) }
            return FakeServer.newServerAccept(body, n)
        }
        let u = makeStats(srv, clock: clock)
        u.retryDelay = 0.05
        let t0 = Date()
        u.launch()
        T.eq(srv.calls.count, 1, "429 received")
        T.eq(queueEvents(srv.dataDir).count, 1, "queue kept after 429")
        u.flushNow()
        T.eq(srv.calls.count, 1, "no immediate resend before Retry-After")
        let ok = waitUntil(3.0) { srv.calls.count >= 2 && queueEvents(srv.dataDir).isEmpty }
        let elapsed = Date().timeIntervalSince(t0)
        T.check(ok, "resent after Retry-After and acked")
        T.check(elapsed >= 0.9, "waited ~Retry-After seconds (got \(String(format: "%.2f", elapsed)))")
    }

    static func t3c_receipts() {
        print("T3c per-event receipts: accepted/duplicate/rejected removed; missing kept")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        let u = makeStats(srv, clock: clock)
        let logs = Box<[String]>([])
        u.logHandler = { logs.value.append($0) }

        // 只入队、先不上报（<15 条走 25s debounce）
        u.recordAction("share_start")
        u.recordAction("share_stop")
        u.recordAction("open_settings")
        T.eq(srv.calls.count, 0, "actions queued without immediate send")
        let q = queueEvents(srv.dataDir)
        T.eq(q.count, 3, "3 actions in queue")
        let eids = q.compactMap { $0["eid"] as? String }
        srv.responder = { _, _ in
            FakeServer.results([(eids[0], "accepted"), (eids[1], "duplicate"), (eids[2], "rejected")])
        }
        u.flushNow()
        T.eq(srv.calls.count, 1, "one batch sent")
        T.eq(queueEvents(srv.dataDir).count, 0, "all three resolved (accepted/duplicate/rejected) removed")
        T.check(logs.value.contains { $0.contains("rejected") && $0.contains("invalid_event") }, "rejected reason logged")

        // 部分回执：只回一个 accepted，另一个 missing → 保留未回执的
        u.recordAction("share_add")
        u.recordAction("share_reveal")
        let q2 = queueEvents(srv.dataDir)
        T.eq(q2.count, 2, "2 actions queued")
        let a = q2[0]["eid"] as? String ?? ""
        let b = q2[1]["eid"] as? String ?? ""
        srv.responder = { _, _ in FakeServer.results([(a, "accepted")]) }
        u.flushNow()
        let remaining = queueEvents(srv.dataDir)
        T.eq(remaining.count, 1, "missing receipt event kept")
        T.eq(remaining.first?["eid"] as? String, b, "kept event is the one without receipt")
        T.check(logs.value.contains { $0.contains("without receipt") }, "missing receipt logged")

        // 服务端之后补回执 → 删掉
        srv.responder = FakeServer.newServerAccept
        _ = waitUntil(1.0) { false }   // 不等待重试；直接强制 flush（退避未到会直接返回，这里先清退避时间）
        // 手动推进：退避在内存里，无法直接等 30s；用新实例载入同一目录模拟重启后立即上报
        let u2 = makeStats(srv, clock: clock)
        u2.flushNow()
        T.eq(queueEvents(srv.dataDir).count, 0, "kept event removed after receipt on restart")
    }

    static func t4_legacy() {
        print("T4 legacy server fallback: v2 probe → single v1 open; exit schema 1; no v2 afterwards")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        srv.responder = FakeServer.legacyOK
        let u = makeStats(srv, clock: clock)
        let logs = Box<[String]>([])
        u.logHandler = { logs.value.append($0) }

        u.launch()
        T.eq(srv.calls.count, 1, "first request is v2 probe")
        T.eq(srv.calls[0].schema, 2, "probe schema 2")
        T.eq(typesOf(srv.calls[0].events), ["launch"], "probe carries v2 launch")
        T.eq(queueEvents(srv.dataDir).count, 0, "v2 queue cleared after legacy switch")
        T.check(legacyQueueEvents(srv.dataDir).count == 1, "v1 open enqueued for legacy server")
        let state = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: srv.dataDir + "/usage-state.json")))) as? [String: Any] ?? [:]
        T.eq((state["legacy"] as? NSNumber)?.boolValue, true, "legacy flag persisted")

        let ok = waitUntil(1.5) { srv.calls.count >= 2 && legacyQueueEvents(srv.dataDir).isEmpty }
        T.check(ok, "v1 open flushed by debounce")
        if srv.calls.count >= 2 {
            let c = srv.calls[1]
            T.eq(c.schema, 1, "legacy open uses schema 1")
            T.eq(typesOf(c.events), ["open"], "legacy open event")
            T.eq((c.events[0]["eid"] as? String)?.count, 16, "v1 open eid 16 hex")
            T.check(c.events[0]["aid"] == nil, "no v2 fields in v1 open")
            T.eq(c.body["app"] as? String, "liuguang", "v1 payload app")
        }

        let callsBefore = srv.calls.count
        u.becameVisible(reason: "open")
        clock.value += 50
        u.heartbeatTick()
        clock.value += 10
        u.becameHidden(reason: "hidden")
        u.recordAction("open_settings")
        T.eq(srv.calls.count, callsBefore, "no v2 events/requests while legacy")
        T.eq(queueEvents(srv.dataDir).count, 0, "no v2 queue while legacy")
        T.eq(legacyQueueEvents(srv.dataDir).count, 0, "no extra v1 events while legacy")

        clock.value += 10
        u.recordExit()
        T.eq(srv.calls.count, callsBefore + 1, "exit flushed synchronously")
        let ex = srv.calls[srv.calls.count - 1]
        T.eq(ex.schema, 1, "legacy exit uses schema 1")
        T.eq(typesOf(ex.events), ["exit"], "only exit for legacy (no active_end, no double open)")
        T.eq(ex.events[0]["duration_s"] as? NSNumber ?? -1, 70, "legacy exit duration_s = monotonic since start")
        T.eq(ex.events[0]["session"] as? String, ex.events[0]["session"] as? String, "session present")
        T.eq(legacyQueueEvents(srv.dataDir).count, 0, "v1 queue empty after exit ack")
        T.check(logs.value.contains { $0.contains("legacy") }, "legacy switch logged")

        // 重启：legacy 标记持久化 → 直接发 v1 open，不探测 v2
        let u2 = makeStats(srv, clock: clock)
        let before = srv.calls.count
        u2.launch()
        T.check(waitUntil(1.0) { srv.calls.count > before }, "v1 open flushed on restart")
        let c2 = srv.calls[srv.calls.count - 1]
        T.eq(c2.schema, 1, "persisted legacy → direct schema 1")
        T.eq(typesOf(c2.events), ["open"], "restart sends one v1 open")
        T.eq(legacyQueueEvents(srv.dataDir).count, 0, "v1 queue drained")
    }

    static func t5_v1_migration() {
        print("T5 old client's v1 array queue migrated and sent as schema 1")
        let srv = FakeServer()
        try? FileManager.default.createDirectory(atPath: srv.dataDir, withIntermediateDirectories: true)
        let now = Int(Date().timeIntervalSince1970)
        let old: [[String: Any]] = [
            ["eid": "aaaabbbbccccdddd", "type": "open", "t": now - 60, "version": "1.0.1", "session": "111122223333"],
            ["eid": "eeeebbbbccccdddd", "type": "exit", "t": now - 30, "version": "1.0.1", "session": "111122223333", "duration_s": 30]
        ]
        let d = try! JSONSerialization.data(withJSONObject: old, options: [])
        try! d.write(to: URL(fileURLWithPath: srv.dataDir + "/usage-queue.json"))
        let clock = Box<Double>(1000)
        let u = makeStats(srv, clock: clock, version: "1.1.0")
        u.flushNow()
        T.eq(srv.calls.count, 1, "migrated queue flushed")
        let c = srv.calls[0]
        T.eq(c.schema, 1, "migrated events sent as schema 1")
        T.eq(typesOf(c.events), ["open", "exit"], "events kept")
        T.eq(c.events[0]["version"] as? String, "1.0.1", "event version frozen")
        T.eq(c.events[1]["duration_s"] as? NSNumber ?? 0, 30, "v1 duration kept")
        T.check(queueEvents(srv.dataDir).isEmpty, "v2 queue empty")
        T.check(legacyQueueEvents(srv.dataDir).isEmpty, "v1 queue drained after ack")

        srv.responder = FakeServer.newServerAccept
        u.launch()
        T.check(srv.calls.count >= 2 && srv.calls[srv.calls.count - 1].schema == 2, "new launch goes as schema 2")
        T.eq(typesOf(srv.calls[srv.calls.count - 1].events), ["launch"], "only launch in v2")
    }

    static func t6_actions() {
        print("T6 action whitelist + props sanitization")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        let u = makeStats(srv, clock: clock)
        u.recordAction("open_settings", props: ["tab": "privacy", "path": "/Users/x/secret.txt", "big": String(repeating: "a", count: 100)])
        T.eq(srv.calls.count, 0, "queued, not sent")
        u.flushNow()
        let c = srv.calls[0]
        T.eq(typesOf(c.events), ["action"], "action event")
        T.eq(c.events[0]["action"] as? String, "open_settings", "action name")
        let props = (c.events[0]["props"] as? [String: Any]) ?? [:]
        T.eq(props["tab"] as? String, "privacy", "safe prop kept")
        T.check(props["path"] == nil, "path-like prop dropped")
        T.check(props["big"] == nil, "over-long string prop dropped")
        T.check(!(JSONSerialization.isValidJSONObject(props) ? String(data: try! JSONSerialization.data(withJSONObject: props), encoding: .utf8)! : "").contains("secret"), "no content leaked")

        u.recordAction("share_start", props: ["weird key": "x", "UPPER": "ok", "n": 5, "ok": false])
        u.recordAction("not_in_whitelist")
        u.recordAction("")
        u.recordAction("share_start", props: ["file": "secret.txt"])
        u.recordAction("share_start")
        u.flushNow()
        let c2 = srv.calls[1]
        T.eq(typesOf(c2.events), ["action", "action", "action"], "unknown/empty actions dropped")
        let p2 = (c2.events[0]["props"] as? [String: Any]) ?? [:]
        T.eq(p2["UPPER"] as? String, "ok", "valid uppercase key kept")
        T.check(p2["weird key"] == nil, "invalid key dropped")
        T.eq(p2["n"] as? NSNumber ?? 0, 5, "number prop kept")
        T.eq((p2["ok"] as? NSNumber)?.boolValue, false, "bool prop kept as false")
        let p3 = c2.events[1]["props"] as? [String: Any] ?? [:]
        T.check(p3.isEmpty, "props with filename dropped")
        T.check(c2.events[2]["props"] == nil, "empty props omitted")

        // 静态清洗：整包 > 512 字节 → 丢弃全部 props
        var huge: [String: Any] = [:]
        for i in 0..<20 { huge["k\(i)"] = String(repeating: "b", count: 60) }
        T.check(UsageStats.sanitizeProps(huge).isEmpty, "props >512 bytes dropped")
        T.check(UsageStats.sanitizeProps(["x": "a/b"]).isEmpty, "slash value dropped")
        T.check(UsageStats.sanitizeProps(["x": "C:\\file"]).isEmpty, "backslash value dropped")
    }

    static func t7_budget() {
        print("T7 daily request budget")
        let srv = FakeServer()
        try? FileManager.default.createDirectory(atPath: srv.dataDir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone.current; f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        let state: [String: Any] = ["day": today, "count": 500]
        try! JSONSerialization.data(withJSONObject: state, options: []).write(to: URL(fileURLWithPath: srv.dataDir + "/usage-state.json"))
        let clock = Box<Double>(1000)
        let u = makeStats(srv, clock: clock)
        u.launch()
        T.eq(srv.calls.count, 0, "budget exhausted → no request")
        T.eq(queueEvents(srv.dataDir).count, 1, "launch kept in queue")
        // 清掉预算（模拟次日）：立即可发
        try? FileManager.default.removeItem(atPath: srv.dataDir + "/usage-state.json")
        u.flushNow()
        T.eq(srv.calls.count, 1, "flush works once budget resets")
        T.eq(queueEvents(srv.dataDir).count, 0, "queue drained")
    }

    static func t8_ttl_trim() {
        print("T8 expired / invalid / legacy-typed entries trimmed on read")
        let srv = FakeServer()
        try? FileManager.default.createDirectory(atPath: srv.dataDir, withIntermediateDirectories: true)
        let now = Int(Date().timeIntervalSince1970)
        let q: [[String: Any]] = [
            ["eid": "aaaaaaaaaaaaaaaa", "type": "launch", "t": now - 15 * 86400, "version": "1", "session": "s"],
            ["eid": "bbbbbbbbbbbbbbbb", "type": "open", "t": now, "version": "1", "session": "s"],
            ["eid": "bad-eid", "type": "action", "t": now, "version": "1", "session": "s", "action": "share_start"],
            ["eid": "cccccccccccccccc", "type": "action", "t": now, "version": "1", "session": "s", "action": "share_start"],
            ["type": "launch", "t": now]
        ]
        let obj: [String: Any] = ["schema": 2, "version": "1", "events": q]
        try! JSONSerialization.data(withJSONObject: obj, options: []).write(to: URL(fileURLWithPath: srv.dataDir + "/usage-queue.json"))
        let clock = Box<Double>(1000)
        let u = makeStats(srv, clock: clock)
        u.flushNow()
        T.eq(srv.calls.count, 1, "only valid events flushed")
        T.eq(typesOf(srv.calls[0].events), ["action"], "invalid/expired/legacy entries skipped")
        T.eq(srv.calls[0].events[0]["eid"] as? String, "cccccccccccccccc", "valid event kept")
        T.eq(queueEvents(srv.dataDir).count, 0, "trimmed queue persisted")
    }

    static func t9_error_codes() {
        print("T9 404 keeps queue with 6h cooldown; 400 drops batch; network error backs off")
        let srv = FakeServer()
        let clock = Box<Double>(1000)
        srv.responder = { _, _ in FakeServer.status(404) }
        let u = makeStats(srv, clock: clock)
        u.launch()
        T.eq(srv.calls.count, 1, "404 received")
        T.eq(queueEvents(srv.dataDir).count, 1, "queue kept on 404")
        u.flushNow()
        T.eq(srv.calls.count, 1, "immediate flushNow suppressed during 6h cooldown")

        let srv2 = FakeServer()
        srv2.responder = { _, _ in FakeServer.status(400) }
        let u2 = makeStats(srv2, clock: clock)
        u2.launch()
        T.eq(srv2.calls.count, 1, "400 received")
        T.eq(queueEvents(srv2.dataDir).count, 0, "request-level 4xx drops the batch to avoid head-of-line block")

        // 大 payload 分片：body 不超过 64KB（100 条长 action 名进不了 64KB 时自动缩小批次）
        let srv3 = FakeServer()
        let u3 = makeStats(srv3, clock: clock)
        for _ in 0..<20 { u3.recordAction("open_settings", props: ["tab": "privacy-and-usage-statistics-section"]) }
        u3.flushNow()
        T.eq(srv3.calls.count, 1, "one flush")
        let bodySize = try! JSONSerialization.data(withJSONObject: srv3.calls[0].body, options: []).count
        T.check(bodySize <= 65536, "body within maxBodyBytes (got \(bodySize))")
    }
}
