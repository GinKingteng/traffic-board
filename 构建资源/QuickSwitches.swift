import Foundation
import AppKit
import IOKit
import IOKit.pwr_mgt
import AudioToolbox
import ObjectiveC

/// 快捷开关：把常改的 macOS 系统设置集中到同一页。
/// 只实现白名单内的固定动作；所有改动都直接作用于本机系统，不联网。
final class QuickSwitches {
    static let shared = QuickSwitches()

    static let keys: Set<String> = [
        "dark", "desktop", "hidden", "notch", "mute", "keepAwake",
        "screensaver", "nightShift", "dock", "menubar", "bluetooth", "natural"
    ]
    static let supported: Set<String> = keys

    private let lock = NSLock()
    private var keepAwakeID: IOPMAssertionID = 0
    private var keepAwakeSleepID: IOPMAssertionID = 0
    private let keepAwakePrefKey = "liuguang.keepAwake"
    private var savedVolume: Float = 0
    private var savedVolumeSet = false
    private let notchPrefKey = "liuguang.hideNotch"
    private var notchPanels: [CGDirectDisplayID: NSPanel] = [:]
    private var notchObserver: NSObjectProtocol?
    private var notchEnabled = false

    // MARK: - 对外接口

    func startup() {
        // 恢复上次的藏刘海状态，并监听显示器变化
        let want = kPrefs.bool(forKey: notchPrefKey)
        notchEnabled = want
        if Thread.isMainThread { installNotchObserver(); refreshNotchPanels(enabled: want) }
        else {
            DispatchQueue.main.async { [weak self] in
                self?.installNotchObserver(); self?.refreshNotchPanels(enabled: want)
            }
        }
        // 防止锁屏：把用户的选择记住；应用重启（含更新/重新构建）后自动重新申请断言。
        // 以前没有持久化，应用一重启（我们每次构建都会重启）就会失效，看起来像开关坏了。
        if kPrefs.bool(forKey: keepAwakePrefKey) {
            _ = setKeepAwake(true)
        }
    }

    func shutdown() {
        lock.lock()
        let id = keepAwakeID
        let sleepID = keepAwakeSleepID
        keepAwakeID = 0
        keepAwakeSleepID = 0
        lock.unlock()
        if id != 0 { IOPMAssertionRelease(id) }
        if sleepID != 0 { IOPMAssertionRelease(sleepID) }
        if Thread.isMainThread { refreshNotchPanels(enabled: false) }
        else { DispatchQueue.main.sync { [weak self] in self?.refreshNotchPanels(enabled: false) } }
    }

    func states() -> [String: Any] {
        var out: [String: Any] = [:]
        out["dark"] = stateForDarkMode()
        out["desktop"] = stateForDesktopIcons()
        out["hidden"] = stateForHiddenFiles()
        out["notch"] = stateForNotch()
        out["mute"] = stateForMute()
        out["keepAwake"] = stateForKeepAwake()
        out["screensaver"] = stateForScreenSaver()
        out["nightShift"] = stateForNightShift()
        out["dock"] = stateForDock()
        out["menubar"] = stateForMenuBar()
        out["bluetooth"] = stateForBluetooth()
        out["natural"] = stateForNaturalScroll()
        return out
    }

    func set(_ key: String, on: Bool) -> [String: Any] {
        guard Self.keys.contains(key) else {
            return ["ok": false, "code": "unsupported", "msg": tr("quick.unsupported")]
        }
        let st: [String: Any]
        switch key {
        case "dark":        st = setDarkMode(on)
        case "desktop":     st = setDesktopIcons(on)
        case "hidden":      st = setHiddenFiles(on)
        case "notch":       st = setNotch(on)
        case "mute":        st = setMute(on)
        case "keepAwake":   st = setKeepAwake(on)
        case "screensaver": st = setScreenSaver(on)
        case "nightShift":  st = setNightShift(on)
        case "dock":        st = setDock(on)
        case "menubar":     st = setMenuBar(on)
        case "bluetooth":   st = setBluetooth(on)
        case "natural":     st = setNaturalScroll(on)
        default:            st = unsupportedState()
        }
        if let err = st["err"] as? String {
            return ["ok": false, "code": err.isEmpty ? "failed" : err,
                    "msg": tr("quick.failed"), "state": st]
        }
        if (st["supported"] as? Bool) == false {
            return ["ok": false, "code": "unsupported", "msg": tr("quick.unsupported"), "state": st]
        }
        return ["ok": true, "state": st]
    }

    // MARK: - 状态结构

    private func unsupportedState(_ err: String? = nil) -> [String: Any] {
        var d: [String: Any] = ["on": false, "supported": false]
        if let e = err { d["err"] = e }
        return d
    }
    private func okState(_ on: Bool) -> [String: Any] {
        return ["on": on, "supported": true]
    }
    private func errState(_ code: String) -> [String: Any] {
        return ["on": false, "supported": true, "err": code]
    }

    // MARK: - 通用执行

    private func runProcess(_ path: String, _ args: [String]) -> (code: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines),
                err.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func osa(_ script: String) -> (value: String, code: Int32, error: String?) {
        let r = runProcess("/usr/bin/osascript", ["-e", script])
        if r.code == 0 { return (r.out, 0, nil) }
        let low = (r.err + " " + r.out).lowercased()
        if low.contains("-1743") || low.contains("not authorized") || low.contains("not allowed") || low.contains("不允许") || low.contains("automation") {
            return ("", r.code, "automation")
        }
        return ("", r.code, "failed")
    }

    private func readDefaultsBool(_ domain: String, _ key: String) -> Bool? {
        let r = runProcess("/usr/bin/defaults", ["read", domain, key])
        guard r.code == 0 else { return nil }   // 键不存在时交给调用方用系统默认值
        let s = r.out.lowercased()
        if s == "1" || s == "true" || s == "yes" { return true }
        if s == "0" || s == "false" || s == "no" { return false }
        return false
    }

    @discardableResult
    private func writeDefaultsBool(_ domain: String, _ key: String, _ value: Bool) -> Bool {
        let r = runProcess("/usr/bin/defaults", ["write", domain, key, "-bool", value ? "true" : "false"])
        return r.code == 0
    }

    private func killAll(_ name: String) {
        _ = runProcess("/usr/bin/killall", [name])
    }

    // MARK: - 深色模式

    private func readDark() -> (Bool?, String?) {
        let r = osa("tell application \"System Events\" to tell appearance preferences to get dark mode")
        if let e = r.error { return (nil, e) }
        let s = r.value.lowercased()
        if s == "true" || s == "1" { return (true, nil) }
        if s == "false" || s == "0" { return (false, nil) }
        return (nil, "failed")
    }
    private func stateForDarkMode() -> [String: Any] {
        let (v, e) = readDark()
        if let b = v { return okState(b) }
        return errState(e ?? "failed")
    }
    private func setDarkMode(_ on: Bool) -> [String: Any] {
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on ? "true" : "false")"
        let r = osa(script)
        if let e = r.error { return errState(e) }
        let (v, e2) = readDark()
        if let b = v { return b == on ? okState(b) : errState("failed") }
        return errState(e2 ?? "failed")
    }

    // MARK: - 隐藏桌面图标 / 显示隐藏文件

    private func desktopIconsVisible() -> Bool {
        return readDefaultsBool("com.apple.finder", "CreateDesktop") ?? true
    }
    private func stateForDesktopIcons() -> [String: Any] {
        return okState(!desktopIconsVisible())
    }
    private func setDesktopIcons(_ on: Bool) -> [String: Any] {
        if !writeDefaultsBool("com.apple.finder", "CreateDesktop", !on) { return errState("failed") }
        killAll("Finder")
        let actual = !desktopIconsVisible()
        return actual == on ? okState(actual) : errState("failed")
    }

    private func stateForHiddenFiles() -> [String: Any] {
        return okState(readDefaultsBool("com.apple.finder", "AppleShowAllFiles") ?? false)
    }
    private func setHiddenFiles(_ on: Bool) -> [String: Any] {
        if !writeDefaultsBool("com.apple.finder", "AppleShowAllFiles", on) { return errState("failed") }
        killAll("Finder")
        let actual = readDefaultsBool("com.apple.finder", "AppleShowAllFiles") ?? false
        return actual == on ? okState(actual) : errState("failed")
    }

    // MARK: - 程序坞 / 菜单栏自动隐藏

    private func dockAutoHidden() -> Bool { return readDefaultsBool("com.apple.dock", "autohide") ?? false }
    private func stateForDock() -> [String: Any] { return okState(dockAutoHidden()) }
    private func setDock(_ on: Bool) -> [String: Any] {
        if !writeDefaultsBool("com.apple.dock", "autohide", on) { return errState("failed") }
        killAll("Dock")
        let actual = dockAutoHidden()
        return actual == on ? okState(actual) : errState("failed")
    }

    private func menuBarAutoHidden() -> (Bool?, String?) {
        let r = osa("tell application \"System Events\" to tell dock preferences to get autohide menu bar")
        if let e = r.error { return (nil, e) }
        let s = r.value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if s == "true" || s == "1" { return (true, nil) }
        if s == "false" || s == "0" { return (false, nil) }
        return (nil, "failed")
    }
    private func stateForMenuBar() -> [String: Any] {
        let (v, e) = menuBarAutoHidden()
        if let b = v { return okState(b) }
        return errState(e ?? "failed")
    }
    private func setMenuBar(_ on: Bool) -> [String: Any] {
        let script = "tell application \"System Events\" to tell dock preferences to set autohide menu bar to \(on ? "true" : "false")"
        let r = osa(script)
        if let e = r.error { return errState(e) }
        let (v, e2) = menuBarAutoHidden()
        if let b = v { return b == on ? okState(b) : errState("failed") }
        return errState(e2 ?? "failed")
    }

    // MARK: - 屏幕保护

    private func readScreenSaver() -> (Int?, String?) {
        let r = osa("tell application \"System Events\" to tell screen saver preferences to get delay interval")
        if let e = r.error { return (nil, e) }
        return (Int(r.value.trimmingCharacters(in: .whitespaces)) ?? 0, nil)
    }
    private func stateForScreenSaver() -> [String: Any] {
        let (v, e) = readScreenSaver()
        if let n = v { return okState(n > 0) }
        return e == "automation" ? errState("automation") : unsupportedState()
    }
    private func setScreenSaver(_ on: Bool) -> [String: Any] {
        let target = on ? 300 : 0
        let r = osa("tell application \"System Events\" to tell screen saver preferences to set delay interval to \(target)")
        if let e = r.error { return e == "automation" ? errState("automation") : unsupportedState() }
        let (v, e2) = readScreenSaver()
        if let n = v { return (n > 0) == on ? okState(n > 0) : errState("failed") }
        return e2 == "automation" ? errState("automation") : unsupportedState()
    }

    // MARK: - 夜览（CoreBrightness / CBBlueLightClient）

    private var blueLightClient: AnyObject?
    private static let blueLightClass: AnyClass? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY | RTLD_LOCAL) != nil else { return nil }
        return NSClassFromString("CBBlueLightClient")
    }()

    private func nightShiftClient() -> AnyObject? {
        if let c = blueLightClient { return c }
        guard let cls = Self.blueLightClass else { return nil }
        let initSel = NSSelectorFromString("init")
        guard let imp = class_getMethodImplementation(cls, initSel) else { return nil }
        guard let objAny = class_createInstance(cls, 0) else { return nil }
        let obj = objAny as AnyObject
        // 直接调用 init 的 IMP，并把返回对象以 takeUnretainedValue 取出后存入强引用属性保活。
        // 不能用 perform + takeRetainedValue，否则会多释放一次，缓存对象变成悬垂指针，
        // 后续 states() 调用会在 swift_unknownObjectRetain 闪退。
        typealias InitFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>
        let ready = unsafeBitCast(imp, to: InitFn.self)(obj, initSel).takeUnretainedValue()
        blueLightClient = ready
        return ready
    }

    private static let blueLightSupported: Bool = {
        guard let cls = blueLightClass else { return false }
        let sel = NSSelectorFromString("supportsBlueLightReduction")
        guard let m = class_getClassMethod(cls, sel) else { return false }
        typealias Fn = @convention(c) (AnyClass, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(m), to: Fn.self)(cls, sel)
    }()

    private func nightShiftAvailable() -> Bool {
        return Self.blueLightSupported && nightShiftClient() != nil
    }
    private func readNightShift() -> Bool? {
        guard let c = nightShiftClient() else { return nil }
        var raw = [UInt8](repeating: 0, count: 64)
        let sel = NSSelectorFromString("getBlueLightStatus:")
        let cls: AnyClass = type(of: c)
        guard let imp = class_getMethodImplementation(cls, sel) else { return nil }
        typealias StatusFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        var ok = false
        raw.withUnsafeMutableBytes { buf in
            ok = unsafeBitCast(imp, to: StatusFn.self)(c, sel, buf.baseAddress!)
        }
        if !ok { return nil }
        // Status: BOOL active(0), BOOL enabled(1)
        return raw[1] != 0
    }
    private func writeNightShift(_ on: Bool) -> Bool {
        guard let c = nightShiftClient() else { return false }
        let sel = NSSelectorFromString("setEnabled:")
        let cls: AnyClass = type(of: c)
        guard let imp = class_getMethodImplementation(cls, sel) else { return false }
        typealias BoolFn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        _ = unsafeBitCast(imp, to: BoolFn.self)(c, sel, on)
        if let v = readNightShift() { return v == on }
        return false
    }
    private func stateForNightShift() -> [String: Any] {
        guard nightShiftAvailable(), let on = readNightShift() else { return unsupportedState() }
        return okState(on)
    }
    private func setNightShift(_ on: Bool) -> [String: Any] {
        guard nightShiftAvailable() else { return unsupportedState() }
        guard writeNightShift(on) else { return errState("failed") }
        return readNightShift().map { okState($0) } ?? errState("failed")
    }

    // MARK: - 自然滚动（系统全局偏好）

    private func readNaturalScroll() -> Bool {
        let key = "com.apple.swipescrolldirection" as CFString
        if let v = CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber {
            return v.boolValue
        }
        return true
    }
    private func stateForNaturalScroll() -> [String: Any] { return okState(readNaturalScroll()) }
    private func applyNaturalScroll(_ on: Bool) {
        let key = "com.apple.swipescrolldirection" as CFString
        CFPreferencesSetValue(key, NSNumber(value: on), kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        if let h = dlopen("/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/PreferencePanesSupport", RTLD_LAZY) {
            if let sym = dlsym(h, "setSwipeScrollDirection") {
                typealias Fn = @convention(c) (Bool) -> Void
                unsafeBitCast(sym, to: Fn.self)(on)
                return
            }
        }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("SwipeScrollDirectionDidChangeNotification"), object: nil, userInfo: nil, deliverImmediately: true)
    }
    private func setNaturalScroll(_ on: Bool) -> [String: Any] {
        applyNaturalScroll(on)
        let actual = readNaturalScroll()
        return actual == on ? okState(actual) : errState("failed")
    }

    // MARK: - 静音（CoreAudio 默认输出设备）

    private func defaultOutputDevice() -> AudioDeviceID? {
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return (st == noErr && dev != kAudioObjectUnknown) ? dev : nil
    }
    private func audioGet(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ element: UInt32, _ out: UnsafeMutableRawPointer, _ size: UInt32) -> Bool {
        var s = size
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &s, out) == noErr
    }
    private func audioSet(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ element: UInt32, _ value: UInt32) -> Bool {
        var v = value
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }
    private func readMute() -> Bool? {
        guard let dev = defaultOutputDevice() else { return nil }
        var v: UInt32 = 0
        if audioGet(dev, kAudioDevicePropertyMute, kAudioObjectPropertyElementMain, &v, UInt32(MemoryLayout<UInt32>.size)) {
            return v != 0
        }
        // 有些设备只在声道元素上提供 mute
        var states: [Bool] = []
        for ch: UInt32 in 1...2 {
            var c: UInt32 = 0
            if audioGet(dev, kAudioDevicePropertyMute, ch, &c, UInt32(MemoryLayout<UInt32>.size)) { states.append(c != 0) }
        }
        if states.isEmpty { return nil }
        return states.allSatisfy { $0 }
    }
    private func writeMute(_ on: Bool) -> Bool {
        guard let dev = defaultOutputDevice() else { return false }
        if audioSet(dev, kAudioDevicePropertyMute, kAudioObjectPropertyElementMain, on ? 1 : 0) { return true }
        var any = false
        for ch: UInt32 in 1...2 {
            if audioSet(dev, kAudioDevicePropertyMute, ch, on ? 1 : 0) { any = true }
        }
        return any
    }
    private func readMainVolume(_ dev: AudioDeviceID) -> Float? {
        var v: Float32 = 0
        if audioGet(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain, &v, UInt32(MemoryLayout<Float32>.size)) {
            return v
        }
        return nil
    }
    private func writeMainVolume(_ dev: AudioDeviceID, _ value: Float) -> Bool {
        var v = value
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }
    private func stateForMute() -> [String: Any] {
        guard let on = readMute() else { return unsupportedState() }
        return okState(on)
    }
    private func setMute(_ on: Bool) -> [String: Any] {
        guard let dev = defaultOutputDevice(), let was = readMute() else { return unsupportedState() }
        if on {
            if !was {
                if let vol = readMainVolume(dev), vol > 0.001 { savedVolume = vol; savedVolumeSet = true }
                if !writeMute(true) { return errState("failed") }
            }
        } else {
            if was {
                if !writeMute(false) { return errState("failed") }
                if savedVolumeSet, savedVolume > 0.001, let cur = readMainVolume(dev), cur < 0.01 {
                    _ = writeMainVolume(dev, savedVolume)
                }
            }
        }
        return readMute().map { okState($0) } ?? errState("failed")
    }

    // MARK: - 蓝牙

    private func stateForBluetooth() -> [String: Any] {
        return okState(lgBluetoothPowerGet() != 0)
    }
    private func setBluetooth(_ on: Bool) -> [String: Any] {
        lgBluetoothPowerSet(on ? 1 : 0)
        // 蓝牙硬件状态切换需要一点时间，最多等 0.8 秒
        for _ in 0..<8 {
            if (lgBluetoothPowerGet() != 0) == on { return okState(on) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return (lgBluetoothPowerGet() != 0) == on ? okState(on) : errState("failed")
    }

    // MARK: - 防止锁屏（IOPMAssertion）

    private func stateForKeepAwake() -> [String: Any] {
        lock.lock(); let id = keepAwakeID; let sleepID = keepAwakeSleepID; lock.unlock()
        return okState(id != 0 || sleepID != 0)
    }
    private func setKeepAwake(_ on: Bool) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        if on {
            if keepAwakeID != 0 && keepAwakeSleepID != 0 { return okState(true) }
            var displayID: IOPMAssertionID = 0
            let r1 = IOPMAssertionCreateWithName(kIOPMAssertionTypeNoDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "流光拾账：防止锁屏（显示器）" as CFString, &displayID)
            guard r1 == kIOReturnSuccess else { return errState("failed") }
            var sleepID: IOPMAssertionID = 0
            let r2 = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "流光拾账：防止锁屏（系统）" as CFString, &sleepID)
            if r2 != kIOReturnSuccess {
                IOPMAssertionRelease(displayID)
                return errState("failed")
            }
            keepAwakeID = displayID
            keepAwakeSleepID = sleepID
            kPrefs.set(true, forKey: keepAwakePrefKey)
            kPrefs.synchronize()
            return okState(true)
        } else {
            if keepAwakeID != 0 {
                IOPMAssertionRelease(keepAwakeID)
                keepAwakeID = 0
            }
            if keepAwakeSleepID != 0 {
                IOPMAssertionRelease(keepAwakeSleepID)
                keepAwakeSleepID = 0
            }
            kPrefs.set(false, forKey: keepAwakePrefKey)
            kPrefs.synchronize()
            return okState(false)
        }
    }

    // MARK: - 藏起屏幕刘海

    private func notchFrame(for screen: NSScreen) -> CGRect? {
        if #available(macOS 12.0, *) {
            let top = screen.safeAreaInsets.top
            if top > 0 {
                return CGRect(x: screen.frame.minX, y: screen.frame.maxY - top,
                              width: screen.frame.width, height: top)
            }
        }
        return nil
    }
    private func notchSupported() -> Bool {
        return NSScreen.screens.contains { notchFrame(for: $0) != nil }
    }
    private func stateForNotch() -> [String: Any] {
        if !notchSupported() { return unsupportedState() }
        return okState(notchEnabled)
    }
    private func setNotch(_ on: Bool) -> [String: Any] {
        if !notchSupported() { return unsupportedState() }
        notchEnabled = on
        kPrefs.set(on, forKey: notchPrefKey)
        kPrefs.synchronize()
        let work = { [weak self] in self?.refreshNotchPanels(enabled: on) }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        return okState(on)
    }
    private func installNotchObserver() {
        guard notchObserver == nil else { return }
        notchObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.refreshNotchPanels(enabled: self.notchEnabled)
        }
    }
    private func makeNotchPanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return panel
    }
    private func refreshNotchPanels(enabled: Bool) {
        if !enabled {
            for (_, p) in notchPanels { p.orderOut(nil) }
            notchPanels.removeAll()
            return
        }
        var active = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            guard let frame = notchFrame(for: screen) else { continue }
            let id = screen.displayID
            active.insert(id)
            let panel = notchPanels[id] ?? makeNotchPanel()
            notchPanels[id] = panel
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
        }
        for id in Set(notchPanels.keys).subtracting(active) {
            notchPanels.removeValue(forKey: id)?.orderOut(nil)
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (deviceDescription[key] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}
