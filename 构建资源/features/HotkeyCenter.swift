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
        Def(id: "capture.region", zh: "区域截图", en: "Screenshot", keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey)),
        Def(id: "capture.long", zh: "长截图", en: "Long capture", keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(optionKey)),
        Def(id: "recorder", zh: "录屏", en: "Record", keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey)),
        Def(id: "launcher", zh: "启动台", en: "Launcher", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        Def(id: "quickpanel", zh: "快捷面板", en: "Quick panel", keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey))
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
    /// 网页输入框/文本域/contenteditable 是否聚焦（由主窗口桥上报）。
    private var webTextInputFocused = false

    private var settingsPath: String { kSupport + "/feature_data/hotkeys.json" }

    private init() {}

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
                    DispatchQueue.main.async {
                        // 正在输入文字时不要吞掉 ⌥A/L/R/Space/F：既不截图/录屏，也不突然弹启动台。
                        // 先看网页上报的焦点（覆盖主窗口内输入框），再查系统焦点（覆盖其他应用）。
                        if mgr.webTextInputFocused || mgr.systemTextInputFocused() { return }
                        h()
                    }
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        if status != noErr { handlerRef = nil }
    }

    private func unregisterOne(_ id: String) {
        if let ref = refs[id] { UnregisterEventHotKey(ref) }
        refs[id] = nil
        if let eid = eventIDs[id] { eventMap[eid] = nil; eventIDs[id] = nil }
    }

    @discardableResult
    private func registerOne(_ id: String) -> Bool {
        ensureLoaded()
        guard !paused else { return false }
        unregisterOne(id)
        guard let b = current[id] else { return false }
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

    /// 主窗口 web 页面通过 tbBridge 上报的输入焦点。
    func setWebTextInputFocused(_ focused: Bool) {
        webTextInputFocused = focused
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
                "active": refs[d.id] != nil,
                "isDefault": b.keyCode == d.keyCode && b.modifiers == d.modifiers
            ]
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
        return ["ok": true]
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
        if wasPaused { paused = true } else { save() }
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
}

/// 工具箱「快捷键」板块的原生桥：hotkeys.get / hotkeys.set / hotkeys.reset / hotkeys.pause / hotkeys.resume
final class HotkeyModule: FeatureModule {
    let id = "hotkeys"

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        switch action {
        case "hotkeys.get":
            reply(["ok": true, "items": HotkeyCenter.shared.snapshot()])
        case "hotkeys.set":
            guard let key = params["id"] as? String,
                  let kc = (params["keyCode"] as? NSNumber)?.uint32Value,
                  let md = (params["modifiers"] as? NSNumber)?.uint32Value else {
                reply(["ok": false, "msg": "参数错误"])
                return true
            }
            reply(HotkeyCenter.shared.setBinding(id: key, keyCode: kc, modifiers: md))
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
