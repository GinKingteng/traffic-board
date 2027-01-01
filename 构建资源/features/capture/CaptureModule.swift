import Foundation
import AppKit
import WebKit
import Vision
import VisionKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ApplicationServices
import Carbon

// MARK: - 本地化小工具（仅本模块使用）

private func captureIsZH() -> Bool {
    return !currentLanguage().hasPrefix("en")
}
private func captureL(_ zh: String, _ en: String) -> String {
    return captureIsZH() ? zh : en
}

// MARK: - 图像工具

struct CaptureRGBA {
    let data: [UInt8]
    let width: Int
    let height: Int
    let bytesPerRow: Int
}

struct CaptureScreenRef {
    let id: CGDirectDisplayID
    let frame: NSRect
    let scale: CGFloat
}

/// 截图 hideAppWindows 的跳过规则（纯函数，SelfTest 可直接断言，R-04 P1）。
/// 可见、不是截图自己的操作窗口、不在 CaptureHold 保留名单、也不是录屏控制条（controlBarWindowNumber）的窗口才隐藏。
func captureShouldHideAppWindow(windowNumber: Int, isVisible: Bool, isOwnUI: Bool,
                               keptNumbers: Set<Int>, controlBarWindowNumber: Int) -> Bool {
    guard isVisible, !isOwnUI else { return false }
    if keptNumbers.contains(windowNumber) { return false }
    if controlBarWindowNumber != 0 && windowNumber == controlBarWindowNumber { return false }
    return true
}

/// 截图/整屏/长截图/录屏会话期间需要保留的自身窗口（启动台浮层 / 日历 popover）：不隐藏、不自动收起。
/// 会话可嵌套（录屏中允许再截图，R-01）：按 owner 记录持有者，只有最后一个持有者释放才真正解除。
enum CaptureHold {
    private static var holders: Set<String> = []
    static var active: Bool { !holders.isEmpty }
    static var keptWindowNumbers: Set<Int> = []

    /// 开始一次会话：登记当前可见的启动台/日历窗口（供 hideAppWindows 跳过）并置 hold。
    static func begin(_ owner: String) {
        holders.insert(owner)
        keptWindowNumbers.removeAll()
        if let w = LauncherModule.shared.overlayWindowForCapture, w.isVisible { keptWindowNumbers.insert(w.windowNumber) }
        if let pw = MenuBarHub.shared.popoverWindowForCapture, pw.isVisible { keptWindowNumbers.insert(pw.windowNumber) }
        LauncherModule.shared.setCaptureHold(true)
        MenuBarHub.shared.setCaptureHold(true)
    }

    /// 结束一次会话；仍有其它会话持有时保持 hold。重复调用幂等。
    static func end(_ owner: String) {
        guard holders.remove(owner) != nil else { return }
        keptWindowNumbers.removeAll()
        if holders.isEmpty {
            LauncherModule.shared.setCaptureHold(false)
            MenuBarHub.shared.setCaptureHold(false)
        }
    }

    /// 进程退出/模块关闭时兜底复位（不等各会话的收尾路径）。
    static func reset() {
        holders.removeAll()
        keptWindowNumbers.removeAll()
        LauncherModule.shared.setCaptureHold(false)
        MenuBarHub.shared.setCaptureHold(false)
    }
}

struct CaptureCompare {
    let kind: String      // identical | overlap | none
    let overlap: Int      // 重叠长度（沿滚动轴的像素）
    let delta: Int        // 有向位移：下一帧顶部相对上一帧顶部；向下/向右为正，向上/向左为负（单位像素）
    let score: Double
    // 多带一致性证据（沿滚动轴把重叠区分带后逐带核对；无候选/无重叠时均为 0）
    let bandCount: Int
    let bandGood: Int
    let bandConsistency: Double
    let bandScores: [Double]
    let bandBadFractions: [Double]
    /// 竖向可信提交引擎的完整步骤结果（生产与 T26 共用）；横向/旧路径为 nil。
    let long: LongStitchStep?

    init(kind: String, overlap: Int, delta: Int, score: Double,
         bandCount: Int = 0, bandGood: Int = 0, bandConsistency: Double = 0,
         bandScores: [Double] = [], bandBadFractions: [Double] = [], long: LongStitchStep? = nil) {
        self.kind = kind
        self.overlap = overlap
        self.delta = delta
        self.score = score
        self.bandCount = bandCount
        self.bandGood = bandGood
        self.bandConsistency = bandConsistency
        self.bandScores = bandScores
        self.bandBadFractions = bandBadFractions
        self.long = long
    }
}

/// 多带一致性校验结果（compareFrames 决策与 T21 合成帧断言共用）。
/// 思路来源（只借鉴、未复制代码）：zSnap（MIT）的「上一帧底部横带在新帧定位 + 多横带一致性校验」
/// 与 ScrollSnap（MIT）的「多区域重叠匹配」。本实现把候选位移的重叠区沿滚动轴切成 3/5 个带逐带核对。
struct CaptureMultiBandCheck {
    let passed: Bool
    let totalBands: Int
    let goodBands: Int
    let overall: Double
    let bandMeans: [Double]
    let bandBadFractions: [Double]

    init(passed: Bool, totalBands: Int, goodBands: Int, overall: Double,
         bandMeans: [Double], bandBadFractions: [Double]) {
        self.passed = passed
        self.totalBands = totalBands
        self.goodBands = goodBands
        self.overall = overall
        self.bandMeans = bandMeans
        self.bandBadFractions = bandBadFractions
    }

    /// 通过带数 / 总带数（0~1）。
    var consistency: Double {
        return totalBands > 0 ? Double(goodBands) / Double(totalBands) : 0
    }
}

/// 手动长截图拼接的纯决策结果（供真实流程与合成帧自检共用）。
struct LongStitchPlan {
    let kind: String        // append | review | tooFast | aboveTop
    let offset: Int         // 对齐后的 offset（已按 0 夹取）
    let appendStart: Int    // 要追加的条带在当前帧内的起始像素（沿滚动轴）
    let appendLength: Int   // 追加长度（像素）
    let newTotalLength: Int
    let newLastOffset: Int
}

enum CaptureUtil {

    static func screenRefs() -> [CaptureScreenRef] {
        var out: [CaptureScreenRef] = []
        for s in NSScreen.screens {
            guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            out.append(CaptureScreenRef(id: n.uint32Value, frame: s.frame, scale: s.backingScaleFactor))
        }
        return out
    }

    static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func dataURL(fromPNG png: Data) -> String {
        return "data:image/png;base64," + png.base64EncodedString()
    }

    static func cgImage(from data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
    }

    static func cgImage(fromFile path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
    }

    static func decodeBase64Image(_ raw: String) -> CGImage? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "base64,") { s = String(s[r.upperBound...]) }
        guard let data = Data(base64Encoded: s, options: [.ignoreUnknownCharacters]) else { return nil }
        return cgImage(from: data)
    }

    static func thumbJPEG(from image: CGImage, maxSize: CGFloat = 360) -> Data? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0 else { return nil }
        let ratio = min(1.0, maxSize / max(w, h))
        let tw = max(1, Int(round(w * ratio)))
        let th = max(1, Int(round(h * ratio)))
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let scaled = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: scaled)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])
    }

    // MARK: 屏幕截取

    /// 截取一块屏幕的完整像素画面（Retina 下为物理像素）。
    static func captureDisplay(_ ref: CaptureScreenRef) -> CGImage? {
        return CGDisplayCreateImage(ref.id)
    }

    /// 触发瞬间冻结各屏画面（在隐藏本 App 窗口之前调用 → 画面里包含启动台、日历、编辑器等本 App 自己的界面）。
    /// 只用于单张区域/整屏截图；长截图要滚动，仍走实时逐帧，不受影响。
    static func captureAllDisplays(refs: [CaptureScreenRef]) -> [CGDirectDisplayID: CGImage] {
        var out: [CGDirectDisplayID: CGImage] = [:]
        for ref in refs {
            if let img = CGDisplayCreateImage(ref.id) { out[ref.id] = img }
        }
        return out
    }

    /// 按 Cocoa 全局坐标（左下原点，points）截取选区；逐屏截取后按各自 Retina 比例拼到同一张图。
    /// frozen 非空时从触发瞬间冻结的画面里裁（单张截图 = 冻结当前界面，包含流光拾账自己的启动台/日历）。
    /// 返回 nil 表示未取得画面（无权限 / 屏幕不可用）。
    static func captureRegion(cocoaRect: NSRect, refs: [CaptureScreenRef], frozen: [CGDirectDisplayID: CGImage]? = nil) -> CGImage? {
        guard cocoaRect.width > 0.5, cocoaRect.height > 0.5 else { return nil }
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let cgRect = CGRect(x: cocoaRect.minX, y: primaryHeight - cocoaRect.maxY,
                            width: cocoaRect.width, height: cocoaRect.height)
        struct Tile {
            let image: CGImage
            let inter: CGRect
        }
        var tiles: [Tile] = []
        var bestArea: CGFloat = 0
        var outScale: CGFloat = 1

        for ref in refs {
            let bounds = CGDisplayBounds(ref.id)   // 全局左上原点（points）
            let inter = cgRect.intersection(bounds)
            guard inter.width > 0.5, inter.height > 0.5 else { continue }
            guard let full = frozen?[ref.id] ?? CGDisplayCreateImage(ref.id) else { return nil }
            let scale = CGFloat(full.width) / max(bounds.width, 1)
            let pxX = Int(round((inter.minX - bounds.minX) * scale))
            let pxY = Int(round((inter.minY - bounds.minY) * scale))
            let pxW = max(1, Int(round(inter.width * scale)))
            let pxH = max(1, Int(round(inter.height * scale)))
            let fullRect = CGRect(x: 0, y: 0, width: full.width, height: full.height)
            let cropRect = CGRect(x: pxX, y: pxY, width: pxW, height: pxH).intersection(fullRect)
            guard cropRect.width >= 1, cropRect.height >= 1,
                  let cropped = full.cropping(to: cropRect) else { continue }
            tiles.append(Tile(image: cropped, inter: inter))
            let area = inter.width * inter.height
            if area > bestArea {
                bestArea = area
                outScale = scale
            }
        }
        guard !tiles.isEmpty else { return nil }
        let outW = max(1, Int(round(cgRect.width * outScale)))
        let outH = max(1, Int(round(cgRect.height * outScale)))
        guard outW * outH <= 120_000_000 else { return nil }
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        for t in tiles {
            let dx = (t.inter.minX - cgRect.minX) * outScale
            let dy = (t.inter.minY - cgRect.minY) * outScale
            let dw = t.inter.width * outScale
            let dh = t.inter.height * outScale
            let dest = CGRect(x: dx, y: CGFloat(outH) - dy - dh, width: dw, height: dh)
            ctx.draw(t.image, in: dest)
        }
        return ctx.makeImage()
    }

    /// 把一帧拷贝成独立小位图（w×h 新 CGContext 画一遍）。cropping 出来的 CGImage 可能共享整屏大图内存，
    /// 手动 20fps 连续抓帧队列若长期持有这种帧会把整屏 buffer 一起拖住；拷贝后每帧只占 w×h×4 字节。
    static func isolatedBitmap(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w > 0, h > 0, w * h <= 60_000_000 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 抓帧隔离拷贝 + 内容指纹（P1-10）：FNV-1a 64 位，对隔离后的 RGBA 位图按 32 位字逐字哈希。
    /// 只用于判定「与队尾已是同一内容」的纯重复帧（逐字节相同才视为重复 → 跳过不会丢内容），在抓帧队列上算，
    /// 不占主线程；2.5MB 小选区约 1–2ms。哈希碰撞概率 2^-64，仅影响「多放一帧重复帧」，不影响正确性。
    static func isolatedBitmapFingerprinted(_ img: CGImage) -> (image: CGImage, signature: UInt64)? {
        let w = img.width, h = img.height
        guard w > 0, h > 0, w * h <= 60_000_000 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = ctx.makeImage() else { return nil }
        var hash: UInt64 = 0xcbf29ce484222325
        if let base = ctx.data {
            let n = w * h * 4
            let words = n / 4
            let p = base.assumingMemoryBound(to: UInt32.self)
            for i in 0..<words {
                hash ^= UInt64(p[i])
                hash = hash &* 0x100000001b3
            }
        }
        return (image, hash)
    }

    /// P1-10：手动高频队列的保留策略（纯函数，可自检断言）。byteSizes = 现有队列逐帧字节数（旧→新），
    /// 追加 newBytes 后：超过 maxFrames 或超过 maxBytes 的部分从最旧丢弃；至少保留最新 1 帧（内存有界但不清空）。
    /// 纯重复帧在入队前就用指纹判掉（不占队列、不计丢弃），不在此函数里。
    static func pendingDropCount(byteSizes: [Int], newBytes: Int, maxFrames: Int, maxBytes: Int) -> Int {
        guard maxFrames >= 1, maxBytes > 0 else { return max(0, byteSizes.count) }
        var sizes = byteSizes
        sizes.append(max(0, newBytes))
        var drop = max(0, sizes.count - maxFrames)
        var total = 0
        for i in drop..<sizes.count { total += sizes[i] }
        while total > maxBytes && sizes.count - drop > 1 {
            total -= sizes[drop]
            drop += 1
        }
        return drop
    }

    // MARK: 长截图：帧比较与拼接

    static func rgba(_ img: CGImage) -> CaptureRGBA? {
        let w = img.width, h = img.height
        guard w > 0, h > 0, w * h <= 60_000_000 else { return nil }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        var ok = false
        data.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            ok = true
        }
        guard ok else { return nil }
        return CaptureRGBA(data: data, width: w, height: h, bytesPerRow: w * 4)
    }

    /// 整帧采样平均差（0~255）。
    private static func wholeMeanDiff(_ a: CaptureRGBA, _ b: CaptureRGBA) -> Double {
        let W = a.width, H = a.height
        let cols = 40, rows = 40
        var sum = 0.0, n = 0
        for r in 0..<rows {
            let y = Int(Double(H - 1) * Double(r) / Double(rows - 1))
            for c in 0..<cols {
                let x = Int(Double(W - 1) * Double(c) / Double(cols - 1))
                let p = y * a.bytesPerRow + x * 4
                sum += abs(Double(a.data[p]) - Double(b.data[p]))
                sum += abs(Double(a.data[p + 1]) - Double(b.data[p + 1]))
                sum += abs(Double(a.data[p + 2]) - Double(b.data[p + 2]))
                n += 3
            }
        }
        return n > 0 ? sum / Double(n) : 0
    }

    private static func overlapScore(_ a: CaptureRGBA, _ b: CaptureRGBA, vertical: Bool, k: Int, reverse: Bool = false) -> Double {
        let W = a.width, H = a.height
        if k <= 0 { return 999 }
        let samples = 20, cols = 24
        var sum = 0.0, n = 0
        for i in 0..<samples {
            let t = Double(i) / Double(max(1, samples - 1))
            if vertical {
                let j = Int(Double(k - 1) * t)
                // reverse=false：prev 底部 k ↔ next 顶部 k（向下滚动）；reverse=true：prev 顶部 k ↔ next 底部 k（向上滚动）。
                let yPrev = reverse ? j : (H - k + j)
                let yNext = reverse ? (H - k + j) : j
                for c in 0..<cols {
                    let x = Int(Double(W - 1) * Double(c) / Double(max(1, cols - 1)))
                    let p = yPrev * a.bytesPerRow + x * 4
                    let q = yNext * b.bytesPerRow + x * 4
                    sum += abs(Double(a.data[p]) - Double(b.data[q]))
                    sum += abs(Double(a.data[p + 1]) - Double(b.data[q + 1]))
                    sum += abs(Double(a.data[p + 2]) - Double(b.data[q + 2]))
                    n += 3
                }
            } else {
                let j = Int(Double(k - 1) * t)
                let xPrev = reverse ? j : (W - k + j)
                let xNext = reverse ? (W - k + j) : j
                for r in 0..<cols {
                    let y = Int(Double(H - 1) * Double(r) / Double(max(1, cols - 1)))
                    let p = y * a.bytesPerRow + xPrev * 4
                    let q = y * b.bytesPerRow + xNext * 4
                    sum += abs(Double(a.data[p]) - Double(b.data[q]))
                    sum += abs(Double(a.data[p + 1]) - Double(b.data[q + 1]))
                    sum += abs(Double(a.data[p + 2]) - Double(b.data[q + 2]))
                    n += 3
                }
            }
        }
        return n > 0 ? sum / Double(n) : 999
    }

    // 多带一致性校验参数：重叠 ≥100px 切 5 带，否则切 3 带；单带允许最多 1 个离群带
    // （例如滚动时保持不动的顶栏 / 局部动画），其余带必须整体均值与明显失配占比都达标。
    private static let bandLongCount = 5
    private static let bandShortCount = 3
    private static let bandLongThreshold = 100
    private static let bandGoodMean = 16.0
    private static let bandGoodBadFraction = 0.04
    private static let bandBadPixelDelta = 32

    /// 逐带核对一个候选位移（delta 有符号）：返回各带均值、明显失配像素占比与通过带数。
    /// 纵向取横带、横向取竖带，几何映射与 overlapScore 一致（delta>0：prev[d+j] ↔ next[j]；
    /// delta<0：prev[j] ↔ next[|d|+j]）。
    private static func bandCheckRGBA(_ a: CaptureRGBA, _ b: CaptureRGBA, vertical: Bool, delta: Int) -> CaptureMultiBandCheck {
        let W = a.width, H = a.height
        let length = vertical ? H : W
        let k = length - abs(delta)
        let fail = CaptureMultiBandCheck(passed: false, totalBands: 0, goodBands: 0, overall: 999,
                                         bandMeans: [], bandBadFractions: [])
        guard k >= 12, b.width == W, b.height == H else { return fail }
        let bands = k >= bandLongThreshold ? bandLongCount : bandShortCount
        let prevStart = max(delta, 0)
        let nextStart = max(-delta, 0)
        let crossSamples = 16, axisSamples = 6
        var means: [Double] = []
        var bads: [Double] = []
        var good = 0
        for band in 0..<bands {
            let lo = band * k / bands
            let hi = (band + 1) * k / bands   // 不含 hi，lo < hi
            var sum = 0.0, bad = 0, n = 0
            for s in 0..<axisSamples {
                let j = lo + (hi - lo - 1) * s / (axisSamples - 1)
                for c in 0..<crossSamples {
                    let cross = Int(Double((vertical ? W : H) - 1) * Double(c) / Double(crossSamples - 1))
                    let pa: Int
                    let pb: Int
                    if vertical {
                        pa = (prevStart + j) * a.bytesPerRow + cross * 4
                        pb = (nextStart + j) * b.bytesPerRow + cross * 4
                    } else {
                        pa = cross * a.bytesPerRow + (prevStart + j) * 4
                        pb = cross * b.bytesPerRow + (nextStart + j) * 4
                    }
                    let dr = abs(Int(a.data[pa]) - Int(b.data[pb]))
                    let dg = abs(Int(a.data[pa + 1]) - Int(b.data[pb + 1]))
                    let db = abs(Int(a.data[pa + 2]) - Int(b.data[pb + 2]))
                    sum += Double(dr + dg + db)
                    if max(dr, dg, db) > bandBadPixelDelta { bad += 1 }
                    n += 1
                }
            }
            let mean = n > 0 ? sum / Double(n * 3) : 999
            let badFraction = n > 0 ? Double(bad) / Double(n) : 1
            means.append(mean)
            bads.append(badFraction)
            if mean <= bandGoodMean && badFraction <= bandGoodBadFraction { good += 1 }
        }
        let overall = overlapScore(a, b, vertical: vertical, k: k, reverse: delta < 0)
        return CaptureMultiBandCheck(passed: good >= bands - 1, totalBands: bands, goodBands: good,
                                     overall: overall, bandMeans: means, bandBadFractions: bads)
    }

    /// 公开的多带一致性校验入口（合成帧自检可直接断言某一候选位移是否通过多带核对）。
    /// 自研实现：借鉴 zSnap / ScrollSnap 的多带/多区域一致性思路，未复制其代码。
    static func multiBandCheck(prev: CGImage, next: CGImage, vertical: Bool, delta: Int) -> CaptureMultiBandCheck {
        guard prev.width == next.width, prev.height == next.height,
              let a = rgba(prev), let b = rgba(next) else {
            return CaptureMultiBandCheck(passed: false, totalBands: 0, goodBands: 0, overall: 999,
                                         bandMeans: [], bandBadFractions: [])
        }
        return bandCheckRGBA(a, b, vertical: vertical, delta: delta)
    }

    /// 比较前后两帧（手动长截图）：
    /// 先走 Apple Vision 的平移估计（ScrollSnap 的同类做法：Vision 提位移 + 像素误差校验，
    /// 对文本抗锯齿、选区里混有静止区域更稳）；校验不通过再退回下方的逐像素搜索。
    /// - identical：画面基本没变（没有滚动）
    /// - overlap：找到可信重叠，并给出有向位移 delta（下滚 +、上滚 −；横向右为正、左为负）
    /// - none：找不到可信重叠（滚太快/内容已到头/真的接不上）
    /// 沿轴逐像素搜索两个方向（避免粗采样跳过真正对齐位置）；候选位移再做「多带一致性校验」：
    /// 沿滚动轴把重叠区切成 5 带（重叠 <100px 时 3 带），逐带核对 prev[d+j] ↔ next[j] 是否同样成立，
    /// 单带要求均值 ≤16 且明显失配像素（任一通道差 >32）占比 ≤4%，最多允许 1 个离群带。
    /// 命中候选里取整体分最低组（+0.25 容差），优先重叠足够长的候选，再用 lastDelta 连续性先验消歧，
    /// 无先验或仍并列时取位移更小者（宁可回看/等待，不误跳）。
    static func compareFrames(prev: CGImage, next: CGImage, vertical: Bool, preferDelta: Int? = nil) -> CaptureCompare {
        guard prev.width == next.width, prev.height == next.height,
              let a = rgba(prev), let b = rgba(next) else {
            return CaptureCompare(kind: "none", overlap: 0, delta: 0, score: 999)
        }
        let W = a.width, H = a.height
        if wholeMeanDiff(a, b) < 1.2 {
            return CaptureCompare(kind: "identical", overlap: 0, delta: 0, score: 0)
        }
        let length = vertical ? H : W
        let minK = 12
        // 慢滚也要能匹配：重叠至少 minK(12px)，位移下限从 4% 降到 1.5%（最小 8px），
        // 否则触控板极慢的 10px 级滚动会被判成“没接上”。
        let minAdvance = max(8, Int(Double(length) * 0.015))
        let maxK = length - minAdvance
        guard maxK > minK else { return CaptureCompare(kind: "none", overlap: 0, delta: 0, score: 999) }
        // --- Apple Vision 平移估计兜底（ScrollSnap 同类做法：Vision 提位移 + 像素误差校验）---
        // 只在下面逐像素搜索 + 多带校验判为“接不上”时采用，避免改变合成帧自检
        // （周期纹理、微动动画、连续性先验）的既有语义。
        // VNTranslationalImageRegistrationRequest(targeted: prev) 对 current 求解，alignmentTransform
        // 把 current 坐标平移到 prev：prev = current + (tx, ty)。与 delta 约定一致（向下/向右为正）。
        let visionFallback: () -> CaptureCompare? = {
            let vReq = VNTranslationalImageRegistrationRequest(targetedCGImage: prev)
            let vHandler = VNImageRequestHandler(cgImage: next, options: [:])
            do { try vHandler.perform([vReq]) } catch { return nil }
            guard let obs = vReq.results?.first as? VNImageTranslationAlignmentObservation else { return nil }
            let tf = obs.alignmentTransform
            guard tf.tx.isFinite, tf.ty.isFinite else { return nil }
            let dx = Int(tf.tx.rounded()), dy = Int(tf.ty.rounded())
            let off = vertical ? dy : dx
            let cross = vertical ? dx : dy
            guard abs(cross) <= 3, abs(off) >= minAdvance, abs(off) <= length - minK else { return nil }
            let k = length - abs(off)
            let sd = overlapScore(a, b, vertical: vertical, k: k, reverse: off < 0)
            guard sd <= 6.0 else { return nil }
            return CaptureCompare(kind: "overlap", overlap: k, delta: off, score: sd)
        }
        // P1-4：主搜索阈值与 Vision 兜底统一为 6.0（45/49 号：17:46 的 score=14.51 必须被拒，6–12 之间也不能放行）。
        let threshold = 6.0
        var bestDown = Double.greatestFiniteMagnitude, bestUp = Double.greatestFiniteMagnitude
        // 保留所有可信候选（同分多解）：重复行/周期纹理页面会有多个分数相同的位移。
        var candidates: [(delta: Int, score: Double)] = []
        var k = maxK
        while k >= minK {
            let sd = overlapScore(a, b, vertical: vertical, k: k)
            if sd < bestDown { bestDown = sd }
            if sd <= threshold { candidates.append((delta: length - k, score: sd)) }
            let su = overlapScore(a, b, vertical: vertical, k: k, reverse: true)
            if su < bestUp { bestUp = su }
            if su <= threshold { candidates.append((delta: -(length - k), score: su)) }
            k -= 1
        }
        guard bestDown <= threshold || bestUp <= threshold, !candidates.isEmpty else {
            if let v = visionFallback() { return v }
            return CaptureCompare(kind: "none", overlap: 0, delta: 0, score: min(bestDown, bestUp))
        }
        // 多带一致性校验：按整体分从低到高验证候选；一旦有候选通过，只再验证落在「已通过最低分 +0.25」
        // 内的候选。整体均值低但各带不一致（局部动画/噪声/粘连区域）的候选被拒绝，避免误配。
        candidates.sort {
            if $0.score != $1.score { return $0.score < $1.score }
            if abs($0.delta) != abs($1.delta) { return abs($0.delta) < abs($1.delta) }
            return $0.delta < $1.delta
        }
        struct Validated {
            let delta: Int
            let score: Double
            let overlap: Int
            let good: Int
            let bands: Int
            let means: [Double]
            let bads: [Double]
        }
        var validated: [Validated] = []
        var validatedBest = Double.greatestFiniteMagnitude
        for c in candidates {
            if !validated.isEmpty && c.score > validatedBest + 0.25 { break }
            let mb = bandCheckRGBA(a, b, vertical: vertical, delta: c.delta)
            if mb.passed {
                validated.append(Validated(delta: c.delta, score: c.score, overlap: length - abs(c.delta),
                                           good: mb.goodBands, bands: mb.totalBands,
                                           means: mb.bandMeans, bads: mb.bandBadFractions))
                if c.score < validatedBest { validatedBest = c.score }
            }
        }
        guard !validated.isEmpty else {
            if let v = visionFallback() { return v }
            return CaptureCompare(kind: "none", overlap: 0, delta: 0, score: min(bestDown, bestUp))
        }
        let minValidated = validated.map { $0.score }.min() ?? validatedBest
        let near = validated.filter { $0.score <= minValidated + 0.25 }
        // 证据量：优先重叠足够长的候选（重叠 ≥ 帧长 1/5 且 ≥24px），避免只有十几像素重叠的周期伪命中
        // 在方向翻转/加速时压过真实位移；没有长重叠候选时才退到短重叠候选（滚得很快但仍接得上）。
        let strongMinOverlap = max(24, length / 5)
        let strong = near.filter { $0.overlap >= strongMinOverlap }
        let pool = strong.isEmpty ? near : strong
        // 连续性先验：滚动是连续动作。若上一有效位移已知，同分候选里选最接近上一位移的，
        // 避免周期纹理下选到“更小位移”而漏行/错位；反转/加速若被多带确认成了唯一（或更强）候选，
        // 它会直接留在 pool 里，prior 只在多个都被多带确认的候选之间做平手裁决，卡不住方向翻转。
        var chosen = pool[0]
        for c in pool.dropFirst() {
            let dd1 = preferDelta.map { abs(c.delta - $0) } ?? 0
            let dd0 = preferDelta.map { abs(chosen.delta - $0) } ?? 0
            if dd1 < dd0 || (dd1 == dd0 && (abs(c.delta) < abs(chosen.delta) ||
                                            (abs(c.delta) == abs(chosen.delta) &&
                                             (c.score < chosen.score ||
                                              (c.score == chosen.score && c.delta < chosen.delta))))) {
                chosen = c
            }
        }
        let consistency = chosen.bands > 0 ? Double(chosen.good) / Double(chosen.bands) : 0
        return CaptureCompare(kind: "overlap", overlap: chosen.overlap, delta: chosen.delta, score: chosen.score,
                              bandCount: chosen.bands, bandGood: chosen.good, bandConsistency: consistency,
                              bandScores: chosen.means, bandBadFractions: chosen.bads)
    }

    /// 手动长截图拼接决策（纯函数；纵向/横向同一套，长度单位是像素）。
    /// offset = lastOffset + delta（向下/向右为正）。规则：
    /// · offset < 0：按 0 对齐（滚过顶部/最左），不重复追加；
    /// · offset ≥ totalLength：滚太快，中间有内容没拍到 → 不追加、不更新 lastOffset；
    /// · offset + frameLength ≤ totalLength：完全落在已拼范围内（回看）→ 不追加，只更新 lastOffset；
    /// · 0 ≤ offset < totalLength < offset + frameLength：只追加超出当前底部的部分。
    static func planLongStitch(delta: Int, frameLength: Int, totalLength: Int, lastOffset: Int) -> LongStitchPlan {
        var offset = lastOffset + delta
        if offset < 0 {
            // 滚到「已拼画布顶部」以上（起始位置不在页顶时可能发生）：真实内容在画布上方，
            // 不能夹成 0 后当作回看并移动锚点（否则之后的下滚会与已拼内容重叠/错位）。
            return LongStitchPlan(kind: "aboveTop", offset: offset, appendStart: 0, appendLength: 0,
                                  newTotalLength: totalLength, newLastOffset: lastOffset)
        }
        if offset >= totalLength {
            return LongStitchPlan(kind: "tooFast", offset: offset, appendStart: 0, appendLength: 0,
                                  newTotalLength: totalLength, newLastOffset: lastOffset)
        }
        if offset + frameLength <= totalLength {
            return LongStitchPlan(kind: "review", offset: offset, appendStart: 0, appendLength: 0,
                                  newTotalLength: totalLength, newLastOffset: offset)
        }
        let start = totalLength - offset
        let len = (offset + frameLength) - totalLength
        guard start >= 0, len > 0, start + len <= frameLength else {
            return LongStitchPlan(kind: "tooFast", offset: offset, appendStart: 0, appendLength: 0,
                                  newTotalLength: totalLength, newLastOffset: lastOffset)
        }
        return LongStitchPlan(kind: "append", offset: offset, appendStart: start, appendLength: len,
                              newTotalLength: totalLength + len, newLastOffset: offset)
    }

    static func composeStitch(strips: [CGImage], vertical: Bool) -> CGImage? {
        guard let first = strips.first else { return nil }
        if vertical {
            let w = first.width
            var totalH = 0
            for s in strips { totalH += s.height }
            guard w > 0, totalH > 0, w * totalH <= 150_000_000 else { return nil }
            guard let ctx = CGContext(data: nil, width: w, height: totalH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            var y = 0
            for s in strips {
                ctx.draw(s, in: CGRect(x: 0, y: CGFloat(totalH - y - s.height), width: CGFloat(w), height: CGFloat(s.height)))
                y += s.height
            }
            return ctx.makeImage()
        } else {
            let h = first.height
            var totalW = 0
            for s in strips { totalW += s.width }
            guard h > 0, totalW > 0, h * totalW <= 150_000_000 else { return nil }
            guard let ctx = CGContext(data: nil, width: totalW, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            var x = 0
            for s in strips {
                ctx.draw(s, in: CGRect(x: CGFloat(x), y: 0, width: CGFloat(s.width), height: CGFloat(h)))
                x += s.width
            }
            return ctx.makeImage()
        }
    }
}

// MARK: - 选区覆盖层

final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }
}

final class CaptureOverlayView: NSView {
    weak var controller: CaptureOverlayController?
    var screenFrame: NSRect = .zero
    /// 该屏在触发瞬间冻结的画面（含本 App 自己的窗口界面）。
    var frozenBackground: CGImage?

    override var isOpaque: Bool { return false }
    override var acceptsFirstResponder: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        controller?.mouseDown(at: NSEvent.mouseLocation)
    }
    override func mouseDragged(with event: NSEvent) {
        controller?.mouseDragged(to: NSEvent.mouseLocation)
    }
    override func mouseUp(with event: NSEvent) {
        controller?.mouseUp(at: NSEvent.mouseLocation)
    }
    override func rightMouseDown(with event: NSEvent) {
        controller?.cancel()
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { controller?.cancel() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) {
        controller?.cancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        let settled = controller?.settled ?? false
        ctx.saveGState()
        if let bg = frozenBackground {
            // 触发瞬间的冻结画面（含本 App 自己当时打开的启动台/日历等窗口）铺底，再压暗
            NSImage(cgImage: bg, size: NSSize(width: bg.width, height: bg.height)).draw(in: b)
        }
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.34).cgColor)
        ctx.fill(b)

        let sel = controller?.selection ?? .zero
        if sel.width > 0.5, sel.height > 0.5 {
            let inter = sel.intersection(screenFrame)
            if inter.width > 0, inter.height > 0 {
                let local = NSRect(x: inter.minX - screenFrame.minX,
                                   y: inter.minY - screenFrame.minY,
                                   width: inter.width, height: inter.height)
                if let frozen = controller?.frozenImage {
                    // 选区松手后显示定格画面：与即将出现的就地编辑器底图同图同位，
                    // 即使后面的页面在动，交接前后的屏幕像素也完全一致。
                    frozen.draw(in: local, from: .zero, operation: .sourceOver, fraction: 1.0)
                } else if let bg = frozenBackground {
                    // 选区位置按原亮度重画冻结画面（不压暗）
                    ctx.saveGState()
                    NSBezierPath(rect: local).addClip()
                    NSImage(cgImage: bg, size: NSSize(width: bg.width, height: bg.height)).draw(in: b)
                    ctx.restoreGState()
                } else {
                    ctx.setBlendMode(.clear)
                    ctx.fill(local)
                    ctx.setBlendMode(.normal)
                }
                if !settled {
                    ctx.setStrokeColor(NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.97, alpha: 1).cgColor)
                    ctx.setLineWidth(2)
                    ctx.stroke(local.insetBy(dx: 1, dy: 1))
                    // 四个角的小方块
                    let hs: CGFloat = 6
                    ctx.setFillColor(NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.97, alpha: 1).cgColor)
                    let corners = [
                        NSPoint(x: inter.minX - screenFrame.minX, y: inter.minY - screenFrame.minY),
                        NSPoint(x: inter.maxX - screenFrame.minX, y: inter.minY - screenFrame.minY),
                        NSPoint(x: inter.minX - screenFrame.minX, y: inter.maxY - screenFrame.minY),
                        NSPoint(x: inter.maxX - screenFrame.minX, y: inter.maxY - screenFrame.minY)
                    ]
                    for c in corners {
                        ctx.fill(CGRect(x: c.x - hs / 2, y: c.y - hs / 2, width: hs, height: hs))
                    }
                }
            }
        }
        ctx.restoreGState()

        // 顶部提示条
        let hint = controller?.hint ?? ""
        if !hint.isEmpty && !settled {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            let ts = (hint as NSString).size(withAttributes: attrs)
            let padX: CGFloat = 16, padY: CGFloat = 9
            let bar = NSRect(x: round((b.width - ts.width) / 2) - padX,
                             y: b.height - 68 - ts.height,
                             width: ts.width + padX * 2,
                             height: ts.height + padY * 2)
            let path = NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2)
            NSColor(calibratedWhite: 0.08, alpha: 0.86).setFill()
            path.fill()
            (hint as NSString).draw(at: NSPoint(x: bar.minX + padX, y: bar.minY + padY), withAttributes: attrs)
        }

        // 选区尺寸提示
        if !settled, sel.width > 0.5, sel.height > 0.5 {
            let anchor = NSPoint(x: sel.minX - screenFrame.minX, y: sel.maxY - screenFrame.minY)
            if anchor.x >= -60, anchor.x <= b.width + 60, anchor.y >= -10, anchor.y <= b.height + 60 {
                let (pw, ph) = controller?.pixelSize(sel) ?? (Int(sel.width), Int(sel.height))
                let text = "\(pw) × \(ph)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.white
                ]
                let ts = (text as NSString).size(withAttributes: attrs)
                var x = anchor.x
                var y = anchor.y + 8
                if x + ts.width + 16 > b.width { x = b.width - ts.width - 18 }
                if x < 4 { x = 4 }
                if y + ts.height + 8 > b.height { y = b.height - ts.height - 10 }
                let rect = NSRect(x: x, y: y, width: ts.width + 14, height: ts.height + 8)
                let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
                NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.97, alpha: 0.95).setFill()
                path.fill()
                (text as NSString).draw(at: NSPoint(x: rect.minX + 7, y: rect.minY + 4), withAttributes: attrs)
            }
        }
    }
}

final class CaptureOverlayController {
    private var windows: [CaptureOverlayWindow] = []
    private var views: [CaptureOverlayView] = []
    private(set) var active = false
    private(set) var selection: NSRect = .zero
    private var startPoint: NSPoint = .zero
    private(set) var dragging = false
    var hint: String = ""
    var longMode = false
    /// 区域截图松手后保持覆盖层画面（不先收起），等新的就地编辑器接上后再收：
    /// 用户松手那一刻屏幕是什么样，编辑器出现前的每一帧就还是什么样。
    var holdAfterSelection = false
    /// true = 选区已确认，只画「选区外压暗 + 选区画面」，不再画边框/提示条/尺寸标签（避免被截进图里）。
    private(set) var settled = false
    /// 选区定格图（CGImage）：与就地编辑器底图同图同位。
    private(set) var frozenImage: NSImage?
    /// 触发瞬间各屏的冻结画面（含本 App 自己的窗口），由 startRegionCapture 在隐藏窗口前抓取后传入。
    var frozenDisplays: [CGDirectDisplayID: CGImage] = [:]
    private var onDone: ((NSRect?) -> Void)?
    private var escGlobalMonitor: Any?
    private var savedActivationPolicy: NSApplication.ActivationPolicy?
    /// 触发选区前的前台 App：长截图选区确认后要把激活权还给它，否则（12:19 起的 accessory+activate 改动）
    /// 本 App 变成 active，滚动全局监听收不到用户在别的 App 窗口里的滚动 → 长截图停在第一帧不再加帧。
    private var prevFrontmostApp: NSRunningApplication?

    /// 选区确认后切到交接画面：去掉边框/提示条/尺寸标签，只留与编辑器底图一致的压暗 + 选区。
    func settleForHandoff() {
        settled = true
        for w in windows { w.ignoresMouseEvents = true }
        refresh()
    }

    /// 截到图后把选区换成定格画面，直到编辑器窗口已在原位显示（先新后旧）。
    func freezeSelection(_ image: CGImage) {
        frozenImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        refresh()
    }

    func show(hint: String, longMode: Bool, onDone: @escaping (NSRect?) -> Void) {
        self.hint = hint
        self.longMode = longMode
        self.onDone = onDone
        self.active = true
        self.selection = .zero
        self.dragging = false
        // 2026-12-31（实录复测后改）：必须**先**降级为 accessory 并激活（在当前 Space 生效），**再**创建/前置窗口；
        // 若先建窗再激活，窗口已被系统归到 App 起始桌面 Space（实测：退出全屏后才看到遮罩）。
        let prevPolicy = NSApp.activationPolicy()
        if prevPolicy != .accessory { savedActivationPolicy = prevPolicy; _ = NSApp.setActivationPolicy(.accessory) }
        if prevFrontmostApp == nil, let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            prevFrontmostApp = app
        }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        let screens = NSScreen.screens
        for screen in screens {
            let w = CaptureOverlayWindow(contentRect: screen.frame, styleMask: [.borderless],
                                         backing: .buffered, defer: false, screen: screen)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.ignoresMouseEvents = false
            w.isMovable = false
            w.setFrame(screen.frame, display: true)
            let v = CaptureOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.controller = self
            v.screenFrame = screen.frame
            if let sid = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                v.frozenBackground = frozenDisplays[sid]
            }
            v.autoresizingMask = [.width, .height]
            v.wantsLayer = true
            w.contentView = v
            w.orderFrontRegardless()
            windows.append(w)
            views.append(v)
        }
        let mouse = NSEvent.mouseLocation
        if let idx = screens.firstIndex(where: { $0.frame.contains(mouse) }) {
            windows[idx].makeKey()
        } else if let first = windows.first {
            first.makeKey()
        }
        if escGlobalMonitor == nil {
            escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] ev in
                if ev.keyCode == 53 { DispatchQueue.main.async { self?.cancel() } }
            }
        }
        refresh()
    }

    func pixelSize(_ rect: NSRect) -> (Int, Int) {
        var bestArea: CGFloat = 0
        var scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 1
        for s in NSScreen.screens {
            let inter = s.frame.intersection(rect)
            let a = inter.width * inter.height
            if a > bestArea {
                bestArea = a
                scale = s.backingScaleFactor
            }
        }
        return (Int(round(rect.width * scale)), Int(round(rect.height * scale)))
    }

    private func allScreensRect() -> NSRect {
        var u: NSRect? = nil
        for sc in NSScreen.screens { u = (u == nil) ? sc.frame : u!.union(sc.frame) }
        return u ?? .zero
    }

    func mouseDown(at p: NSPoint) {
        guard active else { return }
        startPoint = p
        selection = NSRect(x: p.x, y: p.y, width: 0, height: 0)
        dragging = true
        refresh()
    }

    func mouseDragged(to p: NSPoint) {
        guard active, dragging else { return }
        selection = NSRect(x: min(startPoint.x, p.x), y: min(startPoint.y, p.y),
                           width: abs(p.x - startPoint.x), height: abs(p.y - startPoint.y))
        refresh()
    }

    func mouseUp(at p: NSPoint) {
        guard active, dragging else { return }
        dragging = false
        selection = NSRect(x: min(startPoint.x, p.x), y: min(startPoint.y, p.y),
                           width: abs(p.x - startPoint.x), height: abs(p.y - startPoint.y))
        var union: NSRect? = nil
        for sc in NSScreen.screens { union = union.map { $0.union(sc.frame) } ?? sc.frame }
        let clamped = union?.intersection(selection) ?? .zero
        if clamped.width < 4 || clamped.height < 4 {
            selection = .zero
            refresh()
            return
        }
        selection = clamped
        // 松开鼠标立即截取并交给编辑器：不要停在这里等第二次确认（用户预期「拖完即进编辑」）。
        finish(clamped)
    }

    func cancel() {
        finish(nil)
    }

    private func finish(_ rect: NSRect?) {
        guard active else { return }
        active = false
        dragging = false
        if let m = escGlobalMonitor { NSEvent.removeMonitor(m); escGlobalMonitor = nil }
        if let p = savedActivationPolicy { savedActivationPolicy = nil; _ = NSApp.setActivationPolicy(p) }
        // 长截图选区确认：把激活权还给触发前的前台 App（浏览器/文档），这样用户在它窗口里继续滚动时
        // 我们的全局 scrollWheel 监听还能收到事件、继续抓帧（修复 2026-12-31 15:24 用户实测长截图停在 2 帧的倒退）。
        if rect != nil && longMode, let back = prevFrontmostApp {
            prevFrontmostApp = nil
            DispatchQueue.main.async {
                _ = back.activate(options: [.activateIgnoringOtherApps])
            }
        } else {
            prevFrontmostApp = nil
        }
        if rect != nil && holdAfterSelection {
            // 选区有效：覆盖层先留在原位（不再接收鼠标），由 CaptureModule 在编辑器窗口
            // 已经 onscreen 之后调用 closeHeld() 收起。任何直接收起都会露出一帧桌面 → 「跳一下」。
            for w in windows { w.ignoresMouseEvents = true }
        } else {
            for w in windows { w.orderOut(nil) }
        }
        let cb = onDone
        onDone = nil
        DispatchQueue.main.async { cb?(rect) }
    }

    /// 编辑器窗口已在原位显示后，收起保留的选区覆盖层。
    func closeHeld() {
        for w in windows { w.orderOut(nil) }
        windows = []
        views = []
        frozenImage = nil
    }

    private func refresh() {
        for v in views { v.needsDisplay = true }
    }
}

// MARK: - 贴图小窗

final class CapturePinPanel: NSPanel {
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }
    /// 钉图通常不是 key 窗口时被点：先让面板成为 key 再走系统派发，
    /// 这样 overlay（acceptsFirstMouse 默认 false）上的**第一次**拖动也能直接选中文字；
    /// 空白区仍是原来的「按住拖动窗口 / 双击移除」。
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
    override func keyDown(with event: NSEvent) {
        // Esc：有选中的文字 → 先取消选中，不关钉图；再按 Esc 才关闭。
        // ⌘C：macOS 14+ 复制 Live Text 选中的文字；没有选中时交回系统。
        if let view = contentView as? CapturePinView, view.handlePinKeyDown(event) { return }
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) {
        if let view = contentView as? CapturePinView, view.consumeLiveTextEscape() { return }
        close()
    }
}

/// 钉图 Live Text 的 delegate（macOS 13+）。只做三件事：
/// ① 有选中文字时 Esc 先取消选中并吃掉这次按键（不穿透成关闭钉图）；
/// ② macOS 14+ 有 `selectedText` 时把选中文字写进剪贴板（⌘C）；
/// ③ macOS 14+ 把「钉图操作」子菜单并进 overlay 自己的右键菜单，原有 13 项一项不少。
@available(macOS 13.0, *)
private final class CapturePinLiveTextDelegate: NSObject, ImageAnalysisOverlayViewDelegate {
    weak var pinView: CapturePinView?

    func overlayView(_ overlayView: ImageAnalysisOverlayView, shouldHandleKeyDownEvent event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            if overlayView.hasActiveTextSelection {
                overlayView.resetSelection()
                return true
            }
            return false   // 没有选中 → 放行，CapturePinPanel.keyDown 照旧 Esc 关闭钉图
        }
        if #available(macOS 14.0, *),
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            let text = overlayView.selectedText
            if !text.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                return true
            }
            return false
        }
        return true
    }

    /// macOS 14+：overlay 自带「复制」等项保留在前；把钉图完整右键菜单挂成「钉图操作」子菜单。
    @available(macOS 14.0, *)
    func overlayView(_ overlayView: ImageAnalysisOverlayView, updatedMenuFor menu: NSMenu,
                     for event: NSEvent, at point: CGPoint) -> NSMenu {
        guard let pinView = pinView else { return menu }
        let marker = "capture.pin.actions"
        if !menu.items.contains(where: { ($0.representedObject as? String) == marker }) {
            menu.addItem(.separator())
            let more = NSMenuItem(title: captureL("钉图操作", "Pin Actions"), action: nil, keyEquivalent: "")
            more.representedObject = marker
            more.submenu = pinView.makeMenu()
            menu.addItem(more)
        }
        return menu
    }
}

final class CapturePinView: NSView {
    var image: CGImage {
        didSet {
            syncDisplayImage()
            refreshLiveTextAnalysis()
        }
    }
    var shotId: String = ""
    var shotName: String = ""
    var onCopy: (() -> Void)?
    var onCopyText: (() -> Void)?
    var onExtractText: (() -> Void)?
    var onSave: (() -> Void)?
    var onEdit: (() -> Void)?
    var onHide: (() -> Void)?
    var onDelete: (() -> Void)?
    var onAlpha: ((Int) -> Void)?
    var onLevel: ((Int) -> Void)?
    var onToggleAll: (() -> Void)?
    var allPinsVisibleProvider: (() -> Bool)?
    var pinLevel: Int = 2          // 0 仅当前桌面不置顶 / 1 当前桌面置顶 / 2 所有桌面置顶（默认）
    var pinAlpha: Int = 100         // 透明度百分比（仅本会话/本钉图，新钉图默认 100）

    // MARK: Live Text（macOS 13+）相关存储
    /// 图片本体：真实 NSImageView（overlay 的 `trackingImageView` 需要它）；
    /// 圆角/裁切走图层，高分屏按 CGImage 原像素绘制。
    private let pinImageView = NSImageView()
    /// 细白描边（1pt），取代原来 draw(_:) 里手画的圆角描边。
    private let borderView = NSView()
    /// macOS 13+：VisionKit.ImageAnalysisOverlayView（用 NSView 擦除类型，macOS 12 上不引用该类型）。
    private var liveTextOverlay: NSView?
    /// overlay.delegate 是 weak → 这里强持有。
    private var liveTextDelegate: AnyObject?
    /// 每次图片变化 +1；异步分析回来时比对，过期结果直接丢弃。
    private var liveTextGeneration: Int = 0
    private var liveTextTask: Task<Void, Never>?

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupPinImageView()
        setupLiveTextIfAvailable()
    }
    required init?(coder: NSCoder) { return nil }

    deinit {
        liveTextTask?.cancel()
    }

    override var acceptsFirstResponder: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    // MARK: 显示（NSImageView + 圆角/描边）

    private func setupPinImageView() {
        pinImageView.imageScaling = .scaleAxesIndependently
        pinImageView.imageAlignment = .alignCenter
        pinImageView.isEditable = false
        pinImageView.imageFrameStyle = .none
        pinImageView.wantsLayer = true
        pinImageView.layer?.cornerRadius = 10
        pinImageView.layer?.masksToBounds = true
        pinImageView.layer?.backgroundColor = NSColor.clear.cgColor
        pinImageView.frame = bounds
        pinImageView.autoresizingMask = [.width, .height]
        addSubview(pinImageView)

        borderView.wantsLayer = true
        borderView.layer?.cornerRadius = 10
        borderView.layer?.masksToBounds = true
        borderView.layer?.borderWidth = 1
        borderView.layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.35).cgColor
        borderView.frame = bounds
        borderView.autoresizingMask = [.width, .height]
        addSubview(borderView)
        syncDisplayImage()
    }

    /// 把 CGImage 按当前点尺寸包成 NSImage 给 NSImageView（像素不重采样；retina 由 NSImageView 按 backingScale 绘制）。
    private func syncDisplayImage() {
        let size = bounds.size
        let logical = (size.width > 0 && size.height > 0)
            ? size
            : NSSize(width: CGFloat(image.width), height: CGFloat(image.height))
        pinImageView.image = NSImage(cgImage: image, size: logical)
    }

    override func layout() {
        super.layout()
        pinImageView.frame = bounds
        borderView.frame = bounds
        liveTextOverlay?.frame = bounds
        if #available(macOS 13.0, *), let overlay = liveTextOverlay as? ImageAnalysisOverlayView {
            overlay.setContentsRectNeedsUpdate()
        }
    }

    // MARK: Live Text（macOS 13+，文字可拖动选中/复制；macOS 12 或本机不支持时完全退回原行为）

    /// 本机本次运行能否用 VisionKit Live Text（macOS 13+ 且 ImageAnalyzer 支持）。
    static var isLiveTextSupported: Bool {
        if #available(macOS 13.0, *), ImageAnalyzer.isSupported { return true }
        return false
    }

    private func setupLiveTextIfAvailable() {
        guard #available(macOS 13.0, *), ImageAnalyzer.isSupported else { return }
        let overlay = ImageAnalysisOverlayView(frame: bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.trackingImageView = pinImageView
        // 14+ 用 automaticTextOnly（识别文字/数据，不含图像主体、实况查询），更贴近浮引；13 只有 textSelection。
        if #available(macOS 14.0, *) {
            overlay.preferredInteractionTypes = [.automaticTextOnly]
        } else {
            overlay.preferredInteractionTypes = [.textSelection]
        }
        // 不显示 Live Text 角标/Quick Actions，钉图外观不变（拖动选中文字照旧可用）。
        overlay.setSupplementaryInterfaceHidden(true, animated: false)
        let delegate = CapturePinLiveTextDelegate()
        delegate.pinView = self
        overlay.delegate = delegate
        liveTextDelegate = delegate
        liveTextOverlay = overlay
        addSubview(overlay)
        refreshLiveTextAnalysis()
    }

    /// 对当前图片异步跑 ImageAnalyzer(.text)；失败/无文字静默（不影响钉图）。
    /// 图片变化时取消上一次任务并 +generation，晚到的旧结果丢弃；只弱持有 self/overlay。
    private func refreshLiveTextAnalysis() {
        guard #available(macOS 13.0, *),
              let overlay = liveTextOverlay as? ImageAnalysisOverlayView,
              ImageAnalyzer.isSupported else { return }
        liveTextTask?.cancel()
        liveTextGeneration &+= 1
        let generation = liveTextGeneration
        overlay.resetSelection()
        overlay.analysis = nil          // 分析期间旧的文字命中不保留，避免选中了旧图上的字
        let cgImage = image
        let configuration = ImageAnalyzer.Configuration([.text])
        liveTextTask = Task { [weak self, weak overlay] in
            let analyzer = ImageAnalyzer()
            do {
                let analysis = try await analyzer.analyze(cgImage, orientation: .up, configuration: configuration)
                if Task.isCancelled { return }
                await MainActor.run {
                    guard let self = self, let overlay = overlay else { return }
                    guard self.liveTextGeneration == generation, !Task.isCancelled else { return }
                    overlay.analysis = analysis
                }
            } catch {
                // 未识别到文字/分析失败/被取消：静默，钉图保持原样。
            }
        }
    }

    /// 命中测试（point 是父视图坐标）：
    /// - 指针落在可交互文字/数据上 → 交给 overlay（拖动选中文字；overlay 自带右键复制）；
    /// - 空白/非文字 → 返回本视图（按住拖动窗口、双击移除、原有右键菜单都不变）。
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.contains(local) else { return nil }
        if #available(macOS 13.0, *),
           let overlay = liveTextOverlay as? ImageAnalysisOverlayView, !overlay.isHidden {
            let overlayPoint = overlay.convert(local, from: self)
            if overlay.hasText(at: overlayPoint) || overlay.hasInteractiveItem(at: overlayPoint) {
                return overlay
            }
        }
        return self
    }

    override func keyDown(with event: NSEvent) {
        if handlePinKeyDown(event) { return }
        super.keyDown(with: event)
    }

    /// 钉图键盘（面板或本视图是 key）：Esc 有选中先取消选中；⌘C 复制选中文字
    /// （14+ 用 selectedText，13 走 overlay 的 copy:）。返回 true 表示这次按键已消费。
    func handlePinKeyDown(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { return consumeLiveTextEscape() }
        if event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            return copyLiveTextSelection()
        }
        return false
    }

    /// Esc：overlay 里正有选中文字 → 只取消选中并返回 true（钉图不关）；否则 false（交给窗口关闭）。
    @discardableResult
    func consumeLiveTextEscape() -> Bool {
        guard #available(macOS 13.0, *),
              let overlay = liveTextOverlay as? ImageAnalysisOverlayView,
              overlay.hasActiveTextSelection else { return false }
        overlay.resetSelection()
        return true
    }

    /// 复制 Live Text 当前选中的文字：macOS 14+ 直接读 selectedText 写 NSPasteboard.string；
    /// macOS 13 没有 selectedText，尝试让 overlay 执行标准 copy:（失败则交回系统右键菜单）。
    @discardableResult
    func copyLiveTextSelection() -> Bool {
        guard #available(macOS 13.0, *),
              let overlay = liveTextOverlay as? ImageAnalysisOverlayView else { return false }
        if #available(macOS 14.0, *) {
            let text = overlay.selectedText
            if !text.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                return true
            }
        }
        if overlay.hasActiveTextSelection {
            let copySelector = NSSelectorFromString("copy:")
            if overlay.responds(to: copySelector) {
                return NSApp.sendAction(copySelector, to: overlay, from: nil)
            }
        }
        return false
    }

    // 自检只读状态（不影响用户流程）
    var liveTextEnabled: Bool { return liveTextOverlay != nil }
    var liveTextHasActiveSelection: Bool {
        guard #available(macOS 13.0, *),
              let overlay = liveTextOverlay as? ImageAnalysisOverlayView else { return false }
        return overlay.hasActiveTextSelection
    }
    var liveTextSelectedText: String {
        guard #available(macOS 14.0, *),
              let overlay = liveTextOverlay as? ImageAnalysisOverlayView else { return "" }
        return overlay.selectedText
    }
    var liveTextTracksImageView: Bool {
        guard #available(macOS 13.0, *),
              let overlay = liveTextOverlay as? ImageAnalysisOverlayView else { return false }
        return overlay.trackingImageView === pinImageView
    }
    var displaysRealImageView: Bool {
        return pinImageView.superview === self && pinImageView.image != nil
    }
    @available(macOS 13.0, *)
    func liveTextOverlayForTesting() -> ImageAnalysisOverlayView? {
        return liveTextOverlay as? ImageAnalysisOverlayView
    }
    /// 仅自检（macOS 14+）：把整段识别文字选中（不模拟鼠标拖动），用于验证 Esc/⌘C 路径。
    @available(macOS 14.0, *)
    func selectAllLiveTextForTesting() -> Bool {
        guard let overlay = liveTextOverlay as? ImageAnalysisOverlayView else { return false }
        let text = overlay.text
        guard !text.isEmpty else { return false }
        overlay.selectedRanges = [text.startIndex..<text.endIndex]
        return overlay.hasActiveTextSelection
    }

    override func mouseDown(with event: NSEvent) {
        // 双击 = 从桌面移除（保留截图库）；单击拖动 = 移动钉图。两者不冲突。
        if event.clickCount >= 2 { onHide?(); return }
        window?.makeKey()
        window?.performDrag(with: event)
    }

    /// 右键菜单（对照浮引：复制/复制图中文字/保存/提取文字/标注/透明度/显示隐藏全部/置顶层级/移除/删除/底部提示）。
    /// 只列我们真实具备的能力；文字拖动选中由 Live Text（macOS 13+）提供，底部有灰字提示（见 28 文档）。
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.target = self
            it.isEnabled = true
            if !key.isEmpty { it.keyEquivalentModifierMask = mods }
            menu.addItem(it)
            return it
        }
        _ = add(captureL("复制图片", "Copy Image"), #selector(copyAction))
        _ = add(captureL("复制图中文字", "Copy Text in Image"), #selector(copyTextAction))
        _ = add(captureL("保存为 PNG…", "Save as PNG…"), #selector(saveAction))
        _ = add(captureL("提取文字…", "Extract Text…"), #selector(extractTextAction))
        _ = add(captureL("标注…", "Annotate…"), #selector(editAction))
        menu.addItem(.separator())
        // 透明度：100/80/60/40% 子菜单（实时改 panel.alphaValue）
        let alphaItem = NSMenuItem(title: captureL("透明度", "Opacity"), action: nil, keyEquivalent: "")
        alphaItem.isEnabled = true
        let alphaMenu = NSMenu()
        alphaMenu.autoenablesItems = false
        for p in [100, 80, 60, 40] {
            let it = NSMenuItem(title: "\(p)%", action: #selector(alphaAction(_:)), keyEquivalent: "")
            it.target = self
            it.tag = p
            it.isEnabled = true
            it.state = (pinAlpha == p) ? .on : .off
            alphaMenu.addItem(it)
        }
        alphaItem.submenu = alphaMenu
        menu.addItem(alphaItem)
        // 显示/隐藏全部钉图文（⌥⇧P 仅挂菜单；未注册系统全局热键）
        let allVisible = allPinsVisibleProvider?() ?? true
        let toggle = add(allVisible ? captureL("隐藏全部钉图文", "Hide All Pinned Windows")
                                    : captureL("显示全部钉图文", "Show All Pinned Windows"),
                        #selector(toggleAllAction), "p", [.option, .shift])
        toggle.state = allVisible ? .on : .off
        menu.addItem(.separator())
        // 置顶层级三选（勾选当前）
        let levels: [(Int, String, String)] = [
            (0, "仅当前桌面但不置顶", "This Desktop Only, Not on Top"),
            (1, "当前桌面置顶", "On Top on This Desktop"),
            (2, "所有桌面置顶", "On Top on All Desktops")
        ]
        for (tag, zh, en) in levels {
            let it = add(captureL(zh, en), #selector(levelAction(_:)))
            it.tag = tag
            it.state = (pinLevel == tag) ? .on : .off
        }
        menu.addItem(.separator())
        _ = add(captureL("从桌面移除", "Remove from Desktop"), #selector(hideAction))
        _ = add(captureL("删除截图…", "Delete Screenshot…"), #selector(deleteAction))
        menu.addItem(.separator())
        let hint = NSMenuItem(title: captureL("双击图片：从桌面移除", "Double-click image: remove from desktop"), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        // 26 号报告优先项 1：钉图 Live Text（macOS 13+ 且本机支持 Vision 文本分析时才有）——
        // 与「双击图片」并列的灰字提示；不可用（macOS 12 / 本机不支持）时不显示这一行，菜单保持 13 项。
        if CapturePinView.isLiveTextSupported {
            let liveHint = NSMenuItem(title: captureL("在文字上拖动：选中文字", "Drag over text: select text"), action: nil, keyEquivalent: "")
            liveHint.isEnabled = false
            menu.addItem(liveHint)
        }
        return menu
    }

    // 贴图上不放任何按钮/把手，避免多个贴图时互相干扰；操作都在右键菜单里。
    override func menu(for event: NSEvent) -> NSMenu? {
        return makeMenu()
    }

    @objc private func copyAction() { onCopy?() }
    @objc private func copyTextAction() { onCopyText?() }
    @objc private func extractTextAction() { onExtractText?() }
    @objc private func saveAction() { onSave?() }
    @objc private func editAction() { onEdit?() }
    @objc private func hideAction() { onHide?() }
    @objc private func deleteAction() { onDelete?() }
    @objc private func alphaAction(_ sender: NSMenuItem) { onAlpha?(sender.tag) }
    @objc private func levelAction(_ sender: NSMenuItem) { onLevel?(sender.tag) }
    @objc private func toggleAllAction() { onToggleAll?() }
}

// MARK: - 长截图控制条

/// 长截图控制条按钮：**完全自绘**（不依赖系统 bezel / 窗口激活外观）。
/// 浮引式两种形态由同一个按钮类承载：
/// - 图标按钮（`symbolName` 非空）：画 SF Symbol，常态透明底，悬停/按下/激活时浅灰圆角底；
///   禁用态画灰图标；`title` 与 `setAccessibilityLabel` 作为可访问名称。
/// - 文本按钮（`symbolName` 为空）：保留原自绘文字路径（兼容旧调用）。
/// 键盘焦点时自绘高对比焦点环（透明底按钮用蓝环，深色底按钮用白环）。
final class CaptureLongBarButton: NSButton {
    var fillColor: NSColor = .white { didSet { layer?.backgroundColor = fillColor.cgColor; needsDisplay = true } }
    var fillPressedColor: NSColor = .white { didSet { needsDisplay = true } }
    var hoverFillColor: NSColor = NSColor(srgbRed: 0.93, green: 0.945, blue: 0.965, alpha: 1) { didSet { needsDisplay = true } }
    var textColor: NSColor = .black { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 10 { didSet { layer?.cornerRadius = cornerRadius; needsDisplay = true } }
    // 浮引式图标按钮
    var symbolName: String? { didSet { needsDisplay = true } }
    var symbolPointSize: CGFloat = 18 { didSet { needsDisplay = true } }
    var symbolWeight: NSFont.Weight = .regular { didSet { needsDisplay = true } }
    var symbolColor: NSColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1) { didSet { needsDisplay = true } }
    var symbolDisabledColor: NSColor = NSColor(srgbRed: 0.71, green: 0.74, blue: 0.79, alpha: 1) { didSet { needsDisplay = true } }
    var symbolActiveColor: NSColor? { didSet { needsDisplay = true } }
    var isActiveState: Bool = false { didSet { if oldValue != isActiveState { needsDisplay = true } } }
    private var isHoveredNow: Bool = false { didSet { if oldValue != isHoveredNow { needsDisplay = true } } }
    private var hoverArea: NSTrackingArea?
    var isFocusedNow: Bool { return window?.firstResponder === self }
    override var acceptsFirstResponder: Bool { return true }
    override var canBecomeKeyView: Bool { return true }
    override var focusRingType: NSFocusRingType { get { return .none } set { } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pressed = (cell as? NSButtonCell)?.isHighlighted ?? false
        let rect = bounds
        // 图标按钮常态透明底；悬停/按下/激活时才画浅灰圆角底（浮引同款）。
        let hasBaseFill = fillColor.alphaComponent > 0.01
        let pressedNow = pressed && isEnabled
        let hovering = isHoveredNow && isEnabled
        if hasBaseFill || pressedNow || hovering || (isEnabled && isActiveState) || isFocusedNow {
            let bg: NSColor
            if pressedNow { bg = fillPressedColor }
            else if hasBaseFill { bg = hovering ? hoverFillColor : fillColor }
            else { bg = hoverFillColor }
            let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(bg.cgColor)
            ctx.fillPath()
            if hasBaseFill {
                // 细边：浅色按钮更清晰；深色按钮同色系略深
                ctx.addPath(path)
                ctx.setStrokeColor((bg.blended(withFraction: 0.18, of: NSColor.black) ?? bg).cgColor)
                ctx.setLineWidth(1)
                ctx.strokePath()
            }
        }
        if isFocusedNow {
            // 自绘焦点环（系统 focus ring 在非激活面板里可能不出现）：
            // 深色底（完成）用白环+深色外描边；浅色底（取消）用蓝环+白色外描边，保证可见。
            let ringRect = rect.insetBy(dx: 4, dy: 4)
            let ring = CGPath(roundedRect: ringRect, cornerWidth: max(2, cornerRadius - 3), cornerHeight: max(2, cornerRadius - 3), transform: nil)
            let darkFill = hasBaseFill && CaptureLongBarButton.luminance(fillColor) < 0.45
            let ringColor = darkFill ? NSColor.white : NSColor(srgbRed: 0.04, green: 0.24, blue: 0.62, alpha: 1)
            ctx.addPath(ring)
            ctx.setStrokeColor((darkFill ? NSColor.black.withAlphaComponent(0.60) : NSColor.white).cgColor)
            ctx.setLineWidth(4.5)
            ctx.strokePath()
            ctx.addPath(ring)
            ctx.setStrokeColor(ringColor.cgColor)
            ctx.setLineWidth(2.5)
            ctx.strokePath()
        }
        if let sym = symbolName, !sym.isEmpty {
            let color = !isEnabled ? symbolDisabledColor : (isActiveState ? (symbolActiveColor ?? symbolColor) : symbolColor)
            if let base = NSImage(systemSymbolName: sym, accessibilityDescription: title) {
                let cfg = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: symbolWeight)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
                if let img = base.withSymbolConfiguration(cfg) {
                    let sz = img.size
                    let tr = NSRect(x: (rect.width - sz.width) / 2, y: (rect.height - sz.height) / 2,
                                    width: sz.width, height: sz.height)
                    img.draw(in: tr, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            return
        }
        // 文本按钮自绘（保留旧行为）
        let font = self.font ?? NSFont.systemFont(ofSize: 13, weight: .bold)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byClipping
        let attr = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: textColor, .paragraphStyle: para])
        let size = attr.size()
        let tr = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        attr.draw(in: tr)
    }
    override func drawFocusRingMask() {}
    override var focusRingMaskBounds: NSRect { return .zero }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea = a
    }
    override func mouseEntered(with event: NSEvent) { isHoveredNow = true }
    override func mouseExited(with event: NSEvent) { isHoveredNow = false }
    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder()
        if r { needsDisplay = true }
        return r
    }
    override func resignFirstResponder() -> Bool {
        let r = super.resignFirstResponder()
        if r { needsDisplay = true }
        return r
    }
    override func mouseDown(with event: NSEvent) {
        if !isEnabled { return }
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        needsDisplay = true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }
    static func luminance(_ c: NSColor) -> Double {
        let rgb = c.usingColorSpace(.sRGB) ?? c
        func lin(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(rgb.redComponent) + 0.7152 * lin(rgb.greenComponent) + 0.0722 * lin(rgb.blueComponent)
    }
    static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let l1 = luminance(a), l2 = luminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

/// 把控制条原点夹进屏幕 visibleFrame：整条 bar 不越过屏幕可见区域（四周留 6pt）。
func clampLongBarOrigin(_ origin: NSPoint, size: NSSize, visible: NSRect, margin: CGFloat = 6) -> NSPoint {
    var x = origin.x, y = origin.y
    if size.width <= visible.width - margin * 2 {
        x = max(visible.minX + margin, min(x, visible.maxX - size.width - margin))
    } else {
        x = visible.minX
    }
    if size.height <= visible.height - margin * 2 {
        y = max(visible.minY + margin, min(y, visible.maxY - size.height - margin))
    } else {
        y = visible.minY
    }
    return NSPoint(x: x, y: y)
}

/// 长截图控制条左侧六点握把（2 列 × 3 行，自绘）：按住拖动整条控制条，
/// 拖动时用 NSPanel.setFrameOrigin，并夹在当前屏幕 visibleFrame 内。
final class CaptureLongBarHandleView: NSView {
    weak var panel: NSPanel?
    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var isDragging: Bool = false

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dot = CGSize(width: 3.2, height: 3.2)
        let stepX: CGFloat = 7, stepY: CGFloat = 6.5
        let totalW = stepX + dot.width, totalH = 2 * stepY + dot.height
        let ox = bounds.midX - totalW / 2, oy = bounds.midY - totalH / 2
        ctx.setFillColor(NSColor(srgbRed: 0.64, green: 0.68, blue: 0.74, alpha: 1).cgColor)
        for row in 0..<3 {
            for col in 0..<2 {
                ctx.fillEllipse(in: CGRect(x: ox + CGFloat(col) * stepX, y: oy + CGFloat(row) * stepY,
                                           width: dot.width, height: dot.height))
            }
        }
    }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
    }
    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        isDragging = true
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = win.frame.origin
        NSCursor.closedHand.push()
        window?.invalidateCursorRects(for: self)
    }
    override func mouseDragged(with event: NSEvent) {
        guard window != nil else { return }
        let cur = NSEvent.mouseLocation
        applyDrag(from: dragStartOrigin, by: NSPoint(x: cur.x - dragStartMouse.x, y: cur.y - dragStartMouse.y))
    }
    /// 真实 mouseDragged 与自检共用的拖动落点：按位移请求新原点 → clamp 到屏幕 visibleFrame → setFrameOrigin。
    @discardableResult
    func applyDrag(from origin: NSPoint, by delta: NSPoint) -> NSPoint {
        let target: NSWindow? = panel ?? window
        guard let w = target else { return origin }
        let vis = (w.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let requested = NSPoint(x: origin.x + delta.x, y: origin.y + delta.y)
        let clamped = clampLongBarOrigin(requested, size: w.frame.size, visible: vis)
        if let p = panel as? CaptureLongBarPanel { p.setFrameOrigin(clamped) } else { w.setFrameOrigin(clamped) }
        return clamped
    }
    override func mouseUp(with event: NSEvent) {
        if isDragging { NSCursor.pop() }
        isDragging = false
        window?.invalidateCursorRects(for: self)
    }
}

/// 控制条左侧状态图标：常态=蓝色圆角方框+向下箭头（长截图）；等待回滑=橙色警告三角。
final class CaptureLongBarStatusIconView: NSView {
    var waiting: Bool = false { didSet { if oldValue != waiting { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if waiting {
            if let base = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "warning") {
                let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(srgbRed: 0.91, green: 0.62, blue: 0.14, alpha: 1)]))
                if let img = base.withSymbolConfiguration(cfg) {
                    img.draw(in: NSRect(x: (bounds.width - img.size.width) / 2,
                                        y: (bounds.height - img.size.height) / 2,
                                        width: img.size.width, height: img.size.height),
                             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            return
        }
        let blue = NSColor(srgbRed: 0.20, green: 0.47, blue: 0.93, alpha: 1)
        let box = bounds.insetBy(dx: 3, dy: 3)
        let path = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.setStrokeColor(blue.cgColor)
        ctx.setLineWidth(1.8)
        ctx.addPath(path)
        ctx.strokePath()
        if let base = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: "long capture") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [blue]))
            if let img = base.withSymbolConfiguration(cfg) {
                img.draw(in: NSRect(x: (bounds.width - img.size.width) / 2,
                                    y: (bounds.height - img.size.height) / 2 - 0.5,
                                    width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }
}

final class CaptureLongBarPanel: NSPanel {
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    var focusables: [NSButton] = []
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }
    override func keyDown(with event: NSEvent) {
        // Esc 永远是取消、不保存（与全局/本地监听器和「取消」按钮一致）；
        // 控制条成为 key（点击后）时回车保存、Tab 在全部按钮间按视觉顺序移焦点并显示焦点环（S5）。
        if event.keyCode == 53 { onCancel?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onFinish?(); return }
        if event.keyCode == 48 {
            guard !focusables.isEmpty else { super.keyDown(with: event); return }
            let cur = firstResponder
            let idx = focusables.firstIndex { $0 === cur } ?? -1
            let next = focusables[(idx + 1) % focusables.count]
            makeFirstResponder(next)
            return
        }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// 延时截图倒计时浮窗的内容：剩余秒数 + 可点击的「取消截图」。
/// 非激活面板（不抢用户正在操作的 App 的焦点），鼠标点击无需先激活本 App。
private final class CaptureDelayCountdownView: NSView {
    var seconds: Int = 3 { didSet { updateA11y(); needsDisplay = true } }
    var zh: Bool = true { didSet { updateA11y() } }
    var onCancel: (() -> Void)?
    private var cancelRect: NSRect {
        NSRect(x: (bounds.width - 116) / 2, y: bounds.height - 48, width: 116, height: 32)
    }
    override var isFlipped: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(cancelRect, cursor: .pointingHand)
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if cancelRect.contains(p) { onCancel?() }
    }
    func updateA11y() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let n = max(0, seconds)
        setAccessibilityLabel(zh ? "延时截图倒计时：还剩 \(n) 秒，按 Esc 或点取消截图可取消"
                                 : "Delayed capture countdown: \(n) seconds left. Press Esc or click Cancel to cancel.")
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let bg = NSBezierPath(roundedRect: r, xRadius: 20, yRadius: 20)
        NSColor(calibratedWhite: 0.07, alpha: 0.92).setFill()
        bg.fill()
        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        bg.lineWidth = 1
        bg.stroke()
        drawCentered(zh ? "即将截图" : "Capturing in", y: 14,
                     font: NSFont.systemFont(ofSize: 13, weight: .medium),
                     color: NSColor(calibratedWhite: 1, alpha: 0.78))
        drawCentered("\(max(0, seconds))", y: 30,
                     font: NSFont.systemFont(ofSize: 68, weight: .bold), color: .white)
        drawCentered(zh ? "秒后截图 · Esc 取消" : "seconds · Esc to cancel", y: 106,
                     font: NSFont.systemFont(ofSize: 13, weight: .medium),
                     color: NSColor(calibratedWhite: 1, alpha: 0.78))
        let btn = NSBezierPath(roundedRect: cancelRect, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 1, alpha: 0.14).setFill()
        btn.fill()
        NSColor(calibratedWhite: 1, alpha: 0.26).setStroke()
        btn.lineWidth = 1
        btn.stroke()
        drawCentered(zh ? "取消截图" : "Cancel", y: cancelRect.minY + 7,
                     font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                     color: NSColor(calibratedWhite: 1, alpha: 0.92))
    }
    private func drawCentered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let str = text as NSString
        let size = str.size(withAttributes: attrs)
        str.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: y), withAttributes: attrs)
    }
}

/// 延时截图倒计时面板：非激活、置顶、可接收 Esc（成为 key 时）与取消按钮点击。
private final class CaptureDelayCountdownPanel: NSPanel {
    var onCancel: (() -> Void)? {
        didSet { (contentView as? CaptureDelayCountdownView)?.onCancel = onCancel }
    }
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    init(screen: NSScreen, seconds: Int, zh: Bool) {
        let size = NSSize(width: 220, height: 190)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        becomesKeyOnlyIfNeeded = true
        let v = CaptureDelayCountdownView(frame: NSRect(origin: .zero, size: size))
        v.seconds = seconds
        v.zh = zh
        contentView = v
        let f = screen.frame
        setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2))
    }
    func update(seconds: Int) { (contentView as? CaptureDelayCountdownView)?.seconds = seconds }
    func show() { orderFrontRegardless() }
    func dismiss() { orderOut(nil); close() }
}

/// 就地编辑器的底图：先铺「选区外压暗 + 选区里的截图」。
/// 编辑器页面加载完成前屏幕已经是选区画面，加载完由页面覆盖在上层——不再先空窗再弹出来。
final class CaptureInPlaceBackdropView: NSView {
    var image: NSImage?
    var stage: NSRect = .zero
    /// true=选区外压暗（截完图就地编辑）；false=周围不压暗（钉图就地标注，背景保持桌面原样）。
    var dim: Bool = true
    override var isOpaque: Bool { return false }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if dim {
            ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.34).cgColor)
            ctx.fill(bounds)
            ctx.setBlendMode(.clear)
            ctx.fill(stage)
            ctx.setBlendMode(.normal)
        }
        if let img = image {
            img.draw(in: stage, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        ctx.restoreGState()
    }
}

/// 长截图期间的遮罩层（对齐浮引录屏：选区保持原样高亮、整屏其余压暗、选区外沿紫色圆角边框）。
/// 选区洞用 .clear 挖空：窗口非不透明，露出下层正在滚动的页面；不接收鼠标，滚动事件直接落到页面上。
/// 紫框只画在选区外侧（最内也 ≥0.35pt 在选区外），抓帧按选区裁剪，不会把边框带进成品。
final class CaptureLongFrameView: NSView {
    /// 选区（视图本地坐标，左下原点）。
    var stage: NSRect = .zero { didSet { needsDisplay = true } }
    override var isOpaque: Bool { return false }
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        // 选区外压暗（与就地编辑器同一档 0.34）
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.34).cgColor)
        ctx.fill(bounds)
        if stage.width > 0 && stage.height > 0 {
            // 选区挖透明洞：保持原样（白色）高亮，遮罩不挡看、也不挡滚动
            ctx.setBlendMode(.clear)
            ctx.fill(stage)
            ctx.setBlendMode(.normal)
            // 紫色圆角边框：中心线在选区外 3.6pt，圆角弧最内也在选区外 0.35pt，不侵入截图内容
            let outer = stage.insetBy(dx: -3.6, dy: -3.6)
            let radius = min(7, min(stage.width, stage.height) / 2)
            let path = CGPath(roundedRect: outer, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor(srgbRed: 0.55, green: 0.42, blue: 0.96, alpha: 1).cgColor)
            ctx.setLineWidth(2.4)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

// MARK: - 编辑器桥接

final class CaptureBridgeHandler: NSObject, WKScriptMessageHandler {
    weak var module: CaptureModule?
    init(module: CaptureModule) {
        self.module = module
        super.init()
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "captureBridge",
              let body = message.body as? [String: Any],
              let idNum = body["id"] as? NSNumber,
              let action = body["action"] as? String else { return }
        let id = idNum.intValue
        let params = (body["params"] as? [String: Any]) ?? [:]
        guard let m = module else { return }
        let handled = m.handle(action: action, params: params) { obj in
            m.sendEditorReply(id: id, obj: obj)
        }
        if !handled {
            m.sendEditorReply(id: id, obj: ["ok": false, "msg": "Unsupported action: \(action)"])
        }
    }
}

// MARK: - 长截图会话状态

final class CaptureLongSession {
    var cocoaRect: NSRect = .zero
    var mode: String = "auto"
    var direction: String = "vertical"
    var status: String = "selecting"       // selecting | capturing | finishing | done | failed | cancelled（不再有 countdown）
    var message: String = ""
    var frames: Int = 0                    // 已拼接帧数（首帧=1；只有真正追加了新条带才 +1）
    var manual: Bool = true                // 长截图始终手动滚动（保留字段给状态/自检）
    var stopRequested: Bool = false
    var aborted: Bool = false
    var reason: String = ""
    var partial: Bool = false
    var dataURL: String = ""
    var path: String = ""
    var id: String = ""
    var name: String = ""
    var width: Int = 0
    var height: Int = 0
    var strips: [CGImage] = []
    var lastFrame: CGImage? = nil  // 上一张「已定位」的抓帧（逐帧位置跟踪的 prev；none 冻结时不更新）
    var lastBands = LongFixedBands() // lastFrame 对应的固定带检测结果（完成时 terminalAppend 复用固定带/接缝校验）
    var lastBottomBand: Int = 0     // 上一张「已定位」非 identical 帧自身检测的底部固定带（D 扩展：完成补尾判定/补拼用；不改 lastBands 的 max 保持）
    var totalLength: Int = 0       // 已拼长图的当前总长度（纵向=高、横向=宽，像素）
    var lastOffset: Int = 0        // lastFrame 顶部在当前画布文档坐标（像素；可负=起点之上，可≥totalLength=gap）
    var lastDelta: Int = 0         // 上一有效帧的有向位移（做重复纹理同分候选的连续性先验）
    var limitNotified: Bool = false // 到长度/帧数上限只提示一次，不自动结束
    var startedAt: Date = Date()
    var modeHint: String = ""      // 开始时的模式提示（始终手动滚动），供自检核对
    var hintMessage: String = ""   // 进行中再次触发 ⌥L 的 HUD 轻提示（短暂覆盖 message，不新建任务）
    var hintUntil: Date = .distantPast
    var autoOpenEditor: Bool = true
    var generation: Int = 0
    var originalMouse: NSPoint = .zero
    var autoScroll: Bool = false    // 控制条「自动滚动」按钮：仅在用户点击后生效，默认仍为手动滚动
    var autoIdleTicks: Int = 0      // 自动滚动期间连续抓到相同画面的次数（连续不动则暂停并提示）
    var autoRetry: Int = 0          // 自动滚动判为接不上时的回滑重试次数（成功接上即清零）
    var waitingBack: Bool = false   // 浮引式「等待回滑 / 找回重叠位置」主状态
    var autoForward: Bool = true    // 自动滚动当前方向：true=向下看后续内容，false=回滑找回重叠
    var pendingAutoForward: Bool? = nil // 最近一次自动发送的方向（用于实际位移符号自校准）
    var autoDirFlips: Int = 0       // 方向自校准翻转次数（同一会话反复翻转说明投递目标异常）
    var manualScrollAt: Date = .distantPast   // 最近一次收到用户手动滚轮事件的时间
    var manualScrollPending: Bool = false     // 用户滚过但画面尚未变化（用于「等待回滑」两态）
    var manualIdenticalCount: Int = 0         // 手动滚动后连续画面不变的次数
    var saveOnly: Bool = false      // 「保存」按钮：只保存到历史，不打开编辑器
    var postAction: String = "editor" // 完成后的动作：editor | crop | save | pin | record | share（不再有丢弃长图的中断型切换）
    var partialReason: String = ""
    var quality = LongQualityState()
    var stabilityGate = LongStabilityGate()   // A3 稳定帧门（纯状态）
    var trace: [LongSessionTraceEntry] = []   // A5 会话 sidecar 逐帧证据
    var sidecarPath: String = ""              // A5 sidecar 已写路径（longStatusPayload 暴露）
    var canvasImage: CGImage? = nil   // 已拼画布（竖向可信提交引擎维护；横向/旧路径用 strips）
    var canvasGray: LongGrayFrame? = nil
    var dirflipLog: [String] = []   // 方向校准记录（写入自检证据）
    var autoSkipNextSend: Bool = false // 上一帧位移远小于一步（滚动动画未完成/事件刚生效）→ 下一步先只抓帧不重发
    // 手动高频连续抓帧管线（~20fps，全部在 main 队列读写）：定时器只负责抓图，消费侧按 FIFO 取最旧一帧，
    // 保留滚动过程中的中间位置帧（H=320 小选区一次手滚可能跨过整屏，单帧直接判定必然 low_confidence）。
    var pendingFrames: [CGImage] = []     // 待消费帧（帧数上限 longManualPendingMax + 字节预算，超限丢最旧）
    var pendingSignatures: [UInt64] = []  // P1-10：与 pendingFrames 一一对应的内容指纹（队尾同指纹=纯重复帧，跳过不占队列）
    var pendingFramesMax: Int = 0         // P1-10：待消费队列帧数高水位（自检/诊断断言）
    var pendingBytesMax: Int = 0          // P1-10：待消费队列字节数高水位（内存有界断言）
    var captureDrops: Int = 0             // 队满丢弃的帧数（只计内容帧/超预算丢最旧；纯重复帧跳过记 captureDuplicatesSkipped）
    var captureDuplicatesSkipped: Int = 0 // P1-10：队尾已是同内容时跳过的纯重复帧数（不占队列、不计 drops）
    var captureCount: Int = 0             // 高频定时器成功入队的帧数（诊断/effectiveFps）
    var captureAvgMs: Double = 0          // 单帧「抓取 + 隔离拷贝」耗时（指数滑动平均，毫秒）
    var captureIntervalMs: Int = 50       // 诊断用有效抓帧间隔（>50ms 时记 90）
    var captureStartedAt: Date? = nil     // 高频抓帧定时器启动时间
    var lastLocatedAt: Date = .distantPast // T-10：最近一次 lastFrame/lastOffset 被定位刷新的时间（完成前终端补抓判定）
    var terminalRecaptureAttempted: Bool = false // T-10：完成前是否重新抓了当前画面
    var terminalRecaptureResult: String = ""     // T-10：见 LongStitchCore.LongTerminalTail.result
    var footerAppendMode: String = ""            // T-06：固定底栏末尾补齐结果 none | aligned | end | skipped | skipped_single_frame
    var footerAppendRows: Int = 0                // T-06：固定底栏补齐追加的像素行数（guard 行，含完整底栏）

    var vertical: Bool { return direction == "vertical" }
    var isActive: Bool { return ["selecting", "capturing", "finishing"].contains(status) }
}

// MARK: - 主模块

final class CaptureModule: NSObject, FeatureModule, NSWindowDelegate {

    static let shared = CaptureModule()

    var id: String { return "capture" }

    // 截图历史不设条数上限：绝不自动删除旧截图（用户明确要求不擅自设限制）。
    // 长截图帧数/长度上限（2026-12-31）：20fps 小选区连续滚动下 40 帧/12000px 很快撞上限导致长图半途停住，
    // 提高到 400 帧 / 20000 像素。内存：20000×宽(≤约1414)×4B ≈ 113MB 上限（RGBA 画布）+ 灰度数组约 28MB；
    // 追加合批（minCommitGrowth=48）后小位移帧不再每帧整幅重绘。
    private let maxFrames = 400
    private let maxLength = 20000

    private var overlay: CaptureOverlayController?
    /// 区域截图交接中仍留在屏幕上的选区覆盖层（编辑器窗口显示前不收起，避免空窗/跳一下）。
    private var heldOverlay: CaptureOverlayController?
    /// 最近一次区域截图「松手 → 截图完成 → 编辑器 onscreen → 覆盖层收起」的耗时（毫秒，供自检/验收读）。
    private var inPlaceTransition: [String: Any] = [:]
    private var screenCaptureBusy = false   // 整屏截图进行中（防连点清空隐藏列表）
    // P1-09：最近一次整屏截图（当前屏/所有屏）的原生结果计数，供工具页轮询 capture.status 后提示「共 N 张」。
    private var lastScreenShotSeq = 0
    private var lastScreenShotCount = 0
    private var lastScreenShotScope = ""
    private var hiddenByCapture: [NSWindow] = []
    private var pinPanels: [CapturePinPanel] = []
    // 钉图「就地编辑」会话：原钉图隐藏但保留引用；编辑完成回写同 id 并更新钉图，取消则恢复原钉图。
    private var pinEditPanel: CapturePinPanel?
    private var pinEditId: String = ""
    private var pinEditDone: Bool = false       // 本次编辑是否已成功回写（完成/钉在桌面/保存）
    private var pinsAllHidden: Bool = false      // 「隐藏全部钉图文」状态
    private var ocrTextPanel: NSPanel?
    private var ocrTextPanelText: String = ""    // 显示文本（空结果时为「未识别到文字」）
    private var ocrTextPanelRaw: String = ""     // 真实识别结果（可能为空）
    private var lastInPlaceBackdropDim: Bool = true
    private var editorWindow: NSWindow?
    private var editorInPlace = false
    private var editorWebView: WKWebView?
    private var editorBridge: CaptureBridgeHandler?
    // 关闭确认相关：页面自己走完确认后调 closeEditor 时置为 true 直接放行；
    // 红叉 / ⌘W / 退出 / 换图在未确认前不能绕过。
    private var editorCloseApproved = false
    private var editorClosePending = false

    // MARK: 延时截图状态（capture.delayedCapture / cancelDelayedCapture）
    private var delayedCaptureReply: (([String: Any]) -> Void)?
    private var delayedCaptureTimer: Timer?
    private var delayedCaptureDeadline: Date?
    private var delayedCaptureSeconds = 0
    private var delayedCaptureScope = "current"
    private var delayedCaptureCountdown: CaptureDelayCountdownPanel?
    private var delayedCaptureLocalMonitor: Any?
    private var delayedCaptureGlobalMonitor: Any?
    private var delayedCaptureRunning = false   // 倒计时结束、正在走整屏截图/打开编辑器（此时不可取消）

    private var longSession: CaptureLongSession?
    private var longBarPanel: CaptureLongBarPanel?
    private var longFramePanel: NSPanel?
    private var longShareAnchor: NSPanel?
    private var longSharePicker: NSSharingServicePicker?
    private var longBarTitleLabel: NSTextField?
    private var longBarFramesLabel: NSTextField?
    private var longBarHandle: CaptureLongBarHandleView?
    private var longBarStatusIcon: CaptureLongBarStatusIconView?
    private var longDoneButton: CaptureLongBarButton?
    private var longCancelButton: CaptureLongBarButton?
    private var longAutoButton: CaptureLongBarButton?
    private var longSaveButton: CaptureLongBarButton?
    private var longPinButton: CaptureLongBarButton?
    private var longShareButton: CaptureLongBarButton?
    private var longCropButton: CaptureLongBarButton?
    private var longRecordButton: CaptureLongBarButton?
    private var longKeyMonitor: Any?
    private var longLocalMonitor: Any?
    private var longScrollMonitor: Any?
    private var longLocalScrollMonitor: Any?
    // P0-5：上次失败的长截图会话的区域/模式（失败弹窗「重试」用：有区域直接按原区域/模式重来，不重新框选）。
    private var lastLongFailureRect: NSRect = .zero
    private var lastLongFailureMode: String = "vertical"
    private var longQueue = DispatchQueue(label: "com.liuliangkanban.capture.long", qos: .userInitiated)
    // 手动长截图高频抓帧定时器（独立串行队列）：只抓图，不碰 s 的可变状态；状态检查/入队全部 main.async。
    private var longCaptureTimer: DispatchSourceTimer?
    private let longCaptureQueue = DispatchQueue(label: "com.liuliangkanban.capture.long.hifps", qos: .userInitiated)
    private let longCaptureIntervalMs = 50
    // P1-10（2027-01-01）：8 → 24 帧（约 1.2s 的 20fps 缓冲，吸收 0.69s 级消费尖峰）+ 160MB 字节预算（大选区时有界；
    // 旧版 8 帧在 279pt 小选区最坏 8×~3.2MB≈26MB，本版小选区 24×~3.2MB≈77MB，上限 160MB 与旧版大选区最坏值一致）。
    private let longManualPendingMax = 24
    private let longManualPendingBytesMax = 160 * 1024 * 1024
    // 只在 longCaptureQueue 读写：在飞抓图计数（>0 时跳过本 tick，避免同一时刻多次整屏抓取）。
    private var longCaptureInFlight = 0
    private var didPromptAX = false
    private var hintPanel: NSPanel?
    private var hintHideWorkItem: DispatchWorkItem?
    private var lastEditorWindowMetrics: [String: Any] = [:]
    /// 仅自检用：强制 accessibilityAllowed() 的返回值（长截图已改为始终手动、不再受它影响；仍用于自检核对权限状态与全局按键监听）。真实授权仍由 AXIsProcessTrusted 决定。
    private var forcedAccessibilityForSelfTest: Bool?

    private func rectNums(_ r: NSRect) -> [Double] {
        return [Double(r.origin.x), Double(r.origin.y), Double(r.width), Double(r.height)]
    }

    /// H-23：把请求的编辑器窗口 frame 夹进 visibleFrame（四周留 margin），并居中。
    func clampEditorFrame(_ frame: NSRect, in vis: NSRect, margin: CGFloat = 24) -> NSRect {
        let maxW = max(320, vis.width - margin), maxH = max(240, vis.height - margin)
        let fw = min(frame.width, maxW), fh = min(frame.height, maxH)
        var fx = vis.midX - fw / 2, fy = vis.midY - fh / 2
        fx = max(vis.minX, min(fx, vis.maxX - fw))
        fy = max(vis.minY, min(fy, vis.maxY - fh))
        return NSRect(x: fx, y: fy, width: fw, height: fh)
    }

    /// 轻提示 HUD（不抢焦点、不弹 alert）：录制中/长截图进行中/长截图重入时使用；2.4 秒自动消失。
    func showCaptureHint(_ text: String, duration: TimeInterval = 2.4) {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.showCaptureHint(text, duration: duration) }; return }
        SelfTest.lastCaptureHint = text
        hintHideWorkItem?.cancel()
        hintPanel?.orderOut(nil)
        let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let tw = ceil((text as NSString).size(withAttributes: attrs).width) + 40
        let w = max(240, min(600, tw)), h: CGFloat = 38
        let panel = NSPanel(contentRect: NSRect(x: vis.midX - w / 2, y: vis.maxY - h - 14, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 0.94).cgColor
        content.layer?.cornerRadius = h / 2
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: 16, y: 0, width: w - 32, height: h)
        label.font = font
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.isBordered = false
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
        content.addSubview(label)
        panel.contentView = content
        panel.orderFrontRegardless()
        hintPanel = panel
        let item = DispatchWorkItem { [weak self] in
            self?.hintPanel?.orderOut(nil)
            self?.hintPanel = nil
        }
        hintHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    private var dataDir: String { return featureDataDir("capture") }
    private var shotsDir: String { return dataDir + "/shots" }
    private var thumbsDir: String { return dataDir + "/thumbs" }
    private var historyFile: String { return dataDir + "/history.json" }

    // MARK: 截图保存设置（UserDefaults；保存目录 / 每次保存询问 / 完成时同时保存）
    private let prefSaveDir = "liuguang.capture.saveDir"
    private let prefAskSaveDir = "liuguang.capture.askSaveDir"
    private let prefSaveOnDone = "liuguang.capture.saveOnDone"

    private func defaultSaveDirPath() -> String {
        return NSHomeDirectory() + "/Pictures/流光拾账截图"
    }
    private func saveDirPath() -> String {
        let v = (UserDefaults.standard.string(forKey: prefSaveDir) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? defaultSaveDirPath() : v
    }
    private func askSaveDirPref() -> Bool { return UserDefaults.standard.bool(forKey: prefAskSaveDir) }
    private func saveOnDonePref() -> Bool { return UserDefaults.standard.bool(forKey: prefSaveOnDone) }

    private func capturePrefsPayload() -> [String: Any] {
        let dir = saveDirPath()
        let def = defaultSaveDirPath()
        return ["ok": true, "saveDir": dir, "defaultSaveDir": def,
                "isDefaultDir": dir == def,
                "askSaveDir": askSaveDirPref(), "saveOnDone": saveOnDonePref()]
    }

    private func capturePrefsSetAction(_ params: [String: Any]) -> [String: Any] {
        let d = UserDefaults.standard
        if let raw = params["saveDir"] as? String {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("~") { s = (s as NSString).expandingTildeInPath }
            if s.isEmpty || !s.hasPrefix("/") {
                return ["ok": false, "msg": captureL("保存目录必须是绝对路径", "The save folder must be an absolute path")]
            }
            d.set(s, forKey: prefSaveDir)
        } else if (params["resetSaveDir"] as? Bool) == true {
            d.removeObject(forKey: prefSaveDir)
        }
        if let v = params["askSaveDir"] as? NSNumber { d.set(v.boolValue, forKey: prefAskSaveDir) }
        if let v = params["saveOnDone"] as? NSNumber { d.set(v.boolValue, forKey: prefSaveOnDone) }
        return capturePrefsPayload()
    }

    /// 截图工具页「选择文件夹…」：NSOpenPanel 只选目录；取消不改设置。
    private func chooseSaveDirAction(reply: @escaping ([String: Any]) -> Void) {
        onMain {
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.title = captureL("选择截图保存文件夹", "Choose the screenshot save folder")
            panel.message = captureL("截图「保存」和「完成时同时保存」都会放进这个文件夹",
                                     "Screenshots saved with Save (or Save on Done) go into this folder")
            panel.prompt = captureL("选择", "Choose")
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.directoryURL = URL(fileURLWithPath: self.saveDirPath())
            let resp = panel.runModal()
            guard resp == .OK, let url = panel.url else {
                var out = self.capturePrefsPayload()
                out["cancelled"] = true
                reply(out)
                return
            }
            UserDefaults.standard.set(url.path, forKey: self.prefSaveDir)
            var out = self.capturePrefsPayload()
            out["chosen"] = url.path
            reply(out)
        }
    }

    // MARK: FeatureModule

    // 全局快捷键：⌥A 区域截图、⌥L 长截图（不需要辅助功能权限）
    func startup() {
        // 截图/长截图快捷键统一由 HotkeyCenter 管理（可在工具箱里改，被占用时自动重试接管）。
        HotkeyCenter.shared.setHandler(id: "capture.region") { [weak self] in
            self?.hotkeyCapture("region")
        }
        HotkeyCenter.shared.setHandler(id: "capture.long") { [weak self] in
            self?.hotkeyCapture("long")
        }
        // 显示 / 隐藏全部钉图（⌥⇧P）：注册成真正的全局热键。隐藏全部后钉图都被 orderOut、无处
        // 右键，之前只靠右键菜单的 keyEquivalent 根本按不出来，只能重启应用。
        HotkeyCenter.shared.setHandler(id: "capture.pins") { [weak self] in
            self?.onMain { self?.toggleAllPins() }
        }
    }

    private func hotkeyCapture(_ mode: String) {
        let params: [String: Any] = mode == "long"
            ? ["mode": "long", "openEditor": true]
            : ["mode": "region"]
        _ = self.handle(action: "capture.capture", params: params) { [weak self] r in
            guard let self = self else { return }
            if (r["ok"] as? Bool) == true {
                // 快捷键触发时没有网页端来接着调用「打开编辑器」，这里直接打开；
                // 否则截完图只会悄悄存进历史，用户看不到二次编辑界面。
                if mode != "long" {
                    // 区域截图已在原生侧无缝打开就地编辑器（覆盖层交接）时不再二次打开，否则会重建窗口闪一下。
                    if (r["editorOpened"] as? Bool) == true { return }
                    self.openEditorAction(r) { _ in }
                }
                return
            }
            // 用户按 Esc 取消，或连续触发时旧选区被取消：这是正常取消，不弹「截图没有开始」。
            if (r["cancelled"] as? Bool) == true { return }
            DispatchQueue.main.async { self.hotkeyFailure(r) }
        }
    }
    /// 整屏截图（当前屏 / 所有屏）的原生入口：与 hotkeyCapture 一样，
    /// 截图完成后由原生直接调用 openEditorAction，不依赖隐藏窗口里的网页 JS。
    private func hotkeyScreenCapture(_ scope: String) {
        _ = self.handle(action: "capture.capture", params: ["mode": "screen", "scope": scope]) { [weak self] r in
            guard let self = self else { return }
            if (r["ok"] as? Bool) == true {
                // captureScreenMode 的 reply 已把第一张截图的 shotPayload 合并到顶层（含 dataURL）
                // P1-09：记录本次整屏截图的张数/范围；工具页轮询 capture.status 的 lastScreenShot 后提示「共 N 张」。
                let count = (r["count"] as? NSNumber)?.intValue
                    ?? (r["images"] as? [[String: Any]])?.count ?? 1
                DispatchQueue.main.async {
                    self.lastScreenShotCount = max(1, count)
                    self.lastScreenShotScope = (scope == "all") ? "all" : "current"
                    self.lastScreenShotSeq += 1
                    // P1-09：所有屏幕截图会自动打开第 1 张的标注编辑器（主窗口里的工具页 toast 可能被编辑器挡住），
                    // 另给一条屏幕级 HUD 提示「共 N 张、第 1 张已打开、其余存入最近截图」；当前屏/单屏不显示此 HUD（由工具页 toast 提示）。
                    if scope == "all" {
                        let n = max(1, count)
                        let msg = n > 1
                            ? captureL("已截取所有屏幕共 \(n) 张：第 1 张已打开编辑器，其余 \(n - 1) 张存入「最近截图」",
                                       "\(n) screens captured: first opened in the editor, others in Recent Screenshots")
                            : captureL("已截取所有屏幕（1 张），已打开编辑器", "Captured all screens (1): opened in the editor")
                        self.showCaptureHint(msg, duration: 4.0)
                    }
                }
                self.openEditorAction(r) { _ in }
                return
            }
            if (r["cancelled"] as? Bool) == true { return }
            DispatchQueue.main.async { self.hotkeyFailure(r) }
        }
    }

    private func hotkeyFailure(_ r: [String: Any]) {
        let code = (r["code"] as? String) ?? ""
        // CAP-04/05：互斥拒绝（录制中/长截图进行中/长截图重入）只给轻提示，不弹「截图没有开始」alert。
        let silent = ["busy", "longInProgress", "recorderBusy"].contains(code)
        // 应用内自检运行时不要弹模态框（会卡住自检）；把原因记下来写进报告。
        if SelfTest.isActive {
            SelfTest.lastHotkeyFailure = (r["msg"] as? String) ?? (code.isEmpty ? "unknown" : code)
            SelfTest.lastHotkeyFailureSuppressed = silent
            return
        }
        // 上一次截图还没走完时的重复触发：安静忽略，不要弹「截图没有开始」打断用户。
        if silent { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = captureL("截图没有开始", "Screenshot did not start")
        let shotKey = HotkeyCenter.shared.label(for: "capture.region")
        alert.informativeText = (r["msg"] as? String) ?? captureL("按 \(shotKey) 可重试区域截图，或从「工具箱 › 截图与长截图」打开。", "Press \(shotKey) to try again, or open Toolbox › Screenshot & Long Capture.")
        alert.addButton(withTitle: captureL("好", "OK"))
        if (r["code"] as? String) == "permission" {
            alert.addButton(withTitle: captureL("打开系统设置", "Open System Settings"))
            if alert.runModal() == .alertSecondButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            alert.runModal()
        }
    }
    func shutdown() {
        onMain {
            self.cancelPendingDelayedCapture(reason: "shutdown", notify: false)
            self.overlay?.cancel()
            self.overlay = nil
            self.dismissHeldOverlay()
            self.cancelLongSession()
            self.teardownLongUI()
            for p in self.pinPanels { p.close() }
            self.pinPanels = []
            self.editorCloseApproved = true
            self.editorWindow?.close()
            self.editorWindow = nil
            self.editorWebView = nil
            self.editorBridge = nil
            self.editorInPlace = false
            HotkeyCenter.shared.setWebTextInputFocused(false, source: "capture")
            // 异常/退出路径兜底：清掉所有会话持有的 hold（含整屏/长截图未走完收尾的情况）。
            CaptureHold.reset()
        }
    }
    func reopenFromDock() {}

    // MARK: 动作路由

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        guard action.hasPrefix("capture.") else { return false }
        let op = String(action.dropFirst("capture.".count))
        switch op {
        case "quick":
            // 菜单栏/快捷面板/工具页按钮直接触发：走与全局快捷键相同的路径（完成后由原生打开编辑器）
            let raw = (params["mode"] as? String ?? "region").lowercased()
            if raw == "screen" || raw == "screenall" || raw == "all" {
                self.hotkeyScreenCapture(raw == "screen" ? "current" : "all")
            } else {
                self.hotkeyCapture(raw == "long" ? "long" : "region")
            }
            reply(["ok": true])
        case "status":
            onMain { reply(self.statusPayload()) }
        case "requestPermission":
            onMain { reply(self.requestPermission(params)) }
        case "openPermissionSettings":
            onMain { reply(self.openPermissionSettings(params)) }
        case "capture":
            // CAP-04 捕获会话互斥：录屏 preparing/countdown/recording/paused 期间，区域/长截图/整屏截图拒绝并轻提示。
            if let reason = RecorderModule.shared.captureBlockReason() {
                self.showCaptureHint(reason)
                reply(["ok": false, "code": "recorderBusy", "msg": reason])
                return true
            }
            let mode = (params["mode"] as? String ?? "region").lowercased()
            if mode == "screen" {
                self.captureScreenMode(params, reply: reply)
            } else if mode == "long" {
                self.longStart(params, reply: reply)
            } else {
                self.startRegionCapture(reply: reply)
            }
        case "delayedCapture":
            self.delayedCaptureAction(params, reply: reply)
        case "cancelDelayedCapture":
            onMain { reply(self.cancelDelayedCaptureAction()) }
        case "openEditor":
            self.openEditorAction(params, reply: reply)
        case "styleGet":
            let d = UserDefaults.standard
            let c = d.string(forKey: "liuguang.capture.editorColor") ?? "#ff3b30"
            let w = d.integer(forKey: "liuguang.capture.editorWidth")
            var out: [String: Any] = ["ok": true, "color": c, "width": w > 0 ? w : 4]
            if let s = d.string(forKey: "liuguang.capture.editorToolWidths"),
               let data = s.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                out["widths"] = obj
            }
            reply(out)
        case "styleSet":
            let d = UserDefaults.standard
            if let c = params["color"] as? String, c.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil {
                d.set(c, forKey: "liuguang.capture.editorColor")
            }
            if let n = params["width"] as? NSNumber {
                d.set(max(1, min(16, n.intValue)), forKey: "liuguang.capture.editorWidth")
            }
            if let widths = params["widths"] as? [String: Any] {
                var clean: [String: Int] = [:]
                for (k, v) in widths { if let n = v as? NSNumber { clean[k] = max(1, min(16, n.intValue)) } }
                if let data = try? JSONSerialization.data(withJSONObject: clean), let s = String(data: data, encoding: .utf8) {
                    d.set(s, forKey: "liuguang.capture.editorToolWidths")
                }
            }
            reply(["ok": true])
        case "prefsGet":
            onMain { reply(self.capturePrefsPayload()) }
        case "prefsSet":
            onMain { reply(self.capturePrefsSetAction(params)) }
        case "chooseSaveDir":
            self.chooseSaveDirAction(reply: reply)
        case "closeEditor":
            onMain {
                // 页面（关闭/完成/替换确认后的保存）已经走完自己的流程，这里直接放行。
                self.editorCloseApproved = true
                self.editorWindow?.close()
                reply(["ok": true])
            }
        case "setTextInputFocus":
            onMain {
                HotkeyCenter.shared.setWebTextInputFocused((params["focused"] as? Bool) ?? false,
                                                            source: "capture")
                reply(["ok": true])
            }
        case "saveImage":
            self.saveImageAction(params, reply: reply)
        case "doneImage":
            self.doneImageAction(params, reply: reply)
        case "shareImage":
            // P1-9/P2-14：编辑器内「分享」按钮 → 临时 PNG + 系统分享面板
            self.shareImageAction(params, reply: reply)
        case "saveTemp":
            self.saveTempAction(params, reply: reply)
        case "copyImage":
            self.copyImageAction(params, reply: reply)
        case "copyText":
            onMain {
                let text = params["text"] as? String ?? ""
                let pb = NSPasteboard.general
                pb.clearContents()
                let ok = pb.setString(text, forType: .string)
                reply(["ok": ok, "msg": ok ? captureL("已复制", "Copied") : captureL("复制失败", "Copy failed")])
            }
        case "openURL":
            onMain { reply(self.openURLAction(params)) }
        case "pin":
            self.pinAction(params, reply: reply)
        case "ocr":
            self.ocrAction(params, reply: reply)
        case "ocrPick":
            self.ocrPickAction(reply: reply)
        case "ocrClipboard":
            self.ocrClipboardAction(reply: reply)
        case "detectBarcodes":
            self.detectBarcodesAction(params, reply: reply)
        case "history":
            onMain { reply(["ok": true, "items": self.historyListWithThumbs()]) }
        case "historyDelete":
            onMain { reply(self.historyDelete(params)) }
        case "historyCopy":
            onMain { reply(self.historyCopy(params)) }
        case "historyOpen":
            self.historyOpenAction(params, reply: reply)
        case "historyReveal":
            onMain {
                // P1-11：保存成功后编辑器 toast 的「在访达显示」直接传本次保存的文件路径（不一定是历史库里那份副本）；
                // 老调用（只传 id）仍然按历史记录路径显示，行为不变。
                var p = (params["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if p.isEmpty {
                    guard let item = self.findHistoryItem(params["id"] as? String) else {
                        reply(["ok": false, "msg": captureL("记录不存在", "Record not found")]); return
                    }
                    p = item["path"] as? String ?? ""
                }
                if FileManager.default.fileExists(atPath: p) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                    reply(["ok": true])
                } else {
                    reply(["ok": false, "msg": captureL("文件已不存在", "File no longer exists")])
                }
            }
        case "historyOcr":
            self.historyOcrAction(params, reply: reply)
        case "longStart":
            self.longStart(params, reply: reply)
        case "longFromEditor":
            self.longFromEditor(params, reply: reply)
        case "recordFromEditor":
            self.recordFromEditor(params, reply: reply)
        case "longStatus":
            onMain { reply(self.longStatusPayload()) }
        case "longStop":
            onMain { reply(self.longStopAction()) }
        case "longCancel":
            onMain { reply(self.longCancelAction()) }
        case "translate":
            // 就地编辑器里「翻译」：把 OCR 出来的文字交给翻译模块，默认目标语言沿用翻译设置。
            let rawText = (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if rawText.isEmpty {
                onMain { reply(["ok": false, "code": "empty", "msg": captureL("先识别出文字再翻译", "Recognize text before translating")]) }
            } else {
                var fwd: [String: Any] = ["text": rawText, "from": (params["from"] as? String ?? "auto")]
                if let to = params["to"] as? String, !to.isEmpty { fwd["to"] = to }
                let handled = FeatureRouter.shared.handleAction("translate.text", params: fwd) { res in
                    reply(res)
                }
                if !handled {
                    onMain { reply(["ok": false, "msg": captureL("翻译模块不可用", "Translation is unavailable")]) }
                }
            }
        default:
            onMain {
                reply(["ok": false, "msg": captureL("不支持的动作：\(action)", "Unsupported action: \(action)")])
            }
        }
        return true
    }

    // MARK: 基础工具

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func newShotID() -> String {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        return "\(ms)-\(Int.random(in: 1000...9999))"
    }

    /// 自动保存文件名：随界面语言（中文「截图-」，英文 "Screenshot-"）。
    private func exportName(zh: Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return (zh ? "截图-" : "Screenshot-") + f.string(from: Date()) + ".png"
    }
    private func defaultExportName() -> String { return exportName(zh: captureIsZH()) }
    /// 自检辅助：不改全局语言，直接验证同一命名函数的两种语言前缀。
    func selfTestExportName(zh: Bool) -> String { return exportName(zh: zh) }

    private func defaultExportDir() -> String {
        let desktop = NSHomeDirectory() + "/Desktop"
        if FileManager.default.fileExists(atPath: desktop) { return desktop }
        let pictures = NSHomeDirectory() + "/Pictures"
        if FileManager.default.fileExists(atPath: pictures) { return pictures }
        return NSHomeDirectory()
    }

    private func ensureDirs() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: thumbsDir, withIntermediateDirectories: true)
    }

    // MARK: 权限

    private func screenRecordingAllowed() -> Bool {
        return CGPreflightScreenCaptureAccess()
    }

    private func accessibilityAllowed() -> Bool {
        if let forced = forcedAccessibilityForSelfTest { return forced }
        return AXIsProcessTrusted()
    }

    private func permissionMessage() -> String {
        return captureL("未获得「屏幕录制」权限。请到 系统设置 → 隐私与安全性 → 屏幕录制 中勾选「流光拾账」，然后重新打开 App 再试。",
                        "Screen Recording permission is not granted. Go to System Settings → Privacy & Security → Screen Recording, enable this app, then reopen the app and try again.")
    }

    private func statusPayload() -> [String: Any] {
        let items = historyItems()
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return [
            "ok": true,
            "screenRecording": screenRecordingAllowed(),
            "accessibility": accessibilityAllowed(),
            "historyCount": items.count,
            "platform": "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
            "dataDir": dataDir,
            // P1-09：整屏截图完成后的张数/范围（seq 递增），工具页据此提示「共 N 张、其余存入最近截图」。
            "lastScreenShot": [
                "seq": lastScreenShotSeq,
                "count": lastScreenShotCount,
                "scope": lastScreenShotScope
            ] as [String: Any]
        ]
    }

    private func requestPermission(_ params: [String: Any]) -> [String: Any] {
        let kind = (params["kind"] as? String ?? "screen").lowercased()
        if kind == "accessibility" || kind == "ax" {
            let before = AXIsProcessTrusted()
            if !before {
                let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                didPromptAX = true
            }
            let after = AXIsProcessTrusted()
            return ["ok": true, "granted": after,
                    "msg": after ? captureL("已获得辅助功能权限", "Accessibility permission granted")
                                 : captureL("已请求辅助功能权限：请在 系统设置 → 隐私与安全性 → 辅助功能 中勾选「流光拾账」。未授权时长截图将使用手动滚动模式。",
                                            "Accessibility permission requested: enable this app in System Settings → Privacy & Security → Accessibility. Until then, long capture runs in manual-scroll mode.")]
        }
        var granted = screenRecordingAllowed()
        if !granted {
            _ = CGRequestScreenCaptureAccess()
            granted = screenRecordingAllowed()
        }
        return ["ok": true, "granted": granted,
                "msg": granted ? captureL("已获得屏幕录制权限", "Screen Recording permission granted")
                               : permissionMessage()]
    }

    private func openPermissionSettings(_ params: [String: Any]) -> [String: Any] {
        let kind = (params["kind"] as? String ?? "screen").lowercased()
        let anchor = (kind == "accessibility" || kind == "ax") ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            let opened = NSWorkspace.shared.open(url)
            return ["ok": opened, "msg": opened ? captureL("已打开系统设置", "System Settings opened") : captureL("无法打开系统设置", "Failed to open System Settings")]
        }
        return ["ok": false, "msg": captureL("无法打开系统设置", "Failed to open System Settings")]
    }

    // MARK: 主窗口隐藏 / 恢复

    private func isOwnWindow(_ w: NSWindow) -> Bool {
        return w is CaptureOverlayWindow || w is CapturePinPanel || w is CaptureLongBarPanel || w === editorWindow
    }

    private func hideAppWindows() {
        hiddenByCapture = []
        // R-04 P1：录制中触发截图时，录屏控制条（RecorderControlPanel 的 NSPanel）不是截图自己的窗口、
        // 也不属于 isOwnWindow；它没有保护就会被 orderOut，导致计时/暂停/停止看不见。这里把它跳过。
        let controlBarNumber = RecorderModule.shared.controlBarWindowNumber
        for w in NSApp.windows {
            guard captureShouldHideAppWindow(windowNumber: w.windowNumber, isVisible: w.isVisible,
                                             isOwnUI: isOwnWindow(w), keptNumbers: CaptureHold.keptWindowNumbers,
                                             controlBarWindowNumber: controlBarNumber) else { continue }
            hiddenByCapture.append(w)
            w.orderOut(nil)
        }
    }

    /// 截图/选区/整屏/长截图期间：保留启动台浮层与日历 popover 不隐藏、不被自动收起。
    /// owner 区分会话（region/screen/long）：录屏中再截图时互不释放。
    private func beginCaptureHold(_ owner: String = "region") {
        CaptureHold.begin(owner)
    }

    private func releaseCaptureHold(_ owner: String = "region") {
        CaptureHold.end(owner)
    }


    private func restoreAppWindows() {
        let list = hiddenByCapture
        hiddenByCapture = []
        // 用户明确要求（2026-12-30）：截图 / 长截图 / 录屏 / 取消 / 关闭编辑器都**不再把看板主窗口
        // 恢复回桌面、也不激活本应用**——用户需要看板时自己从 Dock / 菜单栏打开。
        // 之前这里把所有隐藏窗口 orderFront 并 NSApp.activate，每次截完图主窗口都被抬到最前。
        // 其它辅助窗口（非主窗口）仍按原样放回，但不激活应用。
        let mainWin = (NSApp.delegate as? AppDelegate)?.window
        for w in list where w !== mainWin {
            w.orderFront(nil)
        }
    }

    private func hideBarIfNeeded(_ s: CaptureLongSession) -> Bool {
        guard let bar = longBarPanel, bar.isVisible else { return false }
        if bar.frame.intersects(s.cocoaRect) {
            bar.orderOut(nil)
            return true
        }
        return false
    }

    private func showBarIfNeeded(_ hidden: Bool, _ s: CaptureLongSession) {
        guard hidden, let bar = longBarPanel else { return }
        _ = s
        bar.orderFrontRegardless()
    }

    // MARK: 历史记录

    private func historyItems() -> [[String: Any]] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: historyFile)),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else { return [] }
        return items
    }

    private func writeHistory(_ items: [[String: Any]]) {
        ensureDirs()
        let obj: [String: Any] = [
            "version": 1,
            "updated": Date().timeIntervalSince1970,
            "items": items
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? d.write(to: URL(fileURLWithPath: historyFile), options: .atomic)
    }

    private func findHistoryItem(_ id: String?) -> [String: Any]? {
        guard let id = id, !id.isEmpty else { return nil }
        return historyItems().first { ($0["id"] as? String) == id }
    }

    private func deleteOwnedFiles(_ item: [String: Any]) {
        let fm = FileManager.default
        if let p = item["path"] as? String, p.hasPrefix(shotsDir + "/") { try? fm.removeItem(atPath: p) }
        if let t = item["thumbPath"] as? String, t.hasPrefix(thumbsDir + "/") { try? fm.removeItem(atPath: t) }
    }

    private func historyListWithThumbs() -> [[String: Any]] {
        var out: [[String: Any]] = []
        for it in historyItems() {
            var d = it
            if let tp = it["thumbPath"] as? String,
               let data = try? Data(contentsOf: URL(fileURLWithPath: tp)) {
                d["thumb"] = "data:image/jpeg;base64," + data.base64EncodedString()
            } else {
                d["thumb"] = ""
            }
            let p = it["path"] as? String ?? ""
            d["exists"] = FileManager.default.fileExists(atPath: p)
            out.append(d)
        }
        return out
    }

    /// 写入内部截图目录 + 历史记录。返回内部路径、PNG 数据等；失败返回 nil。
    /// partial=true 表示长截图达到长度/帧数上限等被截断（P2-03）：历史项写 "partial": true，旧数据无此字段按完整处理。
    private func persistShot(_ image: CGImage, id existingId: String?, source: String,
                             exportPath: String? = nil, partial: Bool = false) -> (id: String, path: String, name: String, png: Data, width: Int, height: Int)? {
        ensureDirs()
        guard let png = CaptureUtil.pngData(from: image) else { return nil }
        let now = Double(Int(Date().timeIntervalSince1970 * 1000))
        let id = (existingId?.isEmpty == false) ? existingId! : newShotID()
        let path = shotsDir + "/shot-" + id + ".png"
        do {
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            return nil
        }
        var thumbPath = ""
        if let thumb = CaptureUtil.thumbJPEG(from: image) {
            let tp = thumbsDir + "/" + id + ".jpg"
            try? thumb.write(to: URL(fileURLWithPath: tp), options: .atomic)
            thumbPath = tp
        }
        var items = historyItems()
        var name = "截图-\(id).png"
        if let idx = items.firstIndex(where: { ($0["id"] as? String) == id }) {
            let old = items[idx]
            name = (old["name"] as? String) ?? name
            var item = old
            item["path"] = path
            item["thumbPath"] = thumbPath
            item["width"] = image.width
            item["height"] = image.height
            item["bytes"] = png.count
            item["source"] = source
            if partial { item["partial"] = true } else { item.removeValue(forKey: "partial") }
            if let ep = exportPath, !ep.isEmpty {
                item["exportPath"] = ep
                item["name"] = (ep as NSString).lastPathComponent
                name = (ep as NSString).lastPathComponent
            }
            item["updatedAt"] = now
            items[idx] = item
        } else {
            if let ep = exportPath, !ep.isEmpty { name = (ep as NSString).lastPathComponent }
            var item: [String: Any] = [
                "id": id,
                "name": name,
                "path": path,
                "thumbPath": thumbPath,
                "createdAt": now,
                "updatedAt": now,
                "width": image.width,
                "height": image.height,
                "bytes": png.count,
                "source": source
            ]
            if let ep = exportPath, !ep.isEmpty { item["exportPath"] = ep }
            if partial { item["partial"] = true }
            items.insert(item, at: 0)
        }
        // 按时间倒序（保留稳定的 createdAt）
        items.sort { (($0["createdAt"] as? NSNumber)?.doubleValue ?? 0) > (($1["createdAt"] as? NSNumber)?.doubleValue ?? 0) }
        writeHistory(items)
        return (id, path, name, png, image.width, image.height)
    }

    private func shotPayload(_ s: (id: String, path: String, name: String, png: Data, width: Int, height: Int)) -> [String: Any] {
        return [
            "ok": true,
            "id": s.id,
            "path": s.path,
            "name": s.name,
            "width": s.width,
            "height": s.height,
            "bytes": s.png.count,
            "dataURL": CaptureUtil.dataURL(fromPNG: s.png)
        ]
    }

    private func historyDelete(_ params: [String: Any]) -> [String: Any] {
        guard let id = params["id"] as? String, !id.isEmpty else {
            return ["ok": false, "msg": captureL("缺少记录 id", "Missing record id")]
        }
        var items = historyItems()
        guard let idx = items.firstIndex(where: { ($0["id"] as? String) == id }) else {
            return ["ok": false, "msg": captureL("记录不存在", "Record not found")]
        }
        let item = items.remove(at: idx)
        deleteOwnedFiles(item)
        writeHistory(items)
        return ["ok": true, "historyCount": items.count]
    }

    private func historyCopy(_ params: [String: Any]) -> [String: Any] {
        guard let item = findHistoryItem(params["id"] as? String) else {
            return ["ok": false, "msg": captureL("记录不存在", "Record not found")]
        }
        let p = item["path"] as? String ?? ""
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: p)) else {
            return ["ok": false, "msg": captureL("图片文件不存在或无法读取", "Image file is missing or unreadable")]
        }
        let ok = writePNGToPasteboard(data)
        return ["ok": ok, "msg": ok ? captureL("已复制到剪贴板", "Copied to clipboard") : captureL("复制到剪贴板失败", "Failed to copy")]
    }

    // MARK: 剪贴板

    private func writePNGToPasteboard(_ data: Data) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        var ok = false
        if pb.setData(data, forType: .png) { ok = true }
        if let img = NSImage(data: data), let tiff = img.tiffRepresentation {
            _ = pb.setData(tiff, forType: .tiff)
        }
        return ok
    }

    private func clipboardImage() -> CGImage? {
        let pb = NSPasteboard.general
        if let imgs = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage], let img = imgs.first {
            var r = NSRect(origin: .zero, size: img.size)
            if let cg = img.cgImage(forProposedRect: &r, context: nil, hints: nil) { return cg }
        }
        if let d = pb.data(forType: .png), let cg = CaptureUtil.cgImage(from: d) { return cg }
        if let d = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: d), let cg = rep.cgImage { return cg }
        return nil
    }

    private func decodeImageParams(_ params: [String: Any]) -> CGImage? {
        if let s = params["dataURL"] as? String, !s.isEmpty {
            return CaptureUtil.decodeBase64Image(s)
        }
        if let s = params["image"] as? String, !s.isEmpty {
            return CaptureUtil.decodeBase64Image(s)
        }
        if let p = params["path"] as? String, !p.isEmpty {
            return CaptureUtil.cgImage(fromFile: p)
        }
        if (params["source"] as? String) == "clipboard" {
            return clipboardImage()
        }
        return nil
    }

    // MARK: 区域 / 全屏截图

    private func startRegionCapture(reply: @escaping ([String: Any]) -> Void) {
        onMain {
            if !self.screenRecordingAllowed() {
                _ = CGRequestScreenCaptureAccess()
                reply(["ok": false, "code": "permission", "msg": self.permissionMessage()])
                return
            }
            if self.overlay?.active == true {
                // 旧选区窗口可能已经不在屏幕上（锁屏、切 Space、系统收走窗口）却仍标记 active，
                // 旧逻辑会一直报「已有选区操作进行中」，用户就卡在截图这一步。
                // 取消旧选区，等它的完成回调清理完（overlay=nil、恢复窗口）后自动重开一次。
                self.overlay?.cancel()
                DispatchQueue.main.async { [weak self] in self?.startRegionCapture(reply: reply) }
                return
            }
            // 2026-12-31（调研 17/18 号 + 用户要求）：单张截图「冻结现有的触发画面」——触发瞬间先把整屏
            // （含本 App 自己的启动台/日历/编辑器等界面）冻结下来，再隐藏窗口；遮罩显示冻结图、选区从冻结图裁。
            // 长截图不做冻结，仍实时逐帧（要滚动）。
            let frozenDisplays = CaptureUtil.captureAllDisplays(refs: CaptureUtil.screenRefs())
            // 截图期间保留启动台/日历窗口不隐藏，并让它们暂停自动收起（截完/取消后还原原状）
            self.beginCaptureHold()
            self.hideAppWindows()
            // 上一轮区域截图若还在交接（覆盖层未收），先收掉，避免叠两个覆盖层。
            self.dismissHeldOverlay()
            let ctrl = CaptureOverlayController()
            ctrl.frozenDisplays = frozenDisplays
            // 区域截图：选区确认后覆盖层先留在原位，等就地编辑器窗口（带底图）已在同位置显示后再收。
            ctrl.holdAfterSelection = true
            self.overlay = ctrl
            let hint = captureL("拖动选择截图区域 · 松开即截取 · Esc 或右键取消", "Drag to select · release to capture · Esc or right-click to cancel")
            // 注意：这里不能 weak ctrl —— 回调里要把它交接给 heldOverlay；
            // onDone 在 finish() 里先置 nil 再异步调用，闭包不会和 controller 形成环。
            ctrl.show(hint: hint, longMode: false) { [weak self] rect in
                guard let self = self else { return }
                // 身份安全：只清理自己这一轮选区，别把后面新开的选区状态弄丢。
                let mine = (self.overlay === ctrl)
                if mine { self.overlay = nil }
                if !mine {
                    self.releaseCaptureHold()
                    reply(["ok": false, "cancelled": true, "msg": captureL("已取消截图", "Capture cancelled")])
                    return
                }
                guard let rect = rect else {
                    self.restoreAppWindows()
                    self.releaseCaptureHold()
                    reply(["ok": false, "cancelled": true, "msg": captureL("已取消截图", "Capture cancelled")])
                    return
                }
                // 无缝交接第一步：覆盖层不收起，切到「选区外压暗 + 选区画面」（与编辑器底图同一画面，
                // 去掉边框/提示条/尺寸标签免得被截进去），立刻截取。截图、编码、落盘期间覆盖层一直在，
                // 屏幕上没有任何空窗；拿到图后由 handOffRegionToInPlaceEditor 在原位建编辑器。
                let t0 = Date().timeIntervalSince1970 * 1000
                self.inPlaceTransition = ["releaseAtMs": t0, "captureMs": -1.0,
                                          "editorOnScreenMs": -1.0, "overlayClosedMs": -1.0]
                ctrl.settleForHandoff()
                self.heldOverlay = ctrl
                // 去掉边框/提示条后等一帧（≈16ms）再截，保证截到的画面里不含选区 UI。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    let refs = CaptureUtil.screenRefs()
                    let frozen = ctrl.frozenDisplays
                    self.longQueue.async {
                        let img = CaptureUtil.captureRegion(cocoaRect: rect, refs: refs, frozen: frozen)
                        DispatchQueue.main.async {
                            self.inPlaceTransition["captureMs"] = Date().timeIntervalSince1970 * 1000 - t0
                            guard let img = img else {
                                self.dismissHeldOverlay()
                                self.restoreAppWindows()
                                self.releaseCaptureHold()
                                let perm = !self.screenRecordingAllowed()
                                reply(["ok": false, "code": perm ? "permission" : "captureFailed",
                                       "msg": perm ? self.permissionMessage()
                                                   : captureL("截图失败：未获取到屏幕画面，请重试", "Capture failed: no screen image was returned. Please try again.")])
                                return
                            }
                            // 截到图立刻把覆盖层定格为这张图：从这一刻起到编辑器底图 onscreen，画面与底图同图同位，
                            // 不再显示实时桌面（避免视频/光标/滚动内容在交接期间变化造成跳变）。
                            ctrl.freezeSelection(img)
                            self.releaseCaptureHold()
                            if self.editorWindow != nil {
                                // 已有编辑器（可能带未保存标注）：退回原路径，由 openEditorAction 先确认再替换。
                                self.dismissHeldOverlay()
                                self.persistAndReplyRegionShot(img, rect: rect, reply: reply)
                            } else {
                                self.handOffRegionToInPlaceEditor(img, rect: rect, reply: reply)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 收起仍留在屏幕上的选区覆盖层（编辑器窗口已经 onscreen 之后才调用；失败/取消也要收）。
    private func dismissHeldOverlay() {
        heldOverlay?.closeHeld()
        heldOverlay = nil
        if let t0 = inPlaceTransition["releaseAtMs"] as? Double,
           (inPlaceTransition["overlayClosedMs"] as? Double ?? -1) < 0 {
            inPlaceTransition["overlayClosedMs"] = Date().timeIntervalSince1970 * 1000 - t0
        }
    }

    /// 区域截图落盘并把结果回给调用方（旧路径：已有编辑器或无法就地时）。打开编辑器仍由调用方
    /// （hotkeyCapture → openEditorAction）负责，先走未保存标注的替换确认。
    private func persistAndReplyRegionShot(_ img: CGImage, rect: NSRect, reply: @escaping ([String: Any]) -> Void) {
        self.longQueue.async {
            guard let stored = self.persistShot(img, id: nil, source: "region") else {
                DispatchQueue.main.async {
                    self.restoreAppWindows()
                    reply(["ok": false, "msg": captureL("截图已生成，但写入截图目录失败，请检查磁盘空间与目录权限", "Captured, but failed to write into the capture folder. Check disk space and permissions.")])
                }
                return
            }
            DispatchQueue.main.async {
                var payload = self.shotPayload(stored)
                payload["inPlace"] = true
                payload["rect"] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
                reply(payload)
            }
        }
    }

    /// 区域截图的无缝交接：覆盖层当前已定格为「压暗 + 选区画面」。先在原位置建出就地编辑器窗口
    /// （透明全屏窗 + 底图同图同位 + WKWebView），makeKeyAndOrderFront 之后才收起覆盖层（先新后旧）；
    /// 图片编码、落盘、页面数据准备都在后台完成。全程不经过「覆盖层关闭 → 0.08s 延迟 → 异步截图 →
    /// 落盘 → JS 往返 → 再建窗口」的空窗链路，也不重新激活本应用。
    private func handOffRegionToInPlaceEditor(_ img: CGImage, rect: NSRect, reply: @escaping ([String: Any]) -> Void) {
        guard let geometry = self.inPlaceGeometry(rect: rect, image: img, dim: true) else {
            self.dismissHeldOverlay()
            self.persistAndReplyRegionShot(img, rect: rect, reply: reply)
            return
        }
        self.longQueue.async {
            guard let png = CaptureUtil.pngData(from: img),
                  let stored = self.persistShot(img, id: nil, source: "region") else {
                DispatchQueue.main.async {
                    self.dismissHeldOverlay()
                    self.restoreAppWindows()
                    reply(["ok": false, "msg": captureL("截图已生成，但写入截图目录失败，请检查磁盘空间与目录权限", "Captured, but failed to write into the capture folder. Check disk space and permissions.")])
                }
                return
            }
            var initObj: [String: Any] = [
                "dataURL": CaptureUtil.dataURL(fromPNG: png),
                "path": stored.path,
                "id": stored.id,
                "name": stored.name,
                "lang": captureIsZH() ? "zh" : "en",
                // P2-07：编辑器长截图按钮的 tooltip 要显示当前方向（来自原生记忆 liuguang.capture.longMode）。
                "longMode": (UserDefaults.standard.string(forKey: "liuguang.capture.longMode") == "horizontal") ? "horizontal" : "vertical",
                "width": img.width,
                "height": img.height
            ]
            for (k, v) in geometry { initObj[k] = v }
            guard let initData = try? JSONSerialization.data(withJSONObject: initObj, options: []),
                  let initJSON = String(data: initData, encoding: .utf8) else {
                DispatchQueue.main.async {
                    self.dismissHeldOverlay()
                    self.restoreAppWindows()
                    reply(["ok": false, "msg": captureL("图片数据序列化失败", "Failed to serialize image data")])
                }
                return
            }
            DispatchQueue.main.async {
                self.openEditorActionNow(initJSON: initJSON, inPlaceGeometry: geometry,
                                         width: img.width, height: img.height, image: img) { res in
                    var out = res
                    if (res["ok"] as? Bool) == true {
                        out["editorOpened"] = true
                        out["inPlace"] = true
                        out["path"] = stored.path
                        out["id"] = stored.id
                        out["name"] = stored.name
                        if let t0 = self.inPlaceTransition["releaseAtMs"] as? Double {
                            self.inPlaceTransition["editorOnScreenMs"] = Date().timeIntervalSince1970 * 1000 - t0
                        }
                        // 编辑器窗口已在原位 onscreen。等下一个 runloop 再收覆盖层：让新窗口的底图先被
                        // 窗口服务器画出来，再撤旧的（旧窗仍在下面垫着），任何一帧都不会露出桌面。
                        DispatchQueue.main.async { self.dismissHeldOverlay() }
                    }
                    reply(out)
                }
            }
        }
    }

    private func captureScreenMode(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            // 防连点：整屏截图有一小段隐藏窗口等系统截屏的时间，期间再次触发会再次调用
            // hideAppWindows() 把「被隐藏的窗口」列表清掉，取消后就再也找不回主窗口。
            if self.screenCaptureBusy {
                reply(["ok": false, "code": "busy", "msg": captureL("正在截图，请稍候", "A screenshot is already being captured")])
                return
            }
            if !self.screenRecordingAllowed() {
                _ = CGRequestScreenCaptureAccess()
                reply(["ok": false, "code": "permission", "msg": self.permissionMessage()])
                return
            }
            self.screenCaptureBusy = true
            // 卡死兜底：任何异常都不应让「截图进行中」永久占位
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.screenCaptureBusy = false }
            let scope = (params["scope"] as? String ?? "current").lowercased()
            let refs = CaptureUtil.screenRefs()
            if refs.isEmpty {
                self.screenCaptureBusy = false
                reply(["ok": false, "msg": captureL("没有可用的屏幕", "No display available")])
                return
            }
            let mouse = NSEvent.mouseLocation
            var targets: [CaptureScreenRef] = []
            if scope == "all" {
                targets = refs
            } else if let t = refs.first(where: { $0.frame.contains(mouse) }) {
                targets = [t]
            } else if let main = NSScreen.main, let t = refs.first(where: { $0.frame == main.frame }) {
                targets = [t]
            } else if let f = refs.first {
                targets = [f]
            }
            // 整屏截图同样保留启动台/日历（隐藏前登记 kept 并置 hold）。
            // 冻结/取样必须在 hideAppWindows 之前：先把触发瞬间的整屏画面（含启动台/日历等本 App 界面）
            // 抓下来，再隐藏其它窗口；成图用这份冻结图，不依赖隐藏后的窗口合成。
            // 先等 0.32s 让延时截图到点时刚 orderOut 的编辑器从屏幕合成里消失，再冻结（此时尚未隐藏任何窗口）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                self.beginCaptureHold("screen")
                let frozen = CaptureUtil.captureAllDisplays(refs: targets)
                self.hideAppWindows()
                self.longQueue.async {
                    var images: [CGImage] = []
                    for t in targets {
                        if let img = frozen[t.id] { images.append(img) }
                        else if let img = CaptureUtil.captureDisplay(t) { images.append(img) }
                    }
                    DispatchQueue.main.async {
                        self.restoreAppWindows()
                        self.releaseCaptureHold("screen")
                        self.screenCaptureBusy = false
                        if images.isEmpty {
                            let perm = !self.screenRecordingAllowed()
                            reply(["ok": false, "code": perm ? "permission" : "captureFailed",
                                   "msg": perm ? self.permissionMessage()
                                               : captureL("截图失败：未获取到屏幕画面，请重试", "Capture failed: no screen image was returned. Please try again.")])
                            return
                        }
                        var out: [[String: Any]] = []
                        let source = scope == "all" ? "screenAll" : "screen"
                        for img in images {
                            if let stored = self.persistShot(img, id: nil, source: source) {
                                out.append(self.shotPayload(stored))
                            }
                        }
                        if out.isEmpty {
                            reply(["ok": false, "msg": captureL("截图已生成，但写入截图目录失败", "Captured, but failed to write into the capture folder")])
                            return
                        }
                        self.screenCaptureBusy = false
                        var payload: [String: Any] = ["ok": true, "images": out, "count": out.count]
                        for (k, v) in out[0] { payload[k] = v }
                        reply(payload)
                    }
                }
            }
        }
    }

    // MARK: 延时截图（倒计时 → 隐藏自身 → 现有整屏截图 → 打开编辑器）
    //
    // 约定（与 editor.js 对齐）：
    //   bridgeCall('capture.delayedCapture', { seconds: 3|5, scope?: 'current'|'all' })
    //     → Promise 在截图完成并打开新编辑器后才 resolve；
    //       成功 {ok:true, ...整屏截图 payload}；失败 {ok:false, code, msg}；
    //       倒计时中被取消/被新的延时请求覆盖 {ok:false, cancelled:true, code, msg}。
    //   bridgeCall('capture.cancelDelayedCapture', {})
    //     → 立即返回 {ok:true, cancelled:true}（没有等待中的任务时返回 ok:false, code:"noTask"）。
    // 同一时间只允许一个延时任务：倒计时中重复调用 delayedCapture 会取消旧任务（旧 Promise 收到
    // cancelled/superseded）并重新倒计时；已到点正在截图（delayedCaptureRunning）时重复调用直接拒绝 busy。
    // 倒计时 HUD 由原生画（非激活面板，剩 N 秒 + 取消按钮），同时监听 Esc；到点先关 HUD 并隐藏编辑器，
    // 再复用现有整屏截图 captureScreenMode（内含权限检查、hideAppWindows、restoreAppWindows）。
    private func delayedCaptureAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            if self.delayedCaptureRunning {
                reply(["ok": false, "code": "busy",
                       "msg": captureL("正在截图，请稍候", "A screenshot is already being captured")])
                return
            }
            if let reason = RecorderModule.shared.captureBlockReason() {
                self.showCaptureHint(reason)
                reply(["ok": false, "code": "recorderBusy", "msg": reason])
                return
            }
            if !self.screenRecordingAllowed() {
                _ = CGRequestScreenCaptureAccess()
                reply(["ok": false, "code": "permission", "msg": self.permissionMessage()])
                return
            }
            // 重复调用 = 覆盖：取消旧倒计时并让旧 Promise 以 cancelled/superseded 结束。
            self.cancelPendingDelayedCapture(reason: "superseded", notify: true)
            let seconds = self.delayedCaptureSecondsParam(params)
            let rawScope = (params["scope"] as? String ?? "current").lowercased()
            self.delayedCaptureScope = (rawScope == "all") ? "all" : "current"
            self.delayedCaptureReply = reply
            self.beginDelayedCountdown(seconds: seconds)
        }
    }

    /// seconds 缺省 / 非法（非数字、NaN、无穷）时用默认 5 秒；合法值夹到 1–30 秒（四舍五入取整）。
    private func delayedCaptureSecondsParam(_ params: [String: Any]) -> Int {
        var value: Double?
        if let n = params["seconds"] as? NSNumber {
            value = n.doubleValue
        } else if let s = params["seconds"] as? String {
            value = Double(s)
        }
        if let v = value, v.isFinite {
            return max(1, min(30, Int(v.rounded())))
        }
        return 5
    }

    private func beginDelayedCountdown(seconds: Int) {
        delayedCaptureSeconds = seconds
        delayedCaptureDeadline = Date().addingTimeInterval(TimeInterval(seconds))
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let panel = CaptureDelayCountdownPanel(screen: screen, seconds: seconds, zh: captureIsZH())
            panel.onCancel = { [weak self] in self?.cancelDelayedCaptureInteractively() }
            delayedCaptureCountdown = panel
            panel.show()
        }
        // 本 App 内（编辑器窗口是 key）：Esc 直接取消并消费掉事件，避免页面也处理一遍。
        delayedCaptureLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 53 {
                self?.cancelDelayedCaptureInteractively()
                return nil
            }
            return ev
        }
        // 用户切到别的 App 等倒计时：只有已授辅助功能权限时才收得到全局 Esc；否则点 HUD 的「取消截图」。
        if AXIsProcessTrusted() {
            delayedCaptureGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                if ev.keyCode == 53 {
                    DispatchQueue.main.async { self?.cancelDelayedCaptureInteractively() }
                }
            }
        }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.tickDelayedCountdown()
        }
        delayedCaptureTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func tickDelayedCountdown() {
        guard let deadline = delayedCaptureDeadline, delayedCaptureReply != nil, !delayedCaptureRunning else { return }
        let remain = deadline.timeIntervalSinceNow
        if remain <= 0 {
            clearDelayedTimerAndHUD()
            fireDelayedCapture()
            return
        }
        let s = max(1, Int(ceil(remain)))
        if s != delayedCaptureSeconds {
            delayedCaptureSeconds = s
            delayedCaptureCountdown?.update(seconds: s)
        }
    }

    private func clearDelayedTimerAndHUD() {
        delayedCaptureTimer?.invalidate()
        delayedCaptureTimer = nil
        delayedCaptureDeadline = nil
        stopDelayedCountdownHUD()
    }

    private func stopDelayedCountdownHUD() {
        if let m = delayedCaptureLocalMonitor { NSEvent.removeMonitor(m); delayedCaptureLocalMonitor = nil }
        if let m = delayedCaptureGlobalMonitor { NSEvent.removeMonitor(m); delayedCaptureGlobalMonitor = nil }
        delayedCaptureCountdown?.dismiss()
        delayedCaptureCountdown = nil
    }

    /// 取消等待中的倒计时任务；notify=true 时给挂起的 bridge 调用回 cancelled 结果。
    private func cancelPendingDelayedCapture(reason: String, notify: Bool) {
        let pending = delayedCaptureReply
        delayedCaptureReply = nil
        clearDelayedTimerAndHUD()
        guard notify, let reply = pending else { return }
        let msg = reason == "superseded"
            ? captureL("已被新的延时截图取代", "Superseded by a new delayed capture")
            : captureL("已取消延时截图", "Delayed capture cancelled")
        reply(["ok": false, "cancelled": true, "code": reason, "msg": msg])
    }

    /// HUD 取消按钮 / Esc（本地或全局监听）共用。
    private func cancelDelayedCaptureInteractively() {
        guard !delayedCaptureRunning, delayedCaptureReply != nil else { return }
        cancelPendingDelayedCapture(reason: "cancelled", notify: true)
    }

    /// bridge 的 cancelDelayedCapture：只取消倒计时中的任务；已经到点开始截图时返回 busy（无法取消）。
    private func cancelDelayedCaptureAction() -> [String: Any] {
        if delayedCaptureRunning {
            return ["ok": false, "code": "busy",
                    "msg": captureL("截图已开始，无法取消", "The screenshot has already started; it cannot be cancelled")]
        }
        guard delayedCaptureReply != nil else {
            return ["ok": false, "cancelled": false, "code": "noTask",
                    "msg": captureL("没有等待中的延时截图", "No delayed capture is pending")]
        }
        cancelPendingDelayedCapture(reason: "cancelled", notify: true)
        return ["ok": true, "cancelled": true]
    }

    /// 倒计时结束：先隐藏编辑器（hideAppWindows 会保留 editorWindow，所以单独处理），
    /// 再走现有整屏截图 captureScreenMode；截完恢复编辑器并按现有 openEditorAction 打开新图。
    private func fireDelayedCapture() {
        guard let reply = delayedCaptureReply else { return }
        delayedCaptureReply = nil
        if let reason = RecorderModule.shared.captureBlockReason() {
            showCaptureHint(reason)
            reply(["ok": false, "code": "recorderBusy", "msg": reason])
            return
        }
        if !screenRecordingAllowed() {
            _ = CGRequestScreenCaptureAccess()
            reply(["ok": false, "code": "permission", "msg": permissionMessage()])
            return
        }
        delayedCaptureRunning = true
        var editorWasHidden = false
        if let w = editorWindow, w.isVisible {
            w.orderOut(nil)
            editorWasHidden = true
        }
        let scope = delayedCaptureScope
        captureScreenMode(["scope": scope]) { [weak self] r in
            guard let self = self else { return }
            self.delayedCaptureRunning = false
            if editorWasHidden, let w = self.editorWindow, !w.isVisible {
                w.orderFront(nil)
            }
            guard (r["ok"] as? Bool) == true else {
                reply(r)
                return
            }
            // 与 hotkeyScreenCapture 保持一致的整屏计数/提示（工具页轮询 capture.status → lastScreenShot）。
            let count = (r["count"] as? NSNumber)?.intValue
                ?? (r["images"] as? [[String: Any]])?.count ?? 1
            self.lastScreenShotCount = max(1, count)
            self.lastScreenShotScope = (scope == "all") ? "all" : "current"
            self.lastScreenShotSeq += 1
            if scope == "all" {
                let n = max(1, count)
                let msg = n > 1
                    ? captureL("已截取所有屏幕共 \(n) 张：第 1 张已打开编辑器，其余 \(n - 1) 张存入「最近截图」",
                               "\(n) screens captured: first opened in the editor, others in Recent Screenshots")
                    : captureL("已截取所有屏幕（1 张），已打开编辑器", "Captured all screens (1): opened in the editor")
                self.showCaptureHint(msg, duration: 4.0)
            }
            // 复用现有编辑器入口：旧编辑器有未保存标注时走原有三选一确认，确认后替换/复用窗口。
            self.openEditorAction(r) { er in
                var out = r
                let opened = (er["ok"] as? Bool) == true
                out["editorOpened"] = opened
                if !opened { out["editorResult"] = er }
                reply(out)
            }
        }
    }

    // MARK: 打开编辑器

    private func findEditorHTML() -> String? {
        let candidates = [
            featureResourceDir("capture") + "/editor.html",
            kResDir + "/features/capture/editor.html",
            kSupport + "/构建资源/features/capture/editor.html"
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// 就地编辑器几何（设计规范 04 §2.3）：工具栏单排 44px 高；
    /// 宽 min(屏幕宽 ≤1500 ? 1090 : 1430, 屏幕宽 - 4)；双排高 76（底部留白 10）；挂选区下方 6px，放不下挂上方，再不行压屏幕底部。
    private func inPlaceGeometry(rect r: NSRect, image cg: CGImage, dim: Bool) -> [String: Any]? {
        guard r.width > 20, r.height > 20,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(r) }),
              cg.width > 0, screen.frame.width > 320 else { return nil }
        let sf = screen.frame
        let barH: CGFloat = 76      // 双排（行高 28、行距 2、上 6 下 10 padding、边框 2；底部留白 10，见 editor.css）
        let gap: CGFloat = 6
        // 工具条宽度按规范取「刚好放下一排控件」：≤1500 屏动作只留图标约 1090；>1500 显示文字约 1430；
        // 永远不超过屏幕宽度（两侧各留 2pt）。
        let barW = min(sf.width <= 1500 ? 1090 : 1430, sf.width - 4)
        // 相对选区水平居中，再夹在屏幕内：小选区时工具条不会偏到一边，也不会出屏。
        var barX = r.midX - barW / 2
        barX = max(sf.minX + 2, min(barX, sf.maxX - barW - 2))
        let screenH = sf.height
        let stageTop = sf.maxY - r.maxY          // 窗口顶边起算（对应 CSS 坐标）
        let stageLeft = r.minX - sf.minX
        let stageBottom = stageTop + r.height
        let barTop: CGFloat
        if stageBottom + gap + barH <= screenH - 2 {
            barTop = stageBottom + gap            // 选区下方
        } else if stageTop - gap - barH >= 2 {
            barTop = stageTop - gap - barH        // 下方放不下，挂到上方
        } else {
            barTop = max(2, screenH - barH - 8)   // 几乎占满整屏：压在屏幕底部
        }
        let scale = r.width / CGFloat(cg.width)
        return [
            "inPlace": true,
            "inPlaceDim": dim,
            "inPlaceScale": Double(scale),
            "inPlaceWidth": Double(r.width),
            "inPlaceHeight": Double(CGFloat(cg.height) * scale),
            "inPlaceOffsetX": Double(stageLeft),
            "inPlaceTop": Double(stageTop),
            "inPlaceBarLeft": Double(barX - sf.minX),
            "inPlaceBarWidth": Double(barW),
            "inPlaceBarTop": Double(barTop),
            "inPlaceScreen": [Double(sf.minX), Double(sf.minY), Double(sf.width), Double(sf.height)],
            "inPlaceRect": [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
        ]
    }

    private func openEditorAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            var dataURL = params["dataURL"] as? String ?? ""
            let path = params["path"] as? String ?? ""
            let id = params["id"] as? String
            let name = params["name"] as? String
            if dataURL.isEmpty, !path.isEmpty {
                if let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                    let lower = path.lowercased()
                    let mime = (lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")) ? "image/jpeg"
                        : (lower.hasSuffix(".gif") ? "image/gif" : "image/png")
                    dataURL = "data:" + mime + ";base64," + data.base64EncodedString()
                }
            }
            guard !dataURL.isEmpty, let cg = CaptureUtil.decodeBase64Image(dataURL) else {
                self.restoreAppWindows()
                reply(["ok": false, "msg": captureL("缺少可用的图片数据", "No usable image data")])
                return
            }
            // 区域截图：编辑器贴回截图原位（就地编辑）：窗口铺满所在屏幕，选区之外压暗，
            // 动作条 / 工具条挂在选区下方（放不下就上方），点选区外或按 Esc 即关闭。
            let wantsInPlace = (params["inPlace"] as? Bool) ?? false
            let inPlaceDim = (params["inPlaceDim"] as? Bool) ?? true
            var inPlaceGeometry: [String: Any]? = nil
            if wantsInPlace, let nums = params["rect"] as? [NSNumber], nums.count == 4 {
                let r = NSRect(x: CGFloat(truncating: nums[0]), y: CGFloat(truncating: nums[1]),
                               width: CGFloat(truncating: nums[2]), height: CGFloat(truncating: nums[3]))
                inPlaceGeometry = self.inPlaceGeometry(rect: r, image: cg, dim: inPlaceDim)
            }
            var initObj: [String: Any] = [
                "dataURL": dataURL,
                "path": path,
                "id": id ?? "",
                "name": name ?? self.defaultExportName(),
                "lang": captureIsZH() ? "zh" : "en",
                // P2-07：编辑器长截图按钮的 tooltip 要显示当前方向（来自原生记忆 liuguang.capture.longMode）。
                "longMode": (UserDefaults.standard.string(forKey: "liuguang.capture.longMode") == "horizontal") ? "horizontal" : "vertical",
                "width": cg.width,
                "height": cg.height,
                // A4：partial 质量标记透传到编辑器（顶部提示条）；缺省 false / 空。
                "partial": (params["partial"] as? Bool) ?? false,
                "partialReason": params["partialReason"] as? String ?? ""
            ]
            if (params["pinEdit"] as? Bool) == true { initObj["pinEdit"] = true }
            // P0-2：长截图「裁剪」进入编辑器时指定初始工具（crop）；编辑器 loadImage 时应用。
            if let it = params["initialTool"] as? String, !it.isEmpty { initObj["initialTool"] = it }
            if let g = inPlaceGeometry {
                for (k, v) in g { initObj[k] = v }
            }
            guard let initData = try? JSONSerialization.data(withJSONObject: initObj, options: []),
                  let initJSON = String(data: initData, encoding: .utf8) else {
                self.restoreAppWindows()
                reply(["ok": false, "msg": captureL("图片数据序列化失败", "Failed to serialize image data")])
                return
            }
            // 有未保存标注时，先走与「关闭」按钮相同的三选一确认；用户取消则保留当前编辑器与标注，
            // 新图不打开。确认后（保存 / 不保存）才继续替换或新开窗口。
            let newW = cg.width, newH = cg.height
            let newImage = cg
            self.confirmEditorDirtyChoice { [weak self] proceed in
                guard let self = self else { return }
                guard proceed else {
                    if self.editorWindow == nil { self.restoreAppWindows() }
                    reply(["ok": false, "cancelled": true,
                           "msg": captureL("已取消：保留当前标注", "Canceled; current annotations kept")])
                    return
                }
                self.openEditorActionNow(initJSON: initJSON, inPlaceGeometry: inPlaceGeometry,
                                         width: newW, height: newH, image: newImage, reply: reply)
            }
        }
    }

    private func openEditorActionNow(initJSON: String, inPlaceGeometry: [String: Any]?,
                                     width: Int, height: Int, image cg: CGImage,
                                     reply: @escaping ([String: Any]) -> Void) {
        // 就地与普通编辑器不能相互复用：先关掉旧的那个，避免小窗套大图或位置错乱。
        // 关之前已经在 confirmEditorDirtyChoice 里处理过未保存确认。
        if inPlaceGeometry != nil || self.editorInPlace {
            if let old = self.editorWindow {
                old.delegate = nil
                old.close()
                self.editorWindow = nil
                self.editorWebView = nil
                self.editorBridge = nil
                self.editorInPlace = false
                HotkeyCenter.shared.setWebTextInputFocused(false, source: "capture")
                // 若被替换的是钉图就地编辑窗口：没有提交就恢复原钉图（取消），不丢引用。
                if self.pinEditPanel != nil { self.finishPinEditAfterEditorClosed() }
            }
        }
            if inPlaceGeometry == nil, !self.editorInPlace, let win = self.editorWindow, let wv = self.editorWebView {
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
                // 换图会重置标注与文字输入状态，先清掉旧页面可能残留的输入焦点标记。
                HotkeyCenter.shared.setWebTextInputFocused(false, source: "capture")
                wv.evaluateJavaScript("window.__captureSetImage && window.__captureSetImage(\(initJSON))") { _, _ in }
                reply(["ok": true, "reused": true, "width": width, "height": height])
                return
            }
            guard let html = self.findEditorHTML() else {
                self.restoreAppWindows()
                reply(["ok": false, "msg": captureL("找不到编辑器页面（features/capture/editor.html），请检查安装包是否完整", "Editor page (features/capture/editor.html) not found; the installation may be incomplete.")])
                return
            }
            let dir = URL(fileURLWithPath: html).deletingLastPathComponent()
            let config = WKWebViewConfiguration()
            let bridge = CaptureBridgeHandler(module: self)
            config.userContentController.add(bridge, name: "captureBridge")
            let script = WKUserScript(source: "window.__CAPTURE_INIT__ = \(initJSON);",
                                      injectionTime: .atDocumentStart, forMainFrameOnly: true)
            config.userContentController.addUserScript(script)

            var rect = NSRect(x: 0, y: 0, width: 1240, height: 860)
            if let nums = inPlaceGeometry?["inPlaceScreen"] as? [Double], nums.count == 4 {
                rect = NSRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
            }
            let win: NSWindow
            if inPlaceGeometry == nil {
                // H-23：普通编辑器初始 1240×860 在 1280×800 / 副屏可能超出可见范围。
                // 先按主屏 visibleFrame 收紧（四周留 24pt），再在 visibleFrame 内居中；minSize 也不超过可见范围。
                let screen = NSScreen.main ?? NSScreen.screens.first
                let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
                let probe = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
                probe.isReleasedWhenClosed = false
                let margin: CGFloat = 24
                let maxW = max(320, vis.width - margin), maxH = max(240, vis.height - margin)
                let origFrame = probe.frame
                let fr = clampEditorFrame(origFrame, in: vis, margin: margin)
                let fw = fr.width, fh = fr.height
                probe.setFrame(fr, display: false)
                probe.close()
                lastEditorWindowMetrics = [
                    "requestedContent": [1240.0, 860.0],
                    "screenName": screen?.localizedName ?? "",
                    "screenFrame": rectNums(screen?.frame ?? .zero),
                    "visibleFrame": rectNums(vis),
                    "frameAfterClamp": rectNums(probe.frame),
                    "contentAfterClamp": rectNums(probe.contentLayoutRect),
                    "margin": Double(margin),
                    "clampedWidth": fw < fr.width,
                    "clampedHeight": fh < fr.height,
                    "minSize": [Double(min(940, maxW)), Double(min(600, maxH))]
                ]
                rect = NSRect(origin: .zero, size: probe.frame.size)
            }
            if inPlaceGeometry != nil {
                // 透明全屏窗口：页面把选区以外的区域压暗；选区图像按原位置 1:1 贴回。
                let w = CaptureOverlayWindow(contentRect: rect, styleMask: [.borderless],
                                             backing: .buffered, defer: false)
                w.isOpaque = false
                w.backgroundColor = .clear
                w.hasShadow = false
                w.level = .screenSaver
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                w.isMovable = false
                w.acceptsMouseMovedEvents = true
                w.title = captureL("截图标注", "Annotate Screenshot")
                win = w
            } else {
                let w = NSWindow(contentRect: rect,
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
                w.title = captureL("截图标注", "Annotate Screenshot")
                if let ms = lastEditorWindowMetrics["minSize"] as? [Double], ms.count == 2 {
                    w.minSize = NSSize(width: ms[0], height: ms[1])
                } else {
                    w.minSize = NSSize(width: 940, height: 600)
                }
                if let fr = lastEditorWindowMetrics["frameAfterClamp"] as? [Double], fr.count == 4 {
                    w.setFrame(NSRect(x: fr[0], y: fr[1], width: fr[2], height: fr[3]), display: false)
                } else {
                    w.center()
                }
                win = w
            }
            win.isReleasedWhenClosed = false
            win.delegate = self
            let wv = WKWebView(frame: NSRect(origin: .zero, size: rect.size), configuration: config)
            wv.autoresizingMask = [.width, .height]
            if inPlaceGeometry != nil {
                // 必须让 WKWebView 真透明，否则压暗层会盖成一块灰板、看不到当前页面。
                // responds(to: "setDrawsBackground:") 永远返回 false，这里直接走 KVC。
                wv.wantsLayer = true
                wv.layer?.backgroundColor = NSColor.clear.cgColor
                wv.setValue(false, forKey: "drawsBackground")
                wv.underPageBackgroundColor = .clear
                // 页面加载完成前先由底图呈现「选区外压暗 + 选区截图」，避免选区层消失后空窗/白屏闪一下。
                if let nums = inPlaceGeometry?["inPlaceRect"] as? [Double], nums.count == 4,
                   let snums = inPlaceGeometry?["inPlaceScreen"] as? [Double], snums.count == 4 {
                    let holder = NSView(frame: NSRect(origin: .zero, size: rect.size))
                    holder.autoresizingMask = [.width, .height]
                    holder.wantsLayer = true
                    let bg = CaptureInPlaceBackdropView(frame: NSRect(origin: .zero, size: rect.size))
                    bg.autoresizingMask = [.width, .height]
                    bg.wantsLayer = true
                    bg.stage = NSRect(x: CGFloat(nums[0] - snums[0]), y: CGFloat(nums[1] - snums[1]),
                                      width: CGFloat(nums[2]), height: CGFloat(nums[3]))
                    bg.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    let dim = (inPlaceGeometry?["inPlaceDim"] as? Bool) ?? true
                    bg.dim = dim
                    self.lastInPlaceBackdropDim = dim
                    holder.addSubview(bg)
                    holder.addSubview(wv)
                    win.contentView = holder
                } else {
                    win.contentView = wv
                }
            } else {
                win.contentView = wv
            }
            self.editorWindow = win
            self.editorWebView = wv
            self.editorBridge = bridge
            self.editorInPlace = (inPlaceGeometry != nil)
            if inPlaceGeometry == nil {
                // 普通编辑器（整屏/历史打开）：淡入，避免窗口「啪」地弹出
                NSApp.activate(ignoringOtherApps: true)
                win.alphaValue = 0
                win.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.16
                    win.animator().alphaValue = 1
                }, completionHandler: nil)
            } else {
                // 就地编辑器：不重新激活/不抬主窗口——选区覆盖层时应用已经是前台，直接让新窗成为 key。
                win.makeKeyAndOrderFront(nil)
                win.makeFirstResponder(wv)
            }
            wv.loadFileURL(URL(fileURLWithPath: html), allowingReadAccessTo: dir)
            reply(["ok": true, "reused": false, "width": width, "height": height])
    }

    private func openEditorInternal(dataURL: String, path: String, id: String, name: String, initialTool: String = "",
                                    partial: Bool = false, partialReason: String = "") {
        var params: [String: Any] = ["dataURL": dataURL, "path": path, "id": id, "name": name,
                                     "partial": partial, "partialReason": partialReason]
        if !initialTool.isEmpty { params["initialTool"] = initialTool }
        openEditorAction(params) { _ in }
    }

    func sendEditorReply(id: Int, obj: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{\"ok\":false}".utf8)
        let b64 = data.base64EncodedString()
        let js = "window.__captureReply && window.__captureReply(\(id), '\(b64)')"
        DispatchQueue.main.async { [weak self] in
            self?.editorWebView?.evaluateJavaScript(js) { _, _ in }
        }
    }

    // MARK: 保存 / 复制 / 贴图

    // 自动命名 + 同名自动追加 -2 / -3（不覆盖已有文件）。
    private func uniqueSaveURL(in dir: String, name: String) -> URL {
        let fm = FileManager.default
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = dir + "/" + name
        var i = 2
        while fm.fileExists(atPath: candidate) {
            candidate = dir + "/" + base + "-\(i)" + (ext.isEmpty ? "" : "." + ext)
            i += 1
        }
        return URL(fileURLWithPath: candidate)
    }

    /// 自动保存到设置里的保存目录：不弹面板、不覆盖同名（追加 -2/-3），同时更新截图历史。
    private func saveImageToSaveDir(_ image: CGImage, png: Data, id: String?, source: String,
                                    reply: @escaping ([String: Any]) -> Void) {
        let dir = saveDirPath()
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        } catch {
            reply(["ok": false, "msg": captureL("无法创建保存目录：\(dir)（\(error.localizedDescription)）",
                                               "Could not create the save folder: \(dir) (\(error.localizedDescription))")])
            return
        }
        let url = uniqueSaveURL(in: dir, name: defaultExportName())
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            reply(["ok": false, "msg": captureL("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)")])
            return
        }
        let stored = persistShot(image, id: id, source: source, exportPath: url.path)
        var out: [String: Any] = ["ok": true, "path": url.path, "savedPath": url.path,
                                  "name": url.lastPathComponent, "auto": true]
        if let s = stored {
            out["id"] = s.id
            out["historyPath"] = s.path
            if let ep = pinEditPanel, s.id == pinEditId {
                updatePinPanelImage(ep, image: image, shotId: s.id, shotName: s.name)
                pinEditDone = true
                out["pinUpdated"] = true
            }
        }
        reply(out)
    }

    /// 钉图就地编辑：把编辑结果写回原截图库同 id 并更新钉图（不新建条目/不新建钉图）。
    /// 返回错误文案（nil=成功或不适用）；失败时原库文件与原钉图都保持不变。
    private func commitPinEditIfNeeded(_ image: CGImage) -> String? {
        guard let panel = pinEditPanel else { return nil }
        guard !pinEditId.isEmpty, let stored = persistShot(image, id: pinEditId, source: "pin") else {
            return captureL("写回原截图失败：原图与钉图保持不变", "Could not write the edited image back; the original and the pin are unchanged")
        }
        updatePinPanelImage(panel, image: image, shotId: stored.id, shotName: stored.name)
        pinEditDone = true
        return nil
    }

    /// 「完成」：写剪贴板 PNG（主操作），按设置同时自动保存到保存目录；不弹任何面板。
    private func doneImageAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let image = decodeImageParams(params) else {
            reply(["ok": false, "msg": captureL("缺少可完成的图片数据", "No image data to finish")])
            return
        }
        guard let png = CaptureUtil.pngData(from: image) else {
            reply(["ok": false, "msg": captureL("图片编码失败", "Failed to encode image")])
            return
        }
        guard writePNGToPasteboard(png) else {
            reply(["ok": false, "msg": captureL("复制到剪贴板失败", "Failed to copy to the clipboard")])
            return
        }
        var out: [String: Any] = ["ok": true]
        // 钉图就地编辑的「完成」/回车：除照旧写剪贴板外，回写原截图库同 id 并更新原钉图。
        if pinEditPanel != nil {
            if let err = commitPinEditIfNeeded(image) {
                reply(["ok": false, "msg": err])
                return
            }
            out["pinUpdated"] = true
            out["id"] = pinEditId
        }
        if saveOnDonePref() {
            saveImageToSaveDir(image, png: png, id: params["id"] as? String,
                               source: params["source"] as? String ?? "edit") { saved in
                if (saved["ok"] as? Bool) == true, let p = saved["savedPath"] as? String {
                    out["savedPath"] = p
                    out["name"] = saved["name"] ?? ""
                    if let id = saved["id"] { out["id"] = id }
                    if let hp = saved["historyPath"] { out["historyPath"] = hp }
                } else {
                    out["saveError"] = (saved["msg"] as? String) ?? "save failed"
                }
                reply(out)
            }
        } else {
            reply(out)
        }
    }

    private func saveImageAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let image = decodeImageParams(params) else {
            reply(["ok": false, "msg": captureL("缺少可保存的图片数据", "No image data to save")])
            return
        }
        guard let png = CaptureUtil.pngData(from: image) else {
            reply(["ok": false, "msg": captureL("图片编码失败", "Failed to encode image")])
            return
        }
        let id = params["id"] as? String
        let source = params["source"] as? String ?? "edit"
        var name = params["name"] as? String
        if name?.isEmpty == true { name = nil }
        // 「每次保存都询问位置」默认关闭：直接存到设置里的保存目录（自动命名、不弹面板）。
        if !askSaveDirPref() {
            saveImageToSaveDir(image, png: png, id: id, source: source, reply: reply)
            return
        }
        // 开启「每次保存都询问位置」才弹 NSSavePanel，默认目录 = 设置里的保存目录。
        let panel = NSSavePanel()
        panel.title = captureL("保存截图", "Save Screenshot")
        panel.prompt = captureL("保存", "Save")
        panel.nameFieldStringValue = name ?? self.defaultExportName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let dir0 = self.saveDirPath()
        try? FileManager.default.createDirectory(atPath: dir0, withIntermediateDirectories: true)
        panel.directoryURL = URL(fileURLWithPath: dir0)

        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard let self = self else { return }
            guard resp == .OK, let url = panel.url else {
                reply(["ok": false, "cancelled": true, "msg": captureL("已取消保存", "Save cancelled")])
                return
            }
            do {
                try png.write(to: url, options: .atomic)
            } catch {
                reply(["ok": false, "msg": captureL("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)")])
                return
            }
            let stored = self.persistShot(image, id: id, source: source, exportPath: url.path)
            var out: [String: Any] = ["ok": true, "path": url.path, "savedPath": url.path, "name": url.lastPathComponent]
            if let s = stored {
                out["id"] = s.id
                out["historyPath"] = s.path
                if let ep = self.pinEditPanel, s.id == self.pinEditId {
                    self.updatePinPanelImage(ep, image: image, shotId: s.id, shotName: s.name)
                    self.pinEditDone = true
                    out["pinUpdated"] = true
                }
            }
            reply(out)
        }
        if let win = self.editorWindow, win.isVisible {
            panel.beginSheetModal(for: win, completionHandler: complete)
        } else if let win = NSApp.keyWindow, win.isVisible, !(win is CaptureOverlayWindow), !(win is CapturePinPanel), !(win is CaptureLongBarPanel) {
            panel.beginSheetModal(for: win, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    private func saveTempAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let image = decodeImageParams(params) else {
            reply(["ok": false, "msg": captureL("缺少可保存的图片数据", "No image data to save")])
            return
        }
        let id = params["id"] as? String
        let source = params["source"] as? String ?? "edit"
        guard let stored = persistShot(image, id: id, source: source) else {
            reply(["ok": false, "msg": captureL("写入截图目录失败，请检查磁盘空间与权限", "Failed to write into the capture folder")])
            return
        }
        reply(["ok": true, "id": stored.id, "path": stored.path, "name": stored.name,
               "width": stored.width, "height": stored.height, "bytes": stored.png.count])
    }

    private func copyImageAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        guard let image = decodeImageParams(params) else {
            reply(["ok": false, "msg": captureL("缺少可复制的图片数据", "No image data to copy")])
            return
        }
        guard let png = CaptureUtil.pngData(from: image) else {
            reply(["ok": false, "msg": captureL("图片编码失败", "Failed to encode image")])
            return
        }
        let ok = writePNGToPasteboard(png)
        reply(["ok": ok, "msg": ok ? captureL("已复制到剪贴板", "Copied to clipboard") : captureL("复制到剪贴板失败", "Failed to copy to clipboard")])
    }

    // P1-9/P2-14：编辑器内分享——把当前标注合成图写到临时 PNG，弹出系统分享面板。
    // 锚点优先用标注编辑器窗口（含就地编辑器的工具条窗口）；窗口不可用时复用长截图的临时锚点面板。
    private func shareImageAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let image = self.decodeImageParams(params) else {
                reply(["ok": false, "msg": captureL("缺少可分享的图片数据", "No image data to share")]); return
            }
            guard let png = CaptureUtil.pngData(from: image) else {
                reply(["ok": false, "msg": captureL("图片编码失败", "Failed to encode image")]); return
            }
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("liuguang-share-\(UUID().uuidString).png")
            do {
                try png.write(to: url, options: .atomic)
            } catch {
                reply(["ok": false, "msg": captureL("写入临时文件失败，无法分享", "Could not write the temporary file")]); return
            }
            let picker = NSSharingServicePicker(items: [url])
            picker.delegate = self
            self.closeLongShareAnchor()
            self.longSharePicker = picker
            if let win = self.editorWindow, !self.editorInPlace, win.isVisible, let host = win.contentView {
                // 普通编辑器：锚定到编辑器窗口内容区
                picker.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
            } else {
                // 就地编辑器（整窗透明、内容贴回屏幕）或窗口不可用时：在鼠标位置（分享按钮处）用临时锚点面板兜底
                let mouse = NSEvent.mouseLocation
                let sel = NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
                let anchor = NSPanel(contentRect: NSRect(x: sel.minX + 8, y: sel.maxY - 2, width: 2, height: 2),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                anchor.isOpaque = false
                anchor.backgroundColor = .clear
                anchor.hasShadow = false
                anchor.level = .statusBar
                anchor.ignoresMouseEvents = true
                anchor.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                let host = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
                anchor.contentView = host
                anchor.orderFrontRegardless()
                self.longShareAnchor = anchor
                picker.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
            }
            reply(["ok": true, "path": url.path])
            // 分享面板会读这个文件；给系统留足时间后再清理临时文件
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) { self.closeLongShareAnchor() }
        }
    }

    private func pinAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let image = self.decodeImageParams(params) else {
                reply(["ok": false, "msg": captureL("缺少可贴图的图片数据", "No image data to pin")])
                return
            }
            // 钉图就地编辑：工具条里的「钉在桌面」= 更新原钉图（回写同 id），绝不新建第二张。
            if let editPanel = self.pinEditPanel, let editView = editPanel.contentView as? CapturePinView {
                guard !self.pinEditId.isEmpty,
                      let stored = self.persistShot(image, id: self.pinEditId, source: "pin") else {
                    reply(["ok": false, "msg": captureL("写回原截图失败：原图与钉图保持不变", "Could not write the edited image back; the original and the pin are unchanged")])
                    return
                }
                self.updatePinPanelImage(editPanel, image: image, shotId: stored.id, shotName: stored.name)
                _ = editView
                self.pinEditDone = true
                reply(["ok": true, "count": self.pinPanels.count, "updated": true, "id": stored.id, "path": stored.path])
                return
            }
            let stored = self.persistShot(image, id: params["id"] as? String, source: "pin")
            var screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
            var vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            var scale = screen?.backingScaleFactor ?? 2
            var w = CGFloat(image.width) / scale
            var h = CGFloat(image.height) / scale
            var origin: NSPoint
            if let nums = params["rect"] as? [NSNumber], nums.count == 4 {
                // 就地编辑：钉在桌面就钉在截图原来的位置和大小（裁剪过则左上角不动）。
                let r = NSRect(x: CGFloat(truncating: nums[0]), y: CGFloat(truncating: nums[1]),
                               width: CGFloat(truncating: nums[2]), height: CGFloat(truncating: nums[3]))
                if r.width > 20, r.height > 20,
                   let sc = NSScreen.screens.first(where: { $0.frame.intersects(r) }) {
                    screen = sc
                    vis = sc.visibleFrame
                    scale = sc.backingScaleFactor
                    w = CGFloat(image.width) / scale
                    h = CGFloat(image.height) / scale
                    origin = NSPoint(x: r.minX, y: r.maxY - h)
                } else {
                    origin = NSPoint(x: r.minX, y: r.maxY - h)
                }
                w = max(min(w, vis.width), 40)
                h = max(min(h, vis.height), 40)
                origin.x = max(vis.minX + 6, min(origin.x, vis.maxX - w - 6))
                origin.y = max(vis.minY + 6, min(origin.y, vis.maxY - h - 6))
            } else {
                let maxW = vis.width * 0.72, maxH = vis.height * 0.72
                if w > maxW && w > 0 { let k = maxW / w; w *= k; h *= k }
                if h > maxH && h > 0 { let k = maxH / h; w *= k; h *= k }
                w = max(w, 80); h = max(h, 60)
                let mouse = NSEvent.mouseLocation
                origin = NSPoint(x: mouse.x - w / 2, y: mouse.y - h / 2)
                origin.x = max(vis.minX + 12, min(origin.x, vis.maxX - w - 12))
                origin.y = max(vis.minY + 12, min(origin.y, vis.maxY - h - 12))
            }
            let panel = CapturePinPanel(contentRect: NSRect(origin: origin, size: NSSize(width: w, height: h)),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.delegate = self
            let view = CapturePinView(frame: NSRect(x: 0, y: 0, width: w, height: h), image: image)
            view.autoresizingMask = [.width, .height]
            let shotId = stored?.id ?? (params["id"] as? String ?? "")
            let shotName = stored?.name ?? captureL("截图.png", "screenshot.png")
            view.shotId = shotId
            view.shotName = shotName
            view.pinLevel = 2
            view.pinAlpha = 100
            view.allPinsVisibleProvider = { [weak self] in !(self?.pinsAllHidden ?? false) }
            view.onCopy = { [weak self, weak view] in guard let self = self, let v = view else { return }; self.copyPinImage(v.image) }
            view.onCopyText = { [weak self, weak view] in guard let self = self, let v = view else { return }; self.pinCopyText(v) }
            view.onExtractText = { [weak self, weak view] in guard let self = self, let v = view else { return }; self.pinExtractText(v) }
            view.onSave = { [weak self, weak view] in guard let self = self, let v = view else { return }; self.savePinImage(v.image, suggested: v.shotName) }
            view.onEdit = { [weak self, weak panel] in guard let self = self, let p = panel else { return }; self.beginPinEdit(p) }
            view.onHide = { [weak self, weak panel] in self?.hidePin(panel) }
            view.onDelete = { [weak self, weak panel] in self?.deletePin(panel, id: shotId) }
            view.onAlpha = { [weak panel, weak view] p in
                guard let panel = panel, let view = view else { return }
                let v = max(0.2, min(1.0, CGFloat(p) / 100.0))
                panel.alphaValue = v
                view.pinAlpha = p
            }
            view.onLevel = { [weak self, weak panel, weak view] tag in
                guard let self = self, let panel = panel, let view = view else { return }
                self.applyPinLevel(panel, view: view, tag: tag)
            }
            view.onToggleAll = { [weak self] in self?.toggleAllPins() }
            panel.contentView = view
            // 新建钉图时若之前是「隐藏全部」状态：旧钉图也要一并恢复可见，
            // 否则 pinsAllHidden=false 但旧钉图仍 orderOut、菜单显示「隐藏全部」却看不到任何图。
            let wasAllHidden = self.pinsAllHidden
            self.pinPanels.append(panel)
            self.pinsAllHidden = false
            if wasAllHidden {
                for p in self.pinPanels { p.orderFrontRegardless() }
            }
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            var out: [String: Any] = ["ok": true, "count": self.pinPanels.count]
            if let s = stored {
                out["id"] = s.id
                out["path"] = s.path
            }
            reply(out)
        }
    }

    // MARK: 钉图就地编辑（完成回写原图 / 取消恢复原钉图）

    /// 钉图右键「标注…」：在当前钉图位置进入就地编辑（复用 in-place 工具条），不压暗、无标题栏/大窗口。
    /// 原钉图隐藏但保留引用；编辑完成后回写同 id 并更新该钉图，不出现第二张；取消则恢复原钉图。
    private func beginPinEdit(_ panel: CapturePinPanel) {
        guard let view = panel.contentView as? CapturePinView else { return }
        if pinEditPanel === panel { return }          // 重复点击同一钉图：不叠第二个
        if pinEditPanel != nil { return }             // 已有钉图在编辑（防抖/防并发）
        if editorWindow != nil {
            showCaptureHint(captureL("请先完成当前编辑，再编辑这张钉图", "Finish the current edit first"))
            return
        }
        if longSession?.isActive == true || overlay?.active == true {
            showCaptureHint(captureL("长截图或选区进行中，请先完成再编辑钉图", "Finish the long capture or selection first"))
            return
        }
        let id = view.shotId
        guard !id.isEmpty, let item = findHistoryItem(id) else {
            showCaptureHint(captureL("找不到对应截图记录", "Screenshot record not found"))
            return
        }
        let path = item["path"] as? String ?? ""
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            showCaptureHint(captureL("原截图文件已不存在", "Original screenshot file is missing"))
            return
        }
        let f = panel.frame
        pinEditPanel = panel
        pinEditId = id
        pinEditDone = false
        panel.orderOut(nil)                           // 隐藏原钉图（保留引用，不删库）
        let name = (item["name"] as? String) ?? view.shotName
        openEditorAction([
            "path": path, "id": id, "name": name,
            "inPlace": true, "inPlaceDim": false, "pinEdit": true,
            "rect": [NSNumber(value: Double(f.minX)), NSNumber(value: Double(f.minY)),
                     NSNumber(value: Double(f.width)), NSNumber(value: Double(f.height))]
        ]) { [weak self] res in
            guard let self = self else { return }
            if (res["ok"] as? Bool) != true, self.editorWindow == nil {
                // 打开失败：恢复原钉图，不改库
                self.finishPinEditAfterEditorClosed()
            }
        }
    }

    /// 更新钉图画面；尺寸保持（裁剪改尺寸时按原比例换算），**左上角锚定**（x 与 maxY 不变）。
    /// 可能被 doneImage/pin 等桥接动作从非主线程调用（自检/异步回复）→ 统一转到主线程改 AppKit 窗口。
    private func updatePinPanelImage(_ panel: CapturePinPanel, image: CGImage, shotId: String? = nil, shotName: String? = nil) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.updatePinPanelImage(panel, image: image, shotId: shotId, shotName: shotName)
            }
            return
        }
        guard let view = panel.contentView as? CapturePinView else { return }
        let old = panel.frame
        let scale: CGFloat = view.image.width > 0 ? old.width / CGFloat(view.image.width)
            : (NSScreen.main?.backingScaleFactor ?? 1)
        view.image = image
        if let id = shotId { view.shotId = id }
        if let name = shotName { view.shotName = name }
        let nw = max(40, CGFloat(image.width) * scale), nh = max(40, CGFloat(image.height) * scale)
        let newFrame = NSRect(x: old.minX, y: old.maxY - nh, width: nw, height: nh)
        panel.setFrame(newFrame, display: true)
        view.frame = NSRect(origin: .zero, size: newFrame.size)
        view.needsDisplay = true
    }

    /// 编辑器关闭后的收尾：完成/保存过→显示更新后的钉图；未提交（取消/Esc/关/⌘W/点外）→恢复原钉图。
    private func finishPinEditAfterEditorClosed() {
        guard let panel = pinEditPanel else { return }
        let done = pinEditDone
        pinEditPanel = nil
        pinEditDone = false
        pinEditId = ""
        (panel.contentView as? CapturePinView)?.needsDisplay = true
        guard pinPanels.contains(where: { $0 === panel }) else { return }
        if pinsAllHidden {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
            if done { panel.makeKey() }
        }
    }

    /// 置顶层级三选：0 仅当前桌面但不置顶 / 1 当前桌面置顶 / 2 所有桌面置顶（默认）。
    private func applyPinLevel(_ panel: CapturePinPanel, view: CapturePinView, tag: Int) {
        switch tag {
        case 0:
            panel.level = .normal
            panel.collectionBehavior = [.fullScreenAuxiliary]
        case 1:
            panel.level = .floating
            panel.collectionBehavior = [.fullScreenAuxiliary]
        default:
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        }
        view.pinLevel = tag
        if !pinsAllHidden { panel.orderFrontRegardless() }
    }

    /// 显示/隐藏全部钉图文。
    private func toggleAllPins() {
        // 没有钉图时按 ⌥⇧P 是安全空操作：不翻转状态、不弹提示（避免留下「已隐藏」的假状态）。
        if pinPanels.isEmpty {
            pinsAllHidden = false
            return
        }
        pinsAllHidden.toggle()
        for p in pinPanels {
            if pinsAllHidden { p.orderOut(nil) } else { p.orderFrontRegardless() }
        }
        let key = HotkeyCenter.shared.label(for: "capture.pins")
        showCaptureHint(pinsAllHidden ? captureL("已隐藏全部钉图（按 \(key) 可恢复显示）", "All pins hidden (press \(key) to show again)")
                                    : captureL("已显示全部钉图", "All pins shown"))
    }

    // MARK: 钉图 OCR：复制图中文字 / 提取文字小窗口

    private func pinCopyText(_ view: CapturePinView) {
        let image = view.image
        DispatchQueue.global(qos: .userInitiated).async {
            let res = self.runOCR(on: image, languageCorrection: true)
            DispatchQueue.main.async {
                let text = (res["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if (res["ok"] as? Bool) == true, !text.isEmpty {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    let ok = pb.setString(text, forType: .string)
                    self.showCaptureHint(ok ? captureL("已复制图中文字（\(text.count) 字）", "Copied \(text.count) characters from the image")
                                            : captureL("复制到剪贴板失败", "Failed to copy to clipboard"))
                } else {
                    self.showCaptureHint((res["msg"] as? String) ?? captureL("未识别到文字", "No text recognized"))
                }
            }
        }
    }

    private func pinExtractText(_ view: CapturePinView) {
        let image = view.image
        DispatchQueue.global(qos: .userInitiated).async {
            let res = self.runOCR(on: image, languageCorrection: true)
            DispatchQueue.main.async {
                if (res["ok"] as? Bool) != true {
                    self.showCaptureHint((res["msg"] as? String) ?? captureL("OCR 识别失败", "OCR failed"))
                    return
                }
                self.showOcrTextWindow(res["text"] as? String ?? "")
            }
        }
    }

    private func currentOcrDisplayText() -> String { return ocrTextPanelText }

    /// 「提取文字…」结果小窗口：文本可选可复制；空则显示「未识别到文字」；不新建编辑器。
    private func showOcrTextWindow(_ raw: String) {
        onMain {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = text.isEmpty ? captureL("未识别到文字", "No text recognized") : text
            self.ocrTextPanelRaw = text
            self.ocrTextPanelText = display
            self.ocrTextPanel?.close()
            let w: CGFloat = 440, h: CGFloat = 300
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = captureL("提取文字", "Extracted Text")
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.delegate = self
            let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            let scroll = NSScrollView(frame: NSRect(x: 12, y: 48, width: w - 24, height: h - 60))
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: w - 24, height: h - 60))
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = true
            tv.backgroundColor = .textBackgroundColor
            tv.textColor = .textColor
            tv.font = NSFont.systemFont(ofSize: 13)
            tv.string = display
            tv.isVerticallyResizable = true
            tv.isHorizontallyResizable = false
            tv.autoresizingMask = [.width]
            tv.textContainerInset = NSSize(width: 6, height: 6)
            scroll.documentView = tv
            content.addSubview(scroll)
            let copyBtn = NSButton(title: captureL("复制全部", "Copy All"), target: self, action: #selector(self.ocrCopyAllPressed))
            copyBtn.frame = NSRect(x: 12, y: 10, width: 96, height: 28)
            copyBtn.bezelStyle = .rounded
            copyBtn.isEnabled = !text.isEmpty
            content.addSubview(copyBtn)
            let closeBtn = NSButton(title: captureL("关闭", "Close"), target: self, action: #selector(self.ocrClosePressed))
            closeBtn.frame = NSRect(x: w - 12 - 84, y: 10, width: 84, height: 28)
            closeBtn.bezelStyle = .rounded
            content.addSubview(closeBtn)
            panel.contentView = content
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            self.ocrTextPanel = panel
        }
    }

    @objc private func ocrCopyAllPressed() {
        guard !ocrTextPanelRaw.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.setString(ocrTextPanelRaw, forType: .string)
        showCaptureHint(ok ? captureL("已复制提取的文字", "Copied the extracted text") : captureL("复制到剪贴板失败", "Failed to copy to clipboard"))
    }

    @objc private func ocrClosePressed() { ocrTextPanel?.close() }

    // MARK: 贴图右键操作

    private func copyPinImage(_ image: CGImage) {
        guard let png = CaptureUtil.pngData(from: image) else { return }
        _ = writePNGToPasteboard(png)
    }

    private func savePinImage(_ image: CGImage, suggested: String) {
        guard let png = CaptureUtil.pngData(from: image) else { return }
        let panel = NSSavePanel()
        panel.title = captureL("保存贴图为 PNG", "Save Pinned Image as PNG")
        panel.nameFieldStringValue = suggested.lowercased().hasSuffix(".png") ? suggested : suggested + ".png"
        panel.canCreateDirectories = true
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            do { try png.write(to: url, options: .atomic) }
            catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = captureL("保存失败", "Save failed")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: captureL("好", "OK"))
                alert.runModal()
            }
        }
    }

    private func hidePin(_ panel: NSPanel?) {
        guard let panel = panel else { return }
        pinPanels.removeAll { $0 === panel }
        panel.delegate = nil
        panel.orderOut(nil)
        panel.close()
        if pinPanels.isEmpty { pinsAllHidden = false }
    }

    private func deletePin(_ panel: NSPanel?, id: String) {
        // 删除钉图会同时删截图库文件，不能一点就永久消失；和工具箱历史删除保持同样确认。
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = captureL("删除这张截图？", "Delete this screenshot?")
        alert.informativeText = captureL("会从截图库中删除且无法恢复，钉在桌面上的这张图也会关闭。",
                                        "It will be removed from the screenshot library permanently, and this pinned window will close.")
        alert.addButton(withTitle: captureL("取消", "Cancel"))
        alert.addButton(withTitle: captureL("删除", "Delete"))
        if #available(macOS 11.0, *) { alert.buttons.last?.hasDestructiveAction = true }
        if alert.runModal() != .alertSecondButtonReturn { return }
        hidePin(panel)
        if !id.isEmpty { _ = self.historyDelete(["id": id]) }
    }

    // MARK: OCR

    private func runOCR(on image: CGImage, languageCorrection: Bool) -> [String: Any] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = languageCorrection
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ["ok": false, "msg": captureL("OCR 识别失败：\(error.localizedDescription)", "OCR failed: \(error.localizedDescription)")]
        }
        let observations: [VNRecognizedTextObservation] = request.results ?? []
        var lines: [[String: Any]] = []
        for obs in observations {
            guard let cand = obs.topCandidates(1).first else { continue }
            let bb = obs.boundingBox
            lines.append([
                "text": cand.string,
                "confidence": Double(cand.confidence),
                "x": Double(bb.minX),
                "y": Double(bb.minY),
                "w": Double(bb.width),
                "h": Double(bb.height)
            ])
        }
        lines.sort { a, b in
            let ya = a["y"] as? Double ?? 0
            let yb = b["y"] as? Double ?? 0
            if abs(ya - yb) > 0.02 { return ya > yb }
            return (a["x"] as? Double ?? 0) < (b["x"] as? Double ?? 0)
        }
        let text = lines.map { $0["text"] as? String ?? "" }.joined(separator: "\n")
        var avg = 0.0
        if !lines.isEmpty {
            avg = lines.reduce(0.0) { $0 + ($1["confidence"] as? Double ?? 0) } / Double(lines.count)
        }
        var out: [String: Any] = [
            "ok": true,
            "text": text,
            "lines": lines,
            "lineCount": lines.count,
            "confidence": avg,
            "imageWidth": image.width,
            "imageHeight": image.height,
            "languageCorrection": languageCorrection
        ]
        if lines.isEmpty {
            out["msg"] = captureL("未识别到文字", "No text recognized")
        }
        return out
    }

    private func ocrAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let correction = (params["languageCorrection"] as? Bool) ?? ((params["correction"] as? Bool) ?? false)
        var preloaded: CGImage? = nil
        if (params["source"] as? String) == "clipboard" {
            if Thread.isMainThread {
                preloaded = clipboardImage()
            } else {
                DispatchQueue.main.sync { preloaded = self.clipboardImage() }
            }
            if preloaded == nil {
                reply(["ok": false, "msg": captureL("剪贴板里没有图片", "No image in the clipboard")])
                return
            }
        }
        let paramsCopy = params
        DispatchQueue.global(qos: .userInitiated).async {
            let image = preloaded ?? self.decodeImageParams(paramsCopy)
            guard let image = image else {
                DispatchQueue.main.async {
                    reply(["ok": false, "msg": captureL("缺少可识别的图片数据", "No image data to recognize")])
                }
                return
            }
            let result = self.runOCR(on: image, languageCorrection: correction)
            DispatchQueue.main.async { reply(result) }
        }
    }

    private func ocrPathAction(path: String, correction: Bool, extra: [String: Any] = [:], reply: @escaping ([String: Any]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let image = CaptureUtil.cgImage(fromFile: path) else {
                DispatchQueue.main.async {
                    reply(["ok": false, "msg": captureL("无法读取图片文件", "Unable to read the image file")])
                }
                return
            }
            var result = self.runOCR(on: image, languageCorrection: correction)
            for (k, v) in extra { result[k] = v }
            DispatchQueue.main.async { reply(result) }
        }
    }

    private func ocrPickAction(reply: @escaping ([String: Any]) -> Void) {
        onMain {
            let panel = NSOpenPanel()
            panel.title = captureL("选择要识别的图片", "Choose an image to recognize")
            panel.prompt = captureL("识别", "Recognize")
            panel.allowedContentTypes = [.image]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            let correction = false
            let complete: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard let self = self else { return }
                guard resp == .OK, let url = panel.url else {
                    reply(["ok": false, "cancelled": true, "msg": captureL("已取消选择图片", "Image selection cancelled")])
                    return
                }
                self.ocrPathAction(path: url.path, correction: correction,
                                   extra: ["file": url.path, "name": url.lastPathComponent]) { res in
                    var r = res
                    r["file"] = url.path
                    r["name"] = url.lastPathComponent
                    reply(r)
                }
            }
            if let win = self.editorWindow, win.isVisible {
                panel.beginSheetModal(for: win, completionHandler: complete)
            } else {
                panel.begin(completionHandler: complete)
            }
        }
    }

    private func ocrClipboardAction(reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let image = self.clipboardImage() else {
                reply(["ok": false, "msg": captureL("剪贴板里没有图片", "No image in the clipboard")])
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.runOCR(on: image, languageCorrection: false)
                DispatchQueue.main.async { reply(result) }
            }
        }
    }

    // MARK: 二维码 / 条形码识别（Vision）

    /// 用 VNDetectBarcodesRequest 识别画面里的二维码/常见条码（后台队列，不阻塞主线程）。
    /// 返回与 OCR 同风格：成功 {ok:true, items, count, imageWidth, imageHeight}；
    /// 没有码不是错误（ok:true, items:[], msg）；异常 {ok:false, code, msg}。
    private func detectBarcodesAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        var preloaded: CGImage? = nil
        if (params["source"] as? String) == "clipboard" {
            if Thread.isMainThread {
                preloaded = clipboardImage()
            } else {
                DispatchQueue.main.sync { preloaded = self.clipboardImage() }
            }
            if preloaded == nil {
                reply(["ok": false, "code": "noImage", "msg": captureL("剪贴板里没有图片", "No image in the clipboard")])
                return
            }
        }
        let paramsCopy = params
        DispatchQueue.global(qos: .userInitiated).async {
            let image = preloaded ?? self.decodeImageParams(paramsCopy)
            guard let image = image else {
                DispatchQueue.main.async {
                    reply(["ok": false, "code": "noImage", "msg": captureL("缺少可识别的图片数据", "No image data to recognize")])
                }
                return
            }
            let result = self.runBarcodeDetection(on: image)
            DispatchQueue.main.async { reply(result) }
        }
    }

    private func runBarcodeDetection(on image: CGImage) -> [String: Any] {
        let request = VNDetectBarcodesRequest()
        // 二维码优先 + 常见一维/二维条码；这些 symbology 在 macOS 12 目标上均可用。
        request.symbologies = [.qr, .code128, .code39, .code93, .ean13, .ean8, .upce, .pdf417, .aztec]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ["ok": false, "code": "visionFailed",
                    "msg": captureL("条码识别失败：\(error.localizedDescription)", "Barcode detection failed: \(error.localizedDescription)")]
        }
        let observations: [VNBarcodeObservation] = request.results ?? []
        var rows: [(item: [String: Any], isQR: Bool, y: Double, x: Double)] = []
        for obs in observations {
            // payloadStringValue 为 nil 的码（无法转成字符串的二进制内容）无法展示/复制，跳过。
            guard let payload = obs.payloadStringValue, !payload.isEmpty else { continue }
            let bb = obs.boundingBox
            // rect：归一化坐标（0–1），原点左下——与 OCR lines 的 x/y/w/h 同一口径。
            let rect: [String: Any] = ["x": Double(bb.minX), "y": Double(bb.minY),
                                       "width": Double(bb.width), "height": Double(bb.height)]
            let isQR = (obs.symbology == .qr)
            let item: [String: Any] = [
                "payload": payload,
                "symbology": obs.symbology.rawValue,
                "confidence": Double(obs.confidence),
                "rect": rect,
                // 平铺字段：与 OCR lines 一致的 x/y/w/h（归一化、左下原点），JS 两种读法都兼容。
                "x": Double(bb.minX), "y": Double(bb.minY),
                "w": Double(bb.width), "h": Double(bb.height),
                "isQR": isQR
            ]
            rows.append((item, isQR, Double(bb.minY), Double(bb.minX)))
        }
        // 二维码排前；其后按从上到下、从左到右（与 OCR 行的阅读顺序一致）。
        rows.sort { a, b in
            if a.isQR != b.isQR { return a.isQR }
            if abs(a.y - b.y) > 0.02 { return a.y > b.y }
            return a.x < b.x
        }
        let items = rows.map { $0.item }
        var out: [String: Any] = [
            "ok": true,
            "items": items,
            "count": items.count,
            "imageWidth": image.width,
            "imageHeight": image.height
        ]
        if items.isEmpty {
            out["msg"] = captureL("未识别到二维码或条形码", "No barcode recognized")
        }
        return out
    }

    // MARK: 打开识别出的链接

    /// 只允许 http / https / mailto（字符串前缀 + URL scheme 双重校验），失败回 code:"bad_url"。
    /// 由用户点击触发，不自动打开；二维码内容按不可信数据处理。
    private func openURLAction(_ params: [String: Any]) -> [String: Any] {
        let raw = (params["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()
        let bad: [String: Any] = ["ok": false, "code": "bad_url",
                                  "msg": captureL("只允许打开 http、https、mailto 链接", "Only http, https and mailto links can be opened")]
        guard !raw.isEmpty, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return bad }
        let prefixOK = (scheme == "mailto") ? lower.hasPrefix("mailto:") : lower.hasPrefix(scheme + "://")
        guard prefixOK else { return bad }
        if scheme == "mailto" {
            guard url.absoluteString.count > "mailto:".count else { return bad }
        } else {
            guard let host = url.host, !host.isEmpty else { return bad }
        }
        if NSWorkspace.shared.open(url) { return ["ok": true] }
        return ["ok": false, "msg": captureL("无法打开链接", "Failed to open the link")]
    }

    // MARK: 历史打开 / OCR

    private func historyOpenAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let item = self.findHistoryItem(params["id"] as? String) else {
                reply(["ok": false, "msg": captureL("记录不存在", "Record not found")])
                return
            }
            let path = item["path"] as? String ?? ""
            guard FileManager.default.fileExists(atPath: path) else {
                reply(["ok": false, "msg": captureL("图片文件已不存在", "Image file no longer exists")])
                return
            }
            self.openEditorAction([
                "path": path,
                "id": item["id"] as? String ?? "",
                "name": item["name"] as? String ?? ""
            ], reply: reply)
        }
    }

    private func historyOcrAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let item = self.findHistoryItem(params["id"] as? String) else {
                reply(["ok": false, "msg": captureL("记录不存在", "Record not found")])
                return
            }
            let path = item["path"] as? String ?? ""
            guard FileManager.default.fileExists(atPath: path) else {
                reply(["ok": false, "msg": captureL("图片文件已不存在", "Image file no longer exists")])
                return
            }
            self.ocrPathAction(path: path, correction: false,
                               extra: ["name": item["name"] as? String ?? "", "id": item["id"] as? String ?? ""]) { res in
                var r = res
                r["file"] = path
                if r["name"] == nil { r["name"] = item["name"] as? String ?? "" }
                reply(r)
            }
        }
    }

    // MARK: 长截图

    private func longStart(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            // 选区阶段重复触发不拦：取消旧选区后重开，避免卡在「进行中」。
            if let cur = self.longSession, cur.status == "capturing" || cur.status == "finishing" {
                // CAP-05：不弹「截图没有开始」alert；在 HUD 轻提示，不新建任务、不丢已有帧。
                let hint = captureL("长截图进行中：Enter 完成 / Esc 取消", "Long capture in progress: Enter to finish / Esc to cancel")
                cur.hintMessage = hint
                cur.hintUntil = Date().addingTimeInterval(2.5)
                self.updateLongBar(cur)
                reply(["ok": false, "code": "longInProgress", "msg": hint, "state": cur.status, "frames": cur.frames])
                return
            }
            if let reason = RecorderModule.shared.captureBlockReason() {
                self.showCaptureHint(reason)
                reply(["ok": false, "code": "recorderBusy", "msg": reason])
                return
            }
            if !self.screenRecordingAllowed() {
                _ = CGRequestScreenCaptureAccess()
                reply(["ok": false, "code": "permission", "msg": self.permissionMessage()])
                return
            }
            if self.overlay?.active == true {
                self.overlay?.cancel()
                DispatchQueue.main.async { [weak self] in self?.longStart(params, reply: reply) }
                return
            }
            // 长截图已改为纯手动滚动：只保留竖向/横向（旧客户端/旧调用传 "auto" 也按竖向处理）。
            let rawMode = (params["mode"] as? String ?? "vertical").lowercased()
            let mode = (rawMode == "horizontal") ? "horizontal" : "vertical"
            // P2-07：记住上次方向；编辑器里点「长截图」也沿用它（不再固定竖向）。
            UserDefaults.standard.set(mode, forKey: "liuguang.capture.longMode")
            let autoOpen = (params["openEditor"] as? Bool) ?? true
            self.cancelLongSession()
            self.teardownLongUI()

            let s = CaptureLongSession()
            s.mode = mode
            s.direction = mode
            s.status = "selecting"
            s.autoOpenEditor = autoOpen
            s.originalMouse = NSEvent.mouseLocation
            s.generation += 1
            self.longSession = s
            // S-04b：选区阶段即保留启动台/日历/面板（登记 kept 窗口并暂停自动收起）；必须在 hide 之前。
            self.beginCaptureHold("long")
            self.hideAppWindows()

            let ctrl = CaptureOverlayController()
            self.overlay = ctrl
            let hint = captureL("拖动选择长截图区域 · Esc 或右键取消", "Drag to select the long-capture area · Esc or right-click to cancel")
            ctrl.show(hint: hint, longMode: true) { [weak self, weak ctrl] rect in
                guard let self = self else { return }
                let mine = ctrl.map { self.overlay === $0 } ?? false
                if mine { self.overlay = nil }
                if !mine { return }
                guard let s = self.longSession, !s.aborted else {
                    self.restoreAppWindows()
                    self.releaseCaptureHold("long")
                    return
                }
                guard let rect = rect else {
                    s.status = "cancelled"
                    s.reason = "cancelled"
                    s.message = captureL("已取消长截图", "Long capture cancelled")
                    self.restoreAppWindows()
                    self.releaseCaptureHold("long")
                    return
                }
                self.beginLongCapture(s, rect: rect)
            }
            reply(["ok": true, "state": "selecting", "mode": mode])
        }
    }

    /// 选区确定后开始长截图：**始终手动滚动**（不再看辅助功能、不再倒计时、不再发自动滚轮）。
    /// 选区确定后直接进入 capturing 采集首帧；用户自行上下滚动（可来回回看），
    /// 由 compareFrames 的有向位移 + planLongStitch 决定 回看/追加/滚太快。
    private func beginLongCapture(_ s: CaptureLongSession, rect: NSRect) {
        // S-04b：覆盖 longFromEditor / retryLastLongCapture / 选区确认三个入口；owner 幂等，
        // 选区阶段已持有则不会重复登记 holders；hide 已由 longStart/retry 在之前完成。
        self.beginCaptureHold("long")
        s.cocoaRect = rect
        s.startedAt = Date()
        s.manual = true
        s.status = "capturing"
        s.message = captureL("请自行滚动，可上下回看；完成后点「完成」或回车保存；Esc 取消、不保存",
                             "Scroll yourself; you can scroll up and down to review. Click Done or press Return to save; Esc cancels without saving.")
        s.modeHint = s.message
        self.startLongBar(s)
        self.startLongKeyMonitors(s)
        self.startLongLoop(s)
    }

    /// 录屏/长截图这类流程结束时，把截图期间隐藏的本应用窗口恢复回来。
    func restoreHiddenAppWindows() {
        onMain { self.restoreAppWindows() }
    }

    /// 收起截图编辑器（就地编辑器用完即关，后面要么滚动页面要么开始录屏）。
    private func closeEditorWindow() {
        let hadPinEdit = (pinEditPanel != nil)
        editorWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "captureBridge")
        if let w = editorWindow {
            w.delegate = nil
            w.close()
        }
        editorWindow = nil
        editorWebView = nil
        editorBridge = nil
        editorInPlace = false
        editorCloseApproved = false
        editorClosePending = false
        HotkeyCenter.shared.setWebTextInputFocused(false, source: "capture")
        if hadPinEdit { finishPinEditAfterEditorClosed() }
    }

    // MARK: 替换前确认（再次截图 / 历史打开；唯一一种确认）

    /// 查询编辑器是否有未保存标注；有则让页面弹出替换确认，等用户选完再回调。
    /// completion(true) 表示可以继续替换，false 表示用户要保留当前标注。
    /// 替换前确认（唯一一种确认）：有未保存标注时，再次截图 / 历史打开前弹出
    /// 「继续编辑（默认）/ 不保存并替换 / 保存并替换」。关闭 / 红叉 / ⌘W / Esc / 退出都不再询问。
    private func confirmEditorDirtyChoice(_ completion: @escaping (Bool) -> Void) {
        onMain {
            guard let v = self.editorWebView, let win = self.editorWindow else {
                completion(true)
                return
            }
            win.makeKeyAndOrderFront(nil)
            v.evaluateJavaScript("!!(window.__captureIsDirty && window.__captureIsDirty())") { [weak self] value, _ in
                DispatchQueue.main.async {
                    var dirty = false
                    if let b = value as? Bool { dirty = b }
                    else if let n = value as? NSNumber { dirty = n.boolValue }
                    guard dirty else { completion(true); return }
                    guard let self = self, let wv = self.editorWebView else {
                        completion(true)
                        return
                    }
                    // 页面里的确认框按场景显示关闭或替换文案，返回值：
                    // save / discard / cancel。页面没有这个函数时退回原生二选一（默认取消）。
                    let body = "return await (window.__captureConfirmReplace ? window.__captureConfirmReplace() : 'missing');"
                    wv.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success(let v):
                                let choice = (v as? String) ?? "cancel"
                                if choice == "missing" {
                                    self.nativeDiscardAlert(window: win, completion: completion)
                                } else {
                                    completion(choice == "save" || choice == "discard")
                                }
                            case .failure:
                                self.nativeDiscardAlert(window: win, completion: completion)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 页面确认不可用时的原生兜底：默认「取消」，回车不会丢标注。
    private func nativeDiscardAlert(window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = captureL("还有标注没有保存", "Unsaved annotations")
        alert.informativeText = captureL("继续会丢失当前编辑器里的标注。", "Continuing will lose the annotations in the current editor.")
        alert.addButton(withTitle: captureL("取消", "Cancel"))
        alert.addButton(withTitle: captureL("丢弃并继续", "Discard and Continue"))
        let ok = alert.runModal() == .alertSecondButtonReturn
        DispatchQueue.main.async { completion(ok) }
    }

    /// 就地编辑器里点「长截图」：不再重新框选，直接就地滚动当前页面并拼接成长图。
    private func longFromEditor(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let nums = params["rect"] as? [NSNumber], nums.count == 4 else {
                reply(["ok": false, "msg": captureL("缺少长截图区域", "Missing long capture area")])
                return
            }
            let r = NSRect(x: CGFloat(truncating: nums[0]), y: CGFloat(truncating: nums[1]),
                           width: CGFloat(truncating: nums[2]), height: CGFloat(truncating: nums[3]))
            guard r.width > 20, r.height > 20 else {
                reply(["ok": false, "msg": captureL("长截图区域太小", "The long capture area is too small")])
                return
            }
            if let reason = RecorderModule.shared.captureBlockReason() {
                self.showCaptureHint(reason)
                reply(["ok": false, "code": "recorderBusy", "msg": reason])
                return
            }
            if let cur = self.longSession, cur.isActive {
                let hint = captureL("长截图进行中：Enter 完成 / Esc 取消", "Long capture in progress: Enter to finish / Esc to cancel")
                cur.hintMessage = hint
                cur.hintUntil = Date().addingTimeInterval(2.5)
                self.updateLongBar(cur)
                reply(["ok": false, "code": "longInProgress", "msg": hint, "state": cur.status])
                return
            }
            if !self.screenRecordingAllowed() {
                _ = CGRequestScreenCaptureAccess()
                reply(["ok": false, "code": "permission", "msg": self.permissionMessage()])
                return
            }
            self.closeEditorWindow()
            self.cancelLongSession()
            self.teardownLongUI()
            let s = CaptureLongSession()
            // P2-07：沿用上次（工具箱里）选的方向，默认竖向。
            let lastDir = UserDefaults.standard.string(forKey: "liuguang.capture.longMode") ?? "vertical"
            s.mode = (lastDir == "horizontal") ? "horizontal" : "vertical"
            s.direction = s.mode
            s.autoOpenEditor = true
            s.originalMouse = NSEvent.mouseLocation
            s.generation += 1
            self.longSession = s
            self.beginLongCapture(s, rect: r)
            reply(["ok": true, "state": "capturing"])
        }
    }

    /// 就地编辑器里点「录屏」：收起编辑器，按当前选区开始区域录制（沿用录屏里保存的声音/画质等设置）。
    private func recordFromEditor(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let nums = params["rect"] as? [NSNumber], nums.count == 4 else {
                reply(["ok": false, "msg": captureL("缺少录屏区域", "Missing recording area")])
                return
            }
            let r = NSRect(x: CGFloat(truncating: nums[0]), y: CGFloat(truncating: nums[1]),
                           width: CGFloat(truncating: nums[2]), height: CGFloat(truncating: nums[3]))
            guard r.width > 20, r.height > 20 else {
                reply(["ok": false, "msg": captureL("录屏区域太小", "The recording area is too small")])
                return
            }
            if let reason = RecorderModule.shared.startBlockReason() {
                // P1-10：与工具箱开始录屏路径对齐——权限缺失单独回 permission.screen 码（编辑器可给「打开系统设置」入口），
                // 系统版本过低回 unsupported.os，其余（已有录制/正在保存）回 busy。failed 时不关编辑器、标注保留。
                let code: String
                if !CGPreflightScreenCaptureAccess() {
                    code = "permission.screen"
                } else if #available(macOS 12.3, *) {
                    code = "busy"
                } else {
                    code = "unsupported.os"
                }
                reply(["ok": false, "code": code, "msg": reason])
                return
            }
            if let cur = self.longSession, cur.isActive {
                let msg = captureL("长截图进行中，请先完成或取消", "A long capture is already in progress")
                self.showCaptureHint(msg)
                reply(["ok": false, "code": "longInProgress", "msg": msg])
                return
            }
            // 先请求录屏；只有确实开始（进入倒计时/准备）后才收起编辑器。
            // 以前先 closeEditorWindow()，录屏器忙或没权限时编辑器已关、标注也丢了。
            // fromEditor=true：失败反馈由编辑器 toast 负责，startAt 不再弹原生失败 alert（与工具箱页内错误提示一致）。
            // P1-05（2027-01-01）：preselectRect = 编辑器当前选区（Cocoa 全局坐标）；startAt 按它预置录屏区域并直接倒计时，
            // 不再要求用户重新框选（全局热键等其它入口不传，仍走“自己框选或回车整屏”）。
            FeatureRouter.shared.handleAction("recorder.startAt", params: ["preselectRect": nums, "fromEditor": true]) { [weak self] res in
                DispatchQueue.main.async {
                    if (res["ok"] as? Bool) == true { self?.closeEditorWindow() }
                    reply(res)
                }
            }
        }
    }

    private func startLongLoop(_ s: CaptureLongSession) {
        guard longSession === s, s.status == "capturing", !s.aborted else { return }
        let gen = s.generation
        captureLongFrame(s) { [weak self] image in
            guard let self = self, self.longSession === s, s.generation == gen, s.status == "capturing", !s.aborted else { return }
            guard let image = image else {
                self.failLong(s, message: !self.screenRecordingAllowed() ? self.permissionMessage()
                                 : captureL("长截图失败：未获取到屏幕画面", "Long capture failed: no screen image was returned"))
                return
            }
            // 首帧清晰度门（2026-12-31 10:54 模糊首帧修复）：滚动中的半像素帧整幅发虚，不能当画布首帧；
            // 等清晰帧作首帧（超时 1.5s 兜底，避免空白/大图页面死等；等到的首帧之前的内容已滚出，无法补）。
            if s.frames == 0, Date().timeIntervalSince(s.startedAt) < 1.5,
               let g0 = LongPixels.gray(image), LongStitchCore.sharpness(g0) < 550 {
                s.message = captureL("正在等待清晰画面（当前画面在滚动中）…", "Waiting for a clear first frame (page still scrolling)…")
                self.updateLongBar(s)
                self.scheduleLongStep(s, delay: 0.05)
                return
            }
            s.strips = [image]
            s.lastFrame = image
            s.lastLocatedAt = Date()
            s.frames = 1
            s.totalLength = s.vertical ? image.height : image.width
            s.lastOffset = 0
            // 可信提交引擎的画布与质量状态（竖向走 canvas；横向沿用 strips）
            s.canvasImage = image
            s.canvasGray = LongPixels.gray(image)
            s.quality = LongQualityState()
            s.quality.frames = 1
            s.quality.lastConfidence = 1.0
            s.width = image.width
            s.height = image.height
            s.message = captureL("已拼接 1 帧 · 请自行滚动，可上下回看；完成后点「完成」或回车保存；Esc 取消、不保存",
                                 "1 frame stitched · scroll yourself (up/down to review); click Done or press Return to save; Esc cancels without saving.")
            self.updateLongBar(s)
            // 竖向手动模式：启动独立 20fps 连续抓帧定时器（横向保持原流程，不启动）。
            if s.vertical { self.startLongCaptureTimer(s) }
            self.scheduleLongStep(s, delay: 0.10)
        }
    }

    /// 启动手动高频连续抓帧定时器（~50ms/次）。只抓图；状态检查与入队全部回到 main。
    private func startLongCaptureTimer(_ s: CaptureLongSession) {
        guard longSession === s, s.status == "capturing", !s.aborted, s.vertical else { return }
        stopLongCaptureTimer()
        let timer = DispatchSource.makeTimerSource(queue: longCaptureQueue)
        timer.schedule(deadline: .now() + .milliseconds(longCaptureIntervalMs),
                       repeating: .milliseconds(longCaptureIntervalMs),
                       leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.longCaptureTick() }
        longCaptureTimer = timer
        s.pendingFrames.removeAll()
        s.pendingSignatures.removeAll()
        s.pendingFramesMax = 0
        s.pendingBytesMax = 0
        s.captureDrops = 0
        s.captureDuplicatesSkipped = 0
        s.captureCount = 0
        s.captureAvgMs = 0
        s.captureIntervalMs = longCaptureIntervalMs
        s.captureStartedAt = Date()
        timer.resume()
    }

    private func stopLongCaptureTimer() {
        longCaptureTimer?.cancel()
        longCaptureTimer = nil
    }

    /// 定时器回调（longCaptureQueue）：在飞门控 → 回 main 读会话状态/选区 → 回抓帧队列抓图。
    /// 不在此队列读写 s.* 可变态；s 只作为身份引用传给 main 校验。
    private func longCaptureTick() {
        guard longCaptureInFlight == 0 else { return }   // 上一次抓图还没结束：跳过本 tick（自然退到 ~80-100ms）
        longCaptureInFlight += 1
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let s = self.longSession, self.longCaptureTimer != nil,
                  s.status == "capturing", !s.aborted, !s.autoScroll, s.vertical else {
                self?.longCaptureQueue.async { [weak self] in
                    guard let self = self else { return }
                    self.longCaptureInFlight = max(0, self.longCaptureInFlight - 1)
                }
                return
            }
            let rect = s.cocoaRect
            let refs = CaptureUtil.screenRefs()
            let gen = s.generation
            self.longCaptureQueue.async { [weak self] in
                guard let self = self else { return }
                let t0 = CFAbsoluteTimeGetCurrent()
                let raw = CaptureUtil.captureRegion(cocoaRect: rect, refs: refs)
                // 拷贝成独立小位图（w×h 新 bitmap），不持有 cropping 共享的整屏大图内存；同时算内容指纹（去重）。
                let small = raw.flatMap { CaptureUtil.isolatedBitmapFingerprinted($0) }
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                self.longCaptureInFlight = max(0, self.longCaptureInFlight - 1)
                guard let img = small?.image else { return }
                let sig = small?.signature ?? 0
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.longSession === s, self.longCaptureTimer != nil,
                          s.generation == gen, s.status == "capturing", !s.aborted, !s.autoScroll,
                          s.vertical else { return }
                    self.enqueuePendingFrame(s, image: img, signature: sig)
                    s.captureCount += 1
                    s.captureAvgMs = s.captureAvgMs <= 0 ? elapsedMs : (s.captureAvgMs * 0.8 + elapsedMs * 0.2)
                    s.captureIntervalMs = s.captureAvgMs > Double(self.longCaptureIntervalMs) ? 90 : self.longCaptureIntervalMs
                }
            }
        }
    }

    /// P1-10：待消费队列入队（main）。①与队尾同指纹的纯重复帧不占队列（保留队尾那帧，静止画面不会把内容帧挤出队列）；
    /// ②帧数上限 + 字节预算同时生效，超限从最旧丢并计入 captureDrops（内容帧丢弃，会反映到自检指标里）。
    private func enqueuePendingFrame(_ s: CaptureLongSession, image: CGImage, signature: UInt64) {
        if let last = s.pendingSignatures.last, last == signature {
            s.captureDuplicatesSkipped += 1
            return
        }
        let sizes: [Int] = s.pendingFrames.map { $0.width * $0.height * 4 }
        let newBytes = image.width * image.height * 4
        let drop = CaptureUtil.pendingDropCount(byteSizes: sizes, newBytes: newBytes,
                                                maxFrames: longManualPendingMax,
                                                maxBytes: longManualPendingBytesMax)
        if drop > 0 {
            s.pendingFrames.removeFirst(min(drop, s.pendingFrames.count))
            s.pendingSignatures.removeFirst(min(drop, s.pendingSignatures.count))
            s.captureDrops += drop
        }
        s.pendingFrames.append(image)
        s.pendingSignatures.append(signature)
        s.pendingFramesMax = max(s.pendingFramesMax, s.pendingFrames.count)
        var bytes = 0
        for img in s.pendingFrames { bytes += img.width * img.height * 4 }
        s.pendingBytesMax = max(s.pendingBytesMax, bytes)
    }

    private func scheduleLongStep(_ s: CaptureLongSession, delay: TimeInterval) {
        // 竖向手动模式消费 20fps 队列：把各分支（identical 0.25s / 等待回滑 0.12s 等）的延时统一压到 ≤20ms，
        // 消费速度跟上抓帧，pendingFrames 不堆积。自动滚动与横向保持原延时。
        let d = (s.vertical && !s.autoScroll) ? min(delay, 0.02) : delay
        DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
            self?.nextLongStep(s)
        }
    }

    private func nextLongStep(_ s: CaptureLongSession) {
        guard longSession === s, !s.aborted else { return }
        if s.status != "capturing" { return }
        if s.stopRequested {
            finishLong(s, reason: "user")
            return
        }
        // 首帧还没建立（清晰度门等待中）：回到首帧抓取，不进入队列比较。
        if s.frames == 0 {
            self.startLongLoop(s)
            return
        }
        // 手动长截图：绝不发送滚动/移动光标事件，固定间隔取帧，由用户自己上下滚动；
        // 是否完成只由「完成」/回车决定（Esc 取消）。到长度上限也只提示、不自动结束。
        if (s.frames >= maxFrames || s.totalLength >= maxLength) && !s.limitNotified {
            s.limitNotified = true
            s.quality.hitLimit()
            s.message = captureL("已到长度上限（结果将标记可能不完整），点「完成」保存（Esc 取消）", "Length limit reached (result will be marked possibly incomplete); click Done to save (Esc to cancel)")
            updateLongBar(s)
        }
        // 竖向手动模式：消费 20fps 连续抓帧队列（FIFO 取最旧），保留滚动过程中的中间位置帧；
        // 队列空就等下一次 tick（20ms 后）。自动滚动与横向仍走原 captureLongFrame 路径。
        if s.vertical && !s.autoScroll {
            guard !s.pendingFrames.isEmpty else {
                scheduleLongStep(s, delay: 0.02)
                return
            }
            let image = s.pendingFrames.removeFirst()
            if !s.pendingSignatures.isEmpty { s.pendingSignatures.removeFirst() }
            compareLongFrame(s, image: image)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self, self.longSession === s, s.status == "capturing", !s.aborted else { return }
            if s.stopRequested {
                self.finishLong(s, reason: "user")
                return
            }
            // 控制条「自动滚动」按钮开启时才由程序滚；默认仍由用户自己滚。
            var settleOnly = false
            if s.autoScroll && s.autoRetry == 0 {
                if s.autoSkipNextSend { s.autoSkipNextSend = false; settleOnly = true } else { self.sendAutoScroll(s) }
            }
            // 自动滚动后先等页面滚动动画基本停下再抓帧（手动滚动仍按原节奏）；settle 帧不再补发事件。
            self.captureLongFrame(s, preDelay: s.autoScroll ? (settleOnly ? 0.30 : 0.42) : 0) { image in
                guard self.longSession === s, s.status == "capturing", !s.aborted else { return }
                guard let image = image else {
                    self.failLong(s, message: !self.screenRecordingAllowed() ? self.permissionMessage()
                                     : captureL("长截图失败：未获取到屏幕画面", "Long capture failed: no screen image was returned"))
                    return
                }
                self.compareLongFrame(s, image: image)
            }
        }
    }

    /// 把一帧送入比较：竖向走唯一生产引擎 LongStitchCore.computeStep（与 T26 同一份实现），
    /// 横向/无画布快照兜底走 CaptureUtil.compareFrames；结果回 main 交 handleLongCompare（状态机不变）。
    private func compareLongFrame(_ s: CaptureLongSession, image: CGImage) {
        guard longSession === s, s.status == "capturing", !s.aborted else { return }
        guard let prev = s.lastFrame, prev.width == image.width, prev.height == image.height else {
            // 尺寸异常（分辨率变化/窗口尺寸变化）：本帧不参与比较，锚点冻结，记一次拒收
            s.quality.rejectedFrame("size_changed")
            scheduleLongStep(s, delay: 0.05)
            return
        }
        let vertical = s.vertical
        if vertical, let canvasSnap = s.canvasImage, let canvasGraySnap = s.canvasGray {
            let lastOffSnap = s.lastOffset, totalSnap = s.totalLength
            let firstFrameSnap = s.frames <= 1   // M1：画布仍是首帧原图（含底栏）
            let lastBandsSnap = s.lastBands          // T27：identical 帧沿用上一帧固定带（底栏保持）
            let lastDeltaSnap = s.lastDelta          // A（评审 43 号）：上一有效帧位移，作多解消歧的时间连续性先验
            // A 定稿修订（Lead 裁决，2026-01-01）：0 也是有效先验（「最小位移 / 静止后起步」），不再把 0 折成 nil——
            // 00:12 冻结段正是帧 30 identical 之后 lastDelta=0；传 0 时 LSC 只在 ±max(24,0.25H) 窗内选离 0 最近且唯一的合格候选，
            // 平局/窗外/quality 门不过仍 ambiguous 冻结。在锁外先快照，后台队列不读 s（数据竞争）。
            // C 修订（评审 43 号 §4 必改 2）：传上一次接缝 docY，LSC 空白带搜索跳过同 docY 的带（同位置不重选）；
            // -1 = 尚无接缝（首帧/仅回看），同样在锁外快照。
            let lastSeamSnap = s.quality.lastSeamDocY
            longQueue.async {
                let step = LongStitchCore.computeStep(prev: prev, cur: image, canvas: canvasSnap,
                                                      canvasGray: canvasGraySnap,
                                                      pos: lastOffSnap, totalLength: totalSnap,
                                                      canvasIsFirstFrame: firstFrameSnap,
                                                      lastBands: lastBandsSnap,
                                                      preferDelta: lastDeltaSnap,
                                                      lastSeamDocY: lastSeamSnap >= 0 ? lastSeamSnap : nil)
                let k = step.kind
                let ov = (k == "overlap") ? max(0, image.height - abs(step.delta)) : 0
                let cmp = CaptureCompare(kind: k, overlap: ov, delta: step.delta, score: step.score,
                                         bandCount: step.align?.votingBands ?? 0,
                                         bandGood: step.align?.inlierBands ?? 0,
                                         bandConsistency: step.align?.confidence ?? 0,
                                         long: step)
                DispatchQueue.main.async {
                    self.handleLongCompare(s, image: image, cmp: cmp)
                }
            }
        } else {
            longQueue.async {
                let cmp = CaptureUtil.compareFrames(prev: prev, next: image, vertical: vertical,
                                                    preferDelta: s.lastDelta == 0 ? nil : s.lastDelta)
                DispatchQueue.main.async {
                    self.handleLongCompare(s, image: image, cmp: cmp)
                }
            }
        }
    }

    /// A5：记录一条逐帧结果（每帧最多一条；只记数值/行号/原因，不记画面内容）。
    private func recordLongTrace(_ s: CaptureLongSession, _ st: LongStitchStep?, kind: String,
                                 delta: Int = 0, confidence: Double = 0, residual: Double = 0,
                                 rejectReason: String = "", seamDocY: Int = -1, blankSeam: Bool = false,
                                 offset: Int? = nil, total: Int? = nil,
                                 topBand: Int? = nil, bottomBand: Int? = nil) {
        let resolvedOffset = offset ?? s.lastOffset
        let entry = LongSessionTraceEntry(
            frameIndex: s.trace.count + 1,
            timeSinceStart: Date().timeIntervalSince(s.startedAt),
            kind: kind,
            delta: delta,
            confidence: confidence,
            residual: residual,
            rejectReason: rejectReason,
            offset: resolvedOffset,
            total: total ?? s.totalLength,
            seamDocY: seamDocY,
            blankSeam: blankSeam,
            topBand: topBand ?? st?.align?.topBand ?? st?.topBand ?? 0,
            bottomBand: bottomBand ?? st?.align?.bottomBand ?? st?.bottomBand ?? 0,
            accepted: kind == "appended",
            meanDiff: st?.align?.meanDiff ?? 0,
            frameTopDocY: st?.frameTopDocY ?? resolvedOffset,
            seamFrameRow: st?.seam?.seamFrameRow ?? -1,
            appendEndRow: st?.appendEndRow ?? -1,
            reanchorDocY: st?.reanchorOffset ?? -1,
            reanchorReason: st?.reanchorReason ?? "",
            frames: s.frames)
        s.trace.append(entry)
    }

    /// 竖向逐帧位置跟踪路由（2026-12-31 重写，77 号报告）：
    /// prev/pos 每帧跟随（凡 LongStitchCore 给出 nextOffset 即 lastFrame=cur、lastOffset=nextOffset，lastDelta=新位置-旧位置），
    /// 画布只在 overlap(append) 时更新；none 由 LongStabilityGate 在手动 20fps 下「连续两次才记拒收/缺口」。
    /// review/aboveTop/gap 不追加、不记拒收（gap 记缺口），位置照常前进 —— 回滚后继续下滚自然衔接，不再锚点冻结。
    private func handleLongVerticalStep(_ s: CaptureLongSession, image: CGImage, st: LongStitchStep) {
        let oldOffset = s.lastOffset
        let frameLength = image.height
        // P0-1 自动滚动方向自校准：只看本次实际位移符号（st.delta）；被丢弃的帧不采纳位置（保持画布与 pos 一致）。
        if s.autoScroll, let sentForward = s.pendingAutoForward, st.kind == "overlap", st.canvasOK, st.delta != 0 {
            let stepPx = max(24, Int(Double(frameLength) * 0.22))
            if abs(st.delta) < max(12, stepPx / 3) {
                s.autoSkipNextSend = true
                s.message = captureL("等待滚动生效…（已拼 \(s.frames) 帧）",
                                     "Waiting for the scroll to settle… (\(s.frames) frames stitched)")
                recordLongTrace(s, st, kind: "unstable", delta: st.delta,
                                confidence: st.confidence, residual: st.score,
                                rejectReason: "small_delta")
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.25)
                return
            }
            if (st.delta > 0) != sentForward {
                s.autoDirFlips += 1
                s.autoForward = !sentForward
                s.pendingAutoForward = nil
                let line = "dirflip sent=\(sentForward ? "forward" : "back") gotDelta=\(st.delta) flips=\(s.autoDirFlips) → forward=\(s.autoForward)"
                s.dirflipLog.append(line)
                longDebugLog("[long] \(line)")
                recordLongTrace(s, st, kind: "dirflip", delta: st.delta,
                                confidence: st.confidence, residual: st.score,
                                rejectReason: "dir_flip")
                if s.autoDirFlips >= 2 {
                    s.autoScroll = false
                    s.waitingBack = true
                    s.message = captureL("自动滚动方向异常，已暂停；请手动滚动或点「完成」",
                                         "Auto-scroll direction looks wrong — paused; scroll manually or click Done")
                } else {
                    s.waitingBack = false
                    s.message = captureL("正在校准自动滚动方向…（已拼 \(s.frames) 帧）",
                                         "Calibrating auto-scroll direction… (\(s.frames) frames stitched)")
                }
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.30)
                return
            }
        }
        s.pendingAutoForward = nil
        // 位置跟踪：凡引擎给出 nextOffset（定位成功）→ prev/pos 前进；none 时 nextOffset=nil → 冻结。
        if let next = st.nextOffset {
            s.lastFrame = image
            s.lastOffset = next
            s.lastDelta = next - oldOffset
            s.lastLocatedAt = Date()   // T-10：末帧较旧/最后提交落后于当前滚动的判定依据
            // T27 底栏保持：固定带高度逐帧会抖动/偶发检测为 0，top/bottom 取 max(旧,新)，
            // 不把已跟踪到的固定带清零（否则完成时 terminalAppend 会把底栏当内容追加）。
            let oldBands = s.lastBands
            s.lastBands = LongFixedBands(top: max(oldBands.top, st.topBand),
                                         bottom: max(oldBands.bottom, st.bottomBand),
                                         left: st.leftBand, right: st.rightBand)
            // D（评审 43 号）：另存「末帧自身」检测的 bottomBand 供完成补尾判定；identical 帧沿用旧值
            // （identical 的 st.bottomBand 是 lastBands 继承值，不是自身检测），lastBands 的 max 保持逻辑不动。
            if st.kind != "identical" { s.lastBottomBand = st.bottomBand }
        }
        switch st.kind {
        case "tracking":
            // 追加合批（2026-12-31）：小位移帧只推进 prev/pos（上面已更新 lastFrame/lastOffset/lastDelta），
            // 不校验/不追加/不重绘画布、不记 accepted/rejected；累计增长达到 minCommitGrowth 才提交，完成时 terminalAppend 补尾。
            s.stabilityGate.reset()
            s.autoIdleTicks = 0
            s.manualIdenticalCount = 0
            s.manualScrollPending = false
            s.waitingBack = false
            s.message = captureL("已拼接 \(s.frames) 帧 · 继续滚动或点「完成」",
                                 "\(s.frames) frames stitched · keep scrolling or click Done")
            recordLongTrace(s, st, kind: "tracking", delta: st.delta, confidence: st.confidence,
                            residual: st.score, offset: s.lastOffset, total: s.totalLength,
                            topBand: st.topBand, bottomBand: st.bottomBand)
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.02)
        case "identical":
            s.stabilityGate.reset()
            if s.autoScroll {
                s.autoIdleTicks += 1
                if s.autoIdleTicks >= 3 {
                    s.autoScroll = false
                    s.waitingBack = true
                    s.message = captureL("没检测到滚动，已暂停自动滚动（可手动滚或点「完成」）",
                                         "No scrolling detected — auto-scroll paused (scroll manually or click Done)")
                } else {
                    s.message = captureL("等待滚动…（已拼接 \(s.frames) 帧）",
                                         "Waiting for scroll… (\(s.frames) frames stitched)")
                }
            } else {
                let recentlyScrolled = s.manualScrollPending || s.manualScrollAt > Date().addingTimeInterval(-1.2)
                if recentlyScrolled {
                    s.manualScrollPending = true
                    s.manualIdenticalCount += 1
                    if s.manualIdenticalCount >= 2 {
                        s.waitingBack = true
                        s.message = captureL("等待回滑：找回重叠位置（已拼 \(s.frames) 帧）",
                                             "Scroll back to find the overlap (\(s.frames) frames stitched)")
                    } else {
                        s.waitingBack = false
                        s.message = captureL("等待滚动…（已拼接 \(s.frames) 帧）",
                                             "Waiting for scroll… (\(s.frames) frames stitched)")
                    }
                } else {
                    s.manualIdenticalCount = 0
                    s.message = captureL("等待滚动…（已拼接 \(s.frames) 帧）",
                                         "Waiting for scroll… (\(s.frames) frames stitched)")
                }
            }
            recordLongTrace(s, st, kind: "identical", confidence: 1, residual: st.score)
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.25)
        case "aboveTop":
            s.stabilityGate.reset()
            s.autoIdleTicks = 0
            s.manualIdenticalCount = 0
            s.manualScrollPending = false
            s.message = captureL("已滚到起始位置以上：请向下滚回已拼内容（已拼 \(s.frames) 帧）",
                                 "Scrolled above the captured start — scroll down back into the stitched content (\(s.frames) frames stitched)")
            recordLongTrace(s, st, kind: "aboveTop", delta: st.delta, confidence: st.confidence,
                            residual: st.score, rejectReason: "above_top",
                            topBand: st.topBand, bottomBand: st.bottomBand)
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.12)
        case "review":
            s.autoRetry = 0
            s.waitingBack = false
            s.stabilityGate.reset()
            s.autoIdleTicks = 0
            s.manualIdenticalCount = 0
            s.manualScrollPending = false
            s.message = captureL("已回看之前内容：继续向下滚动会自动续接（已拼 \(s.frames) 帧）",
                                 "Reviewing earlier content — keep scrolling down to continue stitching (\(s.frames) frames stitched)")
            recordLongTrace(s, st, kind: "review", delta: st.delta, confidence: st.confidence,
                            residual: st.score, topBand: st.topBand, bottomBand: st.bottomBand)
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.06)
        case "gap", "tooFast":
            // 跳过了没拍到的内容（与画布无重叠 / 超出位移上限）：记缺口，但位置已随 nextOffset 前进（不卡死）。
            s.stabilityGate.reset()
            s.autoIdleTicks = 0
            s.manualIdenticalCount = 0
            s.manualScrollPending = false
            s.quality.rejectedFrame("gap")
            recordLongTrace(s, st, kind: st.kind == "gap" ? "gap" : "tooFast", delta: st.delta,
                            confidence: st.confidence, residual: st.score,
                            rejectReason: st.rejectReason.isEmpty ? "gap" : st.rejectReason,
                            topBand: st.topBand, bottomBand: st.bottomBand)
            if s.autoScroll && s.autoRetry < 3 {
                s.autoRetry += 1
                s.message = captureL("正在回滑找回重叠位置…（已拼 \(s.frames) 帧）",
                                     "Scrolling back to find the overlapping position… (\(s.frames) frames stitched)")
                sendAutoScroll(s, forward: false)
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.45)
                return
            }
            if s.autoScroll { s.autoScroll = false }
            s.waitingBack = true
            s.message = captureL("有一段内容未拍到（已标记缺口）：请往上回滚补拍，或继续滚动（已拼 \(s.frames) 帧）",
                                 "Some content was missed (gap recorded) — scroll back up to capture it, or keep scrolling (\(s.frames) frames stitched)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.08)
        case "none":
            // 稳定帧门（仅手动滚动）：第 1 次未对齐只等待下一帧（不记拒绝/不置 waitingBack/不更新 prev/pos）；
            // 连续第 2 次才按「缺口」拒收（pendingGap）并提示回滑。自动滚动路径保持原有回滑重试行为。
            if !s.autoScroll && !s.stabilityGate.noteUnsettled() {
                s.autoIdleTicks = 0
                s.manualIdenticalCount = 0
                s.manualScrollPending = false
                s.waitingBack = false
                s.message = captureL("画面仍在滚动，等待下一帧…（已拼 \(s.frames) 帧）",
                                     "The page is still moving — waiting for the next frame… (\(s.frames) frames stitched)")
                recordLongTrace(s, st, kind: "unstable", delta: st.delta, confidence: st.confidence,
                                residual: st.score, rejectReason: st.rejectReason.isEmpty ? "none" : st.rejectReason,
                                topBand: st.topBand, bottomBand: st.bottomBand)
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.2)
                return
            }
            if s.autoScroll { s.stabilityGate.reset() }
            s.autoIdleTicks = 0
            s.manualIdenticalCount = 0
            s.manualScrollPending = false
            // 连续未对齐：记缺口（不追加、不更新 prev/pos —— 引擎 nextOffset=nil，位置保持冻结等下一帧或回滚）
            s.quality.rejectedFrame(s.autoScroll ? (st.rejectReason.isEmpty ? "none" : st.rejectReason) : "gap")
            recordLongTrace(s, st, kind: "rejected", delta: st.delta, confidence: st.confidence,
                            residual: st.score, rejectReason: st.rejectReason.isEmpty ? "none" : st.rejectReason,
                            topBand: st.topBand, bottomBand: st.bottomBand)
            if s.autoScroll && s.autoRetry < 3 {
                s.autoRetry += 1
                s.message = captureL("正在回滑找回重叠位置…（已拼 \(s.frames) 帧）",
                                     "Scrolling back to find the overlapping position… (\(s.frames) frames stitched)")
                sendAutoScroll(s, forward: false)
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.45)
                return
            }
            if s.autoScroll { s.autoScroll = false }
            s.waitingBack = true
            s.message = captureL("请往上回滚一点，找回重叠位置（已拼 \(s.frames) 帧）",
                                 "Scroll back up a little to find the overlap (\(s.frames) frames stitched)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.08)
        case "overlap":
            guard st.canvasOK, let composed = st.composed, let newGray = st.newCanvasGray else {
                // 画布复核/合成未通过（引擎对这类情况返回 none；这里兜底）：不追加、不采纳位置；按连续未对齐处理。
                if !s.autoScroll && !s.stabilityGate.noteUnsettled() {
                    s.message = captureL("画面仍在滚动，等待下一帧…（已拼 \(s.frames) 帧）",
                                         "The page is still moving — waiting for the next frame… (\(s.frames) frames stitched)")
                    recordLongTrace(s, st, kind: "unstable", delta: st.delta, confidence: st.confidence,
                                    residual: st.score,
                                    rejectReason: st.rejectReason.isEmpty ? "append_unverified" : st.rejectReason)
                    updateLongBar(s)
                    scheduleLongStep(s, delay: 0.2)
                    return
                }
                if s.autoScroll { s.stabilityGate.reset() }
                s.quality.rejectedFrame(s.autoScroll ? (st.rejectReason.isEmpty ? "append_unverified" : st.rejectReason) : "gap")
                recordLongTrace(s, st, kind: "rejected", delta: st.delta, confidence: st.confidence,
                                residual: st.score,
                                rejectReason: st.rejectReason.isEmpty ? "append_unverified" : st.rejectReason)
                s.waitingBack = true
                s.message = captureL("接缝复核未通过：请回滑一点（已拼 \(s.frames) 帧）",
                                     "Seam verification failed — scroll back a little (\(s.frames) frames stitched)")
                if s.autoScroll && s.autoRetry < 3 {
                    s.autoRetry += 1
                    sendAutoScroll(s, forward: false)
                }
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.08)
                return
            }
            let seam = st.seam
            // 位置（lastFrame/lastOffset/lastDelta）已在上面按 nextOffset 统一更新；这里只应用画布与总长。
            s.canvasImage = composed
            s.canvasGray = newGray
            s.totalLength = st.newTotal
            s.quality.accepted(confidence: st.confidence,
                               seamDocY: seam?.seamDocY ?? st.newTotal,
                               blank: seam?.blankSeam ?? false)
            s.frames = s.quality.frames
            s.stabilityGate.reset()
            s.autoRetry = 0
            s.waitingBack = false
            s.autoIdleTicks = 0
            s.manualIdenticalCount = 0
            s.manualScrollPending = false
            recordLongTrace(s, st, kind: "appended", delta: st.delta, confidence: st.confidence,
                            residual: st.score, seamDocY: seam?.seamDocY ?? -1,
                            blankSeam: seam?.blankSeam ?? false, offset: s.lastOffset,
                            total: s.totalLength, topBand: st.topBand, bottomBand: st.bottomBand)
            s.message = captureL("已拼接 \(s.frames) 帧 · 继续滚动或点「完成」",
                                 "\(s.frames) frames stitched · keep scrolling or click Done")
            updateLongBar(s)
            if s.frames >= maxFrames || s.totalLength >= maxLength {
                s.limitNotified = true
                s.quality.hitLimit()
                s.message = captureL("已到长度上限（结果将标记可能不完整），点「完成」保存（Esc 取消）",
                                     "Length limit reached (result will be marked possibly incomplete); click Done to save (Esc to cancel)")
                updateLongBar(s)
            }
            scheduleLongStep(s, delay: 0.05)
        default:
            // 未知 kind：按暂停处理，不追加不记位置（应不会发生）
            s.quality.rejectedFrame(st.rejectReason.isEmpty ? "unknown_kind" : st.rejectReason)
            recordLongTrace(s, st, kind: "rejected", delta: st.delta, confidence: st.confidence,
                            residual: st.score, rejectReason: st.rejectReason.isEmpty ? "unknown_kind" : st.rejectReason)
            s.waitingBack = true
            s.message = captureL("状态异常：请回滑一点（已拼 \(s.frames) 帧）",
                                 "Unexpected state — scroll back a little (\(s.frames) frames stitched)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.08)
        }
    }

    private func handleLongCompare(_ s: CaptureLongSession, image: CGImage, cmp: CaptureCompare) {
        guard longSession === s, s.status == "capturing", !s.aborted else { return }
        // 到长度/帧数上限后不再追加任何内容，只提示用户点「完成」保存（不自动结束）。
        if s.frames >= maxFrames || s.totalLength >= maxLength {
            s.quality.hitLimit()
            if !s.limitNotified {
                s.limitNotified = true
                s.message = captureL("已到长度上限（结果将标记可能不完整），点「完成」保存（Esc 取消）", "Length limit reached (result will be marked possibly incomplete); click Done to save (Esc to cancel)")
                updateLongBar(s)
            }
            recordLongTrace(s, nil, kind: "limit", rejectReason: "limit_reached")
            scheduleLongStep(s, delay: 0.3)
            return
        }
        let vertical = s.vertical
        let frameLength = vertical ? image.height : image.width
        let stepKind = cmp.long?.kind ?? cmp.kind
        longDebugLog("[long] cmp kind=\(stepKind) delta=\(cmp.delta) score=\(String(format: "%.2f", cmp.score)) conf=\(String(format: "%.2f", cmp.long?.confidence ?? 0)) reject=\(cmp.long?.rejectReason ?? "") frames=\(s.frames) offset=\(s.lastOffset) total=\(s.totalLength) auto=\(s.autoScroll) retry=\(s.autoRetry) H=\(image.height) W=\(image.width)")
        // 竖向：逐帧位置跟踪模型（2026-12-31，77 号报告）——统一按 LongStitchStep.kind 路由，
        // 不再走 planLongStitch / 锚点冻结 / reanchor；prev/pos 每帧跟随（nextOffset）。
        if let st = cmp.long {
            handleLongVerticalStep(s, image: image, st: st)
            return
        }
        // 竖向可信提交引擎的"非追加"判定用引擎结论路由（tooFast 可能来自 maxDeltaRatio 等 plan 不认识的条件）
        if let st = cmp.long, st.kind == "aboveTop" || st.kind == "tooFast" || st.kind == "review" || st.kind == "reanchor" {
            if st.kind != "tooFast" { s.stabilityGate.reset() }
            switch st.kind {
            case "aboveTop":
                s.message = captureL("已滚到起始位置以上：请向下滚回已拼内容（已拼 \(s.frames) 帧）",
                                     "Scrolled above the captured start — scroll down back into the stitched content (\(s.frames) frames stitched)")
            case "review":
                // 复核评审 M7：回看阶段锚点冻结（未通过唯一性校验的重锚定不做）；用户滚回锚点附近可继续
                s.message = captureL("已回看之前内容：继续向下滚回已拼位置可继续拼接（已拼 \(s.frames) 帧）",
                                     "Reviewing earlier content; scroll back down to the anchored position to continue (\(s.frames) frames stitched)")
            case "reanchor":
                // A2：画布内回看重锚定成功——更新参考帧/锚点，不追加、不记拒绝；之后下滚按新锚点继续拼接
                s.lastFrame = image
                s.lastOffset = st.reanchorOffset
                s.lastDelta = 0
                s.autoRetry = 0
                s.waitingBack = false
                s.stabilityGate.reset()
                s.message = captureL("已定位到之前内容，继续向下滚动可继续拼接（已拼 \(s.frames) 帧）",
                                     "Located earlier content — keep scrolling down to continue stitching (\(s.frames) frames stitched)")
            default:
                s.quality.rejectedFrame(st.rejectReason.isEmpty ? "too_fast" : st.rejectReason)
                if s.autoScroll && s.autoRetry < 3 {
                    s.autoRetry += 1
                    s.message = captureL("正在回滑找回重叠位置…（已拼 \(s.frames) 帧）",
                                         "Scrolling back to find the overlapping position… (\(s.frames) frames stitched)")
                    sendAutoScroll(s, forward: false)
                    updateLongBar(s)
                    scheduleLongStep(s, delay: 0.45)
                    return
                }
                if s.autoScroll { s.autoScroll = false }
                s.waitingBack = true
                s.message = captureL("请往上回滚一点，找回重叠位置（已拼 \(s.frames) 帧）",
                                     "Scroll back up a little to find the overlap (\(s.frames) frames stitched)")
            }
            recordLongTrace(s, st, kind: st.kind, delta: st.delta, confidence: st.confidence,
                            residual: st.score, rejectReason: st.rejectReason,
                            topBand: st.topBand, bottomBand: st.bottomBand)
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.12)
            return
        }
        // P0-1 方向自校准：自动滚动发出的方向与本次实际位移符号相反时，翻转内部方向标志一次并丢弃本次结果；
        // 同一会话翻转 ≥2 次说明事件没有送达预期窗口（不是符号问题），暂停自动滚动交还用户手动。
        if s.autoScroll, let sentForward = s.pendingAutoForward, cmp.kind == "overlap", cmp.delta != 0 {
            let stepPx = max(24, Int(Double(frameLength) * 0.22))
            if abs(cmp.delta) < max(12, stepPx / 3) {
                // 位移远小于一步：多半是滚动动画未完成/事件尚未生效（噪声级，实测出现过 4 / -12 / -38px）。
                // 本次不追加、也不翻转方向；下一步只抓帧、不重发事件，等画面稳定再判。
                s.autoSkipNextSend = true
                s.message = captureL("等待滚动生效…（已拼 \(s.frames) 帧）",
                                     "Waiting for the scroll to settle… (\(s.frames) frames stitched)")
                recordLongTrace(s, cmp.long, kind: "unstable", delta: cmp.delta,
                                confidence: cmp.long?.confidence ?? 0, residual: cmp.score,
                                rejectReason: "small_delta")
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.25)
                return
            }
            let expectedPositive = sentForward
            if (cmp.delta > 0) != expectedPositive {
                s.autoDirFlips += 1
                s.autoForward = !sentForward
                s.pendingAutoForward = nil
                let line = "dirflip sent=\(sentForward ? "forward" : "back") gotDelta=\(cmp.delta) flips=\(s.autoDirFlips) → forward=\(s.autoForward)"
                s.dirflipLog.append(line)
                longDebugLog("[long] \(line)")
                recordLongTrace(s, cmp.long, kind: "dirflip", delta: cmp.delta,
                                confidence: cmp.long?.confidence ?? 0, residual: cmp.score,
                                rejectReason: "dir_flip")
                if s.autoDirFlips >= 2 {
                    s.autoScroll = false
                    s.waitingBack = true
                    s.message = captureL("自动滚动方向异常，已暂停；请手动滚动或点「完成」",
                                         "Auto-scroll direction looks wrong — paused; scroll manually or click Done")
                } else {
                    s.waitingBack = false
                    s.message = captureL("正在校准自动滚动方向…（已拼 \(s.frames) 帧）",
                                         "Calibrating auto-scroll direction… (\(s.frames) frames stitched)")
                }
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.30)
                return
            }
        }
        s.pendingAutoForward = nil
        if cmp.kind == "identical" {
            // 画面没变（还没滚 / 到顶或到底继续滚 / 停在同一位置）：等待，不追加
            s.stabilityGate.reset()
            if s.autoScroll {
                s.autoIdleTicks += 1
                if s.autoIdleTicks >= 3 {
                    s.autoScroll = false
                    s.waitingBack = true
                    s.message = captureL("没检测到滚动，已暂停自动滚动（可手动滚或点「完成」）",
                                         "No scrolling detected — auto-scroll paused (scroll manually or click Done)")
                } else {
                    s.message = captureL("等待滚动…（已拼接 \(s.frames) 帧）",
                                         "Waiting for scroll… (\(s.frames) frames stitched)")
                }
            } else {
                // P1-1：只有用户确实滚过（收到滚轮事件）而画面连续不变，才进入浮引式「等待回滑」两态；
                // 单纯静止不操作不算（T5 的 7 秒静止场景仍是「等待滚动」）。
                let recentlyScrolled = s.manualScrollPending || s.manualScrollAt > Date().addingTimeInterval(-1.2)
                if recentlyScrolled {
                    s.manualScrollPending = true
                    s.manualIdenticalCount += 1
                    if s.manualIdenticalCount >= 2 {
                        s.waitingBack = true
                        s.message = captureL("等待回滑：找回重叠位置（已拼 \(s.frames) 帧）",
                                             "Scroll back to find the overlap (\(s.frames) frames stitched)")
                    } else {
                        s.waitingBack = false
                        s.message = captureL("等待滚动…（已拼接 \(s.frames) 帧）",
                                             "Waiting for scroll… (\(s.frames) frames stitched)")
                    }
                } else {
                    s.manualIdenticalCount = 0
                    s.message = captureL("等待滚动…（已拼接 \(s.frames) 帧）",
                                         "Waiting for scroll… (\(s.frames) frames stitched)")
                }
            }
            recordLongTrace(s, cmp.long, kind: "identical", confidence: 1, residual: cmp.long?.score ?? cmp.score)
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.25)
            return
        }
        s.autoIdleTicks = 0
        s.manualIdenticalCount = 0
        s.manualScrollPending = false
        if cmp.kind == "none" {
            // A3 稳定帧门（仅手动滚动）：第 1 次未对齐只等待下一帧（不记拒绝/不置 waitingBack/不更新锚点）；
            // 连续第 2 次才走原 none 逻辑。自动滚动路径（autoScroll=true）保持原有回滑重试行为，不受 gate 影响。
            if !s.autoScroll && !s.stabilityGate.noteUnsettled() {
                s.waitingBack = false
                s.message = captureL("画面仍在滚动，等待下一帧…（已拼 \(s.frames) 帧）",
                                     "The page is still moving — waiting for the next frame… (\(s.frames) frames stitched)")
                recordLongTrace(s, cmp.long, kind: "unstable", delta: cmp.delta,
                                confidence: cmp.long?.confidence ?? 0, residual: cmp.score,
                                rejectReason: cmp.long?.rejectReason ?? "none")
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.2)
                return
            }
            if s.autoScroll { s.stabilityGate.reset() }   // 自动滚动直接走原拒收/回滑重试；手动第 2 次也在此走原逻辑
            // 没找到可信重叠（滚太快/接不上/画布复核失败）：不追加、不更新 lastOffset 与 lastFrame，提示回滚重试
            s.quality.rejectedFrame(cmp.long?.rejectReason ?? "none")
            recordLongTrace(s, cmp.long, kind: "rejected", delta: cmp.delta,
                            confidence: cmp.long?.confidence ?? 0, residual: cmp.score,
                            rejectReason: cmp.long?.rejectReason ?? "none")
            if s.autoScroll && s.autoRetry < 3 {
                s.autoRetry += 1
                s.message = captureL("正在回滑找回重叠位置…（已拼 \(s.frames) 帧）",
                                     "Scrolling back to find the overlapping position… (\(s.frames) frames stitched)")
                sendAutoScroll(s, forward: false)
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.45)
                return
            }
            if s.autoScroll { s.autoScroll = false }
            s.waitingBack = true
            s.message = captureL("请往上回滚一点，找回重叠位置（已拼 \(s.frames) 帧）",
                                 "Scroll back up a little to find the overlap (\(s.frames) frames stitched)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.08)
            return
        }
        // overlap：offset = lastOffset + delta；纯函数决定 回看(review) / 追加(append) / 滚太快(tooFast)
        let plan = CaptureUtil.planLongStitch(delta: cmp.delta, frameLength: frameLength, totalLength: s.totalLength, lastOffset: s.lastOffset)
        switch plan.kind {
        case "aboveTop":
            // 不追加、不更新参考帧/锚点；等用户滚回已拼内容范围后再继续（参考帧保持上次有效帧）
            s.stabilityGate.reset()
            s.message = captureL("已滚到起始位置以上：请向下滚回已拼内容（已拼 \(s.frames) 帧）",
                                 "Scrolled above the captured start — scroll down back into the stitched content (\(s.frames) frames stitched)")
            recordLongTrace(s, cmp.long, kind: "aboveTop", delta: cmp.delta,
                            confidence: cmp.long?.confidence ?? 0, residual: cmp.score, rejectReason: "above_top")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.2)
            return
        case "review":
            // 复核评审 M7：回看阶段锚点冻结（不改 lastFrame/lastOffset）；重锚定需经画布一致性校验，不在本期范围
            s.autoRetry = 0
            s.waitingBack = false
            s.stabilityGate.reset()
            s.message = captureL("已回看之前内容：继续向下滚回已拼位置可继续拼接（已拼 \(s.frames) 帧）",
                                 "Reviewing earlier content; scroll back down to the anchored position to continue (\(s.frames) frames stitched)")
            recordLongTrace(s, cmp.long, kind: "review", delta: cmp.delta,
                            confidence: cmp.long?.confidence ?? 0, residual: cmp.score, rejectReason: "review_frozen_anchor")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.06)
            return
        case "tooFast":
            // 滚太快、跳过了没拍到的内容：不追加、不更新 lastOffset（lastFrame 也不动，方便回滚后对齐）
            s.stabilityGate.reset()
            recordLongTrace(s, cmp.long, kind: "tooFast", delta: cmp.delta,
                            confidence: cmp.long?.confidence ?? 0, residual: cmp.score, rejectReason: "too_fast")
            if s.autoScroll && s.autoRetry < 3 {
                s.autoRetry += 1
                s.message = captureL("正在回滑找回重叠位置…（已拼 \(s.frames) 帧）",
                                     "Scrolling back to find the overlapping position… (\(s.frames) frames stitched)")
                sendAutoScroll(s, forward: false)
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.45)
                return
            }
            if s.autoScroll { s.autoScroll = false }
            s.waitingBack = true
            s.message = captureL("请往上回滚一点，找回重叠位置（已拼 \(s.frames) 帧）",
                                 "Scroll back up a little to find the overlap (\(s.frames) frames stitched)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.08)
            return
        default: // append
            if vertical, let st = cmp.long {
                // 竖向：画布复核/接缝/回退点已由 LongStitchCore 完成；这里只应用结果
                guard st.kind == "overlap", st.canvasOK, let composed = st.composed, let newGray = st.newCanvasGray else {
                    s.quality.rejectedFrame(st.rejectReason.isEmpty ? "append_unverified" : st.rejectReason)
                    recordLongTrace(s, st, kind: "rejected", delta: st.delta, confidence: st.confidence,
                                    residual: st.score, rejectReason: st.rejectReason.isEmpty ? "append_unverified" : st.rejectReason,
                                    topBand: st.topBand, bottomBand: st.bottomBand)
                    s.waitingBack = true
                    s.message = captureL("接缝复核未通过：请回滑一点（已拼 \(s.frames) 帧）",
                                         "Seam verification failed — scroll back a little (\(s.frames) frames stitched)")
                    updateLongBar(s)
                    scheduleLongStep(s, delay: 0.08)
                    return
                }
                let seam = st.seam
                let newOffset = s.lastOffset + st.delta
                s.canvasImage = composed
                s.canvasGray = newGray
                s.lastFrame = image
                s.lastOffset = newOffset
                s.lastDelta = st.delta
                s.totalLength = st.newTotal
                s.quality.accepted(confidence: st.confidence,
                                   seamDocY: seam?.seamDocY ?? st.newTotal,
                                   blank: seam?.blankSeam ?? false)
                s.frames = s.quality.frames
                s.stabilityGate.reset()
                recordLongTrace(s, st, kind: "appended", delta: st.delta, confidence: st.confidence,
                                residual: st.score, seamDocY: seam?.seamDocY ?? -1,
                                blankSeam: seam?.blankSeam ?? false, offset: s.lastOffset,
                                total: s.totalLength, topBand: st.topBand, bottomBand: st.bottomBand)
            } else {
                let crop: CGImage?
                if vertical {
                    crop = image.cropping(to: CGRect(x: 0, y: plan.appendStart, width: image.width, height: plan.appendLength))
                } else {
                    crop = image.cropping(to: CGRect(x: plan.appendStart, y: 0, width: plan.appendLength, height: image.height))
                }
                guard let st = crop else {
                    if s.autoScroll { s.autoScroll = false }
                    recordLongTrace(s, cmp.long, kind: "rejected", delta: cmp.delta,
                                    confidence: cmp.long?.confidence ?? 0, residual: cmp.score, rejectReason: "crop_failed")
                    s.waitingBack = true
                    s.message = captureL("请往上回滚一点，找回重叠位置（已拼 \(s.frames) 帧）",
                                         "Scroll back up a little to find the overlap (\(s.frames) frames stitched)")
                    updateLongBar(s)
                    scheduleLongStep(s, delay: 0.08)
                    return
                }
                s.strips.append(st)
                s.lastFrame = image
                s.lastOffset = plan.newLastOffset
                s.lastDelta = cmp.delta
                s.frames += 1
                s.totalLength = plan.newTotalLength
                s.stabilityGate.reset()
                recordLongTrace(s, nil, kind: "appended", delta: cmp.delta, confidence: cmp.score,
                                residual: cmp.score, offset: s.lastOffset, total: s.totalLength)
            }
            s.autoRetry = 0
            s.waitingBack = false
            s.message = captureL("已拼接 \(s.frames) 帧 · 继续滚动或点「完成」",
                                 "\(s.frames) frames stitched · keep scrolling or click Done")
            updateLongBar(s)
            if s.frames >= maxFrames || s.totalLength >= maxLength {
                s.limitNotified = true
                s.quality.hitLimit()
                s.message = captureL("已到长度上限（结果将标记可能不完整），点「完成」保存（Esc 取消）",
                                     "Length limit reached (result will be marked possibly incomplete); click Done to save (Esc to cancel)")
                updateLongBar(s)
            }
            scheduleLongStep(s, delay: 0.05)
        }
    }

    private func captureLongFrame(_ s: CaptureLongSession, preDelay: TimeInterval = 0, completion: @escaping (CGImage?) -> Void) {
        let hidden = hideBarIfNeeded(s)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 + preDelay) {
            let refs = CaptureUtil.screenRefs()
            let rect = s.cocoaRect
            self.longQueue.async {
                let img = CaptureUtil.captureRegion(cocoaRect: rect, refs: refs)
                DispatchQueue.main.async {
                    if hidden { self.showBarIfNeeded(true, s) }
                    completion(img)
                }
            }
        }
    }

    private func finishLong(_ s: CaptureLongSession, reason: String) {
        guard longSession === s else { return }
        if s.status == "finishing" || s.status == "done" || s.status == "failed" || s.status == "cancelled" { return }
        // T-10：重抓判定用的快照必须在停 timer / 清队列之前取（停下后队列不再变化）。
        let pendingBacklog = s.pendingFrames.count
        let lastLocatedAgeMs = Int(Date().timeIntervalSince(s.lastLocatedAt) * 1000)
        stopLongCaptureTimer()
        s.pendingFrames.removeAll()
        s.pendingSignatures.removeAll()
        if s.aborted {
            s.status = "cancelled"
            s.reason = "cancelled"
            s.message = captureL("已取消长截图（未保存）", "Long capture cancelled (nothing saved)")
            writeLongSidecar(s, status: "cancelled")
            teardownLongUI()
            restoreAppWindows()
            releaseCaptureHold("long")
            return
        }
        s.status = "finishing"
        s.reason = reason
        s.message = captureL("正在拼接 \(s.frames) 帧…", "Stitching \(s.frames) frames…")
        updateLongBar(s)
        stopLongKeyMonitors()
        let strips = s.strips
        let vertical = s.vertical
        let frames = s.frames
        let canvasSnap = s.canvasImage
        let canvasGraySnap = s.canvasGray
        let tailFrame0 = vertical ? s.lastFrame : nil
        let tailOffset0 = s.lastOffset
        let tailBands0 = s.lastBands
        // D（评审 43 号）：完成补尾用「末帧自身」检测的 bottomBand（lastBands.bottom 是跨帧 max 累积，
        // 00:12 里被帧 93–96 的偶发误检固化 42 行，会把尾部 39px 误判成已覆盖）。lastBands 的 max 保持逻辑不动（T27 底栏）。
        let tailOwnBottom0 = s.lastBottomBand
        // C 修订（43 号补充四）：终帧补拼同样传上次成功提交的接缝 docY（只读快照，-1=无）；只取 accepted 值，不写回。
        let tailLastSeam = s.quality.lastSeamDocY
        let tailTotal0 = s.totalLength
        let canvasIsFirst = frames <= 1
        if strips.isEmpty && canvasSnap == nil {
            completeLongFailure(s, message: s.frames == 0
                ? captureL("还没开始采集，请稍候", "Capture has not started yet; please wait")
                : captureL("长截图没有采到任何画面", "No frame was captured"))
            return
        }
        let tailNeeds0: Bool = {
            guard vertical, canvasSnap != nil, let tf = tailFrame0 else { return false }
            return LongStitchCore.needsTerminalAppend(frameTopDocY: tailOffset0, frameHeight: tf.height,
                                                      totalLength: tailTotal0, bottomBand: tailOwnBottom0,
                                                      canvasIsFirstFrame: canvasIsFirst)
        }()
        // T-10：末段需要补尾 / 队尾还有未消费帧（最后提交落后于当前滚动）/ 末帧较旧 / 检测到固定底栏时，
        // 先重新抓一帧当前画面再判（不再只用缓存末帧）。抓帧走现有 captureLongFrame → captureRegion 的 longQueue 通路，
        // 不阻塞主线程；抓帧时遮罩与窗口保持（teardownLongUI/restoreAppWindows 只在落盘后执行）；timer 已在本函数开头停掉。
        let needRecapture = vertical && canvasSnap != nil && canvasGraySnap != nil && tailFrame0 != nil
            && LongStitchCore.terminalRecaptureNeeded(tailNeeds: tailNeeds0, pendingBacklog: pendingBacklog,
                                                      lastLocatedAgeMs: lastLocatedAgeMs,
                                                      hasFixedBottom: tailBands0.bottom > 0 || tailOwnBottom0 > 0)
        if needRecapture {
            s.terminalRecaptureAttempted = true
            s.message = captureL("正在补抓当前画面…", "Capturing the current view before stitching…")
            updateLongBar(s)
            captureLongFrame(s, preDelay: 0) { [weak self] image in
                guard let self = self, self.longSession === s else { return }
                self.finishLongCompose(s, reason: reason, strips: strips, vertical: vertical, frames: frames,
                                       canvasSnap: canvasSnap, canvasGraySnap: canvasGraySnap,
                                       tailFrame: tailFrame0, tailOffset: tailOffset0, tailBands: tailBands0,
                                       tailOwnBottom: tailOwnBottom0, tailLastSeam: tailLastSeam,
                                       tailTotal: tailTotal0, canvasIsFirst: canvasIsFirst,
                                       recaptured: image, recaptureAttempted: true)
            }
            return
        }
        finishLongCompose(s, reason: reason, strips: strips, vertical: vertical, frames: frames,
                          canvasSnap: canvasSnap, canvasGraySnap: canvasGraySnap,
                          tailFrame: tailFrame0, tailOffset: tailOffset0, tailBands: tailBands0,
                          tailOwnBottom: tailOwnBottom0, tailLastSeam: tailLastSeam,
                          tailTotal: tailTotal0, canvasIsFirst: canvasIsFirst,
                          recaptured: nil, recaptureAttempted: false)
    }

    /// T-10/T-06：完成阶段。在 longQueue 上做「终端补抓对齐 → terminalAppend 判定 → 固定底栏末尾只补一次」，
    /// 结果回 main 写回会话并落盘；不阻塞主线程，不改变既有 pendingGap → partial 语义。
    private func finishLongCompose(_ s: CaptureLongSession, reason: String, strips: [CGImage], vertical: Bool,
                                   frames: Int, canvasSnap: CGImage?, canvasGraySnap: LongGrayFrame?,
                                   tailFrame: CGImage?, tailOffset: Int, tailBands: LongFixedBands,
                                   tailOwnBottom: Int, tailLastSeam: Int, tailTotal: Int,
                                   canvasIsFirst: Bool, recaptured: CGImage?, recaptureAttempted: Bool) {
        guard longSession === s else { return }
        longQueue.async {
            var img: CGImage?
            var tailStep: LongStitchStep? = nil
            var tailGray: LongGrayFrame? = nil
            var recaptureResult = "not_attempted"
            var recaptureGap = false
            var footerMode = "none"
            var footerRows = 0
            var usedFrame: CGImage? = nil
            var usedOffset = tailOffset
            var usedBands = tailBands
            var usedOwnBottom = tailOwnBottom
            if vertical, let canvasSnap = canvasSnap {
                var finalCanvas = canvasSnap      // 竖向可信提交引擎已维护最终画布（含接缝裁回）
                if let tf0 = tailFrame, let cg = canvasGraySnap {
                    // T-10：先用重抓帧对缓存末帧做一次对齐（computeStep 同一实现；不改画布/质量状态）。
                    let tail = LongStitchCore.resolveTerminalTail(recaptured: recaptured, attempted: recaptureAttempted,
                                                                  cachedFrame: tf0, cachedOffset: tailOffset,
                                                                  cachedBands: tailBands, cachedOwnBottom: tailOwnBottom,
                                                                  canvas: canvasSnap, canvasGray: cg,
                                                                  canvasIsFirstFrame: canvasIsFirst,
                                                                  totalLength: tailTotal, lastSeamDocY: tailLastSeam)
                    recaptureResult = tail.result
                    recaptureGap = tail.needsGap
                    let tf = tail.frame
                    let tOff = tail.offset
                    let tOwnBottom = tail.ownBottomBand
                    // 完成补尾用「末帧自身」检测的 bottomBand（D 修订保持）；top/left/right 取 lastBands。
                    let tailFinishBands = LongFixedBands(top: tail.bands.top, bottom: tOwnBottom,
                                                         left: tail.bands.left, right: tail.bands.right)
                    let tailNeeds = LongStitchCore.needsTerminalAppend(frameTopDocY: tOff, frameHeight: tf.height,
                                                                       totalLength: tailTotal, bottomBand: tOwnBottom,
                                                                       canvasIsFirstFrame: canvasIsFirst)
                    if tailNeeds {
                        let t = LongStitchCore.terminalAppend(frame: tf, canvas: canvasSnap, canvasGray: cg,
                                                              frameTopDocY: tOff, totalLength: tailTotal,
                                                              canvasIsFirstFrame: canvasIsFirst, bands: tailFinishBands,
                                                              lastSeamDocY: tailLastSeam)
                        tailStep = t
                        if t.kind == "overlap", t.canvasOK, let composed = t.composed {
                            finalCanvas = composed
                            tailGray = t.newCanvasGray
                        }
                    }
                    // T-06：固定底栏在成图末尾只补一次（terminalAppend 之后）：追加末帧最后 bandGuard 行一直到帧底，
                    // 底栏完整不被裁切；画布恰好到内容底时与画布末尾无缝衔接并补回被 guard 多排除的 ≤8 行内容。
                    if tOwnBottom > 0 {
                        if frames >= 2 || tailStep?.kind == "overlap" {
                            if let f = LongStitchCore.appendFixedFooterOnce(canvas: finalCanvas, frame: tf,
                                                                            frameTopDocY: tOff, bottomBand: tOwnBottom) {
                                finalCanvas = f.composed
                                footerMode = f.mode
                                footerRows = f.appendedRows
                            } else {
                                footerMode = "skipped"
                            }
                        } else {
                            footerMode = "skipped_single_frame"   // 首帧画布本身已含底栏（只一帧、未补拼），不重复补
                        }
                    }
                    if tail.result == "used" {
                        usedFrame = tf
                        usedOffset = tOff
                        usedBands = tail.bands
                        usedOwnBottom = tOwnBottom
                    }
                }
                img = finalCanvas
            } else {
                img = CaptureUtil.composeStitch(strips: strips, vertical: vertical)
            }
            let ts = tailStep
            let tg = tailGray
            let recaptureResultSnap = recaptureResult
            let recaptureGapSnap = recaptureGap
            let footerModeSnap = footerMode
            let footerRowsSnap = footerRows
            let usedFrameSnap = usedFrame
            let usedOffsetSnap = usedOffset
            let usedBandsSnap = usedBands
            let usedOwnBottomSnap = usedOwnBottom
            DispatchQueue.main.async {
                // T-10：重抓没拿到 / 尺寸不符 / 对不上 / 滚过头接不上 → 已回退缓存末帧；缺口必须记入质量状态（→ pendingGap → partial）。
                if recaptureGapSnap {
                    let why: String = {
                        switch recaptureResultSnap {
                        case "capture_failed": return "terminal_recapture_failed"
                        case "size_mismatch": return "terminal_recapture_size"
                        case "unlocated": return "terminal_recapture_unlocated"
                        case "gap": return "terminal_recapture_gap"
                        default: return "terminal_recapture_failed"
                        }
                    }()
                    s.quality.rejectedFrame(why)
                    self.recordLongTrace(s, nil, kind: "rejected", rejectReason: why)
                }
                // 尾帧补拼成功：采用新画布/灰度/总长（不记 accepted，不改既有 pendingGap 语义）；
                // 失败：保留原画布并记缺口（→ pendingGap → partial）。
                if let t = ts {
                    if t.kind == "overlap", t.canvasOK, let composed = t.composed {
                        s.canvasImage = composed
                        s.totalLength = t.newTotal
                        if let tg = tg { s.canvasGray = tg }
                    } else {
                        let why = t.rejectReason.isEmpty ? "terminal_append_failed" : t.rejectReason
                        s.quality.rejectedFrame(why)
                        self.recordLongTrace(s, t, kind: "rejected", delta: t.delta, confidence: t.confidence,
                                             residual: t.score, rejectReason: why,
                                             topBand: t.topBand, bottomBand: t.bottomBand)
                    }
                }
                // T-06：底栏补齐后的最终画布/总长（成图、payload、sidecar 一致；竖向 totalLength 始终 == canvasImage.height）。
                if vertical, canvasSnap != nil, let finalImg = img {
                    s.canvasImage = finalImg
                    s.totalLength = finalImg.height
                }
                // T-10/T-06 证据写回；只在新抓帧被采用时刷新尾帧/位置/固定带。
                s.terminalRecaptureResult = recaptureResultSnap
                s.footerAppendMode = footerModeSnap
                s.footerAppendRows = footerRowsSnap
                if let uf = usedFrameSnap {
                    s.lastFrame = uf
                    s.lastOffset = usedOffsetSnap
                    s.lastBands = usedBandsSnap
                    s.lastBottomBand = usedOwnBottomSnap
                    s.lastLocatedAt = Date()
                }
                // 会话级质量快照（复核评审 M2/M14）：partial 由会话状态决定，不由完成原因推导。
                // 必须在 terminal append / 重抓缺口记录之后取（失败记 gap → pendingGap → partial；成功不改 partial）。
                let q = s.quality.partialAtFinish()
                s.partial = q.partial
                s.partialReason = q.reason
                guard let img = img else {
                    self.completeLongFailure(s, message: captureL("拼接失败：图像过大或内存不足，已采集 \(frames) 帧但未能生成图片", "Stitch failed: image too large or out of memory (\(frames) frames captured)"))
                    return
                }
                self.completeLongSuccess(s, image: img, reason: reason)
            }
        }
    }

    private func completeLongSuccess(_ s: CaptureLongSession, image: CGImage, reason: String) {
        guard longSession === s else { return }
        s.width = image.width
        s.height = image.height
        // 会话语义：partial 由 LongQualityState.partialAtFinish() 判定（gap / limit / singleFrame），在 finishLong 里快照
        let partialFlag = s.partial
        guard let stored = persistShot(image, id: nil, source: "long", partial: partialFlag) else {
            completeLongFailure(s, message: captureL("长截图已拼接（\(s.frames) 帧），但写入截图目录失败，请检查磁盘空间与权限", "Stitched \(s.frames) frames, but failed to write into the capture folder"))
            return
        }
        s.id = stored.id
        s.path = stored.path
        s.name = stored.name
        s.dataURL = CaptureUtil.dataURL(fromPNG: stored.png)
        s.status = "done"
        s.partial = partialFlag
        writeLongSidecar(s, status: "done", finalPath: stored.path)
        let n = s.frames
        let partialNote: String = {
            guard partialFlag else { return "" }
            switch s.partialReason {
            case "gap": return captureL("（可能不完整：有未补齐的拒收帧）", " (possibly incomplete: unresolved rejected frames)")
            case "limit": return captureL("（可能不完整：已到长度上限）", " (possibly incomplete: length limit reached)")
            case "singleFrame": return captureL("（仅 1 帧：未检测到滚动）", " (single frame: no scroll detected)")
            default: return captureL("（可能不完整）", " (possibly incomplete)")
            }
        }()
        switch reason {
        case "user":
            s.message = captureL("长截图完成：共 \(n) 帧", "Long capture finished: \(n) frames") + partialNote
        case "noChange":
            s.message = captureL("画面没有新的滚动内容，长截图结束：共 \(n) 帧", "No more scrolling content; long capture finished: \(n) frames")
        case "noOverlap":
            s.message = captureL("未检测到重叠（可能已到内容末尾或滚动过快），已保留 \(n) 帧的拼接结果", "No overlap detected (end of content or scrolled too fast); kept the stitched result of \(n) frames")
        case "limit":
            s.message = captureL("已达到长度/帧数上限，已保留 \(n) 帧的拼接结果", "Reached the length/frame limit; kept the stitched result of \(n) frames")
        case "timeout":
            s.message = captureL("已达最长等待时间，已保留 \(n) 帧的拼接结果", "Time limit reached; kept the stitched result of \(n) frames")
        default:
            s.message = captureL("长截图结束：共 \(n) 帧", "Long capture finished: \(n) frames")
        }
        teardownLongUI()
        restoreAppWindows()
        releaseCaptureHold("long")
        if s.aborted { return }
        // 完成后动作（评审 M6）：editor（默认）| save（只存历史）| pin | share
        switch s.postAction {
        case "save":
            return   // 已落盘历史，不打开编辑器
        case "crop":
            // P0-2：裁剪当前长截图。persistShot 已把拼接结果写入截图历史（不丢帧），
            // 这里以「裁剪工具」为初始工具打开标注编辑器，由用户在编辑器里拖框后确认裁剪。
            openEditorInternal(dataURL: s.dataURL, path: s.path, id: s.id, name: s.name, initialTool: "crop",
                               partial: partialFlag, partialReason: s.partialReason)
            return
        case "record":
            // P1-4：先完成拼接并保存到历史（persistShot 已成功），再开始区域录屏；录屏失败只提示，不丢长图。
            startRecordingAfterLong(s)
            return
        case "pin":
            self.pinAction(["dataURL": s.dataURL, "name": s.name], reply: { [weak self] res in
                if (res["ok"] as? Bool) != true {
                    self?.showCaptureHint(res["msg"] as? String ?? captureL("钉图失败", "Pin failed"))
                }
            })
            return
        case "share":
            self.presentLongShare(fileURL: URL(fileURLWithPath: s.path), partial: partialFlag)
            return
        default:
            if s.autoOpenEditor && !s.saveOnly {
                openEditorInternal(dataURL: s.dataURL, path: s.path, id: s.id, name: s.name,
                                   partial: partialFlag, partialReason: s.partialReason)
            }
        }
    }

    /// P1-4：长图落盘历史成功后，以原选区区域开始录屏（复用 recorder.startAt 的 fromEditor 语义）。
    private func startRecordingAfterLong(_ s: CaptureLongSession) {
        let r = s.cocoaRect
        let nums: [NSNumber] = [NSNumber(value: Double(r.minX)), NSNumber(value: Double(r.minY)),
                                NSNumber(value: Double(r.width)), NSNumber(value: Double(r.height))]
        FeatureRouter.shared.handleAction("recorder.startAt", params: ["rect": nums, "fromEditor": true]) { [weak self] res in
            if (res["ok"] as? Bool) != true {
                let msg = res["msg"] as? String ?? captureL("录屏启动失败（当前长图已保存到历史）", "Recording failed to start (the long capture is saved to history)")
                self?.onMain { self?.showCaptureHint(msg) }
            }
        }
    }

    /// 完成后展示系统分享面板（锚定到选区顶部的临时小面板；选择或超时后自行关闭）。
    private func presentLongShare(fileURL: URL, partial: Bool) {
        let sel = longSession?.cocoaRect ?? NSRect(x: 200, y: 200, width: 1, height: 1)
        let anchor = NSPanel(contentRect: NSRect(x: sel.minX + 8, y: sel.maxY - 2, width: 2, height: 2),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.hasShadow = false
        anchor.level = .statusBar
        anchor.ignoresMouseEvents = true
        anchor.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        anchor.contentView = host
        anchor.orderFrontRegardless()
        let picker = NSSharingServicePicker(items: [fileURL])
        picker.delegate = self
        longShareAnchor = anchor
        longSharePicker = picker
        picker.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
        if partial { showCaptureHint(captureL("结果可能不完整，分享前请确认接缝", "Result may be incomplete — check seams before sharing")) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in self?.closeLongShareAnchor() }
    }

    private func closeLongShareAnchor() {
        longShareAnchor?.orderOut(nil)
        longShareAnchor = nil
        longSharePicker = nil
    }

    private func completeLongFailure(_ s: CaptureLongSession, message: String) {
        guard longSession === s else { return }
        rememberLongFailureTarget(s)
        s.status = "failed"
        s.message = message
        writeLongSidecar(s, status: "failed")
        teardownLongUI()
        restoreAppWindows()
        releaseCaptureHold("long")
        // P0-3：长截图失败要有屏幕级反馈（后台 ⌥L 时主窗口可能关着/工具页不可见），不能只写状态。
        DispatchQueue.main.async { [weak self] in self?.presentLongFailure(message) }
    }

    private func failLong(_ s: CaptureLongSession, message: String) {
        guard longSession === s else { return }
        rememberLongFailureTarget(s)
        s.status = "failed"
        s.reason = "failure"
        s.message = message
        writeLongSidecar(s, status: "failed")
        teardownLongUI()
        restoreAppWindows()
        releaseCaptureHold("long")
        DispatchQueue.main.async { [weak self] in self?.presentLongFailure(message) }
    }

    /// 自检注入：构造一个采集中会话并走真实 completeLongFailure（不弹真 NSAlert，只记 lastLongFailure）。
    func selfTestInjectLongFailure(_ message: String, rect: NSRect = .zero) {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.selfTestInjectLongFailure(message, rect: rect) }; return }
        SelfTest.lastLongFailure = ""
        let s = CaptureLongSession()
        s.status = "capturing"
        s.cocoaRect = rect
        s.originalMouse = NSEvent.mouseLocation
        s.frames = 1
        longSession = s
        completeLongFailure(s, message: message)
    }
    /// 仅自检：走失败弹窗「重试」按钮的同一入口（retryLastLongCapture），用于验证重试路径 hold 成对释放。
    func selfTestTriggerRetryLastLongCapture() {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.selfTestTriggerRetryLastLongCapture() }; return }
        retryLastLongCapture()
    }
    func selfTestClearLongSession() {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.selfTestClearLongSession() }; return }
        longSession = nil
    }

    /// 长截图失败提示：NSAlert + 好（缺屏幕录制权限时加「打开系统设置」）；自检运行时不弹模态框，只记录。
    /// P0-5：有屏幕权限时第二按钮为「重试」（用上次失败会话的区域/模式重新开始，不重新框选）；
    /// 缺屏幕录制权限时不给「重试」（必然再失败），只给「打开系统设置」；默认按钮始终是「好」，回车只关闭、不会误触重试。
    /// SelfTest.isActive 时仍只记录 lastLongFailure，不弹 UI。
    private func presentLongFailure(_ message: String) {
        let msg = message.isEmpty ? captureL("长截图失败", "Long capture failed") : message
        if SelfTest.isActive {
            SelfTest.lastLongFailure = msg
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = captureL("长截图失败", "Long capture failed")
        alert.informativeText = msg
        alert.addButton(withTitle: captureL("好", "OK"))
        if !screenRecordingAllowed() {
            alert.addButton(withTitle: captureL("打开系统设置", "Open System Settings"))
            if alert.runModal() == .alertSecondButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            return
        }
        alert.addButton(withTitle: captureL("重试", "Retry"))
        if alert.runModal() == .alertSecondButtonReturn {
            retryLastLongCapture()
        }
    }

    /// P0-5：记下失败会话的区域/模式，供失败弹窗「重试」原位重来；采集前就失败的会话（无有效区域）不覆盖旧记录。
    private func rememberLongFailureTarget(_ s: CaptureLongSession) {
        if s.cocoaRect.width > 20 && s.cocoaRect.height > 20 {
            lastLongFailureRect = s.cocoaRect
            lastLongFailureMode = (s.mode == "horizontal") ? "horizontal" : "vertical"
        }
    }

    /// P0-5：「重试」——优先用上次失败会话的区域/模式直接重新开始长截图（不重新框选、不丢区域）；
    /// 没有可用区域时回到选区步骤。进行中再点只轻提示、不新建会话（重入保护）；录制中/无屏幕权限只提示或引导。
    private func retryLastLongCapture() {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.retryLastLongCapture() }; return }
        if let cur = longSession, cur.isActive {
            let hint = captureL("长截图进行中：Enter 完成 / Esc 取消", "Long capture in progress: Enter to finish / Esc to cancel")
            cur.hintMessage = hint
            cur.hintUntil = Date().addingTimeInterval(2.5)
            self.updateLongBar(cur)
            return
        }
        if let reason = RecorderModule.shared.captureBlockReason() {
            self.showCaptureHint(reason)
            return
        }
        if !self.screenRecordingAllowed() {
            _ = CGRequestScreenCaptureAccess()
            self.showCaptureHint(self.permissionMessage())
            return
        }
        let mode = (lastLongFailureMode == "horizontal") ? "horizontal" : "vertical"
        UserDefaults.standard.set(mode, forKey: "liuguang.capture.longMode")
        let r = lastLongFailureRect
        if r.width > 20 && r.height > 20 {
            self.cancelLongSession()
            self.teardownLongUI()
            let s = CaptureLongSession()
            s.mode = mode
            s.direction = mode
            s.autoOpenEditor = true
            s.originalMouse = NSEvent.mouseLocation
            s.generation += 1
            self.longSession = s
            // S-04b：重试直接进入采集，不走 longStart 选区；hide 前先登记并持有 long（幂等）。
            self.beginCaptureHold("long")
            self.hideAppWindows()
            self.beginLongCapture(s, rect: r)
        } else {
            // 上次失败时没有可用区域：回到选区，让用户重新框一次（方向沿用上次记忆）。
            self.longStart(["mode": mode, "openEditor": true]) { _ in }
        }
    }

    /// A5：sidecar 目录（feature_data/capture/long-sessions/<id>.json）。
    private func longSidecarDirectory() -> String {
        return featureDataDir("capture") + "/long-sessions"
    }

    /// A5：写会话 sidecar（成功/失败/取消都尽量写；原子写；只含数值/行号/原因）。
    private func writeLongSidecar(_ s: CaptureLongSession, status: String, finalPath: String = "") {
        let id: String
        if !s.id.isEmpty {
            id = s.id
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            id = "long-" + f.string(from: s.startedAt) + "-" + String(ProcessInfo.processInfo.processIdentifier)
        }
        let rect = [Double(s.cocoaRect.origin.x), Double(s.cocoaRect.origin.y),
                    Double(s.cocoaRect.width), Double(s.cocoaRect.height)]
        let seams: [LongSessionSeam] = s.trace.compactMap { e in
            guard e.kind == "appended", e.seamDocY >= 0 else { return nil }
            return LongSessionSeam(frameIndex: e.frameIndex, seamDocY: e.seamDocY, blankSeam: e.blankSeam)
        }
        let now = Date()
        let osv = ProcessInfo.processInfo.operatingSystemVersion
        let appVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let capStart = s.captureStartedAt ?? s.startedAt
        let capSpan = max(0.001, now.timeIntervalSince(capStart))
        let effFps = Double(s.captureCount) / capSpan
        let summary = LongSessionTraceSummary(
            rect: rect, width: s.width, height: s.height, frames: s.frames,
            rejected: s.quality.rejected, partial: s.partial, partialReason: s.partialReason,
            seams: seams,
            durationMs: max(0, Int(now.timeIntervalSince(s.startedAt) * 1000)),
            status: status, finalPath: finalPath,
            sessionId: id,
            startedAt: s.startedAt.timeIntervalSince1970,
            finishedAt: now.timeIntervalSince1970,
            direction: s.direction,
            platform: "macOS \(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion)",
            appVersion: appVer,
            limitReached: s.quality.limitReached,
            blankSeams: s.quality.blankSeams, nonBlankSeams: s.quality.nonBlankSeams,
            lastRejectReason: s.quality.lastRejectReason, lastConfidence: s.quality.lastConfidence,
            canvasHeight: s.canvasImage?.height ?? 0,
            finalHeight: s.height,
            captureDrops: s.captureDrops,
            effectiveFps: effFps,
            pendingFramesMax: s.pendingFramesMax,
            pendingBytesMax: s.pendingBytesMax,
            captureDuplicatesSkipped: s.captureDuplicatesSkipped,
            terminalRecaptureAttempted: s.terminalRecaptureAttempted,
            terminalRecaptureResult: s.terminalRecaptureResult,
            footerAppendRows: s.footerAppendRows)
        if let path = LongSessionSidecar.writeSidecar(dir: longSidecarDirectory(), id: id,
                                                      trace: s.trace, summary: summary) {
            s.sidecarPath = path
        }
    }

    private func longStatusPayload() -> [String: Any] {
        guard let s = longSession else { return ["ok": true, "state": "idle"] }
        var d: [String: Any] = [
            "ok": true,
            "state": s.status,
            "status": s.status,
            "frames": s.frames,
            "message": s.message,
            "modeHint": s.modeHint,
            "manual": s.manual,
            "mode": s.mode,
            "direction": s.direction,
            "reason": s.reason,
            "partial": s.partial,
            "partialReason": s.partialReason,
            "rejected": s.quality.rejected,
            "pendingGap": s.quality.pendingGap,
            "limitReached": s.quality.limitReached,
            "lastRejectReason": s.quality.lastRejectReason,
            "lastConfidence": s.quality.lastConfidence,
            "canvasHeight": s.canvasImage?.height ?? 0,
            "autoScroll": s.autoScroll,
            "waitingBack": s.waitingBack,
            "autoForward": s.autoForward,
            "autoDirFlips": s.autoDirFlips,
            "dirflipLog": s.dirflipLog,
            "saveOnly": s.saveOnly,
            "totalLength": s.totalLength,
            "lastOffset": s.lastOffset,
            "lastDelta": s.lastDelta,
            "pendingFrames": s.pendingFrames.count,
            "captureDrops": s.captureDrops,
            "pendingFramesMax": s.pendingFramesMax,
            "pendingBytesMax": s.pendingBytesMax,
            "pendingFramesLimit": longManualPendingMax,
            "pendingBytesLimit": longManualPendingBytesMax,
            "captureDuplicatesSkipped": s.captureDuplicatesSkipped,
            "captureIntervalMs": s.captureIntervalMs,
            "captureAvgMs": s.captureAvgMs,
            "captureFrames": s.captureCount,
            "terminalRecaptureAttempted": s.terminalRecaptureAttempted,
            "terminalRecaptureResult": s.terminalRecaptureResult,
            "footerAppendMode": s.footerAppendMode,
            "footerAppendRows": s.footerAppendRows,
            "sidecarPath": s.sidecarPath,
            "stripLengths": s.strips.map { s.vertical ? $0.height : $0.width }
        ]
        if s.status == "done" {
            d["dataURL"] = s.dataURL
            d["path"] = s.path
            d["id"] = s.id
            d["name"] = s.name
            d["width"] = s.width
            d["height"] = s.height
        }
        return d
    }

    private func longStopAction() -> [String: Any] {
        guard let s = longSession, s.isActive else {
            return ["ok": true, "state": longSession?.status ?? "idle", "msg": captureL("当前没有进行中的长截图", "No long capture in progress")]
        }
        if s.status == "selecting" {
            overlay?.cancel()
            return ["ok": true, "state": "cancelling"]
        }
        s.stopRequested = true
        return ["ok": true, "stopping": true, "state": s.status, "frames": s.frames]
    }

    private func longCancelAction() -> [String: Any] {
        guard let s = longSession, s.isActive else {
            return ["ok": true, "state": longSession?.status ?? "idle"]
        }
        s.aborted = true
        s.stopRequested = true
        if s.status == "selecting" {
            overlay?.cancel()
            return ["ok": true, "state": "cancelling"]
        }
        finishLong(s, reason: "cancelled")
        return ["ok": true, "state": "cancelling"]
    }

    private func cancelLongSession() {
        guard let s = longSession else { return }
        stopLongCaptureTimer()
        s.aborted = true
        s.stopRequested = true
    }

    // MARK: 长截图控制条与键盘监听

    private func startLongBar(_ s: CaptureLongSession) {
        let h: CGFloat = 60
        let w: CGFloat = 880
        let vis = (NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: s.cocoaRect.midX, y: s.cocoaRect.midY)) }) ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let sel = s.cocoaRect
        var x = sel.midX - w / 2
        x = max(vis.minX + 12, min(x, vis.maxX - w - 12))
        var y = sel.minY - h - 8                 // 贴着选区下方
        if y < vis.minY + 8 { y = sel.maxY + 8 } // 下方放不下就贴上方
        if y + h > vis.maxY - 8 { y = vis.minY + 26 }
        if NSRect(x: x, y: y, width: w, height: h).intersects(sel) { y = vis.maxY - h - 26 }

        // 遮罩层：覆盖选区所在整块屏幕，选区挖透明洞保持原样高亮、其余压暗；紫框画在选区外侧；
        // 忽略鼠标，滚动直接落到页面。层级在普通窗口之上、控制条之下（控制条不被压暗）。
        if let fp0 = longFramePanel { fp0.orderOut(nil); fp0.close(); longFramePanel = nil }
        let hostScreen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: sel.midX, y: sel.midY)) }) ?? NSScreen.main
        let screenFrame = hostScreen?.frame ?? sel.insetBy(dx: -200, dy: -200)
        let fp = NSPanel(contentRect: screenFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        fp.isFloatingPanel = true
        fp.level = .floating
        fp.isOpaque = false
        fp.backgroundColor = .clear
        fp.hasShadow = false
        fp.ignoresMouseEvents = true
        fp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        fp.hidesOnDeactivate = false
        fp.isReleasedWhenClosed = false
        let fv = CaptureLongFrameView(frame: NSRect(origin: .zero, size: screenFrame.size))
        fv.stage = NSRect(x: sel.minX - screenFrame.minX, y: sel.minY - screenFrame.minY,
                          width: sel.width, height: sel.height)
        fv.autoresizingMask = [.width, .height]
        fp.contentView = fv
        fp.orderFrontRegardless()
        longFramePanel = fp

        let panel = CaptureLongBarPanel(contentRect: NSRect(x: x, y: y, width: w, height: h),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar   // 高于遮罩层（.floating），不被压暗
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.onFinish = { [weak self] in
            self?.onMain { _ = self?.longStopAction() }
        }
        panel.onCancel = { [weak self] in
            self?.onMain { _ = self?.longCancelAction() }
        }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(srgbRed: 0.985, green: 0.987, blue: 0.992, alpha: 0.98).cgColor
        content.layer?.cornerRadius = h / 2
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor(srgbRed: 0.80, green: 0.83, blue: 0.88, alpha: 1).cgColor

        // 浮引式布局（880×60）：握把 → 裁剪/录屏（禁用灰） → 状态图标 + 标题/帧数（等待回滑） → 右侧图标组：
        // 自动滚动、保存、钉图、分享、取消 X、完成 ✓。
        let iconColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1)
        let blueColor = NSColor(srgbRed: 0.20, green: 0.47, blue: 0.93, alpha: 1)
        let redColor = NSColor(srgbRed: 0.85, green: 0.19, blue: 0.15, alpha: 1)    // #D93025，白底对比度 ≈4.77
        let greenColor = NSColor(srgbRed: 0.09, green: 0.64, blue: 0.29, alpha: 1)  // #17A34A，白底对比度 ≈3.3（图标 ≥3:1）
        let iconSize: CGFloat = 40
        let iconGap: CGFloat = 6
        let rightMargin: CGFloat = 14
        let iconY = (h - iconSize) / 2
        var nextRightX = w - rightMargin - iconSize
        let makeIcon: (String, String, String, Selector?, Bool, NSColor, CGFloat) -> CaptureLongBarButton = { symbol, name, tip, action, enabled, color, pt in
            let b = CaptureLongBarButton(title: name, target: action == nil ? nil : self, action: action)
            b.symbolName = symbol
            b.symbolPointSize = pt
            b.symbolWeight = .regular
            b.symbolColor = color
            b.textColor = color
            b.frame = NSRect(x: nextRightX, y: iconY, width: iconSize, height: iconSize)
            nextRightX -= (iconSize + iconGap)
            b.isBordered = false
            b.wantsLayer = true
            b.cornerRadius = 12
            b.layer?.masksToBounds = true
            b.fillColor = .clear
            b.fillPressedColor = NSColor(srgbRed: 0.90, green: 0.915, blue: 0.94, alpha: 1)
            b.hoverFillColor = NSColor(srgbRed: 0.945, green: 0.955, blue: 0.97, alpha: 1)
            b.isEnabled = enabled
            b.toolTip = tip
            b.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            b.setAccessibilityLabel(name)
            b.setAccessibilityHelp(tip)
            content.addSubview(b)
            return b
        }
        // 从右往左建，视觉顺序：自动滚动 → 保存 → 钉图 → 分享 → 取消 → 完成
        let btn = makeIcon("checkmark", captureL("完成", "Done"),
                           captureL("完成并拼接（回车）", "Finish and stitch (Return)"),
                           #selector(longDonePressed), true, greenColor, 21)
        btn.keyEquivalent = "\r"
        let cancelBtn = makeIcon("xmark", captureL("取消", "Cancel"),
                                 captureL("取消长截图，不保存（Esc）", "Cancel long capture, nothing saved (Esc)"),
                                 #selector(longCancelPressed), true, redColor, 20)
        cancelBtn.keyEquivalent = "\u{1b}"
        let shareBtn = makeIcon("square.and.arrow.up", captureL("分享", "Share"),
                                captureL("分享当前长截图（系统分享面板）", "Share the current long capture (system share sheet)"),
                                #selector(longSharePressed), true, iconColor, 19)
        let pinBtn = makeIcon("pin", captureL("钉图", "Pin"),
                              captureL("把当前长截图钉在桌面", "Pin the current long capture on the desktop"),
                              #selector(longPinPressed), true, iconColor, 19)
        let saveBtn = makeIcon("arrow.down.to.line", captureL("保存", "Save"),
                               captureL("保存到截图历史（不打开编辑器）", "Save to capture history (without opening the editor)"),
                               #selector(longSavePressed), true, blueColor, 19)
        let autoBtn = makeIcon("arrow.clockwise.circle", captureL("自动滚动", "Auto-scroll"),
                               captureL("自动滚动", "Auto-scroll"),
                               #selector(longAutoPressed), true, iconColor, 20)
        autoBtn.symbolActiveColor = iconColor

        // 分隔线 2（状态区与右侧图标组之间）
        let divider2 = NSView(frame: NSRect(x: autoBtn.frame.minX - 12, y: 18, width: 1, height: h - 36))
        divider2.wantsLayer = true
        divider2.layer?.backgroundColor = NSColor(srgbRed: 0.89, green: 0.91, blue: 0.94, alpha: 1).cgColor
        content.addSubview(divider2)

        // 左侧：六点握把（拖动整条控制条）
        let handle = CaptureLongBarHandleView(frame: NSRect(x: 12, y: 8, width: 24, height: h - 16))
        handle.panel = panel
        handle.toolTip = captureL("按住拖动控制条", "Drag to move the bar")
        content.addSubview(handle)
        // 裁剪 / 录屏：不再是丢弃长图的模式切换。
        // 裁剪 = 完成拼接后以裁剪工具打开编辑器；录屏 = 先保存当前长图再开始区域录屏。
        let cropBtn = makeIcon("crop", captureL("裁剪", "Crop"),
                               captureL("裁剪当前长截图（在标注编辑器里裁剪）", "Crop the current long capture (in the annotation editor)"),
                               #selector(longCropPressed), true, iconColor, 18)
        cropBtn.frame.origin.x = 40
        let recordBtn = makeIcon("video", captureL("录屏", "Record"),
                                 captureL("保存当前长图并开始区域录屏", "Save the current long capture and start area recording"),
                                 #selector(longRecordPressed), true, iconColor, 18)
        recordBtn.frame.origin.x = 80
        // 分隔线 1
        let divider1 = NSView(frame: NSRect(x: 128, y: 18, width: 1, height: h - 36))
        divider1.wantsLayer = true
        divider1.layer?.backgroundColor = NSColor(srgbRed: 0.89, green: 0.91, blue: 0.94, alpha: 1).cgColor
        content.addSubview(divider1)

        // 状态图标 + 独立两行文字：「长截图 / N 帧」或「等待回滑 / 找回重叠位置」
        let statusIcon = CaptureLongBarStatusIconView(frame: NSRect(x: 139, y: (h - 26) / 2, width: 26, height: 26))
        statusIcon.waiting = s.waitingBack
        content.addSubview(statusIcon)
        let title = NSTextField(labelWithString: s.waitingBack ? captureL("等待回滑", "Scroll back") : captureL("长截图", "Long Capture"))
        title.frame = NSRect(x: 174, y: 31, width: 300, height: 20)
        title.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        title.textColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
        title.isBordered = false
        title.backgroundColor = .clear
        title.isEditable = false
        title.isSelectable = false
        title.drawsBackground = false
        title.refusesFirstResponder = true
        content.addSubview(title)
        let frames = NSTextField(labelWithString: s.waitingBack ? captureL("找回重叠位置", "Find the overlap")
            : (s.frames > 0 ? captureL("\(s.frames) 帧", "\(s.frames) frames") : captureL("…", "…")))
        frames.frame = NSRect(x: 174, y: 9, width: 300, height: 18)
        frames.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        frames.textColor = NSColor(srgbRed: 0.45, green: 0.48, blue: 0.53, alpha: 1)
        frames.isBordered = false
        frames.backgroundColor = .clear
        frames.isEditable = false
        frames.isSelectable = false
        frames.drawsBackground = false
        frames.refusesFirstResponder = true
        content.addSubview(frames)
        panel.contentView = content
        // S5（66 §3.2 / 62 P2-10）：控制条全部 8 个按钮都进 Tab 环，按视觉顺序从左到右：
        // 裁剪 → 录屏 → 自动滚动 → 保存 → 钉图 → 分享 → 取消 → 完成（未聚焦时第一次 Tab 落在最左的裁剪）。
        panel.focusables = [cropBtn, recordBtn, autoBtn, saveBtn, pinBtn, shareBtn, cancelBtn, btn]
        longDoneButton = btn
        longCancelButton = cancelBtn
        longAutoButton = autoBtn
        longSaveButton = saveBtn
        longPinButton = pinBtn
        longShareButton = shareBtn
        longCropButton = cropBtn
        longRecordButton = recordBtn
        longBarTitleLabel = title
        longBarFramesLabel = frames
        longBarHandle = handle
        longBarStatusIcon = statusIcon
        longBarPanel = panel
        panel.orderFrontRegardless()
        // 不激活本应用、不抢键盘焦点：用户继续在原来的页面里滚动。
    }

    @objc private func longDonePressed() {
        onMain { _ = self.longStopAction() }
    }

    /// 控制条「保存」图标（下载）：只写截图历史与文件，不打开编辑器；「完成」✓ 才进编辑器。
    @objc private func longSavePressed() {
        onMain {
            guard let s = self.longSession else { return }
            if self.longBusyHintIfFinishing(s) { return }
            if s.status == "capturing", !s.aborted { s.saveOnly = true; s.postAction = "save" }
            _ = self.longStopAction()
        }
    }

    /// 控制条「钉图」：立即完成拼接并把长图钉在桌面（不打开编辑器）。
    @objc private func longPinPressed() {
        onMain {
            guard let s = self.longSession else { return }
            if self.longBusyHintIfFinishing(s) { return }
            guard s.status == "capturing", !s.aborted else { return }
            s.postAction = "pin"
            _ = self.longStopAction()
        }
    }

    /// 控制条「分享」：立即完成拼接并拉起系统分享面板。
    @objc private func longSharePressed() {
        onMain {
            guard let s = self.longSession else { return }
            if self.longBusyHintIfFinishing(s) { return }
            guard s.status == "capturing", !s.aborted else { return }
            s.postAction = "share"
            _ = self.longStopAction()
        }
    }

    /// 控制条「裁剪」：完成当前拼接（不丢帧，已拼结果 persistShot 写入历史），
    /// 再以裁剪工具打开标注编辑器（postAction="crop" → openEditorInternal(initialTool:"crop")）。不弹丢弃确认。
    @objc private func longCropPressed() {
        onMain {
            guard let s = self.longSession else { return }
            if self.longBusyHintIfFinishing(s) { return }
            guard s.status == "capturing", !s.aborted else { return }
            s.postAction = "crop"
            _ = self.longStopAction()
        }
    }
    /// 控制条「录屏」：先预检录制可用（不通过只提示，长截图保留继续，不结束）；
    /// 通过后完成拼接并保存到历史，再由 completeLongSuccess 的 "record" 分支开始区域录屏。
    @objc private func longRecordPressed() {
        onMain {
            guard let s = self.longSession else { return }
            if self.longBusyHintIfFinishing(s) { return }
            guard s.status == "capturing", !s.aborted else { return }
            if let reason = RecorderModule.shared.startBlockReason() {
                self.showCaptureHint(reason)
                return
            }
            s.postAction = "record"
            _ = self.longStopAction()
        }
    }

    /// 控制条「自动滚动」按钮：再点一次暂停；默认不滚、始终允许用户手动滚。
    @objc private func longAutoPressed() {
        onMain {
            guard let s = self.longSession else { return }
            if self.longBusyHintIfFinishing(s) { return }
            guard s.status == "capturing", !s.aborted else { return }
            if !s.autoScroll {
                guard self.accessibilityAllowed() else {
                    s.message = captureL("自动滚动需要辅助功能权限：请到 系统设置 → 隐私与安全性 → 系统与 App 保护覆盖（macOS 27.3）勾选流光拾账；也可继续手动滚动",
                                         "Auto-scroll needs Accessibility permission: System Settings → Privacy & Security → System & App Protection Overrides (macOS 27.3), enable TrafficBoard; you can also keep scrolling manually")
                    self.updateLongBar(s)
                    // 控制条按浮引不再显示长文案：权限提示改用既有 HUD 轻提示，保证用户看得到原因。
                    self.showCaptureHint(s.message)
                    // 弹系统授权提示（把流光拾账加进辅助功能列表），用户也可继续手动滚动。
                    DispatchQueue.main.async {
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    }
                    return
                }
                s.autoScroll = true
                s.pendingFrames.removeAll()   // 自动滚动不用手动高频队列的旧帧（回退手动时从新抓的帧开始）
                s.pendingSignatures.removeAll()
                s.autoIdleTicks = 0
                s.autoRetry = 0
                s.autoForward = true
                s.autoDirFlips = 0
                s.pendingAutoForward = nil
                s.autoSkipNextSend = false
                s.waitingBack = false
                s.message = captureL("自动滚动中…（可点「暂停滚动」或手动滚动）",
                                     "Auto-scrolling… (click Pause or scroll manually)")
            } else {
                s.autoScroll = false
                s.message = captureL("已暂停自动滚动（可手动滚动）", "Auto-scroll paused (scroll manually)")
            }
            self.updateLongBar(s)
        }
    }

    /// S4（66 §3.2）：拼接中（status=="finishing"）再点控制条动作不再静默忽略——给一次轻提示。
    /// 返回 true 表示已提示、调用方应直接 return。
    private func longBusyHintIfFinishing(_ s: CaptureLongSession) -> Bool {
        guard s.status == "finishing", !s.aborted else { return false }
        showCaptureHint(captureL("正在拼接，请稍候…", "Stitching, please wait…"))
        return true
    }

    /// 向选区中心发送一次滚轮事件（每次约半帧），随后由 nextLongStep 照常抓帧比较；
    /// 抓到的画面没变/没接上时 handleLongCompare 会暂停自动滚动并提示回滑。
    /// 长截图调试日志：只记比较结果/滚动步长（不记画面内容），写到 feature_data/capture/long-debug.log。
    private func longDebugLog(_ line: String) {
        let p = dataDir + "/long-debug.log"
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        let text = df.string(from: Date()) + " " + line + "\n"
        if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: p)) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? text.write(toFile: p, atomically: true, encoding: .utf8)
        }
    }

    /// forward=true 向下（看后面的内容）；false 是回滑一小步找回重叠位置。
    /// P0-1：单一投递路径（只 cghidEventTap，由系统按鼠标位置路由，不再 postToPid 三份重复投递）；
    /// macOS 滚轮符号：wheel1 = -step 向下看后续内容（41 号原实现），forward=false 回滑为 +step。
    private func sendAutoScroll(_ s: CaptureLongSession, forward: Bool? = nil) {
        guard s.autoScroll, s.status == "capturing", !s.aborted else { return }
        let frameLen = s.vertical ? (s.lastFrame?.height ?? 0) : (s.lastFrame?.width ?? 0)
        guard frameLen > 40 else { return }
        // 小步滚：每步约 22% 帧长（≤1/4 屏），保证帧间重叠足够
        let step = max(24, Int(Double(frameLen) * 0.22))
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: s.cocoaRect.midX, y: s.cocoaRect.midY)) } ?? NSScreen.main
        let sh = screen?.frame.height ?? 0
        let pt = CGPoint(x: s.cocoaRect.midX, y: sh - s.cocoaRect.midY)  // CG 左上角坐标
        let dir = forward ?? s.autoForward
        let sign = dir ? -1 : 1
        let w1 = s.vertical ? sign * step : 0
        let w2 = s.vertical ? 0 : sign * step
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(w1), wheel2: Int32(w2), wheel3: 0) else { return }
        ev.location = pt
        ev.post(tap: .cghidEventTap)
        s.pendingAutoForward = dir
        longDebugLog("[long] scroll path=cghid step=\(step) forward=\(dir) auto=\(s.autoScroll) retry=\(s.autoRetry) dirFlips=\(s.autoDirFlips) pt=\(Int(pt.x)),\(Int(pt.y))")
    }

    @objc private func longCancelPressed() {
        onMain { _ = self.longCancelAction() }
    }

    private func updateLongBar(_ s: CaptureLongSession) {
        guard longSession === s else { return }
        // S4：拼接中状态区直接显示「正在拼接…」，不再只显示「长截图 / N 帧」。
        longBarTitleLabel?.stringValue = s.status == "finishing"
            ? captureL("正在拼接…", "Stitching…")
            : (s.waitingBack ? captureL("等待回滑", "Scroll back") : captureL("长截图", "Long Capture"))
        longBarFramesLabel?.stringValue = s.waitingBack ? captureL("找回重叠位置", "Find the overlap")
            : (s.frames > 0 ? captureL("\(s.frames) 帧", "\(s.frames) frames") : captureL("…", "…"))
        let autoName = s.autoScroll ? captureL("暂停滚动", "Pause auto-scroll") : captureL("自动滚动", "Auto-scroll")
        longAutoButton?.title = autoName
        longAutoButton?.toolTip = autoName
        longAutoButton?.setAccessibilityLabel(autoName)
        longAutoButton?.isActiveState = s.autoScroll
        longBarStatusIcon?.waiting = s.waitingBack
    }

    private func startLongKeyMonitors(_ s: CaptureLongSession) {
        stopLongKeyMonitors()
        // 全局只接管 Esc（取消）；回车只在本应用前台时完成，避免用户在别的应用回车误结束长截图。
        let handler: (NSEvent) -> Void = { [weak self] ev in
            guard ev.keyCode == 53 else { return }
            self?.onMain {
                guard let sess = self?.longSession, sess.isActive else { return }
                _ = self?.longCancelAction()
            }
        }
        longLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self = self, let sess = self.longSession, sess.isActive else { return ev }
            if ev.keyCode == 53 {
                self.onMain { _ = self.longCancelAction() }
                return nil
            }
            if ev.keyCode == 36 || ev.keyCode == 76 {
                self.onMain { _ = self.longStopAction() }
                return nil
            }
            return ev
        }
        if accessibilityAllowed() {
            longKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { ev in
                handler(ev)
            }
        }
        // 手动滚轮：只记录「用户确实滚过」，用于画面连续不变时进入浮引式「等待回滑」两态（不影响拼接）。
        longScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] _ in
            self?.onMain { self?.noteManualLongScroll() }
        }
        longLocalScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] ev in
            self?.noteManualLongScroll()
            return ev
        }
    }

    private func stopLongKeyMonitors() {
        if let m = longLocalMonitor {
            NSEvent.removeMonitor(m)
            longLocalMonitor = nil
        }
        if let m = longKeyMonitor {
            NSEvent.removeMonitor(m)
            longKeyMonitor = nil
        }
        if let m = longScrollMonitor {
            NSEvent.removeMonitor(m)
            longScrollMonitor = nil
        }
        if let m = longLocalScrollMonitor {
            NSEvent.removeMonitor(m)
            longLocalScrollMonitor = nil
        }
    }

    /// 用户手动滚轮（全局/本应用监听）或自检注入：标记「滚过了」，由 handleLongCompare 判断画面是否变化。
    private func noteManualLongScroll() {
        guard let s = longSession, s.status == "capturing", !s.autoScroll else { return }
        s.manualScrollAt = Date()
        s.manualScrollPending = true
    }

    private func teardownLongUI() {
        stopLongCaptureTimer()
        if let s = longSession { s.pendingFrames.removeAll(); s.pendingSignatures.removeAll() }
        stopLongKeyMonitors()
        longBarPanel?.orderOut(nil)
        longBarPanel = nil
        longBarTitleLabel = nil
        longBarFramesLabel = nil
        longBarHandle = nil
        longBarStatusIcon = nil
        longDoneButton = nil
        longCancelButton = nil
        longAutoButton = nil
        longSaveButton = nil
        longPinButton = nil
        longShareButton = nil
        longCropButton = nil
        longRecordButton = nil
        longFramePanel?.orderOut(nil)
        longFramePanel?.close()
        longFramePanel = nil
    }

    // MARK: NSWindowDelegate

    /// 标题栏红叉 / ⌘W（窗口菜单的 performClose）走这里。
    /// P1-02（2027-01-01）：编辑器有未保存标注时关闭要先三选一确认（保存并关闭 / 不保存并关闭 / 取消＝留在编辑器、
    /// 标注保留）；无改动保持原行为直接关闭、不打扰。未保存状态（state.modified / textEdit）与确认框都在页面里，
    /// 而 windowShouldClose 是同步 Bool、等不了异步确认框，所以这里先拦下关闭、把意图交给页面（__captureRequestClose）：
    /// 页面选“保存并关闭/不保存并关闭”或无改动时发 capture.closeEditor，由 handle("closeEditor") 置
    /// editorCloseApproved=true 后放行；点“取消”/Esc 则留在编辑器。保存成功/完成/钉图等程序性关闭同样走该桥，不询问。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === editorWindow && !editorCloseApproved {
            requestEditorCloseFromPage()
            return false
        }
        return true
    }

    /// P1-02：把窗口级关闭意图（标题栏红叉 / ⌘W）转交页面，由页面 doClose 按“有改动才三选一”处理。
    /// 页面还没有这个入口（旧页面或加载失败）时回退为直接关闭，保证窗口关得掉。
    private func requestEditorCloseFromPage() {
        if editorClosePending { return }
        guard let wv = editorWebView else {
            editorCloseApproved = true
            editorWindow?.close()
            return
        }
        editorClosePending = true
        wv.evaluateJavaScript("!!(window.__captureRequestClose && window.__captureRequestClose())") { [weak self] value, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.editorClosePending = false
                var handled = false
                if let b = value as? Bool { handled = b }
                else if let n = value as? NSNumber { handled = n.boolValue }
                if !handled {
                    self.editorCloseApproved = true
                    self.editorWindow?.close()
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === editorWindow {
            let pinEditClosing = (pinEditPanel != nil)
            editorWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "captureBridge")
            editorWindow = nil
            editorWebView = nil
            editorBridge = nil
            editorInPlace = false
            editorCloseApproved = false
            editorClosePending = false
            HotkeyCenter.shared.setWebTextInputFocused(false, source: "capture")
            // 清理截图期间隐藏的窗口记录；主窗口不在这里恢复/激活（用户自己从 Dock/菜单栏打开）。
            self.restoreAppWindows()
            if pinEditClosing {
                // 钉图就地编辑：完成→显示更新后的钉图；取消→恢复原钉图。不弹主窗口打扰桌面。
                self.finishPinEditAfterEditorClosed()
            }
        }
        if win === ocrTextPanel { ocrTextPanel = nil }
        if win === pinEditPanel { pinEditPanel = nil; pinEditId = ""; pinEditDone = false }
        pinPanels.removeAll { $0 === win }
        if win === longBarPanel {
            longBarPanel = nil
            longBarTitleLabel = nil
            longBarFramesLabel = nil
            longBarHandle = nil
            longBarStatusIcon = nil
            longDoneButton = nil
            longCancelButton = nil
            longAutoButton = nil
            longSaveButton = nil
            longPinButton = nil
            longShareButton = nil
            longCropButton = nil
            longRecordButton = nil
        }
        if win === longFramePanel { longFramePanel = nil }
    }

    // MARK: - 应用内自检辅助（仅 LIUGUANG_SELFTEST 使用；普通启动不走这些方法）

    var selfTestOverlay: CaptureOverlayController? { overlay }
    var selfTestOverlayActive: Bool { overlay?.active == true }
    var hasOpenEditor: Bool { editorWindow != nil }
    var selfTestEditorWindow: NSWindow? { editorWindow }
    var selfTestEditorWebView: WKWebView? { editorWebView }
    var selfTestEditorInPlace: Bool { editorInPlace }
    /// 最近一次区域截图的交接耗时：releaseAtMs（仅基准）、captureMs、editorOnScreenMs、overlayClosedMs。
    var selfTestInPlaceTransition: [String: Any] { inPlaceTransition }
    var selfTestPinCount: Int { pinPanels.count }

    // MARK: 钉图/菜单自检钩子（仅自检读取/驱动；普通用户流程不走）

    var selfTestPinInfo: [[String: Any]] {
        return pinPanels.map { p in
            let v = p.contentView as? CapturePinView
            return ["id": v?.shotId ?? "", "visible": p.isVisible,
                    "alpha": Double(p.alphaValue), "pinLevel": v?.pinLevel ?? -1,
                    "windowLevel": Double(p.level.rawValue),
                    "joinAllSpaces": p.collectionBehavior.contains(.canJoinAllSpaces),
                    "frame": [Double(p.frame.minX), Double(p.frame.minY), Double(p.frame.width), Double(p.frame.height)],
                    "image": [v?.image.width ?? 0, v?.image.height ?? 0],
                    "editing": pinEditPanel === p,
                    "allPinsVisible": v?.allPinsVisibleProvider?() ?? false,
                    "ocr": ocrTextPanelText.isEmpty ? "" : ocrTextPanelText]
        }
    }

    func selfTestPinMenuInfo(_ index: Int) -> [String: Any] {
        guard index >= 0, index < pinPanels.count,
              let view = pinPanels[index].contentView as? CapturePinView else { return [:] }
        let menu = view.makeMenu()
        func describe(_ m: NSMenu) -> [[String: Any]] {
            var out: [[String: Any]] = []
            for it in m.items {
                if it.isSeparatorItem { out.append(["sep": true]); continue }
                var d: [String: Any] = [
                    "title": it.title, "enabled": it.isEnabled, "on": it.state == .on,
                    "action": it.action.map { NSStringFromSelector($0) } ?? "",
                    "tag": it.tag, "key": it.keyEquivalent,
                    "mods": Int(it.keyEquivalentModifierMask.rawValue),
                    "hasSubmenu": it.submenu != nil
                ]
                if let sub = it.submenu { d["submenu"] = describe(sub) }
                out.append(d)
            }
            return out
        }
        return ["items": describe(menu)]
    }

    /// 找到菜单项（含子菜单）并走真实的 target/action 发送，验证菜单可达性。tag<0 表示不按 tag 过滤。
    @discardableResult
    func selfTestPinPerformMenuAction(_ index: Int, _ actionName: String, tag: Int = -1) -> Bool {
        guard index >= 0, index < pinPanels.count,
              let view = pinPanels[index].contentView as? CapturePinView else { return false }
        let menu = view.makeMenu()
        var found: NSMenuItem?
        func find(_ m: NSMenu) {
            for it in m.items {
                if let sel = it.action, NSStringFromSelector(sel) == actionName, (tag < 0 || it.tag == tag) {
                    found = it; return
                }
                if let sub = it.submenu { find(sub); if found != nil { return } }
            }
        }
        find(menu)
        guard let item = found, let sel = item.action else { return false }
        return NSApp.sendAction(sel, to: item.target, from: item)
    }

    // MARK: 钉图 Live Text 自检钩子（仅 LIUGUANG_SELFTEST；普通用户流程不走）

    /// 仅自检：钉图 Live Text 能力/挂载/菜单提示（macOS 13+ 才可能有 overlay；14+ 才有 selectedText）。
    func selfTestPinLiveTextInfo(_ index: Int) -> [String: Any] {
        guard index >= 0, index < pinPanels.count,
              let v = pinPanels[index].contentView as? CapturePinView else { return [:] }
        let hintTitle = captureL("在文字上拖动：选中文字", "Drag over text: select text")
        let menu = v.makeMenu()
        let hint = menu.items.first { $0.title == hintTitle }
        var out: [String: Any] = ["supported": CapturePinView.isLiveTextSupported,
                "installed": v.liveTextEnabled,
                "displayImageView": v.displaysRealImageView,
                "overlayTrackingImage": v.liveTextTracksImageView,
                "hasSelection": v.liveTextHasActiveSelection,
                "selectedText": v.liveTextSelectedText,
                "hintShown": hint != nil && hint?.isEnabled == false && hint?.action == nil,
                "osMajor": ProcessInfo.processInfo.operatingSystemVersion.majorVersion]
        if #available(macOS 13.0, *), let ov = v.liveTextOverlayForTesting() {
            // VisionKit 的这些属性是 MainActor 隔离的；本钩子由 onMain 调用，这里显式声明主线程隔离。
            let diag: [String: Any] = MainActor.assumeIsolated {
                let c = NSPoint(x: v.bounds.midX, y: v.bounds.midY)
                let op = ov.convert(c, from: v)
                return ["hasTextCenter": ov.hasText(at: op),
                        "hasInteractiveCenter": ov.hasInteractiveItem(at: op),
                        "overlayFrame": NSStringFromRect(ov.frame),
                        "contentRect": NSStringFromRect(ov.contentsRect),
                        "analysisResultsText": (ov.analysis != nil)]
            }
            for (k, val) in diag { out[k] = val }
        }
        return out
    }

    /// 仅自检：钉图 (x,y) 的命中视图类名——文字上应为 ImageAnalysisOverlayView，空白处应为 CapturePinView。
    func selfTestPinHitViewName(_ index: Int, x: CGFloat, y: CGFloat) -> String {
        guard index >= 0, index < pinPanels.count,
              let v = pinPanels[index].contentView as? CapturePinView else { return "" }
        // AppKit 的 hitTest(_:) 接收的是「父视图坐标系」点；钩子传入的是钉图局部坐标，
        // 必须先转到 superview 再调，否则真实命中的文字会被误测成空白（导致自检误报）。
        let local = NSPoint(x: x, y: y)
        let inSuper = v.superview.map { v.convert(local, to: $0) } ?? local
        return v.hitTest(inSuper).map { NSStringFromClass(type(of: $0)) } ?? "nil"
    }

    /// 仅自检：钉图内容视图当前点尺寸（自检按比例取样，不能把 Retina 图像像素当视图点）。
    func selfTestPinViewSize(_ index: Int) -> [Double] {
        guard index >= 0, index < pinPanels.count,
              let v = pinPanels[index].contentView as? CapturePinView else { return [] }
        return [Double(v.bounds.width), Double(v.bounds.height)]
    }

    /// 仅自检（macOS 14+）：把识别出的文字整段选中（不模拟鼠标拖动），用于验证 Esc/⌘C 路径。
    @discardableResult
    func selfTestPinSelectAllLiveText(_ index: Int) -> Bool {
        guard index >= 0, index < pinPanels.count,
              let v = pinPanels[index].contentView as? CapturePinView else { return false }
        if #available(macOS 14.0, *) { return v.selectAllLiveTextForTesting() }
        return false
    }

    /// 仅自检：走与 ⌘C 相同的复制路径（不合成键盘事件），返回是否已写入剪贴板。
    @discardableResult
    func selfTestPinCopyLiveTextSelection(_ index: Int) -> Bool {
        guard index >= 0, index < pinPanels.count,
              let v = pinPanels[index].contentView as? CapturePinView else { return false }
        return v.copyLiveTextSelection()
    }

    /// 仅自检：Esc 消费逻辑（有选中→取消选中并返回 true，钉图不关；否则 false）。
    func selfTestPinConsumeEscape(_ index: Int) -> Bool {
        guard index >= 0, index < pinPanels.count,
              let v = pinPanels[index].contentView as? CapturePinView else { return false }
        return v.consumeLiveTextEscape()
    }

    var selfTestPinEditState: [String: Any] {
        return ["editing": pinEditPanel != nil, "done": pinEditDone, "id": pinEditId,
                "editorOpen": editorWindow != nil, "inPlace": editorInPlace, "pinCount": pinPanels.count,
                "panelHidden": (pinEditPanel != nil) && (pinEditPanel?.isVisible == false),
                "pinEditCloseApproved": editorCloseApproved,
                "editorBackdropDim": lastInPlaceBackdropDim,
                "editorFrame": editorWindow.map { NSStringFromRect($0.frame) } ?? ""]
    }

    var selfTestOcrPanelText: String { ocrTextPanelText }
    var selfTestOcrPanelRawText: String { ocrTextPanelRaw }
    var selfTestOcrPanelVisible: Bool { ocrTextPanel?.isVisible ?? false }
    var selfTestOcrPanelSelectable: Bool {
        guard let v = ocrTextPanel?.contentView else { return false }
        for sub in v.subviews {
            if let sv = sub as? NSScrollView, let tv = sv.documentView as? NSTextView {
                return tv.isSelectable && !tv.isEditable
            }
        }
        return false
    }
    var selfTestOcrCopyEnabled: Bool {
        guard let v = ocrTextPanel?.contentView else { return false }
        for sub in v.subviews {
            if let b = sub as? NSButton, (b.title.contains("复制") || b.title.contains("Copy")) { return b.isEnabled }
        }
        return false
    }
    /// 只读：某条截图历史的摘要（宽度/高度/字节/文件是否存在），用于验证钉图编辑回写同 id。
    func selfTestHistoryItemInfo(_ id: String) -> [String: Any] {
        guard let it = findHistoryItem(id) else { return [:] }
        let path = it["path"] as? String ?? ""
        return ["id": id, "width": it["width"] ?? 0, "height": it["height"] ?? 0,
                "bytes": it["bytes"] ?? 0, "path": path,
                "exists": FileManager.default.fileExists(atPath: path)]
    }
    var selfTestEditorBackdropDim: Bool { lastInPlaceBackdropDim }
    func selfTestCloseOcrPanel() { onMain { self.ocrTextPanel?.close(); self.ocrTextPanel = nil } }

    /// 仅自检：合成双击事件送给钉图视图（clickCount=2 → 双击移除；单击拖动不受影响）。
    @discardableResult
    func selfTestPinDoubleClick(_ index: Int) -> Bool {
        guard index >= 0, index < pinPanels.count,
              let view = pinPanels[index].contentView as? CapturePinView,
              let ev = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10),
                                          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: pinPanels[index].windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 2, pressure: 1) else { return false }
        view.mouseDown(with: ev)
        return true
    }
    var selfTestLongPayload: [String: Any] { longStatusPayload() }
    var selfTestAccessibilityTrusted: Bool { accessibilityAllowed() }
    var selfTestCanPostEvents: Bool { CGPreflightPostEventAccess() }
    var selfTestLongActive: Bool { longSession?.isActive == true }
    /// S-04b：长截图 hold 状态（自检断言 begin/release 成对：active 恢复 false 且 kept 清空）。
    var selfTestCaptureHoldActive: Bool { CaptureHold.active }
    var selfTestCaptureHoldKept: [Int] { Array(CaptureHold.keptWindowNumbers).sorted() }
    /// CAP-04：给 RecorderModule 预检用——长截图选区/倒计时/采集/拼接中均算进行中。
    var hasActiveLongSession: Bool { longSession?.isActive == true }
    var selfTestLastEditorMetrics: [String: Any] { lastEditorWindowMetrics }
    /// 控制条不再显示长文案（浮引式只有「长截图 / N 帧」或「等待回滑 / 找回重叠位置」），
    /// 自检仍按原语义返回「此刻生效的消息」：短暂 HUD 提示优先，否则会话 message。
    var selfTestLongBarMessage: String {
        guard let s = longSession else { return "" }
        let showHint = s.hintUntil > Date() && !s.hintMessage.isEmpty
        return showHint ? s.hintMessage : s.message
    }
    var selfTestLongFrames: Int { longSession?.frames ?? 0 }
    var selfTestLongOffset: Int { longSession?.lastOffset ?? -1 }
    var selfTestLongTotalLength: Int { longSession?.totalLength ?? -1 }
    var selfTestLongBarWindowNumber: Int { longBarPanel?.windowNumber ?? 0 }

    /// 仅自检：用 App 自己的屏幕录制权限截取控制条区域（真实像素证据），写到 path；不进用户流程。
    func selfTestCaptureLongBar(_ path: String) -> [String: Any] {
        guard let panel = longBarPanel, panel.isVisible else { return ["ok": false, "msg": "no bar"] }
        let frame = panel.frame
        guard let img = CaptureUtil.captureRegion(cocoaRect: frame, refs: CaptureUtil.screenRefs()) else {
            return ["ok": false, "msg": "capture failed", "frame": NSStringFromRect(frame)]
        }
        guard let png = CaptureUtil.pngData(from: img) else { return ["ok": false, "msg": "png failed"] }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { return ["ok": false, "msg": "write failed"] }
        return ["ok": true, "path": path, "width": img.width, "height": img.height, "bytes": png.count, "frame": NSStringFromRect(frame)]
    }

    /// 仅自检：长截图遮罩层的几何/层级/穿透信息。
    func selfTestLongFrameProbe() -> [String: Any] {
        guard let fp = longFramePanel, fp.isVisible,
              let fv = fp.contentView as? CaptureLongFrameView, let scr = fp.screen else {
            return ["ok": false, "msg": "no frame"]
        }
        let sf = scr.frame
        let stageGlobal = fv.stage.offsetBy(dx: sf.minX, dy: sf.minY)
        var out: [String: Any] = ["ok": true]
        out["screenFrame"] = NSStringFromRect(sf)
        out["panelFrame"] = NSStringFromRect(fp.frame)
        out["stage"] = NSStringFromRect(fv.stage)
        out["stageGlobal"] = NSStringFromRect(stageGlobal)
        out["level"] = Double(fp.level.rawValue)
        out["barLevel"] = Double(longBarPanel?.level.rawValue ?? -1)
        out["ignoresMouseEvents"] = fp.ignoresMouseEvents
        out["holeHitTestNil"] = fv.hitTest(NSPoint(x: fv.stage.midX, y: fv.stage.midY)) == nil
        return out
    }

    /// 仅自检（离屏、不碰屏幕）：把遮罩视图渲染到白底位图上，用像素验证「洞内保持纯白、洞外压暗、紫框画在洞外」。
    func selfTestRenderLongFrame(_ path: String) -> [String: Any] {
        guard let fv = longFramePanel?.contentView as? CaptureLongFrameView else { return ["ok": false, "msg": "no frame"] }
        let b = fv.bounds
        guard b.width > 1, b.height > 1, fv.stage.width > 1, fv.stage.height > 1 else { return ["ok": false, "msg": "bad bounds"] }
        guard let rep = fv.bitmapImageRepForCachingDisplay(in: b) else { return ["ok": false, "msg": "no rep"] }
        fv.cacheDisplay(in: b, to: rep)
        let w = rep.pixelsWide, h = rep.pixelsHigh
        guard w > 1, h > 1,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return ["ok": false, "msg": "no ctx"] }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))   // 模拟选区洞下的白色页面
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if let cg = rep.cgImage { ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        guard let out = ctx.makeImage(), let png = CaptureUtil.pngData(from: out) else { return ["ok": false, "msg": "png failed"] }
        try? png.write(to: URL(fileURLWithPath: path))
        let outRep = NSBitmapImageRep(cgImage: out)
        func rgb(_ p: NSPoint) -> [Int] {
            let x = max(0, min(w - 1, Int(p.x * CGFloat(w) / b.width)))
            // NSBitmapImageRep.colorAt 以图像左上为原点（视图坐标是左下原点），y 需翻转
            let y = max(0, min(h - 1, h - 1 - Int(p.y * CGFloat(h) / b.height)))
            guard let c = outRep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
            return [Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255))]
        }
        let midY = fv.stage.midY
        return ["ok": true, "path": path, "w": w, "h": h,
                "inside": rgb(NSPoint(x: fv.stage.midX, y: midY)),
                "outside": rgb(NSPoint(x: fv.stage.minX - 40, y: midY)),
                "border": rgb(NSPoint(x: fv.stage.minX - 3.6, y: midY))]
    }

    /// 仅自检：真的抓一次屏幕（选区 + 外扩 80pt）存 PNG，肉眼核对「选区白/外压暗/紫框」的实际合成效果。
    func selfTestCaptureLongFrame(_ path: String, contentPath: String = "") -> [String: Any] {
        guard let fp = longFramePanel, fp.isVisible,
              let fv = fp.contentView as? CaptureLongFrameView, let scr = fp.screen else {
            return ["ok": false, "msg": "no frame"]
        }
        let sf = scr.frame
        let stageGlobal = fv.stage.offsetBy(dx: sf.minX, dy: sf.minY)
        var out: [String: Any] = ["ok": true, "stageGlobal": NSStringFromRect(stageGlobal)]
        if !contentPath.isEmpty, let cimg = CaptureUtil.captureRegion(cocoaRect: stageGlobal, refs: CaptureUtil.screenRefs()),
           let cpng = CaptureUtil.pngData(from: cimg) {
            // 与长截图抓帧完全相同的裁剪：只看选区内被抓到了什么（用来排查边框/遮罩是否污染）
            try? cpng.write(to: URL(fileURLWithPath: contentPath))
            out["content"] = ["path": contentPath, "width": cimg.width, "height": cimg.height, "bytes": cpng.count]
        }
        let r = stageGlobal.insetBy(dx: -80, dy: -80).intersection(sf)
        guard let img = CaptureUtil.captureRegion(cocoaRect: r, refs: CaptureUtil.screenRefs()) else {
            out["ok"] = false; out["msg"] = "capture failed"; return out
        }
        guard let png = CaptureUtil.pngData(from: img) else { out["ok"] = false; out["msg"] = "png failed"; return out }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { out["ok"] = false; out["msg"] = "write failed"; return out }
        out["path"] = path; out["width"] = img.width; out["height"] = img.height
        out["bytes"] = png.count; out["rect"] = NSStringFromRect(r)
        return out
    }

    /// 浮引式控制条的可检验指标：可访问名称/图标名/启用态/tooltip/颜色对比度/尺寸/布局/拖拽夹取。只读。
    var selfTestLongBarMetrics: [String: Any] {
        func rgb(_ c: NSColor) -> [Double] {
            let s = c.usingColorSpace(.sRGB) ?? c
            return [Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent), Double(s.alphaComponent)]
        }
        func info(_ b: CaptureLongBarButton?) -> [String: Any] {
            guard let b = b else { return ["present": false] }
            // 图标按钮常态透明底（画在白色胶囊上）：对比度按白底算；文本按钮仍按自身底色算。
            let contrastBase: NSColor = ((b.symbolName ?? "").isEmpty ? b.fillColor : NSColor.white)
            var d: [String: Any] = [
                "present": true, "title": b.title,
                "accessibleName": b.accessibilityLabel() ?? b.title,
                "symbol": b.symbolName ?? "", "enabled": b.isEnabled, "tooltip": b.toolTip ?? "",
                "width": Double(b.frame.width), "height": Double(b.frame.height),
                "frame": NSStringFromRect(b.frame),
                "fill": rgb(b.fillColor), "text": rgb(b.textColor),
                "contrast": CaptureLongBarButton.contrast(contrastBase, b.textColor),
                "bold": (b.font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false),
                "fontSize": Double(b.font?.pointSize ?? 0),
                "layerBacked": b.layer != nil,
                "layerBgMatchesFill": {
                    guard let cg = b.layer?.backgroundColor,
                          let lc = NSColor(cgColor: cg)?.usingColorSpace(.sRGB),
                          let fc = b.fillColor.usingColorSpace(.sRGB) else { return false }
                    return abs(Double(lc.redComponent) - Double(fc.redComponent)) < 0.002
                        && abs(Double(lc.alphaComponent) - Double(fc.alphaComponent)) < 0.002
                }(),
                "focused": b.isFocusedNow, "hidden": b.isHidden,
                "superviewBounds": NSStringFromRect(b.superview?.bounds ?? .zero)
            ]
            if let lb = b.layer?.backgroundColor.flatMap({ NSColor(cgColor: $0) }) { d["layerBackground"] = rgb(lb) }
            return d
        }
        let titleFrame = longBarTitleLabel?.frame ?? .zero
        let framesFrame = longBarFramesLabel?.frame ?? .zero
        let statusFrame = titleFrame.union(framesFrame)
        let messageNow: String = {
            guard let s = longSession else { return "" }
            let showHint = s.hintUntil > Date() && !s.hintMessage.isEmpty
            return showHint ? s.hintMessage : s.message
        }()
        var out: [String: Any] = [
            "done": info(longDoneButton), "cancel": info(longCancelButton), "auto": info(longAutoButton),
            "save": info(longSaveButton), "pin": info(longPinButton), "share": info(longShareButton),
            "crop": info(longCropButton), "record": info(longRecordButton),
            "autoScroll": longSession?.autoScroll ?? false,
            "waitingBack": longSession?.waitingBack ?? false,
            "statusIconWaiting": longBarStatusIcon?.waiting ?? false,
            "saveOnly": longSession?.saveOnly ?? false,
            "autoDirFlips": longSession?.autoDirFlips ?? 0,
            "dirflipLog": longSession?.dirflipLog ?? [],
            "framesLabel": longBarFramesLabel?.stringValue ?? "",
            "framesLabelFrame": NSStringFromRect(framesFrame),
            "titleLabel": longBarTitleLabel?.stringValue ?? "",
            "titleFrame": NSStringFromRect(titleFrame),
            "statusIconFrame": NSStringFromRect(longBarStatusIcon?.frame ?? .zero),
            "handleFrame": NSStringFromRect(longBarHandle?.frame ?? .zero),
            "handleDraggable": longBarHandle?.panel != nil,
            "barWidth": Double(longBarPanel?.frame.width ?? 0), "barHeight": Double(longBarPanel?.frame.height ?? 0),
            "windowNumber": longBarPanel?.windowNumber ?? 0,
            "label": messageNow,
            "labelFrame": NSStringFromRect(statusFrame),
            "cancelFrame": NSStringFromRect(longCancelButton?.frame ?? .zero),
            "doneFrame": NSStringFromRect(longDoneButton?.frame ?? .zero),
            "autoFrame": NSStringFromRect(longAutoButton?.frame ?? .zero),
            "saveFrame": NSStringFromRect(longSaveButton?.frame ?? .zero),
            "pinFrame": NSStringFromRect(longPinButton?.frame ?? .zero),
            "shareFrame": NSStringFromRect(longShareButton?.frame ?? .zero),
            "cropFrame": NSStringFromRect(longCropButton?.frame ?? .zero),
            "recordFrame": NSStringFromRect(longRecordButton?.frame ?? .zero)
        ]
        if let tl = longBarTitleLabel { out["titleTextColor"] = rgb(tl.textColor ?? .black) }
        return out
    }
    /// 仅自检：验证「拖动控制条」的原点夹取（与握把拖动同一 clampLongBarOrigin）。
    func selfTestLongBarClampProbe(_ origin: [Double], _ size: [Double], _ visible: [Double]) -> [Double] {
        guard origin.count == 2, size.count == 2, visible.count == 4 else { return [] }
        let p = clampLongBarOrigin(NSPoint(x: origin[0], y: origin[1]),
                                   size: NSSize(width: size[0], height: size[1]),
                                   visible: NSRect(x: visible[0], y: visible[1], width: visible[2], height: visible[3]))
        return [Double(p.x), Double(p.y)]
    }
    /// 仅自检：让控制条成为 key 并把焦点放到「完成」，用于验证自绘焦点环（不进用户流程）。
    func selfTestFocusLongBarDone() {
        guard let p = longBarPanel, let b = longDoneButton else { return }
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(b)
        b.needsDisplay = true
    }
    func selfTestLongBarFocusInfo() -> [String: Any] {
        return ["focusedTitle": (longBarPanel?.firstResponder as? CaptureLongBarButton)?.title ?? "",
                "doneFocused": longDoneButton?.isFocusedNow ?? false,
                "cancelFocused": longCancelButton?.isFocusedNow ?? false,
                "panelKey": longBarPanel?.isKeyWindow ?? false]
    }
    func selfTestSetForcedAccessibility(_ v: Bool?) { forcedAccessibilityForSelfTest = v }
    /// 仅自检：走控制条「自动滚动」按钮同一入口（longAutoPressed，含权限判断）。
    func selfTestPressLongAuto(_ on: Bool) {
        guard let s = longSession, s.status == "capturing" else { return }
        if on != s.autoScroll { onMain { self.longAutoPressed() } }
    }
    /// 仅自检：走控制条「保存」图标同一入口（longSavePressed）。
    func selfTestPressLongSave() { onMain { self.longSavePressed() } }
    /// 仅自检：走控制条「完成」按钮同一入口（longDonePressed）。
    func selfTestPressLongDone() { onMain { self.longDonePressed() } }
    /// 仅自检：注入一次「用户手动滚轮」标记（不真发滚轮），用于「等待回滑」两态验证。
    func selfTestNoteManualScroll() { onMain { self.noteManualLongScroll() } }
    /// 仅自检：复位「等待回滑」两态（下一帧重新计数）。
    func selfTestResetLongWaiting() {
        onMain {
            guard let s = self.longSession else { return }
            s.waitingBack = false
            s.manualScrollPending = false
            s.manualIdenticalCount = 0
            s.manualScrollAt = .distantPast
            self.updateLongBar(s)
        }
    }
    /// 仅自检：按真实 mouseDragged 同一 applyDrag 路径移动控制条，返回前后原点与屏幕 visibleFrame。
    func selfTestDragLongBar(dx: Double, dy: Double) -> [String: Any] {
        var out: [String: Any] = ["ok": false]
        onMain {
            guard let p = self.longBarPanel, let h = self.longBarHandle else { return }
            let before = p.frame.origin
            let vis = (p.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            let after = h.applyDrag(from: before, by: NSPoint(x: CGFloat(dx), y: CGFloat(dy)))
            out = ["ok": true, "before": NSStringFromPoint(before), "after": NSStringFromPoint(after),
                   "visible": NSStringFromRect(vis), "frameSize": NSStringFromSize(p.frame.size)]
        }
        return out
    }
    /// 仅自检：不经过权限判断直接打开/关闭当前长截图会话的自动滚动（验证 CGEvent 滚轮是否真的能驱动页面）。
    func selfTestSetLongAuto(_ on: Bool) {
        guard let s = longSession, s.status == "capturing" else { return }
        s.autoScroll = on
        s.autoIdleTicks = 0
        s.autoRetry = 0
        updateLongBar(s)
    }
    func selfTestClampEditorFrame(_ requested: [Double], _ visible: [Double], margin: Double) -> [Double] {
        let r = NSRect(x: requested[0], y: requested[1], width: requested[2], height: requested[3])
        let v = NSRect(x: visible[0], y: visible[1], width: visible[2], height: visible[3])
        return rectNums(clampEditorFrame(r, in: v, margin: CGFloat(margin)))
    }
    var selfTestHistoryCount: Int { historyItems().count }
    func selfTestHistoryIds() -> [String] {
        return historyItems().compactMap { $0["id"] as? String }
    }
    /// 最新一条历史的 id / name / path（不含缩略图 base64，避免报告过大）。
    func selfTestLatestHistoryItem() -> [String: Any]? {
        guard let it = historyItems().first else { return nil }
        return ["id": it["id"] as? String ?? "",
                "name": it["name"] as? String ?? "",
                "path": it["path"] as? String ?? ""]
    }
    func selfTestClosePins() {
        onMain {
            for p in self.pinPanels { p.close() }
            self.pinPanels = []
            self.pinEditPanel = nil
            self.pinEditId = ""
            self.pinEditDone = false
            self.pinsAllHidden = false
            self.ocrTextPanel?.close()
            self.ocrTextPanel = nil
        }
    }
    /// 自检辅助：用同一个 uniqueSaveURL 验证重名自动追加 -2（不覆盖已有文件）。
    func selfTestDedupeProbe(dir: String, name: String) -> [String] {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let first = uniqueSaveURL(in: dir, name: name).lastPathComponent
        try? Data("probe".utf8).write(to: URL(fileURLWithPath: dir + "/" + first))
        let second = uniqueSaveURL(in: dir, name: name).lastPathComponent
        return [first, second]
    }

    /// 仅清理用：跳过未保存确认直接关掉编辑器（正常用户路径不走这里）。
    func selfTestForceCloseEditor() {
        onMain {
            self.editorCloseApproved = true
            self.editorWindow?.close()
        }
    }
    func selfTestCancelOverlay() {
        onMain { self.overlay?.cancel() }
    }
}

func makeCaptureModule() -> FeatureModule {
    return CaptureModule.shared
}




extension CaptureModule: NSSharingServicePickerDelegate {
    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        onMain { self.closeLongShareAnchor() }
    }
}
