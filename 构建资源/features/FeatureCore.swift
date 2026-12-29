import Foundation
import AppKit
import Carbon

/// 流光拾账新功能模块统一协议。模块动作必须带自己的前缀（如 "launcher.list"）。
protocol FeatureModule: AnyObject {
    var id: String { get }
    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool
    func startup()
    func shutdown()
    func reopenFromDock()
}
extension FeatureModule {
    func startup() {}
    func shutdown() {}
    func reopenFromDock() {}
}

/// 全局快捷键（Carbon RegisterEventHotKey，不需要辅助功能权限）。
/// 模块在 startup() 里注册：截图 ⌥A、长截图 ⌥L、录屏 ⌥R、启动台 ⌥Space。
final class GlobalHotKeys {
    static let shared = GlobalHotKeys()
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var handlerRef: EventHandlerRef?

    private init() {}

    private func installIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let event = event, let userData = userData else { return noErr }
                let mgr = Unmanaged<GlobalHotKeys>.fromOpaque(userData).takeUnretainedValue()
                var hkID = EventHotKeyID()
                let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hkID)
                if err == noErr, let h = mgr.handlers[hkID.id] {
                    DispatchQueue.main.async { h() }
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        if status != noErr { handlerRef = nil }
    }

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) -> Bool {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var hkID = EventHotKeyID(signature: OSType(0x4C4C484B), id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hkID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref = ref else { return false }
        handlers[id] = handler
        hotKeyRefs[id] = ref
        return true
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        handlers.removeAll()
    }
}

final class FeatureRouter {
    static let shared = FeatureRouter()
    private var modules: [FeatureModule] = []
    private var started = false
    private let lock = NSLock()

    func setup() {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        modules = allFeatureModules()
        for m in modules { m.startup() }
    }
    func shutdown() {
        lock.lock(); defer { lock.unlock() }
        guard started else { return }
        for m in modules { m.shutdown() }
    }
    func handleAction(_ action: String, params: [String: Any],
                      reply: @escaping ([String: Any]) -> Void) -> Bool {
        setup()
        lock.lock()
        let list = modules
        lock.unlock()
        for m in list {
            if m.handle(action: action, params: params, reply: reply) { return true }
        }
        return false
    }
    func reopenFromDock() {
        setup()
        lock.lock(); let list = modules; lock.unlock()
        for m in list { m.reopenFromDock() }
    }
}

/// 新功能模块的持久数据目录：~/Library/Application Support/流量看板/feature_data/<id>/
func featureDataDir(_ id: String) -> String {
    let p = kSupport + "/feature_data/" + id
    try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    return p
}

/// 新功能模块的前端资源目录：看板.html 同目录下 features/<id>/
func featureResourceDir(_ id: String) -> String {
    // 全新安装时数据目录还没有 features 副本；必须优先使用 App 包内自带的那一份，
    // 否则工具箱、启动台、编辑器等模块会整体缺失。数据目录只在包内资源不存在时兜底。
    let bundled = kResDir + "/features/" + id
    if FileManager.default.fileExists(atPath: bundled) { return bundled }
    return kSupport + "/features/" + id
}

/// 统一的 JSON 响应构造（可保证 ok 字段存在）
func featureReply(_ fields: [String: Any]) -> [String: Any] {
    var d: [String: Any] = ["ok": true]
    for (k, v) in fields { d[k] = v }
    return d
}
