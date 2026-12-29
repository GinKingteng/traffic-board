import Foundation
import AppKit
import Darwin

/// 软件级清理模块：只清理用户目录下 `~/Library/Caches` 与 `~/Library/Logs` 的顶层条目。
/// - 绝不触碰 /System、/Library、~/Library/Application Support 等系统或用户资料；
/// - 扫描在后台串行队列执行，递归统计大小（不跟随符号链接、限制深度）；
/// - 清理只接受最近一次扫描返回且仍在白名单根目录内的条目，用 trashItem 移到废纸篓（可恢复），绝不 rm；
/// - 记录最近一次清理时间、释放大小与历史到 featureDataDir("cleaner")/state.json。
final class CleanerModule: NSObject, FeatureModule {
    static let shared = CleanerModule()

    var id: String { "cleaner" }

    private let workQueue = DispatchQueue(label: "com.liuliangkanban.cleaner.work", qos: .userInitiated)
    private let lock = NSLock()
    private let maxDepth = 40
    private let historyLimit = 20
    private let ownEntryNames: Set<String> = [
        "com.liuliangkanban.app",
        "com.trafficboard.app",
        "流量看板"
    ]

    private let cachesRoot: String
    private let logsRoot: String

    private struct CleanEntry {
        let id: String
        let name: String
        let path: String
        let kind: String
        let isDirectory: Bool
        let size: Int64
        let modifiedAt: Int
        let itemCount: Int
        let bundleId: String?
        let deniedCount: Int
    }

    /// 最近一次扫描的条目索引：clean 只信这里返回过的 id，绝不直接信任前端传来的路径。
    private var scanIndex: [String: CleanEntry] = [:]
    private var lastScanAt: Int = 0

    override init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        cachesRoot = (home as NSString).appendingPathComponent("Library/Caches")
        logsRoot = (home as NSString).appendingPathComponent("Library/Logs")
        super.init()
    }

    // MARK: - 路径 / 范围校验

    private func L(_ zh: String, _ en: String) -> String {
        return currentLanguage().hasPrefix("zh") ? zh : en
    }

    private func isOwnEntry(_ name: String) -> Bool {
        return ownEntryNames.contains(name.lowercased()) || ownEntryNames.contains(name)
    }

    private func isHiddenName(_ name: String) -> Bool {
        return name.hasPrefix(".")
    }

    /// 仅接受两个允许根目录下的直接子条目；返回该条目所属根。
    private func topLevelRoot(forPath path: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        guard !isHiddenName(name), !isOwnEntry(name) else { return nil }
        if parent == cachesRoot || parent == logsRoot {
            return parent
        }
        return nil
    }

    /// 校验一个规范化后的绝对路径是否为允许清理/显示的顶层条目；返回 nil 表示通过，否则为原因。
    private func validationError(forNormalizedPath path: String) -> String? {
        guard topLevelRoot(forPath: path) != nil else {
            return L("路径不在允许的 ~/Library/Caches 或 ~/Library/Logs 顶层条目范围内",
                     "Path is not a top-level item under ~/Library/Caches or ~/Library/Logs")
        }
        var st = stat()
        if lstat(path, &st) != 0 {
            return L("条目已不存在或无法访问", "Item no longer exists or is not accessible")
        }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            return L("条目是符号链接，已跳过", "Item is a symbolic link and was skipped")
        }
        if mode != S_IFDIR && mode != S_IFREG {
            return L("条目类型不受支持", "Unsupported item type")
        }
        return nil
    }

    // MARK: - 扫描

    private struct TreeStat {
        var size: Int64 = 0
        var itemCount: Int = 1
        var newestMtime: Int = 0
        var denied: Int = 0
        var skippedLinks: Int = 0
    }

    /// 递归统计顶层条目大小：手写迭代栈、不跟随符号链接、限制深度；无权限目录计入 denied 并继续。
    private func treeStat(topPath: String, topIsDirectory: Bool) -> TreeStat {
        var result = TreeStat()
        var topStat = stat()
        if lstat(topPath, &topStat) == 0 {
            result.newestMtime = Int(topStat.st_mtimespec.tv_sec)
            if topIsDirectory == false && (topStat.st_mode & S_IFMT) == S_IFREG {
                result.size = Int64(topStat.st_size)
            }
        }
        if !topIsDirectory { return result }

        let children: [String]
        do {
            children = try FileManager.default.contentsOfDirectory(atPath: topPath)
        } catch {
            result.denied += 1
            return result
        }
        var stack: [(path: String, depth: Int)] = children.map { (topPath + "/" + $0, 1) }

        while let cur = stack.popLast() {
            var st = stat()
            if lstat(cur.path, &st) != 0 {
                result.denied += 1
                continue
            }
            let mode = st.st_mode & S_IFMT
            let mt = Int(st.st_mtimespec.tv_sec)
            if mt > result.newestMtime { result.newestMtime = mt }
            if mode == S_IFLNK {
                result.skippedLinks += 1
                continue
            }
            if mode == S_IFDIR {
                result.itemCount += 1
                if cur.depth >= maxDepth {
                    result.denied += 1
                    continue
                }
                do {
                    let sub = try FileManager.default.contentsOfDirectory(atPath: cur.path)
                    for n in sub {
                        stack.append((cur.path + "/" + n, cur.depth + 1))
                    }
                } catch {
                    result.denied += 1
                }
            } else if mode == S_IFREG {
                result.itemCount += 1
                if st.st_size > 0 {
                    result.size += Int64(st.st_size)
                }
            } else {
                // socket / fifo 等特殊文件：计入条目数，不计大小
                result.itemCount += 1
            }
        }
        return result
    }

    /// 若名称形如反向域名（com.example.app），返回 bundleId，否则 nil。
    private func bundleIdIfAny(_ name: String) -> String? {
        guard name.contains(".") else { return nil }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        for part in parts {
            if part.isEmpty { return nil }
            for ch in part.unicodeScalars {
                let isAlnum = (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "_"
                if !isAlnum { return nil }
            }
        }
        return name
    }

    private struct RootListing {
        var names: [String] = []
        var failed: Bool = false
        var errorText: String = ""
    }

    private func listRoot(_ root: String) -> RootListing {
        var out = RootListing()
        if !FileManager.default.fileExists(atPath: root) {
            return out
        }
        do {
            out.names = try FileManager.default.contentsOfDirectory(atPath: root)
        } catch {
            out.failed = true
            out.errorText = error.localizedDescription
        }
        return out
    }

    private func scanInternal() -> [String: Any] {
        let started = Date()
        let now = Int(started.timeIntervalSince1970)
        let zh = currentLanguage().hasPrefix("zh")
        var skippedSymlinks = 0
        var skippedProtected = 0
        var deniedTotal = 0
        var errors: [String] = []
        var listed: [CleanEntry] = []
        var newIndex: [String: CleanEntry] = [:]
        var failedRoots = 0
        var existingRoots = 0

        let roots: [(path: String, kind: String, label: String)] = [
            (cachesRoot, "cache", "~/Library/Caches"),
            (logsRoot, "log", "~/Library/Logs")
        ]

        for root in roots {
            if FileManager.default.fileExists(atPath: root.path) { existingRoots += 1 }
            let listing = listRoot(root.path)
            if listing.failed {
                failedRoots += 1
                errors.append(zh ? "无法读取 \(root.label)：\(listing.errorText)"
                                 : "Cannot read \(root.label): \(listing.errorText)")
                continue
            }
            for name in listing.names.sorted() {
                if isHiddenName(name) {
                    skippedProtected += 1
                    continue
                }
                if isOwnEntry(name) {
                    skippedProtected += 1
                    continue
                }
                let entryPath = root.path + "/" + name
                var st = stat()
                if lstat(entryPath, &st) != 0 {
                    deniedTotal += 1
                    continue
                }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK {
                    skippedSymlinks += 1
                    continue
                }
                let isDir = (mode == S_IFDIR)
                if !isDir && mode != S_IFREG {
                    // 顶层 socket / fifo 等特殊文件不进入清理范围
                    skippedProtected += 1
                    continue
                }
                let tree = treeStat(topPath: entryPath, topIsDirectory: isDir)
                deniedTotal += tree.denied
                skippedSymlinks += tree.skippedLinks
                let entryId = UUID().uuidString
                let entry = CleanEntry(
                    id: entryId,
                    name: name,
                    path: entryPath,
                    kind: root.kind,
                    isDirectory: isDir,
                    size: tree.size,
                    modifiedAt: tree.newestMtime > 0 ? tree.newestMtime : Int(st.st_mtimespec.tv_sec),
                    itemCount: tree.itemCount,
                    bundleId: bundleIdIfAny(name),
                    deniedCount: tree.denied
                )
                listed.append(entry)
                newIndex[entryId] = entry
            }
        }

        if existingRoots > 0 && failedRoots == existingRoots {
            let msg = zh ? "无法读取缓存与日志目录，请检查访问权限（完全磁盘访问权限）"
                         : "Cannot read the caches and logs directories. Check access permissions (Full Disk Access)."
            return ["ok": false, "msg": msg, "errors": errors]
        }

        listed.sort { a, b in
            if a.size != b.size { return a.size > b.size }
            if a.name != b.name { return a.name.localizedCompare(b.name) == .orderedAscending }
            return a.kind < b.kind
        }

        var totalSize: Int64 = 0
        for e in listed { totalSize += e.size }

        let items: [[String: Any]] = listed.map { e in
            var d: [String: Any] = [
                "id": e.id,
                "name": e.name,
                "path": e.path,
                "kind": e.kind,
                "size": e.size,
                "modifiedAt": e.modifiedAt,
                "itemCount": e.itemCount,
                "isDirectory": e.isDirectory,
                "ownedByApp": false
            ]
            if let b = e.bundleId { d["bundleId"] = b }
            if e.deniedCount > 0 {
                d["partial"] = true
                d["deniedCount"] = e.deniedCount
            }
            return d
        }

        lock.lock()
        scanIndex = newIndex
        lastScanAt = now
        lock.unlock()

        let elapsedMs = Int((Date().timeIntervalSince(started) * 1000).rounded())
        var result: [String: Any] = [
            "ok": true,
            "items": items,
            "totalSize": totalSize,
            "totalCount": listed.count,
            "scanDurationMs": elapsedMs,
            "scannedAt": now,
            "deniedCount": deniedTotal,
            "skippedSymlinks": skippedSymlinks,
            "skippedProtected": skippedProtected,
            "roots": [cachesRoot, logsRoot],
            "errors": errors
        ]
        if failedRoots > 0 { result["partial"] = true }
        return result
    }

    // MARK: - 清理

    private func parseIds(_ params: [String: Any]) -> [String] {
        var raw: [String] = []
        if let arr = params["ids"] as? [String] {
            raw = arr
        } else if let arr = params["ids"] as? [Any] {
            raw = arr.compactMap { $0 as? String }
        }
        var seen = Set<String>()
        var out: [String] = []
        for id in raw {
            if id.isEmpty { continue }
            if seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    private func cleanInternal(params: [String: Any]) -> [String: Any] {
        let ids = parseIds(params)
        let zh = currentLanguage().hasPrefix("zh")
        if ids.isEmpty {
            return [
                "ok": false,
                "freed": 0,
                "successCount": 0,
                "failedCount": 0,
                "errors": [],
                "msg": zh ? "未选择任何条目" : "No items selected"
            ]
        }

        var freed: Int64 = 0
        var successCount = 0
        var failedCount = 0
        var errors: [[String: Any]] = []
        var cleanedNames: [String] = []

        for id in ids {
            lock.lock()
            let entry = scanIndex[id]
            lock.unlock()

            guard let e = entry else {
                failedCount += 1
                errors.append([
                    "id": id,
                    "name": "",
                    "msg": zh ? "条目不在最近一次扫描结果中，请重新扫描"
                               : "Item is not in the latest scan result. Please scan again."
                ])
                continue
            }

            let normalized = URL(fileURLWithPath: e.path).standardizedFileURL.path
            if let why = validationError(forNormalizedPath: normalized) {
                failedCount += 1
                errors.append(["id": id, "name": e.name, "msg": why])
                continue
            }

            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: normalized), resultingItemURL: nil)
                freed += e.size
                successCount += 1
                cleanedNames.append(e.name)
                lock.lock()
                scanIndex.removeValue(forKey: id)
                lock.unlock()
            } catch {
                failedCount += 1
                let reason = error.localizedDescription
                errors.append([
                    "id": id,
                    "name": e.name,
                    "msg": (zh ? "移入废纸篓失败：" : "Failed to move to Trash: ") + reason
                ])
            }
        }

        if successCount > 0 {
            appendCleanRecord(freed: freed, successCount: successCount, failedCount: failedCount, names: cleanedNames)
        }

        if successCount == 0 {
            return [
                "ok": false,
                "freed": 0,
                "successCount": 0,
                "failedCount": failedCount,
                "errors": errors,
                "msg": zh ? "没有条目被移入废纸篓，请查看失败原因" : "No items were moved to Trash. See the failure details."
            ]
        }

        var result: [String: Any] = [
            "ok": true,
            "freed": freed,
            "successCount": successCount,
            "failedCount": failedCount,
            "errors": errors
        ]
        if failedCount > 0 {
            result["msg"] = zh ? "部分条目未能清理，详见失败明细" : "Some items could not be cleaned. See the failure details."
        }
        return result
    }

    // MARK: - 历史记录

    private func statePath() -> String {
        return featureDataDir("cleaner") + "/state.json"
    }

    private func loadStateHistory() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: statePath())),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hist = obj["history"] as? [[String: Any]] else {
            return []
        }
        return Array(hist.prefix(historyLimit))
    }

    private func appendCleanRecord(freed: Int64, successCount: Int, failedCount: Int, names: [String]) {
        let now = Int(Date().timeIntervalSince1970)
        var records = loadStateHistory()
        let record: [String: Any] = [
            "at": now,
            "freed": freed,
            "successCount": successCount,
            "failedCount": failedCount,
            "names": names
        ]
        records.insert(record, at: 0)
        if records.count > historyLimit { records = Array(records.prefix(historyLimit)) }
        let state: [String: Any] = [
            "lastCleanAt": now,
            "lastFreed": freed,
            "history": records
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        let dir = featureDataDir("cleaner")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: statePath()), options: .atomic)
    }

    private func historySnapshot() -> [String: Any] {
        let records = loadStateHistory()
        var lastCleanAt = 0
        var lastFreed: Int64 = 0
        if let first = records.first {
            lastCleanAt = (first["at"] as? Int) ?? 0
            if let f = first["freed"] as? Int64 {
                lastFreed = f
            } else if let d = first["freed"] as? Double {
                lastFreed = Int64(d)
            } else if let i = first["freed"] as? Int {
                lastFreed = Int64(i)
            }
        }
        return [
            "ok": true,
            "records": records,
            "lastCleanAt": lastCleanAt,
            "lastFreed": lastFreed
        ]
    }

    // MARK: - Finder 显示

    private func revealInternal(params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let zh = currentLanguage().hasPrefix("zh")
        let explicitId = params["id"] as? String
        let explicitPath = params["path"] as? String

        var candidate: String?
        if let id = explicitId, !id.isEmpty {
            lock.lock()
            candidate = scanIndex[id]?.path
            lock.unlock()
        }
        if candidate == nil, let p = explicitPath, !p.isEmpty {
            candidate = p
        }
        guard let raw = candidate else {
            DispatchQueue.main.async {
                reply(["ok": false, "msg": zh ? "缺少条目 id 或路径" : "Missing item id or path"])
            }
            return
        }

        let normalized = URL(fileURLWithPath: raw).standardizedFileURL.path
        if let why = validationError(forNormalizedPath: normalized) {
            DispatchQueue.main.async { reply(["ok": false, "msg": why]) }
            return
        }
        DispatchQueue.main.async {
            if !FileManager.default.fileExists(atPath: normalized) {
                reply(["ok": false, "msg": zh ? "条目已不存在" : "Item no longer exists"])
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: normalized)])
            reply(["ok": true])
        }
    }

    // MARK: - 动作

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        guard action.hasPrefix("cleaner.") else { return false }
        switch action {
        case "cleaner.scan":
            workQueue.async { [weak self] in
                guard let self = self else { return }
                let result = self.scanInternal()
                DispatchQueue.main.async { reply(result) }
            }
            return true

        case "cleaner.clean":
            workQueue.async { [weak self] in
                guard let self = self else { return }
                let result = self.cleanInternal(params: params)
                DispatchQueue.main.async { reply(result) }
            }
            return true

        case "cleaner.history":
            workQueue.async { [weak self] in
                guard let self = self else { return }
                let result = self.historySnapshot()
                DispatchQueue.main.async { reply(result) }
            }
            return true

        case "cleaner.reveal":
            workQueue.async { [weak self] in
                guard let self = self else { return }
                self.revealInternal(params: params, reply: reply)
            }
            return true

        default:
            let msg = L("不支持的操作：\(action)", "Unsupported action: \(action)")
            DispatchQueue.main.async { reply(["ok": false, "msg": msg]) }
            return true
        }
    }
}

func makeCleanerModule() -> FeatureModule {
    return CleanerModule.shared
}
