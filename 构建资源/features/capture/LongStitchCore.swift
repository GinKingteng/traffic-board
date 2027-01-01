// LongStitchCore.swift
// 长截图「可信提交」内核：生产（CaptureModule 竖向路径）与离线真值回归（T26 CLI）共用同一份实现。
// 纯函数 / 纯数据结构：不依赖 NSApplication、屏幕、单例、时钟，便于离屏重放与单元回归。
// 设计依据：58 号方案评审稿 + 59/60 号评审意见（M1/M2/M4/M6/M9/M10/M11/M14）。
// A1 扩展：固定带（顶部吸顶 / 底部固定 / 左右固定侧列）检测与排除；trimmed 鲁棒度量（对固定行/流式变化行不敏感）。
// A2 扩展：画布内回看重锚定（reanchor）；A3 扩展：稳定帧门 LongStabilityGate。
// 坐标系：全部设备像素（抓帧原图尺寸）；行 0 = 帧顶；delta 向下/向右为正。

import Foundation
import CoreGraphics

enum LongStitchConst {
    static let minOverlapBase = 24            // 最少重叠（设备像素）
    static let minOverlapRatio = 0.05         // 最少重叠占帧长比例
    // 追加合批（2026-12-31）：小位移帧（新增有效内容 < 48 设备像素）不提交画布，只推进位置跟踪（kind=tracking）；
    // 累计达到 48 设备像素才做校验+合成+整幅重绘，避免 20fps 小步滚动每帧重绘整张画布（O(n²)）。
    // 完成时最后一段未提交的尾帧由 terminalAppend 补拼。
    static let minCommitGrowth = 48           // 追加合批阈值（设备像素，按新增有效内容计）
    static let maxDeltaRatio = 0.92           // 单次位移最多 75% 帧长
    static let refineRadius = 3               // 候选精修半径（设备像素）
    static let bandTarget = 6                 // 重叠区分带数
    static let edgeMarginRatio = 0.04         // 左右各 4% 列不参与（滚动条/边框）
    static let inkRowContrast = 24            // 行内对比度 > 24 视为有墨迹的行
    static let inkMinRows = 8                 // 重叠区墨迹行门槛上限（小重叠时按 min(8, max(4, 重叠行/6)) 自适应）
    static func inkNeed(overlapRows: Int) -> Int { return min(inkMinRows, max(4, overlapRows / 6)) }
    static let rowGoodDiff = 12.0             // 行平均绝对差 ≤ 12（0-255）算一致行（lead 指定）
    static let bandGoodDiff = 8.0             // 带内墨迹行平均绝对差 ≤ 8 算一致带
    static let bandMinInkRows = 3             // 带内墨迹行 < 3 则弃权（空白/固定带）
    static let bandInlierRatio = 0.50         // 一致带占投票带比例 ≥ 0.5（lead 指定）
    // A1 鲁棒度量（lead 00:23/00:24 真实日志根因：固定输入框/吸顶/流式变化行把全量平均残差抬高）：
    // 不再要求"所有墨迹行平均残差 ≤ 8 且一致行 ≥ 0.85"，改为"丢弃最差 1/3 行后的 trimmed 残差 ≤ 10 + 一致行 ≥ 0.5"；
    // 对错位/不同内容依然严格（多数行不一致 → trimmed 残差大、一致行比例低）。
    static let inkGoodRatio = 0.45            // 一致墨迹行（行误差 ≤ rowGoodDiff）占比 ≥ 0.45（lead 指定，原 0.85）
    static let residualLimit = 8.0            // 全量平均残差参考上限（保留常量兼容旧日志口径；接受判定改用 trimmedResidual）
    static let trimmedResidualLimit = 7.0     // 丢最差 1/3 行后平均残差上限（lead 指定）
    static let trimmedMinKeep = 4             // trimmed 至少保留行数
    static let trimmedDropRatio = 1.0 / 3.0   // 丢弃最差行比例（保留最好 2/3）
    static let uniqueGap = 2.5                // 次优候选残差必须比最优大 2.5 以上（否则多解拒收）
    static let ambiguityOffset = 2            // 次优离最优 ≥2px 才算独立候选
    // A 扩展（2026-01-01，评审 43 号）：多解 ambigu 的时间连续性先验消歧。
    // 预测 = 上一帧位移 preferDelta；预测邻域半径 = max(predictWindowMin, 帧高 × predictWindowRatio)。
    // 只在「通过质量门且与最优几乎同样好（trimmed 残差差 ≤0.75）」的候选里选离预测最近且唯一者，否则仍判 ambiguous。
    static let predictWindowMin = 24
    static let predictWindowRatio = 0.25
    static let seamShiftRows = 16             // 接缝最多向画布上方回退 16 设备像素（历史值；C 修订后空白带搜索恢复不限距离，此常量暂未使用，保留兼容）
    static let seamBlankContrast = 14         // 空白行判定（行对比度 < 14）
    static let identicalMeanDiff = 1.0        // 整帧均差 < 1.0 视为静止（有固定带时只统计有效内容区）
    // A1 固定带检测
    static let fixedRowDiff = 4.0             // 同位置行平均绝对差 ≤ 4 视为“同位置相同”
    static let fixedBandMin = 10              // 固定带最小长度（行）
    static let topBandMaxRatio = 0.45         // 顶部固定带最长 45% 帧高
    static let bottomBandMaxRatio = 0.45      // 底部固定带最长 45% 帧高
    static let bandSumMaxRatio = 0.70         // top+bottom ≤ 70% 帧高
    static let sideBandMin = 3                // 固定侧列最小宽度（列）
    static let sideBandMaxRatio = 0.35        // 单侧固定列带最长 35% 帧宽
    static let sideSumMaxRatio = 0.50         // 左右合计 ≤ 50% 帧宽
    static let fixedColMeanDiff = 1.0         // 同位置列平均绝对差 ≤ 1（固定侧栏像素级相同）
    static let fixedColMaxDiff = 2.0          // 单像素差 > 2 视为该行该列发生变化
    static let fixedColDiffRowRatio = 0.01    // 变化行占比 ≤ 1%（避免把文本内容列误判为固定侧栏）
    static let bandInkRatio = 0.10            // 固定带内墨迹行至少占 10%（防"空白行+偶然一致的边缘行"误判）
    static let bandInkMinRows = 2             // 固定带内至少 2 行墨迹
    static let sideInkRatio = 0.125           // 固定侧列内有墨迹的列至少占 12.5%
    static let sideInkMinCols = 2             // 固定侧列至少 2 列有墨迹
}

struct LongGrayFrame: Sendable {
    let width: Int
    let height: Int
    let px: [UInt8]   // 灰度，行 0 = 帧顶

    var byteCount: Int { px.count }
}

enum LongPixels {
    /// 把 CGImage 画成设备分辨率灰度（不缩放；行 0 = 帧顶）。
    static func gray(_ image: CGImage) -> LongGrayFrame? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w * h <= 80_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data else { return nil }
        return LongGrayFrame(width: w, height: h,
                             px: Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: w * h)))
    }

    static func rowMeans(_ g: LongGrayFrame, margin: Int) -> [Double] {
        var out = [Double](repeating: 0, count: g.height)
        let lo = max(0, min(margin, g.width / 2 - 1))
        let hi = max(lo + 1, g.width - lo)
        let n = Double(hi - lo)
        for y in 0..<g.height {
            var s = 0
            let base = y * g.width
            for x in lo..<hi { s += Int(g.px[base + x]) }
            out[y] = Double(s) / n
        }
        return out
    }

    /// 指定列范围 [x0, x1) 的行对比度（A1：排除固定侧列后再判墨迹行/空白接缝）。
    /// 每行在列范围 [x0,x1) 内的最小灰度（用于识别「整行均匀灰线」：行内对比度 0 但不是空白）。
    static func rowMinsRange(_ g: LongGrayFrame, x0: Int, x1: Int) -> [Int] {
        var out = [Int](repeating: 255, count: g.height)
        let lo = max(0, min(x0, g.width - 1))
        let hi = max(lo + 1, min(x1, g.width))
        for y in 0..<g.height {
            var mn = 255
            let base = y * g.width
            for x in lo..<hi { let v = Int(g.px[base + x]); if v < mn { mn = v } }
            out[y] = mn
        }
        return out
    }

    static func rowContrastsRange(_ g: LongGrayFrame, x0: Int, x1: Int) -> [Int] {
        var out = [Int](repeating: 0, count: g.height)
        let lo = max(0, min(x0, g.width - 1))
        let hi = max(lo + 1, min(x1, g.width))
        for y in 0..<g.height {
            var mn = 255, mx = 0
            let base = y * g.width
            for x in lo..<hi {
                let v = Int(g.px[base + x])
                if v < mn { mn = v }
                if v > mx { mx = v }
            }
            out[y] = mx - mn
        }
        return out
    }

    static func rowContrasts(_ g: LongGrayFrame, margin: Int) -> [Int] {
        var out = [Int](repeating: 0, count: g.height)
        let lo = max(0, min(margin, g.width / 2 - 1))
        let hi = max(lo + 1, g.width - lo)
        for y in 0..<g.height {
            var mn = 255, mx = 0
            let base = y * g.width
            for x in lo..<hi {
                let v = Int(g.px[base + x])
                if v < mn { mn = v }
                if v > mx { mx = v }
            }
            out[y] = mx - mn
        }
        return out
    }
}

/// A1 固定带：顶部吸顶 / 底部固定 / 左右固定侧列（滚动条列、侧栏）。
struct LongFixedBands: Sendable, Equatable {
    var top = 0
    var bottom = 0
    var left = 0
    var right = 0

    var isEmpty: Bool { top == 0 && bottom == 0 && left == 0 && right == 0 }
}

struct LongOverlapMetric {
    var inkRows = 0
    var residual = 999.0          // 全量墨迹行平均绝对差（参考/日志）
    var trimmedResidual = 999.0   // 丢弃最差 1/3 行后的平均绝对差（A1 接受判定用）
    var goodRatio = 0.0
    var inlierBands = 0
    var votingBands = 0
    var overlapRows = 0

    var ok: Bool {
        guard inkRows >= LongStitchConst.inkNeed(overlapRows: overlapRows), votingBands >= 1 else { return false }
        return trimmedResidual <= LongStitchConst.trimmedResidualLimit
            && goodRatio >= LongStitchConst.inkGoodRatio
            && Double(inlierBands) >= Double(votingBands) * LongStitchConst.bandInlierRatio
    }
}

struct LongReanchorResult {
    var ok = false
    var docY = 0
    var residual = 999.0
    var trimmedResidual = 999.0
    var confidence = 0.0
    var reason = ""
    var candidateCount = 0
}

enum LongStitchCore {

    /// A1 鲁棒度量（lead 指定 / ScrollSnap 原版口径）：按误差排序，只取最好的 2/3 行（至少 4 行）求平均。
    static func trimmedMean(_ diffs: [Double]) -> Double {
        guard !diffs.isEmpty else { return 999 }
        let sorted = diffs.sorted()
        let keep = min(sorted.count, max(LongStitchConst.trimmedMinKeep, Int(Double(sorted.count) * 2.0 / 3.0)))
        var s = 0.0
        for i in 0..<keep { s += sorted[i] }
        return s / Double(keep)
    }

    /// A1：固定带检测。对 prev/cur 做同位置逐行/逐列比较：
    /// - 顶部：从行 0 起连续“同位置相同”行；底部：从 H-1 向上连续“同位置相同”行；
    ///   必须含墨迹行（行对比度 ≥ 24），长度 ≥ fixedBandMin 且 ≤ 45%H，top+bottom ≤ 70%H；空白/纯底色不算。
    /// - 左侧/右侧：从列 0 / W-1 起连续“同位置相同”列（整列平均差 ≤ 3 且变化行占比 ≤ 5%）；
    ///   必须含墨迹（列对比度 ≥ 24），宽度 ≥ 3 且 ≤ 35%W，左右合计 ≤ 50%W；空白边距不算。
    static func detectFixedBands(prev: LongGrayFrame, cur: LongGrayFrame) -> LongFixedBands {
        var b = LongFixedBands()
        let W = prev.width, H = prev.height
        guard W == cur.width, H == cur.height, W >= 8, H >= 32 else { return b }
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        // ---------- 列（左 / 右固定侧栏 / 滚动条列）先检测：行检测要用到内容列范围 ----------
        var colSame = [Bool](repeating: false, count: W)
        var colInk = [Bool](repeating: false, count: W)
        for x in 0..<W {
            var sum = 0, diffRows = 0, mn = 255, mx = 0
            for y in 0..<H {
                let idx = y * W + x
                let a = Int(prev.px[idx]), c = Int(cur.px[idx])
                let d = abs(a - c)
                sum += d
                if Double(d) > LongStitchConst.fixedColMaxDiff { diffRows += 1 }
                if c < mn { mn = c }
                if c > mx { mx = c }
            }
            colInk[x] = (mx - mn) >= LongStitchConst.inkRowContrast
            let mean = Double(sum) / Double(max(1, H))
            let ratio = Double(diffRows) / Double(max(1, H))
            colSame[x] = mean <= LongStitchConst.fixedColMeanDiff && ratio <= LongStitchConst.fixedColDiffRowRatio
        }
        var leftLen = 0, leftInk = 0
        while leftLen < W {
            let x = leftLen
            if colSame[x] { if colInk[x] { leftInk += 1 }; leftLen += 1 } else { break }
        }
        var rightLen = 0, rightInk = 0
        while rightLen < W {
            let x = W - 1 - rightLen
            if colSame[x] { if colInk[x] { rightInk += 1 }; rightLen += 1 } else { break }
        }
        func validSide(_ len: Int, _ ink: Int) -> Int {
            guard len >= LongStitchConst.sideBandMin else { return 0 }
            guard ink >= LongStitchConst.sideInkMinCols,
                  Double(ink) >= Double(len) * LongStitchConst.sideInkRatio else { return 0 }
            guard Double(len) <= Double(W) * LongStitchConst.sideBandMaxRatio else { return 0 }
            return len
        }
        var left = validSide(leftLen, leftInk)
        var right = validSide(rightLen, rightInk)
        // 误判排除（T27 LINE 092–093 残影根因）：每行以相同文字开头（如 "LINE 0xx"）的列，在帧间位移恰为
        // 行距整数倍时同位置像素看似不变，会被误判为固定侧栏；随后按 y%H 周期延展会把这些滚动文字写错位。
        // 真固定侧栏（条码/按钮/图标）没有「长空白段 + 行距周期重复」的文本行结构；此类文本行周期列不认作固定侧列。
        func looksLikeTextRows(_ x0: Int, _ bw: Int) -> Bool {
            guard bw >= 8, x0 >= 0, x0 + bw <= W else { return false }
            let hiX = x0 + bw
            var ink = [Bool](repeating: false, count: H)
            for y in 0..<H {
                let base = y * W
                var mn = 255, mx = 0
                for x in x0..<hiX {
                    let v = Int(cur.px[base + x])
                    if v < mn { mn = v }
                    if v > mx { mx = v }
                }
                ink[y] = (mx - mn) >= LongStitchConst.inkRowContrast
            }
            var longestBlank = 0, run = 0, totalBlank = 0
            for y in 0..<H {
                if ink[y] { run = 0 } else {
                    run += 1; totalBlank += 1
                    if run > longestBlank { longestBlank = run }
                }
            }
            guard longestBlank >= 8, Double(totalBlank) >= Double(H) * 0.25 else { return false }
            for lag in 24...64 where H - lag >= 24 {
                var same = 0, tot = 0
                for y in 0..<(H - lag) {
                    if ink[y] == ink[y + lag] { same += 1 }
                    tot += 1
                }
                if tot > 0 && Double(same) / Double(tot) >= 0.85 { return true }
            }
            return false
        }
        if left > 0 && looksLikeTextRows(0, left) { left = 0 }
        if right > 0 && looksLikeTextRows(W - right, right) { right = 0 }
        if left + right > Int(Double(W) * LongStitchConst.sideSumMaxRatio) { left = 0; right = 0 }
        if left + right > W / 2 { left = 0; right = 0 }
        b.left = left
        b.right = right
        // ---------- 行（顶 / 底），只在内容列范围内比较（避开固定侧列） ----------
        let lo = max(margin, left), hi = min(W - margin, W - right)
        guard hi - lo >= 8 else { return b }
        func rowSameDiff(_ y: Int) -> Double {
            let base = y * W
            var s = 0
            for x in lo..<hi { s += abs(Int(prev.px[base + x]) - Int(cur.px[base + x])) }
            return Double(s) / Double(max(1, hi - lo))
        }
        let pc = LongPixels.rowContrastsRange(prev, x0: lo, x1: hi)
        let cc = LongPixels.rowContrastsRange(cur, x0: lo, x1: hi)
        var topLen = 0, topInk = 0
        while topLen < H {
            let y = topLen
            if rowSameDiff(y) <= LongStitchConst.fixedRowDiff {
                if max(pc[y], cc[y]) >= LongStitchConst.inkRowContrast { topInk += 1 }
                topLen += 1
            } else { break }
        }
        var botLen = 0, botInk = 0
        while botLen < H {
            let y = H - 1 - botLen
            if rowSameDiff(y) <= LongStitchConst.fixedRowDiff {
                if max(pc[y], cc[y]) >= LongStitchConst.inkRowContrast { botInk += 1 }
                botLen += 1
            } else { break }
        }
        func validBand(_ len: Int, _ ink: Int, _ maxRatio: Double) -> Int {
            guard len >= LongStitchConst.fixedBandMin else { return 0 }
            guard ink >= LongStitchConst.bandInkMinRows,
                  Double(ink) >= Double(len) * LongStitchConst.bandInkRatio else { return 0 }
            guard Double(len) <= Double(H) * maxRatio else { return 0 }
            return len
        }
        var top = validBand(topLen, topInk, LongStitchConst.topBandMaxRatio)
        var bottom = validBand(botLen, botInk, LongStitchConst.bottomBandMaxRatio)
        if top + bottom > Int(Double(H) * LongStitchConst.bandSumMaxRatio) { top = 0; bottom = 0 }
        if top + bottom > H { top = 0; bottom = 0 }
        b.top = top
        b.bottom = bottom
        return b
    }

    /// A1：用已求得的 delta 复核候选固定带——固定带行/列应与"内容对齐位置"明显不同（或本行/列无墨迹），
    /// 排除"空白行 + 偶然一致的边缘行"以及内容里恰好重复的前缀列被误判为固定栏。
    static func refineFixedBands(prev: LongGrayFrame, cur: LongGrayFrame, delta: Int,
                                 candidate: LongFixedBands) -> LongFixedBands {
        var b = candidate
        let W = prev.width, H = prev.height
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let lo = margin, hi = max(lo + 1, W - margin)
        let pc = LongPixels.rowContrasts(prev, margin: margin)
        let cc = LongPixels.rowContrasts(cur, margin: margin)
        func rowAlignedDiff(_ y: Int) -> Double? {
            let py = y + delta
            guard py >= 0, py < H else { return nil }
            let cBase = y * W, pBase = py * W
            var s = 0
            for x in lo..<hi { s += abs(Int(cur.px[cBase + x]) - Int(prev.px[pBase + x])) }
            return Double(s) / Double(max(1, hi - lo))
        }
        if b.top > 0 {
            // 整带校验（不做逐行切割：单行抗锯齿/淡墨可能偶然与内容行相近，会被误割断真实顶栏）。
            // 固定顶栏整带与"内容对齐位置"的平均差应明显大于同位置平均差。
            var sameSum = 0.0, alSum = 0.0, alN = 0
            for y in 0..<b.top {
                var s = 0
                for x in lo..<hi { s += abs(Int(cur.px[y * W + x]) - Int(prev.px[y * W + x])) }
                sameSum += Double(s) / Double(hi - lo)
                let py = y + delta
                if py >= 0 && py < H {
                    var sa = 0
                    for x in lo..<hi { sa += abs(Int(cur.px[y * W + x]) - Int(prev.px[py * W + x])) }
                    alSum += Double(sa) / Double(hi - lo)
                    alN += 1
                }
            }
            if alN > 0 {
                let sameMean = sameSum / Double(b.top)
                let alMean = alSum / Double(alN)
                if !(alMean >= 2.5 && alMean >= sameMean + 2.0) { b.top = 0 }
            }
        }
        // 底带不做"内容对齐位置"校验：底带行 y + delta 往往已超出帧底（无法比较）；
        // 误判由同位置一致 + 墨迹密度下限 + 长度上限挡住。
        if b.left > 0 || b.right > 0 {
            func colInk(_ x: Int) -> Bool {
                var mn = 255, mx = 0
                // 只统计内容区行（排除顶/底固定带：header/footer 的横线会让每一列看起来都有墨迹）
                var y = b.top
                let yEnd = H - b.bottom
                while y < yEnd {
                    let v = Int(cur.px[y * W + x])
                    if v < mn { mn = v }
                    if v > mx { mx = v }
                    y += 1
                }
                return mx - mn >= LongStitchConst.inkRowContrast
            }
            func colAlignedMean(_ x: Int) -> Double {
                var s = 0, n = 0
                var y = b.top
                let yEnd = H - b.bottom
                while y < yEnd {
                    let py = y + delta
                    if py >= 0 && py < H { s += abs(Int(cur.px[y * W + x]) - Int(prev.px[py * W + x])); n += 1 }
                    y += 1
                }
                return n > 0 ? Double(s) / Double(n) : 0
            }
            func colFixed(_ x: Int) -> Bool {
                if !colInk(x) { return true }                 // 空白/纯色列保留在带里无害
                return colAlignedMean(x) >= 2.0               // 随内容移动的列不算固定侧栏
            }
            func valid(_ keep: Int, _ cols: [Int]) -> Int {
                var inkCols = 0
                for x in cols where colInk(x) { inkCols += 1 }
                guard keep >= LongStitchConst.sideBandMin,
                      inkCols >= LongStitchConst.sideInkMinCols,
                      Double(inkCols) >= Double(keep) * LongStitchConst.sideInkRatio else { return 0 }
                return keep
            }
            if b.left > 0 {
                var keep = 0
                while keep < b.left && colFixed(keep) { keep += 1 }
                b.left = valid(keep, Array(0..<keep))
            }
            if b.right > 0 {
                var keep = 0
                while keep < b.right && colFixed(W - 1 - keep) { keep += 1 }
                b.right = valid(keep, Array((W - keep)..<W))
            }
            if Double(b.left + b.right) > Double(W) * LongStitchConst.sideSumMaxRatio { b.left = 0; b.right = 0 }
        }
        return b
    }

    /// 当前帧相对参考帧（prev）的竖向位移估计 + 设备像素精修 + 多带/多行一致性判定。
    /// delta > 0 表示内容向上移动（向下滚动）；映射：cur[y] ↔ prev[y + delta]。
    static func alignVertical(prev: CGImage, cur: CGImage, useVisionProposal: Bool = true,
                              preferDelta: Int? = nil) -> LongAlignResult {
        guard let pa = LongPixels.gray(prev), let ca = LongPixels.gray(cur) else {
            var out = LongAlignResult(); out.reason = "gray_failed"; return out
        }
        return alignGray(prev: pa, cur: ca, prevImage: prev, curImage: cur,
                         useVisionProposal: useVisionProposal, preferDelta: preferDelta)
    }

    /// 设备像素位移估计：全范围行签名候选搜索 + 像素级多带/多行判定 + 多解拒收。
    /// Vision 平移仅作为额外候选提案（不是必需；真实 441px 小选区实测 Vision 常返回 nil）。
    /// preferDelta（A 扩展）：上一帧位移；仅在多解（ambiguous）且候选「同样好」时用于在预测邻域内消歧，
    /// 不影响唯一解、不改变任何质量门阈值；nil = 关闭（旧行为完全一致）。
    static func alignGray(prev ga: LongGrayFrame, cur gb: LongGrayFrame,
                          prevImage: CGImage? = nil, curImage: CGImage? = nil,
                          useVisionProposal: Bool = true, preferDelta: Int? = nil) -> LongAlignResult {
        var out = LongAlignResult()
        guard ga.width == gb.width, ga.height == gb.height, ga.width >= 8, ga.height >= 32 else {
            out.reason = "size_mismatch"; return out
        }
        let H = ga.height, W = ga.width
        // A1：固定带检测（上下行带 + 左右列带）。无固定带时与旧行为完全一致（bands 全 0）。
        let bands = detectFixedBands(prev: ga, cur: gb)
        out.topBand = bands.top
        out.bottomBand = bands.bottom
        out.leftBand = bands.left
        out.rightBand = bands.right
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let sigLo = max(margin, bands.left), sigHi = min(W - margin, W - bands.right)
        guard sigHi - sigLo >= 8 else { out.reason = "content_too_narrow"; return out }
        // 整帧均差（稀疏采样）：几乎相同的帧直接 identical。
        // 有固定带时只统计有效内容区（固定栏占比大时避免把“只改了少量内容”误判为静止）。
        var meanDiff = 0.0
        if bands.isEmpty {
            var sum = 0.0, n = 0, i = 0
            let total = ga.px.count
            while i < total { sum += abs(Double(ga.px[i]) - Double(gb.px[i])); i += 5; n += 1 }
            meanDiff = sum / Double(max(1, n))
        } else {
            var sum = 0.0, n = 0
            var y = bands.top
            let yEnd = H - bands.bottom
            while y < yEnd {
                let base = y * W
                var x = sigLo
                while x < sigHi {
                    sum += abs(Double(ga.px[base + x]) - Double(gb.px[base + x]))
                    n += 1
                    x += 5
                }
                y += 1
            }
            meanDiff = sum / Double(max(1, n))
        }
        out.meanDiff = meanDiff
        if meanDiff < LongStitchConst.identicalMeanDiff {
            out.identical = true; out.ok = true; out.confidence = 1; out.residual = 0; out.trimmedResidual = 0
            return out
        }
        // 行签名：每行 64 段分块列均值（区分行内结构；只用于候选预筛，最终由像素级度量决定）。
        // 列范围排除固定侧列（滚动条/侧栏）。
        func rowBins(_ g: LongGrayFrame) -> [UInt8] {
            let K = 64
            var o = [UInt8](repeating: 0, count: g.height * K)
            let span = sigHi - sigLo
            for y in 0..<g.height {
                let base = y * W
                for k in 0..<K {
                    let a = sigLo + span * k / K
                    let b = max(a + 1, sigLo + span * (k + 1) / K)
                    var s = 0, c = 0
                    for x in a..<min(b, sigHi) { s += Int(g.px[base + x]); c += 1 }
                    o[y * K + k] = UInt8(s / max(1, c))
                }
            }
            return o
        }
        let pB = rowBins(ga), cB = rowBins(gb)
        let pc = LongPixels.rowContrastsRange(ga, x0: sigLo, x1: sigHi)
        let cc = LongPixels.rowContrastsRange(gb, x0: sigLo, x1: sigHi)
        let maxDelta = Int(Double(H) * LongStitchConst.maxDeltaRatio)
        let minOv = max(LongStitchConst.minOverlapBase, Int(Double(H) * LongStitchConst.minOverlapRatio))
        // 全范围行签名残差（[-maxDelta, maxDelta]）：行采样 ≤48 行/偏移，缓存复用；跳过固定带行。
        // 采样只用于候选预筛（最终接受仍由像素级 overlapMetric 全行判定）；256→48 是为 20fps 消费降预筛成本。
        var sigCache = [Double](repeating: .nan, count: 2 * maxDelta + 1)
        func sigResidual(_ o: Int) -> Double? {
            guard abs(o) <= maxDelta else { return nil }
            let idx = o + maxDelta
            if !sigCache[idx].isNaN { return sigCache[idx].isFinite ? sigCache[idx] : nil }
            let ov2 = H - abs(o)
            guard ov2 >= minOv else { sigCache[idx] = .infinity; return nil }
            let cs = o >= 0 ? 0 : -o
            let ps = o >= 0 ? o : 0
            let step = max(1, ov2 / 48)
            var s = 0.0, cnt = 0
            var k = 0
            while k < ov2 {
                let cy = cs + k, py = ps + k
                // 跳过 cur/prev 的顶部固定带与底部固定带行
                if cy >= bands.top && cy < H - bands.bottom && py >= bands.top && py < H - bands.bottom {
                    if max(cc[cy], pc[py]) >= LongStitchConst.inkRowContrast {
                        var d = 0
                        for b in 0..<64 { d += abs(Int(cB[cy * 64 + b]) - Int(pB[py * 64 + b])) }
                        s += Double(d) / 64.0; cnt += 1
                    }
                }
                k += step
            }
            guard cnt >= LongStitchConst.inkNeed(overlapRows: ov2) else { sigCache[idx] = .infinity; return nil }
            let r = s / Double(cnt)
            sigCache[idx] = r
            return r
        }
        // 候选 1：全范围签名残差最小的一批 offset（不依赖 Vision）
        var sc: [(Int, Double)] = []
        var o = -maxDelta
        while o <= maxDelta {
            defer { o += 1 }
            guard o != 0, let r = sigResidual(o) else { continue }
            sc.append((o, r))
        }
        sc.sort { $0.1 == $1.1 ? abs($0.0) < abs($1.0) : $0.1 < $1.1 }
        var candOffsets = Set<Int>()
        let minSig = sc.first?.1 ?? .infinity
        for c in sc.prefix(8) where c.1 <= minSig + 6.0 { candOffsets.insert(c.0) }
        // 候选 2：Vision 提案 ±refineRadius（用原始抓帧；灰度重打包会失真；nil 不影响上面的全范围候选）
        if useVisionProposal {
            let curOrig = curImage ?? gb.cgImageLazy()
            let prevOrig = prevImage ?? ga.cgImageLazy()
            if let est = VisionOffsetEstimator().estimate(from: curOrig, to: prevOrig) {
                let d0 = Int(est.translation.y.rounded())
                if d0 != 0 {
                    var dd = d0 - LongStitchConst.refineRadius
                    while dd <= d0 + LongStitchConst.refineRadius { candOffsets.insert(dd); dd += 1 }
                }
            }
        }
        // 候选 3：sc 前若干个的 ±3 精修
        for c in sc.prefix(2) {
            var dd = c.0 - LongStitchConst.refineRadius
            while dd <= c.0 + LongStitchConst.refineRadius { candOffsets.insert(dd); dd += 1 }
        }
        // 像素级多带/多行判定：候选过同一接受度量（排除固定带行/列；trimmed 鲁棒残差）
        var results: [(delta: Int, m: LongOverlapMetric)] = []
        var all: [(delta: Int, m: LongOverlapMetric)] = []
        for d in candOffsets.sorted() {
            guard d != 0, abs(d) <= maxDelta, H - abs(d) >= minOv else { continue }
            let mm = overlapMetric(prev: ga, cur: gb, delta: d, bands: bands)
            all.append((d, mm))
            if mm.ok { results.append((d, mm)) }
        }
        guard !results.isEmpty else {
            let diag = all.min { $0.m.trimmedResidual < $1.m.trimmedResidual }
            out.residual = diag?.m.residual ?? 999
            out.trimmedResidual = diag?.m.trimmedResidual ?? 999
            out.inkRows = diag?.m.inkRows ?? 0
            if all.isEmpty {
                out.reason = (bands.top + bands.bottom > 0) ? "fixed_band_rows_insufficient" : "no_candidate"
            } else {
                out.reason = "low_confidence"
            }
            return out
        }
        results.sort { $0.m.trimmedResidual == $1.m.trimmedResidual ? abs($0.delta) < abs($1.delta) : $0.m.trimmedResidual < $1.m.trimmedResidual }
        let best = results[0]
        // A1：用最终 delta 复核固定带（去掉内容里恰好重复的"假固定"行/列）
        let refined = refineFixedBands(prev: ga, cur: gb, delta: best.delta, candidate: bands)
        let bestM0 = overlapMetric(prev: ga, cur: gb, delta: best.delta, bands: refined)
        let useBands = bestM0.ok ? refined : bands
        let useM = bestM0.ok ? bestM0 : best.m
        out.topBand = useBands.top
        out.bottomBand = useBands.bottom
        out.leftBand = useBands.left
        out.rightBand = useBands.right
        out.delta = best.delta
        out.residual = useM.residual
        out.trimmedResidual = useM.trimmedResidual
        out.inkRows = useM.inkRows
        out.goodInkRatio = useM.goodRatio
        out.inlierBands = useM.inlierBands
        out.votingBands = useM.votingBands
        let bandRatio = useM.votingBands > 0 ? Double(useM.inlierBands) / Double(useM.votingBands) : 0
        out.confidence = 0.5 * useM.goodRatio + 0.5 * bandRatio
        // 多解复核（M3）：周期/重复行在 ±周期处有同样好的候选 → 拒收；只有"与最优几乎同样好（trimmed 残差差 ≤0.75）"才算多解
        // F3（M2 顺序回修）：多解复核必须先于「近静止 → identical」早退。否则高度重复页面上的大位移
        // 若恰好 ≡ ±1/±2（mod 周期）会被判 identical（不追加、不记拒绝、不置 pendingGap），
        // 停手点完成时缺一大段却没有任何不完整标记（反例：全同文本行文档 0→341 真位移 341px，旧路径返回 ok=true identical=true）。
        // A 扩展（2026-01-01，评审 43 号）：先把所有「通过质量门且与最优几乎同样好」的候选收齐（即触发 ambiguous
        // 的同一集合），再用上一帧位移 preferDelta 做时间连续性消歧；候选池不放松任何质量门（m.ok 的三个阈值原样）。
        let sigBest = sigResidual(best.delta) ?? 0
        var aliasSet: [(delta: Int, m: LongOverlapMetric)] = [(best.delta, useM)]
        var o2 = -maxDelta
        while o2 <= maxDelta {
            defer { o2 += 1 }
            guard o2 != 0, abs(o2 - best.delta) >= LongStitchConst.ambiguityOffset else { continue }
            if let r = sigResidual(o2), r <= sigBest + 2.5 {
                let alt = overlapMetric(prev: ga, cur: gb, delta: o2, bands: useBands)
                if alt.ok && alt.trimmedResidual <= useM.trimmedResidual + 0.75 {
                    aliasSet.append((o2, alt))
                }
            }
        }
        var chosenDelta = best.delta
        if aliasSet.count > 1 {
            // 有先验：在预测邻域 ±max(24, 0.25×帧高) 内选离预测最近且唯一的候选（最近并列 → 不猜）。
            // 无先验 / 窗口内无候选 / 最近并列 → 保持旧行为：ambiguous 拒收（computeStep 冻结 prev/pos，不写画布）。
            var picked: (delta: Int, m: LongOverlapMetric)? = nil
            if let pred = preferDelta {
                let win = max(LongStitchConst.predictWindowMin, Int(Double(H) * LongStitchConst.predictWindowRatio))
                var bestDist = Int.max
                var tie = false
                for a in aliasSet where abs(a.delta - pred) <= win {
                    let dist = abs(a.delta - pred)
                    if dist < bestDist { bestDist = dist; picked = a; tie = false }
                    else if dist == bestDist { tie = true }
                }
                if tie { picked = nil }
            }
            guard let p = picked else {
                out.reason = "ambiguous"; out.ok = false
                return out
            }
            chosenDelta = p.delta
        }
        // 预测选中候选不是残差最优时，按选中 delta 重算固定带/度量并写回（置信度/残差/日志都与选中 delta 对应）。
        var finalM = useM
        if chosenDelta != best.delta {
            let r2 = refineFixedBands(prev: ga, cur: gb, delta: chosenDelta, candidate: bands)
            let m2 = overlapMetric(prev: ga, cur: gb, delta: chosenDelta, bands: r2)
            if m2.ok {
                out.topBand = r2.top; out.bottomBand = r2.bottom; out.leftBand = r2.left; out.rightBand = r2.right
                finalM = m2
            } else {
                let m3 = overlapMetric(prev: ga, cur: gb, delta: chosenDelta, bands: bands)
                out.topBand = bands.top; out.bottomBand = bands.bottom; out.leftBand = bands.left; out.rightBand = bands.right
                finalM = m3.ok ? m3 : (aliasSet.first(where: { $0.delta == chosenDelta })?.m ?? useM)
            }
            out.delta = chosenDelta
            out.residual = finalM.residual
            out.trimmedResidual = finalM.trimmedResidual
            out.inkRows = finalM.inkRows
            out.goodInkRatio = finalM.goodRatio
            out.inlierBands = finalM.inlierBands
            out.votingBands = finalM.votingBands
            let br2 = finalM.votingBands > 0 ? Double(finalM.inlierBands) / Double(finalM.votingBands) : 0
            out.confidence = 0.5 * finalM.goodRatio + 0.5 * br2
        }
        // M2：近静止/微动帧（真实录屏 meanDiff 1.1–1.5，略高于 identical 的 1.0；画面只有小面积动态内容/压缩噪声）。
        // 最优候选只在 ±2 内且高度一致（goodRatio ≥ 0.7），并且已通过上面的多解复核（不存在 ≥2px 外同样好的替代候选）
        // → 才视为 identical（静止/微动）：不追加、不记拒绝。
        // 说明：选择此规则而非把 identical 阈值提到 ~2.5——阈值法会把真正的 1–2px 慢滚吞掉；
        // 本规则只在「最佳候选本身已通过接受判据、且不是周期别名」时生效，且 identical 不更新 lastFrame，
        // 真实位移会继续累积，下一帧相对旧参考帧超过 2px 后仍按真实总位移对齐。
        if abs(out.delta) <= 2 && finalM.goodRatio >= 0.7 {
            // 只有画面几乎没变（噪声/微动，meanDiff 小）才判 identical；若画面确实变了（meanDiff > 3.0），
            // 这 1–2px 是真实的小位移（平滑滚动开始/结束的帧），必须按 delta 累计，否则位置少算会污染后面画布复核。
            if meanDiff > 8.0 {
                out.ok = true          // delta 已设为选中候选（真实小位移），不判 identical
                return out
            }
            out.identical = true
            out.ok = true
            out.delta = 0
            out.confidence = 1
            out.residual = 0
            out.trimmedResidual = 0
            return out
        }
        out.ok = true
        return out
    }

    /// 行/带一致性度量（prev 与 cur 同尺寸；cur[y] ↔ prev[y + delta]）。
    /// A1：跳过 cur/prev 的固定带行、跳过左右固定侧列；接受判定使用 trimmedResidual + goodRatio ≥ 0.5。
    static func overlapMetric(prev: LongGrayFrame, cur: LongGrayFrame, delta: Int,
                              bands: LongFixedBands = LongFixedBands()) -> LongOverlapMetric {
        var m = LongOverlapMetric()
        let H = prev.height
        guard H == cur.height, prev.width == cur.width, H > 0, abs(delta) < H else { return m }
        let W = prev.width
        let ov = H - abs(delta)
        m.overlapRows = ov
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let x0 = max(margin, bands.left)
        let x1 = min(W - margin, W - bands.right)
        guard x1 - x0 >= 4 else { return m }
        let pc = LongPixels.rowContrastsRange(prev, x0: x0, x1: x1)
        let cc = LongPixels.rowContrastsRange(cur, x0: x0, x1: x1)
        let curStart = delta >= 0 ? 0 : -delta
        let prevStart = delta >= 0 ? delta : 0
        let bandsN = max(1, min(LongStitchConst.bandTarget, ov))
        var bandDiffs = [[Double]](repeating: [], count: bandsN)
        var inkRows = 0, goodRows = 0
        var diffSum = 0.0
        var diffs: [Double] = []
        diffs.reserveCapacity(ov)
        for i in 0..<ov {
            let cy = curStart + i
            let py = prevStart + i
            if cy < bands.top || cy >= H - bands.bottom { continue }
            if py < bands.top || py >= H - bands.bottom { continue }
            let ink = max(pc[py], cc[cy]) >= LongStitchConst.inkRowContrast
            guard ink else { continue }
            let cBase = cy * W, pBase = py * W
            var dSum = 0
            for x in x0..<x1 {
                dSum += abs(Int(cur.px[cBase + x]) - Int(prev.px[pBase + x]))
            }
            let d = Double(dSum) / Double(max(1, x1 - x0))
            inkRows += 1
            diffSum += d
            diffs.append(d)
            if d <= LongStitchConst.rowGoodDiff { goodRows += 1 }
            let b = min(bandsN - 1, i * bandsN / ov)
            bandDiffs[b].append(d)
        }
        m.inkRows = inkRows
        m.residual = inkRows > 0 ? diffSum / Double(inkRows) : 999
        m.trimmedResidual = trimmedMean(diffs)
        m.goodRatio = inkRows > 0 ? Double(goodRows) / Double(inkRows) : 0
        var voting = 0, inliers = 0
        for b in 0..<bandsN {
            guard bandDiffs[b].count >= LongStitchConst.bandMinInkRows else { continue }
            voting += 1
            // 带级同样"去掉最差 1/3 行"后 ≤ bandGoodDiff
            if trimmedMean(bandDiffs[b]) <= LongStitchConst.bandGoodDiff { inliers += 1 }
        }
        m.votingBands = voting
        m.inlierBands = inliers
        return m
    }

    /// 固定带安全余量（2026-12-31 T27 根因修复）：检测到的固定带高度会相对真实栏上下波动
    /// （T27 真实底栏 144px，逐帧检测在 140–148 之间）；append/seam 若贴着检测边界走，
    /// 检测偏小 4px 时就会把底栏顶部几行当内容追加，画布底部混入 footer 像素 → 后续画布复核永久 canvas_mismatch。
    /// 固定带存在时在检测值外再留 8 行余量（不超过帧高一半）；无固定带时余量为 0，行为与旧版完全一致。
    /// 画面清晰度（灰度 Laplacian 方差，抽样）：滚动中亚像素位置的字体整幅发虚，数值显著偏低。
    /// 只用于「首帧清晰度门」（2026-12-31 10:54 模糊首帧修复），不当质量评分。
    static func sharpness(_ g: LongGrayFrame) -> Double {
        let W = g.width, H = g.height
        guard W >= 8, H >= 8 else { return 0 }
        let stepX = max(1, W / 400), stepY = max(1, H / 240)
        var sum = 0.0, n = 0
        var y = 1
        while y < H - 1 {
            var x = 1
            while x < W - 1 {
                let i = y * W + x
                let c = Int(g.px[i])
                let lap = 4 * c - Int(g.px[i - 1]) - Int(g.px[i + 1]) - Int(g.px[i - W]) - Int(g.px[i + W])
                sum += Double(lap * lap)
                n += 1
                x += stepX
            }
            y += stepY
        }
        return n > 0 ? sum / Double(n) : 0
    }

    static func bandGuard(_ band: Int, frameHeight H: Int) -> Int {
        band > 0 ? min(H / 2, band + 8) : 0
    }

    /// 追加前复核当前帧与**已拼画布尾部**的重叠区（不是只与上一帧），并选空白行接缝。
    /// A1：帧行有效重叠区间 [iStart, iEnd)：
    ///   iStart = max(topBand, 0)（不把吸顶栏当应追加内容；77 号：delta<0 回滚续拼时不再排除顶部 -delta 段）；
    ///   iEnd   = min(H − bottomBand, H − bottomBand − delta, contentEnd − frameTopDocY)
    ///          （排除上一帧底栏；首帧画布仍含底栏时也不被污染）；
    ///   比较 canvas 行 frameTopDocY + cy（不是 T − ov + cy，因为 ov 可能因底栏被缩短）。
    /// M1：contentEnd 是画布有效内容尾（首帧画布 = H − bottomBand；已拼接画布 = totalLength）。
    /// 接缝 seamDocY = frameTopDocY + chosen 必须 ≤ contentEnd，确保首帧底栏像素不会被裁进成品。
    static func verifyAndSeam(canvas: LongGrayFrame, frame: LongGrayFrame, frameTopDocY: Int,
                              totalLength: Int, lastOffset: Int = 0,
                              bands: LongFixedBands = LongFixedBands(),
                              contentEnd: Int? = nil,
                              lastSeamDocY: Int = -1) -> LongSeamResult {
        var r = LongSeamResult()
        let T = totalLength
        let CE = min(totalLength, contentEnd ?? totalLength)
        let H = frame.height
        let W = frame.width
        // 固定带安全余量：顶/底栏检测值再各留 8 行，seam/overlap 边界不贴检测值（无固定带时为 0，行为不变）。
        let topGuard = bandGuard(bands.top, frameHeight: H)
        let bottomGuard = bandGuard(bands.bottom, frameHeight: H)
        guard canvas.width == W else { r.reason = "width_mismatch"; return r }
        guard T <= canvas.height, frameTopDocY >= 0 else { r.reason = "overlap_out_of_range"; return r }
        let delta = frameTopDocY - lastOffset
        // 77 号：iStart 不再加 topBand − delta 项 —— delta<0（gap 后回滚入画布续拼）时，
        // 重叠区是 cur 顶部与画布尾部的交集；把顶部 -delta 段整段排除会让回滚续拼永远 overlap_out_of_range。
        // delta ≥ 0（正常前进）时 max(topBand, topBand − delta) 本就等于 topBand，行为不变。
        let iStart = max(topGuard, 0)
        let iEnd = min(H - bottomGuard, H - bottomGuard - delta, CE - frameTopDocY)
        let ov = max(0, iEnd - iStart)
        r.overlapRows = ov
        let minOv = max(LongStitchConst.minOverlapBase, Int(Double(H) * LongStitchConst.minOverlapRatio))
        guard ov >= minOv else { r.reason = "overlap_out_of_range"; return r }
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let x0 = max(margin, bands.left)
        let x1 = min(W - margin, W - bands.right)
        guard x1 - x0 >= 4 else { r.reason = "content_too_narrow"; return r }
        let fc = LongPixels.rowContrastsRange(frame, x0: x0, x1: x1)
        let cc = LongPixels.rowContrastsRange(canvas, x0: x0, x1: x1)
        // 整行均匀灰线（页面的 hr / 选区边框）行内对比度=0，过去被当成空白、不参与校验、接缝还可能切在线上，
        // 形成「拼接横线」（2026-12-31 11:06 用户投诉）。用行最小值把它们识别为内容行。
        let fMin = LongPixels.rowMinsRange(frame, x0: x0, x1: x1)
        let cMin = LongPixels.rowMinsRange(canvas, x0: x0, x1: x1)
        let bandsN = max(1, min(LongStitchConst.bandTarget, ov))
        var bandDiffs = [[Double]](repeating: [], count: bandsN)
        var inkRows = 0, goodRows = 0
        var diffSum = 0.0
        var diffs: [Double] = []
        diffs.reserveCapacity(ov)
        for k in 0..<ov {
            let cy = iStart + k
            let py = frameTopDocY + cy
            guard py >= 0, py < canvas.height else { continue }
            let ink = max(fc[cy], cc[py]) >= LongStitchConst.inkRowContrast || min(fMin[cy], cMin[py]) < 245
            guard ink else { continue }
            let cBase = cy * W, pBase = py * W
            var dSum = 0
            for x in x0..<x1 {
                dSum += abs(Int(frame.px[cBase + x]) - Int(canvas.px[pBase + x]))
            }
            let d = Double(dSum) / Double(max(1, x1 - x0))
            inkRows += 1
            diffSum += d
            diffs.append(d)
            if d <= LongStitchConst.rowGoodDiff { goodRows += 1 }
            let b = min(bandsN - 1, k * bandsN / ov)
            bandDiffs[b].append(d)
        }
        r.inkRows = inkRows
        r.residual = inkRows > 0 ? diffSum / Double(inkRows) : 999
        r.trimmedResidual = trimmedMean(diffs)
        r.goodInkRatio = inkRows > 0 ? Double(goodRows) / Double(inkRows) : 0
        var voting = 0, inliers = 0
        for b in 0..<bandsN {
            guard bandDiffs[b].count >= LongStitchConst.bandMinInkRows else { continue }
            voting += 1
            if trimmedMean(bandDiffs[b]) <= LongStitchConst.bandGoodDiff { inliers += 1 }
        }
        r.votingBands = voting
        r.inlierBands = inliers
        let metricOK = inkRows >= LongStitchConst.inkNeed(overlapRows: ov) && voting >= 1
            && r.trimmedResidual <= LongStitchConst.trimmedResidualLimit
            && r.goodInkRatio >= LongStitchConst.inkGoodRatio
            && Double(inliers) >= Double(voting) * LongStitchConst.bandInlierRatio
        guard metricOK else { r.reason = "canvas_mismatch"; return r }
        r.canvasVerified = true
        // 接缝：在重叠区 [iStart, min(iEnd, H-bottomBand-1)] 内从名义边界往前找"空白三行"（最近的空行间隙，允许裁回画布尾部这段）；
        // 找不到空白才退到对比度最低的三行（并如实报告 blankSeam=false）。切点 r0 ≥ topBand，不会落在吸顶栏/底栏里。
        let seamEnd = min(iEnd, H - bottomGuard - 1)
        guard seamEnd >= iStart else { r.reason = "no_append_rows"; return r }
        // 空白接缝（2026-12-31 11:xx T27 062 行顶部被切修复）：原实现取空白带起点且阈值 14，
        // 字形顶部反锯齿浅色（对比度 ~11）会被当成空白 → 切在字形上。
        // 2026-12-31 24:xx 用户投诉「长截图有拼接痕迹」：原逻辑只要求 r0-1..r0+1 三行纯白，
        // 接缝会贴着文字行顶/分隔线边缘下刀（只差 1px），肉眼可见接缝。改为在 ≥5 行纯白的
        // 空白带中点下刀（上下各至少 2 行纯白缓冲），并夹在 [iStart, seamEnd] 内。
        // C 修订（2026-01-01 00:40，评审 43 号 §4 必改 2 + 45 号回归 + 43 号补充四）：
        // 上一版把空白带搜索限死在 [seamEnd-16, seamEnd]，T27 行间空白不足 5 行 → 窗内找不到 → 49/66 接缝
        // 回退成非空白（42 个 ±2 内带墨迹、33 个切在墨迹行段）。本版顺序：
        // ① 恢复不限距离搜索 [iStart, seamEnd]，优先取「docY ≠ 上次接缝」的合格空白带（从 seamEnd 向下 = 近优先）；
        // ② 全域只有「上次那条带」→ 在同一空白带内换点：距上次 docY ≥2 行、该点 ±2 仍纯白（blank=true）；
        // ③ 仍没有 → 接受同 docY 空白（重复优于切字，blank=true）；
        // ④ 整个搜索域都没有合格空白带 → 才回退最低对比度三行（blank=false），并做硬校验：seam 及 ±1 行若为墨迹
        //    （rowmin<200）→ 返回失败（不 append、不推进、不写 lastSeam，宁可等一帧不可切字）。
        // 中点始终要求 mid±2 整段落在 [iStart, seamEnd]（不 clamp 到带顶，不直接取 seamEnd）。
        func rowIsPureWhite(_ y: Int) -> Bool {
            return y >= 0 && y < H && fMin[y] >= 250
        }
        var blankR: Int? = nil
        var repeatBand: (top: Int, bot: Int, mid: Int)? = nil   // 中点 docY 恰等于上次 seam 的最近带
        var rr = seamEnd
        while rr >= iStart {
            if rowIsPureWhite(rr - 2), rowIsPureWhite(rr - 1), rowIsPureWhite(rr), rowIsPureWhite(rr + 1), rowIsPureWhite(rr + 2) {
                var top = rr - 2
                while top - 1 >= 0 && fMin[top - 1] >= 250 { top -= 1 }
                var bot = rr + 2
                while bot + 1 < H && fMin[bot + 1] >= 250 { bot += 1 }
                let mid = (top + bot) / 2
                let validMid = mid - 2 >= iStart && mid + 2 <= seamEnd && mid - 2 >= 0 && mid + 2 < H
                    && rowIsPureWhite(mid - 2) && rowIsPureWhite(mid - 1) && rowIsPureWhite(mid)
                    && rowIsPureWhite(mid + 1) && rowIsPureWhite(mid + 2)
                if validMid {
                    let repeated = lastSeamDocY >= 0 && frameTopDocY + mid == lastSeamDocY
                    if !repeated { blankR = mid; break }
                    if repeatBand == nil { repeatBand = (top, bot, mid) }
                }
            }
            rr -= 1
        }
        // ② 同带换点：离上次 seam（当前帧行坐标 = lastSeamDocY − frameTopDocY）最近、距离 ≥2 行、±2 仍纯白且整段在重叠区内。
        // （上次 seam 可能不在当前帧范围内 → prevRow 越界，逐 k 试时由 cand∈[top,bot] 与 cand±2∈[iStart,seamEnd] 过滤。）
        if blankR == nil, let rb = repeatBand {
            let prevRow = lastSeamDocY - frameTopDocY
            var alt: Int? = nil
            var k = 2
            while k <= rb.bot - rb.top, alt == nil {
                for cand in [prevRow - k, prevRow + k] {
                    guard cand >= rb.top, cand <= rb.bot else { continue }
                    guard cand - 2 >= iStart, cand + 2 <= seamEnd, cand - 2 >= 0, cand + 2 < H else { continue }
                    if rowIsPureWhite(cand - 2), rowIsPureWhite(cand - 1), rowIsPureWhite(cand),
                       rowIsPureWhite(cand + 1), rowIsPureWhite(cand + 2) {
                        alt = cand
                        break
                    }
                }
                k += 1
            }
            if let a = alt {
                blankR = a
            } else {
                blankR = rb.mid    // ③ 同 docY 空白兜底（重复优于切字）
            }
        }
        var bestR = seamEnd
        var bestCost = Int.max
        var fallbackUsed = false
        if blankR == nil {
            fallbackUsed = true
            var r0 = seamEnd
            while r0 >= iStart {
                defer { r0 -= 1 }
                if lastSeamDocY >= 0 && frameTopDocY + r0 == lastSeamDocY { continue }
                let c0 = r0 - 1 >= 0 ? fc[r0 - 1] : 0
                let c1 = fc[r0]
                let c2 = r0 + 1 < H ? fc[r0 + 1] : 0
                let cost = c0 + c1 + c2
                if cost < bestCost { bestCost = cost; bestR = r0 }
            }
        }
        // ④ 非空白回退的硬校验：seam 及 ±1 行不得为墨迹（rowmin<200 视为墨迹），不满足 → 不 append。
        if fallbackUsed {
            let fbRow = bestR
            let y0 = fbRow - 1, y1 = fbRow, y2 = fbRow + 1
            guard y0 >= 0, y2 < H, fMin[y0] >= 200, fMin[y1] >= 200, fMin[y2] >= 200 else {
                r.reason = "seam_on_ink"; return r
            }
        }
        let chosen = blankR ?? bestR
        guard frameTopDocY + chosen <= CE else { r.reason = "seam_out_of_range"; return r }
        r.seamFrameRow = chosen
        r.seamDocY = frameTopDocY + chosen
        r.blankSeam = blankR != nil
        r.seamContrast = blankR != nil ? (chosen - 1 >= 0 ? fc[chosen - 1] : 0) + fc[chosen] + (chosen + 1 < H ? fc[chosen + 1] : 0) : bestCost
        r.ok = true
        return r
    }

    /// 把画布裁到 seamDocY，再从新帧 [frameStartRow, frameEndRow) 追加（覆盖：画布 [0,s) + 新帧 [s-A, end)）。
    /// A1：frameEndRow 默认帧底；固定底栏不追加。固定侧列在追加行里用固定侧列按画布行号 y 取帧行 y % H 的图案
    /// （首帧侧栏的同一列内容周期延展），不逐帧重复贴侧栏。
    static func composeAppend(canvas: CGImage, frame: CGImage, seamDocY: Int, frameStartRow: Int,
                              frameEndRow: Int? = nil, bands: LongFixedBands = LongFixedBands()) -> CGImage? {
        let w = canvas.width
        let end = min(frameEndRow ?? frame.height, frame.height)
        guard frame.width == w, seamDocY >= 0, seamDocY <= canvas.height,
              frameStartRow >= 0, frameStartRow < end, end <= frame.height else { return nil }
        let appendH = end - frameStartRow
        let newH = seamDocY + appendH
        guard w > 0, newH > 0, w * newH <= 150_000_000 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: newH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        if seamDocY > 0, let top = canvas.cropping(to: CGRect(x: 0, y: 0, width: w, height: seamDocY)) {
            ctx.draw(top, in: CGRect(x: 0, y: newH - seamDocY, width: w, height: seamDocY))
        }
        if let bot = frame.cropping(to: CGRect(x: 0, y: frameStartRow, width: w, height: appendH)) {
            ctx.draw(bot, in: CGRect(x: 0, y: 0, width: w, height: appendH))
        }
        // A1 固定侧列：追加行不逐帧重复贴侧栏，按画布行号 y 取首帧（等价于每帧相同的固定侧列）的 y % H 行图案。
        if bands.left > 0 || bands.right > 0 {
            let H = frame.height
            func drawSide(srcRow: Int, canvasRow: Int, width bw: Int, x: Int) {
                guard bw > 0, srcRow + bw <= H, let crop = frame.cropping(to: CGRect(x: x, y: srcRow, width: bw, height: bw)) else { return }
                ctx.draw(crop, in: CGRect(x: x, y: newH - canvasRow - bw, width: bw, height: bw))
            }
            // 逐行宽度太大时按连续段绘制：源行 = (y % H)，目的行 = y
            let runs: [(x: Int, bw: Int)] = [(0, bands.left), (w - bands.right, bands.right)]
            for run in runs {
                guard run.bw > 0 else { continue }
                var yTop = seamDocY
                while yTop < newH {
                    let src = yTop % H
                    let maxLen = min(newH - yTop, H - src)
                    // 目的行从 yTop 连续 maxLen 行（源行连续）；CGContext 绘制 rect 的“顶”在 y+h，因此 y = newH − 目的顶 − 高度
                    if let crop = frame.cropping(to: CGRect(x: run.x, y: src, width: run.bw, height: maxLen)) {
                        ctx.draw(crop, in: CGRect(x: run.x, y: newH - yTop - maxLen, width: run.bw, height: maxLen))
                    }
                    yTop += maxLen
                }
            }
        }
        return ctx.makeImage()
    }

    /// 灰度画布同步追加（行数组拼接，避免每帧重画整幅）。A1：frameEndRow + 固定侧列延展。
    static func appendGray(canvas: LongGrayFrame, frame: LongGrayFrame, seamDocY: Int, frameStartRow: Int,
                           frameEndRow: Int? = nil, bands: LongFixedBands = LongFixedBands()) -> LongGrayFrame? {
        let end = min(frameEndRow ?? frame.height, frame.height)
        guard canvas.width == frame.width, seamDocY >= 0, seamDocY <= canvas.height,
              frameStartRow >= 0, frameStartRow < end, end <= frame.height else { return nil }
        let w = frame.width, H = frame.height
        let appendRows = end - frameStartRow
        let newH = seamDocY + appendRows
        var px = [UInt8]()
        px.reserveCapacity(newH * w)
        if seamDocY > 0 { px.append(contentsOf: canvas.px[0..<(seamDocY * w)]) }
        px.append(contentsOf: frame.px[(frameStartRow * w)..<(end * w)])
        if bands.left > 0 || bands.right > 0 {
            for y in seamDocY..<newH {
                let srcBase = (y % H) * w
                let dstBase = y * w
                for x in 0..<bands.left { px[dstBase + x] = frame.px[srcBase + x] }
                for x in (w - bands.right)..<w { px[dstBase + x] = frame.px[srcBase + x] }
            }
        }
        return LongGrayFrame(width: w, height: newH, px: px)
    }

    /// A2：在已拼画布中定位当前帧顶部（唯一匹配才返回 ok；多解/失败给 reason）。
    /// 候选 A' ∈ [0, T − (H − bottomBand)]：行签名 64 段粗筛 → 前 8 个 ±3 精修 → 像素级度量（与对齐同一套，排除固定带/侧列）；
    /// 另一通过候选与最优残差差 ≤ 0.75 且位置间隔 ≥ 2px → ambiguous（不重锚定）。
    static func reanchor(canvas: LongGrayFrame, frame: LongGrayFrame,
                         bands: LongFixedBands = LongFixedBands()) -> LongReanchorResult {
        var out = LongReanchorResult()
        let W = canvas.width, H = frame.height
        let top = bands.top, bottom = bands.bottom
        let contentH = H - top - bottom
        guard W == frame.width else { out.reason = "width_mismatch"; return out }
        guard contentH >= LongStitchConst.inkMinRows else { out.reason = "content_too_short"; return out }
        let T = canvas.height
        let maxA = T - (H - bottom)
        guard maxA >= 0 else { out.reason = "canvas_too_short"; return out }
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let x0 = max(margin, bands.left)
        let x1 = min(W - margin, W - bands.right)
        guard x1 - x0 >= 8 else { out.reason = "content_too_narrow"; return out }
        let K = 64
        func rowBins(_ g: LongGrayFrame) -> [UInt8] {
            var o = [UInt8](repeating: 0, count: g.height * K)
            let span = x1 - x0
            for y in 0..<g.height {
                let base = y * W
                for k in 0..<K {
                    let a = x0 + span * k / K
                    let b = max(a + 1, x0 + span * (k + 1) / K)
                    var s = 0, c = 0
                    for x in a..<min(b, x1) { s += Int(g.px[base + x]); c += 1 }
                    o[y * K + k] = UInt8(s / max(1, c))
                }
            }
            return o
        }
        let cB = rowBins(canvas), fB = rowBins(frame)
        let rowStep = max(1, contentH / 96)
        // 粗筛步长 ≤ 2*refineRadius+1，保证 ±refineRadius 精修覆盖每个整数位置。
        let coarseStep = max(1, min(H / 64, LongStitchConst.refineRadius * 2 + 1))
        var coarse: [(Int, Double)] = []
        var a = 0
        while a <= maxA {
            var s = 0.0, cnt = 0
            var cy = top
            while cy < H - bottom {
                let py = a + cy
                if py >= 0 && py < T {
                    var d = 0
                    for b in 0..<K { d += abs(Int(fB[cy * K + b]) - Int(cB[py * K + b])) }
                    s += Double(d) / Double(K)
                    cnt += 1
                }
                cy += rowStep
            }
            if cnt > 0 { coarse.append((a, s / Double(cnt))) }
            a += coarseStep
        }
        guard !coarse.isEmpty else { out.reason = "no_candidate"; return out }
        coarse.sort { $0.1 == $1.1 ? abs($0.0) < abs($1.0) : $0.1 < $1.1 }
        var cands = Set<Int>()
        for c in coarse.prefix(8) {
            var d = c.0 - LongStitchConst.refineRadius
            while d <= c.0 + LongStitchConst.refineRadius {
                if d >= 0 && d <= maxA { cands.insert(d) }
                d += 1
            }
        }
        var pass: [(Int, LongOverlapMetric)] = []
        for d in cands.sorted() {
            let m = canvasMetric(canvas: canvas, frame: frame, docY: d, bands: bands)
            if m.ok { pass.append((d, m)) }
        }
        guard !pass.isEmpty else { out.reason = "no_match"; return out }
        pass.sort { $0.1.trimmedResidual == $1.1.trimmedResidual ? $0.1.residual < $1.1.residual : $0.1.trimmedResidual < $1.1.trimmedResidual }
        let best = pass[0]
        for i in 1..<pass.count {
            let other = pass[i]
            if abs(other.0 - best.0) >= LongStitchConst.ambiguityOffset,
               other.1.trimmedResidual <= best.1.trimmedResidual + 0.75 {
                out.reason = "ambiguous"
                return out
            }
        }
        out.ok = true
        out.docY = best.0
        out.residual = best.1.residual
        out.trimmedResidual = best.1.trimmedResidual
        let bandRatio = best.1.votingBands > 0 ? Double(best.1.inlierBands) / Double(best.1.votingBands) : 0
        out.confidence = 0.5 * best.1.goodRatio + 0.5 * bandRatio
        out.candidateCount = pass.count
        return out
    }

    /// 画布窗口 [docY, docY+H) 与当前帧内容区（排除固定带/侧列）的像素级度量（与 overlapMetric 同一套阈值）。
    static func canvasMetric(canvas: LongGrayFrame, frame: LongGrayFrame, docY: Int,
                             bands: LongFixedBands = LongFixedBands()) -> LongOverlapMetric {
        var m = LongOverlapMetric()
        let H = frame.height, T = canvas.height, W = frame.width
        guard canvas.width == W, docY >= 0, docY + H - bands.bottom <= T else { return m }
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let x0 = max(margin, bands.left)
        let x1 = min(W - margin, W - bands.right)
        guard x1 - x0 >= 4 else { return m }
        let top = bands.top, bottom = bands.bottom
        let contentH = H - top - bottom
        guard contentH > 0 else { return m }
        let fc = LongPixels.rowContrastsRange(frame, x0: x0, x1: x1)
        let cc = LongPixels.rowContrastsRange(canvas, x0: x0, x1: x1)
        let bandsN = max(1, min(LongStitchConst.bandTarget, contentH))
        var bandDiffs = [[Double]](repeating: [], count: bandsN)
        var inkRows = 0, goodRows = 0
        var diffSum = 0.0
        var diffs: [Double] = []
        diffs.reserveCapacity(contentH)
        for cy in top..<(H - bottom) {
            let py = docY + cy
            guard py >= 0, py < T else { continue }
            let ink = max(fc[cy], cc[py]) >= LongStitchConst.inkRowContrast
            guard ink else { continue }
            let cBase = cy * W, pBase = py * W
            var dSum = 0
            for x in x0..<x1 {
                dSum += abs(Int(frame.px[cBase + x]) - Int(canvas.px[pBase + x]))
            }
            let d = Double(dSum) / Double(max(1, x1 - x0))
            inkRows += 1
            diffSum += d
            diffs.append(d)
            if d <= LongStitchConst.rowGoodDiff { goodRows += 1 }
            let rel = cy - top
            let b = min(bandsN - 1, rel * bandsN / contentH)
            bandDiffs[b].append(d)
        }
        m.overlapRows = contentH
        m.inkRows = inkRows
        m.residual = inkRows > 0 ? diffSum / Double(inkRows) : 999
        m.trimmedResidual = trimmedMean(diffs)
        m.goodRatio = inkRows > 0 ? Double(goodRows) / Double(inkRows) : 0
        var voting = 0, inliers = 0
        for b in 0..<bandsN {
            guard bandDiffs[b].count >= LongStitchConst.bandMinInkRows else { continue }
            voting += 1
            if trimmedMean(bandDiffs[b]) <= LongStitchConst.bandGoodDiff { inliers += 1 }
        }
        m.votingBands = voting
        m.inlierBands = inliers
        return m
    }

    /// 位置精修（2026-12-31 T27 接缝残影修复）：累计整数 delta 的逐帧取整会让位置相对画布漂移 ~2px。
    /// 用当前帧内容行与已拼画布尾部做 ±4 设备像素的重对齐（同一套 trimmed 行误差 / goodRatio / 带一致度量，
    /// 跳过固定带安全余量与固定侧列），返回修正量 k（0 = 保持原位置）。
    /// 只在最优 k≠0、比 k=0 的 trimmedResidual 改善 ≥0.5、且最优度量可信（ok 或 trimmed ≤ 阈值）时采用。
    /// 注意：base（k=0）只要求有可比较的墨迹行，不要求本身达标——位置已偏 2px 时 k=0 的 ok 可能为 false，
    /// 而 k 修正后才是正确位置。
    static func refinePosAgainstCanvas(frameGray: LongGrayFrame, canvasGray: LongGrayFrame,
                                       newPos: Int, totalLength: Int,
                                       bands: LongFixedBands = LongFixedBands(),
                                       contentEnd: Int? = nil,
                                       radius: Int = 4) -> Int {
        let H = frameGray.height, W = frameGray.width, T = canvasGray.height
        guard frameGray.width == canvasGray.width, H > 0, T > 0 else { return 0 }
        let CE = min(T, max(0, contentEnd ?? totalLength))
        let bottomGuard = bandGuard(bands.bottom, frameHeight: H)
        let topGuard = bandGuard(bands.top, frameHeight: H)
        guard newPos < CE, newPos + (H - bottomGuard) > 0 else { return 0 }
        let margin = max(1, min(W / 4, Int(Double(W) * LongStitchConst.edgeMarginRatio)))
        let x0 = max(margin, bands.left)
        let x1 = min(W - margin, W - bands.right)
        guard x1 - x0 >= 4 else { return 0 }
        let fc = LongPixels.rowContrastsRange(frameGray, x0: x0, x1: x1)
        let cc = LongPixels.rowContrastsRange(canvasGray, x0: x0, x1: x1)

        struct PosMetric {
            var k = 0
            var trimmed = 999.0
            var goodRatio = 0.0
            var ok = false
            var inkRows = 0
            var overlapRows = 0
        }

        func metric(_ k: Int) -> PosMetric {
            var out = PosMetric(); out.k = k
            let docY = newPos + k
            // 内容行 [topGuard, H-bottomGuard)；canvas 行 py = docY + i 必须落在画布有效内容内
            let iStart = max(topGuard, -docY)
            let iEnd = min(H - bottomGuard, CE - docY)
            let ov = iEnd - iStart
            out.overlapRows = max(0, ov)
            guard ov >= LongStitchConst.minOverlapBase else { return out }
            let bandsN = max(1, min(LongStitchConst.bandTarget, ov))
            var bandDiffs = [[Double]](repeating: [], count: bandsN)
            var diffs: [Double] = []
            diffs.reserveCapacity(ov)
            var inkRows = 0, goodRows = 0
            for i in iStart..<iEnd {
                let py = docY + i
                guard py >= 0, py < CE else { continue }
                let ink = max(fc[i], cc[py]) >= LongStitchConst.inkRowContrast
                guard ink else { continue }
                let cBase = i * W, pBase = py * W
                var s = 0
                for x in x0..<x1 { s += abs(Int(frameGray.px[cBase + x]) - Int(canvasGray.px[pBase + x])) }
                let d = Double(s) / Double(max(1, x1 - x0))
                inkRows += 1
                diffs.append(d)
                if d <= LongStitchConst.rowGoodDiff { goodRows += 1 }
                let b = min(bandsN - 1, (i - iStart) * bandsN / ov)
                bandDiffs[b].append(d)
            }
            out.inkRows = inkRows
            guard inkRows >= LongStitchConst.inkNeed(overlapRows: ov), !diffs.isEmpty else { return out }
            out.trimmed = trimmedMean(diffs)
            out.goodRatio = Double(goodRows) / Double(inkRows)
            var voting = 0, inliers = 0
            for b in 0..<bandsN {
                guard bandDiffs[b].count >= LongStitchConst.bandMinInkRows else { continue }
                voting += 1
                if trimmedMean(bandDiffs[b]) <= LongStitchConst.bandGoodDiff { inliers += 1 }
            }
            guard voting >= 1 else { return out }
            out.ok = out.trimmed <= LongStitchConst.trimmedResidualLimit
                && out.goodRatio >= LongStitchConst.inkGoodRatio
                && Double(inliers) >= Double(voting) * LongStitchConst.bandInlierRatio
            return out
        }

        let base = metric(0)
        guard base.inkRows > 0 else { return 0 }
        var best = base
        let r = max(1, min(radius, 4))
        var k = -r
        while k <= r {
            defer { k += 1 }
            guard k != 0 else { continue }
            let m = metric(k)
            guard m.inkRows > 0 else { continue }
            // 残差更小者优；相同残差保持不动（k=0 或更小位移）
            if m.trimmed < best.trimmed - 1e-9 { best = m }
        }
        guard best.k != 0 else { return 0 }
        guard best.ok || best.trimmed <= LongStitchConst.trimmedResidualLimit else { return 0 }
        guard best.trimmed <= base.trimmed - 0.5 else { return 0 }
        return best.k
    }

    /// 完整一步（生产与 T26 共用，逐帧位置跟踪模型 2026-12-31 重写，见 77 号报告）：
    /// 对齐（prev = 上一张抓到的帧）→ 位置跟踪（pos + delta = newPos）→ 决策 → 画布校验 + 接缝 + 合成。
    /// 位置模型：
    ///  · pos = prev 帧顶端在当前画布文档坐标（可负 = 起点之上；可 ≥ totalLength = 跳过了内容）。
    ///  · 不再有「锚点」：每帧只与 prev 比；delta 累加到 pos 得 newPos；画布只负责校验与追加。
    ///  · 不追加但位置可定位的帧（identical/aboveTop/review/gap）都通过 nextOffset 交还调用方 → prev/pos 前进。
    ///  · 对齐失败（none/ambiguous）nextOffset=nil → 冻结 prev/pos 等下一帧（不用错误位置追加/污染画布）。
    ///  · reanchor 不再在 computeStep 里触发（函数保留供对照/诊断）。
    /// canvasIsFirstFrame：画布仍是首帧原始抓帧（含固定底栏，尚未 append 过）。
    /// M1：首帧画布的「有效内容尾」是 H − bottomBand（不是 totalLength=H），且首帧后的小幅前进必须走追加路径裁掉底栏。
    /// 生产中 = (s.frames <= 1)，T26 中 = (acceptedFrames == 1)。
    static func computeStep(prev: CGImage, cur: CGImage, canvas: CGImage, canvasGray: LongGrayFrame,
                            pos: Int, totalLength: Int, useVisionProposal: Bool = true,
                            canvasIsFirstFrame: Bool = false,
                            lastBands: LongFixedBands = LongFixedBands(),
                            preferDelta: Int? = nil,
                            lastSeamDocY: Int? = nil) -> LongStitchStep {
        var st = LongStitchStep()
        st.frameTopDocY = pos      // prev 帧顶端（未定位新位置时保持冻结）
        st.newPos = pos
        let al = alignVertical(prev: prev, cur: cur, useVisionProposal: useVisionProposal,
                               preferDelta: preferDelta)
        st.align = al
        st.topBand = al.topBand
        st.bottomBand = al.bottomBand
        st.leftBand = al.leftBand
        st.rightBand = al.rightBand
        if al.identical {
            // 静止/微动：不追加；prev 前进到 cur（nextOffset=pos），pos 不变。
            // 2026-12-31 T27 底栏保持：identical 帧对整帧同位置相同，detectFixedBands 会把整帧判成
            // "过长固定带"→0；此时不得用 0 覆盖上一帧已检测到的固定带，沿用（取大）上一帧的固定带。
            st.topBand = max(lastBands.top, al.topBand)
            st.bottomBand = max(lastBands.bottom, al.bottomBand)
            st.kind = "identical"; st.score = al.residual; st.confidence = 1
            st.nextOffset = pos
            return st
        }
        guard al.ok else {
            // 对齐失败（none / ambiguous / no_candidate …）：不更新 prev/pos（nextOffset=nil 冻结），等下一帧。
            st.kind = "none"; st.score = al.residual; st.confidence = al.confidence
            st.rejectReason = al.reason.isEmpty ? "none" : al.reason
            return st
        }
        let H = cur.height
        // 固定带安全余量：底栏检测值再留 8 行（无底栏时为 0，行为不变）。
        let bottomGuard = bandGuard(al.bottomBand, frameHeight: H)
        let effH = H - bottomGuard
        let bands = LongFixedBands(top: al.topBand, bottom: al.bottomBand, left: al.leftBand, right: al.rightBand)
        st.delta = al.delta
        st.score = al.residual
        st.confidence = al.confidence
        var newPos = pos + al.delta
        var frameGrayLazy: LongGrayFrame? = nil
        // 位置精修（T27 接缝残影修复）：累计整数 delta 的取整漂移 ~2px → 用当前帧与已拼画布尾部
        // 在 ±4px 内重对齐；修正量 k 写回 newPos 与 st.delta（方向校准/接缝/nextOffset 都用修正后的位置）。
        // 精修用的固定带取「上一帧 ∪ 当前帧」：当前帧检测为 0 时仍按上一帧底栏区域排除，避免把底栏当内容比较。
        if newPos < totalLength && newPos + effH > 0 {
            frameGrayLazy = LongPixels.gray(cur)
            if let fg = frameGrayLazy {
                let refineBands = LongFixedBands(top: max(lastBands.top, al.topBand),
                                                 bottom: max(lastBands.bottom, al.bottomBand),
                                                 left: al.leftBand, right: al.rightBand)
                let refineBottomGuard = bandGuard(refineBands.bottom, frameHeight: H)
                let refineContentEnd = (canvasIsFirstFrame && refineBands.bottom > 0)
                    ? min(totalLength, H - refineBottomGuard) : totalLength
                let k = refinePosAgainstCanvas(frameGray: fg, canvasGray: canvasGray, newPos: newPos,
                                               totalLength: totalLength, bands: refineBands,
                                               contentEnd: refineContentEnd)
                if k != 0 {
                    newPos += k
                    st.delta = newPos - pos
                }
            }
        }
        st.newPos = newPos
        st.frameTopDocY = newPos
        // (1) 整帧在起点之上 / 部分在起点之上：不追加，只跟踪位置（prev=cur、pos=newPos）。
        if newPos < 0 {
            st.kind = "aboveTop"; st.rejectReason = "above_top"; st.nextOffset = newPos
            return st
        }
        // (2) 与画布无重叠（帧顶已在画布尾之下 = 跳过了内容）：记缺口，但继续跟踪位置（不卡死在旧锚点）。
        //     后续 newPos 回落到画布内（用户回滚/减速）时，位置仍正确，可继续校验+追加。
        if newPos >= totalLength {
            st.kind = "gap"; st.gap = true; st.gapStarted = true
            st.rejectReason = "offset_past_canvas"; st.nextOffset = newPos
            return st
        }
        // (3) 完全落在已拼范围内（回看）：不追加，位置跟随；不再做全局重锚定（回滚后继续下滚自然衔接）。
        if !canvasIsFirstFrame, newPos + effH <= totalLength {
            st.kind = "review"; st.rejectReason = ""; st.nextOffset = newPos
            return st
        }
        // (4) 追加：与画布重叠区复核 + 选接缝 + 合成。
        // 追加合批（2026-12-31）：本帧相对当前画布的新增有效内容不足 minCommitGrowth 时，不校验/不追加/不重绘画布，
        // 只返回 tracking 让调用方推进 prev/pos（nextOffset=newPos）；等累计增长达到阈值再走下面的校验+合成。
        // 这样 20fps 小步滚动不会每帧都复制整幅画布。完成时最后一段未提交的尾帧由 terminalAppend 补拼。
        let newTotalCandidate = newPos + effH
        if newTotalCandidate - totalLength < LongStitchConst.minCommitGrowth {
            st.kind = "tracking"
            st.nextOffset = newPos
            st.newPos = newPos
            st.gap = false
            return st
        }
        guard let frameGray = frameGrayLazy ?? LongPixels.gray(cur) else {
            st.kind = "none"; st.rejectReason = "gray_failed"; return st
        }
        let contentEnd = (canvasIsFirstFrame && al.bottomBand > 0) ? min(totalLength, H - bottomGuard) : totalLength
        let seam = verifyAndSeam(canvas: canvasGray, frame: frameGray, frameTopDocY: newPos,
                                 totalLength: totalLength, lastOffset: pos, bands: bands, contentEnd: contentEnd,
                                 lastSeamDocY: lastSeamDocY ?? -1)
        st.seam = seam
        guard seam.ok, let seamDocY = seam.seamDocY, let r0 = seam.seamFrameRow else {
            st.kind = "none"; st.rejectReason = seam.reason.isEmpty ? "canvas_mismatch" : seam.reason
            st.score = seam.residual
            st.frameTopDocY = pos      // 画布复核未通过：不采纳本帧位置，冻结 prev/pos
            st.newPos = pos
            return st
        }
        let appendEnd = H - bottomGuard
        guard let composed = composeAppend(canvas: canvas, frame: cur, seamDocY: seamDocY,
                                           frameStartRow: r0, frameEndRow: appendEnd, bands: bands),
              let newGray = appendGray(canvas: canvasGray, frame: frameGray, seamDocY: seamDocY,
                                       frameStartRow: r0, frameEndRow: appendEnd, bands: bands) else {
            st.kind = "none"; st.rejectReason = "compose_failed"
            st.frameTopDocY = pos
            st.newPos = pos
            return st
        }
        st.kind = "overlap"
        st.canvasOK = true
        st.composed = composed
        st.newCanvasGray = newGray
        st.appendEndRow = appendEnd
        st.newTotal = seamDocY + (appendEnd - r0)
        st.nextOffset = newPos
        return st
    }

    /// 完成时补拼「最后一段未提交的尾帧」（追加合批用）。
    /// 不依赖 prev/对齐：直接以 frameTopDocY 为帧顶，对当前画布尾做 verifyAndSeam（校验重叠区）+ 选接缝 +
    /// composeAppend/appendGray（固定带沿用上次定位帧检测到的 bands），返回 kind="overlap"(追加成功) 或 "none"(原因)。
    /// bands 传调用方保存的最近一次有效帧固定带（top/bottom/left/right）；缺省空 bands 时按无固定带处理（不推荐，固定栏会被当内容）。
    static func terminalAppend(frame: CGImage, canvas: CGImage, canvasGray: LongGrayFrame,
                               frameTopDocY: Int, totalLength: Int, canvasIsFirstFrame: Bool,
                               bands: LongFixedBands = LongFixedBands(),
                               lastSeamDocY: Int = -1) -> LongStitchStep {
        var st = LongStitchStep()
        st.frameTopDocY = frameTopDocY
        st.newPos = frameTopDocY
        st.topBand = bands.top
        st.bottomBand = bands.bottom
        st.leftBand = bands.left
        st.rightBand = bands.right
        let H = frame.height
        let bottomGuard = bandGuard(bands.bottom, frameHeight: H)
        guard frame.width == canvas.width, frame.width == canvasGray.width,
              canvas.height == canvasGray.height else {
            st.kind = "none"; st.rejectReason = "size_mismatch"; return st
        }
        guard let frameGray = LongPixels.gray(frame) else {
            st.kind = "none"; st.rejectReason = "gray_failed"; return st
        }
        // 首帧画布仍含固定底栏时，有效内容尾是 H-bottomBand（与 computeStep 的 M1 语义一致）。
        let contentEnd = (canvasIsFirstFrame && bands.bottom > 0) ? min(totalLength, H - bottomGuard) : totalLength
        // delta = frameTopDocY - lastOffset = 0：尾帧的位置就是它自己，没有 prev 的相对位移。
        let seam = verifyAndSeam(canvas: canvasGray, frame: frameGray, frameTopDocY: frameTopDocY,
                                 totalLength: totalLength, lastOffset: frameTopDocY,
                                 bands: bands, contentEnd: contentEnd,
                                 lastSeamDocY: lastSeamDocY)
        st.seam = seam
        guard seam.ok, let seamDocY = seam.seamDocY, let r0 = seam.seamFrameRow else {
            st.kind = "none"
            st.rejectReason = seam.reason.isEmpty ? "canvas_mismatch" : seam.reason
            st.score = seam.residual
            return st
        }
        let appendEnd = H - bottomGuard
        guard let composed = composeAppend(canvas: canvas, frame: frame, seamDocY: seamDocY,
                                           frameStartRow: r0, frameEndRow: appendEnd, bands: bands),
              let newGray = appendGray(canvas: canvasGray, frame: frameGray, seamDocY: seamDocY,
                                       frameStartRow: r0, frameEndRow: appendEnd, bands: bands) else {
            st.kind = "none"; st.rejectReason = "compose_failed"; return st
        }
        st.kind = "overlap"
        st.canvasOK = true
        st.composed = composed
        st.newCanvasGray = newGray
        st.appendEndRow = appendEnd
        st.newTotal = seamDocY + (appendEnd - r0)
        st.score = seam.residual
        st.nextOffset = frameTopDocY
        return st
    }

    /// 完成时是否需要 terminalAppend：最后定位到的帧（frameTopDocY）与画布有重叠（<totalLength）但有效内容尚未提交完
    /// （frameTopDocY + H − bottomBand > totalLength）；或首帧画布仍含固定底栏且已跟踪到新位置（需裁掉底栏）。
    static func needsTerminalAppend(frameTopDocY: Int, frameHeight: Int, totalLength: Int,
                                    bottomBand: Int, canvasIsFirstFrame: Bool) -> Bool {
        guard frameTopDocY >= 0, frameTopDocY < totalLength else { return false }
        // 与 computeStep/terminalAppend 用同一份底栏安全余量，避免把尾帧判定与追加终点错开 8 行。
        let bottomGuard = bandGuard(bottomBand, frameHeight: frameHeight)
        if frameTopDocY + frameHeight - bottomGuard > totalLength { return true }
        if canvasIsFirstFrame && bottomGuard > 0 && frameTopDocY > 0 { return true }
        return false
    }

    // MARK: - T-10 完成前终端补抓 / T-06 固定底栏末尾补齐一次（2027-01-01，纯函数，不改既有接缝/尾帧语义）

    /// T-10：终端补抓触发判定（纯函数）。末段需要补尾（needsTerminalAppend 为真）、队尾还有未消费帧
    /// （最后提交落后于当前滚动）、最后定位帧较旧（> staleMs 未被刷新），或画面底部检测到固定底栏
    /// （末尾要把底栏只补一次，需要当前帧的底栏像素）时，完成前先重新抓一帧当前画面。
    static func terminalRecaptureNeeded(tailNeeds: Bool, pendingBacklog: Int, lastLocatedAgeMs: Int,
                                        hasFixedBottom: Bool, staleMs: Int = 250) -> Bool {
        if tailNeeds || pendingBacklog > 0 || lastLocatedAgeMs > staleMs { return true }
        return hasFixedBottom
    }

    /// T-10：完成前终端补抓的结果——决定 terminalAppend 用「新抓到的当前帧」还是「缓存末帧」。
    struct LongTerminalTail {
        var frame: CGImage
        var offset: Int
        var bands: LongFixedBands
        var ownBottomBand: Int
        /// not_attempted | capture_failed | size_mismatch | unlocated | gap | above_top | review | used
        var result: String = "not_attempted"
        /// true = 必须记缺口（pendingGap → partial）：重抓帧没拿到 / 尺寸不符 / 对不上 / 滚过头接不上。
        var needsGap: Bool = false
    }

    /// T-10：用重抓帧对缓存末帧做一次对齐（computeStep，与生产同一实现），给出终端补拼要用的尾帧与位置。
    /// 不写回 s、不改画布、不改质量状态。重抓失败（nil/尺寸不符/对不上）或滚过头接不上时回退缓存末帧并标记 needsGap；
    /// 用户只是往上回看（above_top/review）时回退缓存末帧且不算缺口（画布尾部已覆盖的内容没有变少）。
    /// 重抓帧被采用（used）时，位置/固定带与 handleLongVerticalStep 的逐帧跟踪口径一致：
    /// top/bottom 取 max(旧, 新)，ownBottom 只在非 identical 帧更新（identical 沿用旧值，D 修订）。
    static func resolveTerminalTail(recaptured: CGImage?, attempted: Bool,
                                    cachedFrame: CGImage, cachedOffset: Int,
                                    cachedBands: LongFixedBands, cachedOwnBottom: Int,
                                    canvas: CGImage, canvasGray: LongGrayFrame,
                                    canvasIsFirstFrame: Bool, totalLength: Int,
                                    lastSeamDocY: Int, useVisionProposal: Bool = true) -> LongTerminalTail {
        var out = LongTerminalTail(frame: cachedFrame, offset: cachedOffset, bands: cachedBands,
                                   ownBottomBand: cachedOwnBottom, result: "not_attempted")
        guard attempted else { return out }
        guard let newFrame = recaptured else { out.result = "capture_failed"; out.needsGap = true; return out }
        guard newFrame.width == cachedFrame.width, newFrame.height == cachedFrame.height else {
            out.result = "size_mismatch"; out.needsGap = true; return out
        }
        let st = computeStep(prev: cachedFrame, cur: newFrame, canvas: canvas, canvasGray: canvasGray,
                             pos: cachedOffset, totalLength: totalLength,
                             useVisionProposal: useVisionProposal,
                             canvasIsFirstFrame: canvasIsFirstFrame, lastBands: cachedBands,
                             preferDelta: nil,
                             lastSeamDocY: lastSeamDocY >= 0 ? lastSeamDocY : nil)
        guard let next = st.nextOffset else {
            out.result = "unlocated"; out.needsGap = true; return out
        }
        switch st.kind {
        case "aboveTop":
            out.result = "above_top"; return out
        case "review":
            out.result = "review"; return out
        case "gap", "tooFast":
            out.result = "gap"; out.needsGap = true; return out
        default:
            break
        }
        guard next >= 0, next < totalLength else {
            out.result = "gap"; out.needsGap = true; return out
        }
        out.frame = newFrame
        out.offset = next
        out.bands = LongFixedBands(top: max(cachedBands.top, st.topBand),
                                   bottom: max(cachedBands.bottom, st.bottomBand),
                                   left: st.leftBand, right: st.rightBand)
        out.ownBottomBand = st.kind == "identical" ? cachedOwnBottom : st.bottomBand
        out.result = "used"
        return out
    }

    /// T-06：完成时把固定底栏（末帧最后 bottomBand + 8 行安全余量）完整拼到成图末尾一次，不裁切。
    /// 前提：画布已覆盖到末帧有效内容底（canvas.height ≥ frameTopDocY + H − bandGuard），否则返回 nil
    /// （不拼：避免用底栏盖住/掩盖还没补齐的缺口）。追加段从末尾一直到帧底，底栏必然完整；
    /// aligned = 画布恰好到内容底：与画布末尾无缝衔接并补回被 guard 多排除的 ≤8 行内容；
    /// end = 画布已长于末帧（末帧停在回看位置）：只把末帧最后 guard 行的固定栏块贴在成图末尾（已有画布行不动）。
    static func appendFixedFooterOnce(canvas: CGImage, frame: CGImage, frameTopDocY: Int,
                                      bottomBand: Int) -> (composed: CGImage, appendedRows: Int, mode: String)? {
        let W = canvas.width, H = frame.height
        guard bottomBand > 0, frame.width == W, H > 0, canvas.height > 0, frameTopDocY >= 0 else { return nil }
        let guardRows = bandGuard(bottomBand, frameHeight: H)
        guard guardRows > 0, guardRows <= H else { return nil }
        let contentBottom = frameTopDocY + H - guardRows
        guard canvas.height >= contentBottom else { return nil }
        let newH = canvas.height + guardRows
        guard W > 0, W * newH <= 150_000_000 else { return nil }
        guard let ctx = CGContext(data: nil, width: W, height: newH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        // CGContext 原点在左下：top 段画在上方（y = guardRows），真正的像素拷贝不插值。
        ctx.draw(canvas, in: CGRect(x: 0, y: guardRows, width: W, height: canvas.height))
        guard let footerBlock = frame.cropping(to: CGRect(x: 0, y: H - guardRows, width: W, height: guardRows)) else { return nil }
        ctx.draw(footerBlock, in: CGRect(x: 0, y: 0, width: W, height: guardRows))
        guard let composed = ctx.makeImage() else { return nil }
        return (composed, guardRows, canvas.height == contentBottom ? "aligned" : "end")
    }
}

struct LongAlignResult {
    var ok = false
    var identical = false
    var delta = 0
    var confidence = 0.0
    var residual = 999.0
    var trimmedResidual = 999.0
    var meanDiff = 0.0
    var inkRows = 0
    var goodInkRatio = 0.0
    var inlierBands = 0
    var votingBands = 0
    var bestSecondGap = 999.0
    var reason = ""
    // A1 固定带（当前帧）
    var topBand = 0
    var bottomBand = 0
    var leftBand = 0
    var rightBand = 0
}

struct LongSeamResult {
    var ok = false
    var canvasVerified = false
    var reason = ""
    var overlapRows = 0
    var inkRows = 0
    var residual = 999.0
    var trimmedResidual = 999.0
    var goodInkRatio = 0.0
    var inlierBands = 0
    var votingBands = 0
    var seamDocY: Int? = nil
    var seamFrameRow: Int? = nil
    var blankSeam = false
    var seamContrast = 0
}

struct LongStitchStep {
    var kind = "none"            // identical | tracking | overlap | none | aboveTop | tooFast | review | gap | reanchor（新模型不再产出 reanchor/tooFast；tracking = 追加合批未提交的小位移）
    var delta = 0
    var score = 999.0
    var confidence = 0.0
    var rejectReason = ""
    var align: LongAlignResult? = nil
    var seam: LongSeamResult? = nil
    var canvasOK = false
    var frameTopDocY = 0
    var newTotal = 0
    var composed: CGImage? = nil
    var newCanvasGray: LongGrayFrame? = nil
    // A1 固定带 / 追加终点
    var topBand = 0
    var bottomBand = 0
    var leftBand = 0
    var rightBand = 0
    var appendEndRow = 0
    // A2 画布内重锚定（保留字段兼容；新模型中 computeStep 不再返回 reanchor）
    var reanchorOffset = -1
    var reanchorReason = ""
    // 逐帧位置跟踪（2026-12-31）：本帧顶端在画布文档坐标里的位置；nil = 本帧未能定位（prev/pos 冻结不更新）
    var nextOffset: Int? = nil
    var newPos = 0
    var gap = false            // 本次跳过了未拍到的内容（newPos ≥ totalLength，与画布无重叠）
    var gapStarted = false     // 同 gap（语义别名，供调用方读取）
}

/// A3 稳定帧门（纯状态）：第 1 次不稳定只等待（不记拒绝/不置 waitingBack），第 2 次连续不稳定才按原逻辑拒收/等待回滑。
/// 对齐成功 / identical / 重锚定后调用 reset()。
struct LongStabilityGate {
    private(set) var unsettledCount = 0

    /// 记录一次“未对齐/不稳定”。返回 true 表示连续第 2 次（进入原拒收/等待回滑逻辑）。
    mutating func noteUnsettled() -> Bool {
        unsettledCount += 1
        return unsettledCount >= 2
    }

    mutating func reset() { unsettledCount = 0 }
}

/// 会话级质量状态：partial 是「未解决缺口/触上限/只捕获到首帧（未检测到滚动）」等会话状态，不是完成原因。
/// 生产 CaptureLongSession 与 T26 共用（M2/M14）。
struct LongQualityState {
    var frames = 0               // 已接受帧数（首帧=1）
    var rejected = 0             // 被拒收的帧次数（累计）
    var pendingGap = false       // 最近一次接受之后出现过未补齐的拒收/跳帧
    var limitReached = false
    var lastRejectReason = ""
    var lastConfidence = 0.0
    var lastSeamDocY = -1
    var blankSeams = 0
    var nonBlankSeams = 0

    mutating func accepted(confidence: Double, seamDocY: Int, blank: Bool) {
        frames += 1
        pendingGap = false
        lastConfidence = confidence
        lastSeamDocY = seamDocY
        if blank { blankSeams += 1 } else { nonBlankSeams += 1 }
    }

    mutating func rejectedFrame(_ reason: String) {
        rejected += 1
        pendingGap = true
        lastRejectReason = reason
    }

    mutating func hitLimit() { limitReached = true }

    /// 完成时的质量快照：partial=true 时给出原因。既有拒收未补齐（gap）、到上限（limit）、只有首帧（singleFrame）。
    func partialAtFinish() -> (partial: Bool, reason: String) {
        if pendingGap { return (true, "gap") }
        if limitReached { return (true, "limit") }
        if frames <= 1 { return (true, "singleFrame") }
        return (false, "")
    }
}

// 允许从灰度帧直接生成 CGImage 给 Vision 提议器用（仅在缺少原图时；生产中走 alignVertical(prev:cur:) 原图路径）。
extension LongGrayFrame {
    func cgImageLazy() -> CGImage {
        let data = Data(px)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}
