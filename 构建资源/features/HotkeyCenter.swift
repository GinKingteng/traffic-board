import Foundation
import AppKit
import Carbon
import ApplicationServices

/// 全局快捷键统一管理：绑定可读、可改、可恢复默认，持久化到 feature_data/hotkeys.json。
/// 截图/长截图/录屏/启动台/快捷面板都从这里注册；被别的应用占用时每 2.5 秒自动重试接管。
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    struct Binding {
        var keyCode: UInt32
        var modifiers: UInt32
    }

    private struct Def {
        let id: String
        let zh: String
        let en: String
        let keyCode: UInt32
        let modifiers: UInt32
    }

    // 按工具箱里的展示顺序：截图、长截图、录屏在前，启动台、快捷面板在后。
    private let defs: [Def] = [
        // 2027-01-01 真机验收发现：区域截图默认曾是 ⌥A，点「恢复默认」会把用户需求约定的 F2 改掉（H-01 要求 F2）。默认改为 F2。
        Def(id: "capture.region", zh: "区域截图", en: "Screenshot", keyCode: UInt32(kVK_F2), modifiers: 0),
        Def(id: "capture.long", zh: "长截图", en: "Long capture", keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(optionKey)),
        Def(id: "recorder", zh: "录屏", en: "Record", keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey)),
        Def(id: "launcher", zh: "启动台", en: "Launcher", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        Def(id: "quickpanel", zh: "快捷面板", en: "Quick panel", keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey)),
        // 显示/隐藏全部钉图：默认 ⌥⇧P。隐藏全部后钉图都 orderOut、无处右键，必须有一条
        // 全局可达的恢复路径；注册在统一管理里也就跟着有冲突重试、改键与状态显示。
        Def(id: "capture.pins", zh: "显示/隐藏全部钉图", en: "Show/Hide All Pins",
            keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(optionKey | shiftKey))
    ]

    private var current: [String: Binding] = [:]
    private var handlers: [String: () -> Void] = [:]
    private var refs: [String: EventHotKeyRef] = [:]
    private var eventIDs: [String: UInt32] = [:]
    private var eventMap: [UInt32: String] = [:]
    private var nextEventID: UInt32 = 700
    private var handlerRef: EventHandlerRef?
    private var loaded = false
    private var paused = false
    private var retryTimer: Timer?
    private var pauseTimer: Timer?
    private var failed: Set<String> = []
    /// 网页输入框/文本域/contenteditable 是否聚焦（由各承载页面桥上报）。
    /// 每个承载面用自己的 source 分开记：关掉编辑器/面板时只清自己的那一份，
    /// 不会把别处仍聚焦的输入框状态一起抹掉。
    private var webTextFocusSources: Set<String> = []
    private var webTextInputFocused: Bool { return !webTextFocusSources.isEmpty }
    /// 用「只监听、不拦截」的 NSEvent 监听器处理的低修饰键绑定（无 ⌘/⌥/⌃、非纯功能键）。
    private var localMonitors: [String: Any] = [:]
    private var globalMonitors: [String: Any] = [:]
    /// F1–F20 纯功能键：作为单键时仍可走 Carbon（不产生字符、也不是编辑键，不会吞字）。
    private static let functionKeyCodes: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90
    ]

    /// 是否必须走「被动监听、不吞键」：所有无 ⌘/⌥/⌃ 的绑定（含无修饰单键与仅 Shift 组合），
    /// 除 F1–F20 纯功能键外。
    /// 覆盖字母/数字/标点/Tab/Esc/退格/删除/方向键/Home/End/PageUp/PageDown/空格/回车等：
    /// 这些键走 Carbon 会在全局吞掉编辑键（例如 Tab 不能切换焦点、退格删不了字）。
    /// 未授予辅助功能时全局被动监听无法安装，此时不退回 Carbon（宁可不全局触发，也不吞键）。
    private func isPassiveBinding(_ b: Binding) -> Bool {
        let strong = UInt32(cmdKey | optionKey | controlKey)
        if (b.modifiers & strong) != 0 { return false }
        if HotkeyCenter.functionKeyCodes.contains(b.keyCode) { return false }
        return true
    }

    /// 纯功能键绑定（F1–F20 且未加 ⌘/⌥/⌃）：不受文本输入焦点抑制，随时触发。
    private func isPureFunctionKey(_ b: Binding) -> Bool {
        let strong = UInt32(cmdKey | optionKey | controlKey)
        return (b.modifiers & strong) == 0 && HotkeyCenter.functionKeyCodes.contains(b.keyCode)
    }

    private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    private var settingsPath: String { kSupport + "/feature_data/hotkeys.json" }

    private init() {}

    // MARK: LaunchOS 一次性选择标记
    // 只存 UserDefaults 偏好域（kPrefs），不写 hotkeys.json：save() 每次全量重写只保留绑定，附加字段会被抹掉。
    private static let launchOSChoiceKey = "liuguang.hotkeys.launchOSChoice"

    /// 一次性冲突提示的用户选择：nil（未选）/ "kept" / "switched"。未知值一律按未选处理。
    func launchOSChoice() -> String? {
        let v = kPrefs.string(forKey: HotkeyCenter.launchOSChoiceKey)
        return (v == "kept" || v == "switched") ? v : nil
    }

    /// 写入用户的一次性选择；传 nil 清掉（允许冲突提示再次出现）。成功返回 true。
    @discardableResult
    func setLaunchOSChoice(_ choice: String?) -> Bool {
        if let c = choice {
            guard c == "kept" || c == "switched" else { return false }
            kPrefs.set(c, forKey: HotkeyCenter.launchOSChoiceKey)
            return true
        }
        kPrefs.removeObject(forKey: HotkeyCenter.launchOSChoiceKey)
        return true
    }

    // MARK: 读写配置

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        for d in defs { current[d.id] = Binding(keyCode: d.keyCode, modifiers: d.modifiers) }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: settingsPath)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        for d in defs {
            if let b = obj[d.id] as? [String: Any],
               let kc = (b["keyCode"] as? NSNumber)?.uint32Value,
               let md = (b["modifiers"] as? NSNumber)?.uint32Value,
               kc < 200 {  // 允许单键：修饰键为 0 的绑定也要能读回，否则重启后会被默认值覆盖
                current[d.id] = Binding(keyCode: kc, modifiers: md)
            }
        }
    }

    private func save() {
        var out: [String: Any] = [:]
        for d in defs {
            if let b = current[d.id] {
                out[d.id] = ["keyCode": Int(b.keyCode), "modifiers": Int(b.modifiers)]
            }
        }
        try? FileManager.default.createDirectory(atPath: kSupport + "/feature_data", withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: settingsPath), options: .atomic)
        }
    }

    // MARK: Carbon 注册

    private func installIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let event = event, let userData = userData else { return noErr }
                let mgr = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
                var hkID = EventHotKeyID()
                let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hkID)
                if err == noErr, let key = mgr.eventMap[hkID.id], let h = mgr.handlers[key] {
                    // 用户 2026-12-31：快捷键要像浮引一样「任意桌面、任意位置都能触发」——
                    // Carbon 全局热键不再看输入焦点/前台应用/Space，按下即执行。
                    DispatchQueue.main.async { h() }
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        if status != noErr { handlerRef = nil }
    }

    private func unregisterOne(_ id: String) {
        if let ref = refs[id] { UnregisterEventHotKey(ref) }
        refs[id] = nil
        if let eid = eventIDs[id] { eventMap[eid] = nil; eventIDs[id] = nil }
        if let m = localMonitors[id] { NSEvent.removeMonitor(m) }
        localMonitors[id] = nil
        if let m = globalMonitors[id] { NSEvent.removeMonitor(m) }
        globalMonitors[id] = nil
    }

    @discardableResult
    private func registerOne(_ id: String) -> Bool {
        ensureLoaded()
        guard !paused else { return false }
        unregisterOne(id)
        guard let b = current[id] else { return false }
        // 无 ⌘/⌥/⌃ 的非功能键（单键/仅 Shift）：Carbon 会把按键从当前应用拿走，
        // 文本框中就打不出字、编辑键也会失灵。改用本地/全局 NSEvent 被动监听：
        // 只在「非输入焦点」时触发，事件本身照常送到原应用。
        if isPassiveBinding(b) {
            let handler: (NSEvent) -> Bool = { [weak self] ev in
                guard let self = self, !self.paused else { return false }
                guard ev.keyCode == UInt16(b.keyCode),
                      self.carbonModifiers(from: ev.modifierFlags) == b.modifiers else { return false }
                // 输入框/文本域聚焦（网页上报 + 系统可访问性兜底）：不拦截、不触发，字符照常输入。
                if self.webTextInputFocused || self.systemTextInputFocused() { return false }
                if ev.isARepeat { return true }
                if let h = self.handlers[id] { DispatchQueue.main.async { h() } }
                return true
            }
            if let lm = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { ev in
                return handler(ev) ? nil : ev
            }) {
                localMonitors[id] = lm
            }
            // 全局监听器不会收到本应用自己的事件；未授予辅助功能时系统不会安装全局监听，
            // 此时至少保证不吞字（本应用内由本地监听器正常触发）。
            // 未授予辅助功能时明确不注册全局被动监听（也不退回 Carbon 吞键）：只保留应用内本地监听。
            if AXIsProcessTrusted() {
                if let gm = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { ev in
                    _ = handler(ev)
                }) {
                    globalMonitors[id] = gm
                }
            }
            failed.remove(id)
            if failed.isEmpty { retryTimer?.invalidate(); retryTimer = nil }
            return true
        }
        installIfNeeded()
        let eid = nextEventID
        nextEventID += 1
        var hkID = EventHotKeyID(signature: OSType(0x4C4C484B), id: eid)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(b.keyCode, b.modifiers, hkID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref = ref {
            refs[id] = ref
            eventIDs[id] = eid
            eventMap[eid] = id
            failed.remove(id)
            if failed.isEmpty { retryTimer?.invalidate(); retryTimer = nil }
            return true
        }
        failed.insert(id)
        startRetryTimer()
        return false
    }

    private func startRetryTimer() {
        guard retryTimer == nil else { return }
        let t = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            guard let self = self, !self.paused else { return }
            guard !self.failed.isEmpty else {
                self.retryTimer?.invalidate(); self.retryTimer = nil; return
            }
            for id in Array(self.failed) where self.handlers[id] != nil {
                _ = self.registerOne(id)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
    }

    /// 各承载页面通过自己的桥上报的输入焦点（主窗口 main / 编辑器 capture / 快捷面板 hub / 启动台 launcher）。
    func setWebTextInputFocused(_ focused: Bool, source: String = "main") {
        let apply = { [weak self] in
            guard let self = self else { return }
            if focused { self.webTextFocusSources.insert(source) }
            else { self.webTextFocusSources.remove(source) }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// 用系统可访问性判断当前焦点是否在文本框/可编辑区域（其他应用与原生输入框）。
    private func systemTextInputFocused() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused else { return false }
        let ax = el as! AXUIElement
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(ax, kAXRoleAttribute as CFString, &role)
        let r = (role as? String) ?? ""
        if ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(r) { return true }
        // 部分 WebKit 输入控件暴露为自定义 role；AXEditable 是运行时属性名（SDK 未导出常量）。
        var editable: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, "AXEditable" as CFString, &editable) == .success,
           (editable as? Bool) == true { return true }
        return false
    }

    // MARK: 模块接入

    /// 模块把自己的动作交给统一管理；绑定改过之后也会用这里存下的 handler 重新注册。
    func setHandler(id: String, handler: @escaping () -> Void) {
        ensureLoaded()
        handlers[id] = handler
        if refs[id] == nil && !failed.contains(id) { _ = registerOne(id) }
    }

    // MARK: 应用内自检钩子（仅 LIUGUANG_SELFTEST 使用；不经过系统键盘事件）

    /// 该绑定当前是否真的注册成功（Carbon ref / 被动监听器存在）。
    func selfTestIsActive(id: String) -> Bool {
        ensureLoaded()
        return refs[id] != nil || localMonitors[id] != nil
    }

    /// 当前生效的按键组合（keyCode, modifiers）。
    func selfTestBinding(id: String) -> (keyCode: UInt32, modifiers: UInt32)? {
        ensureLoaded()
        guard let b = current[id] else { return nil }
        return (b.keyCode, b.modifiers)
    }

    /// 模拟按下该绑定：调用与全局热键相同的 handler（验证模块接线与状态切换）。
    @discardableResult
    func selfTestFire(id: String) -> Bool {
        ensureLoaded()
        guard let h = handlers[id] else { return false }
        h()
        return true
    }

    // MARK: 给界面用

    func snapshot() -> [[String: Any]] {
        ensureLoaded()
        let en = currentLanguage().hasPrefix("en")
        return defs.map { d in
            let b = current[d.id] ?? Binding(keyCode: d.keyCode, modifiers: d.modifiers)
            return [
                "id": d.id,
                "name": en ? d.en : d.zh,
                "label": comboLabel(keyCode: b.keyCode, modifiers: b.modifiers),
                "defaultLabel": comboLabel(keyCode: d.keyCode, modifiers: d.modifiers),
                "keyCode": Int(b.keyCode),
                "modifiers": Int(b.modifiers),
                "active": refs[d.id] != nil || localMonitors[d.id] != nil,
                "needsAccessibility": isPassiveBinding(b),
                "isDefault": b.keyCode == d.keyCode && b.modifiers == d.modifiers
            ]
        }
    }

    /// 启动台绑定 ⌥Space 且 LaunchOS 正在运行时为 true（只用于工具箱快捷键面板的黄色提示；
    /// 不改默认键、不杀别的应用）。LaunchOS 未运行或启动台改绑了别的键 → false。
    func launchOSConflict() -> Bool {
        ensureLoaded()
        let b = current["launcher"] ?? Binding(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        guard b.keyCode == UInt32(kVK_Space), b.modifiers == UInt32(optionKey) else { return false }
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "app.remixdesign.LaunchOS" && !$0.isTerminated
        }
    }

    func label(for id: String) -> String {
        ensureLoaded()
        guard let b = current[id] else { return "" }
        return comboLabel(keyCode: b.keyCode, modifiers: b.modifiers)
    }

    /// 界面进入「按下新快捷键」状态时先暂停所有全局键，避免按到旧快捷键把别的窗口叫出来。
    func pause() {
        ensureLoaded()
        paused = true
        retryTimer?.invalidate(); retryTimer = nil
        for d in defs { unregisterOne(d.id) }
        pauseTimer?.invalidate()
        let t = Timer(timeInterval: 300, repeats: false) { [weak self] _ in
            self?.resume()
        }
        RunLoop.main.add(t, forMode: .common)
        pauseTimer = t
    }

    func resume() {
        pauseTimer?.invalidate(); pauseTimer = nil
        guard paused else { return }
        paused = false
        for d in defs where handlers[d.id] != nil { _ = registerOne(d.id) }
    }

    func setBinding(id: String, keyCode: UInt32, modifiers: UInt32) -> [String: Any] {
        ensureLoaded()
        guard let d = defs.first(where: { $0.id == id }), let old = current[id] else {
            return ["ok": false, "msg": msg("未知的快捷键项目", "Unknown shortcut")]
        }
        let mods = modifiers & UInt32(cmdKey | shiftKey | optionKey | controlKey)
        // 允许单键（无修饰键）与仅 Shift 的组合——用户明确要求支持单键；是否影响打字由用户自己决定。
        guard keyCode < 200 else {
            return ["ok": false, "msg": msg("不支持这个按键", "Unsupported key")]
        }
        for other in defs where other.id != id {
            if let b = current[other.id], b.keyCode == keyCode, b.modifiers == mods {
                return ["ok": false, "msg": msg("这个组合已经分配给「\(name(of: other))」", "Already used by \(name(of: other))")]
            }
        }
        // 先停用旧绑定，再试新绑定；新绑定被别的应用/系统占用时回滚到旧绑定。
        let wasPaused = paused
        paused = false
        unregisterOne(id)
        current[id] = Binding(keyCode: keyCode, modifiers: mods)
        var ok = true
        if handlers[id] != nil { ok = registerOne(id) }
        if !ok {
            current[id] = old
            unregisterOne(id)
            if handlers[id] != nil { _ = registerOne(id) }
            if wasPaused { pause() }
            return ["ok": false, "msg": msg("这个组合已被其他应用或系统占用，未改动", "This shortcut is taken by another app or the system")]
        }
        if wasPaused { paused = true }
        save()
        // 手动把启动台改回 ⌥Space（49/2048）：清掉一次性选择标记，冲突提示可以再出现一次。
        if id == "launcher" && keyCode == UInt32(kVK_Space) && mods == UInt32(optionKey) {
            setLaunchOSChoice(nil)
        }
        var out: [String: Any] = ["ok": true]
        if isPassiveBinding(Binding(keyCode: keyCode, modifiers: mods)) && !AXIsProcessTrusted() {
            out["notice"] = msg("单键热键已保存：需要开启「辅助功能」才能在其他应用里触发；未开启时不会吞字或吞编辑键（本应用内仍可触发）。",
                                "Single-key shortcut saved. Accessibility permission is needed to trigger it in other apps; without it, typing and editing keys are never swallowed (it still works inside this app).")
        }
        return out
    }

    func resetAll() -> [String: Any] {
        ensureLoaded()
        let wasPaused = paused
        paused = false
        var bad: [String] = []
        for d in defs {
            unregisterOne(d.id)
            current[d.id] = Binding(keyCode: d.keyCode, modifiers: d.modifiers)
            if handlers[d.id] != nil, !registerOne(d.id) { bad.append(name(of: d)) }
        }
        // 暂停只是运行时状态（录制新键期间不触发）；恢复默认值必须无条件落盘，
        // 否则暂停态下 reset 后重启又会读回旧的自定义键。
        if wasPaused { paused = true }
        save()
        // 恢复默认后启动台回到 ⌥Space：与手动改回一致，清掉一次性选择标记。
        setLaunchOSChoice(nil)
        return ["ok": true, "failed": bad]
    }

    // MARK: 文案

    private func name(of d: Def) -> String {
        currentLanguage().hasPrefix("en") ? d.en : d.zh
    }

    private func msg(_ zh: String, _ en: String) -> String {
        currentLanguage().hasPrefix("en") ? en : zh
    }

    private func comboLabel(keyCode: UInt32, modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyName(keyCode)
    }

    private func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        // 功能键
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        // 字母
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        // 数字
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return "Key\(code)"
        }
    }

    // MARK: - 应用内自检辅助（仅 LIUGUANG_SELFTEST 使用）

    func selfTestIsPassive(keyCode: UInt32, modifiers: UInt32) -> Bool {
        return isPassiveBinding(Binding(keyCode: keyCode, modifiers: modifiers))
    }
    /// 当前内存中的绑定与注册方式：carbonRegistered / localMonitor / globalMonitor。
    func selfTestRegistration(id: String) -> [String: Any] {
        ensureLoaded()
        let b = current[id]
        return ["keyCode": b.map { Int($0.keyCode) } ?? -1,
                "modifiers": b.map { Int($0.modifiers) } ?? -1,
                "carbonRegistered": refs[id] != nil,
                "localMonitor": localMonitors[id] != nil,
                "globalMonitor": globalMonitors[id] != nil,
                "paused": paused]
    }
    /// 与监听器相同的触发判定（不含事件键码匹配）。
    /// Carbon 热键（含 ⌘/⌥/⌃ 或纯功能键）不受输入焦点影响：任意应用、任意桌面都可触发；
    /// 被动监听的无修饰单键仍在输入框聚焦时不触发（防吞字）。
    func selfTestWouldTrigger(id: String) -> Bool {
        ensureLoaded()
        guard !paused, let b = current[id], handlers[id] != nil else { return false }
        if isPassiveBinding(b) { return !(webTextInputFocused || systemTextInputFocused()) }
        return true
    }
    var selfTestTextFocusSources: [String] { return Array(webTextFocusSources).sorted() }
}

/// 工具箱「快捷键」板块的原生桥：hotkeys.get / hotkeys.set / hotkeys.reset / hotkeys.pause / hotkeys.resume
final class HotkeyModule: FeatureModule {
    let id = "hotkeys"

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        switch action {
        case "hotkeys.get":
            reply(["ok": true, "items": HotkeyCenter.shared.snapshot(),
                   "axTrusted": AXIsProcessTrusted(),
                   "launchOSConflict": HotkeyCenter.shared.launchOSConflict(),
                   "launchOSChoice": HotkeyCenter.shared.launchOSChoice() ?? ""])
        case "hotkeys.set":
            guard let key = params["id"] as? String,
                  let kc = (params["keyCode"] as? NSNumber)?.uint32Value,
                  let md = (params["modifiers"] as? NSNumber)?.uint32Value else {
                reply(["ok": false, "msg": "参数错误"])
                return true
            }
            reply(HotkeyCenter.shared.setBinding(id: key, keyCode: kc, modifiers: md))
        case "hotkeys.setLaunchOSChoice":
            // 一次性冲突提示的用户选择（kept / switched）；只写 kPrefs，不写 hotkeys.json。
            guard let choice = params["choice"] as? String,
                  choice == "kept" || choice == "switched" else {
                reply(["ok": false, "msg": "参数错误"])
                return true
            }
            let ok = HotkeyCenter.shared.setLaunchOSChoice(choice)
            reply(["ok": ok, "msg": ok ? "" : "参数错误"])
        case "hotkeys.reset":
            reply(HotkeyCenter.shared.resetAll())
        case "hotkeys.pause":
            HotkeyCenter.shared.pause()
            reply(["ok": true])
        case "hotkeys.resume":
            HotkeyCenter.shared.resume()
            reply(["ok": true])
        default:
            return false
        }
        return true
    }
}

func makeHotkeyModule() -> FeatureModule { return HotkeyModule() }
