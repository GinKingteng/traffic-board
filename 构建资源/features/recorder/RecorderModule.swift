import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import ScreenCaptureKit
import Carbon

// 屏幕录制模块（RecorderModule）
// - 基于 ScreenCaptureKit + AVAssetWriter 录制 H.264 MP4（macOS 12.3+）。
// - 系统声音：macOS 13+ 通过 SCStream 音频输出抓取；低版本禁用。
// - 麦克风：AVCaptureSession + AVCaptureAudioDataOutput，作为独立音轨合入 MP4。
// - 所有窗口/派发均在主线程；采样回调在各自的串行队列。
// 注意：本文件只依赖 FeatureCore.swift 中的 FeatureModule / currentLanguage / featureDataDir。

// MARK: - 本地化与参数工具

private func recL(_ zh: String, _ en: String) -> String {
    return currentLanguage().hasPrefix("zh") ? zh : en
}

private let recMoviesFolderName = "流光拾账录屏"

private func recDisplayID(for screen: NSScreen) -> CGDirectDisplayID? {
    return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
}

private func recScreen(for displayID: CGDirectDisplayID) -> NSScreen? {
    return NSScreen.screens.first { recDisplayID(for: $0) == displayID }
}

private func recFormatDuration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%02d:%02d", m, s)
}

private func recParamBool(_ params: [String: Any], _ key: String, fallback def: Bool) -> Bool {
    if let n = params[key] as? NSNumber { return n.boolValue }
    if let s = params[key] as? String {
        let l = s.lowercased()
        if ["1", "true", "yes", "on"].contains(l) { return true }
        if ["0", "false", "no", "off"].contains(l) { return false }
    }
    return def
}

private func recParamInt(_ params: [String: Any], _ key: String) -> Int? {
    if let n = params[key] as? NSNumber { return n.intValue }
    if let s = params[key] as? String, let v = Int(s) { return v }
    return nil
}

private func recParamDouble(_ params: [String: Any], _ key: String) -> Double? {
    if let n = params[key] as? NSNumber { return n.doubleValue }
    if let s = params[key] as? String, let v = Double(s) { return v }
    return nil
}

// MARK: - R-04 录屏过滤规划（纯函数，SelfTest 可直接断言）

/// 录屏 SCContentFilter 的 exceptingWindows 候选：只有当前可见的启动台 overlay / 菜单栏面板 popover
/// 的窗口号才能作为"例外"被录到。其余本 App 窗口一律随应用级排除被 SCK 抹掉（截图遮罩/选区框/编辑器/
/// 长截图控制条/钉图/录屏控制条），也包括录制中新建的窗口。
func recorderCaptureExceptionWindowNumbers(launcherWindowNumber: Int?, hubPopoverWindowNumber: Int?) -> Set<Int> {
    var s = Set<Int>()
    if let n = launcherWindowNumber, n > 0 { s.insert(n) }
    if let n = hubPopoverWindowNumber, n > 0 { s.insert(n) }
    return s
}

/// 本 App 的窗口号集合里，仍被录屏排除的窗口号 = 本 App 窗口号 - 例外窗口号。
/// 用于校验"排除本 App 应用 + 例外启动台/日历"的语义：控制条/编辑器/遮罩等必须在排除集里，启动台/日历不在。
func recorderExcludedOwnWindowNumbers(ownWindowNumbers: Set<Int>, exceptingWindowNumbers: Set<Int>) -> Set<Int> {
    return ownWindowNumbers.subtracting(exceptingWindowNumbers)
}

// MARK: - 数据类型

private struct RecorderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct RecorderOptions {
    var mode: String = "full"
    var systemAudio: Bool = false
    var microphone: Bool = false
    var quality: String = "high"
    var countdown: Int = 3
    var showCursor: Bool = true
}

private struct RecorderTarget {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let localRect: CGRect
    let options: RecorderOptions
}

private struct RecorderSessionInfo {
    let id: String
    let path: String
    let name: String
    let mode: String
    let quality: String
    let width: Int
    let height: Int
    let systemAudio: Bool
    let microphone: Bool
    let screenName: String
}

private struct RecorderQualityPlan {
    let width: Int
    let height: Int
    let bitrate: Int

    static func make(points: CGSize, backingScale: CGFloat, quality: String) -> RecorderQualityPlan {
        let high = quality != "standard"
        // 高画质：Retina 按原生像素（至少 1x）；标准：逻辑点 1x（Retina 上为一半像素）。
        var scale: CGFloat = high ? max(1.0, backingScale) : min(1.0, max(0.5, backingScale))
        var pw = max(2.0, points.width * scale)
        var ph = max(2.0, points.height * scale)
        let maxSide: CGFloat = high ? 3840.0 : 1920.0
        let longest = max(pw, ph)
        if longest > maxSide {
            let k = maxSide / longest
            pw *= k
            ph *= k
        }
        scale = 1.0
        var w = Int(pw.rounded())
        var h = Int(ph.rounded())
        if w % 2 != 0 { w -= 1 }
        if h % 2 != 0 { h -= 1 }
        w = max(2, w)
        h = max(2, h)
        let bpp: Double
        let cap: Int
        let floorBitrate: Int
        if high {
            bpp = 0.12
            cap = 20_000_000
            floorBitrate = 4_000_000
        } else {
            bpp = 0.10
            cap = 8_000_000
            floorBitrate = 1_500_000
        }
        let raw = Double(w) * Double(h) * 30.0 * bpp
        let bitrate = max(floorBitrate, min(cap, Int(raw)))
        return RecorderQualityPlan(width: w, height: h, bitrate: bitrate)
    }
}

private struct RecorderFinishResult {
    let url: URL
    let error: String?
    let frames: Int
    let fileSize: Int64
}

private final class RecorderFinishBox {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: RecorderFinishResult?

    func deliver(_ r: RecorderFinishResult) {
        lock.lock()
        result = r
        lock.unlock()
        semaphore.signal()
    }

    func wait(_ timeout: TimeInterval) -> RecorderFinishResult? {
        _ = semaphore.wait(timeout: .now() + timeout)
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

// MARK: - 交互窗口（非 12.3 专属）

/// 可成为 key 的无边框覆盖窗口（用于 Esc / 鼠标拖拽选区）。
/// REC-05：自绘 HUD 控件的可访问元素（VoiceOver 可读出并激活）。
private final class RecorderA11yElement: NSAccessibilityElement {
    var onPress: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

private func recA11yButton(label: String, owner: NSView, rect: NSRect, press: @escaping () -> Void) -> RecorderA11yElement {
    let e = RecorderA11yElement()
    e.setAccessibilityRole(.button)
    e.setAccessibilityLabel(label)
    e.setAccessibilityParent(owner)
    let local = owner.convert(rect, to: nil)
    e.setAccessibilityFrame(owner.window?.convertToScreen(local) ?? local)
    e.onPress = press
    return e
}

private func recA11yStaticText(label: String, owner: NSView, rect: NSRect) -> NSAccessibilityElement {
    let e = NSAccessibilityElement()
    e.setAccessibilityRole(.staticText)
    e.setAccessibilityLabel(label)
    e.setAccessibilityParent(owner)
    let local = owner.convert(rect, to: nil)
    e.setAccessibilityFrame(owner.window?.convertToScreen(local) ?? local)
    return e
}

private func recA11ySnap(_ view: NSView, children: [Any]) -> [String: Any] {
    let kids: [[String: Any]] = children.map { c in
        if let e = c as? NSAccessibilityElement {
            return ["role": e.accessibilityRole()?.rawValue ?? "", "label": e.accessibilityLabel() ?? ""]
        }
        return ["role": "", "label": ""]
    }
    return ["role": view.accessibilityRole()?.rawValue ?? "", "label": view.accessibilityLabel() ?? "", "children": kids]
}

private final class RecorderOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private enum RecorderSelectionResult {
    case selected(displayID: CGDirectDisplayID, rect: CGRect)
    case cancelled
}

/// 拖拽选区覆盖层。视图 isFlipped：坐标原点在左上角，单位是屏幕逻辑点，
/// 与 SCStreamConfiguration.sourceRect 的坐标系一致。
private final class RecorderOverlayView: NSView {
    let displayID: CGDirectDisplayID
    let zh: Bool
    var onSelected: ((CGDirectDisplayID, CGRect) -> Void)?
    var onCancelled: (() -> Void)?
    private var dragStart: NSPoint?
    private var selection: NSRect?
    private var tooSmall = false

    init(frame: NSRect, displayID: CGDirectDisplayID, zh: Bool) {
        self.displayID = displayID
        self.zh = zh
        super.init(frame: frame)
        setupA11y()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupA11y() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let label = zh ? "录制区域选择：请框选录屏范围，或按回车键录制整屏，Esc 取消" : "Recording area selection: select the area to record, or press Return to record the whole screen; Esc to cancel"
        setAccessibilityLabel(label)
        setAccessibilityHelp(label)
        let cancel = recA11yButton(label: zh ? "取消录制" : "Cancel recording", owner: self,
                                   rect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)) { [weak self] in
            self?.onCancelled?()
        }
        setAccessibilityChildren([cancel])
    }

    func a11ySnapshot() -> [String: Any] {
        return recA11ySnap(self, children: (accessibilityChildren() as? [Any]) ?? [])
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func clampPoint(_ p: NSPoint) -> NSPoint {
        return NSPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let p = clampPoint(convert(event.locationInWindow, from: nil))
        dragStart = p
        selection = nil
        tooSmall = false
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let cur = clampPoint(convert(event.locationInWindow, from: nil))
        selection = NSRect(x: min(start.x, cur.x), y: min(start.y, cur.y), width: abs(cur.x - start.x), height: abs(cur.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        let cur = clampPoint(convert(event.locationInWindow, from: nil))
        dragStart = nil
        let r = NSRect(x: min(start.x, cur.x), y: min(start.y, cur.y), width: abs(cur.x - start.x), height: abs(cur.y - start.y)).integral.intersection(bounds)
        if r.width >= 24 && r.height >= 24 {
            selection = r
            onSelected?(displayID, r)
        } else {
            selection = nil
            tooSmall = true
            needsDisplay = true
        }
    }

    /// 自检专用：不走真实鼠标事件，直接以拖拽收尾的同一结果回调选区。
    func selfTestSelect(_ r: NSRect) {
        let clamped = r.intersection(bounds)
        guard clamped.width >= 24, clamped.height >= 24 else { return }
        dragStart = NSPoint(x: clamped.minX, y: clamped.minY)
        selection = clamped
        tooSmall = false
        onSelected?(displayID, clamped)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancelled?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelled?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSColor(calibratedWhite: 0.0, alpha: 0.38)
        let accent = NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.97, alpha: 1.0)
        if let sel = selection?.intersection(bounds), sel.width > 1, sel.height > 1 {
            let path = NSBezierPath(rect: bounds)
            path.appendRect(sel)
            path.windingRule = .evenOdd
            dim.setFill()
            path.fill()

            let border = NSBezierPath(rect: sel.insetBy(dx: -0.75, dy: -0.75))
            border.lineWidth = 1.5
            accent.setStroke()
            border.stroke()

            let label = "\(Int(sel.width.rounded())) × \(Int(sel.height.rounded()))"
            var topY = sel.maxY + 8
            if topY + 30 > bounds.height { topY = max(4, sel.minY - 32) }
            drawBubble(label, centerX: sel.midX, topY: topY, fill: NSColor(calibratedWhite: 0.07, alpha: 0.84))
        } else {
            dim.setFill()
            bounds.fill()
        }

        let hint: String
        if tooSmall {
            hint = zh ? "选区太小，请重新拖拽选择" : "Area too small. Drag again to select."
        } else {
            hint = zh ? "请框选录屏范围  ·  按回车键录制整屏  ·  Esc 取消" : "Select the area to record  ·  Press Return to record the whole screen  ·  Esc to cancel"
        }
        drawBubble(hint, centerX: bounds.midX, topY: 64, fill: NSColor(calibratedWhite: 0.07, alpha: 0.88), fontSize: 20)
    }

    private func drawBubble(_ text: String, centerX: CGFloat, topY: CGFloat, fill: NSColor, fontSize: CGFloat = 13) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let str = text as NSString
        let size = str.size(withAttributes: attrs)
        let padX: CGFloat = 12
        let padY: CGFloat = 6
        var x = centerX - size.width / 2 - padX
        x = max(4, min(x, bounds.width - size.width - padX * 2 - 4))
        let y = max(4, min(topY, bounds.height - size.height - padY * 2 - 4))
        let rect = NSRect(x: x, y: y, width: size.width + padX * 2, height: size.height + padY * 2)
        let bp = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        fill.setFill()
        bp.fill()
        str.draw(at: NSPoint(x: rect.minX + padX, y: rect.minY + padY), withAttributes: attrs)
    }
}

/// 多屏框选控制器：每块屏幕一个覆盖窗口，任一屏幕设好选区或按 Esc 即结束。
private final class RecorderAreaSelector {
    private var windows: [NSWindow] = []
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var savedPolicy: NSApplication.ActivationPolicy?
    private let completion: (RecorderSelectionResult) -> Void
    private var finished = false

    init(zh: Bool, completion: @escaping (RecorderSelectionResult) -> Void) {
        self.completion = completion
        let screens = NSScreen.screens
        for (idx, screen) in screens.enumerated() {
            let win = RecorderOverlayWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.isReleasedWhenClosed = false
            win.hidesOnDeactivate = false
            win.ignoresMouseEvents = false
            let view = RecorderOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), displayID: recDisplayID(for: screen) ?? 0, zh: zh)
            view.autoresizingMask = [.width, .height]
            view.onSelected = { [weak self] displayID, rect in
                self?.finish(.selected(displayID: displayID, rect: rect))
            }
            view.onCancelled = { [weak self] in
                self?.finish(.cancelled)
            }
            win.contentView = view
            windows.append(win)
            _ = idx
        }
    }

    func show() {
        let app = NSApplication.shared
        let wasActive = app.isActive
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                self?.finish(.cancelled)
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 {   // 回车：不框选 → 录整屏（鼠标所在屏幕）
                self?.finishFullScreen()
                return nil
            }
            return event
        }
        // 2026-12-31（实录验证后改）：先临时降级为 accessory 并激活（在当前 Space 生效），再 orderFront 窗口；
        // 先建窗再激活会把窗口归到 App 起始桌面 Space（实测退出全屏后才看到选区）。
        let prev = NSApp.activationPolicy()
        if prev != .accessory { savedPolicy = prev; _ = NSApp.setActivationPolicy(.accessory) }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        for win in windows { win.orderFrontRegardless() }
        if let keyWindow = windows.last ?? windows.first {
            keyWindow.makeKey()
            keyWindow.makeFirstResponder(keyWindow.contentView)
        }
        // （旧注释）不激活 App（app.activate()/ignoringOtherApps 都会把用户从当前桌面切回 App 起始桌面）。
        // 窗口 canJoinAllSpaces+fullScreenAuxiliary+orderFrontRegardless 已在当前桌面显示，鼠标 acceptsFirstMouse 可直接框选；
        // 未激活时 Esc 用全局监听（有辅助功能权限时生效）。
        if globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                if event.keyCode == 53 { DispatchQueue.main.async { self?.finish(.cancelled) } }
                else if event.keyCode == 36 || event.keyCode == 76 { DispatchQueue.main.async { self?.finishFullScreen() } }
            }
        }
        _ = wasActive
    }

    /// 不框选直接回车：录鼠标所在屏幕的整屏（用户 2026-12-31 要求：录屏不沿用截图选区，自己框选或默认整屏）。
    private func finishFullScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let sc = screen, let did = recDisplayID(for: sc), did != 0 else { finish(.cancelled); return }
        finish(.selected(displayID: did, rect: CGRect(origin: .zero, size: sc.frame.size)))
    }

    func cancel() {
        finish(.cancelled, notify: false)
    }

    /// 自检专用：在当前选区浮层上直接完成一次选区（坐标为该浮层视图坐标，左上原点）。
    func selfTestSelect(rect: CGRect) {
        for win in windows {
            if let v = win.contentView as? RecorderOverlayView {
                v.selfTestSelect(NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
                return
            }
        }
    }

    private func finish(_ result: RecorderSelectionResult, notify: Bool = true) {
        if finished { return }
        finished = true
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        if let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            globalKeyMonitor = nil
        }
        if let p = savedPolicy { savedPolicy = nil; _ = NSApp.setActivationPolicy(p) }
        for win in windows { win.orderOut(nil); win.close() }
        windows.removeAll()
        if notify { completion(result) }
    }
}

private final class RecorderCountdownView: NSView {
    var seconds: Int = 3 { didSet { updateA11y(); needsDisplay = true } }
    var zh: Bool = true { didSet { updateA11y() } }
    var onCancel: (() -> Void)?
    private var cancelRect: NSRect {
        NSRect(x: (bounds.width - 116) / 2, y: bounds.height - 48, width: 116, height: 32)
    }

    func updateA11y() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let n = max(0, seconds)
        let label = zh ? "录制倒计时：还剩 \(n) 秒开始录制" : "Recording countdown: \(n) seconds until recording starts"
        setAccessibilityLabel(label)
        let cancel = recA11yButton(label: zh ? "取消录制" : "Cancel recording", owner: self, rect: cancelRect) { [weak self] in
            self?.onCancel?()
        }
        let num = recA11yStaticText(label: zh ? "还剩 \(n) 秒" : "\(n) seconds left", owner: self,
                                    rect: NSRect(x: (bounds.width - 80) / 2, y: 30, width: 80, height: 76))
        setAccessibilityChildren([num, cancel])
    }

    func a11ySnapshot() -> [String: Any] {
        return recA11ySnap(self, children: (accessibilityChildren() as? [Any]) ?? [])
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(cancelRect, cursor: .pointingHand)
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if cancelRect.contains(p) { onCancel?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let bg = NSBezierPath(roundedRect: r, xRadius: 20, yRadius: 20)
        NSColor(calibratedWhite: 0.07, alpha: 0.92).setFill()
        bg.fill()
        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        drawCentered(zh ? "即将开始录制" : "Recording starts in", y: 14, font: NSFont.systemFont(ofSize: 13, weight: .medium), color: NSColor(calibratedWhite: 1, alpha: 0.78))
        drawCentered("\(max(0, seconds))", y: 30, font: NSFont.systemFont(ofSize: 68, weight: .bold), color: .white)
        drawCentered(zh ? "秒后开始录制" : "seconds", y: 106, font: NSFont.systemFont(ofSize: 13, weight: .medium), color: NSColor(calibratedWhite: 1, alpha: 0.78))

        // 倒计时期间也能取消：一个小按钮，比等 3 秒开始后再去顶部控制条停更踏实
        let btn = NSBezierPath(roundedRect: cancelRect, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 1, alpha: 0.14).setFill()
        btn.fill()
        NSColor(calibratedWhite: 1, alpha: 0.26).setStroke()
        btn.lineWidth = 1
        btn.stroke()
        let text = (zh ? "取消录制" : "Cancel") as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                                                     .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.92)]
        let sz = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: cancelRect.midX - sz.width / 2, y: cancelRect.midY - sz.height / 2), withAttributes: attrs)
    }

    private func drawCentered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let str = text as NSString
        let size = str.size(withAttributes: attrs)
        str.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: y), withAttributes: attrs)
    }
}

private final class RecorderCountdownPanel {
    private let panel: NSPanel
    private let view: RecorderCountdownView

    init(screen: NSScreen, seconds: Int, zh: Bool) {
        let size = NSSize(width: 220, height: 190)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = false
        p.becomesKeyOnlyIfNeeded = true
        let v = RecorderCountdownView(frame: NSRect(origin: .zero, size: size))
        v.seconds = seconds
        v.zh = zh
        p.contentView = v
        let f = screen.frame
        p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2))
        self.panel = p
        self.view = v
    }

    var onCancel: (() -> Void)? {
        get { view.onCancel }
        set { view.onCancel = newValue }
    }
    func update(seconds: Int) { view.seconds = seconds; view.updateA11y() }
    var a11ySnapshot: [String: Any] { view.a11ySnapshot() }
    func show() { panel.orderFrontRegardless() }
    func close() { panel.orderOut(nil); panel.close() }
}

/// 独立置顶录制控制条：计时 + 暂停/继续 + 停止；可拖动，非激活面板，主窗口关闭后仍可操作。
private final class RecorderControlBarView: NSView {
    var elapsed: TimeInterval = 0 { didSet { updateA11y() } }
    var paused = false { didSet { updateA11y() } }
    var finishing = false { didSet { updateA11y() } }
    var saved = false { didSet { updateA11y() } }
    var preparing = false { didSet { updateA11y() } }
    var zh = true { didSet { updateA11y() } }
    var onStop: (() -> Void)?
    var onTogglePause: (() -> Void)?
    var onCancel: (() -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// REC-05：把自绘按钮/计时暴露成可访问元素（名称 + 角色 + 激活动作）。
    func updateA11y() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let timeStr = recFormatDuration(elapsed)
        var summary: String
        var kids: [Any] = []
        if finishing {
            if saved {
                summary = zh ? "录制已保存" : "Recording saved"
                kids.append(recA11yStaticText(label: zh ? "已保存" : "Saved", owner: self, rect: bounds))
            } else {
                summary = zh ? "正在保存录制" : "Saving the recording"
                kids.append(recA11yStaticText(label: zh ? "正在保存…" : "Saving…", owner: self, rect: bounds))
            }
        } else if preparing {
            summary = (zh ? "正在准备录制" : "Preparing to record") + " · " + timeStr
            let cancelLabel = zh ? "取消录制" : "Cancel recording"
            kids.append(recA11yButton(label: cancelLabel, owner: self, rect: stopRect) { [weak self] in self?.onCancel?() })
        } else {
            summary = (paused ? (zh ? "录制已暂停" : "Recording paused") : (zh ? "正在录制" : "Recording")) + " · " + timeStr
            kids.append(recA11yStaticText(label: zh ? "已录制 \(Int(elapsed.rounded())) 秒" : "\(Int(elapsed.rounded())) seconds recorded",
                                          owner: self, rect: NSRect(x: 30, y: 0, width: 90, height: bounds.height)))
            let pauseLabel = paused ? (zh ? "继续" : "Resume") : (zh ? "暂停" : "Pause")
            kids.append(recA11yButton(label: pauseLabel, owner: self, rect: pauseRect) { [weak self] in self?.onTogglePause?() })
            kids.append(recA11yButton(label: zh ? "停止" : "Stop", owner: self, rect: stopRect) { [weak self] in self?.onStop?() })
        }
        setAccessibilityLabel(summary)
        setAccessibilityChildren(kids)
    }

    func a11ySnapshot() -> [String: Any] {
        return recA11ySnap(self, children: (accessibilityChildren() as? [Any]) ?? [])
    }

    private var stopRect: NSRect {
        NSRect(x: bounds.width - 12 - 62, y: (bounds.height - 32) / 2, width: 62, height: 32)
    }
    private var pauseRect: NSRect {
        stopRect.offsetBy(dx: -(62 + 8), dy: 0)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if finishing { return }
        if preparing {
            // 准备阶段只有「取消」一个按钮，不能给不存在的暂停/停止加手型光标。
            addCursorRect(stopRect, cursor: .pointingHand)
        } else {
            addCursorRect(pauseRect, cursor: .pointingHand)
            addCursorRect(stopRect, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !finishing {
            if preparing {
                if stopRect.contains(p) { onCancel?(); return }
            } else {
                if stopRect.contains(p) { onStop?(); return }
                if pauseRect.contains(p) { onTogglePause?(); return }
            }
        }
        window?.performDrag(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let bgRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 16, yRadius: 16)
        NSColor(calibratedWhite: 0.08, alpha: 0.94).setFill()
        bgPath.fill()
        NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
        bgPath.lineWidth = 1
        bgPath.stroke()

        let midY = bounds.midY
        let dotColor: NSColor
        if finishing && saved {
            dotColor = NSColor(calibratedRed: 0.20, green: 0.72, blue: 0.42, alpha: 1)
        } else if finishing || preparing {
            dotColor = NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.97, alpha: 1)
        } else if paused {
            dotColor = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.25, alpha: 1)
        } else {
            dotColor = NSColor(calibratedRed: 0.97, green: 0.30, blue: 0.28, alpha: 1)
        }
        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 17, y: midY - 4.5, width: 9, height: 9)).fill()

        let timeStr = recFormatDuration(elapsed)
        let timeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: paused ? NSColor(calibratedRed: 1.0, green: 0.80, blue: 0.42, alpha: 1) : NSColor.white
        ]
        let ts = (timeStr as NSString).size(withAttributes: timeAttrs)
        (timeStr as NSString).draw(at: NSPoint(x: 34, y: midY - ts.height / 2), withAttributes: timeAttrs)

        if finishing {
            let text = saved ? (zh ? "已保存" : "Saved") : (zh ? "正在保存…" : "Saving…")
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.82)
            ]
            let s = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: bounds.width - 14 - s.width, y: midY - s.height / 2), withAttributes: attrs)
            return
        }

        let btnAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        if preparing {
            // 准备阶段（取屏幕内容、建流）还没有开始录制：只显示「准备中…」和可用的「取消」。
            // 以前这里画的是暂停/停止，但这一阶段点击不生效，属于假按钮。
            let text = zh ? "准备中…" : "Preparing…"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.82)
            ]
            let s = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: bounds.width - 12 - 62 - 10 - s.width, y: midY - s.height / 2), withAttributes: attrs)
            let cancelBg = NSBezierPath(roundedRect: stopRect, xRadius: 9, yRadius: 9)
            NSColor(calibratedRed: 0.93, green: 0.31, blue: 0.29, alpha: 0.96).setFill()
            cancelBg.fill()
            let cancelText = zh ? "取消" : "Cancel"
            let cs = (cancelText as NSString).size(withAttributes: btnAttrs)
            (cancelText as NSString).draw(at: NSPoint(x: stopRect.midX - cs.width / 2, y: stopRect.midY - cs.height / 2), withAttributes: btnAttrs)
            return
        }
        let pauseBg = NSBezierPath(roundedRect: pauseRect, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
        pauseBg.fill()
        let pauseText = paused ? (zh ? "继续" : "Resume") : (zh ? "暂停" : "Pause")
        let ps = (pauseText as NSString).size(withAttributes: btnAttrs)
        (pauseText as NSString).draw(at: NSPoint(x: pauseRect.midX - ps.width / 2, y: pauseRect.midY - ps.height / 2), withAttributes: btnAttrs)

        let stopBg = NSBezierPath(roundedRect: stopRect, xRadius: 9, yRadius: 9)
        NSColor(calibratedRed: 0.93, green: 0.31, blue: 0.29, alpha: 0.96).setFill()
        stopBg.fill()
        let stopText = zh ? "停止" : "Stop"
        let ss = (stopText as NSString).size(withAttributes: btnAttrs)
        (stopText as NSString).draw(at: NSPoint(x: stopRect.midX - ss.width / 2, y: stopRect.midY - ss.height / 2), withAttributes: btnAttrs)
    }
}

private final class RecorderControlPanel {
    private let panel: NSPanel
    private let view: RecorderControlBarView
    /// 录屏控制条窗口号：录制过滤只排除这一个窗口（不再排除整个本 App，启动台/日历等才能被录进去）。
    var windowNumber: Int { panel.windowNumber }

    init(screen: NSScreen, zh: Bool, elapsed: TimeInterval, paused: Bool) {
        let size = NSSize(width: 292, height: 54)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        let v = RecorderControlBarView(frame: NSRect(origin: .zero, size: size))
        v.zh = zh
        v.elapsed = elapsed
        v.paused = paused
        v.finishing = false
        v.preparing = false
        p.contentView = v
        let f = screen.frame
        var x = f.midX - size.width / 2
        x = max(f.minX + 8, min(x, f.maxX - size.width - 8))
        let y = f.maxY - size.height - 16
        p.setFrameOrigin(NSPoint(x: x, y: y))
        self.panel = p
        self.view = v
    }

    var onStop: (() -> Void)? {
        get { view.onStop }
        set { view.onStop = newValue }
    }
    var onTogglePause: (() -> Void)? {
        get { view.onTogglePause }
        set { view.onTogglePause = newValue }
    }
    var onCancel: (() -> Void)? {
        get { view.onCancel }
        set { view.onCancel = newValue }
    }

    func update(elapsed: TimeInterval, paused: Bool, finishing: Bool, preparing: Bool = false, saved: Bool = false) {
        view.elapsed = elapsed
        view.saved = saved
        view.finishing = finishing
        view.preparing = preparing
        view.paused = paused
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
        view.updateA11y()
    }

    var a11ySnapshot: [String: Any] { view.a11ySnapshot() }
    var snapshot: [String: Any] {
        return ["elapsed": view.elapsed, "paused": view.paused, "finishing": view.finishing,
                "preparing": view.preparing, "saved": view.saved, "label": view.accessibilityLabel() ?? "",
                "children": view.a11ySnapshot()["children"] ?? []]
    }

    func show() { panel.orderFrontRegardless() }
    func close() { panel.orderOut(nil); panel.close() }
}

// MARK: - 录制会话（ScreenCaptureKit + AVAssetWriter）

@available(macOS 12.3, *)
private final class RecorderSession: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    enum AudioKind { case system, mic }

    let outputURL: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    private let screenQueue = DispatchQueue(label: "com.liuguang.recorder.screen")
    private let systemAudioQueue = DispatchQueue(label: "com.liuguang.recorder.system-audio")
    private let micQueue = DispatchQueue(label: "com.liuguang.recorder.mic")
    private var scStream: SCStream?
    private var captureSession: AVCaptureSession?

    private let lock = NSLock()
    private var sessionStarted = false
    private var sessionStartPTS = CMTime.invalid
    private var timeOffset = CMTime.zero
    private var paused = false
    private var pauseStartHost = CMTime.invalid
    private var resumeCutOriginalPTS = CMTime.invalid
    private var lastVideoPTS = CMTime.invalid
    private var lastSystemAudioPTS = CMTime.invalid
    private var lastMicPTS = CMTime.invalid
    private var appendedVideoFrames = 0
    private var finishing = false
    private var finishCalled = false
    private var abortCalled = false

    var onUnexpectedStop: ((Error) -> Void)?

    /// R-04：录制中刷新例外窗口用的原始信息（当前采集的显示器、本 App 的 SCRunningApplication、已生效例外窗口号）。
    private let captureDisplay: SCDisplay
    private let ownApplication: SCRunningApplication?
    private var exceptionWindowNumbers: Set<Int>
    /// 当前已生效的例外窗口号（启动台/日历 popover）；仅主线程读写。
    var appliedExceptionWindowNumbers: Set<Int> { exceptionWindowNumbers }

    init(outputURL: URL, bitrate: Int, systemAudio: Bool, microphone: Bool,
         filter: SCContentFilter, configuration: SCStreamConfiguration,
         display: SCDisplay, ownApplication: SCRunningApplication?,
         exceptionWindowNumbers: Set<Int>) throws {
        self.outputURL = outputURL
        self.captureDisplay = display
        self.ownApplication = ownApplication
        self.exceptionWindowNumbers = exceptionWindowNumbers
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        self.writer = writer

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: configuration.width,
            AVVideoHeightKey: configuration.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false
            ] as [String: Any]
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vIn.expectsMediaDataInRealTime = true
        guard writer.canAdd(vIn) else { throw RecorderError(recL("无法添加视频轨道", "Unable to add a video track")) }
        writer.add(vIn)
        self.videoInput = vIn

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000
        ]
        var sysIn: AVAssetWriterInput?
        if systemAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            guard writer.canAdd(a) else { throw RecorderError(recL("无法添加系统声音轨道", "Unable to add a system audio track")) }
            writer.add(a)
            sysIn = a
        }
        self.systemAudioInput = sysIn

        var micIn: AVAssetWriterInput?
        if microphone {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            guard writer.canAdd(a) else { throw RecorderError(recL("无法添加麦克风轨道", "Unable to add a microphone track")) }
            writer.add(a)
            micIn = a
        }
        self.micInput = micIn

        super.init()

        let sc = SCStream(filter: filter, configuration: configuration, delegate: self)
        self.scStream = sc
        try sc.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenQueue)
        if #available(macOS 13.0, *), systemAudio {
            try sc.addStreamOutput(self, type: .audio, sampleHandlerQueue: systemAudioQueue)
        }

        if microphone {
            let session = AVCaptureSession()
            session.beginConfiguration()
            guard let device = AVCaptureDevice.default(for: .audio) else {
                throw RecorderError(recL("未找到可用的麦克风", "No microphone device was found"))
            }
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw RecorderError(recL("无法添加麦克风输入", "Unable to add microphone input"))
            }
            session.addInput(input)
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: micQueue)
            guard session.canAddOutput(output) else {
                throw RecorderError(recL("无法添加麦克风输出", "Unable to add microphone output"))
            }
            session.addOutput(output)
            session.commitConfiguration()
            self.captureSession = session
        }

        guard writer.startWriting() else {
            throw RecorderError(writer.error?.localizedDescription ?? recL("无法开始写入录制文件", "Unable to start writing the recording file"))
        }
    }

    func start(completion: @escaping (Error?) -> Void) {
        let begin = { [weak self] in
            self?.scStream?.startCapture { error in
                DispatchQueue.main.async { completion(error) }
            }
        }
        if let session = captureSession {
            DispatchQueue.global(qos: .userInitiated).async {
                session.startRunning()
                begin()
            }
        } else {
            begin()
        }
    }

    /// R-04：录制中启动台/日历·快捷面板窗口出现/关闭时刷新 SCContentFilter 的 exceptingWindows。
    /// 仍以"排除本 App 应用"为底：其它本 App 窗口（截图遮罩/选区框/编辑器/长截图条/钉图/控制条）继续自动被排除。
    /// `numbers` 里若某个窗口号 SCK 暂时还没枚举到，本次只把已枚举到的放进例外，由调用方稍后重试。
    func updateExceptionWindows(_ numbers: Set<Int>, completion: @escaping (Bool) -> Void) {
        if numbers == exceptionWindowNumbers { completion(true); return }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard error == nil, let content = content else { completion(false); return }
                let windows = content.windows.filter { numbers.contains(Int($0.windowID)) }
                let found = Set(windows.map { Int($0.windowID) })
                let filter: SCContentFilter
                if let own = self.ownApplication ?? content.windows.first(where: { $0.owningApplication?.processID == getpid() })?.owningApplication {
                    filter = SCContentFilter(display: self.captureDisplay, excludingApplications: [own], exceptingWindows: windows)
                } else {
                    let pid = getpid()
                    let ownNums = Set(content.windows.filter { $0.owningApplication?.processID == pid }.map { Int($0.windowID) })
                    let excludeNums = recorderExcludedOwnWindowNumbers(ownWindowNumbers: ownNums, exceptingWindowNumbers: found)
                    filter = SCContentFilter(display: self.captureDisplay, excludingWindows: content.windows.filter { excludeNums.contains(Int($0.windowID)) })
                }
                guard let stream = self.scStream else { completion(false); return }
                stream.updateContentFilter(filter) { updateError in
                    DispatchQueue.main.async {
                        if updateError == nil { self.exceptionWindowNumbers = found }
                        completion(updateError == nil)
                    }
                }
            }
        }
    }

    /// 放弃本次录制并清理半成品文件。
    func abort() {
        lock.lock()
        if abortCalled {
            lock.unlock()
            return
        }
        abortCalled = true
        finishing = true
        lock.unlock()
        scStream?.stopCapture { _ in }
        if let session = captureSession {
            DispatchQueue.global(qos: .utility).async { session.stopRunning() }
        }
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: outputURL)
    }

    func forceCancel() {
        lock.lock()
        finishing = true
        lock.unlock()
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: outputURL)
    }

    func pause() {
        lock.lock()
        defer { lock.unlock() }
        guard !paused, !finishing else { return }
        paused = true
        pauseStartHost = CMClockGetTime(CMClockGetHostTimeClock())
    }

    func resume() {
        lock.lock()
        defer { lock.unlock() }
        guard paused, !finishing else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if pauseStartHost.isValid && CMTimeCompare(now, pauseStartHost) > 0 {
            let delta = CMTimeSubtract(now, pauseStartHost)
            timeOffset = CMTimeAdd(timeOffset, delta)
            resumeCutOriginalPTS = now
        }
        pauseStartHost = .invalid
        paused = false
    }

    private static func retimed(_ sample: CMSampleBuffer, subtracting offset: CMTime) -> CMSampleBuffer? {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid), count: count)
        let status = CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timings, entriesNeededOut: nil)
        guard status == noErr else { return nil }
        for i in 0..<count {
            timings[i].presentationTimeStamp = CMTimeSubtract(timings[i].presentationTimeStamp, offset)
            timings[i].decodeTimeStamp = .invalid
        }
        var out: CMSampleBuffer?
        let st = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: count, sampleTimingArray: &timings, sampleBufferOut: &out)
        return st == noErr ? out : nil
    }

    private static func fileSize(_ url: URL) -> Int64 {
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: 采样处理

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        if outputType == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[SCStreamFrameInfo.status] as? Int,
                  raw == SCFrameStatus.complete.rawValue else { return }
            appendVideo(sampleBuffer)
        } else if #available(macOS 13.0, *), outputType == .audio {
            if let input = systemAudioInput {
                appendAudio(sampleBuffer, input: input, kind: .system)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        let already = finishing
        lock.unlock()
        if !already { onUnexpectedStop?(error) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output is AVCaptureAudioDataOutput, let input = micInput else { return }
        appendAudio(sampleBuffer, input: input, kind: .mic)
    }

    private func appendVideo(_ sample: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finishing, writer.status == .writing else { return }
        if paused { return }
        if resumeCutOriginalPTS.isValid && CMTimeCompare(pts, resumeCutOriginalPTS) < 0 { return }
        var adjusted = pts
        if timeOffset != .zero { adjusted = CMTimeSubtract(pts, timeOffset) }
        if !sessionStarted {
            writer.startSession(atSourceTime: adjusted)
            sessionStarted = true
            sessionStartPTS = adjusted
        }
        if CMTimeCompare(adjusted, sessionStartPTS) < 0 { return }
        if lastVideoPTS.isValid && CMTimeCompare(adjusted, lastVideoPTS) <= 0 { return }
        guard videoInput.isReadyForMoreMediaData else { return }
        let out: CMSampleBuffer
        if timeOffset == .zero {
            out = sample
        } else if let r = RecorderSession.retimed(sample, subtracting: timeOffset) {
            out = r
        } else {
            return
        }
        if videoInput.append(out) {
            lastVideoPTS = adjusted
            appendedVideoFrames += 1
        }
    }

    private func appendAudio(_ sample: CMSampleBuffer, input: AVAssetWriterInput, kind: AudioKind) {
        guard CMSampleBufferDataIsReady(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finishing, sessionStarted, !paused, writer.status == .writing else { return }
        if resumeCutOriginalPTS.isValid && CMTimeCompare(pts, resumeCutOriginalPTS) < 0 { return }
        var adjusted = pts
        if timeOffset != .zero { adjusted = CMTimeSubtract(pts, timeOffset) }
        if CMTimeCompare(adjusted, sessionStartPTS) < 0 { return }
        switch kind {
        case .system:
            if lastSystemAudioPTS.isValid && CMTimeCompare(adjusted, lastSystemAudioPTS) <= 0 { return }
        case .mic:
            if lastMicPTS.isValid && CMTimeCompare(adjusted, lastMicPTS) <= 0 { return }
        }
        guard input.isReadyForMoreMediaData else { return }
        let out: CMSampleBuffer
        if timeOffset == .zero {
            out = sample
        } else if let r = RecorderSession.retimed(sample, subtracting: timeOffset) {
            out = r
        } else {
            return
        }
        if input.append(out) {
            switch kind {
            case .system: lastSystemAudioPTS = adjusted
            case .mic: lastMicPTS = adjusted
            }
        }
    }

    // MARK: 收尾

    func finish(completion: @escaping (RecorderFinishResult) -> Void) {
        lock.lock()
        if finishCalled {
            lock.unlock()
            return
        }
        finishCalled = true
        finishing = true
        let frames = appendedVideoFrames
        lock.unlock()

        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { group.leave(); return }
            self.captureSession?.stopRunning()
            self.micQueue.sync { self.micInput?.markAsFinished() }
            group.leave()
        }

        group.enter()
        if let sc = scStream {
            sc.stopCapture { [weak self] _ in
                guard let self = self else { group.leave(); return }
                self.screenQueue.async {
                    self.videoInput.markAsFinished()
                    self.systemAudioInput?.markAsFinished()
                    group.leave()
                }
            }
        } else {
            screenQueue.async {
                self.videoInput.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                group.leave()
            }
        }

        group.notify(queue: DispatchQueue.global(qos: .utility)) { [weak self] in
            guard let self = self else { return }
            if frames == 0 || self.writer.status != .writing {
                if self.writer.status == .writing { self.writer.cancelWriting() }
                let err = self.writer.error?.localizedDescription
                let size = RecorderSession.fileSize(self.outputURL)
                completion(RecorderFinishResult(url: self.outputURL, error: err, frames: frames, fileSize: size))
                return
            }
            self.writer.finishWriting {
                let err = self.writer.status == .failed ? (self.writer.error?.localizedDescription ?? "AVAssetWriter failed") : nil
                let size = RecorderSession.fileSize(self.outputURL)
                completion(RecorderFinishResult(url: self.outputURL, error: err, frames: frames, fileSize: size))
            }
        }
    }
}

// MARK: - 模块

final class RecorderModule: FeatureModule {
    static let shared = RecorderModule()
    let id = "recorder"

    private enum Phase {
        case idle, selecting, preparing, countdown, recording, paused, finishing

        var name: String {
            switch self {
            case .idle: return "idle"
            case .selecting: return "selecting"
            case .preparing: return "preparing"
            case .countdown: return "countdown"
            case .recording: return "recording"
            case .paused: return "paused"
            case .finishing: return "finishing"
            }
        }
    }

    private var phase: Phase = .idle
    private var startGeneration = 0
    private var pendingStartReply: (([String: Any]) -> Void)?
    private var pendingTarget: RecorderTarget?
    private var currentInfo: RecorderSessionInfo?
    private var lastPath = ""
    private var lastError = ""
    private var lastElapsed: TimeInterval = 0
    private var lastSavedAt: Date?
    private var stopWarning: String?
    private var stopReply: (([String: Any]) -> Void)?
    private var stopElapsed: TimeInterval = 0
    private var startDate: Date?
    private var pausedTotal: TimeInterval = 0
    private var pauseStartedAt: Date?
    private var countdownTimer: Timer?
    private var countdownRemaining: Int = 0
    private var countdownPanel: RecorderCountdownPanel?
    private var selector: RecorderAreaSelector?
    private var controlPanel: RecorderControlPanel?
    private var controlTimer: Timer?
    /// R-04：录制中每 0.1s 比较"启动台/日历 popover 是否可见"，变化时刷新 SCContentFilter 的例外窗口。
    private var filterSyncTimer: Timer?
    private var filterSyncDesired: Set<Int>?
    private var filterSyncAttempts = 0
    private var filterSyncInFlight = false
    private var finishBox: RecorderFinishBox?
    private var sessionBox: AnyObject?
    private var settingsCache: [String: Any]?
    private var lastSavedResult: [String: Any] = [:]
    private var lastSavedHudShownAt: Date?
    private var lastSavingHudShownAt: Date?
    private var lastSavedHudClosedAt: Date?
    private var lastSavedHudShown = false
    private var lastSavedHudDurationMs: Double = 0

    @available(macOS 12.3, *)
    private var activeSession: RecorderSession? {
        get { sessionBox as? RecorderSession }
        set { sessionBox = newValue }
    }

    // MARK: FeatureModule

    // 全局快捷键 ⌥R：空闲时按当前设置在面板里开始录制，录制中则停止并保存。
    // 全局快捷键统一由 HotkeyCenter 管理（可在工具箱里改，被占用时自动重试接管）。
    func startup() {
        HotkeyCenter.shared.setHandler(id: "recorder") { [weak self] in
            guard let self = self else { return }
            if Thread.isMainThread { self.hotkeyToggle() }
            else { DispatchQueue.main.async { self.hotkeyToggle() } }
        }
    }

    private func hotkeyToggle() {
        switch phase {
        case .idle:
            // 全局热键和录屏页走同一份已保存设置：区域/全屏、画质、麦克风、系统声音、倒计时都按用户选的来。
            // （以前传空参数，parseOptions 会退回默认值，还会把已保存设置覆盖成全屏/无声/无麦克风。）
            handleStart(params: savedSettings()) { [weak self] r in
                if (r["ok"] as? Bool) == false { DispatchQueue.main.async { self?.hotkeyFailure(r) } }
            }
        case .recording, .paused:
            handleStop { [weak self] r in
                if (r["ok"] as? Bool) == false { DispatchQueue.main.async { self?.hotkeyFailure(r) } }
            }
        case .selecting, .countdown, .preparing:
            cancelPending(reply: nil)
        case .finishing:
            break
        }
    }
    private func hotkeyFailure(_ r: [String: Any]) {
        let code = (r["code"] as? String) ?? ""
        let silent = ["longInProgress", "recorderBusy", "canceled", "cancelled"].contains(code)
        // 应用内自检运行时不要弹模态框（会卡住自检）；把原因记下来写进报告。
        if SelfTest.isActive {
            SelfTest.lastHotkeyFailure = (r["msg"] as? String) ?? (code.isEmpty ? "unknown" : code)
            SelfTest.lastHotkeyFailureSuppressed = silent
            return
        }
        // CAP-04：长截图进行中/录制中互斥只轻提示，不弹「录屏没有开始」alert。
        if silent { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = recL("录屏没有开始或未能保存", "Recording did not start or save")
        let recKey = HotkeyCenter.shared.label(for: "recorder")
        alert.informativeText = (r["msg"] as? String) ?? recL("按 \(recKey) 可重试，或从「工具箱 › 屏幕录制」打开。", "Press \(recKey) to try again, or open Toolbox › Screen Recording.")
        alert.addButton(withTitle: recL("好", "OK"))
        if (r["code"] as? String ?? "").contains("permission") {
            alert.addButton(withTitle: recL("打开系统设置", "Open System Settings"))
            if alert.runModal() == .alertSecondButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            alert.runModal()
        }
    }
    func reopenFromDock() {}

    func shutdown() {
        if Thread.isMainThread {
            shutdownOnMain()
        } else {
            DispatchQueue.main.sync { self.shutdownOnMain() }
        }
    }

    private func shutdownOnMain() {
        if #available(macOS 12.3, *) {
            shutdownAvailable()
        } else {
            cancelPending(reply: nil)
        }
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownPanel?.close()
        countdownPanel = nil
        controlTimer?.invalidate()
        controlTimer = nil
        stopFilterSyncTimer()
        controlPanel?.close()
        controlPanel = nil
        if let sel = selector {
            selector = nil
            sel.cancel()
        }
        phase = .idle
        // 退出兜底：释放录屏会话的 CaptureHold（正常路径已在结束/取消/fail 时释放，重复调用幂等）。
        CaptureHold.end("recorder")
    }

    @available(macOS 12.3, *)
    private func shutdownAvailable() {
        switch phase {
        case .recording, .paused:
            guard let session = activeSession else {
                phase = .idle
                return
            }
            let elapsed = elapsedNow()
            stopElapsed = elapsed
            let warning = stopWarning
            let info = currentInfo ?? fallbackInfo(url: session.outputURL)
            let reply = stopReply
            stopReply = nil
            phase = .finishing
            stopWarning = nil
            controlTimer?.invalidate()
            controlTimer = nil
            controlPanel?.update(elapsed: elapsed, paused: false, finishing: true, preparing: false, saved: false)
            lastSavingHudShownAt = Date()
            let box = RecorderFinishBox()
            finishBox = box
            session.onUnexpectedStop = nil
            session.finish { result in box.deliver(result) }
            if let result = box.wait(10) {
                applyFinishResult(result, elapsed: elapsed, info: info, warning: warning)
                if let reply = reply {
                    reply(stopResultResponse(result, elapsed: elapsed, info: info, warning: warning))
                }
            } else {
                session.forceCancel()
                activeSession = nil
                currentInfo = nil
                phase = .idle
            }
        case .finishing:
            if let box = finishBox, let result = box.wait(10) {
                let reply = stopReply
                stopReply = nil
                let warning = stopWarning
                let info = currentInfo ?? fallbackInfo(url: result.url)
                applyFinishResult(result, elapsed: stopElapsed, info: info, warning: warning)
                if let reply = reply {
                    reply(stopResultResponse(result, elapsed: stopElapsed, info: info, warning: warning))
                }
            }
        default:
            break
        }
    }

    // MARK: 动作路由

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        guard action.hasPrefix("recorder.") else { return false }
        if !Thread.isMainThread {
            DispatchQueue.main.async { _ = self.handle(action: action, params: params, reply: reply) }
            return true
        }
        switch action {
        case "recorder.toggle":
            hotkeyToggle()
            reply(["ok": true])
        case "recorder.start":
            handleStart(params: params, reply: reply)
        case "recorder.startAt":
            startAt(params: params, reply: reply)
        case "recorder.selectArea":
            handleSelectArea(reply: reply)
        case "recorder.stop":
            handleStop(reply: reply)
        case "recorder.pause":
            handlePause(reply: reply)
        case "recorder.resume":
            handleResume(reply: reply)
        case "recorder.status":
            reply(statusResponse())
        case "recorder.history":
            reply(historyResponse())
        case "recorder.reveal":
            reply(revealAction(params))
        case "recorder.open":
            reply(openAction(params))
        case "recorder.delete":
            reply(deleteAction(params))
        case "recorder.openSettings":
            reply(openSettingsAction(params))
        case "recorder.updateSettings":
            reply(updateSettingsAction(params))
        default:
            reply(failure(code: "unknown.action", msg: recL("未知的录制操作：\(action)", "Unknown recorder action: \(action)")))
        }
        return true
    }

    // MARK: 开始

    /// 2026-12-31 用户明确：录屏不能沿用上一步截图/长截图的选区（否则录出来的范围永远是上次截图的区域）。
    /// 改为与全局热键一致：让用户自己框选；不框选直接回车 = 录制整屏。传入的 rect 一律忽略。
    /// P1-05（2027-01-01）：唯一的例外是「编辑器里点录屏」——编辑器已带着用户此刻的选区（fromEditor=true + preselectRect，
    /// Cocoa 全局坐标），换算成该屏本地左上原点矩形后直接进入倒计时录制，不再要求重新框选；转换不了则回退为框选。
    private func startAt(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let fromEditor = (params["fromEditor"] as? Bool) == true
        var p = savedSettings()
        p["mode"] = "area"
        p.removeValue(forKey: "rect")
        if fromEditor, let preset = recPresetRectDict(fromEditorGlobal: params["preselectRect"]) {
            p["rect"] = preset
        }
        handleStart(params: p) { [weak self] res in
            if (res["ok"] as? Bool) == false && !fromEditor { DispatchQueue.main.async { self?.hotkeyFailure(res) } }
            reply(res)
        }
    }

    /// P1-05：把编辑器传的选区（Cocoa 全局坐标、左下原点 [x,y,w,h]）换算成 parseSavedRect 需要的
    /// 屏幕本地矩形 + displayID（左上原点，与 SCStreamConfiguration.sourceRect / 框选浮层同一坐标系）。
    /// 跨屏时取与该选区交集面积最大的屏幕并裁剪到该屏内；面积不足 24×24 或找不到屏幕时返回 nil（调用方回退框选）。
    private func recPresetRectDict(fromEditorGlobal value: Any?) -> [String: Any]? {
        guard let nums = value as? [NSNumber], nums.count == 4 else { return nil }
        let g = CGRect(x: CGFloat(truncating: nums[0]), y: CGFloat(truncating: nums[1]),
                       width: CGFloat(truncating: nums[2]), height: CGFloat(truncating: nums[3])).standardized
        guard g.width >= 24, g.height >= 24 else { return nil }
        var bestScreen: NSScreen?
        var bestArea: CGFloat = 0
        for s in NSScreen.screens {
            let inter = s.frame.intersection(g)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > bestArea { bestArea = area; bestScreen = s }
        }
        guard let screen = bestScreen, let did = recDisplayID(for: screen) else { return nil }
        let inter = screen.frame.intersection(g)
        guard !inter.isNull, inter.width >= 24, inter.height >= 24 else { return nil }
        let local = CGRect(x: inter.minX - screen.frame.minX,
                           y: screen.frame.maxY - inter.maxY,
                           width: inter.width, height: inter.height).standardized.integral
        guard local.width >= 24, local.height >= 24 else { return nil }
        return ["x": Double(local.origin.x), "y": Double(local.origin.y),
                "width": Double(local.width), "height": Double(local.height),
                "displayID": Int(did)]
    }

    /// 用户 2026-12-30 17:00 明确要求：录屏进行中也要能截图/长截图（演示截图功能），
    /// 不再拒绝；保留方法供调用方与自检使用（恒为 nil）。
    func captureBlockReason() -> String? {
        return nil
    }

    /// 仅自检：模拟处于某个阶段（不真正开始录制），用于验证互斥的四个阶段分支。
    private var selftestPhaseOverride: String?
    func selfTestSetPhaseOverride(_ name: String?) { selftestPhaseOverride = name }

    // MARK: 自检辅助：REC-04/05

    func selfTestSetOutputDirectory(_ path: String?) {
        selftestOutputDirOverride = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// W3 音频/权限路径的代码级检查：真实系统状态 + 版本判断 + 权限提示文案（不触发任何 TCC 弹窗）。
    func selfTestAudioPathInfo() -> [String: Any] {
        let st = AVCaptureDevice.authorizationStatus(for: .audio)
        var d: [String: Any] = [
            "microphoneStatus": micStatusString(),
            "microphoneAuthorized": st == .authorized,
            "systemAudioSupported": systemAudioSupported,
            "systemAudioRequires": "macOS 13.0+",
            "canRecord": canRecord,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "micPermissionMessage": micPermissionMessage(),
            "screenPermissionMessage": screenPermissionMessage()
        ]
        if st == .notDetermined {
            d["note"] = "notDetermined：开启麦克风开始录制会触发 AVCaptureDevice.requestAccess 系统弹窗；自检不代点、不触发"
        }
        return d
    }

    /// 当前控制条（真实可见的那一个）的快照：saved/finishing/preparing/elapsed/label/children。
    var selfTestControlHud: [String: Any] { controlPanel?.snapshot ?? [:] }
    var selfTestControlPanelAlive: Bool { controlPanel != nil }
    /// R-04（P1）：录屏控制条的窗口号（无控制条时为 0）。截图模块 hideAppWindows 用它跳过控制条 NSPanel，
    /// 避免录制中截图时计时/暂停/停止控制条被 orderOut。
    var controlBarWindowNumber: Int { controlPanel?.windowNumber ?? 0 }
    var selfTestSavedHud: [String: Any] {
        var d: [String: Any] = ["shown": lastSavedHudShown, "shownAt": lastSavedHudShownAt?.timeIntervalSince1970 ?? 0]
        if let c = lastSavedHudClosedAt {
            d["closedAt"] = c.timeIntervalSince1970
            d["durationMs"] = lastSavedHudDurationMs
        }
        return d
    }
    /// REC-05：用自检构造的 HUD 视图（不依赖正在录屏）检查各状态的可访问名称/角色/可激活动作。
    func selfTestHudA11yProbe() -> [String: Any] {
        let bar = RecorderControlBarView(frame: NSRect(x: 0, y: 0, width: 292, height: 54))
        bar.zh = true
        bar.elapsed = 12.3
        bar.paused = false; bar.finishing = false; bar.preparing = false; bar.saved = false
        bar.updateA11y()
        let recording = bar.a11ySnapshot()
        bar.paused = true
        let paused = bar.a11ySnapshot()
        bar.paused = false; bar.preparing = true
        let preparing = bar.a11ySnapshot()
        bar.preparing = false; bar.finishing = true; bar.saved = false
        let saving = bar.a11ySnapshot()
        bar.saved = true
        let saved = bar.a11ySnapshot()
        let cd = RecorderCountdownView(frame: NSRect(x: 0, y: 0, width: 220, height: 190))
        cd.seconds = 3
        cd.updateA11y()
        let countdown = cd.a11ySnapshot()
        let ov = RecorderOverlayView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), displayID: 1, zh: true)
        let overlay = ov.a11ySnapshot()
        return ["recording": recording, "paused": paused, "preparing": preparing, "saving": saving, "saved": saved,
                "countdown": countdown, "overlay": overlay]
    }
    /// REC-05：真实录制中当前控制条的可访问元素快照。
    var selfTestControlHudA11y: [String: Any] { controlPanel?.a11ySnapshot ?? [:] }

    /// 给其他模块预检用（例如截图编辑器点「录屏」）：不要先关编辑器再发现录屏器忙/没权限。
    func startBlockReason() -> String? {
        if #available(macOS 12.3, *) {} else {
            return recL("屏幕录制需要 macOS 12.3 或更高版本。", "Screen recording requires macOS 12.3 or later.")
        }
        if phase != .idle {
            if phase == .finishing { return recL("正在保存上一次录制，请稍候再开始。", "The previous recording is still being saved. Please wait a moment before starting again.") }
            return recL("已有录制任务正在进行。", "Another recording task is already in progress.")
        }
        if !CGPreflightScreenCaptureAccess() { return screenPermissionMessage() }
        return nil
    }

    private func handleStart(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        // CAP-04：长截图（含倒计时/采集/选区）进行中不开始录屏；给轻提示，不弹失败 alert。
        if CaptureModule.shared.hasActiveLongSession {
            let msg = recL("长截图进行中，请先完成或取消", "A long capture is already in progress")
            CaptureModule.shared.showCaptureHint(msg)
            SelfTest.lastRecorderBlockedByLong = msg
            reply(failure(code: "longInProgress", msg: msg))
            return
        }
        guard phase == .idle else {
            let msg: String
            if phase == .finishing {
                msg = recL("正在保存上一次录制，请稍候再开始。", "The previous recording is still being saved. Please wait a moment before starting again.")
            } else {
                msg = recL("已有录制任务正在进行。", "Another recording task is already in progress.")
            }
            reply(failure(code: "busy", msg: msg, extra: ["phase": phase.name]))
            return
        }
        if #available(macOS 12.3, *) {
            startAvailable(params: params, reply: reply)
        } else {
            reply(failure(code: "unsupported.os", msg: recL("屏幕录制需要 macOS 12.3 或更高版本。当前系统版本过低，请升级系统后再试。", "Screen recording requires macOS 12.3 or later. Please update macOS and try again.")))
        }
    }

    @available(macOS 12.3, *)
    private func startAvailable(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let options = parseOptions(params)
        if options.systemAudio {
            if #available(macOS 13.0, *) {
                // 系统声音可用
            } else {
                reply(failure(code: "unsupported.systemAudio", msg: recL("系统声音录制需要 macOS 13.0 或更高版本。请关闭「系统声音」后再录制（仍可录制画面与麦克风）。", "System audio recording requires macOS 13.0 or later. Turn off System Audio and try again (video and microphone are still available).")))
                return
            }
        }
        if options.microphone {
            if AVCaptureDevice.default(for: .audio) == nil {
                reply(failure(code: "mic.unavailable", msg: recL("未检测到可用的麦克风设备，请关闭「麦克风」后再录制。", "No microphone device was found. Turn off Microphone and try again.")))
                return
            }
            let desc = (Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String) ?? ""
            if desc.isEmpty {
                reply(failure(code: "mic.infoPlist", msg: recL("应用未配置麦克风用途说明（Info.plist 缺少 NSMicrophoneUsageDescription），无法使用麦克风。请关闭「麦克风」后再录制。", "The app is missing the microphone usage description (NSMicrophoneUsageDescription) in Info.plist, so the microphone is unavailable. Turn off Microphone and try again.")))
                return
            }
        }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            let msg = screenPermissionMessage()
            lastError = msg
            reply(failure(code: "permission.screen", msg: msg, extra: ["screenAuthorized": false]))
            return
        }
        pendingStartReply = reply
        saveSettings(options)
        if options.microphone {
            let st = AVCaptureDevice.authorizationStatus(for: .audio)
            if st == .notDetermined {
                phase = .preparing
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        guard self.phase == .preparing, self.pendingStartReply != nil else { return }
                        self.phase = .idle
                        if granted {
                            self.continueStart(options: options, params: params)
                        } else {
                            let msg = self.micPermissionMessage()
                            self.lastError = msg
                            self.replyPendingStart(self.failure(code: "permission.microphone", msg: msg))
                        }
                    }
                }
                return
            } else if st != .authorized {
                let msg = micPermissionMessage()
                lastError = msg
                replyPendingStart(failure(code: "permission.microphone", msg: msg, extra: ["microphoneStatus": micStatusString()]))
                return
            }
        }
        continueStart(options: options, params: params)
    }

    @available(macOS 12.3, *)
    private func continueStart(options: RecorderOptions, params: [String: Any]) {
        phase = .idle
        if options.mode == "area" {
            if let saved = parseSavedRect(params) {
                guard let s = recScreen(for: saved.displayID) else {
                    failStart(code: "target.notFound", msg: displayMissingMessage())
                    return
                }
                let clamped = clampLocalRect(saved.rect, screen: s)
                guard clamped.width >= 24 && clamped.height >= 24 else {
                    failStart(code: "invalid.rect", msg: recL("所选区域无效或太小，请重新框选。", "The selected area is invalid or too small. Please select it again."))
                    return
                }
                beginCountdown(RecorderTarget(screen: s, displayID: saved.displayID, localRect: clamped, options: options))
                return
            }
            // 没有预选区域：打开交互式框选
            // 框选期间也保留启动台/日历（不因录屏窗口/遮罩拿焦点而自动收起）。
            CaptureHold.begin("recorder")
            phase = .selecting
            let gen = startGeneration
            selector = RecorderAreaSelector(zh: isZh()) { [weak self] result in
                guard let self = self else { return }
                self.selector = nil
                guard self.startGeneration == gen else { return }
                switch result {
                case .selected(let displayID, let selectedRect):
                    guard let s = recScreen(for: displayID) else {
                        self.phase = .idle
                        self.failStart(code: "target.notFound", msg: self.displayMissingMessage())
                        return
                    }
                    let clamped = self.clampLocalRect(selectedRect, screen: s)
                    guard clamped.width >= 24 && clamped.height >= 24 else {
                        self.phase = .idle
                        self.failStart(code: "invalid.rect", msg: recL("所选区域太小，请重新框选。", "The selected area is too small. Please select again."))
                        return
                    }
                    self.phase = .idle
                    self.beginCountdown(RecorderTarget(screen: s, displayID: displayID, localRect: clamped, options: options))
                case .cancelled:
                    CaptureHold.end("recorder")
                    self.phase = .idle
                    self.lastError = ""
                    self.replyPendingStart(["ok": false, "code": "canceled", "canceled": true, "msg": recL("已取消选区", "Area selection canceled")])
                }
            }
            selector?.show()
            return
        }
        guard let s = resolveFullScreen(params),
              let did = recDisplayID(for: s) else {
            failStart(code: "target.notFound", msg: recL("未找到要录制的显示器。", "No display was found to record."))
            return
        }
        let local = CGRect(x: 0, y: 0, width: s.frame.width, height: s.frame.height)
        beginCountdown(RecorderTarget(screen: s, displayID: did, localRect: local, options: options))
    }

    @available(macOS 12.3, *)
    private func beginCountdown(_ target: RecorderTarget) {
        // 倒计时阶段就保留启动台/日历（owner 幂等，框选/预选区入口可能已登记）。
        CaptureHold.begin("recorder")
        pendingTarget = target
        let seconds = target.options.countdown
        if seconds <= 0 {
            beginCapture(target)
            return
        }
        phase = .countdown
        countdownRemaining = seconds
        let panel = RecorderCountdownPanel(screen: target.screen, seconds: seconds, zh: isZh())
        panel.onCancel = { [weak self] in self?.cancelPending(reply: nil) }
        countdownPanel = panel
        panel.show()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard self.phase == .countdown else { return }
            self.countdownRemaining -= 1
            if self.countdownRemaining <= 0 {
                self.countdownTimer?.invalidate()
                self.countdownTimer = nil
                self.countdownPanel?.close()
                self.countdownPanel = nil
                self.beginCapture(target)
            } else {
                self.countdownPanel?.update(seconds: self.countdownRemaining)
            }
        }
        countdownTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @available(macOS 12.3, *)
    private func beginCapture(_ target: RecorderTarget) {
        // 录制期间保留启动台/日历：开启 captureHold，录屏的 SCContentFilter 仍只排除控制条窗口。
        CaptureHold.begin("recorder")
        phase = .preparing
        let gen = startGeneration
        let options = target.options
        guard let screen = recScreen(for: target.displayID) else {
            failStart(code: "target.notFound", msg: displayMissingMessage())
            return
        }
        let local = clampLocalRect(target.localRect, screen: screen)
        guard local.width >= 8 && local.height >= 8 else {
            failStart(code: "invalid.rect", msg: recL("录制区域无效，请重新选择。", "The recording area is invalid. Please select it again."))
            return
        }
        let plan = RecorderQualityPlan.make(points: local.size, backingScale: screen.backingScaleFactor, quality: options.quality)
        let dir: URL
        do {
            dir = try ensureOutputDirectory()
        } catch {
            failStart(code: "io.directory", msg: recL("无法创建保存目录：\(error.localizedDescription)", "Unable to create the save folder: \(error.localizedDescription)"))
            return
        }
        let outputURL = makeOutputURL(in: dir)
        let info = RecorderSessionInfo(id: UUID().uuidString, path: outputURL.path, name: outputURL.lastPathComponent, mode: options.mode, quality: options.quality, width: plan.width, height: plan.height, systemAudio: options.systemAudio, microphone: options.microphone, screenName: screen.localizedName)
        // 先让控制条出现在屏幕上，这样取 ShareableContent 时可以把自身窗口排除，避免录进控制条。
        showControlBar(on: screen)
        let ownBundle = Bundle.main.bundleIdentifier ?? ""
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.startGeneration == gen, self.phase == .preparing else { return }
                if let error = error {
                    let mapped = self.mapCaptureError(error)
                    self.failStart(code: mapped.code, msg: mapped.msg)
                    return
                }
                guard let content = content else {
                    self.failStart(code: "capture.failed", msg: recL("无法获取可录制的屏幕内容，请稍后重试。", "Unable to obtain the screen content to record. Please try again."))
                    return
                }
                guard let display = content.displays.first(where: { $0.displayID == target.displayID }) else {
                    self.failStart(code: "target.notFound", msg: self.displayMissingMessage())
                    return
                }
                let pid = getpid()
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == pid }
                // R-04（审计 03 P0-01）：录屏过滤 = 按"应用"排除本 App，再只把当前可见的启动台 overlay / 日历·快捷面板
                // popover 作为窗口级例外放进 exceptingWindows。
                // - 应用级排除：本 App 现在与录制中新建的所有窗口（截图遮罩/选区框/编辑器/长截图控制条/钉图/录屏控制条）
                //   都被 SCK 自动抹掉，不再需要赶在启动录制前把窗口号枚举全；
                // - exceptingWindows：启动台/日历 popover 是例外窗口，会被录到；录制中新出现/关闭时由 filterSyncTimer
                //   调用 session.updateExceptionWindows(...) 刷新例外（见 refreshCaptureFilterIfNeeded）。
                let ownApp = ownWindows.first(where: { $0.owningApplication != nil })?.owningApplication
                    ?? content.applications.first(where: { $0.processID == pid })
                let exceptionNumbers = recorderCaptureExceptionWindowNumbers(
                    launcherWindowNumber: self.launcherExceptionWindowNumber(),
                    hubPopoverWindowNumber: self.hubPopoverExceptionWindowNumber())
                let exceptionWindows = content.windows.filter { exceptionNumbers.contains(Int($0.windowID)) }
                let appliedExceptionNumbers = Set(exceptionWindows.map { Int($0.windowID) })
                let filter: SCContentFilter
                if let ownApp = ownApp {
                    filter = SCContentFilter(display: display, excludingApplications: [ownApp], exceptingWindows: exceptionWindows)
                } else {
                    // 极端兜底：拿不到本 App 的 SCRunningApplication 时退化为"排除本 App 当前可见窗口（保留例外）"。
                    let ownNums = Set(ownWindows.map { Int($0.windowID) })
                    let excludeNums = recorderExcludedOwnWindowNumbers(ownWindowNumbers: ownNums, exceptingWindowNumbers: appliedExceptionNumbers)
                    let excluded = content.windows.filter { excludeNums.contains(Int($0.windowID)) }
                    filter = SCContentFilter(display: display, excludingWindows: excluded)
                }
                _ = ownBundle
                let config = SCStreamConfiguration()
                config.width = plan.width
                config.height = plan.height
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 5
                config.showsCursor = options.showCursor
                config.sourceRect = local
                if #available(macOS 13.0, *) {
                    if options.systemAudio {
                        config.capturesAudio = true
                        config.sampleRate = 48000
                        config.channelCount = 2
                        config.excludesCurrentProcessAudio = true
                    }
                }
                if #available(macOS 14.0, *) {
                    config.captureResolution = options.quality == "high" ? .best : .automatic
                }
                do {
                    let session = try RecorderSession(outputURL: outputURL, bitrate: plan.bitrate, systemAudio: options.systemAudio, microphone: options.microphone, filter: filter, configuration: config, display: display, ownApplication: ownApp, exceptionWindowNumbers: appliedExceptionNumbers)
                    session.onUnexpectedStop = { [weak self] err in
                        DispatchQueue.main.async { self?.handleUnexpectedStop(err) }
                    }
                    self.activeSession = session
                    self.currentInfo = info
                    session.start { [weak self] startError in
                        guard let self = self else { return }
                        guard self.startGeneration == gen, self.phase == .preparing else {
                            session.abort()
                            return
                        }
                        if let startError = startError {
                            session.abort()
                            self.activeSession = nil
                            self.currentInfo = nil
                            let mapped = self.mapCaptureError(startError)
                            self.failStart(code: mapped.code, msg: mapped.msg)
                            return
                        }
                        self.phase = .recording
                        self.startDate = Date()
                        self.pausedTotal = 0
                        self.pauseStartedAt = nil
                        self.stopElapsed = 0
                        self.stopWarning = nil
                        self.lastError = ""
                        self.lastPath = ""
                        self.lastSavedResult = [:]
                        self.pendingTarget = nil
                        self.updateControlBar()
                        self.startControlTimer()
                        self.startFilterSyncTimer()
                        self.replyPendingStart(self.success([
                            "recording": true,
                            "phase": "recording",
                            "path": info.path,
                            "name": info.name,
                            "elapsed": 0,
                            "width": info.width,
                            "height": info.height,
                            "mode": info.mode,
                            "quality": info.quality,
                            "systemAudio": info.systemAudio,
                            "microphone": info.microphone,
                            "screen": info.screenName,
                            "msg": recL("录制已开始", "Recording started")
                        ]))
                    }
                } catch {
                    self.activeSession = nil
                    self.currentInfo = nil
                    try? FileManager.default.removeItem(at: outputURL)
                    self.failStart(code: "setup.failed", msg: recL("无法初始化录制：\(error.localizedDescription)", "Unable to initialize recording: \(error.localizedDescription)"))
                }
            }
        }
    }

    private func failStart(code: String, msg: String) {
        lastError = msg
        currentInfo = nil
        pendingTarget = nil
        stopWarning = nil
        controlTimer?.invalidate()
        controlTimer = nil
        stopFilterSyncTimer()
        controlPanel?.close()
        controlPanel = nil
        phase = .idle
        CaptureHold.end("recorder")
        CaptureModule.shared.restoreHiddenAppWindows()
        replyPendingStart(failure(code: code, msg: msg))
    }

    private func replyPendingStart(_ response: [String: Any]) {
        let r = pendingStartReply
        pendingStartReply = nil
        r?(response)
    }

    // MARK: 选区

    private func handleSelectArea(reply: @escaping ([String: Any]) -> Void) {
        guard phase == .idle else {
            reply(failure(code: "busy", msg: recL("当前有录制任务正在进行，请先结束或取消后再选择区域。", "A recording task is in progress. Finish or cancel it before selecting an area.")))
            return
        }
        CaptureHold.begin("recorder")
        phase = .selecting
        let gen = startGeneration
        selector = RecorderAreaSelector(zh: isZh()) { [weak self] result in
            guard let self = self else { return }
            self.selector = nil
            guard self.startGeneration == gen else { return }
            CaptureHold.end("recorder")
            self.phase = .idle
            switch result {
            case .selected(let displayID, let rect):
                guard let screen = recScreen(for: displayID) else {
                    reply(self.failure(code: "target.notFound", msg: self.displayMissingMessage()))
                    return
                }
                let clamped = self.clampLocalRect(rect, screen: screen)
                guard clamped.width >= 24 && clamped.height >= 24 else {
                    reply(self.failure(code: "invalid.rect", msg: recL("所选区域太小，请重新选择。", "The selected area is too small. Please select again.")))
                    return
                }
                reply(self.success([
                    "rect": [
                        "x": Double(clamped.origin.x),
                        "y": Double(clamped.origin.y),
                        "width": Double(clamped.width),
                        "height": Double(clamped.height),
                        "displayID": Int(displayID)
                    ],
                    "size": ["width": Double(clamped.width), "height": Double(clamped.height)],
                    "displayID": Int(displayID),
                    "screen": screen.localizedName,
                    "msg": recL("已选择 \(Int(clamped.width)) × \(Int(clamped.height)) 的区域", "Selected an area of \(Int(clamped.width)) × \(Int(clamped.height))")
                ]))
            case .cancelled:
                reply(["ok": false, "code": "canceled", "canceled": true, "msg": recL("已取消选区", "Area selection canceled")])
            }
        }
        selector?.show()
    }

    // MARK: 停止 / 暂停 / 继续

    private func handleStop(reply: @escaping ([String: Any]) -> Void) {
        switch phase {
        case .idle:
            reply(success(["stopped": true, "saved": false, "active": false, "msg": recL("当前没有正在进行的录制", "No recording is in progress")]))
        case .selecting, .countdown, .preparing:
            cancelPending(reply: reply)
        case .recording, .paused:
            if #available(macOS 12.3, *) {
                performStop(reply: reply)
            } else {
                reply(failure(code: "unsupported.os", msg: recL("屏幕录制需要 macOS 12.3 或更高版本。", "Screen recording requires macOS 12.3 or later.")))
            }
        case .finishing:
            reply(success(["stopped": false, "saving": true, "msg": recL("正在保存录制文件，请稍候…", "Saving the recording, please wait...")]))
        }
    }

    private func cancelPending(reply: (([String: Any]) -> Void)?) {
        startGeneration += 1
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownPanel?.close()
        countdownPanel = nil
        controlTimer?.invalidate()
        controlTimer = nil
        stopFilterSyncTimer()
        controlPanel?.close()
        controlPanel = nil
        if let sel = selector {
            selector = nil
            sel.cancel()
        }
        if #available(macOS 12.3, *) {
            if let s = activeSession {
                activeSession = nil
                s.abort()
            }
        }
        pendingTarget = nil
        currentInfo = nil
        stopWarning = nil
        phase = .idle
        CaptureHold.end("recorder")
        CaptureModule.shared.restoreHiddenAppWindows()
        replyPendingStart(["ok": false, "code": "canceled", "canceled": true, "stopped": true, "msg": recL("已取消录制", "Recording canceled")])
        reply?(success(["stopped": true, "canceled": true, "saved": false, "msg": recL("已取消录制", "Recording canceled")]))
    }

    private func handlePause(reply: @escaping ([String: Any]) -> Void) {
        switch phase {
        case .recording:
            if #available(macOS 12.3, *) {
                activeSession?.pause()
            }
            phase = .paused
            pauseStartedAt = Date()
            updateControlBar()
            reply(success(["paused": true, "elapsed": elapsedNow(), "msg": recL("已暂停", "Paused")]))
        case .paused:
            reply(success(["paused": true, "elapsed": elapsedNow(), "msg": recL("已暂停", "Paused")]))
        default:
            reply(failure(code: "not.recording", msg: recL("当前没有正在进行的录制，无法暂停。", "There is no active recording to pause.")))
        }
    }

    private func handleResume(reply: @escaping ([String: Any]) -> Void) {
        switch phase {
        case .paused:
            if let ps = pauseStartedAt {
                pausedTotal += max(0, Date().timeIntervalSince(ps))
            }
            pauseStartedAt = nil
            if #available(macOS 12.3, *) {
                activeSession?.resume()
            }
            phase = .recording
            updateControlBar()
            reply(success(["paused": false, "elapsed": elapsedNow(), "msg": recL("已继续录制", "Recording resumed")]))
        case .recording:
            reply(success(["paused": false, "elapsed": elapsedNow(), "msg": recL("正在录制中", "Recording")]))
        default:
            reply(failure(code: "not.recording", msg: recL("当前没有暂停中的录制，无法继续。", "There is no paused recording to resume.")))
        }
    }

    @available(macOS 12.3, *)
    private func performStop(reply: (([String: Any]) -> Void)?, warning: String? = nil) {
        guard phase == .recording || phase == .paused, let session = activeSession else {
            reply?(success(["stopped": true, "saved": false, "msg": recL("当前没有正在进行的录制", "No recording is in progress")]))
            return
        }
        stopElapsed = elapsedNow()
        stopWarning = warning
        phase = .finishing
        stopReply = reply
        controlTimer?.invalidate()
        controlTimer = nil
        stopFilterSyncTimer()
        controlPanel?.update(elapsed: stopElapsed, paused: false, finishing: true, preparing: false, saved: false)
        lastSavingHudShownAt = Date()
        let box = RecorderFinishBox()
        finishBox = box
        let elapsed = stopElapsed
        session.onUnexpectedStop = nil
        session.finish { [weak self] result in
            box.deliver(result)
            DispatchQueue.main.async {
                self?.completeStop(result, elapsed: elapsed)
            }
        }
    }

    @available(macOS 12.3, *)
    private func handleUnexpectedStop(_ error: Error) {
        guard phase == .recording || phase == .paused, activeSession != nil else { return }
        let mapped = mapCaptureError(error)
        lastError = mapped.msg
        performStop(reply: nil, warning: mapped.msg)
    }

    @available(macOS 12.3, *)
    private func completeStop(_ result: RecorderFinishResult, elapsed: TimeInterval) {
        if phase != .finishing {
            // 已由 shutdown 或其它路径处理
            return
        }
        let reply = stopReply
        stopReply = nil
        let warning = stopWarning
        let info = currentInfo ?? fallbackInfo(url: result.url)
        applyFinishResult(result, elapsed: elapsed, info: info, warning: warning)
        if let reply = reply {
            reply(stopResultResponse(result, elapsed: elapsed, info: info, warning: warning))
        }
    }

    @available(macOS 12.3, *)
    private func applyFinishResult(_ result: RecorderFinishResult, elapsed: TimeInterval, info: RecorderSessionInfo, warning: String?) {
        controlTimer?.invalidate()
        controlTimer = nil
        // REC-04：成功时控制条先显示「正在保存…」（finishing 阶段已由 updateControlBar 显示），
        // 存盘完成后保留「已保存 / Saved」≥0.6s 再关闭；失败仍立即关闭控制条并走屏幕级失败提示。
        let hudPanel = controlPanel
        countdownPanel?.close()
        countdownPanel = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        let fm = FileManager.default
        let path = result.url.path
        let exists = fm.fileExists(atPath: path)
        let size = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        let saved = result.error == nil && result.frames > 0 && exists && size > 0
        if saved {
            var entry: [String: Any] = [
                "id": info.id.isEmpty ? UUID().uuidString : info.id,
                "name": result.url.lastPathComponent,
                "path": path,
                "createdAt": Date().timeIntervalSince1970,
                "duration": elapsed,
                "size": size,
                "width": info.width,
                "height": info.height,
                "mode": info.mode,
                "quality": info.quality,
                "systemAudio": info.systemAudio,
                "microphone": info.microphone
            ]
            if !info.screenName.isEmpty { entry["screen"] = info.screenName }
            upsertHistory(entry)
            lastPath = path
            lastElapsed = elapsed
            lastSavedAt = Date()
            let w = warning ?? ""
            lastError = w.isEmpty ? "" : w
            lastSavedResult = [
                "path": path,
                "name": result.url.lastPathComponent,
                "duration": elapsed,
                "size": size,
                "at": Date().timeIntervalSince1970,
                "warning": w
            ]
        } else {
            let reason: String
            if let e = result.error, !e.isEmpty {
                reason = e
            } else if result.frames == 0 {
                reason = recL("未捕获到任何画面", "No frames were captured")
            } else if warning != nil {
                reason = warning ?? ""
            } else {
                reason = recL("输出文件为空或写入失败", "The output file is empty or could not be written")
            }
            if exists { try? fm.removeItem(atPath: path) }
            removeHistoryEntry(path: path)
            lastPath = ""
            lastElapsed = elapsed
            lastSavedAt = nil
            lastSavedResult = [:]
            lastError = recL("录制未能保存：\(reason)", "Recording could not be saved: \(reason)")
            // P0-2：停止/中断后保存失败不能静默（主窗口关闭/录屏页不可见时也要看到）。
            // 先落 lastError（status/页面会读到），再把屏幕级提示排到主线程（窗口恢复之后）。
            let failMsg = lastError
            DispatchQueue.main.async { [weak self] in self?.presentSaveFailure(failMsg) }
        }
        activeSession = nil
        finishBox = nil
        pendingTarget = nil
        currentInfo = nil
        stopWarning = nil
        phase = .idle
        stopFilterSyncTimer()
        // 录制结束/保存失败都从这里回到 idle：释放录屏会话的 CaptureHold。
        CaptureHold.end("recorder")
        if saved {
            // 保证「正在保存…」至少可见 0.25s 再切到「已保存」（存盘很快时也能看到先后两态），
            // 然后「已保存」保留 0.7s（≥0.6s 规范）再关闭控制条。
            let now = Date()
            var saveDelay: TimeInterval = 0
            if let savingAt = lastSavingHudShownAt { saveDelay = max(0, 0.25 - now.timeIntervalSince(savingAt)) }
            let applySaved: () -> Void = { [weak self] in
                guard let self = self else { return }
                self.lastSavedHudShown = true
                self.lastSavedHudShownAt = Date()
                self.lastSavedHudClosedAt = nil
                self.lastSavedHudDurationMs = 0
                hudPanel?.update(elapsed: elapsed, paused: false, finishing: true, preparing: false, saved: true)
                let shownAt = self.lastSavedHudShownAt ?? Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                    guard let self = self else { return }
                    let closedAt = Date()
                    self.lastSavedHudClosedAt = closedAt
                    self.lastSavedHudDurationMs = closedAt.timeIntervalSince(shownAt) * 1000
                    if self.controlPanel === hudPanel {
                        hudPanel?.close()
                        self.controlPanel = nil
                    }
                }
            }
            if saveDelay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + saveDelay, execute: applySaved)
            } else {
                applySaved()
            }
        } else {
            hudPanel?.close()
            if controlPanel === hudPanel { controlPanel = nil }
            lastSavedHudShown = false
        }
        // 从截图编辑器进来的录屏，录完把截图期间隐藏的本应用窗口恢复。
        CaptureModule.shared.restoreHiddenAppWindows()
    }

    /// 自检注入：走真实失败分支 applyFinishResult（构造结果带 error + 假输出文件），验证 screen-level 反馈入口、
    /// lastError/status、无空文件/无历史项。SelfTest.isActive 时不弹真 NSAlert，只记 lastRecorderSaveFailure。
    @available(macOS 12.3, *)
    func selfTestInjectSaveFailure() {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.selfTestInjectSaveFailure() }; return }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory() + "/ll-selftest-rec-fail-\(getpid()).mp4")
        try? Data([0x00]).write(to: tmp)
        SelfTest.lastRecorderSaveFailure = ""
        let info = RecorderSessionInfo(id: "selftest-rec-fail", path: tmp.path, name: tmp.lastPathComponent,
                                       mode: "full", quality: "high", width: 0, height: 0,
                                       systemAudio: false, microphone: false, screenName: "")
        let res = RecorderFinishResult(url: tmp, error: "自检注入：保存失败（selftest injected save failure）", frames: 12, fileSize: 1)
        applyFinishResult(res, elapsed: 1.0, info: info, warning: nil)
    }

    /// 录屏保存失败的屏幕级提示：NSAlert + 好；自检运行时不弹模态框，把文案记进报告。
    private func presentSaveFailure(_ message: String) {
        let msg = message.isEmpty ? recL("录制未能保存", "Recording could not be saved") : message
        if SelfTest.isActive {
            SelfTest.lastRecorderSaveFailure = msg
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = recL("录制未能保存", "Recording could not be saved")
        alert.informativeText = msg
        alert.addButton(withTitle: recL("好", "OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func stopResultResponse(_ result: RecorderFinishResult, elapsed: TimeInterval, info: RecorderSessionInfo, warning: String?) -> [String: Any] {
        let path = result.url.path
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: path)
        let size = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        let saved = result.error == nil && result.frames > 0 && exists && size > 0
        if saved {
            let w = warning ?? ""
            var d = success([
                "stopped": true,
                "saved": true,
                "path": path,
                "name": result.url.lastPathComponent,
                "elapsed": elapsed,
                "duration": elapsed,
                "size": size,
                "frames": result.frames,
                "warning": w,
                "msg": recL("录制已保存：\(path)", "Recording saved: \(path)")
            ])
            if !w.isEmpty { d["error"] = w }
            return d
        }
        let msg = lastError.isEmpty ? recL("录制保存失败", "Failed to save the recording") : lastError
        return failure(code: "save.failed", msg: msg, extra: ["stopped": true, "saved": false, "path": "", "elapsed": elapsed, "duration": elapsed])
    }

    private func fallbackInfo(url: URL) -> RecorderSessionInfo {
        return RecorderSessionInfo(id: UUID().uuidString, path: url.path, name: url.lastPathComponent, mode: "full", quality: "high", width: 0, height: 0, systemAudio: false, microphone: false, screenName: "")
    }

    // MARK: 控制条

    private func showControlBar(on screen: NSScreen) {
        controlPanel?.close()
        let panel = RecorderControlPanel(screen: screen, zh: isZh(), elapsed: 0, paused: false)
        panel.onStop = { [weak self] in
            guard let self = self else { return }
            if self.phase == .recording || self.phase == .paused {
                if #available(macOS 12.3, *) {
                    self.performStop(reply: nil)
                }
            }
        }
        panel.onTogglePause = { [weak self] in
            guard let self = self else { return }
            if self.phase == .recording {
                self.handlePause(reply: { _ in })
            } else if self.phase == .paused {
                self.handleResume(reply: { _ in })
            }
        }
        // 准备阶段（尚未真正开始录制）的「取消」：走与 ⌥R 相同的取消路径，释放已申请的资源。
        panel.onCancel = { [weak self] in
            guard let self = self else { return }
            if self.phase == .preparing { self.cancelPending(reply: nil) }
        }
        controlPanel = panel
        panel.show()
    }

    private func startControlTimer() {
        controlTimer?.invalidate()
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.updateControlBar()
        }
        controlTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    // MARK: R-04 录屏过滤例外窗口同步（启动台 / 日历·快捷面板 popover）

    /// 当前可见的启动台 overlay 窗口号（不可见时 nil）。
    private func launcherExceptionWindowNumber() -> Int? {
        guard let w = LauncherModule.shared.overlayWindowForCapture, w.isVisible, w.windowNumber > 0 else { return nil }
        return w.windowNumber
    }

    /// 当前显示的菜单栏面板（日历/剪贴板/翻译 popover）窗口号（未显示时 nil）。
    private func hubPopoverExceptionWindowNumber() -> Int? {
        guard let w = MenuBarHub.shared.popoverWindowForCapture, w.isVisible, w.windowNumber > 0 else { return nil }
        return w.windowNumber
    }

    private func startFilterSyncTimer() {
        stopFilterSyncTimer()
        filterSyncDesired = nil
        filterSyncAttempts = 0
        filterSyncInFlight = false
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard self.phase == .recording || self.phase == .paused else { return }
            if #available(macOS 12.3, *) { self.refreshCaptureFilterIfNeeded() }
        }
        filterSyncTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func stopFilterSyncTimer() {
        filterSyncTimer?.invalidate()
        filterSyncTimer = nil
        filterSyncDesired = nil
        filterSyncAttempts = 0
        filterSyncInFlight = false
    }

    /// 比较"启动台/日历 popover 当前可见窗口号"和"会话已生效的例外窗口号"；变化时调用
    /// SCStream.updateContentFilter 换 filter。只在相位为 recording/paused 时有效。
    @available(macOS 12.3, *)
    private func refreshCaptureFilterIfNeeded() {
        guard phase == .recording || phase == .paused, !filterSyncInFlight, let session = activeSession else { return }
        let desired = recorderCaptureExceptionWindowNumbers(
            launcherWindowNumber: launcherExceptionWindowNumber(),
            hubPopoverWindowNumber: hubPopoverExceptionWindowNumber())
        if desired == session.appliedExceptionWindowNumbers { return }
        if desired == filterSyncDesired {
            // SCK 还没枚举到的窗口号：最多重试 10 次（≈1s），之后等窗口号集合再变化才重试，避免空转。
            guard filterSyncAttempts < 10 else { return }
        } else {
            filterSyncDesired = desired
            filterSyncAttempts = 0
        }
        filterSyncAttempts += 1
        filterSyncInFlight = true
        session.updateExceptionWindows(desired) { [weak self] _ in
            DispatchQueue.main.async { self?.filterSyncInFlight = false }
        }
    }

    private func updateControlBar() {
        guard let panel = controlPanel else { return }
        panel.update(elapsed: elapsedNow(), paused: phase == .paused, finishing: phase == .finishing, preparing: phase == .preparing, saved: false)
    }

    private func elapsedNow() -> TimeInterval {
        switch phase {
        case .recording, .paused:
            guard let start = startDate else { return 0 }
            var e = Date().timeIntervalSince(start) - pausedTotal
            if phase == .paused, let ps = pauseStartedAt {
                e -= Date().timeIntervalSince(ps)
            }
            return max(0, e)
        case .finishing:
            return stopElapsed
        default:
            return 0
        }
    }

    // MARK: 状态与历史

    private func statusResponse() -> [String: Any] {
        let active = phase == .recording || phase == .paused || phase == .finishing
        var d: [String: Any] = [
            "ok": true,
            "phase": phase.name,
            "recording": phase == .recording || phase == .paused,
            "paused": phase == .paused,
            "active": phase != .idle,
            "saving": phase == .finishing,
            "elapsed": elapsedNow(),
            "path": active ? (currentInfo?.path ?? "") : lastPath,
            "error": lastError,
            "countdown": phase == .countdown ? countdownRemaining : 0,
            "dir": outputDirectoryURL().path,
            "canRecord": canRecord,
            "systemAudioSupported": systemAudioSupported,
            "screenAuthorized": CGPreflightScreenCaptureAccess(),
            "microphoneStatus": micStatusString(),
            "microphoneAuthorized": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            "screens": screensInfo(),
            "settings": savedSettings(),
            "lastResult": lastSavedResult
        ]
        if let info = currentInfo, active {
            d["current"] = [
                "mode": info.mode,
                "quality": info.quality,
                "width": info.width,
                "height": info.height,
                "systemAudio": info.systemAudio,
                "microphone": info.microphone,
                "screen": info.screenName,
                "path": info.path,
                "name": info.name
            ]
        }
        return d
    }

    private func historyResponse() -> [String: Any] {
        let (raw, fileSettings) = readHistoryFile()
        let fm = FileManager.default
        let entries = raw.filter { entry in
            guard let p = entry["path"] as? String, !p.isEmpty else { return false }
            return fm.fileExists(atPath: p)
        }
        if entries.count != raw.count {
            settingsCache = mergedSettings(fileSettings)
            writeHistoryFile(entries: entries, settings: savedSettings())
        }
        return success([
            "entries": entries,
            "dir": outputDirectoryURL().path,
            "settings": savedSettings(),
            "msg": entries.isEmpty ? recL("还没有录屏记录", "No recordings yet") : recL("共 \(entries.count) 条录屏记录", "\(entries.count) recording(s)")
        ])
    }

    // MARK: 文件动作

    private func revealAction(_ params: [String: Any]) -> [String: Any] {
        if let rawPath = params["path"] as? String, !rawPath.isEmpty {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard isInOutputDir(url.path) else {
                return failure(code: "forbidden", msg: recL("只能打开录屏目录中的文件。", "Only files in the recordings folder can be revealed."))
            }
            guard FileManager.default.fileExists(atPath: url.path) else {
                return failure(code: "not.found", msg: recL("文件不存在或已被移动。", "The file does not exist or has been moved."))
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return success(["msg": recL("已在访达中显示", "Revealed in Finder")])
        }
        if let dir = try? ensureOutputDirectory() {
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        }
        return success(["path": outputDirectoryURL().path, "msg": recL("已打开录屏目录", "Opened the recordings folder")])
    }

    private func openAction(_ params: [String: Any]) -> [String: Any] {
        guard let rawPath = params["path"] as? String, !rawPath.isEmpty else {
            return failure(code: "bad.param", msg: recL("缺少要播放的文件路径。", "Missing the file path to play."))
        }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        guard isInOutputDir(url.path) else {
            return failure(code: "forbidden", msg: recL("只能播放录屏目录中的文件。", "Only files in the recordings folder can be opened."))
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return failure(code: "not.found", msg: recL("录屏文件不存在或已被移动。", "The recording file does not exist or has been moved."))
        }
        if NSWorkspace.shared.open(url) {
            return success(["msg": recL("已用系统默认播放器打开", "Opened in the default player")])
        }
        return failure(code: "open.failed", msg: recL("无法打开录屏文件。", "Unable to open the recording file."))
    }

    private func deleteAction(_ params: [String: Any]) -> [String: Any] {
        let (entries, _) = readHistoryFile()
        var targetPath = (params["path"] as? String) ?? ""
        if targetPath.isEmpty, let id = params["id"] as? String, !id.isEmpty,
           let e = entries.first(where: { ($0["id"] as? String) == id }), let p = e["path"] as? String {
            targetPath = p
        }
        guard !targetPath.isEmpty else {
            return failure(code: "bad.param", msg: recL("缺少要删除的录屏文件。", "Missing the recording to delete."))
        }
        let url = URL(fileURLWithPath: targetPath).standardizedFileURL
        guard isInOutputDir(url.path) else {
            return failure(code: "forbidden", msg: recL("只能删除录屏目录中的文件。", "Only recordings in the recordings folder can be deleted."))
        }
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: url.path)
        if exists {
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } catch {
                return failure(code: "delete.failed", msg: recL("移到废纸篓失败：\(error.localizedDescription)", "Failed to move to Trash: \(error.localizedDescription)"))
            }
        }
        let canon = url.path
        let remaining = entries.filter { e in
            let p = e["path"] as? String ?? ""
            return URL(fileURLWithPath: p).standardizedFileURL.path != canon
        }
        writeHistoryFile(entries: remaining, settings: savedSettings())
        if !lastPath.isEmpty && URL(fileURLWithPath: lastPath).standardizedFileURL.path == canon {
            lastPath = ""
        }
        if let lp = lastSavedResult["path"] as? String, URL(fileURLWithPath: lp).standardizedFileURL.path == canon {
            lastSavedResult = [:]
        }
        let msg = exists ? recL("已移到废纸篓", "Moved to Trash") : recL("文件已不存在，已从列表移除", "The file no longer exists and was removed from the list")
        return success(["msg": msg, "path": canon])
    }

    private func openSettingsAction(_ params: [String: Any]) -> [String: Any] {
        let kind = (params["kind"] as? String)?.lowercased() ?? "screen"
        let urlStr: String
        if kind == "microphone" || kind == "mic" {
            urlStr = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        } else {
            urlStr = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
        if let url = URL(string: urlStr), NSWorkspace.shared.open(url) {
            return success(["msg": recL("已打开系统设置", "Opened System Settings")])
        }
        return failure(code: "open.failed", msg: recL("无法打开系统设置，请手动前往「系统设置 → 隐私与安全性」。", "Unable to open System Settings. Please open System Settings → Privacy & Security manually."))
    }

    // MARK: 设置

    private func defaultSettings() -> [String: Any] {
        return ["mode": "full", "systemAudio": false, "microphone": false, "quality": "high", "countdown": 3, "showCursor": true]
    }

    private func mergedSettings(_ raw: [String: Any]) -> [String: Any] {
        var d = defaultSettings()
        if let m = raw["mode"] as? String, m == "full" || m == "area" { d["mode"] = m }
        if let q = raw["quality"] as? String, q == "high" || q == "standard" { d["quality"] = q }
        if let v = raw["systemAudio"] as? NSNumber { d["systemAudio"] = v.boolValue }
        if let v = raw["microphone"] as? NSNumber { d["microphone"] = v.boolValue }
        if let v = raw["showCursor"] as? NSNumber { d["showCursor"] = v.boolValue }
        if let v = raw["countdown"] as? NSNumber { d["countdown"] = max(0, min(10, v.intValue)) }
        return d
    }

    private func savedSettings() -> [String: Any] {
        if let c = settingsCache { return c }
        let (_, raw) = readHistoryFile()
        let d = mergedSettings(raw)
        settingsCache = d
        return d
    }

    private func saveSettings(_ options: RecorderOptions) {
        let s: [String: Any] = [
            "mode": options.mode,
            "systemAudio": options.systemAudio,
            "microphone": options.microphone,
            "quality": options.quality,
            "countdown": options.countdown,
            "showCursor": options.showCursor
        ]
        settingsCache = s
        let (entries, _) = readHistoryFile()
        writeHistoryFile(entries: entries, settings: s)
    }

    private func updateSettingsAction(_ params: [String: Any]) -> [String: Any] {
        var current = savedSettings()
        if let m = params["mode"] as? String {
            current["mode"] = m.lowercased() == "area" ? "area" : "full"
        }
        if let q = params["quality"] as? String {
            current["quality"] = q.lowercased() == "standard" ? "standard" : "high"
        }
        if params["systemAudio"] != nil { current["systemAudio"] = recParamBool(params, "systemAudio", fallback: false) }
        if params["microphone"] != nil { current["microphone"] = recParamBool(params, "microphone", fallback: false) }
        if params["showCursor"] != nil { current["showCursor"] = recParamBool(params, "showCursor", fallback: true) }
        if let cd = recParamInt(params, "countdown") { current["countdown"] = max(0, min(10, cd)) }
        let (entries, _) = readHistoryFile()
        // 写盘失败要明确告诉界面（之前恒返回成功，用户以为设置记住了，下次启动却回到旧值）。
        guard writeHistoryFile(entries: entries, settings: current) else {
            return failure(code: "settings.save",
                           msg: recL("设置保存失败：无法写入录屏数据目录（请检查磁盘空间与权限）",
                                     "Could not save settings: failed to write the recording data folder (check disk space and permissions)."),
                           extra: ["settings": savedSettings()])
        }
        settingsCache = current
        return success(["settings": current, "msg": recL("已保存设置", "Settings saved")])
    }

    // MARK: 参数解析

    private func parseOptions(_ params: [String: Any]) -> RecorderOptions {
        var o = RecorderOptions()
        if let m = params["mode"] as? String {
            let l = m.lowercased()
            o.mode = (l == "area" || l == "region" || l == "rect") ? "area" : "full"
        }
        o.systemAudio = recParamBool(params, "systemAudio", fallback: false)
        o.microphone = recParamBool(params, "microphone", fallback: false)
        if let q = params["quality"] as? String {
            let l = q.lowercased()
            o.quality = (l == "standard" || l == "sd") ? "standard" : "high"
        }
        let cd = recParamInt(params, "countdown") ?? 3
        o.countdown = max(0, min(10, cd))
        o.showCursor = recParamBool(params, "showCursor", fallback: true)
        return o
    }

    private func parseSavedRect(_ params: [String: Any]) -> (displayID: CGDirectDisplayID, rect: CGRect)? {
        guard let d = params["rect"] as? [String: Any],
              let x = recParamDouble(d, "x"), let y = recParamDouble(d, "y"),
              let w = recParamDouble(d, "width"), let h = recParamDouble(d, "height"),
              let did = recParamInt(d, "displayID") else { return nil }
        return (CGDirectDisplayID(max(0, did)), CGRect(x: x, y: y, width: w, height: h))
    }

    private func resolveFullScreen(_ params: [String: Any]) -> NSScreen? {
        if let n = params["screen"] as? NSNumber {
            return recScreen(for: CGDirectDisplayID(n.uint32Value)) ?? NSScreen.main ?? NSScreen.screens.first
        }
        if let s = params["screen"] as? String {
            let l = s.lowercased()
            if l == "main" { return NSScreen.main ?? NSScreen.screens.first }
            if l == "mouse" {
                let mouse = NSEvent.mouseLocation
                if let scr = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) { return scr }
                return NSScreen.main ?? NSScreen.screens.first
            }
            if let v = Int(s), let scr = recScreen(for: CGDirectDisplayID(v)) { return scr }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func clampLocalRect(_ rect: CGRect, screen: NSScreen) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: screen.frame.width, height: screen.frame.height)
        let r = rect.standardized.integral.intersection(bounds)
        if r.isNull || r.isEmpty { return .zero }
        return r
    }

    // MARK: 路径与持久化

    private func moviesDirectoryURL() -> URL {
        let fm = FileManager.default
        if let u = fm.urls(for: .moviesDirectory, in: .userDomainMask).first { return u }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies", isDirectory: true)
    }

    /// 仅自检用：把录屏输出目录改到临时隔离目录，避免在用户 Movies 目录留下 4K 测试文件。
    private var selftestOutputDirOverride: URL?

    private func outputDirectoryURL() -> URL {
        if let o = selftestOutputDirOverride { return o }
        return moviesDirectoryURL().appendingPathComponent(recMoviesFolderName, isDirectory: true)
    }

    private func ensureOutputDirectory() throws -> URL {
        let dir = outputDirectoryURL()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeOutputURL(in dir: URL) -> URL {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        // 文件名前缀随界面语言：中文「录屏-」，英文 "Recording-"。以前英文界面也保存成「录屏-…」，与提示里的英文不一致。
        let base = (isZh() ? "录屏-" : "Recording-") + fmt.string(from: Date())
        var url = dir.appendingPathComponent(base + ".mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(base + "-\(n).mp4")
            n += 1
        }
        return url
    }

    private func isInOutputDir(_ path: String) -> Bool {
        let dir = outputDirectoryURL().resolvingSymlinksInPath().standardizedFileURL.path
        let p = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return p.hasPrefix(dir + "/") && p != dir
    }

    private func historyFileURL() -> URL {
        return URL(fileURLWithPath: featureDataDir("recorder")).appendingPathComponent("history.json")
    }

    private func readHistoryFile() -> (entries: [[String: Any]], settings: [String: Any]) {
        let url = historyFileURL()
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], [:])
        }
        let entries = (obj["entries"] as? [[String: Any]]) ?? []
        let settings = (obj["settings"] as? [String: Any]) ?? [:]
        return (entries, settings)
    }

    @discardableResult
    private func writeHistoryFile(entries: [[String: Any]], settings: [String: Any]) -> Bool {
        let payload: [String: Any] = [
            "version": 1,
            "updatedAt": Date().timeIntervalSince1970,
            "settings": settings,
            "entries": entries
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        let url = historyFileURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func upsertHistory(_ entry: [String: Any]) {
        let (raw, _) = readHistoryFile()
        let newPath = entry["path"] as? String ?? ""
        let newID = entry["id"] as? String ?? ""
        var entries = raw.filter { e in
            let p = e["path"] as? String ?? ""
            let i = e["id"] as? String ?? ""
            if !newPath.isEmpty && p == newPath { return false }
            if !newID.isEmpty && i == newID { return false }
            return true
        }
        entries.insert(entry, at: 0)
        if entries.count > 200 { entries = Array(entries.prefix(200)) }
        writeHistoryFile(entries: entries, settings: savedSettings())
    }

    private func removeHistoryEntry(path: String) {
        let (raw, _) = readHistoryFile()
        let canon = URL(fileURLWithPath: path).standardizedFileURL.path
        let remaining = raw.filter { e in
            let p = e["path"] as? String ?? ""
            return URL(fileURLWithPath: p).standardizedFileURL.path != canon
        }
        if remaining.count != raw.count {
            writeHistoryFile(entries: remaining, settings: savedSettings())
        }
    }

    // MARK: 提示文案与错误映射

    private func isZh() -> Bool {
        return currentLanguage().hasPrefix("zh")
    }

    private var canRecord: Bool {
        if #available(macOS 12.3, *) { return true }
        return false
    }

    private var systemAudioSupported: Bool {
        if #available(macOS 13.0, *) { return true }
        return false
    }

    private func micStatusString() -> String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "notDetermined"
        @unknown default: return "unknown"
        }
    }

    private func screensInfo() -> [[String: Any]] {
        let mainID = NSScreen.main.flatMap { recDisplayID(for: $0) }
        return NSScreen.screens.map { s in
            let id = recDisplayID(for: s) ?? 0
            let scale = s.backingScaleFactor
            return [
                "id": Int(id),
                "name": s.localizedName,
                "width": Int(s.frame.width.rounded()),
                "height": Int(s.frame.height.rounded()),
                "pixelWidth": Int((s.frame.width * scale).rounded()),
                "pixelHeight": Int((s.frame.height * scale).rounded()),
                "scale": Double(scale),
                "main": id == mainID
            ]
        }
    }

    private func screenPermissionMessage() -> String {
        return recL("尚未获得屏幕录制权限。请在「系统设置 → 隐私与安全性 → 屏幕录制」中打开「流光拾账」的开关，然后重新开始录制（首次授权后系统可能要求重新打开应用）。",
                    "Screen Recording permission is required. Enable the “流光拾账” switch in System Settings → Privacy & Security → Screen Recording, then try again (macOS may ask you to relaunch the app after granting access).")
    }

    private func micPermissionMessage() -> String {
        return recL("麦克风权限被拒绝。请在「系统设置 → 隐私与安全性 → 麦克风」中允许「流光拾账」，或关闭「麦克风」后再录制。",
                    "Microphone permission was denied. Allow “流光拾账” in System Settings → Privacy & Security → Microphone, or turn off Microphone and try again.")
    }

    private func displayMissingMessage() -> String {
        return recL("所选显示器当前不可用（可能已断开或分辨率发生变化），请重新选择录制屏幕或区域。",
                    "The selected display is unavailable (it may have been disconnected or changed resolution). Please choose the screen or area again.")
    }

    @available(macOS 12.3, *)
    private func mapCaptureError(_ error: Error) -> (code: String, msg: String) {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain {
            switch ns.code {
            case -3801:
                return ("permission.screen", screenPermissionMessage())
            case -3813, -3814, -3815:
                return ("capture.noSource", recL("没有可录制的屏幕内容（未找到显示器），请检查屏幕录制权限后重试。", "No display is available to record. Check Screen Recording permission and try again."))
            case -3818:
                return ("capture.audio", recL("系统声音采集启动失败。可以关闭「系统声音」后再录制。", "Failed to start system audio capture. Try recording with System Audio turned off."))
            case -3821:
                return ("capture.interrupted", recL("录制被系统中断（可能是显示器断开、锁屏或存储空间不足）。已录制的部分会尽量保存。", "The recording was interrupted by the system (display disconnected, screen locked, or insufficient storage). The recorded portion will be saved if possible."))
            case -3822:
                return ("capture.storage", recL("磁盘空间不足，录制被中断。", "Insufficient disk space; the recording was interrupted."))
            default:
                return ("capture.failed", recL("录制出错（错误码 \(ns.code)）：\(ns.localizedDescription)", "Recording error (code \(ns.code)): \(ns.localizedDescription)"))
            }
        }
        return ("capture.failed", recL("录制出错：\(ns.localizedDescription)", "Recording error: \(ns.localizedDescription)"))
    }

    // MARK: 回复构造

    private func success(_ extra: [String: Any] = [:]) -> [String: Any] {
        var d: [String: Any] = ["ok": true]
        for (k, v) in extra { d[k] = v }
        return d
    }

    private func failure(code: String, msg: String, extra: [String: Any] = [:]) -> [String: Any] {
        var d: [String: Any] = ["ok": false, "code": code, "msg": msg, "error": msg]
        for (k, v) in extra { d[k] = v }
        return d
    }

    // MARK: - 应用内自检辅助（仅 LIUGUANG_SELFTEST 使用）

    var selfTestPhaseName: String { phase.name }
    var selfTestHasAreaSelector: Bool { selector != nil }
    var selfTestLastSavedResult: [String: Any] { lastSavedResult }
    func selfTestHotkeyToggle() {
        if Thread.isMainThread { hotkeyToggle() } else { DispatchQueue.main.async { self.hotkeyToggle() } }
    }
    /// 程序驱动区域选区（与真实拖拽走到同一个 onSelected 收尾）。
    @discardableResult
    func selfTestSelectArea(_ rect: CGRect) -> Bool {
        guard let sel = selector else { return false }
        sel.selfTestSelect(rect: rect)
        return true
    }
    func selfTestCancelSelector() {
        selector?.cancel()
    }
}

func makeRecorderModule() -> FeatureModule {
    return RecorderModule.shared
}
