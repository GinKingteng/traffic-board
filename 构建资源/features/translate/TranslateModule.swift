import Foundation
import AppKit
import NaturalLanguage

/// 翻译模块（动作前缀 `translate.`）。
///
/// 设计取舍：
/// - 只使用公开 HTTPS 翻译接口，不硬编码任何密钥：首选 Google translate_a 公共接口，
///   失败时回退 MyMemory 公共接口，并在响应里用 `provider` / `fallback` 标明来源。
/// - 翻译必须联网；用户文本会作为查询参数发送到上述公开服务。本模块不把用户文本写入磁盘、
///   不打印到日志，只持久化 `prefs.json`（默认目标语言、是否显示输入占位说明）。
/// - 优先走 macOS 15+ 的 Apple Translation 框架做本机离线翻译（`LocalTranslation.swift`）；
///   系统不支持、语言包未安装、语言不支持或本机翻译失败/超时，自动回退现有在线服务。
///   可在偏好里关闭「优先本机」（`preferLocal`，默认开）。
/// - 单次整体超时预算 15 秒（含回退）；文本上限 5000 字符（按 Swift Character 计数）。
final class TranslateModule: FeatureModule {
    static let shared = TranslateModule()

    let id = "translate"

    // MARK: - 常量

    /// 单次翻译允许的最大字符数（按 Swift Character 计数）。
    private let maxTextChars = 5000
    /// 整次翻译（含回退）的超时预算，单位秒。
    private let overallTimeout: TimeInterval = 15
    /// Google 首选接口最多占用的时间；给回退接口留出余量。
    private let googleBudget: TimeInterval = 8.5
    /// MyMemory 免费接口单次查询上限 500 字节；留出余量避免边界失败。
    private let myMemoryMaxBytes = 480
    /// 传给剪贴板的文本上限，防止异常大的 payload。
    private let maxClipboardChars = 200_000
    /// 本机离线翻译最多占用的时间；失败/超时后把余下预算留给在线回退。
    private let localTranslationBudget: TimeInterval = 4

    /// 支持的目标语言（Google / MyMemory 均接受的 RFC3066 风格代码）。
    private static let targetLanguages: [String] = [
        "zh-CN", "zh-TW", "en", "ja", "ko", "fr", "de", "es", "ru", "pt", "it", "ar", "th", "vi"
    ]
    private static let targetLanguageSet = Set(targetLanguages)
    private static let sourceLanguageSet: Set<String> = Set(targetLanguages + ["auto"])
    private static let defaultTarget = "zh-CN"

    private let workQueue = DispatchQueue(label: "liuguang.translate", qos: .userInitiated)

    /// 仅供翻译请求使用的会话：不落盘缓存、不带 Cookie，减少残留。
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    // MARK: - FeatureModule

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        guard action.hasPrefix("translate.") else { return false }

        switch action {
        case "translate.text":
            let text = params["text"] as? String ?? ""
            let fromRaw = params["from"] as? String ?? "auto"
            let toRaw = params["to"] as? String
            workQueue.async {
                let result = self.performTranslate(text: text, fromRaw: fromRaw, toRaw: toRaw)
                DispatchQueue.main.async { reply(result) }
            }
            return true

        case "translate.getPrefs":
            workQueue.async {
                let result = self.prefsReply()
                DispatchQueue.main.async { reply(result) }
            }
            return true

        case "translate.setPrefs":
            workQueue.async {
                let result = self.applyPrefsUpdate(params)
                DispatchQueue.main.async { reply(result) }
            }
            return true

        case "translate.localStatus":
            // 设置页用来决定是否显示「优先使用本机离线翻译」开关。
            workQueue.async {
                let result = self.localStatusReply()
                DispatchQueue.main.async { reply(result) }
            }
            return true

        // 剪贴板动作仅响应用户点击（前端按钮触发）；WKWebView 里 navigator.clipboard 不一定可用，
        // 所以提供原生兜底。前端同时保留 Web API 备用。
        case "translate.readClipboard":
            DispatchQueue.main.async {
                let raw = NSPasteboard.general.string(forType: .string) ?? ""
                var text = raw
                var truncated = false
                if text.count > self.maxClipboardChars {
                    text = String(text.prefix(self.maxClipboardChars))
                    truncated = true
                }
                reply([
                    "ok": true,
                    "text": text,
                    "hasText": !text.isEmpty,
                    "truncated": truncated
                ])
            }
            return true

        case "translate.copy":
            let text = params["text"] as? String ?? ""
            DispatchQueue.main.async {
                if text.isEmpty {
                    reply(self.failure("empty", "没有可复制的内容"))
                    return
                }
                if text.count > self.maxClipboardChars {
                    reply(self.failure("too_long", "复制内容过长"))
                    return
                }
                let pb = NSPasteboard.general
                pb.clearContents()
                let ok = pb.setString(text, forType: .string)
                if ok {
                    reply(["ok": true])
                } else {
                    reply(self.failure("clipboard", "复制到剪贴板失败"))
                }
            }
            return true

        default:
            DispatchQueue.main.async {
                reply(self.failure("unknown_action", "不支持的翻译动作"))
            }
            return true
        }
    }

    // MARK: - 翻译主流程

    private func performTranslate(text rawText: String, fromRaw: String, toRaw: String?) -> [String: Any] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return failure("empty", "请输入要翻译的文本")
        }
        if rawText.count > maxTextChars {
            return failure("too_long", "文本超过 \(maxTextChars) 字符上限，请分段后重试")
        }

        let from = normalizeLang(fromRaw.isEmpty ? "auto" : fromRaw)
        guard Self.sourceLanguageSet.contains(from) else {
            return failure("invalid_lang", "不支持的源语言")
        }

        let requestedTo = (toRaw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prefs = loadPrefs()
        let prefsTarget = prefs.defaultTarget
        let to = normalizeLang(requestedTo.isEmpty ? prefsTarget : requestedTo)
        guard Self.targetLanguageSet.contains(to) else {
            return failure("invalid_lang", "不支持的目标语言")
        }
        if from != "auto" && from == to {
            return failure("same_lang", "源语言与目标语言相同，请更换语言")
        }

        let deadline = Date().addingTimeInterval(overallTimeout)
        var localFallback = false

        // 0) 本机离线翻译（Apple Translation，macOS 15+；受 preferLocal 开关控制）。
        //    只在语言包已安装时用；不支持/未安装/失败/超时都静默让位给下面的在线流程。
        if prefs.preferLocal {
            var triedLocal = false
            if #available(macOS 15.0, *) {
                #if canImport(Translation) && canImport(SwiftUI)
                let localSource = from == "auto" ? localDetectLanguage(rawText) : from
                if localSource != "auto", localSource != to {
                    triedLocal = true
                    let budget = max(1.0, min(localTranslationBudget, deadline.timeIntervalSinceNow))
                    if let r = LocalTranslationService.shared.translateIfPossible(
                        text: rawText, from: localSource, to: to, timeout: budget) {
                        var out: [String: Any] = [
                            "ok": true,
                            "text": r.text,
                            "provider": "apple",
                            "fallback": false,
                            "local": true,
                            "from": from,
                            "to": to
                        ]
                        if let d = r.detected, !d.isEmpty { out["detected"] = d }
                        return out
                    }
                }
                #endif
            }
            localFallback = triedLocal
        }

        // 1) Google 公共接口（首选）
        var googleError: TranslateError
        do {
            let budget = max(1.0, min(googleBudget, deadline.timeIntervalSinceNow))
            let r = try requestGoogle(text: rawText, from: from, to: to, timeout: budget)
            var out: [String: Any] = [
                "ok": true,
                "text": r.text,
                "provider": "google",
                "fallback": false,
                "local": false,
                "from": from,
                "to": to
            ]
            if localFallback { out["localFallback"] = true }
            if let d = r.detected, !d.isEmpty { out["detected"] = d }
            return out
        } catch let e as TranslateError {
            googleError = e
        } catch {
            googleError = .network
        }

        // 2) MyMemory 公共接口（回退），来源在 provider/fallback 字段注明
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 1.0 else {
            return failureFor(googleError: googleError, myMemoryError: .timeout)
        }
        // 「自动检测」且本地估算与目标语言相同：MyMemory 没有 auto 源，会返回 403
        // “PLEASE SELECT TWO DISTINCT LANGUAGES”，以前被 failureFor 笼统报成“翻译请求超时”，
        // 让用户以为是网络问题。这里在回退前明确告知换目标语言。估算只用于这一判断，不影响首选接口。
        if from == "auto", normalizeLang(heuristicDetect(rawText)) == to {
            return failure("same_lang", "检测到的源语言与目标语言相同，请更换目标语言后再翻译")
        }
        do {
            let r = try requestMyMemory(text: rawText, from: from, to: to, timeout: remaining)
            var out: [String: Any] = [
                "ok": true,
                "text": r.text,
                "provider": "mymemory",
                "fallback": true,
                "local": false,
                "from": from,
                "to": to
            ]
            if localFallback { out["localFallback"] = true }
            if let d = r.detected, !d.isEmpty {
                out["detected"] = d
                if r.detectedEstimated { out["detectedEstimated"] = true }
            }
            return out
        } catch let e as TranslateError {
            return failureFor(googleError: googleError, myMemoryError: e)
        } catch {
            return failureFor(googleError: googleError, myMemoryError: .network)
        }
    }

    private func failureFor(googleError: TranslateError, myMemoryError: TranslateError) -> [String: Any] {
        let code: String
        if googleError == .timeout || myMemoryError == .timeout {
            code = "timeout"
        } else if googleError == .network || myMemoryError == .network {
            code = "network"
        } else if myMemoryError == .tooLongForFallback {
            code = "too_long_fallback"
        } else if googleError == .quota || myMemoryError == .quota {
            code = "quota"
        } else {
            code = "provider_failed"
        }
        let msg: String
        switch code {
        case "timeout":
            msg = "翻译请求超时，请检查网络后重试"
        case "network":
            msg = "无法连接翻译服务，请检查网络后重试"
        case "too_long_fallback":
            msg = "主翻译服务暂不可用，备用服务 MyMemory 仅支持约 500 字节以内的短文本，请缩短后重试"
        case "quota":
            msg = "翻译服务可能已达今日免费额度，请稍后重试"
        default:
            msg = "翻译服务暂时不可用，请稍后重试"
        }
        return failure(code, msg)
    }

    // MARK: - Google 公共接口

    /// GET https://translate.googleapis.com/translate_a/single?client=gtx&sl=..&tl=..&dt=t&q=..
    /// 响应：[[["译文","原文",...], ...], null, "检测语言", ...]
    private func requestGoogle(text: String, from: String, to: String,
                               timeout: TimeInterval) throws -> ProviderResult {
        guard var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single") else {
            throw TranslateError.invalidURL
        }
        comps.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: from),
            URLQueryItem(name: "tl", value: to),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = comps.url, url.scheme?.lowercased() == "https" else {
            throw TranslateError.invalidURL
        }
        let data = try fetch(url: url, timeout: timeout)
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = obj as? [Any],
              let segments = root.first as? [Any] else {
            throw TranslateError.badResponse
        }
        var pieces: [String] = []
        for seg in segments {
            // 每段形如 [译文, 原文, ...]；只取第一项拼接完整译文
            guard let arr = seg as? [Any], let piece = arr.first as? String else { continue }
            pieces.append(piece)
        }
        let translated = pieces.joined()
        guard !translated.isEmpty else { throw TranslateError.badResponse }

        var detected: String? = nil
        if root.count > 2, let raw = root[2] as? String {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                let normalized = normalizeLang(clean)
                detected = Self.sourceLanguageSet.contains(normalized)
                    ? normalized
                    : String(clean.prefix(24))
            }
        }
        if detected == nil && from != "auto" { detected = from }
        return ProviderResult(text: translated, detected: detected, detectedEstimated: false)
    }

    // MARK: - MyMemory 公共接口（回退）

    /// GET https://api.mymemory.translated.net/get?q=..&langpair=..|..
    /// 注意：免费接口单次 q 上限 500 字节；超额会返回 responseStatus 429 或
    /// 把 “MYMEMORY WARNING: ...” 塞进 translatedText，必须识别并当作失败。
    private func requestMyMemory(text: String, from: String, to: String,
                                 timeout: TimeInterval) throws -> ProviderResult {
        guard text.utf8.count <= myMemoryMaxBytes else { throw TranslateError.tooLongForFallback }

        if from == "auto" {
            let estimate = heuristicDetect(text)
            // 先按 MyMemory 常见的 autodetect 写法尝试；服务端不接受时，
            // 再用本地脚本/常用词估算出的源语言重试一次（估算只用于回退，不影响首选接口）。
            do {
                let translated = try myMemoryOnce(
                    text: text,
                    langpair: "autodetect|\(to)",
                    timeout: min(8.0, max(1.0, timeout))
                )
                return ProviderResult(text: translated, detected: estimate, detectedEstimated: true)
            } catch let e as TranslateError where e == .timeout || e == .network || e == .tooLongForFallback || e == .quota {
                throw e
            } catch {
                let translated = try myMemoryOnce(
                    text: text,
                    langpair: "\(estimate)|\(to)",
                    timeout: timeout
                )
                return ProviderResult(text: translated, detected: estimate, detectedEstimated: true)
            }
        }

        let translated = try myMemoryOnce(text: text, langpair: "\(from)|\(to)", timeout: timeout)
        return ProviderResult(text: translated, detected: from, detectedEstimated: false)
    }

    private func myMemoryOnce(text: String, langpair: String, timeout: TimeInterval) throws -> String {
        guard var comps = URLComponents(string: "https://api.mymemory.translated.net/get") else {
            throw TranslateError.invalidURL
        }
        comps.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "langpair", value: langpair)
        ]
        guard let url = comps.url, url.scheme?.lowercased() == "https" else {
            throw TranslateError.invalidURL
        }
        let data = try fetch(url: url, timeout: timeout)
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = obj as? [String: Any] else {
            throw TranslateError.badResponse
        }
        if let status = intValue(root["responseStatus"]), status != 200 {
            if status == 429 { throw TranslateError.quota }
            throw TranslateError.provider(status)
        }
        if let quotaFinished = root["quotaFinished"] as? Bool, quotaFinished {
            throw TranslateError.quota
        }
        guard let rd = root["responseData"] as? [String: Any],
              let raw = rd["translatedText"] as? String else {
            throw TranslateError.badResponse
        }
        let translated = decodeHTMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translated.isEmpty else { throw TranslateError.badResponse }
        let upper = translated.uppercased()
        if upper.hasPrefix("MYMEMORY WARNING") || upper.contains("USED ALL AVAILABLE FREE TRANSLATIONS") {
            throw TranslateError.quota
        }
        if upper.contains("QUERY LENGTH LIMIT EXCEEDED") { throw TranslateError.tooLongForFallback }
        if upper.hasPrefix("INVALID LANGUAGE PAIR")
            || upper.hasPrefix("INVALID SOURCE LANGUAGE")
            || upper.hasPrefix("INVALID TARGET LANGUAGE") {
            throw TranslateError.provider(400)
        }
        return translated
    }

    // MARK: - 网络请求

    private final class FetchBox {
        var data: Data?
        var statusCode: Int = 0
        var error: Error?
    }

    /// 同步等待 URLSession 请求（只在后台队列调用）。只允许 HTTPS。
    private func fetch(url: URL, timeout: TimeInterval) throws -> Data {
        guard url.scheme?.lowercased() == "https" else { throw TranslateError.invalidURL }
        let t = max(0.5, timeout)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = t
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        let box = FetchBox()
        let sem = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: req) { data, response, error in
            box.data = data
            box.error = error
            box.statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + (t + 0.7)) == .timedOut {
            task.cancel()
            throw TranslateError.timeout
        }
        if let e = box.error {
            if let u = e as? URLError {
                if u.code == .timedOut || u.code == .cancelled { throw TranslateError.timeout }
            }
            throw TranslateError.network
        }
        guard box.statusCode != 0 else { throw TranslateError.network }
        if box.statusCode == 429 { throw TranslateError.quota }
        guard (200...299).contains(box.statusCode) else { throw TranslateError.http(box.statusCode) }
        guard let data = box.data, !data.isEmpty else { throw TranslateError.badResponse }
        guard data.count <= 3 * 1024 * 1024 else { throw TranslateError.badResponse }
        return data
    }

    // MARK: - 可选的本地估算（仅用于 MyMemory 回退时选择源语言，不是真正的检测）

    /// 先按文字系统粗判；拉丁语系用常见词/特征字母给一个保守估算，判不出时按英文。
    private func heuristicDetect(_ text: String) -> String {
        var kana = 0, hangul = 0, han = 0, cyrillic = 0, arabic = 0, thai = 0, latin = 0
        var hasDe = false, hasEs = false, hasPt = false, hasVi = false
        for sc in text.unicodeScalars {
            let v = sc.value
            switch v {
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            case 0x0400...0x04FF: cyrillic += 1
            case 0x0600...0x06FF: arabic += 1
            case 0x0E00...0x0E7F: thai += 1
            case 0x0041...0x005A, 0x0061...0x007A: latin += 1
            case 0x00C0...0x024F: latin += 1
            default: break
            }
            switch v {
            case 0x00DF, 0x00E4, 0x00F6, 0x00FC: hasDe = true
            case 0x00F1, 0x00BF, 0x00A1: hasEs = true
            case 0x00E3, 0x00F5: hasPt = true
            case 0x0111, 0x01A1, 0x01B0, 0x1EA0...0x1EF9: hasVi = true
            default: break
            }
        }
        if kana > 0 { return "ja" }
        if hangul > 0 { return "ko" }
        if han > 0 && han >= max(1, latin) { return "zh-CN" }
        if cyrillic > 0 { return "ru" }
        if arabic > 0 { return "ar" }
        if thai > 0 { return "th" }
        if hasVi { return "vi" }
        if hasDe { return "de" }
        if hasEs { return "es" }
        if hasPt { return "pt" }
        if latin > 0 { return latinHint(text.lowercased()) }
        return "en"
    }

    private func latinHint(_ lower: String) -> String {
        let tokens = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        if tokens.isEmpty { return "en" }
        let sets: [(String, Set<String>)] = [
            ("fr", ["le", "la", "les", "des", "une", "est", "pour", "dans", "que", "qui", "avec", "pas", "sur", "vous", "nous", "je", "il", "elle", "et", "du", "au", "aux", "ce", "cette", "sont", "être", "avoir"]),
            ("de", ["der", "die", "das", "und", "ist", "nicht", "ein", "eine", "mit", "für", "auf", "von", "den", "dem", "zu", "sich", "auch", "werden", "wird", "ich", "sie", "wir", "es", "im"]),
            ("es", ["el", "la", "los", "las", "una", "es", "para", "que", "con", "por", "como", "más", "pero", "sus", "le", "ya", "este", "esta", "son", "del", "al", "se", "un", "y"]),
            ("pt", ["o", "a", "os", "as", "uma", "é", "para", "que", "com", "por", "como", "mais", "mas", "seu", "sua", "são", "do", "da", "dos", "das", "não", "em", "um", "e"]),
            ("it", ["il", "lo", "la", "gli", "le", "una", "è", "per", "che", "con", "non", "sono", "del", "della", "di", "un", "e", "si", "come", "più", "anche", "nel"]),
            ("vi", ["và", "của", "là", "có", "không", "được", "cho", "những", "các", "một", "người", "trong", "để", "với", "này"])
        ]
        var bestCode = "en"
        var bestScore = 0
        for (code, words) in sets {
            var score = 0
            for tok in tokens where words.contains(tok) { score += 1 }
            if score > bestScore {
                bestScore = score
                bestCode = code
            }
        }
        // 至少命中两个常见词（或文本很短时命中一个）才采信，避免把英文误判。
        let threshold = tokens.count <= 4 ? 1 : 2
        return bestScore >= threshold ? bestCode : "en"
    }

    // MARK: - 本机离线翻译（macOS 15+）辅助

    /// 给本机翻译用：自动检测源语言。NaturalLanguage 判定更准；判不出时退回已有的
    /// 脚本/常用词估算（该估算同时仍用于 MyMemory 回退）。
    private func localDetectLanguage(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let raw = recognizer.dominantLanguage?.rawValue {
            let n = normalizeLang(raw)
            if Self.targetLanguageSet.contains(n) { return n }
        }
        return normalizeLang(heuristicDetect(text))
    }

    /// 本机离线翻译的可用性（设置页据此决定是否显示「优先本机」开关）。
    /// 仅探测系统能力与系统翻译支持的语言，不触发语言包下载、不弹任何界面。
    private func localStatusReply() -> [String: Any] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        var available = false
        var reason = "os_too_old"
        var supportedTargets: [String] = []
        if #available(macOS 15.0, *) {
            #if canImport(Translation) && canImport(SwiftUI)
            available = true
            reason = "ok"
            supportedTargets = LocalTranslationService.supportedAppTargets(timeout: 2.0)
            #else
            reason = "framework_unavailable"
            #endif
        }
        var out: [String: Any] = [
            "ok": true,
            "available": available,
            "osSupported": available,
            "reason": reason,
            "osVersion": osVersion,
            "preferLocal": loadPrefs().preferLocal
        ]
        if available { out["supportedTargets"] = supportedTargets }
        return out
    }

    // MARK: - 语言校验与偏好

    private func normalizeLang(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch s.lowercased() {
        case "auto", "autodetect", "detect", "detectlanguage":
            return "auto"
        case "zh", "zh-cn", "zh-hans", "zh-hans-cn", "cn", "chinese":
            return "zh-CN"
        case "zh-tw", "zh-hant", "zh-hant-tw", "zh-hk", "cht":
            return "zh-TW"
        case "en", "en-us", "en-gb", "english":
            return "en"
        case "ja", "ja-jp", "jp", "japanese":
            return "ja"
        case "ko", "ko-kr", "kr", "korean":
            return "ko"
        case "fr", "fr-fr", "french":
            return "fr"
        case "de", "de-de", "german":
            return "de"
        case "es", "es-es", "spanish":
            return "es"
        case "ru", "ru-ru", "russian":
            return "ru"
        case "pt", "pt-br", "pt-pt", "portuguese":
            return "pt"
        case "it", "it-it", "italian":
            return "it"
        case "ar", "ar-sa", "arabic":
            return "ar"
        case "th", "th-th", "thai":
            return "th"
        case "vi", "vi-vn", "vietnamese":
            return "vi"
        default:
            return s
        }
    }

    private struct TranslatePrefs {
        var defaultTarget: String
        var showHint: Bool
        /// 是否优先使用本机离线翻译（macOS 15+）；默认开。旧 prefs.json 没有该键时按 true。
        var preferLocal: Bool
        var dictionary: [String: Any] {
            ["defaultTarget": defaultTarget, "showHint": showHint, "preferLocal": preferLocal]
        }
    }

    private func prefsFileURL() -> URL {
        URL(fileURLWithPath: featureDataDir("translate")).appendingPathComponent("prefs.json")
    }

    /// 只包含偏好，不含任何翻译内容。文件缺失/损坏时回退默认值。
    private func loadPrefs() -> TranslatePrefs {
        var prefs = TranslatePrefs(defaultTarget: Self.defaultTarget, showHint: true, preferLocal: true)
        guard let data = try? Data(contentsOf: prefsFileURL()),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any] else {
            return prefs
        }
        if let t = dict["defaultTarget"] as? String {
            let n = normalizeLang(t)
            if Self.targetLanguageSet.contains(n) { prefs.defaultTarget = n }
        }
        if let h = dict["showHint"] as? Bool { prefs.showHint = h }
        if let p = dict["preferLocal"] as? Bool { prefs.preferLocal = p }
        return prefs
    }

    private func savePrefs(_ prefs: TranslatePrefs) -> Bool {
        do {
            let dir = featureDataDir("translate")
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: prefs.dictionary,
                                                  options: [.prettyPrinted, .sortedKeys])
            try data.write(to: prefsFileURL(), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func prefsReply() -> [String: Any] {
        var out = loadPrefs().dictionary
        out["ok"] = true
        return out
    }

    private func applyPrefsUpdate(_ params: [String: Any]) -> [String: Any] {
        var prefs = loadPrefs()
        var touched = false

        if let raw = params["defaultTarget"] {
            guard let s = raw as? String else {
                return failure("invalid_target", "默认目标语言格式不正确")
            }
            let n = normalizeLang(s)
            guard Self.targetLanguageSet.contains(n) else {
                return failure("invalid_target", "不支持的目标语言")
            }
            prefs.defaultTarget = n
            touched = true
        }
        if let raw = params["showHint"] {
            guard let b = raw as? Bool else {
                return failure("invalid_prefs", "占位说明开关格式不正确")
            }
            prefs.showHint = b
            touched = true
        }
        if let raw = params["preferLocal"] {
            guard let b = raw as? Bool else {
                return failure("invalid_prefs", "本机翻译开关格式不正确")
            }
            prefs.preferLocal = b
            touched = true
        }
        guard touched else { return prefsReply() }
        guard savePrefs(prefs) else {
            return failure("prefs_write", "偏好设置保存失败，请检查磁盘权限")
        }
        var out = prefs.dictionary
        out["ok"] = true
        return out
    }

    // MARK: - 小工具

    private struct ProviderResult {
        let text: String
        let detected: String?
        let detectedEstimated: Bool
    }

    private enum TranslateError: Error, Equatable {
        case invalidURL
        case timeout
        case network
        case http(Int)
        case provider(Int)
        case badResponse
        case quota
        case tooLongForFallback
    }

    private func failure(_ code: String, _ msg: String) -> [String: Any] {
        ["ok": false, "code": code, "msg": msg]
    }

    private func intValue(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private func decodeHTMLEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        let pairs: [(String, String)] = [
            ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")
        ]
        for (k, v) in pairs {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}

func makeTranslateModule() -> FeatureModule {
    TranslateModule.shared
}
