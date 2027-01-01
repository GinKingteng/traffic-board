// LongSessionSidecar.swift
// A5：长截图会话 sidecar 证据 JSON（纯数据 + 原子写文件）。
// 每帧一条结果记录（只记数值/行号/原因，不记画面内容），summary 记录会话级质量快照。
// 同时被 App（features/capture/*.swift）与 T26 离线回归编译。

import Foundation

/// 单帧结果记录（kind：identical / appended / rejected / aboveTop / tooFast / review / reanchor，
/// 以及生产补充的 unstable / skipped / dirflip / limit）。
struct LongSessionTraceEntry: Codable, Sendable {
    var frameIndex: Int
    var timeSinceStart: Double
    var kind: String
    var delta: Int = 0
    var confidence: Double = 0
    var residual: Double = 0
    var rejectReason: String = ""
    var offset: Int = 0          // 结果应用后的锚点（帧顶 doc 坐标）
    var total: Int = 0           // 结果应用后的画布总长
    var seamDocY: Int = -1       // 接缝 doc 坐标（-1 表示本帧无接缝）
    var blankSeam: Bool = false
    var topBand: Int = 0
    var bottomBand: Int = 0
    // A5 补齐（69 §A5 清单；全部追加在末尾并带默认值，保持既有调用/旧 sidecar 读取兼容）
    var accepted: Bool = false       // 本帧是否被接受为追加帧（kind == appended）
    var meanDiff: Double = 0         // 整帧/有效内容区灰度均差（与 identical 判定同一口径）
    var frameTopDocY: Int = -1       // 本帧帧顶在画布中的 doc 坐标（取引擎定位结果，未定位时沿用当前锚点）
    var seamFrameRow: Int = -1       // 接缝在帧内的行号（-1 表示本帧无接缝）
    var appendEndRow: Int = -1       // 追加终点帧行（-1 表示本帧无追加）
    var reanchorDocY: Int = -1       // 重锚定 doc 坐标（等价 reanchorOffset；-1 未重锚定）
    var reanchorReason: String = ""  // 重锚定失败原因（空 = 成功/未尝试）
    var frames: Int = 0              // 记录该帧时已接受的拼接帧数
}

struct LongSessionSeam: Codable, Sendable {
    var frameIndex: Int
    var seamDocY: Int
    var blankSeam: Bool
}

struct LongSessionTraceSummary: Codable, Sendable {
    var rect: [Double]           // 选区 [x, y, w, h]（屏幕坐标）
    var width: Int               // 最终画布宽
    var height: Int              // 最终画布高
    var frames: Int              // 已接受帧数（含首帧）
    var rejected: Int            // 被拒收帧次数
    var partial: Bool
    var partialReason: String
    var seams: [LongSessionSeam]
    var durationMs: Int
    var status: String = ""      // done / failed / cancelled（补充证据）
    var finalPath: String = ""   // 最终长图落盘路径（成功时）
    // A5 补齐（69 §A5 清单；追加在末尾并带默认值，保持既有调用兼容）
    var sessionId: String = ""           // 会话 id（与文件名同源）
    var startedAt: Double = 0            // 会话开始时间（Unix 时间戳，秒）
    var finishedAt: Double = 0           // 写 sidecar 的时间（Unix 时间戳，秒）
    var direction: String = ""           // vertical / horizontal
    var platform: String = ""            // 如 macOS 15.1.0
    var appVersion: String = ""          // CFBundleShortVersionString
    var limitReached: Bool = false       // 会话到达长度/帧数上限
    var blankSeams: Int = 0              // 空白接缝数
    var nonBlankSeams: Int = 0           // 非空白接缝数
    var lastRejectReason: String = ""    // 最近一次拒收原因
    var lastConfidence: Double = 0       // 最近一次接受帧的置信度
    var canvasHeight: Int = 0            // 最终画布高度（canvasImage）
    var finalHeight: Int = 0             // 最终输出高度（落盘图）
    // 手动高频连续抓帧诊断（追加在末尾并带默认值，保持既有构造/T26 兼容）
    var captureDrops: Int = 0            // 队满丢弃的帧数
    var effectiveFps: Double = 0         // 高频抓帧平均帧率（捕获帧数 / 定时器运行秒数）
    // P1-10 / T-10 / T-06（2027-01-01，追加在末尾并带默认值，保持既有构造/T26 兼容）
    var pendingFramesMax: Int = 0        // 待消费队列帧数高水位（内存/积压有界断言）
    var pendingBytesMax: Int = 0         // 待消费队列字节数高水位
    var captureDuplicatesSkipped: Int = 0 // 队尾同指纹的纯重复帧跳过数（不占队列、不计 drops）
    var terminalRecaptureAttempted: Bool = false // 完成前是否重新抓了当前画面（T-10）
    var terminalRecaptureResult: String = ""     // used | capture_failed | unlocated | gap | above_top | review | size_mismatch | not_attempted
    var footerAppendRows: Int = 0        // 固定底栏末尾补齐追加的行数（含完整底栏，T-06）
}

struct LongSessionTrace: Codable, Sendable {
    var summary: LongSessionTraceSummary
    var frames: [LongSessionTraceEntry]
}

enum LongSessionSidecar {
    /// 创建目录并原子写入 `dir/<id>.json`，返回写入路径；失败返回 nil。
    static func writeSidecar(dir: String, id: String, trace: [LongSessionTraceEntry],
                             summary: LongSessionTraceSummary) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let safeId = id.replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            let safeName = safeId.isEmpty ? "long-session" : safeId
            let path = (dir as NSString).appendingPathComponent(safeName + ".json")
            let doc = LongSessionTrace(summary: summary, frames: trace)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            var data = try enc.encode(doc)
            data.append(0x0A)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            return path
        } catch {
            return nil
        }
    }
}
