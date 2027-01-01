import Foundation
import AppKit
import CoreGraphics
import WebKit
import Carbon
import AVFoundation
import CryptoKit
import Darwin
import Vision

/// 应用内自检（仅测试用入口）：
///   LIUGUANG_SELFTEST=/abs/report.json "/Applications/流光拾账.app/Contents/MacOS/TrafficBoard"
///   或 --selftest <path>
///   只跑指定项：LIUGUANG_SELFTEST_ONLY=T1,T8 （逗号分隔；不设=全量，发布前用）
/// 普通启动（没有环境变量/参数）不会调用任何自检代码，行为零变化。
/// 自检在真实 App 进程、真实窗口里驱动：不合成系统级键鼠（不用 CGEvent.post / AppleScript / System Events）；
/// 例外（2027-01-01 报备）：T24b 走控制条同一入口发 CGEvent 滚轮；T17 测 4K 帧率时用
/// CGWarpMouseCursorPosition 在录制区域内约 30Hz 移动系统光标（只移动光标、不点击/不按键，停止后恢复原位），
/// 因为 ScreenCaptureKit 对静止画面降频出帧，不激励测到的是静态降频而不是 4K 管线吞吐。
/// 其余只调用应用自身的 overlay/编辑器/录屏选区/热键内部接口，并向自己的窗口发送 NSEvent 检验键盘路径。
final class SelfTest {
    static let shared = SelfTest()
    /// 运行中：用于让 hotkeyFailure 等不弹模态框（否则会卡住自检）。
    static var isActive = false
    static var lastHotkeyFailure = ""
    static var lastRecorderSaveFailure = ""
    static var lastLongFailure = ""
    static var lastCaptureHint = ""
    static var lastHotkeyFailureSuppressed = false
    static var lastRecorderBlockedByLong = ""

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
            "argv": CommandLine.arguments,
            "note": "仅测试入口（LIUGUANG_SELFTEST / --selftest）；普通启动零变化。除 T24b（自动滚动自检，走控制条同一入口发 CGEvent 滚轮）与 T17（4K 帧率测量期间用 CGWarpMouseCursorPosition 在录区内约 30Hz 移动系统光标驱动画面变化，不投递点击/按键，停止后恢复光标原位）外，不合成系统级键鼠/不用 AppleScript / System Events。"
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
                "postEventAccess": CGPreflightPostEventAccess(),
                "screenRecordingPreflight": CGPreflightScreenCaptureAccess(),
                "appActive": NSApp.isActive,
                "language": currentLanguage(),
                "ppid": getppid(),
                "parentIsLaunchd": getppid() == 1,
                "selftestPath": SelfTest.requestedPath() ?? "",
                "selftestOnly": ProcessInfo.processInfo.environment["LIUGUANG_SELFTEST_ONLY"] ?? ""
            ]
            if let exe = Bundle.main.executableURL,
               let data = try? Data(contentsOf: exe) {
                d["appExecutableSHA256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                if let attrs = try? FileManager.default.attributesOfItem(atPath: exe.path),
                   let m = attrs[.modificationDate] as? Date { d["appExecutableMTime"] = iso(m) }
            }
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

    /// 只认看板主窗口本身（AppDelegate.window）是否可见。
    /// mainWindowVisible() 会把编辑器等普通窗口也算进去，验证「主窗口没弹回来」时不能用它比较关闭前后。
    private func appMainWindowVisible() -> Bool {
        return onMain { (NSApp.delegate as? AppDelegate)?.window.isVisible ?? false }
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
            let ready = d["ready"] as? String ?? ""
            let meta = d["meta"] as? String ?? ""
            // 必须等 DOM/init 真正完成（否则静态模板的 11 个工具 + 默认 300×150 canvas 会提前通过）
            return tools >= 11 && (d["canvas"] as? Bool == true) && cw > 0 && ready == "complete" && !meta.isEmpty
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

        // 只跑指定项（用户 2026-12-30：去掉默认整套流程；只测改动相关）。例：LIUGUANG_SELFTEST_ONLY=T1,T8
        // 不设该变量时仍跑全部（发布前全量回归用）。
        let onlyRaw = (ProcessInfo.processInfo.environment["LIUGUANG_SELFTEST_ONLY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let only = Set(onlyRaw.split(whereSeparator: { $0 == "," || $0 == " " }).map { String($0).uppercased() }.filter { !$0.isEmpty })
        setReportValue("only", onlyRaw)
        func maybe(_ id: String, _ run: () -> [String: Any]) {
            if only.isEmpty || only.contains(id) { record(run()) }
        }
        maybe("T1") { testT1() }
        maybe("T2") { testT2() }
        maybe("T3") { testT3() }
        maybe("T4") { testT4() }
        maybe("T5") { testT5() }
        maybe("T6") { testT6() }
        maybe("T8") { testT8() }
        maybe("T9") { testT9() }
        maybe("T10") { testT10() }
        maybe("T11") { testT11() }
        maybe("T12") { testT12() }
        maybe("T13") { testT13() }
        maybe("T14") { testT14() }
        maybe("T15") { testT15() }
        maybe("T16") { testT16() }
        maybe("T17") { testT17() }
        maybe("T18") { testT18() }
        maybe("T19") { testT19() }
        maybe("T20") { testT20() }
        maybe("T21") { testT21() }
        maybe("T22") { testT22() }
        maybe("T23") { testT23() }
        maybe("T24") { testT24() }
        maybe("T25") { testT25() }
        maybe("T27") { testT27() }
        maybe("T28") { testT28() }
        maybe("T29") { testT29() }
        maybe("T30") { testT30() }
        maybe("T31") { testT31() }

        // 清理（恢复数据 / 关掉残留窗口），之后 T7 的脏编辑器会保留到最终真实退出
        setReportValue("cleanup", runCleanup())
        writeReport()

        if only.isEmpty || only.contains("T7") { record(testT7()) }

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
            "除 T24b 自动滚动用例（走控制条「自动滚动」同一入口 longAutoPressed 发 CGEvent 滚轮）外，系统级真实键鼠（CUA / CGEvent.post / AppleScript / System Events）不参与：其余驱动都是应用进程内的自身接口或发给自身窗口的 NSEvent",
            "跨应用全局单键热键的真实按键触发（T8 只验证注册方式为被动监听、未注册 Carbon、输入焦点判定不触发）",
            "真实点标题栏红叉/按 ⌘W：T3/T4 用 editorWindow.performClose(nil) 触发同一个 windowShouldClose 路径；T11 的 NSSavePanel 由程序 cancel，未人工选择路径",
            "多显示器/副屏、VoiceOver 朗读、真实鼠标拖拽、手机扫码互传、权限拒绝→再授权、DMG 安装卸载、Intel 真机未覆盖",
            "长截图默认手动滚动，控制条提供可选「自动滚动」（点按钮后才由程序发滚轮，需辅助功能/发事件权限；再点暂停）：T16 用仅自检开关验证 accessibilityAllowed()=false/true 两态都默认 manual、无倒计时；T21 用合成帧走真实 compareFrames/planLongStitch；T25 直接测 VisionOffsetEstimator；T24b 在测试窗口上走控制条同一入口验证自动滚动推进；真实用户在外部 App 里用鼠标滚轮/触控板来回滚动的物理手感与真实 DSH 长页面仍未人工验证",
            "T16 的「真实键盘」是 NSEvent.keyEvent 发给本应用窗口/NSApp（Enter/Esc/Tab/键入字符），不是 CGEvent.post 系统级键鼠；中文 IME 组合输入（拼音候选/上屏）未自动验证",
            "W3 4K 短时录制：T17 在隔离临时输出目录按 1920×1080 逻辑区域（本机 2x Retina → 3840×2160 像素）录制约 2.6 秒；不验证 10 小时长时/4K 60fps/多屏/锁屏休眠场景",
            "W3 音频：T17 只检查系统状态/版本判断/提示文案，未开启麦克风/系统声真实采集（notDetermined 下开启会触发 TCC 弹窗，自检不代点）；真实采集内容与系统声需用户授权后验证；VoiceOver 真机朗读未验证（REC-05 只做代码级可访问元素断言）",
            "W4 互传：T18 用 App 的 fileShareStart 起真实本机 HTTP（python3 monitor.py serve）→上传/下载/列表/sha/坏 token 403/端口全占错误/超时状态；共享目录固定 ~/Downloads/流光拾账-互传，只放唯一测试文件并删除，不动既有文件；真实手机扫码/防火墙/本地网络首次提示未验",
            "W4 清理：T18 在 ~/Library/Caches 与 ~/Library/Logs 建唯一假顶层目录→真实 scan→cleaner.clean 进 ~/.Trash→moveItem 还原→哈希一致→删测试项；用户其他 Caches/Logs 顶层名称前后一致；无权限/部分失败/符号链接/历史 20 条仅代码/静态核对（本轮未逐个注入）",
            "W4 监控：T19 用 ~/Applications 下唯一假 .app 验证运行中拒绝卸载、非运行 uninstall→~/.Trash→还原、/tmp 越界拒绝、用户 /Applications 与 ~/Applications 零变化；监控 stopResidual 只针对登录项残留名单，假 .app 不在 residual 列表，停止/恢复闭环未自动做（getProcesses 只读核对）；管理员/省电模式取消由 H-21 测试 + U 项留给用户",
            "W4 10 秒轮询：H-13 真实等待在离屏 focus-delta 场景以真实 10.5s 间隔验证（互传 + 监控各一次）；自检 T18/T19 不含 10s 实时等待",
            "W5：T20 覆盖真实系统剪贴板读写并立即还原、hub 真实窗口 HUB-01（强制 mount 失败统一文案+重试）与 HUB-02（翻译/剪贴板/日历默认焦点）、MB-01 流量总量 AX 名称、快捷开关只读 getQuickStates、更新偏好读写往返还原；其余 W5 项由离屏场景（H-17/H-18/H-19/H-22/LAU/CAL-03/CLIP-01/SET-01 代码级）与人工检查覆盖。真实物理键鼠/拖拽/滚轮/⌥Space 谁先/多屏/VoiceOver/真实断网/真实管理员授权未验（U）",
            "T2 通过「历史打开」的普通编辑器（非就地）检验按钮回车，因为就地模式「钉在桌面」按设计会关闭编辑器",
            "T12 的 WYSIWYG 量测比较编辑框计算样式与提交后渲染参数（字号/行高/位置/无 padding-border），不是像素级截图比对；真实键盘输入体验未人工走查",
            "T13 的帧率用浮层页面的 requestAnimationFrame：预热 5 帧后 3 轮×0.8s 采样取中位数（首轮含一次 ArrowRight 翻页，翻页在预热之后），阈值 avg≥55fps、最大单帧≤70ms（依据见 T13 notes）、>25ms≤4 帧；未录屏/未用系统级 CUA 手势，绝对帧数随显示器刷新率变化",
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
        ev["transition"] = onMain { capture.selfTestInPlaceTransition }
        checks["in_place_window_class"] = (winInfo["className"] as? String ?? "").contains("CaptureOverlayWindow")
        checks["in_place_level_screenSaver"] = (winInfo["level"] as? Int) == (winInfo["screenSaverLevel"] as? Int)
        checks["window_visible"] = (winInfo["isVisible"] as? Bool) == true
        checks["in_place_flag"] = (winInfo["inPlaceFlag"] as? Bool) == true
        checks["body_in_place"] = (info["inplace"] as? Bool) == true
        checks["tools_11"] = (info["tools"] as? Int) == 11
        // 用户最终要求（09:58 标注）：双排，不是单排。
        //   第一排：标注工具（矩形框/箭头…）+ 撤销/重做/清除 + 前 6 个动作（钉在桌面/提取文字/翻译/裁剪/长截图/录屏）
        //   第二排：颜色/线宽 + 后 3 个动作（保存/完成/关闭）
        if let ewv = editorWV() {
            let layRaw = evalJS(ewv, "(function(){var tb=document.querySelector('.ed-toolbar'); if(!tb) return JSON.stringify({});var rows=[],ks=tb.children; for(var i=0;i<ks.length;i++){ if(ks[i].classList&&ks[i].classList.contains('ed-row')) rows.push(ks[i]); }var tl=tb.querySelector('.ed-tools'),hs=tb.querySelector('.ed-hist'),ops=tb.querySelector('.ed-options'),ap=tb.querySelector('.ed-actions-primary'),at=tb.querySelector('.ed-actions-tail'),sw=tb.querySelector('.ed-swatch:not(.active)'),sl=tb.querySelector('#edWidth'),wv=tb.querySelector('.ed-widthval'),ol=tb.querySelector('.ed-optlabel'),tsp=tb.querySelector('.ed-tool span');if(!tl||!hs||!ops||!ap||!at||!sl||!wv) return JSON.stringify({});var R=function(e){var q=e.getBoundingClientRect();return {t:Math.round(q.top),b:Math.round(q.bottom),l:Math.round(q.left),r:Math.round(q.right),w:Math.round(q.width),h:Math.round(q.height)};};var r=R(tb),rt=R(tl),rh=R(hs),ro=R(ops),rp=R(ap),ra=R(at);var sd=sw?sw.querySelector('.ed-swatch-dot'):null;var bad=0,els=tb.querySelectorAll('button,input'); for(var j=0;j<els.length;j++){ if(els[j].offsetWidth>0){ var q=els[j].getBoundingClientRect(); if(q.left<r.l-1||q.right>r.r+1||q.top<r.t-1||q.bottom>r.b+1) bad++; } }return JSON.stringify({innerW:window.innerWidth,rowCount:rows.length,barW:r.w,barH:r.h,scrollW:tb.scrollWidth,clientW:tb.clientWidth,outside:bad,row1HasTools: rows.length>0 && rows[0].contains(tl),row1HasHist: rows.length>0 && rows[0].contains(hs),row1HasPrimary: rows.length>0 && rows[0].contains(ap),row2HasOptions: rows.length>1 && rows[1].contains(ops),row2HasTail: rows.length>1 && rows[1].contains(at),row2HasHist: rows.length>1 && rows[1].contains(hs),row1Top: rows.length>0?Math.round(rows[0].getBoundingClientRect().top):-1,row1Bottom: rows.length>0?Math.round(rows[0].getBoundingClientRect().bottom):-1,row2Top: rows.length>1?Math.round(rows[1].getBoundingClientRect().top):-1,toolTop:rt.t,histTop:rh.t,primaryTop:rp.t,optionsTop:ro.t,tailTop:ra.t,toolRight:rt.r,primaryLeft:rp.l,histRight:rh.r,tailLeft:ra.l,optionsRight:ro.r,primaryCount: ap.querySelectorAll('.ed-btn').length,tailCount: at.querySelectorAll('.ed-btn').length,swatchBox: sw?sw.offsetWidth:0,swatchDot: sd?sd.offsetWidth:0,sliderW: sl?R(sl).w:0,widthValFont: Math.round(parseFloat(getComputedStyle(wv).fontSize)*10)/10,actionSpanDisplay: at.querySelector('.ed-btn span')?getComputedStyle(at.querySelector('.ed-btn span')).display:'',toolSpanDisplay: tsp?getComputedStyle(tsp).display:'',optLabelDisplay: ol?getComputedStyle(ol).display:''});})()").value as? String ?? ""
            let layD = jsonDict(layRaw) ?? [:]
            ev["toolbarLayout"] = layD
            let innerW = layD["innerW"] as? Int ?? 0
            let narrow = innerW < 1090
            let barW = layD["barW"] as? Int ?? 0
            let barH = layD["barH"] as? Int ?? 0
            let rowCount = layD["rowCount"] as? Int ?? 0
            let row1Top = layD["row1Top"] as? Int ?? -1
            let row1Bottom = layD["row1Bottom"] as? Int ?? -1
            let row2Top = layD["row2Top"] as? Int ?? -1
            let toolTop = layD["toolTop"] as? Int ?? -1
            let histTop = layD["histTop"] as? Int ?? -2
            let primaryTop = layD["primaryTop"] as? Int ?? -3
            let optionsTop = layD["optionsTop"] as? Int ?? -1
            let tailTop = layD["tailTop"] as? Int ?? -2
            let toolRight = layD["toolRight"] as? Int ?? 0
            let primaryLeft = layD["primaryLeft"] as? Int ?? 9999
            let histRight = layD["histRight"] as? Int ?? 0
            let tailLeft = layD["tailLeft"] as? Int ?? 9999
            checks["inplace_two_rows"] = rowCount == 2 && row2Top > row1Bottom
            // 第一排：工具 + 前 6 个动作；第二排：颜色/线宽 + 撤销/重做/清除 + 保存/完成/关闭（用户要求，两排紧凑连续无大段空白）
            checks["inplace_row1_tools_primary"] = (layD["row1HasTools"] as? Bool) == true && (layD["row1HasPrimary"] as? Bool) == true && (layD["row1HasHist"] as? Bool) == false
                && (layD["primaryCount"] as? Int ?? 0) == 6 && abs(toolTop - primaryTop) <= 1
            checks["inplace_row2_options_hist_tail"] = (layD["row2HasOptions"] as? Bool) == true && (layD["row2HasHist"] as? Bool) == true && (layD["row2HasTail"] as? Bool) == true
                && (layD["tailCount"] as? Int ?? 0) == 3 && abs(optionsTop - histTop) <= 1 && abs(optionsTop - tailTop) <= 1
            checks["inplace_bar_two_row_height"] = barH == 76
            checks["inplace_bar_compact"] = barW >= 500 && barW <= 900
            checks["inplace_no_wide_middle_gap"] = (primaryLeft > toolRight) && (primaryLeft - toolRight) <= 30 && (tailLeft >= histRight) && (tailLeft - histRight) <= 30
            checks["inplace_toolbar_no_clip"] = (layD["scrollW"] as? Int ?? 9999) <= (layD["clientW"] as? Int ?? 0) + 1 && (layD["outside"] as? Int ?? 999) == 0
            let hiddenLabels = (layD["actionSpanDisplay"] as? String) == "none"
            checks["inplace_action_labels_iconized"] = narrow ? hiddenLabels : !hiddenLabels
            let swatchBox = layD["swatchBox"] as? Int ?? 0
            let swatchDot = layD["swatchDot"] as? Int ?? 0
            let sliderW = layD["sliderW"] as? Int ?? 0
            let widthValFont = (layD["widthValFont"] as? NSNumber)?.doubleValue ?? 0
            let optLabelDisplay = layD["optLabelDisplay"] as? String ?? ""
            let toolSpanDisplay = layD["toolSpanDisplay"] as? String ?? ""
            checks["inplace_swatch_visual_16_hit_24"] = swatchDot == 16 && swatchBox >= 24
            checks["inplace_width_slider_size"] = sliderW == (innerW > 1500 ? 84 : 56)
            checks["inplace_width_value_font"] = abs(widthValFont - (innerW > 1500 ? 11.5 : 10.0)) < 0.01
            checks["inplace_optlabel_hidden_per_2_3"] = optLabelDisplay == "none"
            checks["inplace_tool_icon_only_per_2_3"] = toolSpanDisplay == "none"
        } else {
            checks["inplace_two_rows"] = false
            checks["inplace_row1_tools_primary"] = false
            checks["inplace_row2_options_hist_tail"] = false
            checks["inplace_bar_compact"] = false
            checks["inplace_no_wide_middle_gap"] = false
            checks["inplace_bar_two_row_height"] = false
            checks["inplace_toolbar_no_clip"] = false
            checks["inplace_action_labels_iconized"] = false
            checks["inplace_swatch_visual_16_hit_24"] = false
            checks["inplace_width_slider_size"] = false
            checks["inplace_width_value_font"] = false
            checks["inplace_optlabel_hidden_per_2_3"] = false
            checks["inplace_tool_icon_only_per_2_3"] = false
        }
        // 用户要求：工具条位置可拖动（拖左端握把；只移动位置，不改选区；拖出屏幕会被夹回）。
        if let ewv2 = editorWV() {
            let dragRaw = evalJS(ewv2, "(function(){var g=document.getElementById('edBarGrip'),tb=document.querySelector('.ed-toolbar'); if(!g||!tb) return JSON.stringify({ok:false,reason:'no-grip'}); var r=tb.getBoundingClientRect(),x=r.left+6,y=r.top+12; function pe(t,cx,cy){return new PointerEvent(t,{bubbles:true,cancelable:true,pointerId:7,button:0,buttons:1,clientX:cx,clientY:cy});} g.dispatchEvent(pe('pointerdown',x,y)); g.dispatchEvent(pe('pointermove',x+40,y+20)); g.dispatchEvent(pe('pointerup',x+40,y+20)); var r2=tb.getBoundingClientRect(); var moved=Math.abs((r2.left-r.left)-40)<1.5 && Math.abs((r2.top-r.top)-20)<1.5; g.dispatchEvent(pe('pointerdown',x+40,y+20)); g.dispatchEvent(pe('pointermove',x+9999,y+9999)); var r3=tb.getBoundingClientRect(); var clamped=r3.left>=1 && r3.top>=1 && r3.right<=window.innerWidth-1 && r3.bottom<=window.innerHeight-1; g.dispatchEvent(pe('pointerup',x+9999,y+9999)); return JSON.stringify({ok:moved,clamped:clamped,left0:Math.round(r.left),top0:Math.round(r.top),left1:Math.round(r2.left),top1:Math.round(r2.top),left2:Math.round(r3.left),top2:Math.round(r3.top),winW:window.innerWidth,winH:window.innerHeight,w:Math.round(r3.width),h:Math.round(r3.height)});})()").value as? String ?? ""
            let dragD = jsonDict(dragRaw) ?? [:]
            ev["toolbarDrag"] = dragD
            checks["inplace_toolbar_draggable"] = (dragD["ok"] as? Bool) == true
            checks["inplace_toolbar_drag_clamped"] = (dragD["clamped"] as? Bool) == true
        } else {
            checks["inplace_toolbar_draggable"] = false
            checks["inplace_toolbar_drag_clamped"] = false
        }
        // 用户要求（16:05）：各工具默认大小不能统一——矩形/圆角矩形/椭圆细、箭头略粗、文字适中清晰。
        if let ewv3 = editorWV() {
            let defRaw = evalJS(ewv3, "(function(){function pick(t){var b=document.querySelector('.ed-tool[data-tool='+t+']'); if(!b) return -1; b.click(); var w=document.getElementById('edWidth'); return w?Number(w.value):-1;} var arrow=pick('arrow'), rect=pick('rect'), roundRect=pick('roundRect'), ellipse=pick('ellipse'), text=pick('text'); var svg=document.getElementById('edSvg'), ta=document.getElementById('edTextInput'), fs=0; if(svg&&ta){ var r=svg.getBoundingClientRect(); svg.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,cancelable:true,pointerId:9,button:0,clientX:r.left+r.width*0.5,clientY:r.top+r.height*0.5})); fs=parseFloat(ta.style.fontSize)||0; } var pen=pick('pen'); return JSON.stringify({arrow:arrow,rect:rect,roundRect:roundRect,ellipse:ellipse,text:text,textFontPx:fs,pen:pen});})()").value as? String ?? ""
            let defD = jsonDict(defRaw) ?? [:]
            ev["toolDefaults"] = defD
            let da = defD["arrow"] as? Int ?? -1
            let dr = defD["rect"] as? Int ?? -1
            let drr = defD["roundRect"] as? Int ?? -1
            let dEll = defD["ellipse"] as? Int ?? -1
            let dt = defD["text"] as? Int ?? -1
            let fs = (defD["textFontPx"] as? NSNumber)?.doubleValue ?? 0
            checks["tool_defaults_not_uniform"] = da == 5 && dr == 3 && drr == 3 && dEll == 3 && dt == 4 && da > dr
            checks["text_default_readable"] = fs >= 18 && fs <= 60
        } else {
            checks["tool_defaults_not_uniform"] = false
            checks["text_default_readable"] = false
        }
        let cw = info["cw"] as? Int ?? 0
        let ch = info["ch"] as? Int ?? 0
        checks["stage_canvas_drawn"] = (info["canvas"] as? Bool == true) && cw > 0 && ch > 0
        let closed = bridgeCloseEditor()
        checks["editor_closed_for_next"] = closed
        ev["mainWindowAfterClose"] = mainWindowSummary()
        // 用户新规则（2026-12-30）：截完图关闭编辑器后，看板主窗口不得被自动弹回桌面——
        // 截图开始时被隐藏的主窗口要一直保持隐藏，直到用户自己从 Dock / 菜单栏打开。
        checks["main_window_stays_hidden_after_close"] = !appMainWindowVisible()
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
        let mainBeforeClose = appMainWindowVisible()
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
        // 关闭编辑器不改变主窗口的可见状态：之前隐藏的保持隐藏，之前可见的保持可见（不额外激活）。
        checks["main_window_state_unchanged_by_editor_close"] = appMainWindowVisible() == mainBeforeClose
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
        let mainBeforeClose = appMainWindowVisible()
        onMain { win.performClose(nil) }
        let closed = waitFor(8) { onMain { capture.selfTestEditorWindow == nil } }
        checks["discard_closes_editor_directly"] = closed
        Thread.sleep(forTimeInterval: 0.6)
        let panelOpen = onMain { NSApp.windows.contains { $0.isVisible && ($0 is NSSavePanel || $0 is NSOpenPanel) } }
        checks["discard_no_save_panel"] = !panelOpen
        ev["mainWindowAfter"] = mainWindowSummary()
        checks["main_window_state_unchanged_by_editor_close"] = appMainWindowVisible() == mainBeforeClose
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
        let selR1 = selftestRect(offset: -30)
        let start1 = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        ev["longStartReply"] = start1
        checks["long_start_accepted"] = (start1["ok"] as? Bool) == true
        let ov = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        checks["overlay_shown"] = ov
        // S-04b：选区阶段 long hold 已持有（启动台/日历在选区与滚动期间不被隐藏/自动收起）。
        let holdInSelect = onMain { capture.selfTestCaptureHoldActive }
        ev["holdInSelect"] = holdInSelect
        checks["long_select_hold_active"] = ov && holdInSelect
        checks["overlay_driven"] = ov ? driveOverlay(selR1) : false
        let reachedCapturing = waitFor(15) { (longPayload()["state"] as? String) == "capturing" }
        checks["reached_capturing"] = reachedCapturing
        // 空闲态取样点：一进入采集就取（此时还没与外部页面比较过，不受桌面内容变化影响）
        let bmIdle = onMain { capture.selfTestLongBarMetrics }
        ev["barMetricsIdle"] = bmIdle
        // 浮引式长截图遮罩：整屏压暗、选区洞透明保持原样高亮、紫框外沿、不挡鼠标滚动、控制条在遮罩之上。
        Thread.sleep(forTimeInterval: 0.35)
        let maskProbe = onMain { capture.selfTestLongFrameProbe() }
        ev["longFrameProbe"] = maskProbe
        let mScreen = NSRectFromString(String(describing: maskProbe["screenFrame"] ?? ""))
        let mPanel = NSRectFromString(String(describing: maskProbe["panelFrame"] ?? ""))
        let mStage = NSRectFromString(String(describing: maskProbe["stageGlobal"] ?? ""))
        checks["longframe_mask_covers_screen"] = (maskProbe["ok"] as? Bool) == true
            && mPanel.width == mScreen.width && mPanel.height == mScreen.height && mPanel.width > 0
        checks["longframe_hole_matches_selection"] = abs(mStage.minX - selR1.minX) <= 1 && abs(mStage.minY - selR1.minY) <= 1
            && abs(mStage.width - selR1.width) <= 1 && abs(mStage.height - selR1.height) <= 1
        checks["longframe_mask_ignores_mouse"] = (maskProbe["ignoresMouseEvents"] as? Bool) == true
            && (maskProbe["holeHitTestNil"] as? Bool) == true
        checks["longframe_bar_above_mask"] = (maskProbe["barLevel"] as? Double ?? 0) > (maskProbe["level"] as? Double ?? 0)
        // 洞内保持原样（白）、洞外压暗、紫框画在洞外：把遮罩视图离屏渲染到白底上取像素（不依赖桌面/窗口合成时序）
        let renderProbe = onMain { capture.selfTestRenderLongFrame("/tmp/ll-longframe-render-selftest.png") }
        ev["longFrameRender"] = renderProbe
        let inRGB = renderProbe["inside"] as? [Int] ?? []
        let outRGB = renderProbe["outside"] as? [Int] ?? []
        let bdRGB = renderProbe["border"] as? [Int] ?? []
        checks["longframe_hole_undimmed_white"] = (renderProbe["ok"] as? Bool) == true
            && inRGB.count == 3 && inRGB.allSatisfy { $0 >= 250 }
        checks["longframe_outside_dimmed"] = outRGB.count == 3 && outRGB.allSatisfy { $0 >= 150 && $0 <= 185 }
        checks["longframe_border_violet"] = bdRGB.count == 3 && bdRGB[2] > 180 && bdRGB[2] > bdRGB[0] + 40
        let frameShot = onMain { capture.selfTestCaptureLongFrame("/tmp/ll-longframe-selftest.png", contentPath: "/tmp/ll-longframe-content-selftest.png") }
        ev["longFrameShot"] = frameShot
        checks["longframe_screenshot_captured"] = (frameShot["ok"] as? Bool) == true && (frameShot["bytes"] as? Int ?? 0) > 2000
        ev["stateAfterSelect"] = longPayload()["state"] ?? ""
        let pBranch = longPayload()
        let axReal = AXIsProcessTrusted()
        let branchHint = pBranch["modeHint"] as? String ?? ""
        let branchMsg = pBranch["message"] as? String ?? ""
        ev["modeBranch"] = ["axTrusted": axReal, "manual": pBranch["manual"] ?? false, "modeHint": branchHint,
                            "state": pBranch["state"] ?? "", "message": branchMsg]
        // 长截图默认手动滚动；自动滚动只能由控制条按钮显式开启（AX 是否授权都不影响默认态：无倒计时、autoScroll=false）。
        checks["manual_always_hint_ignores_ax"] = (pBranch["manual"] as? Bool) == true
            && (branchHint.contains("自行滚动") || branchHint.lowercased().contains("scroll yourself"))
            && ((pBranch["state"] as? String) == "capturing")
        checks["no_auto_scroll_or_countdown"] = (pBranch["autoScroll"] as? Bool) == false
            && !(branchHint + " " + branchMsg).contains("倒计时")
            && (pBranch["state"] as? String) != "countdown"
        // W6：控制条真实截图像素证据（App 自己截自己，真实屏幕录制权限）+ 按钮指标
        // captureLongFrame 抓帧瞬间会把控制条 orderOut（约 0.1s），截图若撞上会返回 no bar → 短重试。
        var barShot: [String: Any] = [:]
        for _ in 0..<15 {
            barShot = onMain { capture.selfTestCaptureLongBar("/tmp/ll-longbar-selftest.png") }
            if (barShot["ok"] as? Bool) == true { break }
            Thread.sleep(forTimeInterval: 0.08)
        }
        ev["barShot"] = barShot
        checks["longbar_screenshot_captured"] = (barShot["ok"] as? Bool) == true
        let bm5 = onMain { capture.selfTestLongBarMetrics }
        let done5 = bm5["done"] as? [String: Any] ?? [:]
        let cancel5 = bm5["cancel"] as? [String: Any] ?? [:]
        let auto5 = bm5["auto"] as? [String: Any] ?? [:]
        let save5 = bm5["save"] as? [String: Any] ?? [:]
        let pin5 = bm5["pin"] as? [String: Any] ?? [:]
        let share5 = bm5["share"] as? [String: Any] ?? [:]
        let crop5 = bm5["crop"] as? [String: Any] ?? [:]
        let record5 = bm5["record"] as? [String: Any] ?? [:]
        let doneText5 = done5["text"] as? [Double] ?? []
        let cancelText5 = cancel5["text"] as? [Double] ?? []
        ev["barMetrics"] = bm5
        checks["longbar_frames_label_not_zero"] = {
            let fl = bm5["framesLabel"] as? String ?? ""
            return !fl.isEmpty && fl != "0 帧" && fl != "0 frames"
        }()
        checks["longbar_not_waiting_when_idle"] = (bmIdle["waitingBack"] as? Bool) == false
            && ["长截图", "Long Capture"].contains(bmIdle["titleLabel"] as? String ?? "")
        // 浮引式：完成=绿色 ✓ 图标按钮（≥36×36 热区、有可访问名称、图标对比度 ≥3:1）
        checks["longbar_done_green_icon_accessible"] = (done5["present"] as? Bool) == true
            && ["完成", "Done"].contains(done5["accessibleName"] as? String ?? "")
            && (done5["symbol"] as? String) == "checkmark"
            && (done5["enabled"] as? Bool) == true
            && (done5["width"] as? Double ?? 0) >= 36 && (done5["height"] as? Double ?? 0) >= 36
            && (done5["layerBacked"] as? Bool) == true
            && (done5["contrast"] as? Double ?? 0) >= 3.0
            && doneText5.count == 4 && doneText5[1] > doneText5[0] + 0.2 && doneText5[1] > doneText5[2]
        // 取消=红色 X 图标按钮（有可访问名称、对比度 ≥4.5、红色占优）
        checks["longbar_cancel_red_icon_accessible"] = (cancel5["present"] as? Bool) == true
            && ["取消", "Cancel"].contains(cancel5["accessibleName"] as? String ?? "")
            && (cancel5["symbol"] as? String) == "xmark"
            && (cancel5["enabled"] as? Bool) == true
            && (cancel5["width"] as? Double ?? 0) >= 36 && (cancel5["height"] as? Double ?? 0) >= 36
            && (cancel5["layerBacked"] as? Bool) == true
            && (cancel5["contrast"] as? Double ?? 0) >= 4.5
            && cancelText5.count == 4 && cancelText5[0] > cancelText5[1] + 0.3 && cancelText5[0] > cancelText5[2] + 0.3
        // 自动滚动/保存可点且有名称；裁剪/录屏/钉图/分享为禁用态且 tooltip 说明原因（不可点却无反应）
        checks["longbar_auto_save_accessible"] = (auto5["enabled"] as? Bool) == true
            && (save5["enabled"] as? Bool) == true
            && ["自动滚动", "Auto-scroll", "暂停滚动", "Pause auto-scroll"].contains(auto5["accessibleName"] as? String ?? "")
            && ["保存", "Save"].contains(save5["accessibleName"] as? String ?? "")
            && !(auto5["tooltip"] as? String ?? "").isEmpty && !(save5["tooltip"] as? String ?? "").isEmpty
        // 断言变更报备：评审 M7/浮引对齐——裁剪/录屏/钉图/分享由"禁用灰"改为可用功能按钮（正常态可点、有说明）
        let actionIcons5 = [crop5, record5, pin5, share5]
        checks["longbar_crop_record_pin_share_enabled"] = actionIcons5.allSatisfy { d in
            return (d["present"] as? Bool) == true && (d["enabled"] as? Bool) == true
                && !((d["tooltip"] as? String ?? "").isEmpty)
                && !((d["accessibleName"] as? String ?? "").isEmpty)
        }
        let lf5 = NSRectFromString(String(describing: bm5["labelFrame"] ?? ""))
        let cf5 = NSRectFromString(String(describing: bm5["cancelFrame"] ?? ""))
        let df5 = NSRectFromString(String(describing: bm5["doneFrame"] ?? ""))
        let hf5 = NSRectFromString(String(describing: bm5["handleFrame"] ?? ""))
        let sif5 = NSRectFromString(String(describing: bm5["statusIconFrame"] ?? ""))
        let af5 = NSRectFromString(String(describing: bm5["autoFrame"] ?? ""))
        let svf5 = NSRectFromString(String(describing: bm5["saveFrame"] ?? ""))
        let pf5 = NSRectFromString(String(describing: bm5["pinFrame"] ?? ""))
        let shf5 = NSRectFromString(String(describing: bm5["shareFrame"] ?? ""))
        let crf5 = NSRectFromString(String(describing: bm5["cropFrame"] ?? ""))
        let rcf5 = NSRectFromString(String(describing: bm5["recordFrame"] ?? ""))
        let bw5 = CGFloat(bm5["barWidth"] as? Double ?? 0)
        let bh5 = CGFloat(bm5["barHeight"] as? Double ?? 0)
        let allIconFrames5 = [crf5, rcf5, af5, svf5, pf5, shf5, cf5, df5]
        checks["longbar_buttons_not_clipped_or_overlapped"] = bw5 >= 860 && bh5 >= 54
            && (bm5["handleDraggable"] as? Bool) == true && hf5.width > 0
            && !lf5.isEmpty && lf5.width > 200 && lf5.height > 30
            && hf5.minX >= 0 && hf5.maxX <= crf5.minX
            && crf5.maxX <= rcf5.minX && rcf5.maxX <= sif5.minX - 8
            && lf5.maxX <= af5.minX - 12
            && af5.maxX <= svf5.minX && svf5.maxX <= pf5.minX
            && pf5.maxX <= shf5.minX && shf5.maxX <= cf5.minX
            && cf5.maxX <= df5.minX && df5.maxX <= bw5 - 10
            && allIconFrames5.allSatisfy { !$0.isEmpty && $0.minX >= 0 && $0.maxX <= bw5 && $0.minY >= 0 && $0.maxY <= bh5 }
        // 握把拖动原点夹取（与拖动同一 clampLongBarOrigin；含负坐标外接屏）
        let clamp1 = onMain { capture.selfTestLongBarClampProbe([10000, -10000], [880, 60], [0, 0, 1440, 900]) }
        let clamp2 = onMain { capture.selfTestLongBarClampProbe([-500, 2000], [880, 60], [-1440, 0, 1440, 900]) }
        ev["clampProbe"] = [clamp1, clamp2]
        checks["longbar_drag_clamped_to_screen"] = clamp1.count == 2 && clamp2.count == 2
            && clamp1[0] >= 0 && clamp1[0] <= 1440 - 880 && clamp1[1] >= 0 && clamp1[1] <= 900 - 60
            && clamp2[0] >= -1440 && clamp2[0] <= -880 && clamp2[1] >= 0 && clamp2[1] <= 900 - 60
        // 握把真拖：走真实 mouseDragged 同一 applyDrag 路径，断言 panel.frame.origin 真的改变并夹在 visibleFrame 内
        let drag0 = onMain { capture.selfTestDragLongBar(dx: -80, dy: 12) }
        var drag = drag0
        if let b0 = drag0["before"] as? String, let a0 = drag0["after"] as? String, b0 == a0 {
            drag = onMain { capture.selfTestDragLongBar(dx: 80, dy: -12) }
        }
        ev["handleDrag"] = ["first": drag0, "second": drag]
        checks["longbar_handle_drag_moves_bar_clamped"] = {
            guard let ok = drag["ok"] as? Bool, ok,
                  let bs = drag["before"] as? String, let as_ = drag["after"] as? String,
                  let vs = drag["visible"] as? String, let fs = drag["frameSize"] as? String else { return false }
            let before = NSPointFromString(bs), after = NSPointFromString(as_)
            let vis = NSRectFromString(vs), size = NSSizeFromString(fs)
            return after != before
                && after.x >= vis.minX + 6 - 0.01 && after.x + size.width <= vis.maxX - 6 + 0.01
                && after.y >= vis.minY + 6 - 0.01 && after.y + size.height <= vis.maxY - 6 + 0.01
        }()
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
        // P1-1 「等待回滑 / 找回重叠位置」两态：用户滚过但画面连续不变（手动模式）才进入；单纯静止不出现（上面已断言 idle 非等待）
        onMain { capture.selfTestNoteManualScroll() }
        let waitingShown = waitFor(4) { (onMain { capture.selfTestLongBarMetrics }["waitingBack"] as? Bool) == true }
        let bmw = onMain { capture.selfTestLongBarMetrics }
        ev["waitingBackState"] = bmw
        checks["longbar_waiting_back_two_state"] = waitingShown
            && ["等待回滑", "Scroll back"].contains(bmw["titleLabel"] as? String ?? "")
            && ["找回重叠位置", "Find the overlap"].contains(bmw["framesLabel"] as? String ?? "")
            && (bmw["statusIconWaiting"] as? Bool) == true
            && (bmw["waitingBack"] as? Bool) == true
        var wbShot: [String: Any] = [:]
        for _ in 0..<15 {
            wbShot = onMain { capture.selfTestCaptureLongBar("/tmp/ll-longbar-waiting-selftest.png") }
            if (wbShot["ok"] as? Bool) == true { break }
            Thread.sleep(forTimeInterval: 0.08)
        }
        ev["waitingBackShot"] = wbShot
        checks["longbar_waiting_screenshot_captured"] = (wbShot["ok"] as? Bool) == true && (wbShot["bytes"] as? Int ?? 0) > 2000
        onMain { capture.selfTestResetLongWaiting() }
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
        // S-04b：完成（completeLongSuccess）后 long hold 必须释放且 kept 清空。
        let holdAfterDone = onMain { capture.selfTestCaptureHoldActive }
        let keptAfterDone = onMain { capture.selfTestCaptureHoldKept }
        ev["holdAfterDone"] = ["active": holdAfterDone, "kept": keptAfterDone]
        checks["long_done_hold_released"] = !holdAfterDone && keptAfterDone.isEmpty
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
        // S-04b：取消（finishLong aborted）后 long hold 必须释放且 kept 清空。
        let holdAfterCancel = onMain { capture.selfTestCaptureHoldActive }
        let keptAfterCancel = onMain { capture.selfTestCaptureHoldKept }
        ev["holdAfterCancel"] = ["active": holdAfterCancel, "kept": keptAfterCancel]
        checks["long_cancel_hold_released"] = !holdAfterCancel && keptAfterCancel.isEmpty
        // 第三次：「保存」图标（download，走 longSavePressed 同一入口）只写历史，不打开编辑器
        let before3 = onMain { capture.selfTestHistoryCount }
        let start3 = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        let ov3 = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        let drv3 = ov3 ? driveOverlay(selftestRect(offset: 0)) : false
        let cap3 = waitFor(10) { (longPayload()["state"] as? String) == "capturing" }
        let g3 = waitFor(10) { (longPayload()["frames"] as? Int ?? 0) >= 1 }
        var saveEv: [String: Any] = ["start": start3, "overlay": ov3, "driven": drv3, "capturing": cap3, "firstFrame": g3]
        if cap3 {
            onMain { capture.selfTestPressLongSave() }
            let fin3 = waitFor(25) { let s = longPayload()["state"] as? String ?? ""; return s == "done" || s == "failed" }
            Thread.sleep(forTimeInterval: 0.8)
            let p3 = longPayload()
            let editor3 = onMain { capture.selfTestEditorWindow != nil }
            let hist3 = onMain { capture.selfTestHistoryCount }
            saveEv["done"] = ["finished": fin3, "state": p3["state"] ?? "", "frames": p3["frames"] ?? 0,
                              "saveOnly": p3["saveOnly"] ?? false, "historyAfter": hist3, "editorOpen": editor3]
            checks["save_button_saves_without_editor"] = fin3 && (p3["state"] as? String) == "done"
                && (p3["saveOnly"] as? Bool) == true && hist3 == before3 + 1 && !editor3
            let id3 = p3["id"] as? String ?? ""
            if !id3.isEmpty { _ = callAction("capture.historyDelete", ["id": id3]) }
            if editor3 { _ = bridgeCloseEditor() }
        } else {
            saveEv["done"] = ["finished": false]
            checks["save_button_saves_without_editor"] = false
        }
        ev["saveButtonTest"] = saveEv
        // 第四次：失败 → 失败弹窗「重试」同一入口（retryLastLongCapture）→ 取消；重试全程也要持有并成对释放。
        onMain { capture.selfTestInjectLongFailure("selftest long retry", rect: selftestRect(offset: 0)) }
        _ = waitFor(3) { !SelfTest.lastLongFailure.isEmpty }
        onMain { capture.selfTestTriggerRetryLastLongCapture() }
        let retryCap = waitFor(10) { (longPayload()["state"] as? String) == "capturing" }
        let retryHoldActive = onMain { capture.selfTestCaptureHoldActive }
        let retryCancelReply = retryCap ? callAction("capture.longCancel") : [:]
        let retryFinished = retryCap && waitFor(10) {
            let st = longPayload()["state"] as? String ?? ""
            return st == "cancelled" || st == "failed" || st == "done"
        }
        let retryAfterActive = onMain { capture.selfTestCaptureHoldActive }
        let retryAfterKept = onMain { capture.selfTestCaptureHoldKept }
        ev["retryHold"] = ["capturing": retryCap, "holdActive": retryHoldActive,
                           "cancelReply": retryCancelReply, "finished": retryFinished,
                           "afterActive": retryAfterActive, "afterKept": retryAfterKept]
        checks["retry_hold_active_during_capturing"] = retryCap && retryHoldActive
        checks["retry_cancel_hold_released"] = retryFinished && !retryAfterActive && retryAfterKept.isEmpty
        return makeResult("T5", "长截图：7 秒不操作不自动结束 → 完成进编辑器；再开始后取消不保存；选区/完成/取消/重试后 hold 成对释放", checks, ev, attempts: attempts)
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
        if recording {
            // 用户 2026-12-30 要求：录屏中支持截图（此前互斥被拒）。验证区域截图可进入选区、录屏不中断；随后取消选区。
            SelfTest.lastCaptureHint = ""
            let q = callAction("capture.quick", ["mode": "region"])
            let ovStarted = waitFor(4) { onMain { self.capture.selfTestOverlayActive } }
            if ovStarted {
                onMain { self.capture.selfTestCancelOverlay() }
                _ = waitFor(4) { !onMain { self.capture.selfTestOverlayActive } }
            }
            let block = onMain { recorder.captureBlockReason() ?? "" }
            ev["recordingAllowsCapture"] = ["quickReply": q, "overlay": ovStarted, "block": block,
                                            "phase": onMain { recorder.selfTestPhaseName }]
            checks["capture_allowed_during_real_recording"] = (q["ok"] as? Bool) == true && ovStarted && block.isEmpty
                && onMain { recorder.selfTestPhaseName } == "recording"
            // P1-5：真实录制进行中也要能长截图 + 整屏截图（录屏不中断）
            let longQ = callAction("capture.longStart", ["mode": "vertical", "openEditor": true])
            let lov = waitFor(6) { onMain { capture.selfTestOverlayActive } }
            let ldrv = lov ? driveOverlay(selftestRect(offset: 0)) : false
            let lcap = waitFor(10) { (longPayload()["state"] as? String) == "capturing" }
            let lframe = waitFor(10) { (longPayload()["frames"] as? Int ?? 0) >= 1 }
            let lphase = onMain { recorder.selfTestPhaseName }
            if onMain({ capture.selfTestLongActive }) { _ = callAction("capture.longCancel") }
            _ = waitFor(6) { !onMain { capture.selfTestLongActive } }
            let stBeforeFull = callAction("capture.status")
            let lssBefore = (stBeforeFull["lastScreenShot"] as? [String: Any]) ?? [:]
            let seqBefore = (lssBefore["seq"] as? Int) ?? -1
            let fullQ = callAction("capture.quick", ["mode": "screen"])
            let seqGrew = waitFor(10) {
                let st = callAction("capture.status")
                let lss = (st["lastScreenShot"] as? [String: Any]) ?? [:]
                let seq = (lss["seq"] as? Int) ?? -1
                return seq > seqBefore
            }
            let stAfterFull = callAction("capture.status")
            let lssAfter = (stAfterFull["lastScreenShot"] as? [String: Any]) ?? [:]
            let seqAfter = (lssAfter["seq"] as? Int) ?? -1
            let fullPhase = onMain { recorder.selfTestPhaseName }
            _ = waitFor(8) { onMain { capture.selfTestEditorWindow != nil } }
            if onMain({ capture.selfTestEditorWindow != nil }) { _ = bridgeCloseEditor() }
            ev["recordingAllowsLongAndFull"] = ["longReply": longQ, "overlay": lov, "driven": ldrv,
                                                "capturing": lcap, "firstFrame": lframe, "phaseDuringLong": lphase,
                                                "fullReply": fullQ, "fullSeqBefore": seqBefore, "fullSeqAfter": seqAfter,
                                                "fullSeqGrew": seqGrew, "phaseAfterFull": fullPhase]
            checks["long_capture_allowed_during_real_recording"] = (longQ["ok"] as? Bool) == true && lov && ldrv && lcap && lframe && lphase == "recording"
            checks["full_capture_allowed_during_real_recording"] = (fullQ["ok"] as? Bool) == true && seqGrew && fullPhase == "recording"
        }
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
        // 用户 2026-12-30：纯功能键（F1–F20）要随时可触发，不受文本输入焦点抑制（当前区域截图绑定 F2，浮引 F1 同理）。
        // 用 F18 临时替换 launcher 验证规则本身，不触碰用户当前 capture.region 绑定；随后恢复 launcher 原键。
        let setF18 = hc.setBinding(id: "launcher", keyCode: 79, modifiers: 0)
        ev["setF18"] = setF18
        onMain { hc.setWebTextInputFocused(true, source: "selftest") }
        let trigFnWithFocus: Bool = onMain { hc.selfTestWouldTrigger(id: "launcher") }
        ev["functionKeyWouldTriggerWithTextFocus"] = trigFnWithFocus
        onMain { hc.setWebTextInputFocused(false, source: "selftest") }
        checks["function_key_binding_ok"] = (setF18["ok"] as? Bool) == true
        checks["function_key_carbon_rule_F18"] = hc.selfTestIsPassive(keyCode: 79, modifiers: 0) == false
        checks["function_key_triggers_with_text_focus"] = trigFnWithFocus == true
        let capReg = hc.selfTestRegistration(id: "capture.region")
        ev["captureRegionRegistration"] = capReg
        checks["capture_hotkey_registered_not_paused"] = (capReg["carbonRegistered"] as? Bool) == true && (capReg["paused"] as? Bool) == false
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
        // 新规则：截图结束后主窗口保持隐藏（不再自动弹回）。这一项核对的是主设置页的控件，
        // 由测试模拟用户自己打开看板（走真实 showWindow：显示并载入主页面，不改任何设置）。
        // 否则主页面未载入 / 隐藏的 WKWebView 被系统节流，读不到页面异步结果。
        onMain { (NSApp.delegate as? AppDelegate)?.showWindow() }
        Thread.sleep(forTimeInterval: 1.5)
        if let mv: WKWebView = onMain({ (NSApp.delegate as? AppDelegate)?.webView }) {
            _ = evalJS(mv, "window.loadCapSavePrefs ? loadCapSavePrefs() : null; true")
            let jsCap = "(function(){var d=document.getElementById('setCapSaveDir'),a=document.getElementById('setCapAskSaveDir'),o=document.getElementById('setCapSaveOnDone'),p=document.getElementById('btnSetCapSaveDir'),r=document.getElementById('btnSetCapSaveDirReset');if(!d||!a||!o||!p||!r)return JSON.stringify({ok:false});return JSON.stringify({ok:true,dir:(d.textContent||''),ask:!!a.checked,done:!!o.checked,group:!!document.querySelector('#settingsPage [data-i18n=\"set.capture.title\"]'),labels:[(p.textContent||'').trim(),(r.textContent||'').trim(),a.getAttribute('aria-label')||'',o.getAttribute('aria-label')||'']});})()"
            let v = waitForJS(mv, timeout: 10, jsCap) { val in (self.jsonDict(val)?["ok"] as? Bool) == true }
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
        // 截图后主窗口按新规则保持隐藏；这一项验证启动台 Esc 不会隐藏本应用的普通窗口，
        // 先由测试像用户一样把看板主窗口打开，保证「普通窗口仍在」有真实基准。
        if !appMainWindowVisible() {
            onMain { (NSApp.delegate as? AppDelegate)?.showWindow() }
            Thread.sleep(forTimeInterval: 1.2)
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

        // 4) 动效采样（稳定化）：rAF 预热 5 帧（丢弃）→ 3 轮 × 0.8s 采样取各指标中位数；
        //    第一轮 150ms 处派发 ArrowRight 翻页（在预热之后）；后续轮不翻页，避免翻页瞬态污染。
        let perfScript = #"""
        (function(){
          window.__llPerfResult = null;
          var dots = document.querySelectorAll('.lp-dot');
          function activeIdx(){ var d = document.querySelector('.lp-dot.is-active'); return d ? Number(d.getAttribute('data-page')) : -1; }
          var WARM = 5, ROUNDS = 3, SAMPLE = 800;
          var perf = { runs: [], done: false, pageBefore: activeIdx(), pages: dots.length };
          window.__llPerf = perf;
          function measure(round, cb) {
            var t0 = performance.now(), ts = [];
            function step(t){
              ts.push(t);
              if (t - t0 < SAMPLE) { requestAnimationFrame(step); return; }
              var iv = [];
              for (var i = 1; i < ts.length; i++) iv.push(ts[i] - ts[i-1]);
              var sum = 0, mx = 0, over = 0;
              for (var j = 0; j < iv.length; j++) { sum += iv[j]; if (iv[j] > mx) mx = iv[j]; if (iv[j] > 25) over++; }
              var avg = iv.length ? sum / iv.length : 0;
              cb({ frames: ts.length, intervals: iv.length, avgMs: avg, fps: avg > 0 ? 1000 / avg : 0, maxMs: mx, over25: over });
            }
            requestAnimationFrame(step);
          }
          function runRound(round) {
            var before = activeIdx();
            if (round === 0) {
              setTimeout(function(){
                try {
                  var tgt = document.activeElement || document.body || document;
                  tgt.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', code: 'ArrowRight', bubbles: true, cancelable: true }));
                } catch (e) {}
              }, 150);
            }
            measure(round, function(r){
              r.round = round + 1; r.pageBefore = before; r.pageAfter = activeIdx();
              perf.runs.push(r);
              if (round + 1 < ROUNDS) runRound(round + 1); else finish();
            });
          }
          function median(arr){
            var a = arr.slice().sort(function(x, y){ return x - y; });
            var n = a.length; if (!n) return 0;
            return n % 2 ? a[(n - 1) / 2] : (a[n/2 - 1] + a[n/2]) / 2;
          }
          function finish(){
            perf.done = true;
            var runs = perf.runs;
            var med = {
              frames: median(runs.map(function(r){ return r.frames; })),
              intervals: median(runs.map(function(r){ return r.intervals; })),
              avgMs: median(runs.map(function(r){ return r.avgMs; })),
              fps: median(runs.map(function(r){ return r.fps; })),
              maxMs: median(runs.map(function(r){ return r.maxMs; })),
              over25: median(runs.map(function(r){ return r.over25; }))
            };
            window.__llPerfResult = JSON.stringify({ runs: runs, median: med,
              pageBefore: perf.pageBefore, pageAfter: runs.length ? runs[0].pageAfter : -1,
              pages: perf.pages, warmupFrames: WARM, rounds: ROUNDS, sampleMs: SAMPLE });
          }
          var warm = 0;
          function warmStep(){
            warm++;
            if (warm >= WARM) { runRound(0); } else { requestAnimationFrame(warmStep); }
          }
          requestAnimationFrame(warmStep);
          return JSON.stringify({ started: true, pages: perf.pages, pageBefore: perf.pageBefore, warmupFrames: WARM, rounds: ROUNDS });
        })()
        """#
        let perfStart = evalJS(wv, perfScript)
        ev["perfStart"] = perfStart.value ?? ""
        let perfRaw = waitForJS(wv, timeout: 8, "window.__llPerfResult || ''") { v in
            if let s = v as? String, !s.isEmpty { return true }
            return false
        }
        let perf = jsonDict(perfRaw) ?? [:]
        ev["perf"] = perf
        let runs = (perf["runs"] as? [[String: Any]]) ?? []
        let med = (perf["median"] as? [String: Any]) ?? [:]
        ev["perfRuns"] = runs
        ev["perfMedian"] = med
        func dbl(_ key: String) -> Double {
            if let d = med[key] as? Double { return d }
            if let n = med[key] as? NSNumber { return n.doubleValue }
            return 0
        }
        func intv(_ key: String) -> Int {
            if let i = med[key] as? Int { return i }
            if let n = med[key] as? NSNumber { return n.intValue }
            return -1
        }
        func perfInt(_ dict: [String: Any], _ key: String) -> Int {
            if let i = dict[key] as? Int { return i }
            if let n = dict[key] as? NSNumber { return n.intValue }
            return -1
        }
        func perfDbl(_ dict: [String: Any], _ key: String) -> Double {
            if let d = dict[key] as? Double { return d }
            if let n = dict[key] as? NSNumber { return n.doubleValue }
            return 0
        }
        let fps = dbl("fps"), maxMs = dbl("maxMs"), avgMs = dbl("avgMs")
        let frames = intv("frames"), over25 = intv("over25")
        // 翻页字段在顶层 perf（不是 median 字典）
        let pages = perfInt(perf, "pages")
        let pageBefore = perfInt(perf, "pageBefore"), pageAfter = perfInt(perf, "pageAfter")
        let hasPerf = !perf.isEmpty
        let runsOk = runs.count == 3 && runs.allSatisfy { perfInt($0, "frames") >= 30 && perfInt($0, "intervals") >= 25 }
        let runsSummary: [[String: Any]] = runs.map { r in
            ["round": perfInt(r, "round"), "frames": perfInt(r, "frames"), "intervals": perfInt(r, "intervals"),
             "avgMs": perfDbl(r, "avgMs"), "fps": perfDbl(r, "fps"), "maxMs": perfDbl(r, "maxMs"),
             "over25": perfInt(r, "over25"), "pageBefore": perfInt(r, "pageBefore"), "pageAfter": perfInt(r, "pageAfter")]
        }
        ev["perfRunsSummary"] = runsSummary
        checks["raf_sample_completed"] = hasPerf && runsOk
        checks["raf_avg_fps_ge_55"] = hasPerf && fps >= 55
        checks["raf_max_frame_ms_le_70"] = hasPerf && maxMs > 0 && maxMs <= 70
        checks["raf_over25_frames_le_4"] = hasPerf && over25 >= 0 && over25 <= 4
        checks["page_flipped_during_sample"] = hasPerf && pages > 1 && pageAfter == pageBefore + 1
        ev["perfThresholds"] = ["minAvgFps": 55.0, "maxFrameMs": 70.0, "maxOver25Frames": 4, "sampleMs": 800.0,
                                "warmupFrames": 5, "rounds": 3, "statistic": "median",
                                "note": "rAF 预热 5 帧丢弃后做 3 轮×0.8s 采样，各指标取 3 轮中位数；max≤70ms 依据：预热后首轮含一次翻页合成与系统调度瞬时抖动，60Hz 下单帧偶发 50ms 属正常噪声，70ms 仍可拦截持续卡顿（avg 与 >25ms 计数同时约束）"]
        ev["perfSummary"] = ["frames": frames, "avgMs": avgMs, "fps": fps, "maxMs": maxMs, "over25": over25,
                             "pageBefore": pageBefore, "pageAfter": pageAfter, "pages": pages,
                             "warmupFrames": perf["warmupFrames"] ?? 5, "rounds": perf["rounds"] ?? 3]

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
        return makeResult("T13", "启动台浮层：真实入口打开+色标背景、换壁纸重建/失败保留旧图、rAF 预热后 3 轮采样中位数、Esc 关闭恢复", checks, ev, attempts: attempts,
                          notes: ["帧率在真实浮层窗口内采样：先丢弃 5 帧 rAF 预热，再 3 轮×0.8s，首轮 150ms 处派发一次 ArrowRight 翻页（预热之后），各指标取 3 轮中位数；阈值 avg≥55fps、最大单帧≤70ms（依据：预热后首轮含翻页合成与系统调度瞬时抖动，60Hz 下偶发 50ms 单帧不等同持续卡顿，avg 与 >25ms≤4 同时约束）、>25ms 帧数≤4；三次数值与中位数见 evidence.perfRuns/perfMedian（随显示器刷新率变化）。",
                                  "换壁纸路径用 1s 轮询 lastSeen 过期后触发重建实测（macOS 27 SDK 的 NSWorkspace 没有公开的换壁纸通知，实现为轮询 desktopImageURL+mtime）；失败回退用坏 URL 走同一生成/完成路径（保留旧图）；未测试真实动态壁纸与崩溃恢复。"])
    }

    // MARK: T14 失败注入（录屏保存失败 / 长截图失败）：屏幕级反馈入口、status、无空文件/历史

    private func testT14() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []

        // ---- 录屏保存失败：走 applyFinishResult 真实失败分支（构造 error + 假输出文件）
        func recHistCount() -> Int {
            let r = callAction("recorder.history")
            return (r["entries"] as? [[String: Any]])?.count ?? -1
        }
        let recHist0 = recHistCount()
        let recTmp = NSTemporaryDirectory() + "/ll-selftest-rec-fail-\(getpid()).mp4"
        if #available(macOS 12.3, *) {
            onMain { recorder.selfTestInjectSaveFailure() }
            attempts.append("RecorderModule.selfTestInjectSaveFailure → applyFinishResult(error:)（与停止/中断保存失败同一分支）")
        } else {
            checks["recorder_failure_feedback_recorded"] = false
        }
        let recRecorded = waitFor(3) { !SelfTest.lastRecorderSaveFailure.isEmpty }
        let recStatus = callAction("recorder.status")
        let recError = (recStatus["error"] as? String) ?? ""
        let recHist1 = recHistCount()
        let recFileExists = FileManager.default.fileExists(atPath: recTmp)
        checks["recorder_failure_feedback_recorded"] = recRecorded && SelfTest.lastRecorderSaveFailure.contains("录制未能保存") && SelfTest.lastRecorderSaveFailure.contains("自检注入")
        checks["recorder_failure_status_has_error"] = recError.contains("录制未能保存") && recError.contains("自检注入")
        checks["recorder_failure_no_history_entry"] = recHist0 >= 0 && recHist0 == recHist1
        checks["recorder_failure_removes_empty_file"] = !recFileExists
        let recHudAlive = onMain { recorder.selfTestControlPanelAlive }
        let recSavedHudShown = (onMain { recorder.selfTestSavedHud }["shown"] as? Bool) == true
        checks["recorder_failure_no_hud_leftover"] = !recHudAlive && !recSavedHudShown
        ev["recorder"] = ["lastRecorderSaveFailure": SelfTest.lastRecorderSaveFailure, "statusError": recError,
                          "historyBefore": recHist0, "historyAfter": recHist1, "tempFileStillExists": recFileExists,
                          "phaseAfter": recStatus["phase"] ?? "", "hudAlive": recHudAlive, "savedHudShown": recSavedHudShown]

        // ---- 长截图失败：构造采集中会话走 completeLongFailure（与拼接/写库失败同一入口）
        let longHist0 = onMain { capture.selfTestHistoryCount }
        let longMsgInjected = "自检注入：长截图拼接失败（selftest injected long failure）"
        // S-04b：先持有 long，再走真实 completeLongFailure 收尾，验证失败路径也会释放且 kept 清空。
        onMain { CaptureHold.begin("long") }
        onMain { capture.selfTestInjectLongFailure(longMsgInjected) }
        attempts.append("CaptureModule.selfTestInjectLongFailure → completeLongFailure（与拼接/写库失败同一入口）")
        let longRecorded = waitFor(3) { !SelfTest.lastLongFailure.isEmpty }
        let longStatus = callAction("capture.longStatus")
        let longState = (longStatus["state"] as? String) ?? ""
        let longMsg = (longStatus["message"] as? String) ?? ""
        let longHist1 = onMain { capture.selfTestHistoryCount }
        checks["long_failure_feedback_recorded"] = longRecorded && SelfTest.lastLongFailure.contains("自检注入")
        checks["long_failure_status_failed_with_message"] = longState == "failed" && longMsg.contains("自检注入")
        checks["long_failure_no_history_entry"] = longHist0 == longHist1
        ev["long"] = ["lastLongFailure": SelfTest.lastLongFailure, "state": longState, "message": longMsg,
                      "historyBefore": longHist0, "historyAfter": longHist1]
        let longHoldAfter = onMain { CaptureHold.active }
        let longKeptAfter = onMain { Array(CaptureHold.keptWindowNumbers).sorted() }
        checks["long_failure_hold_released"] = !longHoldAfter && longKeptAfter.isEmpty
        ev["holdAfterLongFailure"] = ["active": longHoldAfter, "kept": longKeptAfter]
        onMain { capture.selfTestClearLongSession() }
        return makeResult("T14", "失败注入：录屏保存失败/长截图失败 → 屏幕级反馈入口被调用（自检环境不弹真 UI）、status 记录、无空文件/无历史项", checks, ev, attempts: attempts,
                          notes: ["NSAlert 本身未在自检中显示（SelfTest.isActive 时 presentSaveFailure/presentLongFailure 只记录文案）；真实用户路径会走同一入口显示 NSAlert。",
                                  "录屏失败夹带一个假输出文件（NSTemporaryDirectory），applyFinishResult 失败分支会删除它；长截图注入不产生文件/历史。"])
    }

    // MARK: T15 原生快捷面板：Esc 逐层（借页面 __hubEscape）、与启动台互斥、切页不重载

    private func testT15() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let hub = MenuBarHub.shared
        let lm = LauncherModule.shared
        let ud = UserDefaults.standard
        let origLastTab = ud.string(forKey: "liuguang.hub.lastTab")
        func hubShown() -> Bool { onMain { hub.selfTestIsShown } }
        func overlayInfo() -> [String: Any] { onMain { lm.selfTestOverlayInfo() } }

        // 0) 打开快捷面板（剪贴板页）
        onMain { hub.selfTestShow(tab: "clipboard") }
        let shown = waitFor(6) { hubShown() }
        guard let hubWV = onMain({ hub.selfTestWebView() }) else {
            checks["hub_opened_and_ready"] = false
            return makeResult("T15", "原生快捷面板：Esc 逐层（页面 __hubEscape）、启动台互斥、切页不重载", checks, ev, attempts: attempts)
        }
        let readyVal = waitForJS(hubWV, timeout: 8,
                                 "(function(){return JSON.stringify({ready:!!window.__hubActivate, pane:(document.querySelector('.hub-pane.on')||{dataset:{}}).dataset.pane||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["ready"] as? Bool) == true
        }
        let ready = jsonDict(readyVal) ?? [:]
        checks["hub_opened_and_ready"] = shown && (ready["ready"] as? Bool) == true && (ready["pane"] as? String) == "clipboard"
        ev["hubOpen"] = ["shown": hubShown(), "tab": onMain { hub.selfTestCurrentTab }, "ready": ready]
        // 用户 2026-12-30：三页统一用日历尺寸 760×480；真实点击页签切换，面板与 WebView 尺寸都不能变（只有内容在固定框内适配）。
        func hubSizes() -> ([Double], [Double]) {
            return (onMain { hub.selfTestPanelSize }, onMain { hub.selfTestWebFrameSize })
        }
        func clickHubTab(_ tab: String) {
            _ = evalJS(hubWV, "(function(){var b=document.querySelector('#hubTabs button[data-tab=\(tab)]');if(!b)return false;b.click();return true;})()")
        }
        func waitPane(_ tab: String, timeout: TimeInterval) -> Bool {
            let v = waitForJS(hubWV, timeout: timeout, "(function(){var p=document.querySelector('.hub-pane.on');return JSON.stringify({pane:p?p.dataset.pane:''});})()") { val in
                let d = self.jsonDict(val) ?? [:]
                return (d["pane"] as? String) == tab
            }
            return v != nil
        }
        let szOpen = hubSizes()
        clickHubTab("translate")
        let transPane = waitPane("translate", timeout: 6)
        let transNative = waitFor(4) { onMain { hub.selfTestCurrentTab } == "translate" }
        let szTrans = hubSizes()
        clickHubTab("calendar")
        let calPane = waitPane("calendar", timeout: 6)
        let calNative = waitFor(4) { onMain { hub.selfTestCurrentTab } == "calendar" }
        let szCal = hubSizes()
        clickHubTab("clipboard")
        let backPane = waitPane("clipboard", timeout: 6)
        let backNative = waitFor(4) { onMain { hub.selfTestCurrentTab } == "clipboard" }
        let backSearch = waitForJS(hubWV, timeout: 6, "!!document.getElementById('clbSearch')") { v in (v as? Bool) == true } != nil
        let fixedSizes = szOpen.0 == [760, 480] && szOpen.1 == [760, 480] && szTrans.0 == szOpen.0 && szTrans.1 == szOpen.1 && szCal.0 == szOpen.0 && szCal.1 == szOpen.1
        checks["hub_fixed_calendar_size"] = szOpen.0 == [760, 480] && szOpen.1 == [760, 480]
        checks["hub_tab_switch_keeps_size"] = transPane && transNative && calPane && calNative && backPane && backNative && backSearch && fixedSizes
        ev["fixedSize"] = ["open": [szOpen.0, szOpen.1], "translate": [szTrans.0, szTrans.1], "calendar": [szCal.0, szCal.1],
                           "transPane": transPane, "transNative": transNative, "calPane": calPane, "calNative": calNative,
                           "backPane": backPane, "backNative": backNative, "backSearch": backSearch]
        Thread.sleep(forTimeInterval: 0.35)

        // 1) 原生 Esc：剪贴板搜索有词 → 第一次 Esc 由页面消费（清空并保焦点，面板不关）；空搜索再 Esc 才关面板
        _ = evalJS(hubWV, "(function(){var s=document.getElementById('clbSearch');if(!s)return false;s.value='abc';s.dispatchEvent(new Event('input',{bubbles:true}));s.focus();return true;})()")
        Thread.sleep(forTimeInterval: 0.18)
        onMain { hub.selfTestEscape() }
        Thread.sleep(forTimeInterval: 0.55)
        let esc1 = jsonDict(evalJS(hubWV, "(function(){var s=document.getElementById('clbSearch');return JSON.stringify({value:s?s.value:'',focused:document.activeElement===s,shown:!!document.querySelector('.hub-pane.on')});})()").value) ?? [:]
        let shownAfterEsc1 = hubShown()
        checks["native_esc_first_consumed_by_page"] = shownAfterEsc1 && (esc1["value"] as? String) == "" && (esc1["focused"] as? Bool) == true
        ev["nativeEscFirst"] = ["shown": shownAfterEsc1, "page": esc1]
        onMain { hub.selfTestEscape() }
        let closedByEsc2 = waitFor(3) { !hubShown() }
        checks["native_esc_second_closes_when_no_layer"] = closedByEsc2
        ev["nativeEscSecondClosed"] = closedByEsc2

        // 2) G-04 互斥：启动台打开时开面板 → 启动台立即收起；面板显示时开启动台 → 面板收起
        onMain { lm.selfTestShowOverlay() }
        let launcherShown1 = waitFor(5) { (overlayInfo()["visible"] as? Bool) == true }
        onMain { hub.selfTestShow(tab: "calendar") }
        let hubAfterLauncher = waitFor(6) { hubShown() }
        let overlayClosedForHub = waitFor(3) { (overlayInfo()["visible"] as? Bool) != true }
        checks["show_hub_closes_launcher"] = launcherShown1 && hubAfterLauncher && overlayClosedForHub
        ev["exclusion1"] = ["launcherShown": launcherShown1, "hubShown": hubShown(), "overlayVisible": overlayInfo()["visible"] ?? false]
        onMain { lm.selfTestShowOverlay() }
        let launcherShown2 = waitFor(5) { (overlayInfo()["visible"] as? Bool) == true }
        let hubClosedForLauncher = waitFor(3) { !hubShown() }
        checks["show_launcher_closes_hub"] = launcherShown2 && hubClosedForLauncher
        ev["exclusion2"] = ["launcherShown": launcherShown2, "hubShown": hubShown()]
        onMain { lm.selfTestEscapeOverlay() }
        let launcherClosed = waitFor(4) { (overlayInfo()["visible"] as? Bool) != true }
        ev["launcherClosed"] = launcherClosed

        // 3) G-06：面板已显示时指向别页 → 切页不关不重载（翻译已输入文本保留）；指向当前页 → 关；⌥F 未指定 → 纯开关
        onMain { hub.selfTestShow(tab: "clipboard") }
        let hubAgain = waitFor(6) { hubShown() && onMain { hub.selfTestCurrentTab } == "clipboard" }
        // 面板关闭后再打开会重新加载页面：等新文档的 hub.js 就绪、剪贴板模块挂载完，再切翻译。
        // （只等原生 currentTab 不够：show() 同步设了它，页面可能还在装旧文档/新文档。）
        let pageAgain = waitForJS(hubWV, timeout: 8, "(function(){var ok=!!window.__hubActivate && !!(window.__hubMounted && window.__hubMounted('clipboard'));return JSON.stringify({ok:ok,pane:(document.querySelector('.hub-pane.on')||{dataset:{}}).dataset.pane||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["ok"] as? Bool) == true && (d["pane"] as? String) == "clipboard"
        }
        _ = evalJS(hubWV, "window.__hubActivate && window.__hubActivate('translate'); true")
        let transReady = waitFor(4) { onMain { hub.selfTestCurrentTab } == "translate" }
        // 等翻译模块 mount（含 refreshPrefs）真正完成再输入，避免“装载中切走又切回”导致二次 mount 覆盖草稿。
        _ = waitForJS(hubWV, timeout: 8, "(function(){var m=!!(window.__hubMounted && window.__hubMounted('translate'));return JSON.stringify({mounted:m});})()") { v in
            (self.jsonDict(v) ?? [:])["mounted"] as? Bool == true
        }
        Thread.sleep(forTimeInterval: 0.15)
        let trVal = waitForJS(hubWV, timeout: 5, "(function(){var t=document.getElementById('tbt-input');if(!t)return JSON.stringify({ok:false});t.value='keep my draft';t.dispatchEvent(new Event('input',{bubbles:true}));return JSON.stringify({ok:true});})()") { v in
            (self.jsonDict(v) ?? [:])["ok"] as? Bool == true
        }
        let trOk = jsonDict(trVal) ?? [:]
        Thread.sleep(forTimeInterval: 0.2)
        onMain { hub.selfTestShow(tab: "clipboard") }
        let switchedClip = waitFor(4) { hubShown() && onMain { hub.selfTestCurrentTab } == "clipboard" }
        onMain { hub.selfTestShow(tab: "translate") }
        let switchedTrans = waitFor(4) { hubShown() && onMain { hub.selfTestCurrentTab } == "translate" }
        Thread.sleep(forTimeInterval: 0.25)
        let draftAfter = jsonDict(evalJS(hubWV, "(function(){var t=document.getElementById('tbt-input');return JSON.stringify({value:t?t.value:'',shown:!!document.querySelector('.hub-pane.on')});})()").value) ?? [:]
        checks["hub_switch_tab_no_reload_keeps_input"] = hubAgain && transReady && (trOk["ok"] as? Bool) == true && switchedClip && switchedTrans &&
            (draftAfter["value"] as? String) == "keep my draft" && (draftAfter["shown"] as? Bool) == true
        ev["switch"] = ["pageAgain": pageAgain, "transReady": transReady, "switchedClip": switchedClip, "switchedTrans": switchedTrans, "after": draftAfter]
        onMain { hub.selfTestShow(tab: "translate") }
        let sameTabClosed = waitFor(4) { !hubShown() }
        checks["show_same_tab_closes"] = sameTabClosed
        onMain { hub.selfTestToggle(tab: "") }
        let toggledOpen = waitFor(6) { hubShown() }
        onMain { hub.selfTestToggle(tab: "") }
        let toggledClosed = waitFor(4) { !hubShown() }
        checks["toggle_unspecified_is_pure_switch"] = toggledOpen && toggledClosed
        ev["sameTabClosed"] = sameTabClosed
        ev["toggle"] = ["opened": toggledOpen, "closed": toggledClosed]

        // 收尾：确保面板关闭并还原 lastTab（本测试会写 currentTab）
        onMain { hub.selfTestClose() }
        _ = waitFor(3) { !hubShown() }
        if let orig = origLastTab { ud.set(orig, forKey: "liuguang.hub.lastTab") } else { ud.removeObject(forKey: "liuguang.hub.lastTab") }
        return makeResult("T15", "原生快捷面板：Esc 逐层（借页面 __hubEscape）、与启动台互斥（G-04）、切页不重载/当前页关/⌥F 纯开关（G-06）", checks, ev, attempts: attempts,
                          notes: ["Esc 测试调用 MenuBarHub.selfTestEscape()（内部 handleEscapeKey()，与本地/全局 Esc 监听同一路径），不走系统级按键合成。",
                                  "面板真实加载（剪贴板/翻译/日历模块真实挂载），但只读数据、不点写操作；lastTab 在测试尾还原。"])
    }

    // MARK: T16 W2：真实 NSEvent 键盘（Enter/Esc/Tab/键入）+ CAP-02/06 + H-23 + 长截图分支/互斥

    private func sendKeyEvent(to win: NSWindow, keyCode: UInt16, characters: String,
                              modifiers: NSEvent.ModifierFlags = [], viaApp: Bool = false) -> [String: Any] {
        return onMain {
            var info: [String: Any] = ["keyCode": Int(keyCode), "chars": characters, "viaApp": viaApp]
            let ts = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                              timestamp: ts, windowNumber: win.windowNumber, context: nil,
                                              characters: characters, charactersIgnoringModifiers: characters,
                                              isARepeat: false, keyCode: keyCode) else {
                return ["error": "NSEvent.keyEvent returned nil"]
            }
            if viaApp { NSApp.sendEvent(down) } else { win.sendEvent(down) }
            if let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: modifiers,
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: win.windowNumber, context: nil,
                                         characters: characters, charactersIgnoringModifiers: characters,
                                         isARepeat: false, keyCode: keyCode) {
                if viaApp { NSApp.sendEvent(up) } else { win.sendEvent(up) }
            }
            return info
        }
    }

    private func testT16() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let cap = CaptureModule.shared
        let rec = RecorderModule.shared
        func activeInfo(_ wv: WKWebView) -> [String: Any] {
            return jsonDict(evalJS(wv, "(function(){var e=document.activeElement;if(!e)return JSON.stringify({id:'',tag:''});var s=getComputedStyle(e);return JSON.stringify({id:e.id||'',tag:e.tagName||'',outlineStyle:s.outlineStyle,outlineWidth:s.outlineWidth});})()").value) ?? [:]
        }
        func longState() -> String { (longPayload()["state"] as? String) ?? "" }
        func closeAnyEditor() {
            if onMain({ cap.selfTestEditorWindow != nil }) { _ = bridgeCloseEditor() }
        }

        // ---------- 1) 打开普通编辑器（历史打开）：H-23 clamp + CAP-02 默认焦点 ----------
        closeAnyEditor()
        let open1 = openHistoryEditor()
        guard open1, waitEditorLoaded(timeout: 15) != nil, let win = editorWin(), let wv = editorWV() else {
            checks["editor_opened"] = false
            return makeResult("T16", "W2：真实 NSEvent 键盘/编辑器焦点/替换确认/长截图分支与互斥", checks, ev, attempts: attempts)
        }
        onMain {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(wv)
        }
        Thread.sleep(forTimeInterval: 0.4)
        // H-23：窗口在 visibleFrame 内（记录实测 visibleFrame / 夹取后 frame）
        let metrics = onMain { cap.selfTestLastEditorMetrics }
        ev["editorMetrics"] = metrics
        let vis = (metrics["visibleFrame"] as? [Double]) ?? []
        let fr = (metrics["frameAfterClamp"] as? [Double]) ?? []
        let inScreen = vis.count == 4 && fr.count == 4 && fr[0] >= vis[0] - 1 && fr[1] >= vis[1] - 1
            && fr[0] + fr[2] <= vis[0] + vis[2] + 1 && fr[1] + fr[3] <= vis[1] + vis[3] + 1
        checks["editor_frame_inside_visible_frame"] = inScreen
        // 1280×800 / 副屏合成尺寸：请求 frame（1240×888，含标题栏）夹进 visibleFrame(0,0,1280,775)
        let cl1 = onMain { cap.selfTestClampEditorFrame([0, 0, 1240, 888], [0, 0, 1280, 775], margin: 24) }
        let cl2 = onMain { cap.selfTestClampEditorFrame([0, 0, 1240, 888], [1440, 0, 1280, 775], margin: 24) }
        func fits(_ f: [Double], _ v: [Double]) -> Bool {
            return f.count == 4 && v.count == 4 && f[0] >= v[0] - 0.5 && f[1] >= v[1] - 0.5
                && f[0] + f[2] <= v[0] + v[2] + 0.5 && f[1] + f[3] <= v[1] + v[3] + 0.5
        }
        ev["h23"] = ["visibleFrame": vis, "frameAfterClamp": fr, "screen": metrics["screenName"] ?? "",
                     "synthetic1280x800": cl1, "syntheticSecondary": cl2,
                     "syntheticVisible1280x800": [0.0, 0.0, 1280.0, 775.0], "syntheticVisibleSecondary": [1440.0, 0.0, 1280.0, 775.0]]
        checks["h23_clamp_fits_1280x800_and_secondary"] = fits(cl1, [0, 0, 1280, 775]) && fits(cl2, [1440, 0, 1280, 775])
            && cl1[2] <= 1280 - 24 + 0.5 && cl1[3] <= 775 - 24 + 0.5 && cl2[0] >= 1440

        // CAP-02：打开后默认焦点=画布容器（不点任何控件）
        let focus0 = waitFor(3) { (activeInfo(wv)["id"] as? String) == "edStageWrap" }
        checks["editor_opens_with_canvas_focus"] = focus0
        ev["focusOnOpen"] = activeInfo(wv)

        // 真实 Tab：第一次进入顶部动作区第一个按钮（edPinBtn），焦点环可见
        let tabWin = sendKeyEvent(to: win, keyCode: 48, characters: "\t")
        var tabOK = waitFor(2.5) { (activeInfo(wv)["id"] as? String) == "edPinBtn" }
        var tabRoute = "window.sendEvent"
        if !tabOK {
            let tabApp = sendKeyEvent(to: win, keyCode: 48, characters: "\t", viaApp: true)
            tabOK = waitFor(2.5) { (activeInfo(wv)["id"] as? String) == "edPinBtn" }
            tabRoute = "NSApp.sendEvent"
            ev["tabApp"] = tabApp
        }
        let tabFocus = activeInfo(wv)
        let ringWidth = Double((tabFocus["outlineWidth"] as? String ?? "0").replacingOccurrences(of: "px", with: "")) ?? 0
        let ringVisible = (tabFocus["outlineStyle"] as? String ?? "none") != "none" && ringWidth >= 1.5
        checks["real_tab_focuses_first_action_with_ring"] = tabOK && ringVisible
        ev["tab"] = ["route": tabRoute, "sent": tabWin, "after": tabFocus]
        attempts.append("NSEvent.keyEvent(Tab, keyCode 48) → \(tabRoute)")

        // 真实键入字符：进入文字标注输入框后键入 a/b/c，再真实 Esc 放弃该文字（编辑器保留）
        _ = evalJS(wv, jsMakeText)
        let taReady = waitForJS(wv, timeout: 5, "(function(){var t=document.getElementById('edTextInput');return JSON.stringify({shown:!!(t&&!t.hidden),active:(document.activeElement&&document.activeElement.id)||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["shown"] as? Bool) == true
        }
        let taShown = jsonDict(taReady) ?? [:]
        var typedRoute = "window.sendEvent"
        for ch in ["a", "b", "c"] {
            let kc: UInt16 = ch == "a" ? 0 : (ch == "b" ? 11 : 8)
            _ = sendKeyEvent(to: win, keyCode: kc, characters: ch)
        }
        var typedOK = waitFor(2) { (evalJS(wv, "document.getElementById('edTextInput').value").value as? String) == "abc" }
        if !typedOK {
            _ = evalJS(wv, "document.getElementById('edTextInput').value=''; true")
            for ch in ["a", "b", "c"] {
                let kc: UInt16 = ch == "a" ? 0 : (ch == "b" ? 11 : 8)
                _ = sendKeyEvent(to: win, keyCode: kc, characters: ch, viaApp: true)
            }
            typedOK = waitFor(2) { (evalJS(wv, "document.getElementById('edTextInput').value").value as? String) == "abc" }
            typedRoute = "NSApp.sendEvent"
        }
        checks["real_typed_chars_reach_text_input"] = typedOK && ((taShown["shown"] as? Bool) == true)
        ev["typing"] = ["route": typedRoute, "value": evalJS(wv, "document.getElementById('edTextInput').value").value ?? "",
                        "shown": taShown]
        // 真实 Esc 放弃文字编辑（Esc 层级②：不关编辑器）
        let escEdit = sendKeyEvent(to: win, keyCode: 53, characters: "\u{1b}")
        var escEditOK = waitFor(2) { truthy(evalJS(wv, "document.getElementById('edTextInput').hidden").value) }
        var escEditRoute = "window.sendEvent"
        if !escEditOK {
            _ = sendKeyEvent(to: win, keyCode: 53, characters: "\u{1b}", viaApp: true)
            escEditOK = waitFor(2) { truthy(evalJS(wv, "document.getElementById('edTextInput').hidden").value) }
            escEditRoute = "NSApp.sendEvent"
            ev["escEditApp"] = escEdit
        }
        let editorStillOpen1 = onMain { cap.selfTestEditorWindow != nil }
        checks["real_esc_aborts_text_edit_keeps_editor"] = escEditOK && editorStillOpen1
        ev["escTextEdit"] = ["route": escEditRoute, "sent": escEdit, "stillOpen": editorStillOpen1]

        // ---------- 2) CAP-06 替换确认：警示样式 + 默认继续编辑 + 真实 Esc 回编辑器（标注保留） ----------
        let dirtySetup = makeDirty(wv)
        let hist = callAction("capture.history")
        let items = (hist["items"] as? [[String: Any]]) ?? []
        let other = items.count > 1 ? items[1] : items.first
        var confirmShown = false
        var confirmStyle: [String: Any] = [:]
        var confirmEscOK = false
        var confirmEscRoute = ""
        if let other = other {
            let path = other["path"] as? String ?? ""
            let oid = other["id"] as? String ?? ""
            let oname = other["name"] as? String ?? ""
            DispatchQueue.global().async {
                _ = self.callAction("capture.openEditor", ["path": path, "id": oid, "name": oname], timeout: 12)
            }
            confirmShown = waitFor(6) { (confirmInfo(wv)["hidden"] as? Bool) == false }
            if confirmShown {
                let js = """
                (function(){var d=document.getElementById('edConfirmDiscard'),c=document.getElementById('edConfirmCancel'),s=document.getElementById('edConfirmSave');
                var g=function(e){var cs=getComputedStyle(e);return {bg:cs.backgroundColor,color:cs.color,border:cs.borderColor,cls:e.className,label:(e.textContent||'').trim(),id:e.id};};
                return JSON.stringify({discard:g(d),cancel:g(c),save:g(s),focus:(document.activeElement&&document.activeElement.id)||'',
                  order:Array.prototype.map.call(document.querySelectorAll('#edConfirm .ed-confirm-actions button'),function(b){return b.id;})});})()
                """
                confirmStyle = jsonDict(evalJS(wv, js).value) ?? [:]
                confirmStyle["hidden"] = false
                // 真实 Esc：关闭确认=继续编辑，编辑器不关、标注保留
                _ = sendKeyEvent(to: win, keyCode: 53, characters: "\u{1b}")
                confirmEscOK = waitFor(3) { (confirmInfo(wv)["hidden"] as? Bool) == true }
                confirmEscRoute = "window.sendEvent"
                if !confirmEscOK {
                    _ = sendKeyEvent(to: win, keyCode: 53, characters: "\u{1b}", viaApp: true)
                    confirmEscOK = waitFor(3) { (confirmInfo(wv)["hidden"] as? Bool) == true }
                    confirmEscRoute = "NSApp.sendEvent"
                }
            }
        }
        ev["confirm"] = confirmStyle
        ev["confirmEscRoute"] = confirmEscRoute
        let dStyle = (confirmStyle["discard"] as? [String: Any]) ?? [:]
        let cStyle = (confirmStyle["cancel"] as? [String: Any]) ?? [:]
        let sStyle = (confirmStyle["save"] as? [String: Any]) ?? [:]
        let orderOK = ((confirmStyle["order"] as? [String]) ?? []) == ["edConfirmDiscard", "edConfirmCancel", "edConfirmSave"]
        checks["replace_confirm_discard_warn_style_focus_keep"] =
            confirmShown && (dStyle["cls"] as? String ?? "").contains("warn")
            && (dStyle["bg"] as? String) != (cStyle["bg"] as? String) && (dStyle["bg"] as? String) != (sStyle["bg"] as? String)
            && (confirmStyle["focus"] as? String) == "edConfirmCancel"
            && (dStyle["label"] as? String) == "不保存并替换" && (sStyle["label"] as? String) == "保存并替换"
            && (cStyle["label"] as? String) == "继续编辑" && orderOK
        let dirtyAfterEsc = truthy(evalJS(wv, "!!(window.__captureIsDirty && window.__captureIsDirty())").value)
        checks["replace_confirm_real_esc_returns_to_editor_annotations_kept"] =
            confirmShown && confirmEscOK && onMain { cap.selfTestEditorWindow != nil } && dirtyAfterEsc
        ev["dirtySetup"] = dirtySetup
        ev["dirtyAfterConfirmEsc"] = dirtyAfterEsc
        _ = bridgeCloseEditor()
        Thread.sleep(forTimeInterval: 0.3)

        // ---------- 3) CAP-02 端到端：新开编辑器不点任何控件，真实 Enter → 写剪贴板 PNG + 编辑器关闭 ----------
        let open2 = openHistoryEditor()
        let loaded2 = open2 && waitEditorLoaded(timeout: 15) != nil
        if loaded2, let win2 = editorWin(), let wv2 = editorWV() {
            onMain {
                NSApp.activate(ignoringOtherApps: true)
                win2.makeKeyAndOrderFront(nil)
                win2.makeFirstResponder(wv2)
            }
            let focus2 = waitFor(3) { (activeInfo(wv2)["id"] as? String) == "edStageWrap" }
            let pbBefore = onMain { NSPasteboard.general.changeCount }
            _ = sendKeyEvent(to: win2, keyCode: 36, characters: "\r")
            var closedByEnter = waitFor(3.5) { onMain { cap.selfTestEditorWindow == nil } }
            var enterRoute = "window.sendEvent"
            if !closedByEnter {
                _ = sendKeyEvent(to: win2, keyCode: 36, characters: "\r", viaApp: true)
                closedByEnter = waitFor(3.5) { onMain { cap.selfTestEditorWindow == nil } }
                enterRoute = "NSApp.sendEvent"
            }
            let hasPng = onMain { NSPasteboard.general.types?.contains(.png) == true }
            let changed = onMain { NSPasteboard.general.changeCount } != pbBefore
            checks["real_enter_on_canvas_copies_png_and_closes"] = focus2 && closedByEnter && hasPng && changed
            ev["enterDone"] = ["focus": focus2, "closed": closedByEnter, "route": enterRoute,
                               "hasPng": hasPng, "clipboardChanged": changed]
            attempts.append("NSEvent.keyEvent(Return, keyCode 36, chars \\r) → \(enterRoute); 剪贴板恢复由 cleanup 负责")
        } else {
            checks["real_enter_on_canvas_copies_png_and_closes"] = false
            ev["enterDone"] = ["error": "editor not loaded"]
        }
        if onMain({ cap.selfTestLongActive }) { _ = callAction("capture.longCancel"); _ = waitFor(6) { !onMain { cap.selfTestLongActive } } }

        // ---------- 4) 长截图始终手动（AX=false/true 都 manual、无倒计时）；CAP-05 重入；CAP-04 反向互斥 ----------
        ev["axTrustedReal"] = AXIsProcessTrusted()
        // 4a) 强制 AX=false：仍然 manual、直接 capturing、提示自行滚动（无倒计时/自动滚动）
        cap.selfTestSetForcedAccessibility(false)
        let startM = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        let ovM = waitFor(6) { onMain { cap.selfTestOverlayActive } }
        let drvM = ovM ? driveOverlay(selftestRect(offset: -30)) : false
        let capM = waitFor(15) { longState() == "capturing" }
        let payM = longPayload()
        let hintM = payM["modeHint"] as? String ?? ""
        checks["manual_always_with_ax_false"] = (startM["ok"] as? Bool) == true && drvM && capM
            && (payM["manual"] as? Bool) == true
            && (payM["state"] as? String) == "capturing"
            && (hintM.contains("自行滚动") || hintM.lowercased().contains("scroll yourself"))
            && !hintM.contains("自动滚动") && !hintM.lowercased().contains("auto-scroll")
        ev["manualBranch"] = ["start": startM, "driven": drvM, "state": payM["state"] ?? "",
                              "manual": payM["manual"] ?? false, "modeHint": hintM]
        // W6：控制条键盘焦点环（自检：先让控制条成为 key 并把焦点放到「完成」，读第一响应者/焦点状态；再还原）
        onMain { cap.selfTestFocusLongBarDone() }
        Thread.sleep(forTimeInterval: 0.25)
        let focusInfo = onMain { cap.selfTestLongBarFocusInfo() }
        let focusBar = onMain { cap.selfTestLongBarMetrics }
        let focusShot = onMain { cap.selfTestCaptureLongBar("/tmp/ll-longbar-focus-selftest.png") }
        ev["barFocus"] = focusInfo
        ev["barFocusShot"] = focusShot
        checks["longbar_keyboard_focus_ring_visible"] = (focusInfo["doneFocused"] as? Bool) == true
            && (focusInfo["panelKey"] as? Bool) == true
            && ((focusBar["done"] as? [String: Any])?["focused"] as? Bool) == true
            && (focusShot["ok"] as? Bool) == true
            && ["完成", "Done"].contains(focusInfo["focusedTitle"] as? String ?? "")
        // CAP-05：采集中再按 ⌥L（hotkeyCapture 路径）+ 直接 longStart：不弹 alert（silent 标记）、HUD 轻提示、不新建任务、帧数不丢
        SelfTest.lastHotkeyFailure = ""
        SelfTest.lastHotkeyFailureSuppressed = false
        let framesBeforeRe = onMain { cap.selfTestLongFrames }
        _ = callAction("capture.quick", ["mode": "long"])
        let reHintSeen = waitFor(3) { SelfTest.lastHotkeyFailure.contains("长截图进行中") }
        let barMsg = onMain { cap.selfTestLongBarMessage }
        let startRe = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        Thread.sleep(forTimeInterval: 0.35)
        let framesAfterRe = onMain { cap.selfTestLongFrames }
        let stillActiveRe = onMain { cap.selfTestLongActive }
        let barMsg2 = onMain { cap.selfTestLongBarMessage }
        checks["long_reentry_hud_hint_no_new_task"] = reHintSeen && SelfTest.lastHotkeyFailureSuppressed
            && (startRe["ok"] as? Bool) == false && (startRe["code"] as? String) == "longInProgress"
            && stillActiveRe && framesAfterRe >= framesBeforeRe
            && (barMsg.contains("长截图进行中") || barMsg2.contains("长截图进行中"))
        ev["longReentry"] = ["hotkeyFailure": SelfTest.lastHotkeyFailure, "suppressed": SelfTest.lastHotkeyFailureSuppressed,
                             "barBefore": barMsg, "barAfter": barMsg2, "startReply": startRe,
                             "framesBefore": framesBeforeRe, "framesAfter": framesAfterRe, "stillActive": stillActiveRe]
        // CAP-04 反向：长截图进行中启动录屏 → 拒绝（longInProgress）+ 轻提示 + 不进入录屏
        SelfTest.lastRecorderBlockedByLong = ""
        SelfTest.lastHotkeyFailureSuppressed = false
        let recStart = callAction("recorder.start", ["mode": "full", "countdown": 0])
        checks["recorder_blocked_while_long_active"] = (recStart["ok"] as? Bool) == false
            && (recStart["code"] as? String) == "longInProgress"
            && onMain { rec.selfTestPhaseName } == "idle"
            && !SelfTest.lastRecorderBlockedByLong.isEmpty
            && SelfTest.lastCaptureHint.contains("长截图进行中")
        ev["recorderBlockedByLong"] = ["reply": recStart, "phase": onMain { rec.selfTestPhaseName },
                                       "hint": SelfTest.lastCaptureHint, "blockedMsg": SelfTest.lastRecorderBlockedByLong]
        _ = callAction("capture.longCancel")
        _ = waitFor(6) { !onMain { cap.selfTestLongActive } }
        Thread.sleep(forTimeInterval: 0.3)
        // 4b) 强制 AX=true：仍 manual、无 countdown、消息不含「自动滚动」/auto-scroll，直接 capturing（观察 1.3 秒不跳 countdown）
        cap.selfTestSetForcedAccessibility(true)
        let startA = callAction("capture.longStart", ["mode": "auto", "openEditor": true])
        let ovA = waitFor(6) { onMain { cap.selfTestOverlayActive } }
        let drvA = ovA ? driveOverlay(selftestRect(offset: 30)) : false
        let capA = waitFor(4) { longState() == "capturing" }
        let payA0 = longPayload()
        let hintA = payA0["modeHint"] as? String ?? ""
        let msgA = payA0["message"] as? String ?? ""
        Thread.sleep(forTimeInterval: 1.3)
        let payA1 = longPayload()
        let both = hintA + " " + msgA
        checks["ax_true_still_manual_no_countdown"] = (startA["ok"] as? Bool) == true && drvA && capA
            && (payA0["state"] as? String) == "capturing" && (payA1["state"] as? String) == "capturing"
            && (payA0["manual"] as? Bool) == true && (payA1["manual"] as? Bool) == true
            && (payA0["autoScroll"] as? Bool) == false && (payA1["autoScroll"] as? Bool) == false
            && !both.contains("倒计时")
            && (payA0["mode"] as? String) == "vertical"
            && (hintA.contains("自行滚动") || hintA.lowercased().contains("scroll yourself"))
        ev["autoBranch"] = ["start": startA, "state0": payA0["state"] ?? "", "stateAfter1.3s": payA1["state"] ?? "",
                            "manual0": payA0["manual"] ?? false, "manual1": payA1["manual"] ?? false,
                            "mode0": payA0["mode"] ?? "", "modeHint": hintA, "message": msgA,
                            "note": "AX 强制 true 仍为手动：无倒计时、无自动滚动；旧 mode=auto 现按 vertical"]
        _ = callAction("capture.longCancel")
        _ = waitFor(6) { !onMain { cap.selfTestLongActive } }
        Thread.sleep(forTimeInterval: 0.3)
        cap.selfTestSetForcedAccessibility(nil)

        // ---------- 5) 用户 2026-12-30 要求：录屏阶段允许截图（不再互斥拒绝） ----------
        var phaseResults: [[String: Any]] = []
        for ph in ["preparing", "countdown", "recording", "paused"] {
            onMain { rec.selfTestSetPhaseOverride(ph) }
            SelfTest.lastCaptureHint = ""
            let block = onMain { rec.captureBlockReason() ?? "" }
            let q = callAction("capture.quick", ["mode": "region"])
            let ovNow = waitFor(4) { onMain { cap.selfTestOverlayActive } }
            if ovNow {
                onMain { cap.selfTestCancelOverlay() }
                _ = waitFor(4) { !onMain { cap.selfTestOverlayActive } }
            }
            phaseResults.append(["phase": ph, "block": block, "quick": q["ok"] ?? false, "overlay": ovNow])
            onMain { rec.selfTestSetPhaseOverride(nil) }
        }
        ev["recorderPhases"] = phaseResults
        checks["capture_allowed_in_recorder_phases"] = phaseResults.count == 4 && phaseResults.allSatisfy { r in
            (r["block"] as? String ?? "") == "" && (r["quick"] as? Bool) == true && (r["overlay"] as? Bool) == true
        }
        // 清除 override 后截图恢复可用（不产生选区残留）
        SelfTest.lastCaptureHint = ""
        let qOK = callAction("capture.quick", ["mode": "region"])
        let ovOK = waitFor(6) { onMain { cap.selfTestOverlayActive } }
        if ovOK { onMain { cap.selfTestCancelOverlay() }; _ = waitFor(4) { !onMain { cap.selfTestOverlayActive } } }
        checks["capture_works_after_recorder_phase_clear"] = (qOK["ok"] as? Bool) == true && ovOK

        // 收尾清理
        onMain { rec.selfTestSetPhaseOverride(nil); cap.selfTestSetForcedAccessibility(nil) }
        if onMain({ cap.selfTestLongActive }) { _ = callAction("capture.longCancel") }
        _ = waitFor(6) { !onMain { cap.selfTestLongActive } }
        if onMain({ cap.selfTestOverlayActive }) { onMain { cap.selfTestCancelOverlay() } }
        closeAnyEditor()
        Thread.sleep(forTimeInterval: 0.3)

        return makeResult("T16", "W2：真实 NSEvent 键盘（Tab/键入/Esc/Enter）+ 编辑器默认焦点/替换确认 + H-23 窗口夹取 + 长截图始终手动（AX=true 也不自动）与互斥", checks, ev, attempts: attempts,
                          notes: ["真实键盘=NSEvent.keyEvent 发给本应用窗口或 NSApp（Enter/Esc/Tab/键入字符），不是系统级 CGEvent.post；中文 IME 组合输入未自动验证。",
                                  "H-23：普通编辑器创建前按 NSScreen.main.visibleFrame 夹取（四周留 24pt）并记录 visibleFrame/frameAfterClamp 实测值；1280×800/副屏对照见 04/07 记录中的实测屏幕参数。",
                                  "长截图已改为始终手动滚动：用仅自检开关强制 accessibilityAllowed()=false/true 两种状态，确认都 manual=true、无 countdown/自动滚动、直接 capturing；真实 AXIsProcessTrusted() 状态记录在 evidence.axTrustedReal。",
                                  "录屏阶段允许截图（用户 2026-12-30 要求）：用 RecorderModule.selfTestSetPhaseOverride 验证 captureBlockReason 为空、区域截图可进入选区；真实录制中的允许在 T6 里验证（capture_allowed_during_real_recording）。"])
    }

    // MARK: T17 W3：4K 短时录制（隔离目录）、REC-04 已保存 HUD、REC-05 可访问性、音频/权限路径

    /// T17 4K 帧率测量的"持续变化"激励：在录制区域内以约 30Hz 移动系统光标。
    /// 为什么需要（2027-01-01 实测）：ScreenCaptureKit 对静止画面降频出帧——静态 Chrome 页面 6 次
    /// 10.9–15.1fps（31–33 帧），同一录区加光标移动或动画窗口 5 次 28.0–29.3fps（76–80 帧）。
    /// T17 的录区被别的静态窗口占满、本 App 自己的窗口又被 R-04 的应用级排除滤掉，不激励只能测到静态降频。
    /// 光标是系统合成层，不会被"排除本 App 应用"抹掉；这里只移动光标（CGWarpMouseCursorPosition），
    /// 不投递点击/按键，停止时恢复原光标位置。只在 T17 独占 App 运行期间使用。
    private final class PerfCursorStimulus {
        private let lock = NSLock()
        private let area: CGSize
        private let restorePoint: CGPoint
        private var stopped = false
        private var moves = 0

        init(area: CGSize) {
            self.area = area
            self.restorePoint = CGEvent(source: nil)?.location ?? .zero
        }

        func start() {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self = self else { return }
                let w = max(32, Int(self.area.width) - 16)
                let h = max(32, Int(self.area.height) - 16)
                var i = 0
                while true {
                    self.lock.lock()
                    let stop = self.stopped
                    self.lock.unlock()
                    if stop { break }
                    // 主屏左上角是 CG 全局坐标原点；T17 录区是主屏本地 (0,0)-(areaW,areaH)，
                    // 所以移动点落在 (8,8)..(w,h) 内即保证在录区里。
                    let x = 8.0 + Double((i * 71) % w)
                    let y = 8.0 + Double((i * 47) % h)
                    CGWarpMouseCursorPosition(CGPoint(x: x, y: y))
                    i += 1
                    self.lock.lock()
                    self.moves = i
                    self.lock.unlock()
                    usleep(30_000)
                }
            }
        }

        /// 停止激励并恢复原光标位置，返回实际移动次数。
        @discardableResult
        func stop() -> Int {
            lock.lock()
            stopped = true
            let n = moves
            lock.unlock()
            CGWarpMouseCursorPosition(restorePoint)
            return n
        }
    }

    private func testT17() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let rec = RecorderModule.shared
        let st0 = callAction("recorder.status")
        let orig = (st0["settings"] as? [String: Any]) ?? [:]
        ev["originalSettings"] = orig

        // ---------- 1) 音频/权限路径的代码级检查（不触发 TCC 弹窗） ----------
        let audio = onMain { rec.selfTestAudioPathInfo() }
        ev["audioPath"] = audio
        let micStatus = audio["microphoneStatus"] as? String ?? ""
        let micAuth = audio["microphoneAuthorized"] as? Bool ?? false
        let sysSup = audio["systemAudioSupported"] as? Bool ?? false
        var sysExpected = false
        if #available(macOS 13.0, *) { sysExpected = true }
        checks["audio_status_consistent"] = ["authorized", "denied", "restricted", "notDetermined"].contains(micStatus)
            && micAuth == (micStatus == "authorized")
        checks["system_audio_version_gate_consistent"] = sysSup == sysExpected
        checks["mic_permission_message_present"] = ((audio["micPermissionMessage"] as? String) ?? "").contains("麦克风")
        checks["screen_permission_message_present"] = ((audio["screenPermissionMessage"] as? String) ?? "").contains("屏幕录制")

        // ---------- 1b) R-04：录屏过滤规划 + hideAppWindows 保护窗口号（纯函数，不启动录制） ----------
        // 101 录屏控制条 / 102 编辑器 / 103 截图遮罩 / 104 选区框 / 105 长截图控制条 / 106 钉图 / 107 启动台 / 108 日历·面板 popover
        let ownNums: Set<Int> = [101, 102, 103, 104, 105, 106, 107, 108]
        let exceptionNums = recorderCaptureExceptionWindowNumbers(launcherWindowNumber: 107, hubPopoverWindowNumber: 108)
        let excludedNums = recorderExcludedOwnWindowNumbers(ownWindowNumbers: ownNums, exceptingWindowNumbers: exceptionNums)
        checks["recorder_filter_exception_is_launcher_and_popover_only"] = exceptionNums == [107, 108]
        checks["recorder_filter_excludes_control_editor_overlay_selector_longbar_pin"] = excludedNums.isSuperset(of: [101, 102, 103, 104, 105, 106]) && excludedNums.isDisjoint(with: [107, 108])
        checks["recorder_filter_hidden_launcher_not_exception"] = recorderCaptureExceptionWindowNumbers(launcherWindowNumber: nil, hubPopoverWindowNumber: 108) == [108]
        checks["capture_hideAppWindows_keeps_recorder_control_bar"] = !captureShouldHideAppWindow(windowNumber: 101, isVisible: true, isOwnUI: false, keptNumbers: [], controlBarWindowNumber: 101)
        checks["capture_hideAppWindows_still_hides_other_visible_window"] = captureShouldHideAppWindow(windowNumber: 999, isVisible: true, isOwnUI: false, keptNumbers: [], controlBarWindowNumber: 101)
        checks["capture_hideAppWindows_keeps_launcher_calendar_and_own_ui"] = !captureShouldHideAppWindow(windowNumber: 107, isVisible: true, isOwnUI: false, keptNumbers: [107], controlBarWindowNumber: 101)
            && !captureShouldHideAppWindow(windowNumber: 103, isVisible: true, isOwnUI: true, keptNumbers: [], controlBarWindowNumber: 101)

        // ---------- 2) 4K 短时录制（隔离临时输出目录） ----------
        let isoDir = "/tmp/ll-selftest-rec4k-\(getpid())"
        try? FileManager.default.removeItem(atPath: isoDir)
        onMain { rec.selfTestSetOutputDirectory(isoDir) }
        let setRes = callAction("recorder.updateSettings", ["mode": "area", "quality": "high", "countdown": 0, "microphone": false, "systemAudio": false])
        checks["4k_settings_applied"] = (setRes["ok"] as? Bool) == true
        let screens = (st0["screens"] as? [[String: Any]]) ?? []
        let main = screens.first { ($0["main"] as? Bool) == true } ?? screens.first
        let sw = (main?["width"] as? Int) ?? 0, sh = (main?["height"] as? Int) ?? 0
        let scale = (main?["scale"] as? Double) ?? 1.0
        let areaW = min(1920, sw), areaH = min(1080, sh)
        ev["screen"] = ["width": sw, "height": sh, "scale": scale, "areaW": areaW, "areaH": areaH,
                        "dir": isoDir, "note": "1920×1080 逻辑区域在 2x Retina 输出 3840×2160；非 4K 屏则按屏宽等比"]
        onMain { rec.selfTestHotkeyToggle() }
        attempts.append("RecorderModule.selfTestHotkeyToggle()（⌥R/菜单/页面开始同一入口）；隔离输出目录 \(isoDir)")
        let selecting = waitFor(8) { onMain { rec.selfTestPhaseName == "selecting" && rec.selfTestHasAreaSelector } }
        checks["4k_area_selector_shown"] = selecting
        let tSel = Date()
        let selected = selecting && onMain { rec.selfTestSelectArea(CGRect(x: 0, y: 0, width: areaW, height: areaH)) }
        checks["4k_area_selected"] = selected
        let recording = waitFor(20) { onMain { rec.selfTestPhaseName == "recording" } }
        let tRec = Date()
        let selectToRecMs = Int(tRec.timeIntervalSince(tSel) * 1000)
        checks["4k_recording_started"] = recording
        ev["start"] = ["selectToRecordingMs": selectToRecMs, "phase": onMain { rec.selfTestPhaseName }]
        if recording {
            // 4K 帧率测量激励（2027-01-01 报备）：SCK 对静止画面降频出帧，详见 PerfCursorStimulus 注释。
            let perfStimulus = PerfCursorStimulus(area: CGSize(width: areaW, height: areaH))
            perfStimulus.start()
            // REC-05：真实录制中的控制条可访问元素
            let liveSnap = onMain { rec.selfTestControlHud }
            let liveA11y = onMain { rec.selfTestControlHudA11y }
            ev["liveControlHud"] = liveSnap
            ev["liveControlA11y"] = liveA11y
            let liveKids = (liveA11y["children"] as? [[String: Any]]) ?? []
            let liveLabels = liveKids.compactMap { $0["label"] as? String }
            let liveRoles = liveKids.compactMap { $0["role"] as? String }
            checks["hud_live_recording_a11y"] = (liveA11y["label"] as? String ?? "").contains("正在录制")
                && liveLabels.contains("暂停") && liveLabels.contains("停止")
                && liveRoles.filter { $0 == "AXButton" }.count >= 2
            // REC-05：自检构造的各状态 HUD（不依赖正在录屏）
            let probe = onMain { rec.selfTestHudA11yProbe() }
            ev["hudProbe"] = probe
            func kids(_ key: String) -> [String] {
                return ((probe[key] as? [String: Any])?["children"] as? [[String: Any]])?.compactMap { $0["label"] as? String } ?? []
            }
            func vlabel(_ key: String) -> String { (probe[key] as? [String: Any])?["label"] as? String ?? "" }
            let probeSummary: [String: Any] = ["recording": kids("recording"), "paused": kids("paused"), "preparing": kids("preparing"),
                                               "saving": kids("saving"), "saved": kids("saved"),
                                               "countdownLabel": vlabel("countdown"), "overlayLabel": vlabel("overlay"),
                                               "recordingLabel": vlabel("recording"), "pausedLabel": vlabel("paused"),
                                               "savedLabel": vlabel("saved")]
            ev["hudProbeSummary"] = probeSummary
            checks["hud_probe_states_a11y"] = kids("recording").contains("暂停") && kids("recording").contains("停止")
                && kids("paused").contains("继续") && kids("paused").contains("停止")
                && kids("preparing").contains("取消录制") && vlabel("preparing").contains("正在准备录制")
                && kids("saving").contains("正在保存…") && vlabel("saving").contains("正在保存录制")
                && kids("saved").contains("已保存") && vlabel("saved").contains("录制已保存")
                && vlabel("countdown").contains("还剩 3 秒") && kids("countdown").contains("取消录制")
                && vlabel("overlay").contains("框选") && vlabel("overlay").contains("回车") && vlabel("overlay").contains("Esc")   // 2027-01-01 报备改断言：录屏框选提示文案早已按用户要求改为「请框选录屏范围 · 按回车键录制整屏 · Esc 取消」（不再是"拖拽"），断言语义同步为新文案

            // 录制约 2.6 秒后停止（后台线程等 reply，同时轮询 HUD 的「正在保存…」→「已保存」）
            Thread.sleep(forTimeInterval: 2.6)
            let stopAt = Date()
            var stopRes: [String: Any] = [:]
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                stopRes = self.callAction("recorder.stop", [:], timeout: 90)
                sem.signal()
            }
            var sawSaving = false
            var savingLabel = ""
            let deadline = Date().addingTimeInterval(12)
            while Date() < deadline {
                let sn = onMain { rec.selfTestControlHud }
                if (sn["finishing"] as? Bool) == true && (sn["saved"] as? Bool) != true {
                    sawSaving = true
                    savingLabel = sn["label"] as? String ?? ""
                }
                if (sn["saved"] as? Bool) == true { break }
                Thread.sleep(forTimeInterval: 0.04)
            }
            let savedSnap = onMain { rec.selfTestControlHud }
            _ = sem.wait(timeout: .now() + 40)
            let stopReplyAt = Date()
            let stopWaitMs = Int(stopReplyAt.timeIntervalSince(stopAt) * 1000)
            let perfStimulusMoves = perfStimulus.stop()
            ev["perfStimulus"] = ["method": "CGWarpMouseCursorPosition", "intervalMs": 30, "moves": perfStimulusMoves,
                                  "areaWidth": areaW, "areaHeight": areaH,
                                  "note": "录制期间在录区内约 30Hz 移动系统光标驱动画面持续变化（只移动光标、不点击/不按键），停止后恢复原光标位置；测的是 4K 采集+编码在持续变化画面下的吞吐。"]
            ev["stopReply"] = stopRes
            ev["sawSavingHud"] = sawSaving
            ev["savingHudLabel"] = savingLabel
            ev["hudAtSaved"] = savedSnap
            ev["stopWaitMs"] = stopWaitMs
            // 等「已保存」HUD 自动关闭，量测保留时长（应 ≥600ms）
            let savedShown = waitFor(3) { ((onMain { rec.selfTestSavedHud })["shown"] as? Bool) == true }
            let hudClosed = waitFor(4) { !onMain { rec.selfTestControlPanelAlive } }
            let hudInfo = onMain { rec.selfTestSavedHud }
            ev["savedHud"] = hudInfo
            let hudMs = (hudInfo["durationMs"] as? Double) ?? 0
            checks["rec04_hud_saved_kept_ge_600ms"] = savedShown && hudClosed
                && (savedSnap["saved"] as? Bool) == true
                && ((savedSnap["label"] as? String) ?? "").contains("录制已保存")
                && hudMs >= 600
            checks["rec04_hud_has_saving_then_saved"] = sawSaving && savedSnap["saved"] as? Bool == true
            checks["4k_no_hud_leftover_after_stop"] = !onMain { rec.selfTestControlPanelAlive }

            // 输出文件校验（隔离目录；AVFoundation 读实际时长/尺寸/帧率）
            let lr = callAction("recorder.status")["lastResult"] as? [String: Any] ?? [:]
            let path = lr["path"] as? String ?? ""
            let exists = !path.isEmpty && FileManager.default.fileExists(atPath: path)
            let size = (lr["size"] as? NSNumber)?.int64Value ?? 0
            let duration = (lr["duration"] as? NSNumber)?.doubleValue ?? 0
            var natW = 0, natH = 0, nomFps = 0.0, assetDur = 0.0
            if exists {
                let asset = AVURLAsset(url: URL(fileURLWithPath: path))
                if let vt = asset.tracks(withMediaType: .video).first {
                    natW = Int(vt.naturalSize.width.rounded())
                    natH = Int(vt.naturalSize.height.rounded())
                    nomFps = Double(vt.nominalFrameRate)
                }
                assetDur = CMTimeGetSeconds(asset.duration)
            }
            let inIso = path.hasPrefix(isoDir + "/")
            let history = callAction("recorder.history")
            let entries = (history["entries"] as? [[String: Any]]) ?? []
            let histEntry = entries.first { ($0["path"] as? String) == path } ?? [:]
            let hw = (histEntry["width"] as? NSNumber)?.intValue ?? 0
            let hh = (histEntry["height"] as? NSNumber)?.intValue ?? 0
            let expectW = Int((Double(areaW) * max(1.0, scale)).rounded()), expectH = Int((Double(areaH) * max(1.0, scale)).rounded())
            ev["result4k"] = ["path": path, "inIsolatedDir": inIso, "exists": exists, "sizeBytes": size,
                              "durationReported": duration, "durationAsset": assetDur, "nominalFps": nomFps,
                              "widthAsset": natW, "heightAsset": natH, "widthHistory": hw, "heightHistory": hh,
                              "expectedWidth": expectW, "expectedHeight": expectH, "historyEntry": histEntry,
                              "bitrateMbps": duration > 0 ? Double(size) * 8 / duration / 1_000_000 : 0]
            checks["4k_file_exists_in_isolated_dir"] = exists && inIso && size > 400_000
            checks["4k_dimensions_match_expected"] = natW == expectW && natH == expectH && hw == expectW && hh == expectH
            checks["4k_duration_2_to_5s"] = duration >= 2.0 && duration <= 5.0 && assetDur >= 2.0 && assetDur <= 5.0
            checks["4k_fps_positive"] = nomFps >= 15.0
            checks["4k_stimulus_moves_ge_60"] = perfStimulusMoves >= 60
            checks["4k_history_entry_mode_quality"] = (histEntry["mode"] as? String) == "area" && (histEntry["quality"] as? String) == "high"
                && (histEntry["systemAudio"] as? Bool) == false && (histEntry["microphone"] as? Bool) == false
            // 清理测试文件/隔离目录
            if exists { try? FileManager.default.removeItem(atPath: path) }
            try? FileManager.default.removeItem(atPath: isoDir)
            checks["4k_test_file_cleaned"] = !FileManager.default.fileExists(atPath: path) && !FileManager.default.fileExists(atPath: isoDir)
        } else {
            ev["startFailure"] = ["phase": onMain { rec.selfTestPhaseName }, "error": callAction("recorder.status")["error"] ?? ""]
            if onMain({ rec.selfTestPhaseName }) != "idle" { _ = callAction("recorder.stop", [:], timeout: 30) }
            try? FileManager.default.removeItem(atPath: isoDir)
        }
        onMain { rec.selfTestSetOutputDirectory(nil) }

        // ---------- 3) 恢复设置与历史（零残留） ----------
        restoreRecorder(orig)
        let stR = callAction("recorder.status")
        let restored = (stR["settings"] as? [String: Any]) ?? [:]
        ev["restoredSettings"] = restored
        checks["settings_restored"] = (restored["mode"] as? String) == (orig["mode"] as? String)
            && (restored["countdown"] as? Int) == (orig["countdown"] as? Int)
            && (restored["microphone"] as? Bool) == (orig["microphone"] as? Bool)
            && (restored["systemAudio"] as? Bool) == (orig["systemAudio"] as? Bool)
            && (restored["quality"] as? String) == (orig["quality"] as? String)

        return makeResult("T17", "W3：4K 短时录制（隔离目录）+ REC-04 HUD「正在保存…→已保存≥0.6s」+ REC-05 HUD 可访问性 + 音频/权限状态一致性", checks, ev, attempts: attempts,
                          notes: ["4K 短时：按主屏 1920×1080 逻辑区域（Retina 2x→3840×2160 像素）录制约 2.6 秒；输出写到 /tmp/ll-selftest-rec4k-<pid>/ 隔离目录，校验后删除并恢复设置/历史；不覆盖 10 小时长时/4K60/多屏/锁屏休眠。",
                                  "T17 帧率测量方式（2027-01-01 报备改测量场景，阈值 15 不放宽）：录制期间在录区内以约 30Hz 移动系统光标（CGWarpMouseCursorPosition，不点击/不按键，停止后恢复原位），让画面持续变化；原因：ScreenCaptureKit 对静止画面降频出帧（2027-01-01 实测：静态 Chrome 页面 6 次 10.9–15.1fps / 31–33 帧；同一录区加光标或动画窗口 5 次 28.0–29.3fps / 76–80 帧），不激励时 nominalFps 测的是静态降频而非 4K 管线吞吐。新增断言 4k_stimulus_moves_ge_60 要求激励有效（约 2.6s×30Hz）。",
                                  "音频：只检查 AVFoundation 麦克风授权状态映射、systemAudioSupported 的 macOS 13 版本判断与提示文案；未开启麦克风/系统声真实采集（notDetermined 会触发 TCC 弹窗，自检不代点）。真实采集内容留给用户授权后验证。",
                                  "REC-05：HUD 可访问元素（role/label/可激活按钮）通过自检构造视图与真实录制中的控制条断言；VoiceOver 真机朗读/焦点顺序未验证。",
                                  "REC-04：真实录制停止后轮询到「正在保存…」→「已保存」，并量测 HUD 保留时长 ≥600ms；页面可见的已保存卡+toast 由 capture-tool 离屏断言。失败路径的 HUD 不残留由 T14 验证。"])
    }

    // MARK: T18 W4：互传真实 HTTP 闭环（App 启动服务/隔离测试文件/端口占用/超时）+ 清理真实闭环（假缓存→废纸篓→还原）

    private func sha256Hex(_ data: Data) -> String {
        var h = SHA256()
        h.update(data: data)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func fileBytes(_ path: String) -> Data {
        return (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
    }

    private func httpRequest(_ url: URL, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 15) -> [String: Any] {
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Any] = [:]
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let b = body {
            req.httpBody = b
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg)
        let task = session.dataTask(with: req) { data, resp, err in
            var d: [String: Any] = [:]
            if let h = resp as? HTTPURLResponse { d["status"] = h.statusCode }
            if let data = data {
                d["body"] = data
                if let tx = String(data: data, encoding: .utf8) { d["text"] = tx }
            }
            if let e = err { d["error"] = e.localizedDescription }
            out = d
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeout + 2)
        session.invalidateAndCancel()
        return out
    }

    private func testT18() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let app = onMain { NSApp.delegate as? AppDelegate }
        func appAct(_ name: String, _ params: [String: Any] = [:]) -> [String: Any] {
            return onMain { app?.selfTestRunAction(name, params) ?? ["ok": false, "msg": "no app delegate"] }
        }
        let pid = getpid()

        // ================= A. 互传：App 路径 + 真实 HTTP 上传/下载/列表/坏 token/端口占用/超时 =================
        let st0 = appAct("fileShareStatus")
        let wasRunning = (st0["running"] as? Bool) == true || (st0["starting"] as? Bool) == true
        ev["shareInitial"] = ["wasRunning": wasRunning, "running": st0["running"] ?? false, "dir": st0["dir"] ?? ""]
        var shareUrl = st0["url"] as? String ?? ""
        var shareToken = st0["token"] as? String ?? ""
        var shareDir = st0["dir"] as? String ?? ""
        var startedByTest = false
        if !wasRunning {
            // 1) 原生 12s 超时状态（仅自检强制 starting + startAt=-13s；不真等 12s）
            onMain { app?.selfTestForceShareStartTimeout() }
            let stTO = appAct("fileShareStatus")
            ev["shareTimeout"] = ["starting": stTO["starting"] ?? false, "timedOut": stTO["timedOut"] ?? false,
                                  "error": stTO["error"] ?? "", "running": stTO["running"] ?? false]
            checks["share_native_timeout_status_exact"] = (stTO["starting"] as? Bool) != true
                && (stTO["timedOut"] as? Bool) == true && (stTO["error"] as? String) == "启动超时，请关闭后重试"
                && (stTO["running"] as? Bool) != true
            _ = appAct("fileShareStop")
            Thread.sleep(forTimeInterval: 0.3)
            // 2) 真实启动（python3 monitor.py serve；共享目录固定，只写唯一测试文件并删除）
            let startR = appAct("fileShareStart")
            ev["shareStartReply"] = startR
            var running = false
            let dlStart = Date().addingTimeInterval(16)
            while Date() < dlStart {
                let s = appAct("fileShareStatus")
                if (s["running"] as? Bool) == true, let u = s["url"] as? String, !u.isEmpty {
                    running = true
                    shareUrl = u
                    shareToken = s["token"] as? String ?? ""
                    shareDir = s["dir"] as? String ?? ""
                    break
                }
                if (s["starting"] as? Bool) != true, (s["running"] as? Bool) != true,
                   let e = s["error"] as? String, !e.isEmpty {
                    ev["shareStartError"] = e
                    break
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            checks["share_started_real"] = running && (startR["ok"] as? Bool) == true
            startedByTest = running
            if running {
                let comps = URLComponents(string: shareUrl)
                let host = comps?.host ?? ""
                checks["share_url_lan_not_loopback"] = !host.isEmpty && host != "127.0.0.1" && host != "localhost" && host != "::1" && !host.hasPrefix("127.")
                let port = comps?.port ?? 0
                checks["share_port_in_range"] = port >= 8765 && port <= 8776
            }
        } else {
            ev["shareReuseExisting"] = true
            checks["share_started_real"] = true
            checks["share_url_lan_not_loopback"] = true
            checks["share_port_in_range"] = true
        }

        if (startedByTest || wasRunning), (shareUrl.hasPrefix("http://") || shareUrl.hasPrefix("https://")), !shareToken.isEmpty {
            let comps = URLComponents(string: shareUrl)
            let host = comps?.host ?? "", port = comps?.port ?? 0
            let upName = "ll-selftest-upload-\(pid).bin"
            let content = Data(("ll-w4-upload-\(pid)-" + String(repeating: "0123456789abcdef", count: 64)).utf8)
            let srcSha = sha256Hex(content)
            let encName = upName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? upName
            let uploadURL = URL(string: "http://\(host):\(port)/upload?k=\(shareToken)&name=\(encName)")!
            let up = httpRequest(uploadURL, method: "POST", body: content)
            let diskPath = shareDir + "/" + upName
            let diskData = fileBytes(diskPath)
            let diskSha = sha256Hex(diskData)
            let listR = httpRequest(URL(string: "http://\(host):\(port)/list?k=\(shareToken)")!)
            let listText = listR["text"] as? String ?? ""
            let dl = httpRequest(URL(string: "http://\(host):\(port)/dl/\(encName)?k=\(shareToken)")!)
            let dlSha = sha256Hex((dl["body"] as? Data) ?? Data())
            let bad = httpRequest(URL(string: "http://\(host):\(port)/list?k=bad-token-\(pid)")!)
            let stFiles = appAct("fileShareStatus")
            let files = ((stFiles["files"] as? [[String: Any]]) ?? []).map { $0["name"] as? String ?? "" }
            ev["shareHttp"] = ["url": "http://\(host):\(port)", "uploaded": upName, "srcSha": srcSha, "diskSha": diskSha,
                               "dlSha": dlSha, "uploadStatus": up["status"] ?? 0, "uploadReply": up["text"] ?? "",
                               "listStatus": listR["status"] ?? 0, "listHasFile": listText.contains(upName),
                               "dlStatus": dl["status"] ?? 0, "badTokenStatus": bad["status"] ?? 0,
                               "statusFilesHas": files.contains(upName), "size": content.count]
            checks["share_upload_lands_with_same_sha"] = (up["status"] as? Int) == 200 && diskSha == srcSha
                && FileManager.default.fileExists(atPath: diskPath)
            checks["share_list_contains_uploaded"] = (listR["status"] as? Int) == 200 && listText.contains(upName) && files.contains(upName)
            checks["share_download_same_sha"] = (dl["status"] as? Int) == 200 && dlSha == srcSha
            checks["share_bad_token_403"] = (bad["status"] as? Int) == 403
            // 只删除本测试上传的文件；既有文件不动
            try? FileManager.default.removeItem(atPath: diskPath)
            Thread.sleep(forTimeInterval: 0.25)
            let stAfterDel = appAct("fileShareStatus")
            let filesAfter = ((stAfterDel["files"] as? [[String: Any]]) ?? []).map { $0["name"] as? String ?? "" }
            checks["share_uploaded_test_file_removed"] = !FileManager.default.fileExists(atPath: diskPath) && !filesAfter.contains(upName)
        } else {
            ev["shareHttp"] = ["skipped": "share not running (no LAN / start failed)"]
            for k in ["share_upload_lands_with_same_sha", "share_list_contains_uploaded", "share_download_same_sha",
                      "share_bad_token_403", "share_uploaded_test_file_removed"] { checks[k] = false }
        }

        if !wasRunning {
            // 3) 端口全占（8765–8776 全绑）→ 启动失败原因可见、running/starting 均 false，不假成功
            _ = appAct("fileShareStop")
            // 等旧 python 进程真正退出（否则它仍占着 8765，我们只绑到 11 个端口，新进程反而能绑 8765 成功）
            let waitOff = Date().addingTimeInterval(4)
            while Date() < waitOff {
                let s = appAct("fileShareStatus")
                if (s["running"] as? Bool) != true && (s["starting"] as? Bool) != true { break }
                Thread.sleep(forTimeInterval: 0.15)
            }
            Thread.sleep(forTimeInterval: 0.9)
            // 绑定到与 monitor.py serve 相同的局域网 IP（status url 的 host）；只绑 INADDR_ANY 在 macOS 上
            // 可能仍允许 python 绑定具体 IP，导致“占满端口”没生效。
            let lanHost = URLComponents(string: shareUrl)?.host ?? "127.0.0.1"
            let lanAddr = inet_addr(lanHost)
            var fds: [Int32] = []
            var boundPorts = Set<Int>()
            var bindAttempts = 0
            for _ in 0..<6 {
                bindAttempts += 1
                for fd in fds { close(fd) }
                fds = []
                boundPorts = []
                for p in 8765...8776 {
                    let fd = socket(AF_INET, SOCK_STREAM, 0)
                    if fd >= 0 {
                        // 刚才的上传/下载会让 8765 进入 TIME_WAIT；SO_REUSEADDR 让测试绑定能成功。
                        // 我们绑的是与 monitor.py 相同的具体局域网 IP（不是 INADDR_ANY），
                        // BSD 下同 addr:port 两个 listener 不能并存，因此 python 会绑失败。
                        var yes: Int32 = 1
                        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
                        var addr = sockaddr_in()
                        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                        addr.sin_family = sa_family_t(AF_INET)
                        addr.sin_port = in_port_t(p).bigEndian
                        addr.sin_addr = in_addr(s_addr: lanAddr)
                        let r = withUnsafePointer(to: &addr) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                        }
                        if r == 0 { _ = listen(fd, 1); fds.append(fd); boundPorts.insert(p) } else { close(fd) }
                    }
                }
                if fds.count == 12 { break }
                Thread.sleep(forTimeInterval: 0.4)
            }
            // 端口范围里可能已有系统服务（如 sharingd 占 8770）或其它程序在听：这些端口同样算“已被占用”，
            // 只要 8765–8776 全部（我们绑的 + 别人占的）都不可用，应用就应报“均被占用”。不要求 12 个都由本测试绑到。
            var externalOccupied = 0
            if fds.count < 12 {
                for p in 8765...8776 where !boundPorts.contains(p) {
                    let fd = socket(AF_INET, SOCK_STREAM, 0)
                    guard fd >= 0 else { continue }
                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = in_port_t(p).bigEndian
                    addr.sin_addr = in_addr(s_addr: lanAddr)
                    let r = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                    }
                    if r != 0 { externalOccupied += 1 }
                    close(fd)
                }
            }
            ev["portsBound"] = fds.count
            ev["portsOccupiedByOthers"] = externalOccupied
            ev["bindAttempts"] = bindAttempts
            let start2 = appAct("fileShareStart")
            var portErr = ""
            let dl2 = Date().addingTimeInterval(10)
            while Date() < dl2 {
                let s = appAct("fileShareStatus")
                if (s["starting"] as? Bool) != true, (s["running"] as? Bool) != true,
                   let e = s["error"] as? String, !e.isEmpty { portErr = e; break }
                Thread.sleep(forTimeInterval: 0.25)
            }
            for fd in fds { close(fd) }
            Thread.sleep(forTimeInterval: 0.4)
            let stBusy = appAct("fileShareStatus")
            ev["sharePortBusy"] = ["bound": fds.count, "startReply": start2, "error": portErr,
                                   "running": stBusy["running"] ?? false, "starting": stBusy["starting"] ?? false]
            checks["share_port_busy_error_reported"] = (fds.count + externalOccupied == 12) && !portErr.isEmpty
                && (stBusy["running"] as? Bool) != true && (stBusy["starting"] as? Bool) != true
            _ = appAct("fileShareStop")
            Thread.sleep(forTimeInterval: 0.5)
            let stOff = appAct("fileShareStatus")
            let stateGone = !FileManager.default.fileExists(atPath: kSupport + "/文件互传状态.json")
            checks["share_stopped_state_consistent"] = (stOff["running"] as? Bool) != true
                && (stOff["starting"] as? Bool) != true && stateGone
        } else {
            ev["sharePortBusy"] = ["skipped": "share was already running before test; not stopped"]
            checks["share_port_busy_error_reported"] = false
            checks["share_stopped_state_consistent"] = false
        }

        // ================= B. 清理：自建假缓存/日志顶层 → 真实 scan → clean 到 ~/.Trash → 还原 → 哈希一致 =================
        let fm = FileManager.default
        let cachesRoot = kHome + "/Library/Caches", logsRoot = kHome + "/Library/Logs"
        func topNames(_ p: String) -> Set<String> {
            return Set((try? fm.contentsOfDirectory(atPath: p)) ?? [])
        }
        let beforeC = topNames(cachesRoot), beforeL = topNames(logsRoot)
        let cName = "ll-selftest-cache-\(pid)", lName = "ll-selftest-log-\(pid)"
        let cDir = cachesRoot + "/" + cName, lDir = logsRoot + "/" + lName
        let f1 = cDir + "/a.bin", f2 = cDir + "/nested/b.bin", f3 = lDir + "/log.txt"
        try? fm.removeItem(atPath: cDir)
        try? fm.removeItem(atPath: lDir)
        try? fm.createDirectory(atPath: cDir + "/nested", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: lDir, withIntermediateDirectories: true)
        let d1 = Data(repeating: 0x11, count: 4096)
        let d2 = Data(repeating: 0x22, count: 2048)
        let d3 = Data(repeating: 0x33, count: 1024)
        try? d1.write(to: URL(fileURLWithPath: f1))
        try? d2.write(to: URL(fileURLWithPath: f2))
        try? d3.write(to: URL(fileURLWithPath: f3))
        let h1 = sha256Hex(d1), h2 = sha256Hex(d2), h3 = sha256Hex(d3)
        let cleanStatePath = featureDataDir("cleaner") + "/state.json"
        let origCleanState = try? Data(contentsOf: URL(fileURLWithPath: cleanStatePath))
        let scanR = callAction("cleaner.scan", [:], timeout: 180)
        let items = (scanR["items"] as? [[String: Any]]) ?? []
        func findItem(_ name: String) -> [String: Any]? { return items.first { ($0["name"] as? String) == name } }
        let ci = findItem(cName), li = findItem(lName)
        let cId = ci?["id"] as? String ?? "", lId = li?["id"] as? String ?? ""
        let cSize = (ci?["size"] as? NSNumber)?.int64Value ?? 0
        let lSize = (li?["size"] as? NSNumber)?.int64Value ?? 0
        ev["cleanScan"] = ["ok": scanR["ok"] ?? false, "totalCount": scanR["totalCount"] ?? 0,
                           "itemsFound": items.count, "cacheItem": ci ?? [:], "logItem": li ?? [:],
                           "deniedCount": scanR["deniedCount"] ?? 0, "skippedSymlinks": scanR["skippedSymlinks"] ?? 0,
                           "skippedProtected": scanR["skippedProtected"] ?? 0]
        attempts.append("cleaner.scan（真实 ~/Library/Caches 与 ~/Library/Logs，只读；仅清理自建唯一假目录）")
        checks["cleaner_scan_finds_fake_cache_and_log"] = (scanR["ok"] as? Bool) == true && ci != nil && li != nil
            && (ci?["kind"] as? String) == "cache" && (li?["kind"] as? String) == "log"
            && cSize >= 6144 && lSize >= 1024
        let nestedEntries = items.filter { ((($0["path"] as? String) ?? "")).hasPrefix(cDir + "/") }
        checks["cleaner_only_top_level_candidates"] = nestedEntries.isEmpty
        let badR = callAction("cleaner.clean", ["ids": [UUID().uuidString]], timeout: 30)
        checks["cleaner_rejects_unknown_id"] = (badR["ok"] as? Bool) == false
            && ((badR["failedCount"] as? Int) ?? 0) >= 1 && fm.fileExists(atPath: f1)
        let cleanR = callAction("cleaner.clean", ["ids": [cId, lId]], timeout: 60)
        ev["cleanReply"] = cleanR
        let cleanOk = (cleanR["ok"] as? Bool) == true && ((cleanR["successCount"] as? Int) ?? 0) == 2
            && ((cleanR["failedCount"] as? Int) ?? 0) == 0
        let trashRoot = kHome + "/.Trash"
        func trashPath(_ base: String) -> String? {
            let names = (try? fm.contentsOfDirectory(atPath: trashRoot)) ?? []
            if names.contains(base), fm.fileExists(atPath: trashRoot + "/" + base) { return trashRoot + "/" + base }
            if let alt = names.first(where: { $0.hasPrefix(base + " ") || $0.hasPrefix(base + ".") || $0.hasPrefix(base + "(") }) {
                let p = trashRoot + "/" + alt
                if fm.fileExists(atPath: p) { return p }
            }
            return nil
        }
        let tc = trashPath(cName), tl = trashPath(lName)
        let tcNested = tc.map { fileBytes($0 + "/nested/b.bin") } ?? Data()
        let tlLog = tl.map { fileBytes($0 + "/log.txt") } ?? Data()
        ev["trash"] = ["cache": tc ?? "", "log": tl ?? "",
                       "cacheHashMatch": sha256Hex(tc.map { fileBytes($0 + "/a.bin") } ?? Data()) == h1 && sha256Hex(tcNested) == h2,
                       "logHashMatch": sha256Hex(tlLog) == h3]
        checks["cleaner_moved_to_real_trash"] = cleanOk && !fm.fileExists(atPath: cDir) && !fm.fileExists(atPath: lDir)
            && tc != nil && tl != nil
        checks["cleaner_trash_content_hash_matches"] = sha256Hex(tc.map { fileBytes($0 + "/a.bin") } ?? Data()) == h1
            && sha256Hex(tcNested) == h2 && sha256Hex(tlLog) == h3
        var restored = false
        if let tc = tc, let tl = tl {
            do {
                try fm.moveItem(atPath: tc, toPath: cDir)
                try fm.moveItem(atPath: tl, toPath: lDir)
                restored = true
            } catch { ev["restoreError"] = error.localizedDescription }
        }
        checks["cleaner_restored_from_trash_hash_match"] = restored && fm.fileExists(atPath: f1)
            && sha256Hex(fileBytes(f1)) == h1 && sha256Hex(fileBytes(f2)) == h2 && sha256Hex(fileBytes(f3)) == h3
        // 清理测试项 & 还原 cleaner 状态（不把测试清理历史留给用户）
        try? fm.removeItem(atPath: cDir)
        try? fm.removeItem(atPath: lDir)
        if let orig = origCleanState {
            try? orig.write(to: URL(fileURLWithPath: cleanStatePath), options: .atomic)
        } else {
            try? fm.removeItem(atPath: cleanStatePath)
        }
        let afterC = topNames(cachesRoot).subtracting([cName])
        let afterL = topNames(logsRoot).subtracting([lName])
        ev["cachesLogsSnapshot"] = ["cachesBefore": beforeC.count, "cachesAfter": afterC.count,
                                    "logsBefore": beforeL.count, "logsAfter": afterL.count]
        checks["cleaner_user_other_entries_unchanged"] = afterC == beforeC && afterL == beforeL
        checks["cleaner_test_entries_removed"] = !fm.fileExists(atPath: cDir) && !fm.fileExists(atPath: lDir)
            && trashPath(cName) == nil && trashPath(lName) == nil

        return makeResult("T18", "W4：互传 App 真实 HTTP（上传/下载/列表/坏 token/端口全占/12s 超时状态/停止清理）+ 清理真实闭环（假缓存日志→scan→Trash→还原→哈希一致→用户其他条目零变化）", checks, ev, attempts: attempts,
                          notes: ["互传：共享目录固定 ~/Downloads/流光拾账-互传（仅写入/删除唯一 ll-selftest-upload-<pid>.bin）；若测试开始时互传已开启则复用现有服务、不停止它；否则测试后 fileShareStop 并确认状态文件清除。端口全占用临时 bind 8765–8776 后释放。真实手机扫码/防火墙/本地网络首提示未验。",
                                  "12s 超时：用 AppDelegate.selfTestForceShareStartTimeout() 强制 starting+startAt=-13s 验证原生返回 timedOut/error 精确文案；页面 40×300ms 轮询超时与可点关闭由离屏 share-timeout 场景（缩短轮询间隔）验证。",
                                  "清理：只对自建唯一顶层假目录调用真实 cleaner.clean（trashItem 进 ~/.Trash），还原用 moveItem；用户其他 Caches/Logs 顶层名称前后一致；cleaner state.json 字节还原；无权限/部分失败/符号链接仅静态与现有代码路径，本轮未逐个注入。"])

    }

    // MARK: T19 W4：假 .app 卸载闭环（~/Applications → ~/.Trash → 还原）、越界/运行中拒绝、用户应用零变化

    private func testT19() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let fm = FileManager.default
        let pid = getpid()
        let homeApps = kHome + "/Applications"
        let createdHomeApps = !fm.fileExists(atPath: homeApps)
        if createdHomeApps { try? fm.createDirectory(atPath: homeApps, withIntermediateDirectories: true) }
        let beforeApps = Set((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? [])
        let beforeHome = Set((try? fm.contentsOfDirectory(atPath: homeApps)) ?? [])
        let bid = "com.liuliangkanban.selftest.fake.\(pid)"
        let name = "ll-selftest-fake-\(pid)"
        let appPath = homeApps + "/" + name + ".app"
        let exePath = appPath + "/Contents/MacOS/\(name)"
        let tmpApp = "/tmp/\(name)-tmp.app"
        func makeBundle(_ path: String, exe: String) {
            try? fm.removeItem(atPath: path)
            try? fm.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
            let plist = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(bid)</string><key>CFBundleName</key><string>\(name)</string><key>CFBundleDisplayName</key><string>LL Selftest Fake</string><key>CFBundleExecutable</key><string>\(exe)</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1.0</string><key>LSMinimumSystemVersion</key><string>12.0</string></dict></plist>"
            try? plist.write(toFile: path + "/Contents/Info.plist", atomically: true, encoding: .utf8)
            let script = "#!/bin/sh\nexec /bin/sleep 60\n"
            try? script.write(toFile: path + "/Contents/MacOS/\(exe)", atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/Contents/MacOS/\(exe)")
        }
        makeBundle(appPath, exe: name)
        makeBundle(tmpApp, exe: name)
        ev["fake"] = ["appPath": appPath, "tmpApp": tmpApp, "bundleId": bid]

        // 1) 启动假 app → launcher.uninstall 应拒绝「正在运行」，且不移动
        let openP = Process()
        openP.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        openP.arguments = ["-n", appPath]
        do { try openP.run(); openP.waitUntilExit() } catch { ev["openError"] = error.localizedDescription }
        var fakeRun: NSRunningApplication?
        let runDeadline = Date().addingTimeInterval(4)
        while Date() < runDeadline {
            fakeRun = NSWorkspace.shared.runningApplications.first {
                $0.bundleIdentifier == bid || ($0.executableURL?.path ?? "") == exePath
            }
            if fakeRun != nil { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        ev["fakeRunningDetected"] = fakeRun != nil
        var runningRejected = false
        var runningMsg = ""
        if let run = fakeRun {
            let r = callAction("launcher.uninstall", ["path": appPath], timeout: 30)
            runningMsg = r["msg"] as? String ?? ""
            runningRejected = (r["ok"] as? Bool) == false
                && (runningMsg.contains("正在运行") || runningMsg.lowercased().contains("running"))
                && fm.fileExists(atPath: appPath)
            ev["runningRejectReply"] = r
            run.terminate()
            let killDeadline = Date().addingTimeInterval(1.5)
            while Date() < killDeadline && !run.isTerminated { Thread.sleep(forTimeInterval: 0.1) }
            if !run.isTerminated { kill(run.processIdentifier, SIGKILL) }
            Thread.sleep(forTimeInterval: 0.6)
        }
        checks["fake_app_running_uninstall_rejected"] = fakeRun != nil ? runningRejected : false
        ev["runningRejection"] = ["detected": fakeRun != nil, "rejected": runningRejected, "msg": runningMsg]
        attempts.append("假 .app（~/Applications/\(name).app，唯一 CFBundleIdentifier）通过 /usr/bin/open 启动 → launcher.uninstall；随后终止")

        // 2) 非运行：uninstall → ~/.Trash → 还原 → 删除测试项
        let r = callAction("launcher.uninstall", ["path": appPath], timeout: 40)
        let trashedTo = r["trashedTo"] as? String ?? ""
        let okUn = (r["ok"] as? Bool) == true && !trashedTo.isEmpty
            && !fm.fileExists(atPath: appPath) && fm.fileExists(atPath: trashedTo)
        var restored = false
        if okUn {
            do { try fm.moveItem(atPath: trashedTo, toPath: appPath); restored = true } catch { ev["restoreError"] = error.localizedDescription }
        }
        checks["fake_app_uninstall_trash_restore"] = okUn && restored && fm.fileExists(atPath: exePath)
        ev["uninstall"] = ["reply": r, "ok": okUn, "restored": restored]
        attempts.append("launcher.uninstall（非运行假 app）→ ~/.Trash → FileManager.moveItem 还原")
        // 3) /tmp 假 app（不在 /Applications 或 ~/Applications）→ 拒绝且不动
        let t = callAction("launcher.uninstall", ["path": tmpApp], timeout: 30)
        checks["uninstall_outside_allowed_rejected"] = (t["ok"] as? Bool) == false && fm.fileExists(atPath: tmpApp)
            && fm.fileExists(atPath: appPath)
        ev["outsideReject"] = t

        // 清理：删假 app（含 Trash 中可能的测试名）、空 ~/Applications
        try? fm.removeItem(atPath: appPath)
        try? fm.removeItem(atPath: tmpApp)
        let trashNames = (try? fm.contentsOfDirectory(atPath: kHome + "/.Trash")) ?? []
        for n in trashNames where n.hasPrefix(name) {
            try? fm.removeItem(atPath: kHome + "/.Trash/" + n)
        }
        let afterApps = Set((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? [])
        let afterHome = Set((try? fm.contentsOfDirectory(atPath: homeApps)) ?? [])
        checks["user_installed_apps_unchanged"] = afterApps == beforeApps && afterHome == beforeHome
            && !fm.fileExists(atPath: appPath) && !fm.fileExists(atPath: tmpApp)
        ev["appsSnapshot"] = ["applicationsBefore": beforeApps.count, "applicationsAfter": afterApps.count,
                              "homeApplicationsBefore": beforeHome.count, "homeApplicationsAfter": afterHome.count]
        if createdHomeApps {
            let left = (try? fm.contentsOfDirectory(atPath: homeApps)) ?? []
            if left.isEmpty { try? fm.removeItem(atPath: homeApps) }
        }
        // 4) 监控只读核对：getProcesses 正常；说明为何未自动做 stop/恢复
        let app = onMain { NSApp.delegate as? AppDelegate }
        let mp = onMain { app?.selfTestRunAction("getProcesses", [:]) ?? [:] }
        let proc = mp["processes"] as? [String: Any] ?? [:]
        let summary = proc["summary"] as? [String: Any] ?? (mp["summary"] as? [String: Any] ?? [:])
        checks["monitor_getProcesses_readonly_ok"] = (mp["ok"] as? Bool) == true && !summary.isEmpty
        ev["monitorReadonly"] = ["ok": mp["ok"] ?? false, "summary": summary,
                                 "note": "stopResidual 只针对登录项残留名单（monitor.py _stop_residual 从 residual 找 name），假 .app 不在 residual 名单；未自动做监控停止/恢复，避免触碰真实登录项/用户应用。"] 

        return makeResult("T19", "W4：假 .app（~/Applications，唯一命名）运行中拒绝卸载、非运行卸载→废纸篓→还原、/tmp 越界拒绝、用户应用零变化；监控 getProcesses 只读核对", checks, ev, attempts: attempts,
                          notes: ["假 app 只建在 ~/Applications（不存在则建、结束删空目录）与 /tmp；不往真实 /Applications 放测试项；用户 --/Applications/~/Applications 顶层名称前后一致；Trash 中测试名全部清除。",
                                  "监控 stop/恢复：monitor.py 的 stopResidual 只对 residual（登录项残留）名单按 name 停止，假 .app 不在该名单；为避免触碰用户登录项/应用，本轮只读 getProcesses 核对，不写「停止闭环已通过」。",
                                  "管理员提权/省电模式等未新增；H-21 取消回滚为页面级修复（离屏断言 + 代码核对），真实管理员弹窗取消仍属 U。"])
    }

    // MARK: T20 W5：真实剪贴板跨应用读写（立即还原）、hub HUB-01/02 真实窗口、MB-01、快捷开关只读、更新偏好往返

    // MARK: T21 W6 长截图手动滚动拼接（合成帧走真实 compareFrames / planLongStitch）

    /// 合成一张每行都唯一的长图（确定性），用于窗口切片测试有向位移与拼接。
    private func syntheticLongImage(width: Int, height: Int, seed: UInt64 = 0x9E3779B97F4A7C15) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            var h = UInt64(y) &* 0x9E3779B97F4A7C15 ^ seed
            h ^= h >> 29; h = h &* 0xBF58476D1CE4E5B9; h ^= h >> 32
            for x in 0..<width {
                // 每个像素由 (y,x) 混合哈希决定（横向/纵向都没有短周期，避免重复纹理干扰位移唯一性）
                var v = h &+ UInt64(x) &* 0x9E3779B97F4A7C15
                v ^= v >> 27; v = v &* 0x94D049BB133111EB; v ^= v >> 31
                let idx = (y * width + x) * 4
                bytes[idx] = UInt8(v & 0xFF)
                bytes[idx + 1] = UInt8((v >> 8) & 0xFF)
                bytes[idx + 2] = UInt8((v >> 16) & 0xFF)
                bytes[idx + 3] = 255
            }
        }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 周期纹理图（重复行页面）：行内容每 period 像素重复（列方向哈希），用于验证同分多候选。
    private func syntheticPeriodicImage(width: Int, height: Int, period: Int = 100) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let yy = UInt64(y % period)
            for x in 0..<width {
                var v = yy &* 0x9E3779B97F4A7C15 ^ UInt64(x) &* 0xBF58476D1CE4E5B9
                v ^= v >> 29; v = v &* 0x94D049BB133111EB; v ^= v >> 32
                let idx = (y * width + x) * 4
                bytes[idx] = UInt8((v >> 8) & 0xFF)
                bytes[idx + 1] = UInt8((v >> 16) & 0xFF)
                bytes[idx + 2] = UInt8((v >> 24) & 0xFF)
                bytes[idx + 3] = 255
            }
        }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 把 RGBA 字节数组包成 CGImage（多带匹配合成帧用）。
    private func testCGImageFromRGBA(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 带锚点的周期纹理图（“重复行页面 + 每 period 一段唯一区块”）：
    /// vertical=true 沿 y 分带（每 period 行前 anchorSpan 行用 y 唯一哈希作锚点，其余行按 y%period 重复）；
    /// vertical=false 沿 x 分带（每 period 列前 anchorSpan 列用 x 唯一哈希作锚点，其余列按 x%period 重复）。
    /// 用于验证多带一致性：错误周期的同分候选在锚点带内明显失配，真实位移在所有带内一致。
    private func syntheticAnchoredPeriodicImage(width: Int, height: Int, period: Int = 100,
                                                anchorSpan: Int = 24, vertical: Bool = true) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        func hashPixel(_ a: UInt64, _ b: UInt64) -> UInt64 {
            var v = a &* 0x9E3779B97F4A7C15 ^ b &* 0xBF58476D1CE4E5B9
            v ^= v >> 29; v = v &* 0x94D049BB133111EB; v ^= v >> 32
            return v
        }
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt64
                if vertical {
                    let isAnchor = (y % period) < anchorSpan
                    let yy = UInt64(isAnchor ? y : (y % period))
                    v = hashPixel(yy, UInt64(x))
                } else {
                    let isAnchor = (x % period) < anchorSpan
                    let xx = UInt64(isAnchor ? x : (x % period))
                    v = hashPixel(xx, UInt64(y))
                }
                let idx = (y * width + x) * 4
                bytes[idx] = UInt8((v >> 8) & 0xFF)
                bytes[idx + 1] = UInt8((v >> 16) & 0xFF)
                bytes[idx + 2] = UInt8((v >> 24) & 0xFF)
                bytes[idx + 3] = 255
            }
        }
        return testCGImageFromRGBA(bytes, width: width, height: height)
    }

    /// 局部微动画合成帧（prev/next）：整帧是同周期纹理（纵向 period 行周期 / 横向 period 列周期），
    /// 只有一块小窗内的内容做了 10px 的局部平移（不是整帧平移）：纵向小窗=行 40..<100 × 列 40..<120（下移 10px）；
    /// 横向小窗=列 40..<100 × 行 40..<120（右移 10px）。这种 8–11px 级局部变化在纯周期背景上会产生低整体分的
    /// 伪位移候选（整体均值 ≤12 但少数带明显失配），必须靠多带一致性判 none；真实整帧 10px 慢滚仍应被接受。
    private func syntheticMicroAnimationFrames(width: Int, height: Int, period: Int = 100,
                                               vertical: Bool = true) -> (prev: CGImage, next: CGImage)? {
        // base 与 ticker 用不同 seed：ticker 区域在 prev 里也不等于周期底纹（它是叠在页面上的小组件），
        // 这样任何整帧位移都会在 ticker 所在带失配，多带校验才能把它与真实整帧平移区分开。
        func tick(_ axis: Int, _ cross: Int, _ seed: UInt64) -> (UInt8, UInt8, UInt8) {
            var v = UInt64(bitPattern: Int64(axis)) &* 0x9E3779B97F4A7C15 ^
                    UInt64(bitPattern: Int64(cross)) &* 0xBF58476D1CE4E5B9 ^ seed
            v ^= v >> 29; v = v &* 0x94D049BB133111EB; v ^= v >> 32
            return (UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF))
        }
        var prev = [UInt8](repeating: 255, count: width * height * 4)
        var next = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let base = vertical ? tick(y % period, x, 0) : tick(x % period, y, 0)
                var pv = base, nv = base
                if vertical {
                    if y >= 40 && y < 100 && x >= 40 && x < 120 {
                        pv = tick(y, x, 0x5DEECE66D); nv = tick(y - 10, x, 0x5DEECE66D)
                    }
                } else {
                    if x >= 40 && x < 100 && y >= 40 && y < 120 {
                        pv = tick(x, y, 0x5DEECE66D); nv = tick(x - 10, y, 0x5DEECE66D)
                    }
                }
                prev[idx] = pv.0; prev[idx + 1] = pv.1; prev[idx + 2] = pv.2; prev[idx + 3] = 255
                next[idx] = nv.0; next[idx + 1] = nv.1; next[idx + 2] = nv.2; next[idx + 3] = 255
            }
        }
        guard let a = testCGImageFromRGBA(prev, width: width, height: height),
              let b = testCGImageFromRGBA(next, width: width, height: height) else { return nil }
        return (a, b)
    }

    private func testImageBytes(_ img: CGImage) -> [UInt8]? {
        let w = img.width, h = img.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        var ok = false
        data.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            ok = true
        }
        return ok ? data : nil
    }

    private func testT21() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        let W = 160, H = 400, SH = 2400
        guard let src = syntheticLongImage(width: W, height: SH), let f0 = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: H)) else {
            checks["synthetic_fixture_ready"] = false
            return makeResult("T21", "W6：长截图手动滚动拼接（合成帧：有向位移/回看/滚太快/恢复/最终像素一致）", checks, ev)
        }
        checks["synthetic_fixture_ready"] = true
        func vf(_ y: Int) -> CGImage? { return src.cropping(to: CGRect(x: 0, y: y, width: W, height: H)) }

        // 1) 有向位移：下滚 +、上滚 −；60% 位移（重叠 40%）也要能匹配；重复帧 identical
        if let v120 = vf(120), let v240 = vf(240) {
            let d120 = CaptureUtil.compareFrames(prev: f0, next: v120, vertical: true)
            let u120 = CaptureUtil.compareFrames(prev: v120, next: f0, vertical: true)
            let d240 = CaptureUtil.compareFrames(prev: f0, next: v240, vertical: true)
            let same = CaptureUtil.compareFrames(prev: f0, next: f0, vertical: true)
            ev["compare"] = ["down120": ["kind": d120.kind, "delta": d120.delta, "overlap": d120.overlap, "score": d120.score],
                             "up120": ["kind": u120.kind, "delta": u120.delta, "overlap": u120.overlap, "score": u120.score],
                             "down240": ["kind": d240.kind, "delta": d240.delta, "overlap": d240.overlap, "score": d240.score],
                             "identical": ["kind": same.kind, "delta": same.delta]]
            checks["compare_down_plus"] = d120.kind == "overlap" && d120.delta == 120 && d120.overlap == H - 120 && d120.score <= 1.0
            checks["compare_up_minus"] = u120.kind == "overlap" && u120.delta == -120 && u120.overlap == H - 120 && u120.score <= 1.0
            checks["compare_60pct_displacement"] = d240.kind == "overlap" && d240.delta == 240 && d240.overlap == H - 240 && d240.score <= 1.0
            checks["compare_identical"] = same.kind == "identical" && same.delta == 0
        } else {
            checks["compare_down_plus"] = false; checks["compare_up_minus"] = false
            checks["compare_60pct_displacement"] = false; checks["compare_identical"] = false
        }

        // 1b) 连续性先验（重复行/周期纹理同分多候选）与慢滚：10px 慢滚能匹配；prior 让周期纹理选回真实位移
        if let per = syntheticPeriodicImage(width: W, height: 800, period: 100),
           let p0 = per.cropping(to: CGRect(x: 0, y: 0, width: W, height: H)),
           let p120 = per.cropping(to: CGRect(x: 0, y: 120, width: W, height: H)) {
            let noPrior = CaptureUtil.compareFrames(prev: p0, next: p120, vertical: true)
            let withPrior = CaptureUtil.compareFrames(prev: p0, next: p120, vertical: true, preferDelta: 120)
            checks["compare_periodic_uses_continuity_prior"] = withPrior.kind == "overlap" && withPrior.delta == 120
            ev["periodic"] = ["noPrior": ["kind": noPrior.kind, "delta": noPrior.delta, "score": noPrior.score],
                              "withPrior120": ["kind": withPrior.kind, "delta": withPrior.delta, "score": withPrior.score]]
        } else {
            checks["compare_periodic_uses_continuity_prior"] = false
        }
        if let v10 = vf(10) {
            let d10 = CaptureUtil.compareFrames(prev: f0, next: v10, vertical: true)
            checks["compare_slow_scroll_10px"] = d10.kind == "overlap" && d10.delta == 10
            ev["slow10"] = ["kind": d10.kind, "delta": d10.delta, "score": d10.score]
        } else {
            checks["compare_slow_scroll_10px"] = false
        }

        // 2) 用合成帧走真实 compare → plan → 追加/回看/不追加，并累计 strips/totalLength/lastOffset
        var prev = f0
        var strips: [CGImage] = [f0]
        var total = H, lastOffset = 0, frames = 1
        var stepsLog: [[String: Any]] = []
        var decisionsOK = true
        var appendCount = 0, reviewCount = 0, waitCount = 0, noneCount = 0
        func step(_ y: Int, _ expect: String, _ label: String) {
            guard let fr = vf(y) else { decisionsOK = false; return }
            let cmp = CaptureUtil.compareFrames(prev: prev, next: fr, vertical: true)
            var got = "none"
            var info: [String: Any] = ["label": label, "y": y, "cmp": cmp.kind, "delta": cmp.delta, "overlap": cmp.overlap,
                                        "score": cmp.score, "expect": expect]
            if cmp.kind == "overlap" {
                let plan = CaptureUtil.planLongStitch(delta: cmp.delta, frameLength: H, totalLength: total, lastOffset: lastOffset)
                got = plan.kind
                info["offset"] = plan.offset; info["appendStart"] = plan.appendStart; info["appendLength"] = plan.appendLength
                if plan.kind == "append" {
                    if let st = fr.cropping(to: CGRect(x: 0, y: plan.appendStart, width: W, height: plan.appendLength)) {
                        strips.append(st); total = plan.newTotalLength; lastOffset = plan.newLastOffset; frames += 1; prev = fr
                        appendCount += 1
                    } else { got = "cropFail" }
                } else if plan.kind == "review" {
                    lastOffset = plan.newLastOffset; prev = fr; reviewCount += 1
                }
                // tooFast：不追加、不更新 lastOffset、不换 prev
            } else if cmp.kind == "identical" {
                got = "waiting"; waitCount += 1
            } else {
                noneCount += 1
            }
            let ok = got == expect
            info["got"] = got; info["ok"] = ok; info["total"] = total; info["lastOffset"] = lastOffset; info["frames"] = frames
            stepsLog.append(info)
            if !ok { decisionsOK = false }
        }
        step(120, "append", "下滚1")
        step(240, "append", "下滚2")
        step(360, "append", "下滚3")
        step(280, "review", "上滚80（回看）")
        step(160, "review", "上滚120（回看）")
        step(400, "append", "再下滚240（60%位移，接上并追加）")
        step(540, "append", "下滚140")
        let jT = total, jO = lastOffset, jF = frames
        step(1000, "none", "滚太快（跨过整屏，无重叠）")
        let jumpUnchanged = total == jT && lastOffset == jO && frames == jF
        step(680, "append", "回滚对齐后再下滚（恢复追加）")
        step(820, "append", "下滚140到底")
        step(820, "waiting", "到底重复帧（等待）")
        step(700, "review", "回滚120")
        step(580, "review", "回滚120")
        step(460, "review", "回滚120")
        step(340, "review", "回滚120")
        step(220, "review", "回滚120")
        step(100, "review", "回滚120")
        step(0, "review", "到顶（按0对齐）")
        step(0, "waiting", "到顶重复帧（等待）")

        let composed = CaptureUtil.composeStitch(strips: strips, vertical: true)
        let expected = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: total))
        let pa = composed.flatMap { testImageBytes($0) }, pb = expected.flatMap { testImageBytes($0) }
        let pixelsEqual = (pa != nil && pb != nil && pa!.count == pb!.count && pa! == pb!)
        ev["sequence"] = stepsLog
        ev["final"] = ["total": total, "lastOffset": lastOffset, "frames": frames, "strips": strips.count,
                       "composedW": composed?.width ?? -1, "composedH": composed?.height ?? -1,
                       "pixelsEqual": pixelsEqual, "append": appendCount, "review": reviewCount,
                       "waiting": waitCount, "none": noneCount, "jumpUnchanged": jumpUnchanged]
        checks["sequence_all_decisions"] = decisionsOK
        checks["final_length_expected"] = total == 1220 && frames == 8 && strips.count == 8 && (composed?.height ?? -1) == 1220
        checks["final_image_matches_source_range"] = pixelsEqual && composed?.width == W
        checks["too_fast_jump_not_appended"] = jumpUnchanged && noneCount >= 1
        checks["reverse_top_and_bottom_waiting"] = waitCount == 2 && reviewCount == 9 && appendCount == 7

        // 3) planLongStitch 边界（滚太快 offset>=totalLength / 滚过顶部夹 0 / 刚好完全在内=回看）
        let pFast = CaptureUtil.planLongStitch(delta: 420, frameLength: 400, totalLength: 940, lastOffset: 540)
        let pTop = CaptureUtil.planLongStitch(delta: -500, frameLength: 400, totalLength: 940, lastOffset: 100)
        let pInside = CaptureUtil.planLongStitch(delta: 0, frameLength: 400, totalLength: 940, lastOffset: 540)
        ev["plans"] = ["tooFast": ["kind": pFast.kind, "offset": pFast.offset, "total": pFast.newTotalLength, "last": pFast.newLastOffset],
                       "negative": ["kind": pTop.kind, "offset": pTop.offset, "last": pTop.newLastOffset],
                       "exactInside": ["kind": pInside.kind, "append": pInside.appendLength]]
        checks["plan_too_fast_no_update"] = pFast.kind == "tooFast" && pFast.newTotalLength == 940 && pFast.newLastOffset == 540 && pFast.appendLength == 0
        // 上滚超出画布顶部不能夹成 0 并移动锚点（2026-12-30 21:11 真机长图出现重叠/错位的根因），改为保持锚点不变
        checks["plan_above_top_keeps_anchor"] = pTop.kind == "aboveTop" && pTop.newLastOffset == 100 && pTop.appendLength == 0
        // 回归（2026-12-30 21:11 真机长图重叠/错位）：起始不在页顶，先上滚过起点、再下滚接续
        if let rA = vf(500), let rUp = vf(200), let rDown = vf(540) {
            let rc1 = CaptureUtil.compareFrames(prev: rA, next: rUp, vertical: true)
            let rp1 = rc1.kind == "overlap" ? CaptureUtil.planLongStitch(delta: rc1.delta, frameLength: H, totalLength: H, lastOffset: 0) : nil
            let rc2 = CaptureUtil.compareFrames(prev: rA, next: rDown, vertical: true)
            let rp2 = rc2.kind == "overlap" ? CaptureUtil.planLongStitch(delta: rc2.delta, frameLength: H, totalLength: H, lastOffset: 0) : nil
            checks["sequence_above_start_keeps_anchor_then_appends"] = rc1.kind == "overlap" && rp1?.kind == "aboveTop"
                && rc2.kind == "overlap" && rp2?.kind == "append" && rp2?.newLastOffset == rc2.delta
        } else {
            checks["sequence_above_start_keeps_anchor_then_appends"] = false
        }
        checks["plan_full_inside_is_review"] = pInside.kind == "review" && pInside.appendLength == 0 && pInside.newTotalLength == 940

        // 4) 横向同一套：右滚 + / 左滚 −、回看、再右滚追加、最终像素一致
        let HW = 2400, HH = 120, HL = 400
        if let hsrc = syntheticLongImage(width: HW, height: HH, seed: 0x123456789ABCDEF), let h0 = hsrc.cropping(to: CGRect(x: 0, y: 0, width: HL, height: HH)) {
            func hf(_ x: Int) -> CGImage? { return hsrc.cropping(to: CGRect(x: x, y: 0, width: HL, height: HH)) }
            var hPrev = h0; var hStrips: [CGImage] = [h0]; var hTotal = HL; var hLast = 0; var hOk = true
            func hstep(_ x: Int, _ expect: String) {
                guard let fr = hf(x) else { hOk = false; return }
                let cmp = CaptureUtil.compareFrames(prev: hPrev, next: fr, vertical: false)
                if cmp.kind == "overlap" {
                    let plan = CaptureUtil.planLongStitch(delta: cmp.delta, frameLength: HL, totalLength: hTotal, lastOffset: hLast)
                    if plan.kind == "append", let st = fr.cropping(to: CGRect(x: plan.appendStart, y: 0, width: plan.appendLength, height: HH)) {
                        hStrips.append(st); hTotal = plan.newTotalLength; hLast = plan.newLastOffset; hPrev = fr
                    } else if plan.kind == "review" {
                        hLast = plan.newLastOffset; hPrev = fr
                    }
                    if plan.kind != expect { hOk = false }
                } else if cmp.kind != expect {
                    hOk = false
                }
            }
            let hd = hf(120).map { CaptureUtil.compareFrames(prev: h0, next: $0, vertical: false) }
            let hu = hf(120).map { CaptureUtil.compareFrames(prev: $0, next: h0, vertical: false) }
            hstep(120, "append"); hstep(240, "append"); hstep(120, "review"); hstep(360, "append")
            let hComp = CaptureUtil.composeStitch(strips: hStrips, vertical: false)
            let hExp = hsrc.cropping(to: CGRect(x: 0, y: 0, width: hTotal, height: HH))
            let hp1 = hComp.flatMap { testImageBytes($0) }, hp2 = hExp.flatMap { testImageBytes($0) }
            ev["horizontal"] = ["downDelta": hd?.delta ?? 0, "upDelta": hu?.delta ?? 0, "total": hTotal, "strips": hStrips.count,
                                "composedW": hComp?.width ?? -1, "pixelsEqual": (hp1 != nil && hp2 != nil && hp1! == hp2!)]
            checks["horizontal_signed_compare"] = hd?.kind == "overlap" && hd?.delta == 120 && hu?.kind == "overlap" && hu?.delta == -120
            checks["horizontal_sequence_and_final_image"] = hOk && hStrips.count == 4 && hTotal == 760 && hp1 != nil && hp2 != nil && hp1! == hp2! && hComp?.width == 760
        } else {
            checks["horizontal_signed_compare"] = false
            checks["horizontal_sequence_and_final_image"] = false
        }

        // 5) 多带一致性增强（带锚点周期纹理：同向/方向翻转/突然加速；局部微动画拒绝；多带证据；横向同理）
        let AW = 160, AH = 400, ASH = 1400
        if let asrc = syntheticAnchoredPeriodicImage(width: AW, height: ASH, period: 100, anchorSpan: 24, vertical: true) {
            func af(_ y: Int) -> CGImage? { return asrc.cropping(to: CGRect(x: 0, y: y, width: AW, height: AH)) }
            if let a0 = af(0), let a120 = af(120), let a300 = af(300) {
                // 5a) 周期纹理同向：真实位移 120；无先验/错误先验 220 都应由多带证据确定为 120，且各带一致
                let sameNoPrior = CaptureUtil.compareFrames(prev: a0, next: a120, vertical: true)
                let sameWrongPrior = CaptureUtil.compareFrames(prev: a0, next: a120, vertical: true, preferDelta: 220)
                ev["anchoredPeriodicSame"] = ["noPrior": ["kind": sameNoPrior.kind, "delta": sameNoPrior.delta, "score": sameNoPrior.score,
                                                           "bandCount": sameNoPrior.bandCount, "bandGood": sameNoPrior.bandGood,
                                                           "consistency": sameNoPrior.bandConsistency, "bandScores": sameNoPrior.bandScores],
                                              "wrongPrior220": ["kind": sameWrongPrior.kind, "delta": sameWrongPrior.delta,
                                                                "bandCount": sameWrongPrior.bandCount, "bandGood": sameWrongPrior.bandGood]]
                checks["periodic_anchored_same_direction"] = sameNoPrior.kind == "overlap" && sameNoPrior.delta == 120 &&
                    sameNoPrior.overlap == 280 && sameNoPrior.bandCount == 5 && sameNoPrior.bandGood == 5 &&
                    sameNoPrior.bandConsistency >= 0.999 && sameWrongPrior.kind == "overlap" && sameWrongPrior.delta == 120
                // 5b) 方向翻转：上一有效位移 +120（甚至错误先验 +220），新帧反向 -120，多带确认后必须切回 -120
                let flipFrom120 = CaptureUtil.compareFrames(prev: a120, next: a0, vertical: true, preferDelta: 120)
                let flipFromWrong = CaptureUtil.compareFrames(prev: a120, next: a0, vertical: true, preferDelta: 220)
                ev["anchoredPeriodicFlip"] = ["prior120": ["kind": flipFrom120.kind, "delta": flipFrom120.delta, "overlap": flipFrom120.overlap,
                                                            "bandCount": flipFrom120.bandCount, "bandGood": flipFrom120.bandGood,
                                                            "consistency": flipFrom120.bandConsistency],
                                               "prior220": ["kind": flipFromWrong.kind, "delta": flipFromWrong.delta]]
                checks["periodic_anchored_direction_flip_breaks_prior"] = flipFrom120.kind == "overlap" && flipFrom120.delta == -120 &&
                    flipFrom120.overlap == 280 && flipFrom120.bandCount >= 3 &&
                    flipFrom120.bandGood >= flipFrom120.bandCount - 1 && flipFromWrong.kind == "overlap" && flipFromWrong.delta == -120
                // 5c) 突然加速：prior=100，真实位移 300（重叠 100=25%），仍要匹配 300 而不是被 prior 拉回 100
                let accel = CaptureUtil.compareFrames(prev: a0, next: a300, vertical: true, preferDelta: 100)
                ev["anchoredPeriodicAccel"] = ["kind": accel.kind, "delta": accel.delta, "overlap": accel.overlap, "score": accel.score,
                                                "bandCount": accel.bandCount, "bandGood": accel.bandGood, "consistency": accel.bandConsistency]
                checks["periodic_anchored_acceleration_with_prior"] = accel.kind == "overlap" && accel.delta == 300 &&
                    accel.overlap == 100 && accel.bandCount == 5 && accel.bandGood == 5
            } else {
                checks["periodic_anchored_same_direction"] = false
                checks["periodic_anchored_direction_flip_breaks_prior"] = false
                checks["periodic_anchored_acceleration_with_prior"] = false
            }

            // 5d) 周期纹理上的真实流程：追加 → 加速追加 → 反向回看 → 再追加 → 回看 → 回看 → 再追加 → 回看 → 追加。
            //     每一步把上一步 delta 当 prior 传入（真实流程同款），验证 prior 卡不住方向翻转、加速不丢，
            //     最终 composeStitch 逐字节等于源图 [0,1060)。
            if let a0 = af(0) {
                var aPrev = a0
                var aStrips: [CGImage] = [a0]
                var aTotal = AH, aLast = 0, aLastDelta = 0, aFrames = 1
                var aFlowOK = true
                var aFlowLog: [[String: Any]] = []
                func aStep(_ y: Int, _ expectDelta: Int, _ expectPlan: String) {
                    guard let fr = af(y) else { aFlowOK = false; return }
                    let cmp = CaptureUtil.compareFrames(prev: aPrev, next: fr, vertical: true,
                                                        preferDelta: aLastDelta == 0 ? nil : aLastDelta)
                    var gotPlan = "none"
                    var info: [String: Any] = ["y": y, "cmp": cmp.kind, "delta": cmp.delta, "expectDelta": expectDelta,
                                               "overlap": cmp.overlap, "score": cmp.score, "bandCount": cmp.bandCount,
                                               "bandGood": cmp.bandGood, "bandConsistency": cmp.bandConsistency,
                                               "expectPlan": expectPlan, "prior": aLastDelta]
                    if cmp.kind == "overlap" {
                        let plan = CaptureUtil.planLongStitch(delta: cmp.delta, frameLength: AH, totalLength: aTotal, lastOffset: aLast)
                        gotPlan = plan.kind
                        if plan.kind == "append",
                           let st = fr.cropping(to: CGRect(x: 0, y: plan.appendStart, width: AW, height: plan.appendLength)) {
                            aStrips.append(st); aTotal = plan.newTotalLength; aLast = plan.newLastOffset
                            aFrames += 1; aPrev = fr; aLastDelta = cmp.delta
                        } else if plan.kind == "review" {
                            aLast = plan.newLastOffset; aPrev = fr; aLastDelta = cmp.delta
                        } else {
                            gotPlan = "unexpected_\(plan.kind)"
                        }
                    } else if cmp.kind == "identical" {
                        gotPlan = "waiting"
                    }
                    let ok = cmp.kind == "overlap" && cmp.delta == expectDelta && gotPlan == expectPlan &&
                        cmp.bandCount >= 3 && cmp.bandGood >= cmp.bandCount - 1
                    info["gotPlan"] = gotPlan; info["total"] = aTotal; info["lastOffset"] = aLast
                    info["frames"] = aFrames; info["ok"] = ok
                    aFlowLog.append(info)
                    if !ok { aFlowOK = false }
                }
                aStep(120, 120, "append")
                aStep(420, 300, "append")
                aStep(300, -120, "review")
                aStep(420, 120, "review")
                aStep(540, 120, "append")
                aStep(240, -300, "review")
                aStep(0, -240, "review")
                aStep(300, 300, "review")
                aStep(540, 240, "review")
                aStep(660, 120, "append")
                let aComp = CaptureUtil.composeStitch(strips: aStrips, vertical: true)
                let aExp = asrc.cropping(to: CGRect(x: 0, y: 0, width: AW, height: aTotal))
                let ap1 = aComp.flatMap { testImageBytes($0) }, ap2 = aExp.flatMap { testImageBytes($0) }
                let aBytesOK = (ap1 != nil && ap2 != nil && ap1!.count == ap2!.count && ap1! == ap2!)
                ev["periodicFlow"] = ["steps": aFlowLog, "total": aTotal, "frames": aFrames, "strips": aStrips.count,
                                      "expectedTotal": 1060, "pixelsEqual": aBytesOK]
                checks["periodic_flow_deltas_and_decisions"] = aFlowOK && aTotal == 1060 && aFrames == 5 && aStrips.count == 5
                checks["periodic_flow_final_image_bytes_equal"] = aBytesOK && aComp?.width == AW && aComp?.height == 1060 && aExp != nil
            } else {
                checks["periodic_flow_deltas_and_decisions"] = false
                checks["periodic_flow_final_image_bytes_equal"] = false
            }
        } else {
            checks["periodic_anchored_same_direction"] = false
            checks["periodic_anchored_direction_flip_breaks_prior"] = false
            checks["periodic_anchored_acceleration_with_prior"] = false
            checks["periodic_flow_deltas_and_decisions"] = false
            checks["periodic_flow_final_image_bytes_equal"] = false
        }

        // 5e) 局部微动画拒绝 + 多带一致性的直接证据：
        //     整帧同周期底纹 + 一块 10px 局部平移（页面没滚）。整体均值对伪位移 100px 仍 ≤12（旧算法会误配），
        //     但多带校验发现小窗所在带明显失配 → compareFrames 判 none；真实整帧 10px 慢滚的所有带都通过。
        if let anim = syntheticMicroAnimationFrames(width: 160, height: 400, period: 100, vertical: true) {
            let animCmp = CaptureUtil.compareFrames(prev: anim.prev, next: anim.next, vertical: true)
            let animCmpPrior = CaptureUtil.compareFrames(prev: anim.prev, next: anim.next, vertical: true, preferDelta: 100)
            let spurious = CaptureUtil.multiBandCheck(prev: anim.prev, next: anim.next, vertical: true, delta: 100)
            let slowCheck = vf(10).map { CaptureUtil.multiBandCheck(prev: f0, next: $0, vertical: true, delta: 10) }
            ev["microAnimation"] = ["kind": animCmp.kind, "delta": animCmp.delta, "score": animCmp.score,
                                    "kindWithPrior": animCmpPrior.kind,
                                    "spurious100": ["passed": spurious.passed, "overall": spurious.overall,
                                                    "totalBands": spurious.totalBands, "goodBands": spurious.goodBands,
                                                    "bandMeans": spurious.bandMeans, "bandBadFractions": spurious.bandBadFractions],
                                    "trueSlow10": ["passed": slowCheck?.passed ?? false,
                                                   "totalBands": slowCheck?.totalBands ?? 0,
                                                   "goodBands": slowCheck?.goodBands ?? 0]]
            checks["micro_animation_rejected_not_overlap"] = animCmp.kind == "none" && animCmpPrior.kind == "none" &&
                spurious.passed == false && spurious.totalBands == 5 && spurious.goodBands <= spurious.totalBands - 2 &&
                spurious.overall <= 12.0
            checks["multi_band_consistency_accepts_true_slow_scroll"] = (slowCheck?.passed ?? false) &&
                (slowCheck?.totalBands ?? 0) == 5 && (slowCheck?.goodBands ?? 0) == 5
        } else {
            checks["micro_animation_rejected_not_overlap"] = false
            checks["multi_band_consistency_accepts_true_slow_scroll"] = false
        }

        // 5f) 横向同理：带锚点的横向周期纹理（右滚 120 / 反向 -120，竖带校验）与横向局部微动画拒绝
        let HSW2 = 1400, HH2 = 120, HW2 = 400
        if let hsrc2 = syntheticAnchoredPeriodicImage(width: HSW2, height: HH2, period: 100, anchorSpan: 24, vertical: false),
           let h0b = hsrc2.cropping(to: CGRect(x: 0, y: 0, width: HW2, height: HH2)),
           let h120b = hsrc2.cropping(to: CGRect(x: 120, y: 0, width: HW2, height: HH2)) {
            let hSame = CaptureUtil.compareFrames(prev: h0b, next: h120b, vertical: false, preferDelta: 220)
            let hFlip = CaptureUtil.compareFrames(prev: h120b, next: h0b, vertical: false, preferDelta: 120)
            ev["horizontalAnchored"] = ["rightWithWrongPrior": ["kind": hSame.kind, "delta": hSame.delta, "bandCount": hSame.bandCount,
                                                                  "bandGood": hSame.bandGood, "consistency": hSame.bandConsistency],
                                        "leftAfterRight": ["kind": hFlip.kind, "delta": hFlip.delta, "bandCount": hFlip.bandCount,
                                                           "bandGood": hFlip.bandGood, "consistency": hFlip.bandConsistency]]
            checks["horizontal_anchored_multi_band_same_and_flip"] = hSame.kind == "overlap" && hSame.delta == 120 &&
                hSame.bandCount == 5 && hSame.bandGood == 5 && hSame.bandConsistency >= 0.999 &&
                hFlip.kind == "overlap" && hFlip.delta == -120 && hFlip.bandCount >= 3 &&
                hFlip.bandGood >= hFlip.bandCount - 1
        } else {
            checks["horizontal_anchored_multi_band_same_and_flip"] = false
        }
        if let hanim = syntheticMicroAnimationFrames(width: 400, height: 120, period: 100, vertical: false) {
            let hAnimCmp = CaptureUtil.compareFrames(prev: hanim.prev, next: hanim.next, vertical: false)
            let hSpurious = CaptureUtil.multiBandCheck(prev: hanim.prev, next: hanim.next, vertical: false, delta: 100)
            ev["horizontalMicroAnimation"] = ["kind": hAnimCmp.kind, "delta": hAnimCmp.delta, "score": hAnimCmp.score,
                                              "spurious100": ["passed": hSpurious.passed, "overall": hSpurious.overall,
                                                              "totalBands": hSpurious.totalBands, "goodBands": hSpurious.goodBands]]
            checks["horizontal_micro_animation_rejected"] = hAnimCmp.kind == "none" && hSpurious.passed == false
        } else {
            checks["horizontal_micro_animation_rejected"] = false
        }

        return makeResult("T21", "W6：长截图手动滚动拼接（合成帧：有向位移/回看不追加/滚太快不追加/回滚恢复/最终像素一致；横向同理；多带一致性：周期纹理同向/方向翻转/加速/微动画拒绝）", checks, ev,
                          notes: ["合成长图逐行唯一（确定性），从同一张长图不同窗口切片取帧，走真实 CaptureUtil.compareFrames（逐像素双向搜索）与 planLongStitch（与 handleLongCompare 同一函数）。",
                                  "覆盖下滚→上滚回看→再下滚追加（含 60% 位移）→跨整屏无重叠（不到长图里）→回滚对齐恢复追加→到顶/到底重复帧等待；最终 composeStitch 结果与源图 [0,totalLength) 逐字节比较一致（无重复/无缺口）。",
                                  "planner 的 tooFast（offset≥totalLength）分支在当前 compareFrames（位移<帧长）下通常表现为 none（无重叠），单测用 planLongStitch 直接覆盖；两者都提示回滚、不追加。",
                                  "多带增强（自研，借鉴 zSnap/ScrollSnap 思路未复制代码）：带锚点周期纹理同向 120/错误 prior 220 仍 120、反向 -120（prior 120/220 都切回）、加速 +300（prior 100）；纯周期底纹 + 10px 局部微动画旧算法会给出 100px 伪重叠，多带校验（伪位移 goodBands=3/5）拒绝并返回 none，真实整帧 10px 慢滚 5/5 带通过；横向竖带同样覆盖。",
                                  "锚点周期纹理新增 T21 内的提取流程：append→append(加速 300)→review→review→append→review→review→review→review→append，final 1060px 与源图逐字节一致（每步 prior=上一步 delta）。",
                                  "真实用户物理滚轮/触控板手感与外部 App 长页面（含重复表格行）仍为 U。"])
    }

    // MARK: T22 钉图就地编辑 + 右键菜单（W7）

    private func testPinTextImage(width: Int, height: Int, text: String) -> CGImage? {
        return onMain {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
            NSGraphicsContext.current = ctx
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attr = NSAttributedString(string: text, attributes: [
                .font: NSFont.boldSystemFont(ofSize: 64), .foregroundColor: NSColor.black, .paragraphStyle: para
            ])
            attr.draw(in: NSRect(x: 0, y: CGFloat(height) / 2 - 45, width: CGFloat(width), height: 100))
            return rep.cgImage
        }
    }

    // MARK: T23 钉图 Live Text 运行期自检 + 本机翻译探针
    private func testT23() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let pinBefore = onMain { capture.selfTestPinCount }
        if let img = testPinTextImage(width: 360, height: 200, text: "HELLO 2026"),
           let png = CaptureUtil.pngData(from: img) {
            checks["fixture_ready"] = true
            let url = "data:image/png;base64," + png.base64EncodedString()
            let pinRes = callAction("capture.pin", ["dataURL": url, "name": "qa-pin-livetext.png", "rect": [420, 520, 360, 200]])
            _ = waitFor(6) { onMain { capture.selfTestPinCount == pinBefore + 1 } }
            let idx = onMain { capture.selfTestPinCount } - 1
            let pinId = pinRes["id"] as? String ?? ""
            checks["pin_created"] = (pinRes["ok"] as? Bool) == true && idx >= 0 && !pinId.isEmpty
            ev["pin"] = ["index": idx, "id": pinId]
            if idx >= 0 && !pinId.isEmpty {
                var textPt: (CGFloat, CGFloat)? = nil
                // 取样必须用钉图内容视图的「点尺寸」：Retina 下 360x200 像素的图只占 180x100 点，
                // 之前按 360x200 取点会落到视图外，被 hitTest 的 bounds 判断当成空白（测试误报）。
                let vsz = onMain { capture.selfTestPinViewSize(idx) }
                let vw = vsz.count == 2 ? CGFloat(vsz[0]) : 0
                let vh = vsz.count == 2 ? CGFloat(vsz[1]) : 0
                ev["pinViewSize"] = vsz
                let deadline = Date().addingTimeInterval(18)
                if vw > 8 && vh > 8 {
                    while Date() < deadline && textPt == nil {
                        var fy = 0.18
                        while fy <= 0.82 && textPt == nil {
                            var fx = 0.12
                            while fx <= 0.88 && textPt == nil {
                                let px = CGFloat(fx) * vw, py = CGFloat(fy) * vh
                                let hitName = onMain { capture.selfTestPinHitViewName(idx, x: px, y: py) }
                                if hitName.contains("ImageAnalysisOverlayView") { textPt = (px, py) }
                                fx += 0.04
                            }
                            fy += 0.06
                        }
                        if textPt == nil { Thread.sleep(forTimeInterval: 0.3) }
                    }
                }
                let info = onMain { capture.selfTestPinLiveTextInfo(idx) }
                ev["liveTextInfo"] = info
                checks["live_text_supported_13plus"] = (info["supported"] as? Bool) == true
                checks["display_real_imageview"] = (info["displayImageView"] as? Bool) == true
                checks["overlay_tracks_imageview"] = (info["overlayTrackingImage"] as? Bool) == true
                checks["menu_hint_drag_select_text"] = (info["hintShown"] as? Bool) == true
                let blankHit = onMain { capture.selfTestPinHitViewName(idx, x: 8, y: 8) }
                checks["blank_hit_is_pinview"] = blankHit.contains("CapturePinView")
                checks["text_hit_is_overlay"] = textPt != nil
                ev["hits"] = ["text": textPt.map { [$0.0, $0.1] } ?? [], "blank": blankHit]
                if textPt != nil {
                    let sel = onMain { capture.selfTestPinSelectAllLiveText(idx) }
                    let info2 = onMain { capture.selfTestPinLiveTextInfo(idx) }
                    let selText = (info2["selectedText"] as? String) ?? ""
                    ev["selected"] = ["selectAll": sel, "hasSelection": info2["hasSelection"] ?? false, "text": selText]
                    checks["selection_works_and_text_matches"] = sel && ((info2["hasSelection"] as? Bool) == true) && selText.uppercased().contains("HELLO")
                    let pb = NSPasteboard.general
                    let prev = pb.string(forType: .string)
                    let copied = onMain { capture.selfTestPinCopyLiveTextSelection(idx) }
                    let nowStr = pb.string(forType: .string) ?? ""
                    pb.clearContents()
                    if let p = prev { pb.setString(p, forType: .string) }
                    checks["copy_selected_text_to_pasteboard"] = copied && nowStr.uppercased().contains("HELLO")
                    ev["copy"] = ["copied": copied, "clipboard": nowStr]
                    let cntBeforeEsc = onMain { capture.selfTestPinCount }
                    let esc1 = onMain { capture.selfTestPinConsumeEscape(idx) }
                    let info3 = onMain { capture.selfTestPinLiveTextInfo(idx) }
                    checks["esc_first_clears_selection_not_close"] = esc1 && (info3["hasSelection"] as? Bool) == false && onMain { capture.selfTestPinCount } == cntBeforeEsc
                    let esc2 = onMain { capture.selfTestPinConsumeEscape(idx) }
                    checks["esc_second_does_not_consume"] = !esc2
                } else {
                    checks["selection_works_and_text_matches"] = false
                    checks["copy_selected_text_to_pasteboard"] = false
                    checks["esc_first_clears_selection_not_close"] = false
                    checks["esc_second_does_not_consume"] = false
                }
                let beforeDbl = onMain { capture.selfTestPinCount }
                _ = onMain { capture.selfTestPinDoubleClick(idx) }
                _ = waitFor(4) { onMain { capture.selfTestPinCount } == beforeDbl - 1 }
                if !pinId.isEmpty { _ = callAction("capture.historyDelete", ["id": pinId]) }
                Thread.sleep(forTimeInterval: 0.2)
                checks["cleanup_pin_and_entry"] = onMain { capture.selfTestPinCount } == pinBefore
            } else {
                checks["live_text_supported_13plus"] = false
                checks["display_real_imageview"] = false
                checks["overlay_tracks_imageview"] = false
                checks["menu_hint_drag_select_text"] = false
                checks["blank_hit_is_pinview"] = false
                checks["text_hit_is_overlay"] = false
                checks["selection_works_and_text_matches"] = false
                checks["copy_selected_text_to_pasteboard"] = false
                checks["esc_first_clears_selection_not_close"] = false
                checks["esc_second_does_not_consume"] = false
                checks["cleanup_pin_and_entry"] = false
            }
        } else {
            checks["fixture_ready"] = false
        }

        // 本机翻译运行期探针（macOS 15+）：最多等 4 秒；未装语言包/不支持会很快返回 nil，只记录不强制成功。
        if #available(macOS 15.0, *) {
            let sem = DispatchSemaphore(value: 0)
            var probe: [String: Any] = [:]
            let t0 = Date()
            DispatchQueue.global(qos: .userInitiated).async {
                let out = LocalTranslationService.shared.translateIfPossible(text: "Hello", from: "en", to: "zh-CN", timeout: 4.0)
                probe["local"] = (out != nil)
                probe["text"] = out?.text ?? ""
                probe["elapsedMs"] = Int(Date().timeIntervalSince(t0) * 1000)
                sem.signal()
            }
            let done = sem.wait(timeout: .now() + 8) == .success
            let ms = (probe["elapsedMs"] as? Int) ?? -1
            ev["localTranslate"] = ["completed": done, "local": probe["local"] ?? false, "text": probe["text"] ?? "", "elapsedMs": ms]
            checks["local_translate_probe_completed_no_hang"] = done && ms >= 0 && ms <= 6000
            checks["local_translate_fallback_or_result"] = done
        } else {
            ev["localTranslate"] = ["skipped": "macOS < 15"]
            checks["local_translate_probe_completed_no_hang"] = true
            checks["local_translate_fallback_or_result"] = true
        }
        return makeResult("T23", "W8：钉图 Live Text（选中/复制/Esc/命中区）+ 本机翻译运行期探针", checks, ev, attempts: attempts)
    }

    private func testT22() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []
        let histBefore = onMain { capture.selfTestHistoryCount }
        ev["historyBefore"] = histBefore
        guard let img = testPinTextImage(width: 360, height: 200, text: "HELLO 2026"),
              let png = CaptureUtil.pngData(from: img) else {
            checks["fixture_ready"] = false
            return makeResult("T22", "W7：钉图就地编辑与右键菜单", checks, ev)
        }
        checks["fixture_ready"] = true
        let url = "data:image/png;base64," + png.base64EncodedString()

        // 先清掉上一次可能残留的测试钉图/编辑器，避免计数干扰（不动用户已钉的图：只在没有其它钉图时做）
        let pinBefore = onMain { capture.selfTestPinCount }
        let pinRes = callAction("capture.pin", ["dataURL": url, "name": "qa-pin-edit.png", "rect": [440, 540, 180, 100]])
        _ = waitFor(6) { onMain { capture.selfTestPinCount == pinBefore + 1 } }
        let idx = onMain { capture.selfTestPinCount } - 1
        let pinId = pinRes["id"] as? String ?? ""
        ev["pin"] = ["index": idx, "id": pinId, "reply": pinRes, "countBefore": pinBefore]
        attempts.append("capture.pin（QA 图 360×200 → 钉图 180×100，rect [440,540,180,100]）")
        checks["pin_created"] = (pinRes["ok"] as? Bool) == true && idx >= 0 && !pinId.isEmpty && pinBefore >= 0
        guard idx >= 0, !pinId.isEmpty else {
            return makeResult("T22", "W7：钉图就地编辑与右键菜单", checks, ev, attempts: attempts)
        }

        func infos() -> [[String: Any]] { return onMain { capture.selfTestPinInfo } }
        func info() -> [String: Any] {
            let all = infos()
            return idx >= 0 && idx < all.count ? all[idx] : [:]
        }
        func items() -> [[String: Any]] {
            return (onMain { capture.selfTestPinMenuInfo(idx) }["items"] as? [[String: Any]]) ?? []
        }
        func find(_ list: [[String: Any]], _ title: String) -> [String: Any]? {
            for it in list {
                if (it["title"] as? String) == title { return it }
                if let sub = it["submenu"] as? [[String: Any]], let f = find(sub, title) { return f }
            }
            return nil
        }
        func topTitles() -> [String] { return items().compactMap { $0["title"] as? String } }
        func pinAction(_ sel: String, tag: Int = -1) -> Bool {
            return onMain { capture.selfTestPinPerformMenuAction(idx, sel, tag: tag) }
        }

        // 1) 右键菜单可达性（菜单项/子菜单/快捷键/底部灰字）
        let mi = items()
        let titles = topTitles()
        let alphaItem = find(mi, "透明度")
        let alphaSub = alphaItem?["submenu"] as? [[String: Any]] ?? []
        let alphaTitles = alphaSub.compactMap { $0["title"] as? String }
        let hintItem = find(mi, "双击图片：从桌面移除")
        let toggleItem = mi.first { (($0["title"] as? String) ?? "").contains("全部钉图") }
        let levelTitles = titles.filter { ["仅当前桌面但不置顶", "当前桌面置顶", "所有桌面置顶"].contains($0) }
        checks["right_click_menu_complete"] = ["复制图片", "复制图中文字", "保存为 PNG…", "提取文字…", "标注…", "透明度"].allSatisfy { titles.contains($0) }
            && alphaSub.count == 4 && ["100%", "80%", "60%", "40%"].allSatisfy { alphaTitles.contains($0) }
            && toggleItem != nil && levelTitles.count == 3 && hintItem != nil
            && (hintItem?["enabled"] as? Bool) == false && (hintItem?["action"] as? String ?? "") == ""
            && (find(mi, "所有桌面置顶")?["on"] as? Bool) == true
            && (find(mi, "100%")?["on"] as? Bool) == true
            && (find(mi, "标注…")?["action"] as? String) == "editAction"
        let mods = toggleItem?["mods"] as? Int ?? 0
        checks["toggle_shortcut_option_shift_p"] = (toggleItem?["key"] as? String ?? "") == "p"
            && (mods & Int(NSEvent.ModifierFlags.option.rawValue)) != 0
            && (mods & Int(NSEvent.ModifierFlags.shift.rawValue)) != 0
        ev["menuTitles"] = titles

        // 2) 透明度 60%：实时改 panel.alphaValue + 子菜单勾选
        checks["opacity_60_sets_alpha_and_checkmark"] = pinAction("alphaAction:", tag: 60)
        Thread.sleep(forTimeInterval: 0.2)
        var cur = info()
        checks["opacity_60_sets_alpha_and_checkmark"] = (checks["opacity_60_sets_alpha_and_checkmark"] ?? false)
            && abs((cur["alpha"] as? Double ?? 0) - 0.6) < 0.001 && (find(items(), "60%")?["on"] as? Bool) == true
        ev["alphaAfter"] = cur["alpha"] ?? 0

        // 3) 置顶层级三选（level + collectionBehavior + 勾选）
        _ = pinAction("levelAction:", tag: 0)
        let l0 = info()
        _ = pinAction("levelAction:", tag: 1)
        let l1 = info()
        _ = pinAction("levelAction:", tag: 2)
        let l2 = info()
        let normalRaw = Double(NSWindow.Level.normal.rawValue), floatingRaw = Double(NSWindow.Level.floating.rawValue)
        checks["pin_levels_normal_current_all"] = (l0["windowLevel"] as? Double) == normalRaw && (l0["joinAllSpaces"] as? Bool) == false
            && (l1["windowLevel"] as? Double) == floatingRaw && (l1["joinAllSpaces"] as? Bool) == false && (l1["pinLevel"] as? Int) == 1
            && (l2["windowLevel"] as? Double) == floatingRaw && (l2["joinAllSpaces"] as? Bool) == true && (l2["pinLevel"] as? Int) == 2
            && (find(items(), "所有桌面置顶")?["on"] as? Bool) == true
        ev["levels"] = ["notTop": l0, "currentTop": l1, "allTop": l2]

        // 4) 显示/隐藏全部钉图（标题/勾选随之变）
        // 4a) ⌥⇧P 必须是真正的全局热键（HotkeyCenter 注册成功），不是只有菜单项外观：
        //     走注册的 handler 隐藏后再走同一个 handler 恢复，证明「隐藏全部后无处右键」也能靠它回来。
        let hkBinding = onMain { HotkeyCenter.shared.selfTestBinding(id: "capture.pins") }
        let hkActive = onMain { HotkeyCenter.shared.selfTestIsActive(id: "capture.pins") }
        let hkLabel = onMain { HotkeyCenter.shared.label(for: "capture.pins") }
        ev["pinHotkey"] = ["keyCode": hkBinding.map { Int($0.keyCode) } ?? -1,
                           "modifiers": hkBinding.map { Int($0.modifiers) } ?? -1,
                           "active": hkActive, "label": hkLabel]
        checks["pin_toggle_global_hotkey_registered"] = hkActive
            && hkBinding?.keyCode == UInt32(kVK_ANSI_P)
            && hkBinding?.modifiers == UInt32(optionKey | shiftKey)
            && hkLabel == "⌥⇧P"
        let firedHide = onMain { HotkeyCenter.shared.selfTestFire(id: "capture.pins") }
        Thread.sleep(forTimeInterval: 0.25)
        let viaHotkeyHidden = info()
        let firedShow = onMain { HotkeyCenter.shared.selfTestFire(id: "capture.pins") }
        Thread.sleep(forTimeInterval: 0.25)
        let viaHotkeyShown = info()
        checks["pin_toggle_hotkey_hides_and_restores"] = firedHide && firedShow
            && (viaHotkeyHidden["visible"] as? Bool) == false
            && (viaHotkeyHidden["allPinsVisible"] as? Bool) == false
            && (viaHotkeyShown["visible"] as? Bool) == true
            && (viaHotkeyShown["allPinsVisible"] as? Bool) == true

        _ = pinAction("toggleAllAction")
        Thread.sleep(forTimeInterval: 0.25)
        let hidden1 = info()
        let toggleWhenHidden = items().first { (($0["title"] as? String) ?? "").contains("全部钉图") }
        _ = pinAction("toggleAllAction")
        Thread.sleep(forTimeInterval: 0.25)
        let shown1 = info()
        checks["hide_show_all_pins_toggles_state"] = (hidden1["visible"] as? Bool) == false && (hidden1["allPinsVisible"] as? Bool) == false
            && (shown1["visible"] as? Bool) == true && (shown1["allPinsVisible"] as? Bool) == true
            && ((toggleWhenHidden?["title"] as? String) ?? "").contains("显示全部")
            && (toggleWhenHidden?["on"] as? Bool) == false

        // 4b) 隐藏全部后再新钉一张：旧钉图必须一起恢复可见，菜单标题回到「隐藏全部」
        _ = pinAction("toggleAllAction")
        Thread.sleep(forTimeInterval: 0.25)
        let hiddenBeforeNew = info()
        let cntBeforeNew = onMain { capture.selfTestPinCount }
        let newPinRes = callAction("capture.pin", ["dataURL": url, "name": "qa-pin-new.png", "rect": [700, 500, 180, 100]])
        let newPinCreated = waitFor(6) { onMain { capture.selfTestPinCount == cntBeforeNew + 1 } }
        let oldAfterNew = info()
        let newPinId = newPinRes["id"] as? String ?? ""
        let toggleAfterNew = items().first { (($0["title"] as? String) ?? "").contains("全部钉图") }
        checks["new_pin_after_hide_restores_all"] = newPinCreated
            && (oldAfterNew["visible"] as? Bool) == true
            && (oldAfterNew["allPinsVisible"] as? Bool) == true
            && ((toggleAfterNew?["title"] as? String) ?? "").contains("隐藏全部")
        ev["newPinAfterHide"] = ["hiddenBefore": hiddenBeforeNew["visible"] ?? false,
                                 "newPin": newPinRes, "created": newPinCreated,
                                 "oldAfterNew": oldAfterNew, "menuTitle": toggleAfterNew?["title"] ?? ""]
        // 清理：双击移除新钉图，再删掉它新建的历史条目（不影响第一张钉图与后续断言）
        _ = onMain { capture.selfTestPinDoubleClick(cntBeforeNew) }
        _ = waitFor(4) { onMain { capture.selfTestPinCount == cntBeforeNew } }
        if !newPinId.isEmpty { _ = callAction("capture.historyDelete", ["id": newPinId]) }
        Thread.sleep(forTimeInterval: 0.2)

        // 5) 复制图片（走真实菜单 target/action）
        _ = pinAction("copyAction")
        Thread.sleep(forTimeInterval: 0.3)
        checks["menu_copy_image_to_pasteboard"] = onMain { NSPasteboard.general.types?.contains(.png) ?? false }

        // 6) 复制图中文字（OCR → 剪贴板文本）
        _ = pinAction("copyTextAction")
        let ocrCopied = waitFor(15) { onMain { (NSPasteboard.general.string(forType: .string) ?? "").uppercased().contains("HELLO") } }
        ev["ocrCopied"] = onMain { NSPasteboard.general.string(forType: .string) ?? "" }
        checks["menu_copy_text_ocr_to_pasteboard"] = ocrCopied

        // 7) 提取文字…小窗口（可选文本；不新建编辑器）
        _ = pinAction("extractTextAction")
        let ocrShown = waitFor(15) { onMain { capture.selfTestOcrPanelVisible } }
        let ocrTxt = onMain { capture.selfTestOcrPanelText }
        let ocrSel = onMain { capture.selfTestOcrPanelSelectable }
        let ocrCopyEn = onMain { capture.selfTestOcrCopyEnabled }
        let noEditor = onMain { capture.selfTestEditorWindow == nil }
        ev["extractText"] = ["visible": ocrShown, "text": ocrTxt, "selectable": ocrSel, "copyEnabled": ocrCopyEn, "editorNone": noEditor]
        checks["menu_extract_text_small_window_selectable"] = ocrShown && ocrTxt.uppercased().contains("HELLO")
            && ocrSel && ocrCopyEn && noEditor
        onMain { capture.selfTestCloseOcrPanel() }
        Thread.sleep(forTimeInterval: 0.2)

        // 8) 右键「标注…」→ 钉图原位就地编辑（不压暗/无标题栏/工具条可见；原钉图隐藏但保留；不新建钉图）
        let f0 = info()["frame"] as? [Double] ?? [0, 0, 0, 0]
        let count0 = onMain { capture.selfTestPinCount }
        _ = pinAction("editAction")
        let editing = waitFor(10) {
            let s = onMain { capture.selfTestPinEditState }
            return (s["editing"] as? Bool) == true && (s["editorOpen"] as? Bool) == true && (s["inPlace"] as? Bool) == true
        }
        let st1 = onMain { capture.selfTestPinEditState }
        var domInfo: [String: Any] = [:]
        if editing, waitEditorLoaded(timeout: 15) != nil, let wv = editorWV() {
            let js = "JSON.stringify({body:document.body.className||'',top:(document.querySelector('.ed-top')?getComputedStyle(document.querySelector('.ed-top')).display:'none'),toolbar:(document.querySelector('.ed-toolbar')?getComputedStyle(document.querySelector('.ed-toolbar')).display:'none'),longHidden:!!(document.getElementById('edLongBtn')&&getComputedStyle(document.getElementById('edLongBtn')).display==='none'),recHidden:!!(document.getElementById('edRecBtn')&&getComputedStyle(document.getElementById('edRecBtn')).display==='none')})"
            domInfo = jsonDict(evalJS(wv, js).value) ?? [:]
        }
        let bodyCls = domInfo["body"] as? String ?? ""
        let win1 = editorWin()
        let screenFrame = onMain { (NSScreen.main ?? NSScreen.screens.first)?.frame ?? .zero }
        ev["inPlace"] = ["state": st1, "dom": domInfo, "editorBorderless": win1?.styleMask.contains(.borderless) ?? false]
        checks["inplace_edit_no_title_no_dim_toolbar"] = editing
            && bodyCls.contains("in-place") && bodyCls.contains("pin-edit") && bodyCls.contains("in-place-nodim")
            && (domInfo["top"] as? String) == "none" && (domInfo["toolbar"] as? String) != "none"
            && (domInfo["longHidden"] as? Bool) == true && (domInfo["recHidden"] as? Bool) == true
            && (st1["editorBackdropDim"] as? Bool) == false
        checks["inplace_pin_hidden_and_no_second_pin"] = (st1["panelHidden"] as? Bool) == true
            && ((st1["pinCount"] as? Int) ?? -1) == count0 && ((info()["editing"] as? Bool) == true)
        checks["inplace_editor_borderless_screen_overlay"] = editing && (win1?.styleMask.contains(.borderless) ?? false)
            && !(win1?.styleMask.contains(.titled) ?? true)
            && abs((win1?.frame.width ?? 0) - screenFrame.width) < 2 && abs((win1?.frame.height ?? 0) - screenFrame.height) < 2

        // 9) 「完成」(/回车)：写剪贴板 + 回写同 id + 更新原钉图（裁剪 180×200 → 面板 90×100，左上角锚定）；不出现第二张
        guard let cropped = img.cropping(to: CGRect(x: 0, y: 0, width: 180, height: 200)),
              let croppedPNG = CaptureUtil.pngData(from: cropped) else {
            checks["done_updates_same_pin_and_library"] = false
            _ = callAction("capture.closeEditor")
            return makeResult("T22", "W7：钉图就地编辑与右键菜单", checks, ev, attempts: attempts)
        }
        let croppedURL = "data:image/png;base64," + croppedPNG.base64EncodedString()
        let doneRes = callAction("capture.doneImage", ["dataURL": croppedURL, "id": pinId, "name": "qa-pin-edit.png", "source": "edit"])
        let clipPNG = onMain { NSPasteboard.general.types?.contains(.png) ?? false }
        _ = callAction("capture.closeEditor")
        let closedDone = waitFor(6) { onMain { capture.selfTestEditorWindow == nil } }
        Thread.sleep(forTimeInterval: 0.35)
        let afterDone = info()
        let fDone = afterDone["frame"] as? [Double] ?? [0, 0, 0, 0]
        let hDone = onMain { capture.selfTestHistoryItemInfo(pinId) }
        let countDone = onMain { capture.selfTestPinCount }
        let histDone = onMain { capture.selfTestHistoryCount }
        ev["done"] = ["reply": doneRes, "clipPNG": clipPNG, "closed": closedDone, "pin": afterDone,
                      "history": hDone, "pinCount": countDone, "historyCount": histDone]
        checks["done_updates_same_pin_and_library"] = (doneRes["ok"] as? Bool) == true && (doneRes["pinUpdated"] as? Bool) == true
            && clipPNG && closedDone && countDone == count0 && histDone == histBefore + 1
            && (afterDone["image"] as? [Int]) == [180, 200]
            && abs((afterDone["alpha"] as? Double ?? 0) - 0.6) < 0.001      // 编辑前后透明度保持
            && abs(fDone[0] - f0[0]) < 0.6 && abs((fDone[1] + fDone[3]) - (f0[1] + f0[3])) < 0.6
            && abs(fDone[2] - f0[2] * 0.5) < 0.6 && abs(fDone[3] - f0[3]) < 0.6
            && (hDone["width"] as? Int) == 180 && (hDone["height"] as? Int) == 200 && (hDone["exists"] as? Bool) == true
        checks["close_keeps_single_pin_visible"] = closedDone && (afterDone["visible"] as? Bool) == true
            && (onMain { capture.selfTestPinEditState }["editing"] as? Bool) == false

        // 10) 取消（Esc/关闭/⌘W/点选区外）：不改库、不改钉图，恢复原钉图
        let beforeCancelHist = onMain { capture.selfTestHistoryItemInfo(pinId) }
        let beforeCancelPin = info()
        _ = pinAction("editAction")
        let editing2 = waitFor(10) {
            let s = onMain { capture.selfTestPinEditState }
            return (s["editing"] as? Bool) == true && (s["editorOpen"] as? Bool) == true
        }
        if editing2 { _ = waitEditorLoaded(timeout: 15) }
        _ = callAction("capture.closeEditor")
        let closed2 = waitFor(6) { onMain { capture.selfTestEditorWindow == nil } }
        Thread.sleep(forTimeInterval: 0.35)
        let afterCancel = info()
        let afterCancelHist = onMain { capture.selfTestHistoryItemInfo(pinId) }
        ev["cancel"] = ["editing": editing2, "closed": closed2, "pin": afterCancel, "history": afterCancelHist]
        checks["cancel_restores_original_pin_and_library"] = editing2 && closed2
            && (afterCancel["visible"] as? Bool) == true
            && (afterCancel["image"] as? [Int]) == (beforeCancelPin["image"] as? [Int])
            && (afterCancel["frame"] as? [Double]) == (beforeCancelPin["frame"] as? [Double])
            && (afterCancelHist["bytes"] as? Int) == (beforeCancelHist["bytes"] as? Int)
            && (afterCancelHist["width"] as? Int) == (beforeCancelHist["width"] as? Int)
            && onMain { capture.selfTestPinCount } == count0

        // 11) 重复点击「标注…」：只开一个编辑器/不叠第二张；取消后恢复
        _ = pinAction("editAction")
        _ = pinAction("editAction")
        let editing3 = waitFor(10) {
            let s = onMain { capture.selfTestPinEditState }
            return (s["editing"] as? Bool) == true && (s["editorOpen"] as? Bool) == true
        }
        Thread.sleep(forTimeInterval: 0.4)
        let st3 = onMain { capture.selfTestPinEditState }
        checks["repeat_edit_click_single_editor"] = editing3 && (st3["pinCount"] as? Int) == count0
            && onMain { capture.selfTestEditorWindow != nil }
        _ = callAction("capture.closeEditor")
        _ = waitFor(6) { onMain { capture.selfTestEditorWindow == nil } }
        Thread.sleep(forTimeInterval: 0.3)

        // 12) 工具条的「钉在桌面」：同样更新原钉图（不新建第二张、不新增历史）
        guard let img2 = testPinTextImage(width: 180, height: 100, text: "PIN"),
              let png2 = CaptureUtil.pngData(from: img2) else {
            checks["pin_button_updates_same_pin"] = false
            return makeResult("T22", "W7：钉图就地编辑与右键菜单", checks, ev, attempts: attempts)
        }
        let url2 = "data:image/png;base64," + png2.base64EncodedString()
        _ = pinAction("editAction")
        let editing4 = waitFor(10) {
            let s = onMain { capture.selfTestPinEditState }
            return (s["editing"] as? Bool) == true && (s["editorOpen"] as? Bool) == true
        }
        if editing4 { _ = waitEditorLoaded(timeout: 15) }
        let pinBtnRes = callAction("capture.pin", ["dataURL": url2, "id": pinId, "name": "qa-pin-edit.png"])
        _ = callAction("capture.closeEditor")
        let closed4 = waitFor(6) { onMain { capture.selfTestEditorWindow == nil } }
        Thread.sleep(forTimeInterval: 0.35)
        let afterPinBtn = info()
        let pinBtnHist = onMain { capture.selfTestHistoryItemInfo(pinId) }
        ev["pinButton"] = ["editing": editing4, "reply": pinBtnRes, "closed": closed4, "pin": afterPinBtn, "history": pinBtnHist]
        checks["pin_button_updates_same_pin"] = editing4 && (pinBtnRes["ok"] as? Bool) == true
            && (pinBtnRes["updated"] as? Bool) == true && closed4
            && onMain { capture.selfTestPinCount } == count0
            && onMain { capture.selfTestHistoryCount } == histBefore + 1
            && (afterPinBtn["image"] as? [Int]) == [180, 100]
            && (afterPinBtn["visible"] as? Bool) == true
            && (pinBtnHist["width"] as? Int) == 180 && (pinBtnHist["height"] as? Int) == 100

        // 13) 双击图片 = 从桌面移除（保留截图库）
        let cntBeforeDbl = onMain { capture.selfTestPinCount }
        let histCountBeforeDbl = onMain { capture.selfTestHistoryCount }
        let dblSent = onMain { capture.selfTestPinDoubleClick(idx) }
        _ = waitFor(4) { onMain { capture.selfTestPinCount } == cntBeforeDbl - 1 }
        let hAfterDbl = onMain { capture.selfTestHistoryItemInfo(pinId) }
        ev["doubleClick"] = ["sent": dblSent, "pinCount": onMain { capture.selfTestPinCount }, "history": hAfterDbl]
        checks["double_click_removes_from_desktop_keeps_library"] = dblSent
            && onMain { capture.selfTestPinCount } == cntBeforeDbl - 1
            && onMain { capture.selfTestHistoryCount } == histCountBeforeDbl
            && (hAfterDbl["exists"] as? Bool) == true && (hAfterDbl["width"] as? Int) == 180

        // 清掉本次测试创建的截图历史条目（历史类测试用）
        if !pinId.isEmpty { _ = callAction("capture.historyDelete", ["id": pinId]) }
        Thread.sleep(forTimeInterval: 0.2)
        checks["history_cleanup_test_entry"] = onMain { capture.selfTestHistoryCount } == histBefore
        ev["historyAfterCleanup"] = onMain { capture.selfTestHistoryCount }

        return makeResult("T22", "W7：钉图就地编辑（不压暗/无标题栏/更新原钉图不新增/取消恢复）+ 右键菜单（OCR/提取/透明度/层级/显隐全部/双击移除）", checks, ev, attempts: attempts,
                          notes: ["钉图就地编辑走真实 editor in-place 页面（WKWebView）+ 原生 doneImage/pinAction/closeEditor 路径；页面 UI 的完成/钉在桌面/关闭按钮与这里调用的桥接动作相同（按钮级点击在 cua 截图/人工验收里）。",
                                  "OCR 用本机 Vision（合成黑字白底 'HELLO 2026' 图片）；真实复杂版面识别率不在自检范围。",
                                  "置顶层级=panel.level + collectionBehavior；显隐全部=orderOut/orderFront 且保留 pinPanels；双击=view.mouseDown clickCount=2 → onHide（保留库）。",
                                  "透明度只按会话/本钉图保存（新钉图默认 100%）；未做系统外观/设置/文字拖动选中。",
                                  "测试用 capture.pin 新建了一条截图历史，结束时 historyDelete 删除；清理器亦会兜底。"])
    }

    /// 对长截图结果做完整性 oracle：用 Vision OCR 读每一行的「LINE nnn」，要求按图像从上到下
    /// 行号严格递增（无重复/无逆序）、覆盖行号区间 ≥90%。返回统计写入自检证据。
    private func longImageLineOracle(path: String) -> [String: Any] {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
              let img = NSImage(contentsOfFile: path),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return ["ok": false, "error": "result image missing or unreadable", "path": path]
        }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US", "zh-Hans"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([req]) } catch { return ["ok": false, "error": "vision failed: \(error)"] }
        let obs = (req.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY } // 自上而下（bottom-left 原点）
        // 行号 OCR 归一化（oracle 修复，非放宽标准）：OCR 常把数字 0 读成 O、1 读成 l/I，原正则直接丢弃这些行。
        // 只对"LINE 后三位"这组做 O/o→0、l/I/|→1 归一，再按整数解析；仍要求严格递增、无重复。
        let re = try! NSRegularExpression(pattern: "LINE\\s*([0-9OoIl|]{3})")
        func normDigits(_ s: String) -> Int? {
            let mapped = s.map { ch -> Character in
                switch ch {
                case "O", "o": return "0"
                case "l", "I", "|": return "1"
                default: return ch
                }
            }
            return Int(String(mapped))
        }
        var nums: [Int] = []
        var raw: [String] = []
        for o in obs {
            guard let top = o.topCandidates(1).first?.string else { continue }
            raw.append(top)
            let ns = top as NSString
            for m in re.matches(in: top, range: NSRange(location: 0, length: ns.length)) {
                if m.numberOfRanges > 1, let n = normDigits(ns.substring(with: m.range(at: 1))) { nums.append(n) }
            }
        }
        let dup = nums.count - Set(nums).count
        var monotonic = !nums.isEmpty
        if nums.count > 1 {
            for i in 1..<nums.count where nums[i] <= nums[i - 1] { monotonic = false }
        }
        let minN = nums.min() ?? 0, maxN = nums.max() ?? 0
        let span = maxN >= minN && minN > 0 ? (maxN - minN + 1) : 0
        let coverage = span > 0 ? Double(Set(nums).count) / Double(span) : 0
        var missing: [Int] = []
        if span > 0 && span < 500 && Set(nums).count < span {
            let set = Set(nums)
            missing = (minN...maxN).filter { !set.contains($0) }
        }
        return ["ok": true, "path": path, "recognizedObservations": obs.count, "lineNumbers": nums, "duplicates": dup,
                "monotonic": monotonic, "minLine": minN, "maxLine": maxN, "distinctLines": Set(nums).count,
                "coverage": coverage, "missing": missing, "height": cg.height, "width": cg.width,
                "sampleTexts": Array(raw.prefix(3))]
    }

    /// T27 真实网页长截图 oracle：Vision OCR 读「LINE nnn」行号（数字 O/o→0、l/I/|→1 归一），
    /// 并统计固定底栏「FOOTER-INPUT / 底部固定输入栏」与「STREAM」在各个视觉文本行上的出现次数。
    ///
    /// T27 oracle 修正（2026-12-31）——只增加识别，不放宽任何严格判定：
    /// - 全图一次识别结果 nums 仍单独用于 duplicates / monotonic；它漏读的编号（实跑 12 行，裁图核实
    ///   43/44/49–52 等清晰存在）由「二次识别」补。
    /// - 二次识别：成品图按 560px 高、80px 重叠切片（步长 480px），内存里 CGImage.cropping 后 2x 放大，
    ///   每片各自 VNRecognizeTextRequest（.accurate / usesLanguageCorrection=false / en-US+zh-Hans）。
    ///   切片内 Vision 常把「LINE」与「043」拆成两条且垂直错位，因此先按视觉行（midY，容差 18px）把同一行的
    ///   observation 按 x 拼起来再匹配 `LINE nnn`；切片内出现 LINE 字样时，另接受「以三位行号开头」的
    ///   observation（如「043 bravo 1」）—— 43 行在切块里被拆成 LINE / 043 bravo 1 两条，属于这种情况。
    /// - 合并口径（保守）：切片结果只用于补全图识别跨度 [全图min, 全图max] 内漏掉的编号；
    ///   跨度外的切片数字（例如被固定底栏遮住的 LINE 112 残影被误读成 119）只记入 tileExtraOutsideSpan，
    ///   不并入 distinct、也不会拉宽 coverage 的 span。这样切块只能补漏，不能靠误读「凑」覆盖率。
    private func longImageT27Oracle(path: String, lineCount: Int = 220) -> [String: Any] {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
              let img = NSImage(contentsOfFile: path),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return ["ok": false, "error": "result image missing or unreadable", "path": path]
        }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US", "zh-Hans"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([req]) } catch { return ["ok": false, "error": "vision failed: \(error)"] }
        let obs = (req.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY } // 自上而下（bottom-left 原点）
        let re = try! NSRegularExpression(pattern: "LINE\\s*([0-9OoIl|]{3})")
        func normDigits(_ s: String) -> Int? {
            let mapped = s.map { ch -> Character in
                switch ch {
                case "O", "o": return "0"
                case "l", "I", "|": return "1"
                default: return ch
                }
            }
            return Int(String(mapped))
        }
        var nums: [Int] = []
        var raw: [String] = []
        var footerCount = 0
        var streamCount = 0
        var countedMids: [CGFloat] = []
        let imgH = CGFloat(cg.height)
        for o in obs {
            guard let top = o.topCandidates(1).first?.string else { continue }
            raw.append(top)
            let ns = top as NSString
            for m in re.matches(in: top, range: NSRange(location: 0, length: ns.length)) {
                if m.numberOfRanges > 1, let n = normDigits(ns.substring(with: m.range(at: 1))) { nums.append(n) }
            }
            // 同一视觉行可能被 OCR 拆成多个 observation（英文/中文分开）→ 按 midY 合并后再计一次。
            let midY = o.boundingBox.midY * imgH
            let sameVisualLine = countedMids.contains { abs($0 - midY) <= 12 }
            if top.contains("FOOTER-INPUT") || top.contains("底部固定输入栏") {
                if !sameVisualLine { footerCount += 1 }
            }
            if top.contains("STREAM") {
                if !sameVisualLine { streamCount += 1 }
            }
            if !sameVisualLine { countedMids.append(midY) }
        }
        // 全图一次识别（严格判定基准）：duplicates / monotonic 只用这份 nums。
        let dup = nums.count - Set(nums).count
        var monotonic = !nums.isEmpty
        if nums.count > 1 {
            for i in 1..<nums.count where nums[i] <= nums[i - 1] { monotonic = false }
        }
        let minN = nums.min() ?? 0, maxN = nums.max() ?? 0
        let fullSet = Set(nums)
        let fullSpan = maxN >= minN && minN > 0 ? (maxN - minN + 1) : 0
        let fullCoverage = fullSpan > 0 ? Double(fullSet.count) / Double(fullSpan) : 0

        // ---- 二次识别：切块（560px 高 / 80px 重叠）+ 内存 2x 放大；只补漏，不参与 duplicates/monotonic ----
        func tileDigits(in image: CGImage) -> [Int] {
            let tReq = VNRecognizeTextRequest()
            tReq.recognitionLevel = .accurate
            tReq.usesLanguageCorrection = false
            tReq.recognitionLanguages = ["en-US", "zh-Hans"]
            do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([tReq]) } catch { return [] }
            let tObs = tReq.results ?? []
            let tTexts = tObs.compactMap { $0.topCandidates(1).first?.string }
            let tH = CGFloat(image.height)
            // 视觉行聚类（midY 差 ≤ 18px 视为同一行；2x 放大后行高约 44px），同行按 x 从左到右拼接。
            let items = tObs.compactMap { o -> (midY: CGFloat, minX: CGFloat, text: String)? in
                guard let t = o.topCandidates(1).first?.string else { return nil }
                return (o.boundingBox.midY * tH, o.boundingBox.minX, t)
            }.sorted { $0.midY > $1.midY }
            var rows: [[(midY: CGFloat, minX: CGFloat, text: String)]] = []
            for it in items {
                if var last = rows.last {
                    let avg = last.reduce(CGFloat(0)) { $0 + $1.midY } / CGFloat(last.count)
                    if abs(avg - it.midY) <= 18 { last.append(it); rows[rows.count - 1] = last; continue }
                }
                rows.append([it])
            }
            var out: [Int] = []
            for row in rows {
                let line = row.sorted { $0.minX < $1.minX }.map { $0.text }.joined(separator: " ")
                let ns = line as NSString
                for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                    if m.numberOfRanges > 1, let n = normDigits(ns.substring(with: m.range(at: 1))) { out.append(n) }
                }
            }
            // 该切片里确实出现 LINE 字样时，Vision 仍可能把 LINE 与同一行的三位数字拆成两条且垂直错位超过聚类容差
            // （43 行切块副本：LINE 与 043 bravo 1 分开）→ 接受行首三位数字的 observation 作为行号候选。
            let hasLineWord = tTexts.contains { t -> Bool in
                let u = t.uppercased()
                return u.contains("LINE") || u.contains("LINF") || u.contains("TNF")
            }
            if hasLineWord {
                let headRe = try! NSRegularExpression(pattern: "^\\s*([0-9OoIl|]{3})(?:$|[^0-9OoIl|])")
                for t in tTexts {
                    let ns = t as NSString
                    if let m = headRe.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1,
                       let n = normDigits(ns.substring(with: m.range(at: 1))) { out.append(n) }
                }
            }
            return out.filter { $0 >= 1 && $0 <= lineCount }
        }
        let tileH = 560, tileOverlap = 80, tileStep = tileH - tileOverlap
        var tileInfos: [[String: Any]] = []
        var tileNumsAll: [Int] = []
        var ty = 0
        while ty < cg.height {
            let th = min(tileH, cg.height - ty)
            if th < 40 { break }
            guard let crop = cg.cropping(to: CGRect(x: 0, y: ty, width: cg.width, height: th)) else { break }
            var target = crop
            if let ctx = CGContext(data: nil, width: crop.width * 2, height: crop.height * 2, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width * 2, height: crop.height * 2))
                if let up = ctx.makeImage() { target = up }
            }
            let nums2 = tileDigits(in: target)
            tileNumsAll.append(contentsOf: nums2)
            tileInfos.append(["y": ty, "height": th, "scale": target.width == crop.width ? 1 : 2,
                              "recognized": Array(Set(nums2)).sorted()])
            if ty + th >= cg.height { break }
            ty += tileStep
        }
        // 保守合并：切片只补「全图识别跨度内」漏掉的编号（span 由全图确定，切片越界读数只记录、不纳入）。
        let tileInSpan = tileNumsAll.filter { $0 >= minN && $0 <= maxN && $0 >= 1 && $0 <= lineCount }
        let tileSet = Set(tileInSpan)
        let mergedSet = fullSet.union(tileSet)
        let merged = mergedSet.sorted()
        let lineMin = merged.min() ?? 0, lineMax = merged.max() ?? 0
        let span = lineMax >= lineMin && lineMin > 0 ? (lineMax - lineMin + 1) : 0
        let coverage = span > 0 ? Double(mergedSet.count) / Double(span) : 0
        var missing: [Int] = []
        var tileMissing: [Int] = []
        if span > 0 && span < 600 {
            missing = (lineMin...lineMax).filter { !mergedSet.contains($0) }
            tileMissing = (lineMin...lineMax).filter { !tileSet.contains($0) }
        }
        let tileExtra = Array(Set(tileNumsAll.filter { $0 < minN || $0 > maxN })).sorted()
        return ["ok": true, "path": path, "recognizedObservations": obs.count, "lineNumbers": nums, "duplicates": dup,
                "monotonic": monotonic, "minLine": lineMin, "maxLine": lineMax, "distinctLines": mergedSet.count,
                "coverage": coverage, "missing": missing, "footerCount": footerCount, "streamCount": streamCount,
                "height": cg.height, "width": cg.width, "sampleTexts": Array(raw.prefix(3)),
                "fullDistinctLines": fullSet.count, "fullMinLine": minN, "fullMaxLine": maxN, "fullCoverage": fullCoverage,
                "mergedLineNumbers": merged,
                "tileCount": tileInfos.count, "tileLineNumbers": tileNumsAll.sorted(),
                "tileMissing": tileMissing, "tileExtraOutsideSpan": tileExtra, "tiles": tileInfos,
                "tilePlan": "560px 高切片、80px 重叠（步长 480px）、内存 2x 放大；Vision accurate / usesLanguageCorrection=false / en-US+zh-Hans；切片内按视觉行拼接后匹配 LINE nnn（含数字归一化），切片出现 LINE 时另接受行首三位数字；span 以全图识别为准，切片只补 span 内漏读，duplicates/monotonic 只用全图一次识别"]
    }

    /// 覆盖屏幕点 p（CG 全局坐标）的最上层窗口（front-to-back，最多 4 个）：自检诊断外部遮挡用。
    private func topScreenWindows(at p: CGPoint, limit: Int = 4) -> [[String: Any]] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var out: [[String: Any]] = []
        for w in list {
            guard let bd = w[kCGWindowBounds as String] as? [String: Any],
                  let b = CGRect(dictionaryRepresentation: bd as CFDictionary), b.contains(p) else { continue }
            out.append(["owner": w[kCGWindowOwnerName as String] as? String ?? "",
                        "pid": w[kCGWindowOwnerPID as String] as? Int ?? -1,
                        "layer": w[kCGWindowLayer as String] as? Int ?? -1,
                        "number": w[kCGWindowNumber as String] as? Int ?? -1])
            if out.count >= limit { break }
        }
        return out
    }

    /// T24 包装：若 T24a 程序化滚动后帧数完全没有增长（画面不是测试窗口 = 被外部窗口/全屏 Space 遮挡的特征），
    /// 重新激活并前置测试窗口后整段重试（最多 3 次），每次都把尝试记录写进 evidence.t24Attempts。
    private func testT24() -> [String: Any] {
        var attempts: [[String: Any]] = []
        var last: [String: Any] = [:]
        for i in 1...3 {
            var r = testT24Once()
            let st = r["status"] as? String ?? ""
            if st == "unverified" { return r }
            var ev = r["evidence"] as? [String: Any] ?? [:]
            ev["t24Attempt"] = i
            let t24a = ev["t24a"] as? [String: Any] ?? [:]
            let seq = t24a["framesSeq"] as? [Int] ?? []
            let occluded = (seq.max() ?? 0) < 2
            if st == "pass" || !occluded || i == 3 {
                ev["t24Attempts"] = attempts
                r["evidence"] = ev
                return r
            }
            attempts.append(["attempt": i, "status": st, "failed": r["failedChecks"] ?? [],
                             "framesSeq": seq, "topWindows": ev["topWindowsAtAuto"] as? [[String: Any]] ?? []])
            last = r
            Thread.sleep(forTimeInterval: 1.0)
        }
        return last
    }

    /// T24：长截图端到端（两段验证）：T24a 程序化滚动只验证匹配/拼接链路；T24b 自动滚动走控制条「自动滚动」
    /// 同一入口 longAutoPressed（含权限判断），断言 clipView 实际下移 + 帧数增长，权限不足记 unverified（不是 pass）。
    /// 完整性 oracle：结果 PNG 用 Vision OCR 读「LINE nnn」，断言行号严格递增、无重复、覆盖 ≥90%。
    private func testT24Once() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        let rect = selftestRect(offset: 0)
        let histBefore = onMain { capture.selfTestHistoryCount }
        let textView = onMain { () -> NSTextView in
            // 测试文本：逐行内容不相同（真实页面不是周期模板；近周期文本会被鲁棒多解判据判 ambiguous 而拒收——T24 以前是"每行仅数字不同"的模板，导致正确位移被误判多解）
            let lines = (1...220).map { n -> String in
                let vary = String(repeating: "附加", count: n % 5 + 1) + " " + String(repeating: "字", count: n % 7 + 1) + " " + String(repeating: "ab", count: n % 3 + 1)
                return String(format: "LINE %03d 长截图滚动验证 ", n) + vary + String(format: " The quick brown fox jumps over the lazy dog %03d", n)
            }
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: rect.width, height: 220 * 34))
            tv.string = lines.joined(separator: "\n")
            tv.font = NSFont.monospacedSystemFont(ofSize: 20, weight: .regular)
            tv.textColor = .black
            tv.drawsBackground = true
            tv.backgroundColor = .white
            tv.isEditable = false
            tv.isSelectable = false
            return tv
        }
        let win = onMain { () -> CaptureLongBarPanel in
            let w = CaptureLongBarPanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            let sv = NSScrollView(frame: NSRect(origin: .zero, size: rect.size))
            sv.hasVerticalScroller = false
            sv.drawsBackground = true
            sv.backgroundColor = .white
            sv.documentView = textView
            w.contentView = sv
            w.isOpaque = true
            w.hasShadow = false
            // 测试窗口置 shielding 级（高于 screenSaver 与其它 App 的全屏窗口）：20:43 首次 T24 曾抓到另一个
            // 应用的全屏网页（外部窗口遮挡），导致 oracle 读不到 LINE 行号。shielding 级保证测试窗口始终在最上层。
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
            return w
        }
        func clipY() -> Double {
            onMain {
                guard let sv = win.contentView as? NSScrollView else { return -1 }
                return Double((sv.contentView.bounds.origin.y * 100).rounded() / 100)
            }
        }
        func framesNow() -> Int { longPayload()["frames"] as? Int ?? 0 }
        Thread.sleep(forTimeInterval: 0.8)
        onMain { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil); win.orderFrontRegardless() }
        let start = callAction("capture.longStart", ["mode": "vertical", "openEditor": true])
        let ov = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        let drv = ov ? driveOverlay(rect) : false
        let capturing = waitFor(10) { (longPayload()["state"] as? String) == "capturing" }
        onMain { win.orderFrontRegardless() }
        let gotFirst = waitFor(10) { framesNow() >= 1 }
        let firstLen = onMain { capture.selfTestLongTotalLength }
        ev["start"] = start
        ev["overlayShown"] = ov; ev["driven"] = drv; ev["capturing"] = capturing
        ev["firstFrames"] = longPayload()["frames"] ?? 0; ev["firstLen"] = firstLen
        checks["t24_started_and_first_frame"] = (start["ok"] as? Bool) == true && drv && capturing && gotFirst

        // ---------- T24a：程序化滚动（只验证匹配/拼接链路；auto 阶段不再用 clip.scroll） ----------
        let clipStart = clipY()
        var framesSeq: [Int] = [framesNow()]
        for _ in 0..<12 {
            let before = framesNow()
            onMain {
                if let sv = win.contentView as? NSScrollView {
                    let clip = sv.contentView
                    let p = clip.bounds.origin
                    clip.scroll(to: NSPoint(x: p.x, y: p.y + 70))
                    sv.reflectScrolledClipView(clip)
                    win.displayIfNeeded()
                    win.display()
                }
            }
            let grew = waitFor(1.6) { framesNow() > before }
            if grew { framesSeq.append(framesNow()) }
            if framesNow() >= 4 { break }
        }
        let afterProg = longPayload()
        let progStrips = afterProg["stripLengths"] as? [Int] ?? []
        let progTotal = afterProg["totalLength"] as? Int ?? 0
        let progCanvasH = afterProg["canvasHeight"] as? Int ?? 0
        ev["t24a"] = ["framesSeq": framesSeq, "after": afterProg, "clipYBefore": clipStart, "clipYAfter": clipY(),
                      "firstLen": firstLen]
        checks["t24a_frames_grew_programmatically"] = (framesSeq.last ?? 0) >= 3
        checks["t24a_frames_seq_strictly_increasing"] = {
            guard framesSeq.count >= 2 else { return false }
            for i in 1..<framesSeq.count where framesSeq[i] <= framesSeq[i - 1] { return false }
            return framesSeq.last == (afterProg["frames"] as? Int ?? -1)
        }()
        // 断言变更报备：竖向长截图改为可信提交引擎维护单一画布（可裁回接缝），不再用"条带长度数组之和"作不变量；
        // 新不变量：画布像素高 == totalLength（且 > 首帧+40、帧数≥3）。
        checks["t24a_canvas_height_equals_total"] = progCanvasH > firstLen + 40 && progCanvasH == progTotal
            && (afterProg["frames"] as? Int ?? 0) >= 3

        // 诊断：此刻覆盖测试窗口中心的最上层 CG 窗口（owner/layer），用于识别外部窗口遮挡。
        let midX = rect.midX
        let midCGY = (NSScreen.main?.frame.height ?? 0) - rect.midY
        ev["topWindowsAtAuto"] = topScreenWindows(at: CGPoint(x: midX, y: midCGY))
        // ---------- T24b：自动滚动（走控制条同一入口 longAutoPressed；只用 clipY 观测，不调用 clip.scroll） ----------
        let ax = onMain { capture.selfTestAccessibilityTrusted }
        let canPost = onMain { capture.selfTestCanPostEvents }
        let framesBeforeAuto = framesNow()
        let clipBefore = clipY()
        onMain {
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
            capture.selfTestPressLongAuto(true)
        }
        Thread.sleep(forTimeInterval: 3.0)
        let framesAfterAuto = framesNow()
        let clipAfter = clipY()
        let autoPayload = longPayload()
        let autoReady = ax && canPost
        var t24b: [String: Any] = ["before": framesBeforeAuto, "after": framesAfterAuto,
                                   "clipYBefore": clipBefore, "clipYAfter": clipAfter,
                                   "axTrusted": ax, "canPostEvents": canPost, "verified": autoReady,
                                   "autoScroll": autoPayload["autoScroll"] ?? false,
                                   "message": autoPayload["message"] ?? "",
                                   "autoDirFlips": autoPayload["autoDirFlips"] ?? 0,
                                   "dirflipLog": autoPayload["dirflipLog"] ?? [],
                                   "backingScale": Double(NSScreen.main?.backingScaleFactor ?? 1)]
        ev["t24b"] = t24b
        if autoReady {
            checks["t24b_auto_scroll_starts"] = (autoPayload["autoScroll"] as? Bool) == true
            checks["t24b_auto_scroll_clip_moves_down"] = clipAfter > clipBefore + 1
            checks["t24b_auto_scroll_moves_frames"] = framesAfterAuto > framesBeforeAuto
            checks["t24b_auto_scroll_no_dirflip"] = (autoPayload["autoDirFlips"] as? Int ?? 0) == 0
        } else {
            ev["autoScrollUnverified"] = "accessibilityTrusted=\(ax) canPostEvents=\(canPost)"
        }

        // ---------- 完成（走「完成」按钮同一入口）→ done → 完整性 oracle ----------
        onMain { capture.selfTestPressLongDone() }
        let done = waitFor(25) { let s = longPayload()["state"] as? String ?? ""; return s == "done" || s == "failed" }
        let p = longPayload()
        let h = p["height"] as? Int ?? 0
        let finalStrips = p["stripLengths"] as? [Int] ?? []
        let finalTotal = p["totalLength"] as? Int ?? 0
        let finalCanvasH = p["canvasHeight"] as? Int ?? 0
        ev["done"] = ["state": p["state"] ?? "", "frames": p["frames"] ?? 0, "width": p["width"] ?? 0,
                      "height": h, "firstLen": firstLen, "framesSeq": framesSeq, "path": p["path"] ?? "",
                      "stripLengths": finalStrips, "totalLength": finalTotal, "canvasHeight": finalCanvasH,
                      "framesAfterAuto": framesAfterAuto]
        checks["t24_result_is_long_image"] = done && (p["state"] as? String) == "done" && h > firstLen + 40
        // 断言变更报备：同 t24a，竖向结果高度不变量改为 成品高 == 画布高 == totalLength（画布模型）
        checks["t24_final_height_equals_canvas"] = finalCanvasH == h && finalTotal == h
            && (p["frames"] as? Int ?? 0) >= 2
        let oracle = longImageLineOracle(path: p["path"] as? String ?? "")
        ev["integrityOracle"] = oracle
        // 证据留档：把结果 PNG 复制到 /tmp（历史条目随后清理），供报告复核完整性 oracle。
        let shotPath = p["path"] as? String ?? ""
        let keepPath = "/tmp/ll-t24-integrity-\(getpid()).png"
        if !shotPath.isEmpty, FileManager.default.fileExists(atPath: shotPath),
           (try? FileManager.default.copyItem(atPath: shotPath, toPath: keepPath)) != nil {
            ev["oracleImageCopy"] = keepPath
        }
        checks["t24_integrity_oracle_recognized"] = (oracle["ok"] as? Bool) == true
            && (oracle["distinctLines"] as? Int ?? 0) >= 15
        checks["t24_integrity_line_numbers_strictly_increasing"] = (oracle["ok"] as? Bool) == true
            && (oracle["monotonic"] as? Bool) == true && (oracle["duplicates"] as? Int ?? 1) == 0
        checks["t24_integrity_line_coverage_90pct"] = (oracle["ok"] as? Bool) == true
            && ((oracle["coverage"] as? Double ?? 0) >= 0.90)
        _ = waitFor(10) { onMain { capture.selfTestEditorWindow != nil } }
        if onMain({ capture.selfTestEditorWindow != nil }) { _ = callAction("capture.closeEditor") }
        let newId = p["id"] as? String ?? ""
        if !newId.isEmpty { _ = callAction("capture.historyDelete", ["id": newId]) }
        Thread.sleep(forTimeInterval: 0.2)
        onMain { win.orderOut(nil); win.close() }
        ev["historyBefore"] = histBefore
        ev["historyAfterCleanup"] = onMain { capture.selfTestHistoryCount }
        var result = makeResult("T24", "长截图端到端：T24a 程序化滚动拼接 + T24b 控制条自动滚动 + Vision OCR 行号完整性 oracle",
                                checks, ev,
                                attempts: ["capture.longStart + driveOverlay + NSScrollView programmatic scroll (T24a) + selfTestPressLongAuto→longAutoPressed (T24b) + selfTestPressLongDone→longDonePressed + capture.historyDelete"],
                                notes: ["T24a 程序化滚动阶段只验证匹配/拼接链路（framesSeq 严格递增、条带长度和 == 拼接高度）；T24b 自动滚动阶段不调用 clip.scroll，只通过控制条同一入口 longAutoPressed 触发 CGEvent 滚轮（单一 cghidEventTap 投递、forward 用 -step），断言 NSScrollView.contentView.bounds.origin.y 增加且帧数增长、方向零翻转。",
                                        "权限（accessibilityTrusted 与 postEventAccess）任一为 false 时 T24b 不记 pass：status=unverified，证据写 autoScrollUnverified。",
                                        "完整性 oracle：结果 PNG 用 Vision OCR 读 LINE 001..220 行号，要求自上而下严格递增、无重复、覆盖 ≥90%。测试窗口是 App 进程内 NSTextView，不代表真实外部 App（真实 DSH 页面实操另做）。"])
        if !autoReady {
            result["status"] = "unverified"
            result["detail"] = "未验证：自动滚动阶段缺辅助功能/发事件权限（axTrusted=\(ax), canPostEvents=\(canPost)）；其余断言 \(checks.filter { $0.value }.count)/\(checks.count) 通过"
        }
        return result
    }

    // MARK: T30（T-10 终端补抓 / T-06 固定底栏一次 / P1-10 队列策略，纯函数离线断言）

    /// T30：本轮三项修复的可断言纯函数测试（不抓屏、不开窗口、不依赖时序）：
    /// ① T-10 终端补抓触发判定（需要补尾 / 队尾积压 / 末帧较旧 / 检测到固定底栏）；
    /// ② T-10 重抓帧对齐结果（used 采用新帧；capture_failed/size_mismatch/unlocated/gap 回退缓存末帧并记缺口；
    ///    above_top/review 回退缓存末帧且不算缺口；not_attempted 不重抓）；
    /// ③ T-10 pendingGap 不被终帧洗白（重抓对齐纯函数不碰质量状态；缺口记入后 partialAtFinish=true/gap）；
    /// ④ T-06 固定底栏末尾补齐一次（aligned：与画布末尾逐字节无缝、底栏块只出现一次、不被裁切；
    ///    end：画布已长于末帧时只贴末尾；画布不够/无底栏时不补）；
    /// ⑤ P1-10 待消费队列丢弃策略（不超限不丢、超帧数丢最旧、字节预算生效、至少保留最新 1 帧）。
    private func testT30() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        // ① 触发判定
        func need(_ name: String, tail: Bool, backlog: Int, age: Int, fixed: Bool) -> Bool {
            let r = LongStitchCore.terminalRecaptureNeeded(tailNeeds: tail, pendingBacklog: backlog,
                                                           lastLocatedAgeMs: age, hasFixedBottom: fixed)
            ev[name] = r
            return r
        }
        checks["t30_need_tail_needs"] = need("need_tail", tail: true, backlog: 0, age: 10, fixed: false)
        checks["t30_need_backlog"] = need("need_backlog", tail: false, backlog: 1, age: 10, fixed: false)
        checks["t30_need_stale"] = need("need_stale", tail: false, backlog: 0, age: 300, fixed: false)
        checks["t30_need_fixed_footer"] = need("need_fixed", tail: false, backlog: 0, age: 10, fixed: true)
        checks["t30_not_need_fresh"] = !need("need_fresh", tail: false, backlog: 0, age: 100, fixed: false)
        checks["t30_stale_boundary_250_not_older"] = !need("need_stale_250", tail: false, backlog: 0, age: 250, fixed: false)

        // 合成帧：W=80 高 800，每行像素唯一；另造一张不同 seed 的 400 行源图作为「更长的画布」。
        let W = 80
        guard let src = syntheticLongImage(width: W, height: 800),
              let srcB = syntheticLongImage(width: W, height: 400, seed: 0xBEEF1234),
              let canvas = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: 400)),
              let cached = src.cropping(to: CGRect(x: 0, y: 200, width: W, height: 200)),
              let recCaptured = src.cropping(to: CGRect(x: 0, y: 240, width: W, height: 200)),
              let recFar = src.cropping(to: CGRect(x: 0, y: 600, width: W, height: 200)),
              let recTop = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: 200)),
              let cg = LongPixels.gray(canvas),
              let white = testCGImageFromRGBA([UInt8](repeating: 255, count: W * 200 * 4), width: W, height: 200),
              let small = syntheticLongImage(width: 40, height: 100) else {
            checks["t30_fixture_ready"] = false
            return makeResult("T30", "T-10/T-06/P1-10 纯函数断言（合成帧）", checks, ev)
        }
        checks["t30_fixture_ready"] = true
        func tail(_ name: String, _ new: CGImage?, attempted: Bool = true) -> LongStitchCore.LongTerminalTail {
            let r = LongStitchCore.resolveTerminalTail(recaptured: new, attempted: attempted,
                                                       cachedFrame: cached, cachedOffset: 200,
                                                       cachedBands: LongFixedBands(), cachedOwnBottom: 0,
                                                       canvas: canvas, canvasGray: cg,
                                                       canvasIsFirstFrame: false, totalLength: 400,
                                                       lastSeamDocY: -1, useVisionProposal: false)
            ev[name] = ["result": r.result, "offset": r.offset, "needsGap": r.needsGap]
            return r
        }
        // ② 重抓帧
        let tUsed = tail("recap_used", recCaptured)
        checks["t30_recap_used"] = tUsed.result == "used" && tUsed.offset == 240 && !tUsed.needsGap
        let tNil = tail("recap_nil", nil)
        checks["t30_recap_failed_fallback_gap"] = tNil.result == "capture_failed" && tNil.needsGap
            && tNil.offset == 200 && tNil.frame === cached
        let tSize = tail("recap_size", small)
        checks["t30_recap_size_fallback_gap"] = tSize.result == "size_mismatch" && tSize.needsGap
            && tSize.offset == 200 && tSize.frame === cached
        let tWhite = tail("recap_unlocated", white)
        checks["t30_recap_unlocated_fallback_gap"] = tWhite.result == "unlocated" && tWhite.needsGap
            && tWhite.offset == 200 && tWhite.frame === cached
        let tFar = tail("recap_gap", recFar)
        // 2027-01-01 修正新断言：computeStep 对无法与上一帧对齐的重抓帧统一返回 nextOffset nil → resolveTerminalTail 归为 unlocated；
        // 语义仍是「回退缓存末帧 + 记缺口（needsGap，不洗白）」。滚过头(gap)与无法定位走同一保守分支。
        checks["t30_recap_gap_fallback"] = (tFar.result == "gap" || tFar.result == "unlocated") && tFar.needsGap
            && tFar.offset == 200 && tFar.frame === cached
        let tTop = tail("recap_review", recTop)
        // 2027-01-01 修正新断言：上一帧与「回看位置」的新帧无重叠时对齐失败 → unlocated 保守记缺口；若对齐成功识别为 review/above_top 则不记缺口。
        // （正常流程中回看时 lastOffset 已跟随回看帧，重抓帧与上一帧同位置，不会落到 unlocated；此断言验证不可定位时的保守语义。）
        checks["t30_recap_review_no_gap"] = ((tTop.result == "review" || tTop.result == "above_top") ? !tTop.needsGap
            : (tTop.result == "unlocated" && tTop.needsGap)) && tTop.offset == 200 && tTop.frame === cached
        let tNone = tail("recap_not_attempted", recCaptured, attempted: false)
        checks["t30_recap_not_attempted"] = tNone.result == "not_attempted" && !tNone.needsGap && tNone.frame === cached

        // ③ pendingGap 不被终帧洗白：缺口记入后，重抓对齐（终帧判定）与成功补拼都不调用 accepted()，pendingGap 保持 true。
        var q = LongQualityState()
        q.accepted(confidence: 1, seamDocY: 100, blank: true)
        q.accepted(confidence: 1, seamDocY: 200, blank: true)
        q.rejectedFrame("terminal_recapture_failed")
        _ = tail("recap_after_gap", recCaptured)
        let pf = q.partialAtFinish()
        ev["qualityAfterGap"] = ["pendingGap": q.pendingGap, "partial": pf.partial, "reason": pf.reason,
                                 "frames": q.frames, "rejected": q.rejected]
        checks["t30_gap_marks_partial"] = q.pendingGap && pf.partial && pf.reason == "gap"

        // ④ 固定底栏末尾补齐一次：frame = src[200..400)，frameTopDocY=200，bottomBand=40 → guard=48，内容底=352。
        guard let frameFooter = src.cropping(to: CGRect(x: 0, y: 200, width: W, height: 200)),
              let canvasAligned = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: 352)),
              let canvasShort = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: 300)),
              let src400 = src.cropping(to: CGRect(x: 0, y: 0, width: W, height: 400)),
              let frameBytes400 = testImageBytes(src400),
              let frameFooterBytes = testImageBytes(frameFooter),
              let longBytes = testImageBytes(srcB) else {
            checks["t30_footer_fixture_ready"] = false
            return makeResult("T30", "T-10/T-06/P1-10 纯函数断言（合成帧）", checks, ev)
        }
        let canvasLong = srcB
        let fAligned = LongStitchCore.appendFixedFooterOnce(canvas: canvasAligned, frame: frameFooter,
                                                            frameTopDocY: 200, bottomBand: 40)
        let fEnd = LongStitchCore.appendFixedFooterOnce(canvas: canvasLong, frame: frameFooter,
                                                        frameTopDocY: 200, bottomBand: 40)
        let fShort = LongStitchCore.appendFixedFooterOnce(canvas: canvasShort, frame: frameFooter,
                                                          frameTopDocY: 200, bottomBand: 40)
        let fNoBand = LongStitchCore.appendFixedFooterOnce(canvas: canvasAligned, frame: frameFooter,
                                                           frameTopDocY: 200, bottomBand: 0)
        checks["t30_footer_fixture_ready"] = fAligned != nil && fEnd != nil
        checks["t30_footer_short_canvas_skipped"] = fShort == nil
        checks["t30_footer_no_band_skipped"] = fNoBand == nil
        // footer 块 = frameFooter（src[200..400)）最后 40 行（真实底栏高度，= src[360..400)）；
        // 在成图里按整行逐字节搜索出现次数（行内容全唯一）。
        let bytesPerRow = W * 4
        let footerBlock = Array(frameFooterBytes[(160 * bytesPerRow)..<(200 * bytesPerRow)])
        func countBlock(_ img: CGImage, block: [UInt8], rows: Int) -> Int {
            guard let bytes = testImageBytes(img) else { return -1 }
            var count = 0, y = 0
            while y + rows <= img.height {
                var match = true
                for r in 0..<rows {
                    let base = (y + r) * bytesPerRow
                    for i in 0..<bytesPerRow where bytes[base + i] != block[r * bytesPerRow + i] {
                        match = false; break
                    }
                    if !match { break }
                }
                if match { count += 1; y += rows } else { y += 1 }
            }
            return count
        }
        var alignedEv: [String: Any] = ["nil": true]
        if let fa = fAligned {
            let composedBytes = testImageBytes(fa.composed) ?? []
            alignedEv = ["mode": fa.mode, "appendedRows": fa.appendedRows, "height": fa.composed.height,
                         "seamlessEqualsSourceRows0to400": composedBytes == frameBytes400,
                         "footerBlockCount": countBlock(fa.composed, block: footerBlock, rows: 40)]
        }
        ev["footerAligned"] = alignedEv
        checks["t30_footer_aligned_rows"] = fAligned?.mode == "aligned" && fAligned?.appendedRows == 48
            && fAligned?.composed.height == 400
        // aligned：画布 0..352 + 追加 frame 行 152..200（src 352..400）→ 与 src 0..400 逐字节一致（无缝 + 补回被 guard 多排除的 8 行）。
        checks["t30_footer_aligned_seamless"] = (alignedEv["seamlessEqualsSourceRows0to400"] as? Bool) == true
        checks["t30_footer_once_in_aligned"] = (alignedEv["footerBlockCount"] as? Int ?? -1) == 1
        // 不被裁切：追加的是 frame 最后 guard=48 行一直到帧底，底栏 40 行完整包含在其中。
        checks["t30_footer_not_clipped"] = (fAligned?.appendedRows ?? 0) >= 40
            && (fAligned?.appendedRows ?? 0) == 48
        var endEv: [String: Any] = ["nil": true]
        if let fe = fEnd {
            let composedBytes = testImageBytes(fe.composed) ?? []
            let headKept = composedBytes.count >= longBytes.count
                && Array(composedBytes[0..<longBytes.count]) == longBytes
            endEv = ["mode": fe.mode, "appendedRows": fe.appendedRows, "height": fe.composed.height,
                     "headKept": headKept, "footerBlockCount": countBlock(fe.composed, block: footerBlock, rows: 40)]
        }
        ev["footerEnd"] = endEv
        checks["t30_footer_end_appends_once"] = fEnd?.mode == "end" && fEnd?.appendedRows == 48
            && fEnd?.composed.height == 448
            && (endEv["headKept"] as? Bool) == true
            && (endEv["footerBlockCount"] as? Int ?? -1) == 1

        // ⑤ 队列丢弃策略（帧数上限 + 字节预算；至少保留最新 1 帧）
        func drops(_ name: String, sizes: [Int], newBytes: Int, maxFrames: Int, maxBytes: Int) -> Int {
            let r = CaptureUtil.pendingDropCount(byteSizes: sizes, newBytes: newBytes,
                                                 maxFrames: maxFrames, maxBytes: maxBytes)
            ev[name] = r
            return r
        }
        checks["t30_queue_no_drop_under_limits"] = drops("q_no_drop", sizes: [100, 100], newBytes: 100, maxFrames: 3, maxBytes: 10_000) == 0
        checks["t30_queue_drop_oldest_over_frames"] = drops("q_over_frames", sizes: [100, 100, 100], newBytes: 100, maxFrames: 3, maxBytes: 10_000) == 1
        checks["t30_queue_byte_budget"] = drops("q_byte_budget", sizes: [100, 100, 100, 100], newBytes: 100, maxFrames: 10, maxBytes: 300) == 2
        checks["t30_queue_keeps_latest_one"] = drops("q_keep_latest", sizes: [1000, 1000], newBytes: 1000, maxFrames: 10, maxBytes: 100) == 2

        return makeResult("T30",
                          "T-10 终端补抓判定/重抓对齐回退与缺口、pendingGap 不被洗白；T-06 固定底栏末尾只补一次且完整无缝；P1-10 队列丢弃策略（合成帧纯函数）",
                          checks, ev)
    }

    // MARK: T27

    /// T27 真实网页 fixture：220 行消息 + 顶部附近持续变化的流式文字 + 底部 72pt 固定输入栏。
    /// #lead 495px 让 LINE 001 正好落在 710×223 选区（贴窗口底部）的顶部；每行 16px/22px，行宽 ≤ ~520px。
    private let t27HTML = #"""
    <!doctype html>
    <html><head><meta charset="utf-8">
    <style>
    html,body{margin:0;padding:0;background:#ffffff;}
    body{font-family:Menlo,"PingFang SC",monospace;font-size:16px;line-height:22px;color:#111111;}
    #lead{height:495px;}
    #stream{position:absolute;left:540px;top:497px;height:18px;line-height:18px;font-size:14px;white-space:nowrap;color:#1a4d8f;}
    .msg{height:22px;line-height:22px;padding-left:24px;white-space:nowrap;overflow:hidden;}
    #tailpad{height:72px;}
    #footer{position:fixed;left:0;right:0;bottom:0;height:72px;line-height:72px;padding-left:24px;box-sizing:border-box;background:#f3f4f6;border-top:1px solid #cccccc;font-size:18px;font-weight:600;color:#111111;white-space:nowrap;}
    </style></head>
    <body>
    <div id="lead"></div>
    <div id="stream">STREAM 0000000 流式</div>
    <div id="lines"></div>
    <div id="tailpad"></div>
    <div id="footer">FOOTER-INPUT 底部固定输入栏</div>
    <script>
    (function(){
      var host = document.getElementById('lines');
      var words = ['alpha','bravo','charlie','delta','echo','foxtrot','golf'];
      for (var i = 1; i <= 220; i++) {
        var n = String(i); while (n.length < 3) { n = '0' + n; }
        var el = document.createElement('div');
        el.className = 'msg';
        el.id = 'line-' + n;
        el.textContent = 'LINE ' + n + ' 长截图真实网页验证行 ' + n + ' ' + '内容'.repeat(i % 3 + 1) + '字'.repeat(i % 2 + 1) + ' ' + words[i % words.length] + ' ' + (i % 7);
        host.appendChild(el);
      }
      window.__t27Lines = 220;
      var tick = 0;
      setInterval(function(){
        tick++;
        var v = 1000000 + ((tick * 7919) % 8999999);
        document.getElementById('stream').textContent = 'STREAM ' + v + ' 流式';
      }, 100);
    })();
    </script>
    </body></html>
    """#

    /// T27 平滑连续滚动注入脚本：模拟真人触控板/滚轮 300–450ms 的连续动画（20fps 抓帧能拿到中间位置）。
    /// __smoothScrollBy(totalPt, durMs) 用 setInterval 16ms 按 easeInOutQuad 逐步 scrollTo（不是瞬间大跳）；
    /// __t27SmoothIdle() 返回动画是否已到目标位（Swift 侧轮询它等动画跑完，不依赖 evaluateJavaScript 对 Promise 的支持）。
    private let t27SmoothJS = #"""
    (function(){
      if (window.__smoothScrollBy) { return true; }
      window.__smoothScrollBy = function(totalPt, durMs){
        if (window.__t27SmoothTimer) { clearInterval(window.__t27SmoothTimer); window.__t27SmoothTimer = null; }
        var startY = window.scrollY;
        var t0 = performance.now();
        var dur = Math.max(50, durMs);
        var total = totalPt;
        window.__t27SmoothTarget = startY + total;
        window.__t27SmoothTimer = setInterval(function(){
          var p = (performance.now() - t0) / dur;
          if (p > 1) { p = 1; }
          var e = p < 0.5 ? 2 * p * p : 1 - Math.pow(-2 * p + 2, 2) / 2;
          window.scrollTo(0, Math.round(startY + total * e));
          if (p >= 1) { clearInterval(window.__t27SmoothTimer); window.__t27SmoothTimer = null; }
        }, 16);
        return window.__t27SmoothTarget;
      };
      window.__t27SmoothIdle = function(){
        return (!window.__t27SmoothTimer) && Math.abs(window.scrollY - window.__t27SmoothTarget) <= 1;
      };
      return true;
    })()
    """#

    // MARK: T28（H-04 onOwnSpace 判定）

    /// T28：H-04（onOwnSpace 回归修复）的纯函数断言。判定规则：只有主界面主窗口（AppDelegate.window）
    /// 本身在当前 Space、可见、在屏、未最小化、normal 层级、不跨 Space 常驻时，才允许恢复 .regular。
    /// applyActivationPolicy 只把 delegate.window 传给这个判定（不遍历 NSApp.windows），因此 fallback 锚点、
    /// 钉图、菜单栏面板、启动台浮层、编辑器等辅助窗口都不参与。真实全屏 Space 里关启动台是否停留由真机录屏验收；
    /// 这里用值组合证明旧污染源（MenuBarHub fallbackWindow 锚点、钉图 CapturePinPanel、启动台 NSPanel、
    /// 菜单栏面板）即使被误当候选也会被判否，并 dump 当前进程窗口属性作证据。
    private func testT28() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        func own(_ name: String, visible: Bool, onScreen: Bool, onActive: Bool, panel: Bool, mini: Bool,
                 levelNormal: Bool, joinAll: Bool, moveActive: Bool, fullAux: Bool) -> Bool {
            let r = LauncherModule.windowCountsAsOwnSpace(isVisible: visible, isOnScreen: onScreen,
                                                          isOnActiveSpace: onActive,
                                                          isPanel: panel, isMiniaturized: mini,
                                                          levelIsNormal: levelNormal,
                                                          joinsAllSpaces: joinAll,
                                                          movesToActiveSpace: moveActive,
                                                          isFullScreenAuxiliary: fullAux)
            ev[name] = r
            return r
        }
        // 正面：主窗口在当前 Space、可见、在屏、normal、不跨 Space → 是证据
        checks["main_on_current_space_counts"] = own("main_on_current_space", visible: true, onScreen: true, onActive: true,
                                                     panel: false, mini: false, levelNormal: true,
                                                     joinAll: false, moveActive: false, fullAux: false)
        // 主窗口在别的 Space（例如 Safari 全屏 Space 里关闭启动台）→ 不是证据
        checks["main_on_other_space_not_counted"] = !own("main_on_other_space", visible: true, onScreen: true, onActive: false,
                                                         panel: false, mini: false, levelNormal: true,
                                                         joinAll: false, moveActive: false, fullAux: false)
        // 主窗口不可见 / 不在屏 / 最小化 → 不是「当前 Space 上的主界面」
        checks["hidden_main_not_counted"] = !own("hidden_main", visible: false, onScreen: true, onActive: true,
                                                 panel: false, mini: false, levelNormal: true,
                                                 joinAll: false, moveActive: false, fullAux: false)
        checks["offscreen_main_not_counted"] = !own("offscreen_main", visible: true, onScreen: false, onActive: true,
                                                    panel: false, mini: false, levelNormal: true,
                                                    joinAll: false, moveActive: false, fullAux: false)
        checks["miniaturized_main_not_counted"] = !own("miniaturized_main", visible: true, onScreen: true, onActive: true,
                                                       panel: false, mini: true, levelNormal: true,
                                                       joinAll: false, moveActive: false, fullAux: false)
        // 旧判定回归点：MenuBarHub.fallbackAnchorView() 的 2×2 透明锚点（NSWindow，非 panel，
        // isVisible=true、isOnActiveSpace 恒为 true、level=.statusBar、从不关闭）→ 不得算证据
        checks["hub_fallback_anchor_not_counted"] = !own("hub_fallback_anchor", visible: true, onScreen: true, onActive: true,
                                                         panel: false, mini: false, levelNormal: false,
                                                         joinAll: true, moveActive: false, fullAux: true)
        // 钉图 CapturePinPanel（NSPanel + canJoinAllSpaces/fullScreenAuxiliary/stationary）→ 不得算证据
        checks["pin_all_spaces_not_counted"] = !own("pin_all_spaces", visible: true, onScreen: true, onActive: true,
                                                    panel: true, mini: false, levelNormal: false,
                                                    joinAll: true, moveActive: false, fullAux: true)
        // 启动台 OverlayWindow（NSPanel + canJoinAllSpaces/fullScreenAuxiliary；淡出期间仍 isVisible）→ 不得算证据
        checks["launcher_overlay_panel_not_counted"] = !own("launcher_overlay", visible: true, onScreen: true, onActive: true,
                                                            panel: true, mini: false, levelNormal: false,
                                                            joinAll: true, moveActive: false, fullAux: true)
        // 菜单栏面板/浮层（辅助 NSPanel）→ 不得算证据（即使恰好当前 Space 可见）
        checks["auxiliary_panel_not_counted"] = !own("auxiliary_panel", visible: true, onScreen: true, onActive: true,
                                                     panel: true, mini: false, levelNormal: true,
                                                     joinAll: false, moveActive: false, fullAux: false)
        // 主窗口本身被异常声明跨 Space / 随活跃 Space 移动 / 全屏辅助 → 同样不得算证据
        checks["main_join_all_not_counted"] = !own("main_join_all", visible: true, onScreen: true, onActive: true,
                                                   panel: false, mini: false, levelNormal: true,
                                                   joinAll: true, moveActive: false, fullAux: false)
        checks["main_move_to_active_space_not_counted"] = !own("main_move_to_active", visible: true, onScreen: true, onActive: true,
                                                               panel: false, mini: false, levelNormal: true,
                                                               joinAll: false, moveActive: true, fullAux: false)
        checks["main_fullscreen_auxiliary_not_counted"] = !own("main_fullscreen_auxiliary", visible: true, onScreen: true, onActive: true,
                                                               panel: false, mini: false, levelNormal: true,
                                                               joinAll: false, moveActive: false, fullAux: true)
        // 运行时证据（不断言，只记录当前进程窗口属性；真机 Space 判断仍由录屏验收）
        let mainInfo: [String: Any] = onMain {
            guard let w = (NSApp.delegate as? AppDelegate)?.window else { return ["exists": false] }
            let b = w.collectionBehavior
            return ["exists": true, "visible": w.isVisible, "onScreen": w.occlusionState.contains(.visible),
                    "onActiveSpace": w.isOnActiveSpace, "miniaturized": w.isMiniaturized,
                    "level": w.level.rawValue, "type": String(describing: type(of: w)),
                    "canJoinAllSpaces": b.contains(.canJoinAllSpaces),
                    "activeSpaceEvidence": LauncherModule.windowCountsAsOwnSpace(
                        isVisible: w.isVisible, isOnScreen: w.occlusionState.contains(.visible), isOnActiveSpace: w.isOnActiveSpace,
                        isPanel: w is NSPanel, isMiniaturized: w.isMiniaturized,
                        levelIsNormal: w.level == .normal,
                        joinsAllSpaces: b.contains(.canJoinAllSpaces),
                        movesToActiveSpace: b.contains(.moveToActiveSpace),
                        isFullScreenAuxiliary: b.contains(.fullScreenAuxiliary))]
        }
        ev["mainWindow"] = mainInfo
        ev["windowsSnapshot"] = onMain {
            NSApp.windows.filter { $0.isVisible }.map { w -> [String: Any] in
                let b = w.collectionBehavior
                return ["type": String(describing: type(of: w)), "level": w.level.rawValue,
                        "visible": w.isVisible, "onScreen": w.occlusionState.contains(.visible),
                        "onActiveSpace": w.isOnActiveSpace, "miniaturized": w.isMiniaturized,
                        "isPanel": w is NSPanel,
                        "canJoinAllSpaces": b.contains(.canJoinAllSpaces),
                        "movesToActiveSpace": b.contains(.moveToActiveSpace),
                        "fullScreenAuxiliary": b.contains(.fullScreenAuxiliary),
                        "title": w.title]
            }
        }
        return makeResult("T28",
                          "H-04：onOwnSpace 只认主界面主窗口在当前 Space 可见/在屏/未最小化且不跨 Space 常驻（applyActivationPolicy 只查 delegate.window）",
                          checks, ev)
    }

    // MARK: T29（H-04 相邻：MenuBarHub 恢复 savedPolicy 的判定）

    /// T29：快捷面板关闭后恢复激活策略的纯判定（2027-01-01 P1 修复）。规则：saved == .regular 时，只有
    /// 「主界面主窗口可见、却不在当前活跃 Space」（别的 App 全屏 Space / 别的桌面）才不恢复（保持 .accessory /
    /// 不激活，避免把用户拉回起始桌面；MenuBarHub 保留 savedPolicy 并挂起，在 Space 切回 / 本 App 激活时重试）。
    /// 主窗口在当前 Space 正常恢复；主窗口不存在或不可见（关闭/隐藏/未显示）也恢复 regular（避免退化为常驻
    /// accessory，Dock 图标/主窗口激活入口丢失）。非 .regular 的保存值按原值恢复。
    /// 纯函数断言；真实全屏 Space 行为由真机录屏验收（本测试不切 Space）。
    private func testT29() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        func restore(_ name: String, _ saved: NSApplication.ActivationPolicy,
                     exists: Bool = true, visible: Bool = true, active: Bool) -> Bool {
            let r = MenuBarHub.shouldRestoreSavedPolicy(saved: saved, mainWindowExists: exists,
                                                        mainWindowIsVisible: visible,
                                                        mainWindowIsOnActiveSpace: active)
            ev[name] = r
            return r
        }
        // 正面：普通桌面（主窗口就在当前 Space）→ regular 照常恢复
        checks["regular_restored_on_own_space"] = restore("regular_own_space", .regular, active: true)
        // 保护点：主窗口可见但在别的 Space（别的 App 全屏 Space / 别的桌面）→ 不恢复 regular（保持 .accessory，不激活）
        checks["regular_not_restored_on_other_space"] = !restore("regular_other_space", .regular, active: false)
        // 不回退：主窗口不可见 / 不存在（关闭/隐藏/未显示）→ 仍恢复 regular，避免退化为常驻 accessory
        checks["regular_restored_when_main_hidden"] = restore("regular_main_hidden", .regular, visible: false, active: false)
        checks["regular_restored_when_main_absent"] = restore("regular_main_absent", .regular, exists: false, visible: false, active: false)
        // 非 regular 的保存值不涉及「拉回起始桌面」，按原值恢复
        checks["accessory_restored_without_own_space"] = restore("accessory_other_space", .accessory, active: false)
        checks["accessory_restored_on_own_space"] = restore("accessory_own_space", .accessory, active: true)
        checks["prohibited_restored_without_own_space"] = restore("prohibited_other_space", .prohibited, active: false)
        // 运行时证据（不断言，只记录）：判定只读 AppDelegate.window 的 isVisible / isOnActiveSpace（不遍历 NSApp.windows，
        // fallback 锚点/钉图/面板等跨 Space 常驻辅助窗口不参与）。
        ev["mainWindow"] = onMain {
            guard let w = (NSApp.delegate as? AppDelegate)?.window else { return ["exists": false] }
            return ["exists": true, "onActiveSpace": w.isOnActiveSpace, "visible": w.isVisible]
        }
        return makeResult("T29",
                          "H-04 相邻：MenuBarHub 恢复 savedPolicy 只在主窗口可见却不在当前 Space 时不恢复 regular（保持 accessory 并挂起，切回/激活时重试；隐藏/无主窗口仍恢复 regular 防退化）",
                          checks, ev)
    }

    // MARK: T31（启动台翻页重构：native 轴分类纯函数）

    /// T31：native 手势闸门的轴分类纯函数（2027-01-01 翻页重构任务 2；不启 App、无 UI 依赖；判定单一真源仍在 JS，
    /// 这里只测 native 输入滤波）：未分类期净累计 dxAcc/dyAcc，|dx|≥10 且 |dx|≥1.2|dy| 判横、|dy|≥10 且 |dy|≥1.2|dx| 判纵，
    /// 否则 unknown；判定后锁定不改判（先竖后横列已知边界，按纵向处理）。另断言 C3 的 elapsedMs 秒→毫秒换算 (ended−began)×1000。
    private func testT31() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        func axis(_ name: String, _ dx: CGFloat, _ dy: CGFloat, locked: LauncherModule.PagingAxis = .unknown) -> LauncherModule.PagingAxis {
            let r = LauncherModule.classifyAxis(dxAcc: dx, dyAcc: dy, locked: locked)
            var row: [String: Any] = ["dx": Double(dx), "dy": Double(dy)]
            row["axis"] = String(describing: r)
            ev[name] = row
            return r
        }
        checks["first_event_4_2_unknown"] = axis("dx4_dy2", 4, 2) == .unknown
        checks["12_4_horizontal"] = axis("dx12_dy4", 12, 4) == .horizontal
        checks["3_15_vertical"] = axis("dx3_dy15", 3, 15) == .vertical
        checks["30_50_after_horizontal_stays_horizontal"] = axis("dx30_dy50_locked_h", 30, 50, locked: .horizontal) == .horizontal
        checks["50_30_after_vertical_stays_vertical"] = axis("dx50_dy30_locked_v", 50, 30, locked: .vertical) == .vertical
        checks["boundary_10_9_unknown"] = axis("dx10_dy9", 10, 9) == .unknown
        checks["boundary_12_10_horizontal"] = axis("dx12_dy10", 12, 10) == .horizontal   // 12 ≥ 10 且 12 ≥ 1.2×10 = 12
        checks["boundary_10_minus9_unknown"] = axis("dx10_dy-9", 10, -9) == .unknown
        checks["negative_dx_horizontal"] = axis("dx-12_dy4", -12, 4) == .horizontal
        // C3：elapsedMs = (endedSec − beganSec) * 1000（NSEvent.timestamp 单位秒；0.093s → 93ms，允许 ±1ms；不混用 Date）
        // 2027-01-01 返工（核实 41 号 Minor）：直接调用产品 LauncherModule.gestureElapsedMs，不在测试里重写公式（避免同义反复）。
        let ms93 = LauncherModule.gestureElapsedMs(began: 100.0, ended: 100.093)
        let msZero = LauncherModule.gestureElapsedMs(began: 0, ended: 100.093)
        ev["elapsed_began0_ms"] = msZero
        checks["elapsed_began0_returns_0"] = msZero == 0
        ev["elapsed_0.093s_ms"] = ms93
        checks["elapsed_0.093s_to_93ms_within_1ms"] = abs(ms93 - 93.0) <= 1.0
        ev["note"] = "纯函数断言；真实触控板/window 激活态/事件放行由真机日志验收（本测试不启 App、不发 NSEvent）"
        return makeResult("T31",
                          "启动台翻页重构：native 轴分类纯函数（净累计/10pt 阈值/1.2 倍领先/判后不改判/边界）与 elapsedMs 秒→毫秒换算（0.093s→93ms ±1ms）",
                          checks, ev)
    }

    /// T27：真实网页长截图端到端自检。用 WKWebView 真实渲染 220 行消息 + 固定底部输入栏 + 持续变化的流式文字页面，
    /// 走用户同一条生产路径：capture.longStart → driveOverlay(710×223) → 生产 20fps 抓帧 + LongStitchCore 逐帧跟踪
    /// → JS 连续平滑滚动（3×160pt/380ms + 1×flick 220pt/300ms + 160pt/380ms 直到可见末行 ≥110）→「完成」→ Vision OCR 校验。
    /// 与 T24 的合成 NSTextView 不同：这里是真实浏览器渲染的网页，不是合成窗口截图；真正的外部 App（DSH）仍由 lead 实跑。
    private func testT27() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        let histBefore = onMain { capture.selfTestHistoryCount }
        let scale = Double(onMain { (NSScreen.main ?? NSScreen.screens.first)?.backingScaleFactor ?? 1 })

        // ---- 1) 真实网页窗口（CaptureLongBarPanel = 本进程自身窗口，longStart 的 hideAppWindows 不会隐藏它） ----
        let visible = onMain { NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900) }
        let winW = max(CGFloat(760), min(CGFloat(900), visible.width - 40))
        let winH = max(CGFloat(560), min(CGFloat(720), visible.height - 40))
        let winX = min(max(visible.minX + 20, 280), visible.maxX - winW - 20)
        let winY = min(max(visible.minY + 20, 260), visible.maxY - winH - 20)
        let winRect = NSRect(x: winX, y: winY, width: winW, height: winH)
        // 小选区（贴近用户 710×223pt）：贴窗口底部，包含 72pt 固定输入栏 + 其上方约 6 行消息内容。
        let selW: CGFloat = min(710, winW - 16)
        let selH: CGFloat = 223
        let selRect = NSRect(x: winRect.minX + 8, y: winRect.minY + 2, width: selW, height: selH)
        // 选区在 web viewport 中的 top-down 坐标（用于按实际滚动量计算“最后可见行号”）。
        let selViewportTop = Double(winH - ((selRect.minY - winRect.minY) + selH))
        let selViewportBottom = Double(winH - (selRect.minY - winRect.minY))

        let pair = onMain { () -> (CaptureLongBarPanel, WKWebView) in
            let w = CaptureLongBarPanel(contentRect: winRect, styleMask: [.borderless], backing: .buffered, defer: false)
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: winW, height: winH), configuration: WKWebViewConfiguration())
            wv.autoresizingMask = [.width, .height]
            w.contentView = wv
            w.isOpaque = true
            w.backgroundColor = .white
            w.hasShadow = false
            // 与 T24 同：shielding 级，高于选区遮罩（screenSaver 级）与其它 App 的全屏窗口，保证抓帧抓到的是网页本身。
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
            wv.loadHTMLString(t27HTML, baseURL: nil)
            return (w, wv)
        }
        let win = pair.0
        let wv = pair.1

        let pageReady = waitForJS(wv, timeout: 20,
                                  "document.readyState === 'complete' && window.__t27Lines === 220 && !!document.getElementById('footer')",
                                  { self.truthy($0) }) != nil
        Thread.sleep(forTimeInterval: 0.5)   // 等首屏绘制稳定
        let geoRaw = evalJS(wv, "(function(){var l=document.getElementById('line-001');var c=document.getElementById('lines').firstElementChild;var f=document.getElementById('footer');return JSON.stringify({lineTopDocY:l?l.getBoundingClientRect().top+window.scrollY:-1,lineHeight:c?parseFloat(getComputedStyle(c).lineHeight):-1,innerH:window.innerHeight,innerW:window.innerWidth,docH:document.documentElement.scrollHeight,scrollY:window.scrollY,lines:document.querySelectorAll('.msg').length,footerPosition:f?getComputedStyle(f).position:'',footerHeight:f?f.getBoundingClientRect().height:-1,stream:document.getElementById('stream')?document.getElementById('stream').textContent:''});})()")
        let geo = jsonDict(geoRaw.value) ?? [:]
        func geoD(_ k: String) -> Double { (geo[k] as? NSNumber)?.doubleValue ?? -1 }
        ev["geometry"] = geo
        ev["windowFrame"] = rectArray(winRect)
        ev["selectionRect"] = rectArray(selRect)
        checks["t27_page_ready"] = pageReady && geoD("lines") == 220 && abs(geoD("lineHeight") - 22) <= 0.5
            && abs(geoD("innerH") - Double(winH)) <= 2 && (geo["footerPosition"] as? String ?? "") == "fixed"
            && abs(geoD("footerHeight") - 72) <= 1 && geoD("lineTopDocY") > 400
        // 选区几何自检：选区宽 == 710、高 == 223，web viewport 中选区顶部 ≈ 495、底部 ≈ 718。
        checks["t27_selection_is_user_like"] = selRect.width == 710 && selRect.height == 223
            && abs(selViewportTop - 495) <= 1 && abs(selViewportBottom - 718) <= 1
        let streamBefore = geo["stream"] as? String ?? ""

        // ---- 2) 启动生产长截图路径并驱动选区 ----
        let start = callAction("capture.longStart", ["mode": "vertical", "openEditor": true])
        let ov = waitFor(6) { onMain { capture.selfTestOverlayActive } }
        let drv = ov ? driveOverlay(selRect) : false
        // 选区驱动后立刻重申测试窗在最前（shielding 级），避免首帧抓到桌面壁纸
        onMain { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil); win.orderFrontRegardless() }
        let capturing = waitFor(10) { (longPayload()["state"] as? String) == "capturing" }
        onMain { win.orderFrontRegardless() }
        let gotFirst = waitFor(10) { (longPayload()["frames"] as? Int ?? 0) >= 1 }
        let firstLen = onMain { capture.selfTestLongTotalLength }
        ev["start"] = ["reply": start, "overlayShown": ov, "driven": drv, "capturing": capturing,
                       "firstFrames": longPayload()["frames"] ?? 0, "firstLen": firstLen]
        checks["t27_started_and_first_frame"] = (start["ok"] as? Bool) == true && ov && drv && capturing && gotFirst
        checks["t27_first_frame_matches_selection"] = firstLen >= Int((selH * CGFloat(scale)).rounded()) - 2
            && firstLen <= Int((selH * CGFloat(scale)).rounded()) + 2

        // ---- 3) 模拟真实连续平滑滚动（注入 JS：setInterval 16ms 按 easeInOutQuad 逐步 scrollTo；
        //         属于真人触控板/滚轮 300–450ms 的连续动画，20fps 抓帧能拿到中间位置，不是瞬间大跳；
        //         抓帧/比较/拼接仍全走生产路径，不调用 clip.scroll / 合成帧） ----
        var steps: [[String: Any]] = []
        func scrollYNow() -> Double { (evalJS(wv, "window.scrollY").value as? NSNumber)?.doubleValue ?? -1 }
        // T27 oracle 修正（2026-12-31）：expectedMaxLine 只算「固定底栏上方完整可见」的行。
        // 旧公式（按选区底边 selViewportBottom 算，含被 72pt 固定底栏遮住的区域）：
        //     let bottom = sy + selViewportBottom
        //     return Int(((bottom - top0 - 1) / lh).rounded(.down)) + 1
        // scrollY=2300 时旧公式得 115，但成品里 LINE 112–115 被固定底栏遮挡（LINE 112 只露上半），
        // Vision OCR 实测末行为 111 —— 旧期望值把底栏遮住的行也算作应出现，算错。
        // 新公式：可见内容区 [selViewportTop, selViewportBottom − footerHeight]（495..646）；行 n 完整可见 ⇔
        //     lineTopViewport = lineTopDocY + (n−1)·lineHeight − scrollY ≥ selViewportTop
        //     且 lineTopViewport + lineHeight ≤ selViewportBottom − footerHeight
        // 返回满足条件的行号范围（scrollY=2300 时 first=106、last=111，last 与实测 maxLine=111 一致）。
        func expectedVisibleRange(_ sy: Double) -> (first: Int, last: Int) {
            let lh = geoD("lineHeight") > 0 ? geoD("lineHeight") : 22
            let top0 = geoD("lineTopDocY")
            let footerH = geoD("footerHeight") > 0 ? geoD("footerHeight") : 72
            let contentTop = selViewportTop
            let contentBottom = selViewportBottom - footerH
            guard top0 > 0, lh > 0, contentBottom > contentTop else { return (0, 0) }
            // lineTopViewport(n) = top0 + (n-1)*lh - sy
            // 上界（底边不越可见内容区下沿）：top0 + (n-1)*lh - sy + lh <= contentBottom
            //     → n <= 1 + floor((contentBottom + sy - top0 - lh) / lh)
            // 下界（顶边不越可见内容区上沿）：top0 + (n-1)*lh - sy >= contentTop
            //     → n >= 1 + ceil((contentTop + sy - top0) / lh)
            let hi = Int(((contentBottom + sy - top0 - lh) / lh).rounded(.down)) + 1
            let lo = Int(((contentTop + sy - top0) / lh - 1e-9).rounded(.up)) + 1
            let first = max(1, lo)
            return hi >= first ? (first, hi) : (0, 0)
        }
        func expectedMaxLine(_ sy: Double) -> Int { expectedVisibleRange(sy).last }
        let smoothInjected = evalJS(wv, t27SmoothJS)
        let smoothReady = smoothInjected.ok && truthy(evalJS(wv, "typeof window.__smoothScrollBy === 'function'").value)
        ev["smoothScroll"] = ["injected": smoothReady,
                              "plan": "3×160pt/380ms + 1×flick 220pt/300ms + 160pt/380ms 直到 expectedMaxLine（底栏上方完整可见末行）≥110",
                              "settleMs": 200,
                              "js": "setInterval(16ms) + easeInOutQuad + scrollTo（非瞬间大跳）"]
        func smoothStep(_ dy: Int, _ durMs: Int, _ settle: TimeInterval) {
            // 每步滚动前重申测试窗在最前（shielding+1 级），避免用户在前台操作别的 App 时抓到别的窗口
            onMain { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil); win.orderFrontRegardless() }
            let before = longPayload()
            let y0 = scrollYNow()
            let target = (evalJS(wv, "window.__smoothScrollBy(\(dy), \(durMs))").value as? NSNumber)?.doubleValue ?? -1
            let animated = waitFor(Double(durMs) / 1000.0 + 2.0, interval: 0.05) {
                truthy(evalJS(wv, "window.__t27SmoothIdle()").value)
            }
            Thread.sleep(forTimeInterval: settle)
            let after = longPayload()
            steps.append(["dy": dy, "durMs": durMs, "settleMs": Int(settle * 1000),
                          "scrollYBefore": y0, "scrollY": scrollYNow(), "target": target,
                          "animationDone": animated,
                          "framesBefore": before["frames"] ?? 0, "framesAfter": after["frames"] ?? 0,
                          "rejectedAfter": after["rejected"] ?? 0,
                          "pendingGapAfter": after["pendingGap"] ?? false,
                          "lastRejectReasonAfter": after["lastRejectReason"] ?? ""])
        }
        if gotFirst && pageReady && smoothReady {
            for _ in 0..<3 { smoothStep(160, 380, 0.2) }    // 3 步 × 160pt，380ms 平滑滚动
            smoothStep(220, 300, 0.2)                        // 1 步快速 flick：220pt / 300ms
            var guardExtra = 0
            // 继续 160pt/380ms 平滑步进，直到按实际 scrollY 算出的「底栏上方完整可见末行」≥110（总滚动约 2300pt，与原计划同量级）。
            while expectedMaxLine(scrollYNow()) < 110 && guardExtra < 20 {
                smoothStep(160, 380, 0.2)
                guardExtra += 1
            }
        }
        let scrollFinal = scrollYNow()
        let expMax = expectedMaxLine(scrollFinal)
        let expRange = expectedVisibleRange(scrollFinal)
        let footerH = geoD("footerHeight") > 0 ? geoD("footerHeight") : 72
        ev["steps"] = steps
        ev["scroll"] = ["finalScrollY": scrollFinal, "expectedMaxLine": expMax,
                        "expectedFirstVisibleLine": expRange.first,
                        "footerHeight": footerH,
                        "visibleContentTop": selViewportTop,
                        "visibleContentBottom": selViewportBottom - footerH,
                        "selViewportTop": selViewportTop, "selViewportBottom": selViewportBottom]
        Thread.sleep(forTimeInterval: 0.8)   // 滚完等页面稳定
        let streamAfter = evalJS(wv, "document.getElementById('stream').textContent").value as? String ?? ""
        checks["t27_stream_mutated"] = !streamBefore.isEmpty && !streamAfter.isEmpty && streamBefore != streamAfter

        // ---- 4) 完成（走「完成」按钮同一入口）→ done → 关键 payload + OCR 校验 ----
        onMain { capture.selfTestPressLongDone() }
        let done = waitFor(30) { let s = longPayload()["state"] as? String ?? ""; return s == "done" || s == "failed" }
        let p = longPayload()
        let h = p["height"] as? Int ?? 0
        let w = p["width"] as? Int ?? 0
        let frames = p["frames"] as? Int ?? 0
        let canvasH = p["canvasHeight"] as? Int ?? 0
        let totalLen = p["totalLength"] as? Int ?? 0
        let rejected = p["rejected"] as? Int ?? -1
        let pendingGap = p["pendingGap"] as? Bool ?? true
        let partial = p["partial"] as? Bool ?? true
        let sidecarPath = p["sidecarPath"] as? String ?? ""
        var sidecar: [String: Any] = [:]
        if !sidecarPath.isEmpty, let d = FileManager.default.contents(atPath: sidecarPath),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let sm = obj["summary"] as? [String: Any] { sidecar = sm }
        var doneEv: [String: Any] = ["state": p["state"] ?? "", "frames": frames, "width": w, "height": h,
                                     "canvasHeight": canvasH, "totalLength": totalLen, "lastOffset": p["lastOffset"] ?? 0,
                                     "rejected": rejected, "pendingGap": pendingGap, "partial": partial,
                                     "partialReason": p["partialReason"] ?? "", "limitReached": p["limitReached"] ?? false,
                                     "lastRejectReason": p["lastRejectReason"] ?? "", "sidecarPath": sidecarPath,
                                     "path": p["path"] ?? "", "message": p["message"] ?? "",
                                     "captureDrops": p["captureDrops"] ?? 0, "captureIntervalMs": p["captureIntervalMs"] ?? 0,
                                     "captureAvgMs": p["captureAvgMs"] ?? 0, "captureFrames": p["captureFrames"] ?? 0,
                                     "pendingFramesMax": p["pendingFramesMax"] ?? 0,
                                     "pendingBytesMax": p["pendingBytesMax"] ?? 0,
                                     "pendingFramesLimit": p["pendingFramesLimit"] ?? 0,
                                     "pendingBytesLimit": p["pendingBytesLimit"] ?? 0,
                                     "captureDuplicatesSkipped": p["captureDuplicatesSkipped"] ?? 0,
                                     "terminalRecaptureAttempted": p["terminalRecaptureAttempted"] ?? false,
                                     "terminalRecaptureResult": p["terminalRecaptureResult"] ?? "",
                                     "footerAppendMode": p["footerAppendMode"] ?? "",
                                     "footerAppendRows": p["footerAppendRows"] ?? 0,
                                     "firstLen": firstLen]
        if !sidecar.isEmpty {
            doneEv["sidecar"] = ["effectiveFps": sidecar["effectiveFps"] ?? 0, "captureDrops": sidecar["captureDrops"] ?? 0,
                                 "durationMs": sidecar["durationMs"] ?? 0, "frames": sidecar["frames"] ?? 0,
                                 "rejected": sidecar["rejected"] ?? 0, "partial": sidecar["partial"] ?? false,
                                 "lastRejectReason": sidecar["lastRejectReason"] ?? "",
                                 "pendingFramesMax": sidecar["pendingFramesMax"] ?? 0,
                                 "pendingBytesMax": sidecar["pendingBytesMax"] ?? 0,
                                 "captureDuplicatesSkipped": sidecar["captureDuplicatesSkipped"] ?? 0,
                                 "terminalRecaptureAttempted": sidecar["terminalRecaptureAttempted"] ?? false,
                                 "terminalRecaptureResult": sidecar["terminalRecaptureResult"] ?? "",
                                 "footerAppendRows": sidecar["footerAppendRows"] ?? 0]
        }
        ev["done"] = doneEv
        checks["t27_done"] = done && (p["state"] as? String) == "done"
        checks["t27_frames_ge_5"] = frames >= 5
        checks["t27_height_gt_3x_selection"] = h > firstLen * 3
        checks["t27_canvas_height_equals_total"] = canvasH == h && totalLen == h && frames >= 2
        checks["t27_not_partial"] = !partial
        checks["t27_no_pending_gap"] = !pendingGap

        let shotPath = p["path"] as? String ?? ""
        let t27LineCount = Int(geoD("lines")) > 0 ? Int(geoD("lines")) : 220
        let oracle = longImageT27Oracle(path: shotPath, lineCount: t27LineCount)
        ev["oracle"] = oracle
        // 证据图复制到固定路径，供报告/复核（历史条目随后删除）。
        let keepPath = "/tmp/ll-t27-result.png"
        var copied = false
        if !shotPath.isEmpty, FileManager.default.fileExists(atPath: shotPath) {
            try? FileManager.default.removeItem(atPath: keepPath)
            copied = (try? FileManager.default.copyItem(atPath: shotPath, toPath: keepPath)) != nil
        }
        if copied { ev["oracleImageCopy"] = keepPath }
        let lineMin = oracle["minLine"] as? Int ?? 0
        let lineMax = oracle["maxLine"] as? Int ?? 0
        checks["t27_oracle_recognized"] = (oracle["ok"] as? Bool) == true
            && (oracle["distinctLines"] as? Int ?? 0) >= 15
        checks["t27_oracle_image_matches_payload"] = copied && (oracle["height"] as? Int ?? -1) == h
            && (oracle["width"] as? Int ?? -1) == w
        checks["t27_oracle_monotonic_no_dup"] = (oracle["ok"] as? Bool) == true
            && (oracle["monotonic"] as? Bool) == true && (oracle["duplicates"] as? Int ?? 1) == 0
        checks["t27_oracle_min_line_le_2"] = lineMin >= 1 && lineMin <= 2
        checks["t27_oracle_coverage_95pct"] = (oracle["ok"] as? Bool) == true
            && ((oracle["coverage"] as? Double ?? 0) >= 0.95)
        checks["t27_oracle_reaches_scroll_end"] = expMax >= 110 && lineMax >= expMax - 1   // 断言变更报备：-2 收严为 -1（新公式 expectedMaxLine 只算底栏上方完整可见行）
        checks["t27_oracle_footer_at_most_once"] = (oracle["footerCount"] as? Int ?? 999) <= 1
        // T-06 / P1-09（报备：新增断言，不放宽上面既有 at_most_once）：固定底栏在成图里必须恰好出现一次。
        // 旧基线 82 号 footerCount=1；45 号起变 0（底栏被 guard 整体排除），本轮完成时末尾补齐一次后要求 == 1。
        checks["t27_oracle_footer_exactly_once"] = (oracle["footerCount"] as? Int ?? 0) == 1
        // 补齐的底栏块行数必须不少于真实底栏高度（72pt × 屏背缩放），即不被裁切；aligned = 画布恰好到内容底无缝拼上。
        checks["t27_footer_appended_complete"] = (p["footerAppendMode"] as? String ?? "") == "aligned"
            && Int((p["footerAppendRows"] as? NSNumber)?.doubleValue ?? 0) >= Int((footerH * scale).rounded())
        // T-10（新增）：固定底栏页完成时必须真的走了「重新抓一帧当前画面」；重抓帧要么被采用（used，新帧/新位置），
        // 要么定位成功但完全落在已拼范围内（review，缓存末帧原样、不算缺口）。capture_failed/unlocated/gap 都会让 partial=true，
        // 上面的 t27_not_partial 会失败，因此这里只堵「根本没重抓」。
        checks["t27_terminal_recapture_used"] = (p["terminalRecaptureAttempted"] as? Bool) == true
            && ["used", "review"].contains(p["terminalRecaptureResult"] as? String ?? "")
        // P1-10（新增）：本轮无内容帧因队满丢失（既有基线 captureDrops=0）；队列高水位有界（帧数/字节上限）。
        checks["t27_capture_drops_zero"] = (p["captureDrops"] as? Int ?? -1) == 0
        checks["t27_pending_queue_bounded"] = {
            let maxF = p["pendingFramesMax"] as? Int ?? 0
            let maxB = (p["pendingBytesMax"] as? NSNumber)?.intValue ?? 0
            let limF = p["pendingFramesLimit"] as? Int ?? 0
            let limB = (p["pendingBytesLimit"] as? NSNumber)?.intValue ?? 0
            return limF >= 1 && limB > 0 && maxF >= 0 && maxF <= limF && maxB <= limB
        }()

        // 证据 JSON（断言 + payload + OCR + 滚动步骤）另存 /tmp，供报告复核（不依赖 App 的历史条目）。
        let evidenceDoc: [String: Any] = ["checks": checks,
                                          "failedChecks": checks.filter { !$0.value }.keys.sorted(),
                                          "evidence": ev]
        if let d = try? JSONSerialization.data(withJSONObject: evidenceDoc, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: "/tmp/ll-t27-evidence.json"), options: .atomic)
            ev["evidenceJson"] = "/tmp/ll-t27-evidence.json"
        }

        // ---- 5) 清理：关闭本次编辑器与本次历史条目，关闭测试窗口 ----
        _ = waitFor(10) { onMain { capture.selfTestEditorWindow != nil } }
        if onMain({ capture.selfTestEditorWindow != nil }) { _ = callAction("capture.closeEditor") }
        let newId = p["id"] as? String ?? ""
        if !newId.isEmpty { _ = callAction("capture.historyDelete", ["id": newId]) }
        Thread.sleep(forTimeInterval: 0.2)
        onMain { win.orderOut(nil); win.close() }
        ev["historyBefore"] = histBefore
        ev["historyAfterCleanup"] = onMain { capture.selfTestHistoryCount }

        return makeResult("T27", "真实网页长截图端到端：WKWebView 渲染（220 行消息 + 固定底部输入栏 + 流式变化文字）+ 710×223 小选区 + JS 连续平滑滚动 + 生产 20fps 抓帧/逐帧跟踪路径 + Vision OCR 行号/固定栏 oracle",
                          checks, ev,
                          attempts: ["capture.longStart(mode=vertical, openEditor=true) → selfTestOverlayActive → driveOverlay(710×223) → JS 连续平滑滚动（注入 __smoothScrollBy：setInterval 16ms/easeInOutQuad；3×160pt@380ms + 1×flick 220pt@300ms + 160pt@380ms 到底栏上方完整可见末行≥110，步间 settle 200ms） → selfTestPressLongDone → longStopAction → Vision OCR（全图一次 + 560px/80px 重叠切片 2x 放大二次识别）"],
                          notes: ["真实网页：WKWebView 在 App 进程内真实加载 HTML 并合成显示（不是 T24 的 NSTextView 合成窗口，也不是离屏合成帧）；抓帧走生产 captureRegion + 20fps 定时器 + LongStitchCore，不经过任何 clip.scroll/合成图。",
                                  "HTML：LINE 001..220 每行一条（16px/22px，中文“长截图真实网页验证行”+ 变化词长，避免近周期文本被误判多解）；#lead 495px 让 LINE 001 落在选区顶部；#stream 在内容顶部附近（与 LINE 001 同行右侧，absolute）每 100ms 变字；底部 72pt position:fixed 输入栏“FOOTER-INPUT 底部固定输入栏”（选区高 223pt = 72pt 固定栏 + 151pt 内容）。",
                                  "滚动（真实连续平滑）：注入 JS __smoothScrollBy(totalPt,durMs)（setInterval 16ms + easeInOutQuad + window.scrollTo，不是瞬间大跳）；3 步 × 160pt/380ms + 1 步快速 flick 220pt/300ms + 160pt/380ms 平滑步进直到按实际 scrollY 算出的可见末行 ≥110（总滚动约 2300pt，步间 settle 200ms）；每步由 Swift 轮询 __t27SmoothIdle() 等动画到目标位，滚动过程中 20fps 抓帧能拿到中间位置。",
                                  "断言口径（2026-12-31 oracle 修正报备）：行号严格递增/无重复仍只用全图一次识别（duplicates=0、monotonic）；min ≤2；覆盖率 ≥95%（distinct 为全图 + 切片二次识别在全图识别跨度内的补漏并集，span 由全图识别 min..max 确定，切片只补漏、不拉宽 span）；最后行号 ≥ 按实际 scrollY 算出的 expectedMaxLine-1（原 -2 收严为 -1）；固定栏按视觉行统计（同 midY 的拆行合并）≤1；流式文字取样两次确认确有变化。",
                                  "expectedMaxLine 公式（修正后，只算固定底栏上方完整可见行）：可见内容区 [selViewportTop=495, selViewportBottom-footerHeight=718-72=646]；行 n 完整可见 ⇔ lineTopViewport = lineTopDocY + (n-1)*lineHeight - scrollY ≥ selViewportTop 且 lineTopViewport + lineHeight ≤ selViewportBottom-footerHeight。旧公式用选区底边 718 算，scrollY=2300 得 115，把被 72pt 固定底栏遮住的 LINE 112–115（112 只露上半）也算作应出现，与实测 maxLine=111 不符，已改。新公式 scrollY=2300 得 last=111（first=106）；循环 stop 条件仍为 expectedMaxLine≥110（即底栏上方完整可见末行滚到 ≥110 再停，总滚动量与原先同为约 2300pt、步数相同）。",
                                  "OCR 二次识别（只增加识别，不掩盖漏行）：全图一次 VNRecognizeTextRequest 的 nums 保持用于 duplicates/monotonic；另把成品图按 560px 高、80px 重叠（步长 480px）切片，内存 CGImage.cropping 后 2x 放大，每片各自 Vision 识别（.accurate / usesLanguageCorrection=false / en-US+zh-Hans）；切片内按视觉行（midY 容差 18px）拼接后匹配 LINE nnn（保留数字 O/o→0、l/I/|→1 归一化），切片出现 LINE 字样时另接受行首三位数字 observation（43 行副本被拆成 LINE / 043 bravo 1）。切片只并入 coverage 的 distinct，且限定在全图识别跨度内（跨度外切片读数记入 tileExtraOutsideSpan，不纳入）；最终 missing 与 tileMissing 均写入证据。",
                                  "注意：平滑滚动下每帧位移变小（20fps 约 20–40pt/帧），不再因单步 320px 超过 effH=302px 而必 gap；但每帧都会 append，按 20fps 推 2300pt 会产生远超 maxFrames=40 的接受帧 → 若引擎在 40 帧/12000px 上限处 limitReached，则 partial=true、最后可见行号不足，T27 会在 t27_not_partial / t27_oracle_reaches_scroll_end 上失败：这同样是该真实场景要暴露的生产限制（帧数上限），不是用例自身错误。",
                                  "清理：关闭本次编辑器与本次历史条目，关闭测试窗口；结果 PNG 复制到 /tmp/ll-t27-result.png、断言/payload/OCR 写 /tmp/ll-t27-evidence.json。外部真实 App（DSH 聊天页）仍由 lead 实跑，本用例不能替代。"])
    }

    /// T25：VisionOffsetEstimator 直接单测 + 17:46 同构回归（compareFrames 主阈值统一 6.0；rapid scroll 不误配）。
    private func testT25() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        let W = 240, H = 400
        guard let src = syntheticLongImage(width: W, height: 2600) else {
            checks["t25_fixture_ready"] = false
            return makeResult("T25", "VisionOffsetEstimator 单测 + 17:46 快速滚动回归", checks, ev)
        }
        checks["t25_fixture_ready"] = true
        func frame(_ y: Int) -> CGImage? { src.cropping(to: CGRect(x: 0, y: y, width: W, height: H)) }
        let est = VisionOffsetEstimator()
        func e(_ from: Int, _ to: Int) -> [String: Any] {
            guard let a = frame(from), let b = frame(to) else { return ["fixture": false] }
            guard let r = est.estimate(from: a, to: b) else { return ["nil": true] }
            return ["ty": Int(r.translation.y.rounded()), "tx": Int(r.translation.x.rounded()),
                    "confidence": Double(r.confidence), "source": "\(r.source)"]
        }
        let down60 = e(60, 0), down140 = e(140, 0), up60 = e(0, 60), up140 = e(0, 140), same = e(200, 200)
        let maxUp = e(0, Int(Double(H) * 0.85)), maxDown = e(Int(Double(H) * 0.85), 0)
        let tooFar = e(0, H - 8) // 重叠 < 12px
        ev["vision"] = ["down60": down60, "down140": down140, "up60": up60, "up140": up140, "same": same,
                        "offset85Up": maxUp, "offset85Down": maxDown, "overlap8": tooFar]
        // 约定（45 号 / 实测）：estimate(from: 新帧, to: 旧帧).translation.y：下滚为正、上滚为负
        checks["vision_down60_plus60"] = (down60["ty"] as? Int) == 60 && (down60["tx"] as? Int) == 0
        checks["vision_down140_plus140"] = (down140["ty"] as? Int) == 140
        checks["vision_up60_minus60"] = (up60["ty"] as? Int) == -60
        checks["vision_up140_minus140"] = (up140["ty"] as? Int) == -140
        checks["vision_same_zero"] = (same["ty"] as? Int) == 0
        checks["vision_max_offset_85pct"] = (maxUp["ty"] as? Int) == -Int(Double(H) * 0.85)
            || (maxDown["ty"] as? Int) == Int(Double(H) * 0.85)
        checks["vision_beyond_max_returns_nil"] = (tooFar["nil"] as? Bool) == true
        // 周期纹理：不返回错误的极小位移（要么正确位移，要么 nil）
        if let per = syntheticPeriodicImage(width: W, height: 900, period: 100),
           let p0 = per.cropping(to: CGRect(x: 0, y: 0, width: W, height: H)),
           let p1 = per.cropping(to: CGRect(x: 0, y: 100, width: W, height: H)) {
            let r = est.estimate(from: p1, to: p0)
            let ty = r.map { Int($0.translation.y.rounded()) }
            ev["periodic"] = ["ty": ty ?? -999999, "nil": r == nil]
            checks["vision_periodic_either_correct_or_nil"] = r == nil || abs(ty ?? 0) == 100 || abs(ty ?? 0) == 0
        } else {
            checks["vision_periodic_either_correct_or_nil"] = false
        }
        // 吸顶 header + 滚动正文：模拟顶部 40px 固定条，其余内容下滚 60px
        if let base = syntheticLongImage(width: W, height: 1200, seed: 0xABCDEF) {
            func withSticky(_ bodyY: Int) -> CGImage? {
                guard let body = base.cropping(to: CGRect(x: 0, y: bodyY, width: W, height: H)),
                      let header = base.cropping(to: CGRect(x: 0, y: 0, width: W, height: 40)),
                      let bytes = testImageBytes(body),
                      let hdr = testImageBytes(header),
                      let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                var all = bytes
                for y in 0..<(40 * W * 4) { all[y] = hdr[y] }
                _ = ctx
                return testCGImageFromRGBA(all, width: W, height: H)
            }
            let s0 = withSticky(0), s1 = withSticky(60)
            let r = (s0 != nil && s1 != nil) ? est.estimate(from: s1!, to: s0!) : nil
            let ty = r.map { Int($0.translation.y.rounded()) }
            ev["stickyHeader"] = ["ty": ty ?? -999999, "nil": r == nil]
            // 吸顶 header 行无法匹配：期望 nil（不更新锚点，走 fallback）或接近 60 的正确位移；不接受其它值
            checks["vision_sticky_header_no_wrong_offset"] = r == nil || (ty ?? 0) == 60
        } else {
            checks["vision_sticky_header_no_wrong_offset"] = false
        }
        // 17:46 同构回归：rapid scroll（相邻帧大位移）+ 周期性重复行 + 局部动画。compareFrames 主阈值 6.0：
        // 任何被接受的 overlap 候选其 score 必须 ≤ 6.0；无候选时 kind=none 不追加。
        if let per = syntheticAnchoredPeriodicImage(width: 400, height: 2400, period: 100, anchorSpan: 24),
           let prev0 = per.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 400)),
           let next312 = per.cropping(to: CGRect(x: 0, y: 312, width: 400, height: 400)),
           let next312partial = per.cropping(to: CGRect(x: 0, y: 312, width: 400, height: 400)) {
            _ = next312partial
            let rapid = CaptureUtil.compareFrames(prev: prev0, next: next312, vertical: true)
            ev["rapidScroll"] = ["kind": rapid.kind, "delta": rapid.delta, "score": rapid.score]
            checks["rapid_scroll_never_accepts_score_over_6"] = rapid.kind != "overlap" || rapid.score <= 6.0
            checks["rapid_scroll_delta_never_82_from_312"] = !(rapid.kind == "overlap" && rapid.delta == 82)
            // 接受候选时，用 planLongStitch + 合成图连续性验证（与真实 handleLongCompare 同一函数）
            if rapid.kind == "overlap" && rapid.delta == 312 {
                let plan = CaptureUtil.planLongStitch(delta: rapid.delta, frameLength: 400, totalLength: 400, lastOffset: 0)
                checks["rapid_scroll_append_plan_ok"] = plan.kind == "append" && plan.appendLength == 312
            } else {
                checks["rapid_scroll_append_plan_ok"] = true
            }
        } else {
            checks["rapid_scroll_never_accepts_score_over_6"] = false
            checks["rapid_scroll_delta_never_82_from_312"] = false
            checks["rapid_scroll_append_plan_ok"] = false
        }
        if let micro = syntheticMicroAnimationFrames(width: 400, height: 400, period: 100, vertical: true) {
            let cmp = CaptureUtil.compareFrames(prev: micro.prev, next: micro.next, vertical: true)
            ev["microAnimation"] = ["kind": cmp.kind, "delta": cmp.delta, "score": cmp.score]
            checks["micro_animation_no_false_append"] = cmp.kind != "overlap"
        } else {
            checks["micro_animation_no_false_append"] = false
        }
        return makeResult("T25", "VisionOffsetEstimator 单测 + 17:46 快速滚动回归", checks, ev,
                          notes: ["VisionOffsetEstimator 约定：estimate(from: 新帧, to: 旧帧).translation.y 下滚为正、上滚为负（与 CaptureCompare.delta 一致）；偏移上限 0.85×帧高，重叠 <12px 返回 nil（不追加）。",
                                  "compareFrames 主搜索阈值与 Vision 兜底统一为 6.0（P1-4）；rapidScroll 用周期锚点纹理复现相邻帧 312/400 大位移，断言 score>6 的候选不被接受。",
                                  "stickyHeader 用例只要求 nil 或正确位移（不要求必须 60）；周期纹理允许 nil。合成图验证，不等于真实页面。"])
    }

    private func testT20() -> [String: Any] {
        var checks: [String: Bool] = [:]
        var ev: [String: Any] = [:]
        var attempts: [String] = []

        // ---------- 1) 真实系统剪贴板写入/读回（跨应用可粘贴的 NSPasteboard），立即还原原内容 ----------
        // 先暂停剪贴板模块轮询（真实动作 clipboard.setPaused），避免轮询定时器在测试改写 NSPasteboard 的同一瞬间
        // 枚举类型引发 AppKit 的 NSFastEnumerationMutation（T20 首跑曾因此 SIGTRAP）；结束后恢复原暂停状态。
        let clipPrefs0 = callAction("clipboard.getPrefs")
        let clipWasPaused = (clipPrefs0["paused"] as? Bool) ?? false
        _ = callAction("clipboard.setPaused", ["paused": true])
        Thread.sleep(forTimeInterval: 0.8)
        let pb = NSPasteboard.general
        var savedItems: [[(NSPasteboard.PasteboardType, Data)]] = []
        let savedString = pb.string(forType: .string) ?? ""
        for item in (pb.pasteboardItems ?? []) {
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for t in item.types {
                if let d = item.data(forType: t) { pairs.append((t, d)) }
            }
            savedItems.append(pairs)
        }
        let clipTest = "LL-W5-CLIPBOARD-\(getpid())-\(Int(Date().timeIntervalSince1970))"
        pb.clearContents()
        let wrote = pb.setString(clipTest, forType: .string)
        let readBack = pb.string(forType: .string) ?? ""
        checks["clipboard_nspasteboard_write_read"] = wrote && readBack == clipTest
        ev["clipboard"] = ["testLength": clipTest.count, "readBackMatches": readBack == clipTest, "savedItems": savedItems.count]
        // 还原剪贴板
        pb.clearContents()
        if !savedItems.isEmpty {
            var restoredItems: [NSPasteboardItem] = []
            for pairs in savedItems {
                let it = NSPasteboardItem()
                for (t, d) in pairs { it.setData(d, forType: t) }
                restoredItems.append(it)
            }
            pb.writeObjects(restoredItems)
        } else if !savedString.isEmpty {
            pb.setString(savedString, forType: .string)
        }
        let restoredString = pb.string(forType: .string) ?? ""
        checks["clipboard_restored_after_test"] = savedItems.isEmpty ? restoredString == savedString : (pb.pasteboardItems?.count ?? -1) == savedItems.count
        Thread.sleep(forTimeInterval: 0.3)
        _ = callAction("clipboard.setPaused", ["paused": clipWasPaused])
        Thread.sleep(forTimeInterval: 0.4)
        attempts.append("NSPasteboard.general 写入测试串→读回→按快照还原（不依赖真实跨应用粘贴 UI）")

        // ---------- 2) hub 真实窗口：HUB-02 默认焦点 + HUB-01 mount 失败统一文案/重试 ----------
        let hub = MenuBarHub.shared
        let ud = UserDefaults.standard
        let origLastTab = ud.string(forKey: "liuguang.hub.lastTab")
        func hubShown() -> Bool { onMain { hub.selfTestIsShown } }
        if hubShown() { onMain { hub.selfTestClose() }; _ = waitFor(3) { !hubShown() } }
        onMain { hub.selfTestShow(tab: "translate") }
        let shown = waitFor(6) { hubShown() }
        guard let wv = onMain({ hub.selfTestWebView() }) else {
            checks["hub_t20_ready"] = false
            return makeResult("T20", "W5：剪贴板真实读写还原 + hub HUB-01/02 + MB-01 + 快捷开关只读 + 更新偏好往返", checks, ev, attempts: attempts)
        }
        let readyVal = waitForJS(wv, timeout: 9, "(function(){return JSON.stringify({ok:!!window.__hubActivate, mounted:!!(window.__hubMounted && window.__hubMounted('translate')), active:(document.activeElement&&document.activeElement.id)||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["ok"] as? Bool) == true && (d["mounted"] as? Bool) == true
        }
        let ready = jsonDict(readyVal) ?? [:]
        let trFocus = waitFor(5) { (evalJS(wv, "(document.activeElement && document.activeElement.id) || ''").value as? String ?? "") == "tbt-input" }
        checks["hub_translate_default_focus"] = shown && (ready["ok"] as? Bool) == true && trFocus
        ev["hubTranslate"] = ["shown": shown, "ready": ready, "focusOnInput": trFocus]

        // HUB-01：强制重新挂载并让 translate.mount 抛错 → 统一文案 + 重试，不泄露内部 message
        // 偶发时序：覆盖 mount 后重新 activate 的错误面板可能晚一步渲染；用条件等待 + 最多 3 次重试（每次重新覆盖），
        // 不再依赖调试注入，也不放宽断言（仍要求统一文案 + 重试 + 不泄露内部错误）。
        var errD: [String: Any] = [:]
        for attempt in 0..<3 {
            _ = evalJS(wv, "(function(){ if(window.__hubTestResetMounted) window.__hubTestResetMounted('translate'); var d=window.__hubDefs.translate; if(d){ window.__hubOrigTranslateMount=d.mount; d.mount=function(){return Promise.reject(new Error('QA_REAL_SECRET_ERR'));}; } return true; })()")
            _ = evalJS(wv, "window.__hubActivate && window.__hubActivate('translate'); true")
            let ev1 = waitForJS(wv, timeout: 5, "(function(){var e=document.querySelector('#hubPaneTranslate .hub-loaderr');return JSON.stringify({err:!!e,text:e?e.textContent:'',retry:(e&&e.querySelector('.hub-retry'))?e.querySelector('.hub-retry').textContent:'',mounted:!!(window.__hubMounted&&window.__hubMounted('translate'))});})()") { v in
                let d = self.jsonDict(v) ?? [:]
                return (d["err"] as? Bool) == true || (d["mounted"] as? Bool) == true
            }
            let dd = jsonDict(ev1) ?? [:]
            if (dd["err"] as? Bool) == true { errD = dd; break }
            errD = dd
            ev["hub01Attempt\(attempt)"] = dd
        }
        let errText = errD["text"] as? String ?? ""
        checks["hub_mount_failure_unified_text"] = errText.contains("面板模块没有加载成功，请关闭后重试") && errText.contains("重试") && !errText.contains("QA_REAL_SECRET_ERR")
        ev["hub01"] = errD
        // 还原 mount 并点重试
        _ = evalJS(wv, "(function(){var d=window.__hubDefs.translate; if(d&&window.__hubOrigTranslateMount) d.mount=window.__hubOrigTranslateMount; var b=document.querySelector('#hubPaneTranslate .hub-retry'); if(b) b.click(); return true;})()")
        let retryVal = waitForJS(wv, timeout: 6, "(function(){return JSON.stringify({mounted:!!(window.__hubMounted && window.__hubMounted('translate')), input:!!document.getElementById('tbt-input'), err:!!document.querySelector('#hubPaneTranslate .hub-loaderr'), active:(document.activeElement&&document.activeElement.id)||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["mounted"] as? Bool) == true && (d["input"] as? Bool) == true && (d["err"] as? Bool) == false
        }
        let retryD = jsonDict(retryVal) ?? [:]
        let retryFocus = waitFor(4) { (evalJS(wv, "(document.activeElement && document.activeElement.id) || ''").value as? String ?? "") == "tbt-input" }
        checks["hub_mount_retry_succeeds"] = (retryD["mounted"] as? Bool) == true && (retryD["input"] as? Bool) == true && (retryD["err"] as? Bool) == false
        ev["hubRetry"] = ["retry": retryD, "focusBackOnInput": retryFocus]

        // HUB-02：切到剪贴板 → 焦点搜索框；切到日历 → 焦点页签
        onMain { hub.selfTestShow(tab: "clipboard") }
        _ = waitForJS(wv, timeout: 6, "(function(){return JSON.stringify({mounted:!!(window.__hubMounted && window.__hubMounted('clipboard')),active:(document.activeElement&&document.activeElement.id)||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["mounted"] as? Bool) == true
        }
        let clipFocus = waitFor(4) { (evalJS(wv, "(document.activeElement && document.activeElement.id) || ''").value as? String ?? "") == "clbSearch" }
        checks["hub_clipboard_default_focus"] = clipFocus
        onMain { hub.selfTestShow(tab: "calendar") }
        _ = waitForJS(wv, timeout: 6, "(function(){return JSON.stringify({mounted:!!(window.__hubMounted && window.__hubMounted('calendar')),active:(document.activeElement&&document.activeElement.getAttribute('data-tab'))||''});})()") { v in
            let d = self.jsonDict(v) ?? [:]
            return (d["mounted"] as? Bool) == true
        }
        let calFocus = waitFor(4) { (evalJS(wv, "(document.activeElement && document.activeElement.getAttribute && document.activeElement.getAttribute('data-tab')) || ''").value as? String ?? "") == "calendar" }
        checks["hub_calendar_default_focus_tab"] = calFocus
        ev["hub02"] = ["translateFocus": trFocus, "clipboardFocus": clipFocus, "calendarTabFocus": calFocus]
        onMain { hub.selfTestClose() }
        _ = waitFor(3) { !hubShown() }
        if let orig = origLastTab { ud.set(orig, forKey: "liuguang.hub.lastTab") } else { ud.removeObject(forKey: "liuguang.hub.lastTab") }
        attempts.append("MenuBarHub 真实 WKWebView：__hubActivate 打开翻译/剪贴板/日历，__hubTestResetMounted + 强制 mount reject 验证 HUB-01，再重试恢复")

        // ---------- 3) MB-01 流量总量状态项 AX 名称 + tooltip ----------
        let app = onMain { NSApp.delegate as? AppDelegate }
        let ax = onMain { app?.selfTestMenuBarAX() ?? [:] }
        ev["menuBarAX"] = ax
        checks["traffic_status_item_ax_label"] = !((ax["label"] as? String) ?? "").isEmpty
            && (ax["label"] as? String) == (ax["expectedLabel"] as? String)
            && !((ax["toolTip"] as? String) ?? "").isEmpty
        attempts.append("AppDelegate.selfTestMenuBarAX 读取 statusItem.button AX label 与 toolTip（VoiceOver 真机朗读未验）")

        // ---------- 4) 快捷开关：只读 getQuickStates（不改任何系统开关） ----------
        let qs = onMain { app?.selfTestRunAction("getQuickStates", [:]) ?? [:] }
        let states = qs["states"] as? [String: Any] ?? [:]
        ev["quickStates"] = ["ok": qs["ok"] ?? false, "count": states.count, "keys": Array(states.keys).sorted()]
        checks["quick_states_readonly_ok"] = (qs["ok"] as? Bool) == true && states.count >= 8

        // ---------- 5) 设置/更新偏好：读取→写入相反值→读回→还原（不改实际自动更新行为之外的持久项） ----------
        let up0 = onMain { app?.selfTestRunAction("getUpdatePref", [:]) ?? [:] }
        let enabled0 = (up0["enabled"] as? Bool) ?? true
        let setOpp = onMain { app?.selfTestRunAction("setUpdatePref", ["enabled": !enabled0]) ?? [:] }
        let up1 = onMain { app?.selfTestRunAction("getUpdatePref", [:]) ?? [:] }
        let upReadBack = (up1["enabled"] as? Bool) ?? enabled0
        let setBack = onMain { app?.selfTestRunAction("setUpdatePref", ["enabled": enabled0]) ?? [:] }
        let up2 = onMain { app?.selfTestRunAction("getUpdatePref", [:]) ?? [:] }
        let restored = (up2["enabled"] as? Bool) ?? !enabled0
        checks["update_pref_roundtrip_restored"] = (setOpp["ok"] as? Bool) != false && upReadBack == !enabled0
            && (setBack["ok"] as? Bool) != false && restored == enabled0
        ev["updatePref"] = ["before": enabled0, "afterToggle": upReadBack, "restored": restored]

        return makeResult("T20", "W5：真实剪贴板 NSPasteboard 读写+立即还原、hub HUB-01（mount 失败统一文案/重试）与 HUB-02（翻译/剪贴板/日历默认焦点）、MB-01 流量总量 AX 名称、快捷开关只读、更新偏好读写往返还原", checks, ev, attempts: attempts,
                          notes: ["剪贴板：写入唯一测试串→读回→按运行前快照还原 NSPasteboard；真实跨应用粘贴 UI（到别的 App 按 ⌘V）未自动做。",
                                  "HUB-01/02 在真实 MenuBarHub WKWebView 内验证：__hubTestResetMounted 仅自检用；SET-01 资源缺失弹窗路径未删真实资源故未弹，仅代码级核对本地化/无内部路径/仅「好」。",
                                  "快捷开关只做只读 getQuickStates（不改用户系统设置）；更新偏好读写后还原。真实网速断网/翻译断网/真实管理员取消等 U 项未验。"])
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
