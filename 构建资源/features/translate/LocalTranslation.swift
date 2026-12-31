import Foundation
import AppKit

#if canImport(Translation) && canImport(SwiftUI)
import Translation
import SwiftUI

/// 本机离线翻译（Apple Translation 框架，macOS 15 及以上）。
///
/// 设计取舍：
/// - Translation 框架的 `TranslationSession` 在 macOS 15 上只能由 SwiftUI 的
///   `.translationTask(_:action:)` 修饰符提供，没有公开的同步/直接构造入口
///   （`TranslationSession(installedSource:target:)` 要 macOS 26 才有，不能用）。
///   所以这里挂一个不可见、非激活、屏幕外的 borderless `NSWindow` + `NSHostingView`，
///   承载一个 1×1 的 SwiftUI 视图；`.translationTask` 在视图上启动会话后执行
///   `session.translate(text)`（返回 `Response`，取 `targetText`）。
/// - 所有入口用 `@available(macOS 15.0, *)` 包裹，调用方在 `#available(macOS 15.0, *)`
///   内调用；更低系统不会引用这些符号。整份实现也在 `canImport` 内，老 SDK（没有
///   Translation 模块）编译时自动省略，应用仍可按 macOS 12 目标编译。
/// - 只有语言包状态为 `.installed` 时才真正走本机；`.supported`（系统支持但未下载）
///   或 `.unsupported` 一律返回 nil，由调用方回退现有在线服务，不在这里弹系统下载面板。
/// - 调用方在后台队列同步等待结果；会话在后台线程里通过信号量拿结果，SwiftUI 窗口的
///   创建/关闭都回到主线程，不抢焦点（`orderBack`，不 `makeKey`）。
/// - 不写磁盘、不打印用户文本；用完即关窗，窗口 `isReleasedWhenClosed = false` + 独立引用
///   保证 ARC 生命周期可控。
@available(macOS 15.0, *)
final class LocalTranslationService {
    static let shared = LocalTranslationService()

    private init() {}

    struct Outcome {
        let text: String
        let detected: String?
    }

    // MARK: - 语言代码映射

    /// 应用内语言代码 → Locale.Language（Apple 翻译用 BCP-47：简繁分别用 zh-Hans / zh-Hant）。
    static func localeLanguage(_ code: String) -> Locale.Language? {
        switch code {
        case "zh-CN": return Locale.Language(identifier: "zh-Hans")
        case "zh-TW": return Locale.Language(identifier: "zh-Hant")
        case "en", "ja", "ko", "fr", "de", "es", "ru", "pt", "it", "ar", "th", "vi":
            return Locale.Language(identifier: code)
        default:
            return nil
        }
    }

    /// Locale.Language → 应用内语言代码；不支持的语言返回 nil。
    static func appCode(for language: Locale.Language) -> String? {
        let id = language.minimalIdentifier.lowercased()
        if id.hasPrefix("zh-hans") || id.hasPrefix("zh-cn") || id.hasPrefix("zh-sg") { return "zh-CN" }
        if id.hasPrefix("zh-hant") || id.hasPrefix("zh-tw") || id.hasPrefix("zh-hk") || id.hasPrefix("zh-mo") { return "zh-TW" }
        let base = id.split(separator: "-").first.map(String.init) ?? id
        let supported: Set<String> = ["en", "ja", "ko", "fr", "de", "es", "ru", "pt", "it", "ar", "th", "vi"]
        return supported.contains(base) ? base : nil
    }

    // MARK: - 能力探测

    /// 系统翻译支持的语言里，落在本应用语言集合内的目标语言代码。
    /// 只用于设置页说明/可用性展示，超时返回已收集的部分（可能为空）。
    static func supportedAppTargets(timeout: TimeInterval) -> [String] {
        let sem = DispatchSemaphore(value: 0)
        let box = LocalTranslationBox<[String]>([])
        Task {
            let languages = await LanguageAvailability().supportedLanguages
            var seen = Set<String>()
            for language in languages {
                if let code = Self.appCode(for: language) { seen.insert(code) }
            }
            box.set(seen.sorted())
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + max(0.2, timeout))
        return box.get()
    }

    // MARK: - 翻译

    /// 尝试本机翻译；任何不可用（系统不支持、语言包未安装、语言不支持、超时、失败、
    /// 结果为空）都返回 nil，由调用方回退在线服务。`from` 必须是具体语言代码，不能是 auto。
    func translateIfPossible(text: String, from: String, to: String, timeout: TimeInterval) -> Outcome? {
        guard from != "auto", from != to else { return nil }
        guard let source = Self.localeLanguage(from), let target = Self.localeLanguage(to) else { return nil }

        let started = Date()
        let total = max(1.0, timeout)

        // 1) 语言包是否已下载安装（installed）。supported = 系统支持但未装，回退在线。
        let statusSem = DispatchSemaphore(value: 0)
        let installedBox = LocalTranslationBox<Bool>(false)
        Task {
            let status = await LanguageAvailability().status(from: source, to: target)
            installedBox.set(status == .installed)
            statusSem.signal()
        }
        if statusSem.wait(timeout: .now() + min(2.0, total * 0.5)) == .timedOut { return nil }
        guard installedBox.get() else { return nil }

        // 2) 用剩余预算真正跑会话
        let remaining = total - Date().timeIntervalSince(started)
        guard remaining > 0.5 else { return nil }
        guard let translated = runSession(text: text, source: source, target: target, timeout: remaining) else {
            return nil
        }
        guard !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Outcome(text: translated, detected: from)
    }

    /// 在隐藏窗口的 SwiftUI 视图上跑一次 `.translationTask`，同步等待结果（仅后台队列调用）。
    private func runSession(text: String, source: Locale.Language, target: Locale.Language,
                            timeout: TimeInterval) -> String? {
        let condition = NSCondition()
        var finished = false
        var cancelled = false
        var output: String?
        var window: NSWindow?

        DispatchQueue.main.async {
            condition.lock()
            if cancelled {
                condition.unlock()
                return
            }
            condition.unlock()

            let configuration = TranslationSession.Configuration(source: source, target: target)
            let view = LocalTranslationTaskView(configuration: configuration, text: text) { result in
                condition.lock()
                if !finished {
                    if case .success(let value) = result { output = value }
                    finished = true
                    condition.broadcast()
                }
                condition.unlock()
            }
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 4, height: 4)
            let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 4, height: 4),
                               styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.alphaValue = 0
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.isMovable = false
            win.collectionBehavior = [.ignoresCycle]
            win.contentView = hosting
            win.orderBack(nil)

            condition.lock()
            if cancelled {
                condition.unlock()
                win.orderOut(nil)
                win.close()
                return
            }
            window = win
            condition.unlock()
        }

        condition.lock()
        let limit = Date().addingTimeInterval(max(0.5, timeout))
        while !finished && condition.wait(until: limit) { }
        if !finished {
            cancelled = true
            finished = true
        }
        let success = !cancelled
        let value = output
        let win = window
        condition.unlock()

        DispatchQueue.main.async {
            win?.orderOut(nil)
            win?.close()
        }
        return success ? value : nil
    }
}

/// 线程安全的简单值盒：把并发任务的结果搬回同步等待的调用方（锁只在这些普通方法里使用）。
final class LocalTranslationBox<T> {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// 实际承载 `.translationTask` 的 SwiftUI 视图：透明、1×1、不可交互。
@available(macOS 15.0, *)
private struct LocalTranslationTaskView: View {
    let configuration: TranslationSession.Configuration
    let text: String
    let completion: (Result<String, Error>) -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                do {
                    let response = try await session.translate(text)
                    completion(.success(response.targetText))
                } catch {
                    completion(.failure(error))
                }
            }
    }
}

#endif
