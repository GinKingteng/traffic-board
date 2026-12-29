import Foundation
import AppKit
import WebKit
import Carbon

/// 应用内自检（仅测试用入口）：
///   LIUGUANG_SELFTEST=/abs/report.json "/Applications/流光拾账.app/Contents/MacOS/TrafficBoard"
///   或 --selftest <path>
/// 普通启动（没有环境变量/参数）不会调用任何自检代码，行为零变化。
/// 自检在真实 App 进程、真实窗口里驱动：不合成系统级键鼠（不用 CGEvent.post / AppleScript / System Events），
/// 只调用应用自身的 overlay/编辑器/录屏选区/热键内部接口，并向自己的窗口发送 NSEvent 检验键盘路径。
final class SelfTest {
    static let shared = SelfTest()
    /// 运行中：用于让 hotkeyFailure 等不弹模态框（否则会卡住自检）。
    static var isActive = false
    static var lastHotkeyFailure = ""

    private let queue = DispatchQueue(label: "com.liuliangkanban.selftest", qos: .userInitiated)
    private let lock = NSLock()
    private var reportPath = ""
    private var report: [String: Any] = [:]
    private var tests: [[String: Any]] = []
    private var logLines: [String] = []
    private var startedAt = Date()
    private var finished = false

    private var originalShotIds: Set<String> = []
    private var originalRecorderFile: Data?
    private var originalHotkeysFile: Data?
    private var originalRecorderSettings: [String: Any]?
    private var originalRecorderEntries: [[String: Any]] = []
    private var originalRecorderDirFiles: Set<String> = []
    private var originalClipboardChangeCount = -1
    private var originalClipboardItems: [[String: Any]] = []
    private var originalClipboardHistory: Data?
    private var originalClipboardImages: Set<String> = []
    private var originalCapturePrefs: [String: Any] = [:]
    private var selftestSaveDir = ""

    private var capture: CaptureModule { CaptureModule.shared }
    private var recorder: RecorderModule { RecorderModule.shared }

    private init() {}

    // MARK: 入口

    static func requestedPath() -> String? {
        if let env = ProcessInfo.processInfo.environment["LIUGUANG_SELFTEST"],
           !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return env
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count { return args[i + 1] }
        return nil
    }

    func scheduleStartIfRequested() {
        guard let path = SelfTest.requestedPath() else { return }
        reportPath = path
        // 启动就绪约 2s 后开始（等窗口/模块/页面都准备好）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in self?.begin() }
    }

    private func begin() {
        guard !SelfTest.isActive else { return }
        SelfTest.isActive = true
        startedAt = Date()
        report = [
            "app": "流光拾账",
            "version": kVersion,
            "selftest": true,
            "startedAt": iso(startedAt),
            "command": "LIUGUANG_SELFTEST=\(reportPath) \"\(Bundle.main.bundlePath)/Contents/MacOS/TrafficBoard\"",
            "note": "仅测试入口（LIUGUANG_SELFTEST / --selftest）；普通启动零变化；未使用 CGEvent.post / AppleScript / System Events。"
        ]
        report["environment"] = environmentInfo()
        writeReport()
        // 兜底：自检超过 200 秒强制写报告退出，避免永久挂起。
        DispatchQueue.main.asyncAfter(deadline: .now() + 200) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let done = self.finished
            if !done {
                self.report["watchdog"] = "selftest exceeded 200s; forced report + exit"
                self.writeReportLocked()
            }
            self.lock.unlock()
            if !done { exit(3) }
        }
        queue.async { [weak self] in self?.runAll() }
    }

    // MARK: 基础工具

    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    private func appendLog(_ msg: String) {
        let line = "[\(iso(Date()))] \(msg)"
        lock.lock()
        logLines.append(line)
        report["log"] = logLines
        lock.unlock()
        if let data = (line + "\n").data(using: .utf8) { FileHandle.standardOutput.write(data) }
    }

    private func writeReportLocked() {
        var r = report
        r["tests"] = tests
        r["log"] = logLines
        r["updatedAt"] = iso(Date())
        r["finished"] = finished
        guard JSONSerialization.isValidJSONObject(r),
              let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) else { return }
        let url = URL(fileURLWithPath: reportPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func writeReport() {
        lock.lock()
        writeReportLocked()
        lock.unlock()
    }

    private func setReportValue(_ key: String, _ value: Any) {
        lock.lock()
        report[key] = value
        lock.unlock()
    }

    private func record(_ result: [String: Any]) {
        lock.lock()
        tests.append(result)
        writeReportLocked()
        lock.unlock()
        let id = result["id"] as? String ?? "?"
        let status = result["status"] as? String ?? "?"
        let detail = result["detail"] as? String ?? ""
        appendLog("\(id) \(status) — \(detail)")
    }

    private func onMain<T>(_ work: () -> T) -> T {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    private func waitFor(_ timeout: TimeInterval, interval: TimeInterval = 0.12, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check() { return true }
            Thread.sleep(forTimeInterval: interval)
        }
        return check()
    }

    private func truthy(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return s == "true" || s == "1" }
        if let n = v as? Int { return n != 0 }
        return false
    }

    private func jsonDict(_ v: Any?) -> [String: Any]? {
        if let d = v as? [String: Any] { return d }
        guard let s = v as? String, let data = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return o
    }

    private func rectArray(_ r: NSRect) -> [Double] {
        return [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
    }

    private func evalJS(_ wv: WKWebView, _ script: String, timeout: TimeInterval = 15) -> (ok: Bool, value: Any?, error: String) {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var value: Any?
        var err = ""
        DispatchQueue.main.async {
            wv.evaluateJavaScript(script) { v, e in
                if let e = e { err = String(describing: e) } else { ok = true; value = v }
                sem.signal()
            }
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut { return (false, nil, "evaluateJavaScript timeout") }
        return (ok, value, err)
    }

    private func waitForJS(_ wv: WKWebView, timeout: TimeInterval, interval: TimeInterval = 0.15,
                           _ script: String, _ predicate: @escaping (Any?) -> Bool) -> Any? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let r = evalJS(wv, script)
            if r.ok, predicate(r.value) { return r.value }
            Thread.sleep(forTimeInterval: interval)
        }
        let r = evalJS(wv, script)
        if r.ok, predicate(r.value) { return r.value }
        return nil
    }

    /// 调模块动作并同步等 reply（从后台队列调用；回调在主线程）。
    private func callAction(_ action: String, _ params: [String: Any] = [:], timeout: TimeInterval = 20) -> [String: Any] {
        let sem = DispatchSemaphore(value: 0)
        var result: [String: Any] = [:]
        let handled = FeatureRouter.shared.handleAction(action, params: params) { r in
            result = r
            sem.signal()
        }
        if !handled { return ["ok": false, "msg": "action not handled: \(action)"] }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            return ["ok": false, "msg": "timeout waiting reply: \(action)"]
        }
        return result
    }

    private func makeResult(_ id: String, _ name: String, _ checks: [String: Bool],
                            _ evidence: [String: Any], attempts: [String] = [], notes: [String] = []) -> [String: Any] {
        let failed = checks.filter { !$0.value }.keys.sorted()
        let pass = !checks.isEmpty && failed.isEmpty
        var r: [String: Any] = [
            "id": id, "name": name,
            "status": pass ? "pass" : "fail",
            "checks": checks,
            "failedChecks": failed,
            "detail": pass ? "全部断言通过（\(checks.count) 项）" : ("失败：" + failed.joined(separator: ", ")),
            "evidence": evidence,
            "attempts": attempts
        ]
        if !notes.isEmpty { r["notes"] = notes }
        return r
    }

    private func environmentInfo() -> [String: Any] {
        return onMain {
            var d: [String: Any] = [
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "bundlePath": Bundle.main.bundlePath,
                "dataDir": kSupport,
                "accessibilityTrusted": AXIsProcessTrusted(),
                "screenRecordingPreflight": CGPreflightScreenCaptureAccess(),
                "appActive": NSApp.isActive,
                "language": currentLanguage()
            ]
            d["screens"] = NSScreen.screens.map { ["frame": rectArray($0.frame), "scale": Double($0.backingScaleFactor)] }
            return d
        }
    }

    // MARK: 备份 / 恢复

    private func recorderHistoryPath() -> String { return featureDataDir("recorder") + "/history.json" }
    private func hotkeysPath() -> String { return kSupport + "/feature_data/hotkeys.json" }
    private func recorderOutputDir() -> String {
        let st = callAction("recorder.status")
        return st["dir"] as? String ?? (NSHomeDirectory() + "/Movies/流光拾账录屏")
    }

    private func backupState() {
        originalShotIds = Set(onMain { capture.selfTestHistoryIds() })
        originalRecorderFile = try? Data(contentsOf: URL(fileURLWithPath: recorderHistoryPath()))
        originalHotkeysFile = try? Data(contentsOf: URL(fileURLWithPath: hotkeysPath()))
        let st = callAction("recorder.status")
        originalRecorderSettings = st["settings"] as? [String: Any]
        let hist = callAction("recorder.history")
        originalRecorderEntries = (hist["entries"] as? [[String: Any]]) ?? []
        let dir = st["dir"] as? String ?? ""
        if !dir.isEmpty, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) {
            originalRecorderDirFiles = Set(names)
        }
        // 剪贴板历史文件 + images 目录（自检的 T9「完成」会写剪贴板，剪贴板模块可能记录 → 结束后还原）
        originalClipboardHistory = try? Data(contentsOf: URL(fileURLWithPath: featureDataDir("clipboard") + "/history.json"))
        if let names = try? FileManager.default.contentsOfDirectory(atPath: featureDataDir("clipboard") + "/images") {
            originalClipboardImages = Set(names)
        }
        // 截图保存设置（UserDefaults）
        let ud = UserDefaults.standard
        originalCapturePrefs = [
            "saveDir": ud.string(forKey: "liuguang.capture.saveDir") ?? "",
            "saveDirSet": ud.object(forKey: "liuguang.capture.saveDir") != nil,
            "askSaveDir": ud.bool(forKey: "liuguang.capture.askSaveDir"),
            "saveOnDone": ud.bool(forKey: "liuguang.capture.saveOnDone")
        ]
        selftestSaveDir = "/tmp/ll-selftest-saves-\(getpid())"
        // 剪贴板：快照与变更检测（T9 会改剪贴板 → 结束后按快照恢复）
        let pb = NSPasteboard.general
        originalClipboardChangeCount = pb.changeCount
        originalClipboardItems = (pb.pasteboardItems ?? []).map { item in
            var types: [[String: Any]] = []
            for t in item.types {
                if let d = item.data(forType: t) {
                    types.append(["type": t.rawValue, "data": d.base64EncodedString()])
                }
            }
            return ["types": types]
        }
        setReportValue("backup", [
            "screenshotIds": Array(originalShotIds).sorted(),
            "screenshotCount": originalShotIds.count,
            "recorderSettings": originalRecorderSettings ?? [:],
            "recorderEntries": originalRecorderEntries.count,
            "hotkeysFileExists": originalHotkeysFile != nil,
            "clipboardChangeCount": originalClipboardChangeCount,
            "clipboardItemCount": originalClipboardItems.count,
            "clipboardHistoryExists": originalClipboardHistory != nil,
            "clipboardImageFiles": originalClipboardImages.count,
            "capturePrefs": originalCapturePrefs
        ])
    }

    private func restoreClipboardIfChanged() -> [String: Any] {
        let pb = NSPasteboard.general
        let changed = pb.changeCount != originalClipboardChangeCount
        var out: [String: Any] = ["changedDuringTest": changed, "restored": false]
        guard changed else { return out }
        pb.clearContents()
        var items: [NSPasteboardItem] = []
        for raw in originalClipboardItems {
            let item = NSPasteboardItem()
            for t in (raw["types"] as? [[String: Any]]) ?? [] {
                if let name = t["type"] as? String, let b64 = t["data"] as? String, let data = Data(base64Encoded: b64) {
                    item.setData(data, forType: NSPasteboard.PasteboardType(name))
                }
            }
            items.append(item)
        }
        if !items.isEmpty { pb.writeObjects(items) }
        out["restored"] = true
        return out
    }

    private func restoreCapturePrefs() {
        let ud = UserDefaults.standard
        let p = originalCapturePrefs
        if (p["saveDirSet"] as? Bool) == true {
            ud.set(p["saveDir"] as? String ?? "", forKey: "liuguang.capture.saveDir")
        } else {
            ud.removeObject(forKey: "liuguang.capture.saveDir")
        }
        ud.set((p["askSaveDir"] as? Bool) ?? false, forKey: "liuguang.capture.askSaveDir")
        ud.set((p["saveOnDone"] as? Bool) ?? false, forKey: "liuguang.capture.saveOnDone")
    }

    private func fileNames(_ dir: String) -> [String] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    private func validPNG(_ path: String) -> [String: Any] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return ["ok": false, "bytes": 0] }
        let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let head = Array(d.prefix(8))
        return ["ok": head == sig && d.count > 64, "bytes": d.count]
    }

    private func clipboardPNGInfo() -> [String: Any] {
        return onMain {
            let pb = NSPasteboard.general
            let types = (pb.types ?? []).map { $0.rawValue }
            let png = pb.data(forType: .png)
            return ["types": types, "pngBytes": png?.count ?? 0]
        }
    }

    private func savePanelInfo() -> [String: Any] {
        return onMain {
            var out: [String: Any] = ["appeared": false]
            for w in NSApp.windows {
                if let sp = w as? NSSavePanel {
                    out["appeared"] = true
                    out["dir"] = sp.directoryURL?.path ?? ""
                    out["title"] = sp.title
                    out["windowNumber"] = w.windowNumber
                }
            }
            if let win = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }),
               let sheet = win.attachedSheet, let sp = sheet as? NSSavePanel {
                out["appeared"] = true
                out["dir"] = sp.directoryURL?.path ?? ""
                out["sheet"] = true
                out["windowNumber"] = sheet.windowNumber
            }
            return out
        }
    }

    private func cancelSavePanels() {
        onMain {
            for w in NSApp.windows {
                if let sheet = w.attachedSheet, let sp = sheet as? NSSavePanel {
                    w.endSheet(sheet, returnCode: .cancel)
                    sp.cancel(nil)
                }
                if let sp = w as? NSSavePanel { sp.cancel(nil) }
            }
        }
    }

    // MARK: 窗口 / 编辑器 / overlay 辅助

    private func mainWindowSummary() -> [String: Any] {
        return onMain {
            var out: [String: Any] = ["visibleNonPanel": 0, "titledVisible": 0, "totalWindows": NSApp.windows.count]
            for w in NSApp.windows where w.isVisible && !(w is NSPanel) && w.frame.height > 200 {
                out["visibleNonPanel"] = (out["visibleNonPanel"] as? Int ?? 0) + 1
                if w.styleMask.contains(.titled) { out["titledVisible"] = (out["titledVisible"] as? Int ?? 0) + 1 }
            }
            return out
        }
    }

    private func mainWindowVisible() -> Bool {
        return (mainWindowSummary()["visibleNonPanel"] as? Int ?? 0) > 0
    }

    private func selftestRect(offset: CGFloat = 0) -> NSRect {
        let f: NSRect = onMain {
            (NSScreen.main ?? NSScreen.screens.first)?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        }
        let w = min(600, f.width - 100)
        let h = min(400, f.height - 140)
        var x = f.minX + 300 + offset
        var y = f.minY + 300 + offset
        x = max(f.minX + 40, min(x, f.maxX - w - 40))
        y = max(f.minY + 40, min(y, f.maxY - h - 40))
        return NSRect(x: x, y: y, width: w, height: h)
    }

    private func driveOverlay(_ r: NSRect) -> Bool {
        return onMain {
            guard let c = capture.selfTestOverlay, c.active else { return false }
            let a = NSPoint(x: r.minX, y: r.minY)
            let b = NSPoint(x: r.maxX, y: r.maxY)
            c.mouseDown(at: a)
            c.mouseDragged(to: NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
            c.mouseDragged(to: b)
            c.mouseUp(at: b)
            return true
        }
    }

    private let jsPageInfo = #"""
    (function(){var b=document.body||{};var c=document.querySelector('#edCanvas');var tools=document.querySelectorAll('.ed-toolbar [data-tool]').length;return JSON.stringify({inplace:!!(b.classList&&b.classList.contains('in-place')),tools:tools,canvas:!!c,cw:c?c.width:0,ch:c?c.height:0,meta:((document.getElementById('edMeta')||{}).textContent||''),dirty:!!(window.__captureIsDirty&&window.__captureIsDirty()),ready:document.readyState,title:document.title});})()
    """#

    private let jsConfirmInfo = #"""
    (function(){var c=document.getElementById('edConfirm');if(!c)return JSON.stringify({missing:true});var t=document.getElementById('edConfirmTitle');var tx=c.querySelector('.ed-confirm-text');return JSON.stringify({hidden:!!c.hidden,title:t?(t.textContent||''):'',text:tx?(tx.textContent||''):'',save:(document.getElementById('edConfirmSave')||{}).textContent||'',discard:(document.getElementById('edConfirmDiscard')||{}).textContent||'',cancel:(document.getElementById('edConfirmCancel')||{}).textContent||'',focus:(document.activeElement&&document.activeElement.id)||'',dirty:!!(window.__captureIsDirty&&window.__captureIsDirty())});})()
    """#

    private let jsMakeText = #"""
    (function(){
      try {
        var b = document.querySelector('[data-tool="text"]'); if(!b) return JSON.stringify({ok:false,why:'no text tool'});
        b.click();
        var svg = document.getElementById('edSvg'); if(!svg) return JSON.stringify({ok:false,why:'no svg'});
        var r = svg.getBoundingClientRect();
        var e = new PointerEvent('pointerdown', {clientX: r.left + r.width*0.5, clientY: r.top + r.height*0.5, pointerId: 1, button: 0, bubbles: true, cancelable: true});
        svg.dispatchEvent(e);
        var ta = document.getElementById('edTextInput');
        return JSON.stringify({ok:true, inputShown: !!(ta && !ta.hidden), rect:{x:Math.round(r.left),y:Math.round(r.top),w:Math.round(r.width),h:Math.round(r.height)}});
      } catch (err) { return JSON.stringify({ok:false,why:String(err)}); }
    })()
    """#

    private let jsFillText = #"""
    (function(){var ta=document.getElementById('edTextInput');if(!ta)return JSON.stringify({ok:false});ta.focus();ta.value='自检文字';ta.dispatchEvent(new Event('input',{bubbles:true}));return JSON.stringify({ok:true,value:ta.value,shown:!ta.hidden});})()
    """#

    private let jsCommitText = #"""
    (function(){var b=document.querySelector('[data-tool="pen"]');if(!b)return JSON.stringify({ok:false});b.click();return JSON.stringify({ok:true,dirty:!!(window.__captureIsDirty&&window.__captureIsDirty()),textHidden:!!document.getElementById('edTextInput').hidden});})()
    """#

    private func editorWin() -> NSWindow? { return onMain { capture.selfTestEditorWindow } }
    private func editorWV() -> WKWebView? { return onMain { capture.selfTestEditorWebView } }

    private func waitEditorLoaded(timeout: TimeInterval = 15) -> [String: Any]? {
        guard let wv = editorWV() else { return nil }
        let v = waitForJS(wv, timeout: timeout, jsPageInfo) { val in
            guard let d = self.jsonDict(val) else { return false }
            let tools = d["tools"] as? Int ?? 0
            let cw = d["cw"] as? Int ?? 0
            return tools >= 11 && (d["canvas"] as? Bool == true) && cw > 0
        }
        return jsonDict(v)
    }

    private func openHistoryEditor() -> Bool {
        guard let item: [String: Any] = onMain({ capture.selfTestLatestHistoryItem() }),
              let id = item["id"] as? String, !id.isEmpty else { return false }
        let res = callAction("capture.openEditor", ["path": item["path"] as? String ?? "",
                                                    "id": id,
                                                    "name": item["name"] as? String ?? ""])
        return (res["ok"] as? Bool) == true
    }

    private func bridgeCloseEditor() -> Bool {
        _ = callAction("capture.closeEditor")
        let closed = waitFor(6) { onMain { capture.selfTestEditorWindow == nil } }
        Thread.sleep(forTimeInterval: 0.35)
        return closed
    }

    private func waitConfirm(_ wv: WKWebView, timeout: TimeInterval = 10) -> [String: Any]? {
        let v = waitForJS(wv, timeout: timeout, jsConfirmInfo) { val in
            guard let d = self.jsonDict(val) else { return false }
            return (d["hidden"] as? Bool) == false && !((d["title"] as? String ?? "").isEmpty)
        }
        return jsonDict(v)
    }

    private func confirmInfo(_ wv: WKWebView) -> [String: Any] {
        return jsonDict(evalJS(wv, jsConfirmInfo).value) ?? [:]
    }

    private let jsConfirmButtons = #"""
    (function(){var c=document.getElementById('edConfirm');if(!c)return JSON.stringify([]);return JSON.stringify(Array.from(c.querySelectorAll('button')).map(function(b){var r=b.getBoundingClientRect();var cs=getComputedStyle(b);return {id:b.id,text:(b.textContent||'').trim(),w:Math.round(r.width),h:Math.round(r.height),color:cs.color,bg:cs.backgroundColor,opacity:cs.opacity,visibility:cs.visibility,display:cs.display,disabled:b.disabled,tabIndex:b.tabIndex};}));})()
    """#

    private func confirmButtons(_ wv: WKWebView) -> [[String: Any]] {
        let v = evalJS(wv, jsConfirmButtons).value
        guard let str = v as? String, let data = str.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return arr
    }

    private func makeDirty(_ wv: WKWebView) -> [String: Any] {
        var ev: [String: Any] = [:]
        ev["pointer"] = jsonDict(evalJS(wv, jsMakeText).value) ?? [:]
        let jsInputShown = "(function(){var ta=document.getElementById('edTextInput');return JSON.stringify({inputShown:!!(ta&&!ta.hidden)});})()"
        _ = waitForJS(wv, timeout: 5, jsInputShown) { val in
            let d = self.jsonDict(val) ?? [:]
            return (d["inputShown"] as? Bool) == true
        }
        ev["filled"] = jsonDict(evalJS(wv, jsFillText).value) ?? [:]
        ev["commit"] = jsonDict(evalJS(wv, jsCommitText).value) ?? [:]
        ev["dirty"] = waitFor(8) { truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value) }
        return ev
    }

    private func matchesAny(_ s: String, _ subs: [String]) -> Bool {
        for x in subs where s.contains(x) { return true }
        return false
    }

    // MARK: 主流程

    private func runAll() {
        appendLog("selftest start; report=\(reportPath)")
        backupState()
        writeReport()

        record(testT1())
        record(testT2())
        record(testT3())
        record(testT4())
        record(testT5())
        record(testT6())
        record(testT8())
        record(testT9())
        record(testT10())
        record(testT11())
        record(testT12())
        record(testT13())

        // 清理（恢复数据 / 关掉残留窗口），之后 T7 的脏编辑器会保留到最终真实退出
        setReportValue("cleanup", runCleanup())
        writeReport()

        record(testT7())

        setReportValue("uncovered", uncoveredList())
        lock.lock()
        report["finishedAt"] = iso(Date())
        report["finalQuitWithDirtyEditor"] = true
        finished = true
        writeReportLocked()
        lock.unlock()
        appendLog("selftest finished; terminating with a dirty editor to verify exit is not blocked")
        DispatchQueue.main.async {
            SelfTest.isActive = false
            // 最后带着 T7 的脏编辑器真实退出：验证「退出 = 丢弃、不被拦截」（报告此时已 finished=true）。
            NSApp.terminate(nil)
        }
    }

    private func uncoveredList() -> [String] {
        return [
            "系统级真实键鼠（CUA / CGEvent.post / AppleScript / System Events）不参与：所有驱动都是应用进程内的自身接口或发给自身窗口的 NSEvent",
            "跨应用全局单键热键的真实按键触发（T8 只验证注册方式为被动监听、未注册 Carbon、输入焦点判定不触发）",
            "真实点标题栏红叉/按 ⌘W：T3/T4 用 editorWindow.performClose(nil) 触发同一个 windowShouldClose 路径；T11 的 NSSavePanel 由程序 cancel，未人工选择路径",
            "多显示器/副屏、VoiceOver 朗读、真实鼠标拖拽、手机扫码互传、权限拒绝→再授权、DMG 安装卸载、Intel 真机未覆盖",
            "长截图自动滚动的画面内容正确性：T5 在本机（未授权辅助功能）走手动分支，只断言 7 秒不自动结束、完成进编辑器、取消不保存、历史计数与文案",
            "T2 通过「历史打开」的普通编辑器（非就地）检验按钮回车，因为就地模式「钉在桌面」按设计会关闭编辑器",
            "T12 的 WYSIWYG 量测比较编辑框计算样式与提交后渲染参数（字号/行高/位置/无 padding-border），不是像素级截图比对；真实键盘输入体验未人工走查",
            "T13 的帧率用浮层页面的 requestAnimationFrame 采样 0.8s（含一次 ArrowRight 翻页），阈值 avg≥55fps、最大单帧≤50ms、>25ms≤4 帧；未录屏/未用系统级 CUA 手势，绝对帧数随显示器刷新率变化",
            "T13 的换壁纸重建用「轮询 lastSeen 过期 → 定时器触发重建」验证（NSWorkspace 在 macOS 27 SDK 没有公开的换壁纸通知，实际实现为 1s 轮询 desktopImageURL+修改时间），失败回退用坏 URL 走同一生成/完成路径（保留旧图）；真实动态壁纸与快速连续换壁纸的视觉切换未人工走查"
        ]
    }

    // MARK: T1

    private func testT1() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        let rect = selftestRect(offset: 0)
        ev["rect"] = rectArray(rect)
        let quick = callAction("capture.quick", ["mode": "region"])
        ev["quickReply"] = quick
        checks["quick_accepted"] = (quick["ok"] as? Bool) == true
        let overlayShown = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        checks["overlay_shown"] = overlayShown
        if overlayShown { checks["overlay_driven"] = driveOverlay(rect) } else { checks["overlay_driven"] = false }
        let editorShown = waitFor(15) { onMain { capture.selfTestEditorWindow != nil } }
        checks["editor_window_created"] = editorShown
        guard editorShown, let info = waitEditorLoaded(timeout: 15) else {
            ev["lastHotkeyFailure"] = SelfTest.lastHotkeyFailure
            return makeResult("T1", "区域选区（程序驱动 overlay mouseDown/Dragged/Up）→ 就地编辑器", checks, ev)
        }
        ev["page"] = info
        let winInfo: [String: Any] = onMain {
            guard let w = capture.selfTestEditorWindow else { return [:] }
            return ["className": String(describing: type(of: w)),
                    "level": w.level.rawValue,
                    "screenSaverLevel": Int(CGWindowLevelForKey(.screenSaverWindow)),
                    "isVisible": w.isVisible,
                    "inPlaceFlag": capture.selfTestEditorInPlace,
                    "frame": rectArray(w.frame)]
        }
        ev["window"] = winInfo
        checks["in_place_window_class"] = (winInfo["className"] as? String ?? "").contains("CaptureOverlayWindow")
        checks["in_place_level_screenSaver"] = (winInfo["level"] as? Int) == (winInfo["screenSaverLevel"] as? Int)
        checks["window_visible"] = (winInfo["isVisible"] as? Bool) == true
        checks["in_place_flag"] = (winInfo["inPlaceFlag"] as? Bool) == true
        checks["body_in_place"] = (info["inplace"] as? Bool) == true
        checks["tools_11"] = (info["tools"] as? Int) == 11
        let cw = info["cw"] as? Int ?? 0
        let ch = info["ch"] as? Int ?? 0
        checks["stage_canvas_drawn"] = (info["canvas"] as? Bool == true) && cw > 0 && ch > 0
        let closed = bridgeCloseEditor()
        checks["editor_closed_for_next"] = closed
        ev["mainWindowAfterClose"] = mainWindowSummary()
        checks["main_window_after_close"] = mainWindowVisible()
        return makeResult("T1", "区域选区（程序驱动 overlay mouseDown/Dragged/Up）→ 就地编辑器", checks, ev,
                          notes: ["编辑器页面当前用 <canvas id=edCanvas> 画舞台图，故以 canvas 存在且宽高>0 校验「stage img complete」。"])
    }

    // MARK: T2

    private func sendReturnKey(to win: NSWindow, viaApp: Bool = false) -> [String: Any] {
        return onMain {
            var info: [String: Any] = [:]
            guard let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: win.windowNumber, context: nil,
                                            characters: "\r", charactersIgnoringModifiers: "\r",
                                            isARepeat: false, keyCode: 36) else {
                return ["error": "NSEvent.keyEvent returned nil"]
            }
            info["windowNumber"] = win.windowNumber
            info["keyCode"] = Int(ev.keyCode)
            info["characters"] = ev.characters ?? ""
            info["windowIsKey"] = win.isKeyWindow
            info["appIsActive"] = NSApp.isActive
            if viaApp { NSApp.sendEvent(ev) } else { win.sendEvent(ev) }
            if let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: win.windowNumber, context: nil,
                                         characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: 36) {
                if viaApp { NSApp.sendEvent(up) } else { win.sendEvent(up) }
            }
            return info
        }
    }

    private func testT2() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let openRes = openHistoryEditor()
        ev["openResult"] = openRes
        guard openRes, let ready = waitEditorLoaded(timeout: 15) else {
            checks["editor_opened"] = false
            ev["lastHotkeyFailure"] = SelfTest.lastHotkeyFailure
            return makeResult("T2", "真实 NSEvent 键盘：聚焦「钉在桌面」按钮 + Return", checks, ev, attempts: attempts)
        }
        ev["editorLoaded"] = ready
        let inPlace = onMain { capture.selfTestEditorInPlace }
        ev["inPlace"] = inPlace
        checks["editor_opened_normal"] = !inPlace
        guard let win = editorWin(), let wv = editorWV() else {
            checks["editor_window_and_webview"] = false
            return makeResult("T2", "真实 NSEvent 键盘：聚焦「钉在桌面」按钮 + Return", checks, ev, attempts: attempts)
        }
        onMain {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(wv)
        }
        Thread.sleep(forTimeInterval: 0.35)
        _ = evalJS(wv, "document.getElementById('edPinBtn').focus(); true")
        let focusId = evalJS(wv, "(document.activeElement && document.activeElement.id) || ''").value as? String ?? ""
        ev["focusedElement"] = focusId
        checks["pin_button_focused"] = focusId == "edPinBtn"
        let pinBefore = onMain { capture.selfTestPinCount }
        ev["pinCountBefore"] = pinBefore
        let send1 = sendReturnKey(to: win)
        ev["sendEventWindow"] = send1
        attempts.append("window.sendEvent NSEvent.keyEvent(.keyDown/.keyUp, keyCode 36, characters \\r)")
        var pinned = waitFor(6) { onMain { capture.selfTestPinCount > pinBefore } }
        if !pinned {
            let send2 = sendReturnKey(to: win, viaApp: true)
            ev["sendEventApp"] = send2
            attempts.append("NSApp.sendEvent NSEvent.keyEvent(.keyDown/.keyUp, keyCode 36, characters \\r)")
            pinned = waitFor(5) { onMain { capture.selfTestPinCount > pinBefore } }
        }
        let pinAfter = onMain { capture.selfTestPinCount }
        ev["pinCountAfter"] = pinAfter
        checks["pin_created_by_real_key_event"] = pinAfter > pinBefore
        Thread.sleep(forTimeInterval: 0.8)
        let stillOpen = onMain { capture.selfTestEditorWindow != nil }
        ev["editorOpenAfter"] = stillOpen
        checks["editor_still_open_after_pin"] = stillOpen
        let afterDirty = waitFor(2) { !truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value) }
        ev["dirtyAfterPin"] = !afterDirty
        onMain { capture.selfTestClosePins() }
        Thread.sleep(forTimeInterval: 0.3)
        ev["pinCountAfterCleanup"] = onMain { capture.selfTestPinCount }
        checks["pins_cleaned"] = (ev["pinCountAfterCleanup"] as? Int ?? -1) == 0
        // 关掉编辑器，T3 会重新打开
        _ = bridgeCloseEditor()
        return makeResult("T2", "真实 NSEvent 键盘：聚焦「钉在桌面」按钮 + Return", checks, ev, attempts: attempts,
                          notes: ["就地编辑器的「钉在桌面」按设计会关闭编辑器；为满足「编辑器仍开 + 贴图增加」断言，T2 用历史打开（普通编辑器）验证。"])
    }

    // MARK: T3

    private func testT3() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let before = onMain { capture.selfTestHistoryCount }
        let filesBefore = fileNames(selftestSaveDir)
        let openRes = openHistoryEditor()
        ev["openResult"] = openRes
        guard openRes, waitEditorLoaded(timeout: 15) != nil, let win = editorWin(), let wv = editorWV() else {
            checks["editor_opened"] = false
            ev["lastHotkeyFailure"] = SelfTest.lastHotkeyFailure
            return makeResult("T3", "未保存标注 + 红叉/⌘W（performClose）：直接取消关闭，不弹确认/保存面板", checks, ev, attempts: attempts)
        }
        let mk = makeDirty(wv)
        ev["dirtySetup"] = mk
        checks["dirty_after_text"] = (mk["dirty"] as? Bool) == true
        ev["confirmHiddenBeforeClose"] = (confirmInfo(wv)["hidden"] as? Bool) == true
        checks["no_confirm_before_close"] = (ev["confirmHiddenBeforeClose"] as? Bool) == true
        onMain { win.performClose(nil) }
        attempts.append("win.performClose(nil) → windowShouldClose 直接返回 true（不弹确认）")
        let closed = waitFor(5) { onMain { capture.selfTestEditorWindow == nil } }
        checks["performClose_discards_immediately"] = closed
        Thread.sleep(forTimeInterval: 0.5)
        let panelOpen = onMain { NSApp.windows.contains { $0.isVisible && ($0 is NSSavePanel || $0 is NSOpenPanel) } }
        ev["savePanelWindowOpen"] = panelOpen
        checks["no_save_panel_window"] = !panelOpen
        let after = onMain { capture.selfTestHistoryCount }
        ev["historyBefore"] = before
        ev["historyAfter"] = after
        checks["history_unchanged"] = after == before
        let filesAfter = fileNames(selftestSaveDir)
        checks["savedir_unchanged"] = filesAfter == filesBefore
        ev["mainWindowAfter"] = mainWindowSummary()
        checks["main_window_on_screen"] = mainWindowVisible()
        return makeResult("T3", "未保存标注 + 红叉/⌘W（performClose）：直接取消关闭，不弹确认/保存面板", checks, ev, attempts: attempts,
                          notes: ["按用户新要求：关闭/红叉/⌘W/Esc/点选区外 = 取消丢弃，不再有未保存关闭确认，也不保存文件。"])
    }

    // MARK: T4

    private func testT4() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        let openRes = openHistoryEditor()
        ev["openResult"] = openRes
        guard openRes, waitEditorLoaded(timeout: 15) != nil, let win = editorWin(), let wv = editorWV() else {
            checks["editor_opened"] = false
            return makeResult("T4", "dirty 时再次区域截图 → 替换确认（三按钮可见、默认继续编辑；继续编辑保留旧标注，随后丢弃）", checks, ev)
        }
        let mk = makeDirty(wv)
        ev["dirtySetup"] = mk
        checks["dirty_before_replace"] = (mk["dirty"] as? Bool) == true
        let quick = callAction("capture.quick", ["mode": "region"])
        ev["quickReply"] = quick
        let overlayShown = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        checks["overlay_shown"] = overlayShown
        let rect = selftestRect(offset: 50)
        ev["rect"] = rectArray(rect)
        checks["overlay_driven"] = overlayShown ? driveOverlay(rect) : false
        // 等待旧编辑器里弹出「替换」确认
        let info = waitConfirm(wv, timeout: 18)
        ev["replaceConfirm"] = info ?? [:]
        let c = info ?? [:]
        checks["replace_confirm_shown"] = !c.isEmpty
        checks["replace_title_unsaved"] = matchesAny(c["title"] as? String ?? "", ["还有标注没有保存", "Unsaved annotations"])
        checks["replace_text_new_image"] = matchesAny(c["text"] as? String ?? "", ["打开新截图前", "another screenshot"])
        checks["replace_buttons_labels"] = matchesAny(c["discard"] as? String ?? "", ["不保存并替换", "Discard & Replace"])
            && matchesAny(c["save"] as? String ?? "", ["保存并替换", "Save & Replace"])
            && matchesAny(c["cancel"] as? String ?? "", ["继续编辑", "Keep Editing"])
        checks["replace_default_focus_keep"] = (c["focus"] as? String) == "edConfirmCancel"
        let btns = confirmButtons(wv)
        ev["replaceButtons"] = btns
        let visible = btns.count == 3 && btns.allSatisfy { b in
            let w = (b["w"] as? NSNumber)?.doubleValue ?? 0
            let h = (b["h"] as? NSNumber)?.doubleValue ?? 0
            let color = b["color"] as? String ?? ""
            let bg = b["bg"] as? String ?? ""
            let opacity = b["opacity"] as? String ?? "1"
            let vis = b["visibility"] as? String ?? ""
            let disp = b["display"] as? String ?? ""
            let disabled = b["disabled"] as? Bool ?? true
            let ti = (b["tabIndex"] as? NSNumber)?.intValue ?? -1
            return w > 24 && h > 24 && !color.isEmpty && color != bg && opacity != "0" && vis != "hidden" && disp != "none" && !disabled && ti >= 0
        }
        checks["replace_three_buttons_visible_and_tabbable"] = visible
        let probeTab = evalJS(wv, "(function(){var b=document.getElementById('edConfirmDiscard');if(!b)return '';b.focus();return (document.activeElement&&document.activeElement.id)||'';})()").value as? String ?? ""
        ev["tabProbeFocus"] = probeTab
        checks["replace_buttons_focusable"] = probeTab == "edConfirmDiscard"
        // 默认焦点复位回「继续编辑」
        _ = evalJS(wv, "var b=document.getElementById('edConfirmCancel'); if(b) b.focus(); true")
        checks["old_editor_open_on_confirm"] = onMain { capture.selfTestEditorWindow != nil }
        // 继续编辑
        _ = evalJS(wv, "var b=document.getElementById('edConfirmCancel'); if(b) b.click(); true")
        let hidden = waitForJS(wv, timeout: 5, jsConfirmInfo) { val in (self.jsonDict(val)?["hidden"] as? Bool) == true } != nil
        Thread.sleep(forTimeInterval: 0.5)
        let stillOpen = onMain { capture.selfTestEditorWindow != nil }
        let stillDirty = truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value)
        ev["afterReplaceKeep"] = ["confirmHidden": hidden, "editorOpen": stillOpen, "dirty": stillDirty]
        checks["keep_editing_keeps_old_editor"] = hidden && stillOpen
        checks["keep_editing_keeps_old_dirty"] = stillDirty
        // 丢弃：关闭 = 取消，直接关（不弹确认、不保存）
        let histBefore = onMain { capture.selfTestHistoryCount }
        onMain { win.performClose(nil) }
        let closed = waitFor(8) { onMain { capture.selfTestEditorWindow == nil } }
        checks["discard_closes_editor_directly"] = closed
        Thread.sleep(forTimeInterval: 0.6)
        let panelOpen = onMain { NSApp.windows.contains { $0.isVisible && ($0 is NSSavePanel || $0 is NSOpenPanel) } }
        checks["discard_no_save_panel"] = !panelOpen
        ev["mainWindowAfter"] = mainWindowSummary()
        checks["main_window_on_screen"] = mainWindowVisible()
        checks["discard_no_new_history"] = onMain { capture.selfTestHistoryCount } == histBefore
        return makeResult("T4", "dirty 时再次区域截图 → 替换确认（三按钮可见、默认继续编辑；继续编辑保留旧标注，随后丢弃）", checks, ev)
    }

    // MARK: T5

    private func longPayload() -> [String: Any] { return onMain { capture.selfTestLongPayload } }

    private func testT5() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        if onMain({ capture.selfTestEditorWindow != nil }) { _ = bridgeCloseEditor() }
        let before = onMain { capture.selfTestHistoryCount }
        ev["historyBefore"] = before
        let start1 = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        ev["longStartReply"] = start1
        checks["long_start_accepted"] = (start1["ok"] as? Bool) == true
        let ov = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        checks["overlay_shown"] = ov
        checks["overlay_driven"] = ov ? driveOverlay(selftestRect(offset: -30)) : false
        let reachedCapturing = waitFor(15) { (longPayload()["state"] as? String) == "capturing" }
        checks["reached_capturing"] = reachedCapturing
        ev["stateAfterSelect"] = longPayload()["state"] ?? ""
        Thread.sleep(forTimeInterval: 7.0)
        let mid = longPayload()
        let midActive = onMain { capture.selfTestLongActive }
        let msg = mid["message"] as? String ?? ""
        ev["after7s"] = ["state": mid["state"] ?? "", "frames": mid["frames"] ?? 0, "message": msg,
                         "active": midActive, "manual": mid["manual"] ?? false, "longMode": mid["mode"] ?? ""]
        checks["still_active_after_7s"] = (mid["state"] as? String) == "capturing" && midActive
        let forbidden = ["Esc 结束", "Esc 完成", "Esc to finish", "按 Esc 结束", "when finished"]
        checks["message_no_esc_finish"] = !forbidden.contains { msg.contains($0) }
        checks["message_esc_means_cancel"] = !msg.contains("Esc") || msg.contains("取消") || msg.lowercased().contains("cancel")
        let stopReply = callAction("capture.longStop")
        ev["longStopReply"] = stopReply
        attempts.append("capture.longStop（与「完成」按钮同一 longStopAction）")
        _ = waitFor(25) { let s = longPayload()["state"] as? String ?? ""; return s == "done" || s == "failed" || s == "cancelled" }
        let after = longPayload()
        ev["afterStop"] = ["state": after["state"] ?? "", "frames": after["frames"] ?? 0,
                           "message": after["message"] ?? "", "width": after["width"] ?? 0,
                           "height": after["height"] ?? 0]
        checks["long_completed_done"] = (after["state"] as? String) == "done"
        let editorOpened = waitFor(15) { onMain { capture.selfTestEditorWindow != nil } }
        checks["editor_opened_after_done"] = editorOpened
        let afterCount = onMain { capture.selfTestHistoryCount }
        ev["historyAfterDone"] = afterCount
        checks["history_added_one"] = afterCount == before + 1
        if editorOpened {
            _ = waitEditorLoaded(timeout: 12)
            checks["closed_after_done"] = bridgeCloseEditor()
        }
        // 第二次：开始后取消 → 不保存
        let before2 = onMain { capture.selfTestHistoryCount }
        ev["historyBeforeCancel"] = before2
        let start2 = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        ev["longStart2Reply"] = start2
        let ov2 = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        checks["overlay2_shown"] = ov2
        checks["overlay2_driven"] = ov2 ? driveOverlay(selftestRect(offset: 30)) : false
        Thread.sleep(forTimeInterval: 1.2)
        let cancelReply = callAction("capture.longCancel")
        ev["longCancelReply"] = cancelReply
        attempts.append("capture.longCancel（与「取消」按钮/Esc 同一 longCancelAction）")
        _ = waitFor(6) { let s = longPayload()["state"] as? String ?? ""; return s == "cancelled" || s == "idle" }
        Thread.sleep(forTimeInterval: 0.5)
        let c = longPayload()
        let cmsg = c["message"] as? String ?? ""
        ev["afterCancel"] = ["state": c["state"] ?? "", "message": cmsg,
                             "active": onMain { capture.selfTestLongActive }, "frames": c["frames"] ?? 0]
        checks["cancel_state_cancelled"] = (c["state"] as? String) == "cancelled"
        checks["cancel_not_active"] = !onMain { capture.selfTestLongActive }
        checks["cancel_no_new_history"] = onMain { capture.selfTestHistoryCount } == before2
        checks["cancel_no_editor"] = onMain { capture.selfTestEditorWindow == nil }
        checks["cancel_message_unsaved"] = cmsg.contains("未保存") || cmsg.lowercased().contains("nothing saved")
        return makeResult("T5", "长截图：7 秒不操作不自动结束 → 完成进编辑器；再开始后取消不保存", checks, ev, attempts: attempts)
    }

    // MARK: T6

    private func testT6() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let st0 = callAction("recorder.status")
        let orig = (st0["settings"] as? [String: Any]) ?? [:]
        ev["originalSettings"] = orig
        let createdFile: () -> String = { [weak self] in
            guard let self = self else { return "" }
            let lr = self.callAction("recorder.status")["lastResult"] as? [String: Any] ?? [:]
            return lr["path"] as? String ?? ""
        }
        // 保存设置：区域 + 倒计时 0 + 麦克风关 + 系统声关
        let setRes = callAction("recorder.updateSettings", ["mode": "area", "countdown": 0, "microphone": false, "systemAudio": false])
        ev["setSettingsReply"] = setRes
        checks["settings_saved"] = (setRes["ok"] as? Bool) == true
        let st1 = callAction("recorder.status")
        let cur = (st1["settings"] as? [String: Any]) ?? [:]
        ev["savedSettings"] = cur
        checks["saved_mode_area_countdown0"] = (cur["mode"] as? String) == "area" && (cur["countdown"] as? Int) == 0
            && (cur["microphone"] as? Bool) == false && (cur["systemAudio"] as? Bool) == false
        // 与全局热键/菜单同一入口
        onMain { recorder.selfTestHotkeyToggle() }
        attempts.append("RecorderModule.hotkeyToggle()（⌥R / 菜单录屏同一入口）")
        let selecting = waitFor(6) {
            onMain { recorder.selfTestPhaseName == "selecting" && recorder.selfTestHasAreaSelector }
        }
        let phaseAtSelecting = onMain { recorder.selfTestPhaseName }
        ev["phaseAfterToggle"] = phaseAtSelecting
        checks["area_selector_shown_not_direct_fullscreen"] = selecting
        checks["phase_is_selecting"] = phaseAtSelecting == "selecting"
        if !selecting {
            let st = callAction("recorder.status")
            ev["statusWhenNoSelector"] = ["phase": st["phase"] ?? "", "error": st["error"] ?? ""]
            ev["lastHotkeyFailure"] = SelfTest.lastHotkeyFailure
            // 清理：取消可能已直接开始的录制
            if onMain({ recorder.selfTestPhaseName }) != "idle" { _ = callAction("recorder.stop") }
            restoreRecorder(orig)
            return makeResult("T6", "录屏按保存设置（区域 + 倒计时 0）经热键入口 → 选区 → 录制 1.9s → 停止 → 文件有效", checks, ev, attempts: attempts)
        }
        let tSel = Date()
        let selected = onMain { recorder.selfTestSelectArea(CGRect(x: 80, y: 80, width: 600, height: 400)) }
        checks["area_selected_600x400"] = selected
        let recording = waitFor(12) { onMain { recorder.selfTestPhaseName == "recording" } }
        let tRec = Date()
        ev["selectToRecordingSeconds"] = Double(Int(tRec.timeIntervalSince(tSel) * 100) / 100)
        checks["recording_started"] = recording
        let stR = callAction("recorder.status")
        let curInfo = stR["current"] as? [String: Any] ?? [:]
        ev["currentInfo"] = curInfo
        checks["record_mode_area"] = (curInfo["mode"] as? String) == "area"
        checks["record_mic_sys_off"] = (curInfo["microphone"] as? Bool) == false && (curInfo["systemAudio"] as? Bool) == false
        checks["countdown_zero_no_wait"] = (ev["selectToRecordingSeconds"] as? Double ?? 99) < 3.0
        if recording { Thread.sleep(forTimeInterval: 1.9) }
        let stopRes = callAction("recorder.stop", [:], timeout: 30)
        ev["stopReply"] = stopRes
        attempts.append("recorder.stop（与停止按钮同一 handleStop）")
        _ = waitFor(20) {
            let st = callAction("recorder.status")
            let phase = st["phase"] as? String ?? ""
            let lr = st["lastResult"] as? [String: Any] ?? [:]
            return phase == "idle" && !((lr["path"] as? String ?? "").isEmpty)
        }
        let st2 = callAction("recorder.status")
        let lr = st2["lastResult"] as? [String: Any] ?? [:]
        ev["lastResult"] = lr
        ev["statusError"] = st2["error"] ?? ""
        let path = lr["path"] as? String ?? ""
        let size = (lr["size"] as? NSNumber)?.int64Value ?? 0
        let duration = (lr["duration"] as? NSNumber)?.doubleValue ?? 0
        let exists = !path.isEmpty && FileManager.default.fileExists(atPath: path)
        checks["recording_file_exists"] = exists
        checks["recording_file_nonempty"] = size > 0
        checks["recording_duration_ge_1s"] = duration >= 1.0
        let hist = callAction("recorder.history")
        let entries = (hist["entries"] as? [[String: Any]]) ?? []
        let entry = entries.first { ($0["path"] as? String) == path }
        ev["historyEntry"] = entry ?? [:]
        let w = (entry?["width"] as? NSNumber)?.intValue ?? 0
        let h = (entry?["height"] as? NSNumber)?.intValue ?? 0
        checks["recording_dimensions_positive"] = w > 0 && h > 0
        checks["history_entry_mode_area"] = (entry?["mode"] as? String) == "area"
        checks["video_file_extension_mp4"] = path.lowercased().hasSuffix(".mp4")
        // 清理：删测试文件 + 恢复设置与历史（写回原字节，列表/设置完全复原）
        if exists { try? FileManager.default.removeItem(atPath: path) }
        restoreRecorder(orig)
        checks["test_file_deleted"] = !FileManager.default.fileExists(atPath: path)
        let st3 = callAction("recorder.status")
        let restored = (st3["settings"] as? [String: Any]) ?? [:]
        checks["settings_restored"] = (restored["mode"] as? String) == (orig["mode"] as? String)
            && (restored["countdown"] as? Int) == (orig["countdown"] as? Int)
            && (restored["microphone"] as? Bool) == (orig["microphone"] as? Bool)
            && (restored["systemAudio"] as? Bool) == (orig["systemAudio"] as? Bool)
        return makeResult("T6", "录屏按保存设置（区域 + 倒计时 0）经热键入口 → 选区 → 录制 1.9s → 停止 → 文件有效", checks, ev, attempts: attempts)
    }

    private func restoreRecorder(_ orig: [String: Any]) {
        if !orig.isEmpty { _ = callAction("recorder.updateSettings", orig) }
        if let data = originalRecorderFile {
            try? data.write(to: URL(fileURLWithPath: recorderHistoryPath()), options: .atomic)
        } else {
            try? FileManager.default.removeItem(atPath: recorderHistoryPath())
        }
    }

    // MARK: T8

    private func testT8() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let hc = HotkeyCenter.shared
        let snap = hc.snapshot()
        guard let orig = snap.first(where: { ($0["id"] as? String) == "launcher" }),
              let origKC = orig["keyCode"] as? Int, let origMods = orig["modifiers"] as? Int else {
            checks["snapshot_has_launcher"] = false
            return makeResult("T8", "单键热键（K / Tab）走被动监听，不注册 Carbon，文本焦点不触发", checks, ev, attempts: attempts)
        }
        ev["originalBinding"] = ["keyCode": origKC, "modifiers": origMods, "label": orig["label"] ?? ""]
        let axTrusted = AXIsProcessTrusted()
        ev["axTrusted"] = axTrusted
        // LaunchOS 冲突提示标志：启动台为 ⌥Space 且 LaunchOS 在运行才为 true（只影响提示，不改键）
        let loRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "app.remixdesign.LaunchOS" && !$0.isTerminated
        }
        let launcherIsOptSpace = origKC == Int(UInt32(kVK_Space)) && origMods == Int(UInt32(optionKey))
        let conflictNow = hc.launchOSConflict()
        ev["launchOSRunning"] = loRunning
        ev["launcherIsOptSpace"] = launcherIsOptSpace
        ev["launchOSConflict"] = conflictNow
        checks["conflict_flag_consistent"] = conflictNow == (loRunning && launcherIsOptSpace)
        // 1) 单键 K（keyCode 40）
        let setK = hc.setBinding(id: "launcher", keyCode: 40, modifiers: 0)
        ev["setK"] = setK
        checks["set_single_K_ok"] = (setK["ok"] as? Bool) == true
        checks["conflict_hidden_for_other_key"] = hc.launchOSConflict() == false
        let regK = hc.selfTestRegistration(id: "launcher")
        ev["registrationK"] = regK
        checks["K_passive_rule"] = hc.selfTestIsPassive(keyCode: 40, modifiers: 0)
        checks["K_not_carbon"] = (regK["carbonRegistered"] as? Bool) == false
        checks["K_local_monitor"] = (regK["localMonitor"] as? Bool) == true
        checks["K_global_monitor_matches_ax"] = (regK["globalMonitor"] as? Bool) == axTrusted
        onMain { hc.setWebTextInputFocused(true, source: "selftest") }
        let trigFocused: Bool = onMain { hc.selfTestWouldTrigger(id: "launcher") }
        ev["wouldTriggerWithTextFocus"] = trigFocused
        checks["text_focus_does_not_trigger"] = trigFocused == false
        onMain { hc.setWebTextInputFocused(false, source: "selftest") }
        Thread.sleep(forTimeInterval: 0.15)
        let trigBlur: Bool = onMain { hc.selfTestWouldTrigger(id: "launcher") }
        ev["wouldTriggerWithoutTextFocus"] = trigBlur
        checks["no_text_focus_would_trigger"] = trigBlur == true
        // 2) 非字符编辑键 Tab（keyCode 48）——V11：同样不注册 Carbon
        let setTab = hc.setBinding(id: "launcher", keyCode: 48, modifiers: 0)
        ev["setTab"] = setTab
        checks["set_single_tab_ok"] = (setTab["ok"] as? Bool) == true
        let regTab = hc.selfTestRegistration(id: "launcher")
        ev["registrationTab"] = regTab
        checks["tab_passive_rule"] = hc.selfTestIsPassive(keyCode: 48, modifiers: 0)
        checks["tab_not_carbon"] = (regTab["carbonRegistered"] as? Bool) == false
        checks["tab_local_monitor"] = (regTab["localMonitor"] as? Bool) == true
        // F 键仍走 Carbon（纯功能键）
        checks["F2_still_carbon_rule"] = hc.selfTestIsPassive(keyCode: 120, modifiers: 0) == false
        // 3) 恢复原绑定
        let restore = hc.setBinding(id: "launcher", keyCode: UInt32(origKC), modifiers: UInt32(origMods))
        ev["restore"] = restore
        checks["restore_ok"] = (restore["ok"] as? Bool) == true
        let regAfter = hc.selfTestRegistration(id: "launcher")
        ev["registrationRestored"] = regAfter
        checks["restored_binding"] = (regAfter["keyCode"] as? Int) == origKC && (regAfter["modifiers"] as? Int) == origMods
        checks["conflict_flag_restored_consistent"] = hc.launchOSConflict() == (loRunning && launcherIsOptSpace)
        // HotkeyCenter 的界面状态（active=false 即界面显示「未生效」；被 LaunchOS 等占用 ⌥Space 时为 false）
        if let afterSnap = hc.snapshot().first(where: { ($0["id"] as? String) == "launcher" }) {
            ev["launcherStatusAfterRestore"] = ["active": afterSnap["active"] ?? false, "label": afterSnap["label"] ?? "",
                                                 "keyCode": afterSnap["keyCode"] ?? 0, "modifiers": afterSnap["modifiers"] ?? 0]
        }
        hc.setWebTextInputFocused(false, source: "selftest")
        if let data = originalHotkeysFile {
            try? data.write(to: URL(fileURLWithPath: hotkeysPath()), options: .atomic)
        }
        return makeResult("T8", "单键热键（K / Tab）走被动监听，不注册 Carbon，文本焦点不触发", checks, ev, attempts: attempts,
                          notes: ["系统级真实按键（在其他应用里按 K/Tab）不在进程内自检范围；这里验证注册方式、Carbon 未注册、输入焦点判定与恢复。"])
    }

    // MARK: T9 完成（Done）

    private func testT9() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        try? FileManager.default.createDirectory(atPath: selftestSaveDir, withIntermediateDirectories: true)
        let p1 = callAction("capture.prefsSet", ["saveDir": selftestSaveDir, "askSaveDir": false, "saveOnDone": false])
        ev["prefsSetA"] = p1
        checks["prefs_set"] = (p1["ok"] as? Bool) == true && (p1["saveDir"] as? String) == selftestSaveDir
        // ---- A: saveOnDone=false：完成 = 写剪贴板 PNG + 关闭编辑器，不保存文件、不弹面板 ----
        let files0 = fileNames(selftestSaveDir)
        guard openHistoryEditor(), waitEditorLoaded(timeout: 15) != nil, let winA = editorWin(), let wvA = editorWV() else {
            checks["editor_opened_A"] = false
            ev["lastHotkeyFailure"] = SelfTest.lastHotkeyFailure
            return makeResult("T9", "完成 = 复制剪贴板 PNG + 关闭编辑器（无 NSSavePanel）；可选同时保存", checks, ev, attempts: attempts)
        }
        let mkA = makeDirty(wvA)
        ev["dirtySetupA"] = mkA
        checks["dirty_A"] = (mkA["dirty"] as? Bool) == true
        onMain { NSApp.activate(ignoringOtherApps: true); winA.makeKeyAndOrderFront(nil) }
        let doneCalls = 0
        _ = doneCalls
        _ = evalJS(wvA, "document.getElementById('edCopyBtn').click(); true")
        attempts.append("JS click #edCopyBtn（完成）→ capture.doneImage")
        let closedA = waitFor(8) { onMain { capture.selfTestEditorWindow == nil } }
        checks["done_closes_editor"] = closedA
        Thread.sleep(forTimeInterval: 0.3)
        let clipA = clipboardPNGInfo()
        ev["clipboardAfterDoneA"] = clipA
        checks["done_writes_png_to_clipboard"] = (clipA["pngBytes"] as? Int ?? 0) > 0
        checks["done_no_save_or_open_panel_window"] = !onMain { NSApp.windows.contains { $0.isVisible && ($0 is NSSavePanel || $0 is NSOpenPanel) } }
        checks["done_without_saveOnDone_writes_no_file"] = fileNames(selftestSaveDir) == files0
        // ---- B: saveOnDone=true：完成同时自动保存到保存目录（自动命名、无面板）+ 剪贴板 PNG + 关闭 ----
        let p2 = callAction("capture.prefsSet", ["saveOnDone": true])
        ev["prefsSetB"] = p2
        checks["prefs_set_saveOnDone"] = (p2["ok"] as? Bool) == true && (p2["saveOnDone"] as? Bool) == true
        guard openHistoryEditor(), waitEditorLoaded(timeout: 15) != nil, let wvB = editorWV() else {
            checks["editor_opened_B"] = false
            _ = callAction("capture.prefsSet", ["saveOnDone": false])
            return makeResult("T9", "完成 = 复制剪贴板 PNG + 关闭编辑器（无 NSSavePanel）；可选同时保存", checks, ev, attempts: attempts)
        }
        _ = makeDirty(wvB)
        _ = evalJS(wvB, "document.getElementById('edCopyBtn').click(); true")
        let closedB = waitFor(8) { onMain { capture.selfTestEditorWindow == nil } }
        let newFiles = fileNames(selftestSaveDir).filter { !files0.contains($0) }
        let valid = newFiles.contains { (validPNG(selftestSaveDir + "/" + $0)["ok"] as? Bool) == true }
        let sizes = newFiles.map { (validPNG(selftestSaveDir + "/" + $0)["bytes"] as? Int) ?? 0 }
        ev["doneSaveOnDoneFiles"] = newFiles
        ev["doneSaveOnDoneSizes"] = sizes
        checks["done_saveOnDone_closes_editor"] = closedB
        checks["done_saveOnDone_writes_valid_png"] = newFiles.count >= 1 && valid
        checks["done_saveOnDone_clipboard_png"] = (clipboardPNGInfo()["pngBytes"] as? Int ?? 0) > 0
        // ---- C: saveOnDone 保存失败（保存目录不可写）：不关闭编辑器，显示可见错误 toast ----
        let badDir = "/dev/null/ll-selftest-cannot"
        let p3 = callAction("capture.prefsSet", ["saveDir": badDir, "saveOnDone": true, "askSaveDir": false])
        ev["prefsSetC"] = p3
        var cOpened = false
        if openHistoryEditor(), waitEditorLoaded(timeout: 15) != nil, let winC = editorWin(), let wvC = editorWV() {
            cOpened = true
            _ = makeDirty(wvC)
            onMain { NSApp.activate(ignoringOtherApps: true); winC.makeKeyAndOrderFront(nil) }
            _ = evalJS(wvC, "window.__lastToast = null; document.getElementById('edCopyBtn').click(); true")
            Thread.sleep(forTimeInterval: 0.9)
            let cEditorOpen = onMain { capture.selfTestEditorWindow != nil }
            let cToast = jsonDict(evalJS(wvC, "window.__lastToast ? JSON.stringify(window.__lastToast) : '{}'").value) ?? [:]
            let tt = cToast["text"] as? String ?? ""
            ev["saveFailEditorOpen"] = cEditorOpen
            ev["saveFailToast"] = cToast
            checks["save_fail_keeps_editor_open"] = cEditorOpen
            checks["save_fail_toast_is_error"] = (cToast["bad"] as? Bool) == true && (tt.contains("保存") || tt.lowercased().contains("saving"))
            if cEditorOpen { onMain { capture.selfTestForceCloseEditor() }; _ = waitFor(4) { onMain { capture.selfTestEditorWindow == nil } } }
        } else {
            checks["save_fail_keeps_editor_open"] = false
            checks["save_fail_toast_is_error"] = false
        }
        ev["saveFailOpened"] = cOpened
        _ = callAction("capture.prefsSet", ["saveDir": selftestSaveDir, "saveOnDone": false])
        return makeResult("T9", "完成 = 复制剪贴板 PNG + 关闭编辑器（无 NSSavePanel）；可选同时保存（失败不关+错误提示）", checks, ev, attempts: attempts)
    }

    // MARK: T10 保存（ask=false 自动落到设置目录；同名不覆盖）

    private func testT10() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let ps = callAction("capture.prefsSet", ["saveDir": selftestSaveDir, "askSaveDir": false, "saveOnDone": false])
        ev["prefsSet"] = ps
        checks["prefs_ask_false"] = (ps["ok"] as? Bool) == true && (ps["askSaveDir"] as? Bool) == false && (ps["saveDir"] as? String) == selftestSaveDir
        let files0 = fileNames(selftestSaveDir)
        guard openHistoryEditor(), waitEditorLoaded(timeout: 15) != nil, let win = editorWin(), let wv = editorWV() else {
            checks["editor_opened"] = false
            return makeResult("T10", "保存（每次询问关闭）：自动存到设置的保存目录、文件有效、同名不覆盖、留在编辑器", checks, ev, attempts: attempts)
        }
        let mk = makeDirty(wv)
        ev["dirtySetup"] = mk
        checks["dirty_before_save"] = (mk["dirty"] as? Bool) == true
        onMain { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil) }
        _ = evalJS(wv, "document.getElementById('edSaveBtn').click(); true")
        attempts.append("JS click #edSaveBtn（保存）→ capture.saveImage；askSaveDir=false 走自动保存")
        let saved1 = waitFor(10) { !fileNames(selftestSaveDir).filter { !files0.contains($0) }.isEmpty }
        let new1 = fileNames(selftestSaveDir).filter { !files0.contains($0) }
        ev["firstSaveFiles"] = new1
        let valid1 = new1.first.map { validPNG(selftestSaveDir + "/" + $0) } ?? ["ok": false, "bytes": 0]
        let valid1ok = (valid1["ok"] as? Bool) == true
        let valid1bytes = (valid1["bytes"] as? Int) ?? 0
        ev["firstSaveValid"] = ["ok": valid1ok, "bytes": valid1bytes]
        checks["save_writes_file_to_setting_dir"] = saved1 && new1.count == 1
        checks["save_file_valid_png"] = valid1ok
        checks["save_no_panel_window"] = !onMain { NSApp.windows.contains { $0.isVisible && ($0 is NSSavePanel || $0 is NSOpenPanel) } }
        Thread.sleep(forTimeInterval: 0.3)
        let stillOpen = onMain { capture.selfTestEditorWindow != nil }
        let dirtyAfterSave = truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value)
        ev["afterFirstSave"] = ["editorOpen": stillOpen, "dirty": dirtyAfterSave]
        checks["save_keeps_editor_open"] = stillOpen
        checks["save_clears_dirty"] = !dirtyAfterSave
        // 再保存一次：自动命名/同名追加 -2，不覆盖第一份
        _ = evalJS(wv, "document.getElementById('edSaveBtn').click(); true")
        let saved2 = waitFor(10) { fileNames(selftestSaveDir).filter { !files0.contains($0) }.count >= 2 }
        Thread.sleep(forTimeInterval: 0.3)
        let new2 = fileNames(selftestSaveDir).filter { !files0.contains($0) }
        let firstStill = new1.first.map { validPNG(selftestSaveDir + "/" + $0) } ?? ["ok": false, "bytes": 0]
        let firstStillOk = (firstStill["ok"] as? Bool) == true
        let firstStillBytes = (firstStill["bytes"] as? Int) ?? 0
        ev["secondSaveFiles"] = new2
        ev["firstFileAfterSecondSave"] = ["ok": firstStillOk, "bytes": firstStillBytes]
        checks["second_save_adds_new_file"] = saved2 && new2.count == 2
        checks["second_save_does_not_overwrite_first"] = firstStillOk && firstStillBytes == valid1bytes && Set(new2).count == 2
        // 同名不覆盖探针：同一名字连续两次 → name.png / name-2.png
        let probeDir = selftestSaveDir + "/dedupe"
        let probe: [String] = onMain { capture.selfTestDedupeProbe(dir: probeDir, name: "same-name.png") }
        ev["dedupeProbe"] = probe
        checks["dedupe_appends_dash_2"] = probe.count == 2 && probe[0] == "same-name.png" && probe[1] == "same-name-2.png"
        // F2：自动保存文件名前缀随界面语言（中文「截图-」/ 英文 "Screenshot-"）
        let zhName: String = onMain { capture.selfTestExportName(zh: true) }
        let enName: String = onMain { capture.selfTestExportName(zh: false) }
        ev["exportNames"] = ["zh": zhName, "en": enName]
        checks["auto_name_zh_prefix"] = zhName.hasPrefix("截图-") && zhName.hasSuffix(".png")
        checks["auto_name_en_prefix_Screenshot"] = enName.hasPrefix("Screenshot-") && enName.hasSuffix(".png")
        // 主设置弹层（template.html 设置页）也有同一组截图保存设置，并显示同一份 UserDefaults（刚由 prefsSet 改成 selftestSaveDir）
        if let mv: WKWebView = onMain({ (NSApp.delegate as? AppDelegate)?.webView }) {
            _ = evalJS(mv, "window.loadCapSavePrefs ? loadCapSavePrefs() : null; true")
            let jsCap = "(function(){var d=document.getElementById('setCapSaveDir'),a=document.getElementById('setCapAskSaveDir'),o=document.getElementById('setCapSaveOnDone'),p=document.getElementById('btnSetCapSaveDir'),r=document.getElementById('btnSetCapSaveDirReset');if(!d||!a||!o||!p||!r)return JSON.stringify({ok:false});return JSON.stringify({ok:true,dir:(d.textContent||''),ask:!!a.checked,done:!!o.checked,group:!!document.querySelector('#settingsPage [data-i18n=\"set.capture.title\"]'),labels:[(p.textContent||'').trim(),(r.textContent||'').trim(),a.getAttribute('aria-label')||'',o.getAttribute('aria-label')||'']});})()"
            let v = waitForJS(mv, timeout: 6, jsCap) { val in (self.jsonDict(val)?["ok"] as? Bool) == true }
            let inf = jsonDict(v) ?? [:]
            let lbs = (inf["labels"] as? [String]) ?? []
            ev["mainSettingsCapture"] = inf
            checks["main_settings_controls_exist"] = (inf["ok"] as? Bool) == true && (inf["group"] as? Bool) == true
                && lbs.count == 4 && lbs.allSatisfy { !$0.isEmpty }
            checks["main_settings_shows_shared_prefs"] = (inf["dir"] as? String) == selftestSaveDir
                && (inf["ask"] as? Bool) == false && (inf["done"] as? Bool) == false
        } else {
            checks["main_settings_controls_exist"] = false
            checks["main_settings_shows_shared_prefs"] = false
            ev["mainSettingsCapture"] = ["error": "main webView unavailable"]
        }
        _ = bridgeCloseEditor()
        return makeResult("T10", "保存（每次询问关闭）：自动存到设置的保存目录、文件有效、同名不覆盖、留在编辑器；英文文件名 Screenshot-；主设置页同一组控件", checks, ev, attempts: attempts)
    }

    // MARK: T11 保存（ask=true 弹 NSSavePanel，默认目录=设置目录；取消不改/不保存）

    private func testT11() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let ps = callAction("capture.prefsSet", ["saveDir": selftestSaveDir, "askSaveDir": true, "saveOnDone": false])
        ev["prefsSet"] = ps
        let files0 = fileNames(selftestSaveDir)
        guard openHistoryEditor(), waitEditorLoaded(timeout: 15) != nil, let win = editorWin(), let wv = editorWV() else {
            checks["editor_opened"] = false
            _ = callAction("capture.prefsSet", ["askSaveDir": false])
            return makeResult("T11", "每次保存都询问：NSSavePanel 出现（默认目录=保存目录），取消不改设置/不写文件/编辑器仍在", checks, ev, attempts: attempts)
        }
        _ = makeDirty(wv)
        onMain { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil) }
        _ = evalJS(wv, "document.getElementById('edSaveBtn').click(); true")
        attempts.append("JS click #edSaveBtn（保存）→ capture.saveImage；askSaveDir=true 走 NSSavePanel")
        let appeared = waitFor(6) { (savePanelInfo()["appeared"] as? Bool) == true }
        let info = savePanelInfo()
        ev["savePanel"] = info
        checks["save_panel_appears_when_ask_true"] = appeared
        let dir = info["dir"] as? String ?? ""
        checks["save_panel_default_dir_is_setting"] = dir == selftestSaveDir || dir.hasPrefix(selftestSaveDir)
        if appeared {
            cancelSavePanels()
            attempts.append("程序调用 NSSavePanel.cancel(nil) / endSheet(.cancel) 取消（不是人工选路径）")
            let gone = waitFor(5) { (savePanelInfo()["appeared"] as? Bool) != true }
            ev["panelDismissed"] = gone
            checks["save_panel_cancelled"] = gone
            Thread.sleep(forTimeInterval: 0.4)
            checks["cancel_keeps_editor_open"] = onMain { capture.selfTestEditorWindow != nil }
            checks["cancel_writes_no_file"] = fileNames(selftestSaveDir) == files0
            let st = truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value)
            ev["dirtyAfterCancel"] = st
            checks["cancel_keeps_dirty"] = st
            _ = bridgeCloseEditor()
        } else {
            checks["save_panel_cancelled"] = false
            checks["cancel_keeps_editor_open"] = false
            checks["cancel_writes_no_file"] = false
            checks["cancel_keeps_dirty"] = false
            ev["note"] = "NSSavePanel 未出现（或未被检测到）：如实记失败，T11 未通过"
        }
        _ = callAction("capture.prefsSet", ["askSaveDir": false])
        return makeResult("T11", "每次保存都询问：NSSavePanel 出现（默认目录=保存目录），取消不改设置/不写文件/编辑器仍在", checks, ev, attempts: attempts,
                          notes: ["面板由程序取消；真实点「保存」选路径未人工验证。"])
    }

    // MARK: T12 文字 WYSIWYG

    private func measureWysiwyg(_ label: String) -> [String: Any] {
        var out: [String: Any] = ["label": label]
        guard let wv = editorWV() else { out["error"] = "no editor"; return out }
        _ = evalJS(wv, "document.querySelector('[data-tool=\\\"text\\\"]').click(); true")
        let jsDown = "(function(){var svg=document.getElementById('edSvg');var r=svg.getBoundingClientRect();svg.dispatchEvent(new PointerEvent('pointerdown',{clientX:r.left+r.width*0.5,clientY:r.top+r.height*0.5,pointerId:1,button:0,bubbles:true,cancelable:true}));return true;})()"
        _ = evalJS(wv, jsDown)
        let shown = waitForJS(wv, timeout: 5, "(function(){var t=document.getElementById('edTextInput');return JSON.stringify({shown:!!(t&&!t.hidden)});})()") { v in (self.jsonDict(v)?["shown"] as? Bool) == true } != nil
        out["textareaShown"] = shown
        let h1 = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["editing"] = h1["editingNow"] ?? [:]
        out["displayScale"] = h1["displayScale"] ?? 0
        out["annK"] = h1["annK"] ?? 0
        // 短两行（含硬换行）：字号/行高/位置/两行高度
        _ = evalJS(wv, "(function(){var t=document.getElementById('edTextInput');t.focus();t.value='自检文字\\n第二行AB';t.dispatchEvent(new Event('input',{bubbles:true}));return true;})()")
        Thread.sleep(forTimeInterval: 0.1)
        let h2 = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["editing2"] = h2["editingNow"] ?? [:]
        let rectJ = jsonDict(evalJS(wv, "(function(){var t=document.getElementById('edTextInput');var r=t.getBoundingClientRect();return JSON.stringify({h:r.height,sh:t.scrollHeight,lh:parseFloat(getComputedStyle(t).lineHeight)});})()").value) ?? [:]
        out["twoLines"] = rectJ
        _ = evalJS(wv, "document.querySelector('[data-tool=\\\"pen\\\"]').click(); true")
        Thread.sleep(forTimeInterval: 0.15)
        let h3 = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["commit"] = h3["commit"] ?? [:]
        out["dirtyAfterCommit"] = truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value)
        // 长文本（宽于编辑框 420 屏幕像素）：textarea 软换行 vs 提交后画布折行
        _ = evalJS(wv, "document.querySelector('[data-tool=\\\"text\\\"]').click(); true")
        _ = evalJS(wv, "(function(){var svg=document.getElementById('edSvg');var r=svg.getBoundingClientRect();svg.dispatchEvent(new PointerEvent('pointerdown',{clientX:r.left+r.width*0.25,clientY:r.top+r.height*0.35,pointerId:2,button:0,bubbles:true,cancelable:true}));return true;})()")
        _ = waitForJS(wv, timeout: 4, "(function(){var t=document.getElementById('edTextInput');return JSON.stringify({shown:!!(t&&!t.hidden)});})()") { v in (self.jsonDict(v)?["shown"] as? Bool) == true }
        let longText = "这是一段很长的文字用来验证自动换行是否与提交后的画布绘制一致 long-english-words-mixed-1234567890 再追加一些汉字让总宽度超过四百二十屏幕像素很多。"
        let jsVal = "(function(){var t=document.getElementById('edTextInput');t.focus();t.value='" + longText + "';t.dispatchEvent(new Event('input',{bubbles:true}));return true;})()"
        _ = evalJS(wv, jsVal)
        Thread.sleep(forTimeInterval: 0.12)
        let hL = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["longEdit"] = hL["editingNow"] ?? [:]
        _ = evalJS(wv, "document.querySelector('[data-tool=\\\"pen\\\"]').click(); true")
        Thread.sleep(forTimeInterval: 0.15)
        let hC = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["longCommit"] = hC["commit"] ?? [:]
        out["longShape"] = hC["shape"] ?? [:]
        // 重绘（resize → fitStage/render）后形状 size/wrap 保留
        _ = evalJS(wv, "window.dispatchEvent(new Event('resize')); true")
        Thread.sleep(forTimeInterval: 0.15)
        let hR = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["afterResize"] = hR["shape"] ?? [:]
        // 撤销 → 重做后形状（含 size/wrap）仍保留
        _ = evalJS(wv, "(function(){var u=document.getElementById('edUndoBtn');var r=document.getElementById('edRedoBtn');if(u)u.click();if(r)r.click();return true;})()")
        Thread.sleep(forTimeInterval: 0.12)
        let hU = jsonDict(evalJS(wv, "window.__captureTextWysiwyg()").value) ?? [:]
        out["afterUndoRedo"] = hU["shape"] ?? [:]
        return out
    }

    private func wysiwygChecks(_ r: [String: Any], _ prefix: String) -> [String: Bool] {
        func dbl(_ d: [String: Any]?, _ k: String) -> Double { return (d?[k] as? NSNumber)?.doubleValue ?? 0 }
        let e = r["editing"] as? [String: Any]
        let e2 = r["editing2"] as? [String: Any]
        let c = r["commit"] as? [String: Any]
        let tl = r["twoLines"] as? [String: Any]
        let le = r["longEdit"] as? [String: Any]
        let lc = r["longCommit"] as? [String: Any]
        let ls = r["longShape"] as? [String: Any]
        let ar = r["afterResize"] as? [String: Any]
        let au = r["afterUndoRedo"] as? [String: Any]
        var o: [String: Bool] = [:]
        o[prefix + "_textarea_shown"] = (r["textareaShown"] as? Bool) == true
        o[prefix + "_scaled_down_display"] = dbl(r, "displayScale") > 0 && dbl(r, "displayScale") < 1.001 && dbl(r, "annK") > 1
        o[prefix + "_editing_font_matches_render"] = abs(dbl(e, "textareaFontPx") - dbl(e, "renderFontScreenPx")) < 0.6 && dbl(e, "textareaFontPx") > 1
        o[prefix + "_editing_lineheight_matches"] = abs(dbl(e, "textareaLineHeightPx") - dbl(e, "renderLineHeightScreenPx")) < 0.6
        o[prefix + "_no_padding_border"] = dbl(e, "textareaPaddingLeft") == 0 && dbl(e, "textareaPaddingTop") == 0 && dbl(e, "textareaBorderLeft") == 0 && dbl(e, "textareaBorderTop") == 0
        o[prefix + "_position_matches_anchor"] = abs(dbl(e, "textareaLeft") - dbl(e, "expectedLeft")) < 1 && abs(dbl(e, "textareaTop") - dbl(e, "expectedTop")) < 1
        o[prefix + "_multiline_keeps_font"] = abs(dbl(e2, "textareaFontPx") - dbl(e2, "renderFontScreenPx")) < 0.6 && abs(dbl(e2, "textareaLineHeightPx") - dbl(e2, "renderLineHeightScreenPx")) < 0.6
        o[prefix + "_textarea_fits_two_lines"] = dbl(tl, "h") >= dbl(e2, "textareaLineHeightPx") * 2 - 1
        o[prefix + "_commit_matches_edit_font"] = abs(dbl(c, "screenFontPx") - dbl(e, "textareaFontPx")) < 0.6 && dbl(c, "lines") >= 2
        o[prefix + "_commit_matches_edit_lineheight"] = abs(dbl(c, "screenLineHeightPx") - dbl(e, "textareaLineHeightPx")) < 0.6
        o[prefix + "_dirty_after_commit"] = (r["dirtyAfterCommit"] as? Bool) == true
        // 长文本软换行
        o[prefix + "_long_wrap_lines_match"] = dbl(le, "visualLines") >= 2 && dbl(le, "softLines") == dbl(le, "visualLines")
        o[prefix + "_long_wrap_unit_consistent"] = dbl(le, "wrapImagePx") > 0 && abs(dbl(le, "wrapImagePx") * dbl(le, "displayScale") - dbl(le, "textareaWidthScreen")) < 1.5
        o[prefix + "_long_commit_lines_match"] = dbl(lc, "lines") == dbl(le, "visualLines") && dbl(ls, "lines") == dbl(le, "visualLines") && abs(dbl(ls, "wrap") - dbl(le, "wrapImagePx")) < 0.6
        o[prefix + "_long_commit_bbox"] = dbl(ls, "maxLineWidthImagePx") <= dbl(ls, "wrap") + 0.6
            && abs(dbl(ls, "heightScreenPx") - dbl(ls, "lines") * dbl(ls, "screenLineHeightPx")) < 0.6
        o[prefix + "_long_shape_kept_after_resize"] = abs(dbl(ar, "size") - dbl(ls, "size")) < 0.01 && abs(dbl(ar, "wrap") - dbl(ls, "wrap")) < 0.01 && dbl(ar, "lines") == dbl(ls, "lines") && dbl(ls, "size") > 0
        o[prefix + "_long_shape_kept_after_undo_redo"] = abs(dbl(au, "size") - dbl(ls, "size")) < 0.01 && abs(dbl(au, "wrap") - dbl(ls, "wrap")) < 0.01 && dbl(au, "lines") == dbl(ls, "lines") && dbl(ls, "size") > 0
        return o
    }

    private func testT12() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        // 普通编辑器
        let openA = openHistoryEditor()
        ev["openNormal"] = openA
        if openA, waitEditorLoaded(timeout: 15) != nil {
            let rA = measureWysiwyg("normal")
            ev["normal"] = rA
            checks.merge(wysiwygChecks(rA, "normal")) { _, new in new }
            _ = bridgeCloseEditor()
        } else {
            checks["normal_editor_open"] = false
        }
        // 就地编辑器（区域截图）
        let before = onMain { capture.selfTestHistoryCount }
        _ = callAction("capture.quick", ["mode": "region"])
        let ov = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        if ov { _ = driveOverlay(selftestRect(offset: 20)) }
        let shownB = waitFor(15) { onMain { capture.selfTestEditorWindow != nil } }
        if shownB, waitEditorLoaded(timeout: 15) != nil {
            let rB = measureWysiwyg("inplace")
            ev["inplace"] = rB
            checks.merge(wysiwygChecks(rB, "inplace")) { _, new in new }
            checks["inplace_mode_active"] = onMain { capture.selfTestEditorInPlace }
            _ = bridgeCloseEditor()
        } else {
            checks["inplace_editor_open"] = false
            ev["lastHotkeyFailure"] = SelfTest.lastHotkeyFailure
        }
        checks["history_added_only_region_shot"] = onMain { capture.selfTestHistoryCount } == before + 1
        ev["normalDisplayScale"] = (ev["normal"] as? [String: Any])?["displayScale"] ?? 0
        ev["inplaceDisplayScale"] = (ev["inplace"] as? [String: Any])?["displayScale"] ?? 0
        return makeResult("T12", "文字标注 WYSIWYG（编辑框字号/行高/位置 = 提交后画布渲染；普通+就地缩小缩放）", checks, ev)
    }

    // MARK: T13 启动台浮层（真实入口打开、色标背景、换壁纸重建/失败回退、rAF 帧率、Esc 恢复）

    private func testT13() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let lm = LauncherModule.shared
        func info() -> [String: Any] { onMain { lm.selfTestOverlayInfo() } }
        func normalVisibleCount() -> Int {
            onMain {
                let ow = lm.selfTestOverlayWindow()
                return NSApp.windows.filter {
                    $0.isVisible && $0.level.rawValue >= 0 && $0.level.rawValue < 20 && $0 !== ow
                }.count
            }
        }
        func hiddenRegularApps() -> Int {
            onMain {
                NSWorkspace.shared.runningApplications.filter {
                    $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                    $0.isHidden && !$0.isTerminated
                }.count
            }
        }
        if (info()["visible"] as? Bool) == true {
            onMain { lm.selfTestEscapeOverlay() }
            _ = waitFor(3) { (info()["visible"] as? Bool) != true }
        }
        let winsBefore = normalVisibleCount()
        let hiddenBefore = hiddenRegularApps()
        ev["windowsBefore"] = winsBefore
        ev["hiddenRegularAppsBefore"] = hiddenBefore

        // 1) 真实入口打开启动台浮层（LauncherModule.showOverlay 路径）
        onMain { lm.selfTestShowOverlay() }
        let opened = waitFor(6) { (info()["visible"] as? Bool) == true && (info()["windowVisible"] as? Bool) == true }
        checks["overlay_opened_via_show_overlay"] = opened
        let bgReady = waitFor(6) { (info()["bgHasImage"] as? Bool) == true && (info()["bgViewHasContents"] as? Bool) == true }
        checks["background_grade_image_ready"] = bgReady
        ev["afterOpen"] = info()
        guard let wv = onMain({ lm.selfTestOverlayWebView() }) else {
            checks["overlay_webview_exists"] = false
            return makeResult("T13", "启动台浮层：真实入口打开+色标背景、换壁纸重建/失败保留旧图、rAF 0.8s 翻页帧率、Esc 关闭恢复", checks, ev, attempts: attempts)
        }
        checks["overlay_webview_exists"] = true
        let jsReady = waitForJS(wv, timeout: 10,
                                "(function(){var c=document.querySelectorAll('.lp-cell').length;var d=document.querySelectorAll('.lp-dot').length;return JSON.stringify({cells:c,dots:d,ready:!!window.__launcherShow});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return ((d["cells"] as? Int) ?? 0) >= 10 && ((d["dots"] as? Int) ?? 0) >= 1
        }
        ev["jsReady"] = jsonDict(jsReady) ?? [:]
        checks["launcher_ui_ready"] = jsReady != nil
        Thread.sleep(forTimeInterval: 0.35)

        // 2) 换壁纸：把轮询的 lastSeen 置为过期值，下一拍（≤1s）轮询发现变化 → 强制重建（旧图先留）
        let infoA = info()
        let genA = (infoA["bgGeneration"] as? Int) ?? 0
        onMain { lm.selfTestSimulateWallpaperChange() }
        let regenStarted = waitFor(4) { ((info()["bgGeneration"] as? Int) ?? 0) > genA }
        let regenDone = regenStarted && waitFor(6) { ((info()["bgPending"] as? String) ?? "") == "" }
        ev["bgBeforeNotify"] = infoA
        ev["bgAfterNotify"] = info()
        checks["wallpaper_change_triggers_rebuild"] = regenStarted
        checks["background_rebuild_finishes_with_image"] =
            regenDone && (info()["bgHasImage"] as? Bool) == true && (info()["bgViewHasContents"] as? Bool) == true

        // 3) 生成失败（坏 URL，走同一条生成/完成路径）→ 保留旧图，不清背景（R2）
        let infoB = info()
        onMain { lm.selfTestScheduleBadBackground() }
        _ = waitFor(3) { ((info()["bgPending"] as? String) ?? "") == "" }
        Thread.sleep(forTimeInterval: 0.25)
        let infoC = info()
        ev["bgBeforeFailedGeneration"] = infoB
        ev["bgAfterFailedGeneration"] = infoC
        checks["failed_generation_keeps_old_image"] =
            (infoC["bgHasImage"] as? Bool) == true &&
            (infoC["bgKey"] as? String) == (infoB["bgKey"] as? String) &&
            (infoC["bgViewHasContents"] as? Bool) == true &&
            ((infoC["bgKey"] as? String) ?? "").hasPrefix("selftest-bad") == false

        // 4) 动效采样：requestAnimationFrame 0.8s，150ms 处派发 ArrowRight 翻页
        let perfScript = #"""
        (function(){
          window.__llPerfResult = null;
          var dots = document.querySelectorAll('.lp-dot');
          function activeIdx(){ var d = document.querySelector('.lp-dot.is-active'); return d ? Number(d.getAttribute('data-page')) : -1; }
          var perf = { times: [], done: false, pageBefore: activeIdx(), pages: dots.length };
          window.__llPerf = perf;
          var t0 = performance.now();
          function step(t){
            perf.times.push(t);
            if (t - t0 < 800) { requestAnimationFrame(step); return false; }
            perf.done = true;
            var ts = perf.times, iv = [];
            for (var i = 1; i < ts.length; i++) iv.push(ts[i] - ts[i-1]);
            var sum = 0, mx = 0, over = 0;
            for (var j = 0; j < iv.length; j++) { sum += iv[j]; if (iv[j] > mx) mx = iv[j]; if (iv[j] > 25) over++; }
            var avg = iv.length ? sum / iv.length : 0;
            perf.result = { frames: ts.length, intervals: iv.length, avgMs: avg, fps: avg > 0 ? 1000 / avg : 0,
              maxMs: mx, over25: over, pageBefore: perf.pageBefore, pageAfter: activeIdx(), pages: perf.pages,
              durationMs: ts.length > 1 ? ts[ts.length-1] - ts[0] : 0 };
            window.__llPerfResult = JSON.stringify(perf.result);
            return false;
          }
          requestAnimationFrame(step);
          setTimeout(function(){
            try {
              var tgt = document.activeElement || document.body || document;
              tgt.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', code: 'ArrowRight', bubbles: true, cancelable: true }));
            } catch (e) {}
          }, 150);
          return JSON.stringify({ started: true, pages: perf.pages, pageBefore: perf.pageBefore });
        })()
        """#
        let perfStart = evalJS(wv, perfScript)
        ev["perfStart"] = perfStart.value ?? ""
        let perfRaw = waitForJS(wv, timeout: 5, "window.__llPerfResult || ''") { v in
            if let s = v as? String, !s.isEmpty { return true }
            return false
        }
        let perf = jsonDict(perfRaw) ?? [:]
        ev["perf"] = perf
        func dbl(_ key: String) -> Double {
            if let d = perf[key] as? Double { return d }
            if let n = perf[key] as? NSNumber { return n.doubleValue }
            return 0
        }
        func intv(_ key: String) -> Int {
            if let i = perf[key] as? Int { return i }
            if let n = perf[key] as? NSNumber { return n.intValue }
            return -1
        }
        let fps = dbl("fps"), maxMs = dbl("maxMs"), avgMs = dbl("avgMs")
        let frames = intv("frames"), over25 = intv("over25"), pages = intv("pages")
        let pageBefore = intv("pageBefore"), pageAfter = intv("pageAfter")
        let hasPerf = !perf.isEmpty
        checks["raf_sample_completed"] = hasPerf && frames >= 30
        checks["raf_avg_fps_ge_55"] = hasPerf && fps >= 55
        checks["raf_max_frame_ms_le_50"] = hasPerf && maxMs > 0 && maxMs <= 50
        checks["raf_over25_frames_le_4"] = hasPerf && over25 >= 0 && over25 <= 4
        checks["page_flipped_during_sample"] = hasPerf && pages > 1 && pageAfter == pageBefore + 1
        ev["perfThresholds"] = ["minAvgFps": 55.0, "maxFrameMs": 50.0, "maxOver25Frames": 4, "sampleMs": 800.0,
                                "note": "真实浮层窗口内 requestAnimationFrame 采样；绝对帧数随显示器刷新率（60/120Hz）变化"]
        ev["perfSummary"] = ["frames": frames, "avgMs": avgMs, "fps": fps, "maxMs": maxMs, "over25": over25,
                             "pageBefore": pageBefore, "pageAfter": pageAfter, "pages": pages]

        // 5) Esc 关闭：浮层消失、主窗口/普通窗口仍在（不再隐藏其他应用/本应用窗口）
        onMain { lm.selfTestEscapeOverlay() }
        let closed = waitFor(4) { (info()["visible"] as? Bool) != true && (info()["windowVisible"] as? Bool) != true }
        Thread.sleep(forTimeInterval: 0.35)
        let winsAfter = normalVisibleCount()
        let hiddenAfter = hiddenRegularApps()
        ev["afterEscape"] = info()
        ev["windowsAfter"] = winsAfter
        ev["hiddenRegularAppsAfter"] = hiddenAfter
        let overlayOnScreen = onMain { lm.selfTestOverlayWindow()?.isVisible ?? false }
        checks["esc_closes_overlay"] = closed && !overlayOnScreen
        checks["main_windows_still_visible_after_esc"] = winsAfter >= 1 && winsAfter == winsBefore
        checks["other_apps_not_hidden"] = hiddenAfter == hiddenBefore
        return makeResult("T13", "启动台浮层：真实入口打开+色标背景、换壁纸重建/失败保留旧图、rAF 0.8s 翻页帧率、Esc 关闭恢复", checks, ev, attempts: attempts,
                          notes: ["帧率在真实浮层窗口内用 requestAnimationFrame 采样 0.8s，期间派发一次 ArrowRight 翻页；阈值 avg≥55fps、最大单帧≤50ms、>25ms 帧数≤4；具体数值见 evidence.perf（随显示器刷新率变化）。",
                                  "换壁纸路径用 1s 轮询 lastSeen 过期后触发重建实测（macOS 27 SDK 的 NSWorkspace 没有公开的换壁纸通知，实现为轮询 desktopImageURL+mtime）；失败回退用坏 URL 走同一生成/完成路径（保留旧图）；未测试真实动态壁纸与崩溃恢复。"])
    }

    // MARK: T7 退出不被拦（最后执行；真实退出在报告写完后带着脏编辑器执行）

    private func testT7() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let openRes = openHistoryEditor()
        ev["openResult"] = openRes
        guard openRes, waitEditorLoaded(timeout: 15) != nil, let wv = editorWV(), let win = editorWin() else {
            checks["editor_opened"] = false
            return makeResult("T7", "dirty 编辑器时退出不被拦（返回 terminateNow，无确认/保存面板）", checks, ev, attempts: attempts)
        }
        let mk = makeDirty(wv)
        ev["dirtySetup"] = mk
        checks["dirty_before_quit"] = (mk["dirty"] as? Bool) == true
        onMain { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil) }
        let replyName: String = onMain {
            guard let d = NSApp.delegate as? AppDelegate else { return "no-delegate" }
            let r = d.applicationShouldTerminate(NSApp)
            if r == .terminateNow { return "terminateNow" }
            if r == .terminateCancel { return "terminateCancel" }
            return "terminateLater"
        }
        ev["applicationShouldTerminateReply"] = replyName
        checks["quit_not_blocked_returns_terminateNow"] = replyName == "terminateNow"
        Thread.sleep(forTimeInterval: 0.5)
        checks["no_confirm_shown_on_quit"] = (confirmInfo(wv)["hidden"] as? Bool) == true
        checks["dirty_editor_kept_for_final_real_quit"] = onMain { capture.selfTestEditorWindow != nil }
        ev["note"] = "最终真实退出在报告写完(finished=true)后带着这个脏编辑器执行 NSApp.terminate(nil)，验证不被拦截（由外部核对进程退出）"
        attempts.append("直接探针 applicationShouldTerminate(NSApp) → 预期 terminateNow；真实退出在报告 finished 后执行")
        return makeResult("T7", "dirty 编辑器时退出不被拦（返回 terminateNow，无确认/保存面板）", checks, ev, attempts: attempts,
                          notes: ["按用户新要求：退出/关闭 = 取消丢弃，不再因未保存标注阻挡。"])
    }

    // MARK: 清理 / 恢复

    private func runCleanup() -> [String: Any] {
        var out: [String: Any] = [:]
        // 1) 关掉可能残留的窗口/浮层/编辑器/选区
        onMain {
            capture.selfTestCancelOverlay()
            capture.selfTestClosePins()
            if capture.selfTestEditorWindow != nil { capture.selfTestForceCloseEditor() }
            if recorder.selfTestHasAreaSelector { recorder.selfTestCancelSelector() }
        }
        if onMain({ recorder.selfTestPhaseName }) != "idle" {
            _ = callAction("recorder.stop", [:], timeout: 30)
            _ = waitFor(20) { onMain { recorder.selfTestPhaseName == "idle" } }
        }
        if onMain({ capture.selfTestLongActive }) {
            _ = callAction("capture.longCancel")
            _ = waitFor(6) { !onMain { capture.selfTestLongActive } }
        }
        Thread.sleep(forTimeInterval: 0.4)
        // 2) 删除本次新增的截图历史条目（只删不在原始快照里的 id；文件由 historyDelete 带走）
        var deletedIds: [String] = []
        var ids = onMain { capture.selfTestHistoryIds() }
        for id in ids where !originalShotIds.contains(id) {
            _ = callAction("capture.historyDelete", ["id": id])
            deletedIds.append(id)
        }
        ids = onMain { capture.selfTestHistoryIds() }
        out["deletedHistoryIds"] = deletedIds
        out["historyIdsSubsetOfOriginal"] = ids.allSatisfy { originalShotIds.contains($0) }
        out["historyCountAfter"] = ids.count
        out["historyCountBefore"] = originalShotIds.count
        // 3) 兜底扫掉本次新产生的图片文件（按 mtime 且 id 不在原始集合，避免碰用户旧文件）
        let cutoff = startedAt.addingTimeInterval(-5)
        var removedFiles: [String] = []
        for sub in ["shots", "thumbs"] {
            let dir = featureDataDir("capture") + "/" + sub
            if let names = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for n in names {
                    let path = dir + "/" + n
                    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                          let mt = attrs[.modificationDate] as? Date, mt >= cutoff else { continue }
                    var id = n
                    if n.hasPrefix("shot-") && n.hasSuffix(".png") {
                        id = String(n.dropFirst(5).dropLast(4))
                    } else if n.hasSuffix(".jpg") {
                        id = String(n.dropLast(4))
                    }
                    if !originalShotIds.contains(id) {
                        try? FileManager.default.removeItem(atPath: path)
                        removedFiles.append(n)
                    }
                }
            }
        }
        out["removedExtraImageFiles"] = removedFiles
        // 4) 录屏：测试文件 + 还原设置与历史文件
        let recDir = recorderOutputDir()
        if let names = try? FileManager.default.contentsOfDirectory(atPath: recDir) {
            for n in names where !originalRecorderDirFiles.contains(n) {
                let path = recDir + "/" + n
                if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                   let mt = attrs[.modificationDate] as? Date, mt >= cutoff {
                    try? FileManager.default.removeItem(atPath: path)
                    out["removedRecorderFiles"] = (out["removedRecorderFiles"] as? [String] ?? []) + [n]
                }
            }
        }
        if let orig = originalRecorderSettings, !orig.isEmpty { _ = callAction("recorder.updateSettings", orig) }
        if let data = originalRecorderFile {
            try? data.write(to: URL(fileURLWithPath: recorderHistoryPath()), options: .atomic)
        } else {
            try? FileManager.default.removeItem(atPath: recorderHistoryPath())
        }
        let recSt = callAction("recorder.status")
        let recHist = callAction("recorder.history")
        out["recorderPhaseAfter"] = recSt["phase"] ?? ""
        out["recorderEntriesAfter"] = (recHist["entries"] as? [[String: Any]])?.count ?? -1
        out["recorderEntriesBefore"] = originalRecorderEntries.count
        out["recorderSettingsAfter"] = recSt["settings"] ?? [:]
        // 5) 热键文件还原（绑定本身在 T8 已恢复）
        if let data = originalHotkeysFile {
            try? data.write(to: URL(fileURLWithPath: hotkeysPath()), options: .atomic)
        }
        out["hotkeysFileRestored"] = originalHotkeysFile != nil
        // 6) 截图保存设置还原（保存目录 / 每次询问 / 完成时同时保存）
        restoreCapturePrefs()
        let prefsAfter = callAction("capture.prefsGet")
        out["capturePrefsAfter"] = prefsAfter
        // 原值若是「未设置 saveDir」→ 结束后也应回到未设置（isDefaultDir=true），不能拿空串去比生效后的默认目录
        let origDirSet = (originalCapturePrefs["saveDirSet"] as? Bool) == true
        let storedDirAfter = UserDefaults.standard.string(forKey: "liuguang.capture.saveDir") ?? ""
        let dirRestored = origDirSet ? (storedDirAfter == (originalCapturePrefs["saveDir"] as? String ?? "")) : storedDirAfter.isEmpty
        out["capturePrefsRestored"] = dirRestored
            && (prefsAfter["askSaveDir"] as? Bool ?? false) == (originalCapturePrefs["askSaveDir"] as? Bool ?? false)
            && (prefsAfter["saveOnDone"] as? Bool ?? false) == (originalCapturePrefs["saveOnDone"] as? Bool ?? false)
        // 删除自检的临时保存目录（T9/T10/T11 的测试文件）
        if !selftestSaveDir.isEmpty, selftestSaveDir.hasPrefix("/tmp/ll-selftest-saves-") {
            try? FileManager.default.removeItem(atPath: selftestSaveDir)
        }
        out["selftestSaveDirRemoved"] = !FileManager.default.fileExists(atPath: selftestSaveDir)
        // 7) 剪贴板：T9 会写剪贴板 PNG（剪贴板模块会把它记进历史）→ 先停采集，再恢复剪贴板内容。
        onMain { ClipboardModule.shared.shutdown() }
        out["clipboard"] = restoreClipboardIfChanged()
        Thread.sleep(forTimeInterval: 0.5)
        // F1：把自检期间新增的剪贴板条目从「模块内存 + 磁盘 + image 文件」一起删掉（只删不在原始历史里的 id），
        // 否则退出时 ClipboardModule.shutdown 的 persistNow 又会把测试条目的悬空记录写回 history.json。
        var origClipIds = Set<String>()
        if let od = originalClipboardHistory,
           let obj = (try? JSONSerialization.jsonObject(with: od)) as? [String: Any],
           let arr = obj["items"] as? [[String: Any]] {
            for it in arr { if let cid = it["id"] as? String { origClipIds.insert(cid) } }
        }
        let removedClipIds: [String] = onMain {
            ClipboardModule.shared.selfTestRemoveNewItems(since: self.startedAt.addingTimeInterval(-2), keep: origClipIds)
        }
        out["removedClipboardItems"] = removedClipIds
        if let data = originalClipboardHistory {
            try? data.write(to: URL(fileURLWithPath: featureDataDir("clipboard") + "/history.json"), options: .atomic)
        }
        var removedClipImages: [String] = []
        let clipImgDir = featureDataDir("clipboard") + "/images"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: clipImgDir) {
            for n in names where !originalClipboardImages.contains(n) {
                try? FileManager.default.removeItem(atPath: clipImgDir + "/" + n)
                removedClipImages.append(n)
            }
        }
        out["clipboardHistoryRestored"] = originalClipboardHistory != nil
        out["removedClipboardImages"] = removedClipImages
        // 复核：恢复后的剪贴板历史里不应再有指向不存在 image 文件的悬空记录
        var danglingClip: [String] = []
        if let d = try? Data(contentsOf: URL(fileURLWithPath: featureDataDir("clipboard") + "/history.json")),
           let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let arr = obj["items"] as? [[String: Any]] {
            for it in arr {
                if let img = it["imageFile"] as? String, !img.isEmpty,
                   !FileManager.default.fileExists(atPath: clipImgDir + "/" + img) {
                    danglingClip.append(img)
                }
            }
        }
        out["clipboardDanglingImagesAfter"] = danglingClip
        out["clipboardHistoryFileBytes"] = (try? Data(contentsOf: URL(fileURLWithPath: featureDataDir("clipboard") + "/history.json")).count) ?? 0
        // 8) 焦点标记
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "selftest")
        // 8) 残留窗口
        Thread.sleep(forTimeInterval: 0.3)
        out["windowsAfter"] = onMain {
            NSApp.windows.filter { $0.isVisible }.map { "\(type(of: $0)):\($0.title)" }
        }
        out["pinsAfter"] = onMain { capture.selfTestPinCount }
        out["editorOpenAfter"] = onMain { capture.selfTestEditorWindow != nil }
        out["longActiveAfter"] = onMain { capture.selfTestLongActive }
        out["recorderPhaseAtEnd"] = onMain { recorder.selfTestPhaseName }
        out["hotkeyRegistrationAfter"] = HotkeyCenter.shared.selfTestRegistration(id: "launcher")
        return out
    }
}
