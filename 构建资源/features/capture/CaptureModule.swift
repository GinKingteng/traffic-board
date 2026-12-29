import Foundation
import AppKit
import WebKit
import Vision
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

struct CaptureCompare {
    let kind: String      // identical | overlap | none
    let overlap: Int
    let score: Double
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

    /// 按 Cocoa 全局坐标（左下原点，points）截取选区；逐屏截取后按各自 Retina 比例拼到同一张图。
    /// 返回 nil 表示未取得画面（无权限 / 屏幕不可用）。
    static func captureRegion(cocoaRect: NSRect, refs: [CaptureScreenRef]) -> CGImage? {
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
            guard let full = CGDisplayCreateImage(ref.id) else { return nil }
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

    private static func overlapScore(_ a: CaptureRGBA, _ b: CaptureRGBA, vertical: Bool, k: Int) -> Double {
        let W = a.width, H = a.height
        if k <= 0 { return 999 }
        let samples = 20, cols = 24
        var sum = 0.0, n = 0
        for i in 0..<samples {
            let t = Double(i) / Double(max(1, samples - 1))
            if vertical {
                let j = Int(Double(k - 1) * t)
                let yPrev = H - k + j
                let yNext = j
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
                let xPrev = W - k + j
                let xNext = j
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

    /// 比较前后两帧：
    /// - identical：画面基本没变（没有滚动）
    /// - overlap：找到重叠长度（像素）
    /// - none：找不到可信重叠
    static func compareFrames(prev: CGImage, next: CGImage, vertical: Bool) -> CaptureCompare {
        guard prev.width == next.width, prev.height == next.height,
              let a = rgba(prev), let b = rgba(next) else {
            return CaptureCompare(kind: "none", overlap: 0, score: 999)
        }
        let W = a.width, H = a.height
        if wholeMeanDiff(a, b) < 1.2 {
            return CaptureCompare(kind: "identical", overlap: 0, score: 0)
        }
        let length = vertical ? H : W
        let minK = 12
        let minAdvance = max(12, Int(Double(length) * 0.04))
        let maxK = length - minAdvance
        guard maxK > minK else { return CaptureCompare(kind: "none", overlap: 0, score: 999) }
        let coarseStep = max(1, length / 240)
        var bestK = -1
        var bestScore = Double.greatestFiniteMagnitude
        var k = maxK
        while k >= minK {
            let s = overlapScore(a, b, vertical: vertical, k: k)
            if s < bestScore {
                bestScore = s
                bestK = k
            }
            k -= coarseStep
        }
        if bestK < 0 { return CaptureCompare(kind: "none", overlap: 0, score: 999) }
        // 在粗搜索最优点附近 ±step 精搜
        let lo = max(minK, bestK - coarseStep)
        let hi = min(maxK, bestK + coarseStep)
        if hi >= lo {
            for k2 in lo...hi {
                let s = overlapScore(a, b, vertical: vertical, k: k2)
                if s < bestScore - 0.0001 {
                    bestScore = s
                    bestK = k2
                }
            }
        }
        let threshold = 12.0
        if bestScore <= threshold {
            return CaptureCompare(kind: "overlap", overlap: bestK, score: bestScore)
        }
        return CaptureCompare(kind: "none", overlap: 0, score: bestScore)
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
        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.34).cgColor)
        ctx.fill(b)

        let sel = controller?.selection ?? .zero
        if sel.width > 0.5, sel.height > 0.5 {
            let inter = sel.intersection(screenFrame)
            if inter.width > 0, inter.height > 0 {
                let local = NSRect(x: inter.minX - screenFrame.minX,
                                   y: inter.minY - screenFrame.minY,
                                   width: inter.width, height: inter.height)
                ctx.setBlendMode(.clear)
                ctx.fill(local)
                ctx.setBlendMode(.normal)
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
        ctx.restoreGState()

        // 顶部提示条
        let hint = controller?.hint ?? ""
        if !hint.isEmpty {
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
        if sel.width > 0.5, sel.height > 0.5 {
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
    private var onDone: ((NSRect?) -> Void)?

    func show(hint: String, longMode: Bool, onDone: @escaping (NSRect?) -> Void) {
        self.hint = hint
        self.longMode = longMode
        self.onDone = onDone
        self.active = true
        self.selection = .zero
        self.dragging = false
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
            v.autoresizingMask = [.width, .height]
            v.wantsLayer = true
            w.contentView = v
            w.orderFrontRegardless()
            windows.append(w)
            views.append(v)
        }
        let mouse = NSEvent.mouseLocation
        if let idx = screens.firstIndex(where: { $0.frame.contains(mouse) }) {
            windows[idx].makeKeyAndOrderFront(nil)
        } else if let first = windows.first {
            first.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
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
        for w in windows { w.orderOut(nil) }
        let cb = onDone
        onDone = nil
        DispatchQueue.main.async { cb?(rect) }
    }

    private func refresh() {
        for v in views { v.needsDisplay = true }
    }
}

// MARK: - 贴图小窗

final class CapturePinPanel: NSPanel {
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { close() }
}

final class CapturePinView: NSView {
    let image: CGImage
    var shotId: String = ""
    var shotName: String = ""
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onEdit: (() -> Void)?
    var onHide: (() -> Void)?
    var onDelete: (() -> Void)?

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { return nil }

    override var acceptsFirstResponder: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds
        let path = CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: r)
        ctx.restoreGState()
        ctx.setStrokeColor(NSColor(calibratedWhite: 1, alpha: 0.35).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.strokePath()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.performDrag(with: event)
    }

    // 贴图上不放任何按钮/把手，避免多个贴图时互相干扰；操作都在右键菜单里。
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            menu.addItem(it)
        }
        add(captureL("复制图片", "Copy Image"), #selector(copyAction))
        add(captureL("保存为 PNG…", "Save as PNG…"), #selector(saveAction))
        add(captureL("编辑标注…", "Edit…"), #selector(editAction))
        menu.addItem(.separator())
        add(captureL("不在桌面显示", "Hide from Desktop"), #selector(hideAction))
        add(captureL("删除", "Delete"), #selector(deleteAction))
        return menu
    }

    @objc private func copyAction() { onCopy?() }
    @objc private func saveAction() { onSave?() }
    @objc private func editAction() { onEdit?() }
    @objc private func hideAction() { onHide?() }
    @objc private func deleteAction() { onDelete?() }
}

// MARK: - 长截图控制条

final class CaptureLongBarPanel: NSPanel {
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return false }
    override func keyDown(with event: NSEvent) {
        // Esc 永远是取消、不保存（与全局/本地监听器和「取消」按钮一致）；
        // 以前这里绑的是 onFinish（保存），一旦监听器没装上就会与提示相反。
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// 就地编辑器的底图：先铺「选区外压暗 + 选区里的截图」。
/// 编辑器页面加载完成前屏幕已经是选区画面，加载完由页面覆盖在上层——不再先空窗再弹出来。
final class CaptureInPlaceBackdropView: NSView {
    var image: NSImage?
    var stage: NSRect = .zero
    override var isOpaque: Bool { return false }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.34).cgColor)
        ctx.fill(bounds)
        ctx.setBlendMode(.clear)
        ctx.fill(stage)
        ctx.setBlendMode(.normal)
        if let img = image {
            img.draw(in: stage, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        ctx.restoreGState()
    }
}

/// 长截图期间只画一个蓝框标出要滚动的区域；不接收鼠标，滚动事件直接落到页面上。
final class CaptureLongFrameView: NSView {
    override var isOpaque: Bool { return false }
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 1.6, dy: 1.6)
        let path = CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.31, green: 0.43, blue: 0.97, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.4)
        ctx.addPath(path)
        ctx.strokePath()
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
    var status: String = "selecting"       // selecting | countdown | capturing | finishing | done | failed | cancelled
    var message: String = ""
    var frames: Int = 0
    var manual: Bool = false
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
    var lastFrame: CGImage? = nil
    var totalLength: Int = 0
    var stepPixels: Int = 200
    var startedAt: Date = Date()
    var checks: Int = 0
    var rechecks: Int = 0
    var triedHorizontal: Bool = false
    var stalled: Bool = false      // 自动滚动暂停（画面没变化/没重叠/到上限）：等用户滚动或点完成，绝不自动结束
    var autoOpenEditor: Bool = true
    var generation: Int = 0
    var originalMouse: NSPoint = .zero

    var vertical: Bool { return direction == "vertical" }
    var isActive: Bool { return ["selecting", "countdown", "capturing", "finishing"].contains(status) }
}

// MARK: - 主模块

final class CaptureModule: NSObject, FeatureModule, NSWindowDelegate {

    static let shared = CaptureModule()

    var id: String { return "capture" }

    // 截图历史不设条数上限：绝不自动删除旧截图（用户明确要求不擅自设限制）。
    private let maxFrames = 40
    private let maxLength = 12000

    private var overlay: CaptureOverlayController?
    private var screenCaptureBusy = false   // 整屏截图进行中（防连点清空隐藏列表）
    private var hiddenByCapture: [NSWindow] = []
    private var pinPanels: [CapturePinPanel] = []
    private var editorWindow: NSWindow?
    private var editorInPlace = false
    private var editorWebView: WKWebView?
    private var editorBridge: CaptureBridgeHandler?
    // 关闭确认相关：页面自己走完确认后调 closeEditor 时置为 true 直接放行；
    // 红叉 / ⌘W / 退出 / 换图在未确认前不能绕过。
    private var editorCloseApproved = false
    private var editorClosePending = false

    private var longSession: CaptureLongSession?
    private var longBarPanel: CaptureLongBarPanel?
    private var longFramePanel: NSPanel?
    private var longBarLabel: NSTextField?
    private var longKeyMonitor: Any?
    private var longLocalMonitor: Any?
    private var longQueue = DispatchQueue(label: "com.liuliangkanban.capture.long", qos: .userInitiated)
    private var didPromptAX = false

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
                self.openEditorAction(r) { _ in }
                return
            }
            if (r["cancelled"] as? Bool) == true { return }
            DispatchQueue.main.async { self.hotkeyFailure(r) }
        }
    }

    private func hotkeyFailure(_ r: [String: Any]) {
        // 应用内自检运行时不要弹模态框（会卡住自检）；把原因记下来写进报告。
        if SelfTest.isActive {
            SelfTest.lastHotkeyFailure = (r["msg"] as? String) ?? (r["code"] as? String) ?? "unknown"
            return
        }
        // 上一次截图还没走完时的重复触发：安静忽略，不要弹「截图没有开始」打断用户。
        if (r["code"] as? String) == "busy" { return }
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
            self.overlay?.cancel()
            self.overlay = nil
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
            let mode = (params["mode"] as? String ?? "region").lowercased()
            if mode == "screen" {
                self.captureScreenMode(params, reply: reply)
            } else if mode == "long" {
                self.longStart(params, reply: reply)
            } else {
                self.startRegionCapture(reply: reply)
            }
        case "openEditor":
            self.openEditorAction(params, reply: reply)
        case "styleGet":
            let d = UserDefaults.standard
            let c = d.string(forKey: "liuguang.capture.editorColor") ?? "#ff3b30"
            let w = d.integer(forKey: "liuguang.capture.editorWidth")
            reply(["ok": true, "color": c, "width": w > 0 ? w : 4])
        case "styleSet":
            let d = UserDefaults.standard
            if let c = params["color"] as? String, c.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil {
                d.set(c, forKey: "liuguang.capture.editorColor")
            }
            if let n = params["width"] as? NSNumber {
                d.set(max(1, min(16, n.intValue)), forKey: "liuguang.capture.editorWidth")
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
        case "pin":
            self.pinAction(params, reply: reply)
        case "ocr":
            self.ocrAction(params, reply: reply)
        case "ocrPick":
            self.ocrPickAction(reply: reply)
        case "ocrClipboard":
            self.ocrClipboardAction(reply: reply)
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
                guard let item = self.findHistoryItem(params["id"] as? String) else {
                    reply(["ok": false, "msg": captureL("记录不存在", "Record not found")]); return
                }
                let p = item["path"] as? String ?? ""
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
            "dataDir": dataDir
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
        for w in NSApp.windows {
            guard w.isVisible, !isOwnWindow(w) else { continue }
            hiddenByCapture.append(w)
            w.orderOut(nil)
        }
    }

    private func restoreAppWindows() {
        let list = hiddenByCapture
        hiddenByCapture = []
        for w in list {
            // 不按 isVisible 过滤：orderOut 之后 AppKit 的可见标志可能有一瞬还没落定，
            // 之前「不可见才 orderFront」会漏掉主窗口，而列表随即被清空——之后关闭编辑器
            // 就没有窗口能回来（用户看到编辑器关掉后整个应用消失、只剩桌面）。
            w.orderFront(nil)
        }
        if !list.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// 截图编辑器关闭后，如果屏幕上没有任何普通窗口，把看板主窗重新调出来。
    /// 整屏截图在创建编辑器之前已经恢复过一次窗口（恢复列表已清空），不能只靠列表兜底。
    private func showMainWindowIfNeeded() {
        let hasVisibleMain = NSApp.windows.contains {
            $0.isVisible && !($0 is NSPanel) && $0.frame.height > 200
        }
        if hasVisibleMain { return }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let sel = Selector(("showWindow"))
        if let d = NSApp.delegate as? NSObject, d.responds(to: sel) {
            _ = d.perform(sel)
            return
        }
        if let w = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && $0.canBecomeKey }) {
            w.makeKeyAndOrderFront(nil)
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
    private func persistShot(_ image: CGImage, id existingId: String?, source: String,
                             exportPath: String? = nil) -> (id: String, path: String, name: String, png: Data, width: Int, height: Int)? {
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
            self.hideAppWindows()
            let ctrl = CaptureOverlayController()
            self.overlay = ctrl
            let hint = captureL("拖动选择截图区域 · 松开即截取 · Esc 或右键取消", "Drag to select · release to capture · Esc or right-click to cancel")
            ctrl.show(hint: hint, longMode: false) { [weak self, weak ctrl] rect in
                guard let self = self else { return }
                // 身份安全：只清理自己这一轮选区，别把后面新开的选区状态弄丢。
                let mine = ctrl.map { self.overlay === $0 } ?? false
                if mine { self.overlay = nil }
                if !mine {
                    reply(["ok": false, "cancelled": true, "msg": captureL("已取消截图", "Capture cancelled")])
                    return
                }
                guard let rect = rect else {
                    self.restoreAppWindows()
                    reply(["ok": false, "cancelled": true, "msg": captureL("已取消截图", "Capture cancelled")])
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    let refs = CaptureUtil.screenRefs()
                    self.longQueue.async {
                        let img = CaptureUtil.captureRegion(cocoaRect: rect, refs: refs)
                        DispatchQueue.main.async {
                            // 就地编辑器是透明的、要看到后面的原页面：本应用窗口先保持隐藏，
                            // 等编辑器关闭（或长截图 / 录屏结束）再恢复，不能在这里抬到前台。
                            guard let img = img else {
                                self.restoreAppWindows()
                                let perm = !self.screenRecordingAllowed()
                                reply(["ok": false, "code": perm ? "permission" : "captureFailed",
                                       "msg": perm ? self.permissionMessage()
                                                   : captureL("截图失败：未获取到屏幕画面，请重试", "Capture failed: no screen image was returned. Please try again.")])
                                return
                            }
                            guard let stored = self.persistShot(img, id: nil, source: "region") else {
                                self.restoreAppWindows()
                                reply(["ok": false, "msg": captureL("截图已生成，但写入截图目录失败，请检查磁盘空间与目录权限", "Captured, but failed to write into the capture folder. Check disk space and permissions.")])
                                return
                            }
                            var payload = self.shotPayload(stored)
                            payload["inPlace"] = true
                            payload["rect"] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
                            reply(payload)
                        }
                    }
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
            self.hideAppWindows()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                self.longQueue.async {
                    var images: [CGImage] = []
                    for t in targets {
                        if let img = CaptureUtil.captureDisplay(t) { images.append(img) }
                    }
                    DispatchQueue.main.async {
                        self.restoreAppWindows()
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

    // MARK: 打开编辑器

    private func findEditorHTML() -> String? {
        let candidates = [
            featureResourceDir("capture") + "/editor.html",
            kResDir + "/features/capture/editor.html",
            kSupport + "/构建资源/features/capture/editor.html"
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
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
            var inPlaceGeometry: [String: Any]? = nil
            if wantsInPlace, let nums = params["rect"] as? [NSNumber], nums.count == 4 {
                let r = NSRect(x: CGFloat(truncating: nums[0]), y: CGFloat(truncating: nums[1]),
                               width: CGFloat(truncating: nums[2]), height: CGFloat(truncating: nums[3]))
                if r.width > 20, r.height > 20,
                   let screen = NSScreen.screens.first(where: { $0.frame.intersects(r) }),
                   cg.width > 0, screen.frame.width > 320 {
                    let sf = screen.frame
                    let barH: CGFloat = 84      // 就地浮条两排：上排标注工具/撤销/颜色/线宽，下排动作按钮（与 editor.css 对应）
                    let gap: CGFloat = 6
                    // 工具条固定成「刚好放下一排控件」的宽度（不随选区拉长，避免一侧大片空白）；
                    // 窄屏（≤1500）由 CSS 把动作按钮收成图标，对应宽度约 1090；但永远不超过屏幕。
                    let barW = min(860, sf.width - 4)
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
                    inPlaceGeometry = [
                        "inPlace": true,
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
            }
            var initObj: [String: Any] = [
                "dataURL": dataURL,
                "path": path,
                "id": id ?? "",
                "name": name ?? self.defaultExportName(),
                "lang": captureIsZH() ? "zh" : "en",
                "width": cg.width,
                "height": cg.height
            ]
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
                w.minSize = NSSize(width: 940, height: 600)
                w.center()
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
            NSApp.activate(ignoringOtherApps: true)
            if inPlaceGeometry == nil {
                // 普通编辑器（整屏/历史打开）：淡入，避免窗口「啪」地弹出
                win.alphaValue = 0
                win.makeKeyAndOrderFront(nil)
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.16
                    win.animator().alphaValue = 1
                }, completionHandler: nil)
            } else {
                win.makeKeyAndOrderFront(nil)
                win.makeFirstResponder(wv)
            }
            wv.loadFileURL(URL(fileURLWithPath: html), allowingReadAccessTo: dir)
            reply(["ok": true, "reused": false, "width": width, "height": height])
    }

    private func openEditorInternal(dataURL: String, path: String, id: String, name: String) {
        openEditorAction(["dataURL": dataURL, "path": path, "id": id, "name": name]) { _ in }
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
        }
        reply(out)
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

    private func pinAction(_ params: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        onMain {
            guard let image = self.decodeImageParams(params) else {
                reply(["ok": false, "msg": captureL("缺少可贴图的图片数据", "No image data to pin")])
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
            view.onCopy = { [weak self] in self?.copyPinImage(image) }
            view.onSave = { [weak self] in self?.savePinImage(image, suggested: shotName) }
            view.onEdit = { [weak self] in
                guard let self = self, !shotId.isEmpty else { return }
                let item = self.findHistoryItem(shotId) ?? [:]
                let path = item["path"] as? String ?? ""
                let name = item["name"] as? String ?? shotName
                self.openEditorAction(["path": path, "id": shotId, "name": name]) { _ in }
            }
            view.onHide = { [weak self, weak panel] in self?.hidePin(panel) }
            view.onDelete = { [weak self, weak panel] in self?.deletePin(panel, id: shotId) }
            panel.contentView = view
            self.pinPanels.append(panel)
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
            if let cur = self.longSession, cur.status == "countdown" || cur.status == "capturing" || cur.status == "finishing" {
                reply(["ok": false, "msg": captureL("已有长截图任务在进行中，请先完成或取消", "A long capture is already in progress")])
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
            let rawMode = (params["mode"] as? String ?? "auto").lowercased()
            let mode = ["auto", "vertical", "horizontal"].contains(rawMode) ? rawMode : "auto"
            let autoOpen = (params["openEditor"] as? Bool) ?? true
            self.cancelLongSession()
            self.teardownLongUI()

            let s = CaptureLongSession()
            s.mode = mode
            s.direction = (mode == "horizontal") ? "horizontal" : "vertical"
            s.status = "selecting"
            s.autoOpenEditor = autoOpen
            s.originalMouse = NSEvent.mouseLocation
            s.generation += 1
            self.longSession = s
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
                    return
                }
                guard let rect = rect else {
                    s.status = "cancelled"
                    s.reason = "cancelled"
                    s.message = captureL("已取消长截图", "Long capture cancelled")
                    self.restoreAppWindows()
                    return
                }
                self.beginLongCapture(s, rect: rect)
            }
            reply(["ok": true, "state": "selecting", "mode": mode])
        }
    }

    /// 选区确定后开始长截图：有辅助功能权限时按模式自动滚动（先倒计时 1 秒），
    /// 没权限时明确降级为手动滚动；两条路都用同一套拼接与取消逻辑。
    private func beginLongCapture(_ s: CaptureLongSession, rect: NSRect) {
        s.cocoaRect = rect
        s.startedAt = Date()
        s.stepPixels = Int(max(36, min(600, (s.vertical ? rect.height : rect.width) * 0.6)))
        // 以往的代码把 manual 固定为 true，导致「自动 / 竖向 / 横向」三个选项都只能手动滚动，
        // 自动滚动分支虽然写好了却永远走不到。现在有权限就真正走自动；没权限明确降级。
        let wantsAuto = accessibilityAllowed()
        if wantsAuto {
            s.manual = false
            s.status = "countdown"
            s.message = captureL("1 秒后开始自动滚动，期间请勿操作鼠标/键盘", "Auto-scrolling starts in 1 second; please do not touch mouse/keyboard")
            self.startLongBar(s)
            self.startLongKeyMonitors(s)
            self.longCountdown(s, remaining: 1)
            return
        }
        s.manual = true
        s.status = "capturing"
        s.message = captureL("未授权辅助功能，已改为手动滚动：请自行滚动，完成后点「完成」保存（本 App 前台按回车）；Esc 取消、不保存", "Accessibility not granted; using manual scroll: scroll yourself, then click Done to save (or press Return while this app is frontmost); Esc cancels without saving")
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
            if let cur = self.longSession, cur.isActive {
                reply(["ok": false, "msg": captureL("已有长截图任务在进行中，请先完成或取消", "A long capture is already in progress")])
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
            s.mode = "vertical"
            s.direction = "vertical"
            s.autoOpenEditor = true
            s.originalMouse = NSEvent.mouseLocation
            s.generation += 1
            self.longSession = s
            self.beginLongCapture(s, rect: r)
            reply(["ok": true, "state": "countdown"])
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
                reply(["ok": false, "code": "busy", "msg": reason])
                return
            }
            // 先请求录屏；只有确实开始（进入倒计时/准备）后才收起编辑器。
            // 以前先 closeEditorWindow()，录屏器忙或没权限时编辑器已关、标注也丢了。
            FeatureRouter.shared.handleAction("recorder.startAt", params: ["rect": nums]) { [weak self] res in
                DispatchQueue.main.async {
                    if (res["ok"] as? Bool) == true { self?.closeEditorWindow() }
                    reply(res)
                }
            }
        }
    }

    private func longCountdown(_ s: CaptureLongSession, remaining: Int) {
        guard longSession === s, !s.aborted else { return }
        if s.status != "countdown" { return }
        if s.stopRequested || remaining <= 0 {
            if s.stopRequested {
                s.status = "capturing"
                finishLong(s, reason: "user")
                return
            }
            s.status = "capturing"
            updateLongBar(s)
            startLongLoop(s)
            return
        }
        let msg = s.manual
            ? captureL("请准备手动滚动（\(remaining) 秒后开始采集）", "Get ready to scroll manually (capturing starts in \(remaining)s)")
            : captureL("\(remaining) 秒后开始自动滚动，期间请勿操作鼠标/键盘", "Auto-scrolling starts in \(remaining) seconds; please do not touch mouse/keyboard")
        s.message = msg
        updateLongBar(s)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.longCountdown(s, remaining: remaining - 1)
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
            s.strips = [image]
            s.lastFrame = image
            s.frames = 1
            s.totalLength = s.vertical ? image.height : image.width
            s.width = image.width
            s.height = image.height
            s.checks = 0
            s.rechecks = 0
            s.message = s.manual
                ? captureL("滚动页面自动拼接；完成后点「完成」保存（本 App 前台按回车），Esc 取消、不保存", "Scroll the page to stitch; click Done to save (or press Return while this app is frontmost). Esc cancels without saving.")
                : captureL("已拼接 1 帧，开始滚动…", "1 frame captured, scrolling…")
            self.updateLongBar(s)
            self.scheduleLongStep(s, delay: 0.25)
        }
    }

    private func scheduleLongStep(_ s: CaptureLongSession, delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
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
        // 长截图必须由用户点「完成」或按回车结束。以前画面未变化 / 没重叠 / 到上限 / 等待超时都会
        // 自动 finish（用户不知道算取消还是完成）；现在这些情况只停止自动滚动并提示，等用户决定。
        let reachedLimit = s.frames >= maxFrames || s.totalLength >= maxLength
        let maxSeconds: TimeInterval = s.manual ? 180 : 120
        let stalledByTime = Date().timeIntervalSince(s.startedAt) > maxSeconds
        if reachedLimit || (stalledByTime && !s.manual && !s.stalled) {
            if !s.stalled {
                s.stalled = true
                s.message = reachedLimit
                    ? captureL("已到长度上限，点「完成」保存（Esc 取消）", "Length limit reached; click Done to save (Esc to cancel)")
                    : captureL("一段时间没有新的内容，已暂停自动滚动；继续滚动，或点「完成」保存", "No new content for a while; auto-scroll paused. Keep scrolling, or click Done to save")
                updateLongBar(s)
            }
        }
        let doScroll = !s.manual && !s.stalled
        if doScroll {
            // 光标移到选区中心，确保滚轮事件落到目标窗口
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            let centerCG = CGPoint(x: s.cocoaRect.midX, y: primaryH - s.cocoaRect.midY)
            CGWarpMouseCursorPosition(centerCG)
            sendScroll(direction: s.direction, pixels: s.stepPixels)
        }
        let wait: TimeInterval = doScroll ? 0.62 : (s.stalled ? 0.9 : 0.72)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self = self, self.longSession === s, s.status == "capturing", !s.aborted else { return }
            if s.stopRequested {
                self.finishLong(s, reason: "user")
                return
            }
            self.captureLongFrame(s) { image in
                guard self.longSession === s, s.status == "capturing", !s.aborted else { return }
                guard let image = image else {
                    self.failLong(s, message: !self.screenRecordingAllowed() ? self.permissionMessage()
                                     : captureL("长截图失败：未获取到屏幕画面", "Long capture failed: no screen image was returned"))
                    return
                }
                guard let prev = s.lastFrame, prev.width == image.width, prev.height == image.height else {
                    s.lastFrame = image
                    self.scheduleLongStep(s, delay: 0.15)
                    return
                }
                let vertical = s.vertical
                self.longQueue.async {
                    let cmp = CaptureUtil.compareFrames(prev: prev, next: image, vertical: vertical)
                    DispatchQueue.main.async {
                        self.handleLongCompare(s, image: image, cmp: cmp)
                    }
                }
            }
        }
    }

    private func handleLongCompare(_ s: CaptureLongSession, image: CGImage, cmp: CaptureCompare) {
        guard longSession === s, s.status == "capturing", !s.aborted else { return }
        if cmp.kind == "overlap" {
            s.rechecks = 0
            s.stalled = false              // 有新内容：恢复自动滚动
            let vertical = s.vertical
            var strip: CGImage? = nil
            if vertical {
                let k = cmp.overlap
                if k < image.height {
                    strip = image.cropping(to: CGRect(x: 0, y: k, width: image.width, height: image.height - k))
                }
            } else {
                let k = cmp.overlap
                if k < image.width {
                    strip = image.cropping(to: CGRect(x: k, y: 0, width: image.width - k, height: image.height))
                }
            }
            guard let st = strip else {
                // 无有效新增内容，继续下一轮
                scheduleLongStep(s, delay: 0.15)
                return
            }
            s.strips.append(st)
            s.lastFrame = image
            s.frames += 1
            s.totalLength += vertical ? st.height : st.width
            s.message = s.manual
                ? captureL("已拼接 \(s.frames) 帧 · 继续滚动；点「完成」保存（本 App 前台按回车），Esc 取消、不保存", "\(s.frames) frames stitched · keep scrolling; click Done to save (or press Return while this app is frontmost). Esc cancels without saving.")
                : captureL("已拼接 \(s.frames) 帧", "\(s.frames) frames stitched")
            updateLongBar(s)
            if s.frames >= maxFrames || s.totalLength >= maxLength || s.frames * image.width * image.height > 90_000_000 {
                s.stalled = true
                s.message = captureL("已到长度上限，点「完成」保存（Esc 取消）", "Length limit reached; click Done to save (Esc to cancel)")
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.9)
                return
            }
            scheduleLongStep(s, delay: 0.14)
            return
        }
        if cmp.kind == "identical" {
            s.checks += 1
            if s.manual {
                // 手动模式：用户可能还没滚动，继续等待
                s.message = captureL("等待滚动… 已拼接 \(s.frames) 帧（点「完成」保存；Esc 取消、不保存）", "Waiting for scroll… \(s.frames) frames stitched (click Done to save; Esc cancels without saving)")
                updateLongBar(s)
                scheduleLongStep(s, delay: 0.35)
                return
            }
            // 自动模式：滚动没有带来新内容（已到头或页面不可滚）→ 停止自动滚动、等用户；
            // 不再自动结束（是否完成由用户点「完成」/回车决定）。
            s.stalled = true
            s.rechecks += 1
            s.message = captureL("未检测到新的滚动内容；继续滚动，或点「完成」/回车保存（Esc 取消）", "No new scrolling content; keep scrolling, or click Done / press Return to save (Esc to cancel)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.9)
            return
        }
        // cmp.kind == "none"
        if s.manual {
            s.message = captureL("这一帧没有重叠，已跳过；请慢点滚动（已拼接 \(s.frames) 帧）", "No overlap in this frame, skipped; scroll more slowly (\(s.frames) frames)")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.3)
            return
        }
        if s.mode == "auto" && s.direction == "vertical" && s.frames == 1 && !s.triedHorizontal {
            s.triedHorizontal = true
            s.direction = "horizontal"
            s.message = captureL("未检测到竖向滚动，尝试横向滚动…", "No vertical scroll detected; trying horizontal scroll…")
            updateLongBar(s)
            scheduleLongStep(s, delay: 0.2)
            return
        }
        // 自动模式：这一帧没有重叠（滚太快或内容已到头）→ 暂停自动滚动等用户，不自动结束
        s.stalled = true
        s.message = captureL("这一帧与上一帧没有重叠，已暂停自动滚动；请手动滚动，或点「完成」保存（Esc 取消）", "No overlap with the previous frame; auto-scroll paused. Scroll manually, or click Done to save (Esc to cancel)")
        updateLongBar(s)
        scheduleLongStep(s, delay: 0.9)
    }

    private func captureLongFrame(_ s: CaptureLongSession, completion: @escaping (CGImage?) -> Void) {
        let hidden = hideBarIfNeeded(s)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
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

    private func sendScroll(direction: String, pixels: Int) {
        let delta = Int32(-max(1, min(pixels, 2000)))
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                               wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        if direction == "horizontal" { ev.flags = .maskShift }
        ev.post(tap: .cghidEventTap)
    }

    private func finishLong(_ s: CaptureLongSession, reason: String) {
        guard longSession === s else { return }
        if s.status == "finishing" || s.status == "done" || s.status == "failed" || s.status == "cancelled" { return }
        if s.aborted {
            s.status = "cancelled"
            s.reason = "cancelled"
            s.message = captureL("已取消长截图（未保存）", "Long capture cancelled (nothing saved)")
            teardownLongUI()
            restoreCursor(s)
            restoreAppWindows()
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
        if strips.isEmpty {
            completeLongFailure(s, message: s.frames == 0
                ? captureL("还没开始采集，请稍候", "Capture has not started yet; please wait")
                : captureL("长截图没有采到任何画面", "No frame was captured"))
            return
        }
        longQueue.async {
            let img = CaptureUtil.composeStitch(strips: strips, vertical: vertical)
            DispatchQueue.main.async {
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
        guard let stored = persistShot(image, id: nil, source: "long") else {
            completeLongFailure(s, message: captureL("长截图已拼接（\(s.frames) 帧），但写入截图目录失败，请检查磁盘空间与权限", "Stitched \(s.frames) frames, but failed to write into the capture folder"))
            return
        }
        s.id = stored.id
        s.path = stored.path
        s.name = stored.name
        s.dataURL = CaptureUtil.dataURL(fromPNG: stored.png)
        s.status = "done"
        s.partial = (reason == "noOverlap" || reason == "limit" || reason == "timeout")
        let n = s.frames
        switch reason {
        case "user":
            s.message = captureL("长截图完成：共 \(n) 帧", "Long capture finished: \(n) frames")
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
        restoreCursor(s)
        restoreAppWindows()
        if s.autoOpenEditor && !s.aborted {
            openEditorInternal(dataURL: s.dataURL, path: s.path, id: s.id, name: s.name)
        }
    }

    private func completeLongFailure(_ s: CaptureLongSession, message: String) {
        guard longSession === s else { return }
        s.status = "failed"
        s.message = message
        teardownLongUI()
        restoreCursor(s)
        restoreAppWindows()
    }

    private func failLong(_ s: CaptureLongSession, message: String) {
        guard longSession === s else { return }
        s.status = "failed"
        s.reason = "failure"
        s.message = message
        teardownLongUI()
        restoreCursor(s)
        restoreAppWindows()
    }

    private func restoreCursor(_ s: CaptureLongSession) {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: s.originalMouse.x, y: primaryH - s.originalMouse.y))
    }

    private func longStatusPayload() -> [String: Any] {
        guard let s = longSession else { return ["ok": true, "state": "idle"] }
        var d: [String: Any] = [
            "ok": true,
            "state": s.status,
            "status": s.status,
            "frames": s.frames,
            "message": s.message,
            "manual": s.manual,
            "mode": s.mode,
            "direction": s.direction,
            "reason": s.reason,
            "partial": s.partial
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
        if s.status == "countdown" {
            finishLong(s, reason: "user")
        }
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
        s.aborted = true
        s.stopRequested = true
    }

    // MARK: 长截图控制条与键盘监听

    private func startLongBar(_ s: CaptureLongSession) {
        let h: CGFloat = 44
        let w: CGFloat = 560
        let vis = (NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: s.cocoaRect.midX, y: s.cocoaRect.midY)) }) ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let sel = s.cocoaRect
        var x = sel.midX - w / 2
        x = max(vis.minX + 12, min(x, vis.maxX - w - 12))
        var y = sel.minY - h - 8                 // 贴着选区下方
        if y < vis.minY + 8 { y = sel.maxY + 8 } // 下方放不下就贴上方
        if y + h > vis.maxY - 8 { y = vis.minY + 26 }
        if NSRect(x: x, y: y, width: w, height: h).intersects(sel) { y = vis.maxY - h - 26 }

        // 选区边框：只画在外面 3pt，不进入截图内容；忽略鼠标，不挡滚动。
        if let fp0 = longFramePanel { fp0.orderOut(nil); fp0.close(); longFramePanel = nil }
        let fr = sel.insetBy(dx: -3, dy: -3)
        let fp = NSPanel(contentRect: fr, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        fp.isFloatingPanel = true
        fp.level = .statusBar
        fp.isOpaque = false
        fp.backgroundColor = .clear
        fp.hasShadow = false
        fp.ignoresMouseEvents = true
        fp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        fp.hidesOnDeactivate = false
        fp.isReleasedWhenClosed = false
        let fv = CaptureLongFrameView(frame: NSRect(origin: .zero, size: fr.size))
        fv.autoresizingMask = [.width, .height]
        fp.contentView = fv
        fp.orderFrontRegardless()
        longFramePanel = fp

        let panel = CaptureLongBarPanel(contentRect: NSRect(x: x, y: y, width: w, height: h),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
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
        content.layer?.backgroundColor = NSColor(calibratedWhite: 0.985, alpha: 0.97).cgColor
        content.layer?.cornerRadius = h / 2
        let label = NSTextField(labelWithString: s.message)
        label.frame = NSRect(x: 18, y: 0, width: w - 18 - 84 - 72 - 18, height: h)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 1)
        label.lineBreakMode = .byTruncatingTail
        label.isBordered = false
        label.backgroundColor = .clear
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        content.addSubview(label)
        // 长截图进行中必须能取消：以前控制条只有「完成」，Esc 也被绑成完成，
        // 带「取消」的工具页又被 hideAppWindows() 隐藏，用户没有出口。
        let cancelBtn = NSButton(title: captureL("取消", "Cancel"), target: self, action: #selector(longCancelPressed))
        cancelBtn.frame = NSRect(x: w - 84 - 8 - 72 - 6, y: (h - 28) / 2, width: 72, height: 28)
        cancelBtn.bezelStyle = .rounded
        cancelBtn.isBordered = true
        // 控制条固定浅色外观 + 显式按钮底色/文字色，避免深色外观下按钮和深底融成一片看不清
        cancelBtn.appearance = NSAppearance(named: .aqua)
        cancelBtn.bezelColor = NSColor(calibratedRed: 0.92, green: 0.94, blue: 0.97, alpha: 1)
        cancelBtn.attributedTitle = NSAttributedString(string: captureL("取消", "Cancel"), attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor(calibratedRed: 0.15, green: 0.18, blue: 0.26, alpha: 1)
        ])
        cancelBtn.keyEquivalent = "\u{1b}"
        cancelBtn.toolTip = captureL("取消长截图，不保存（Esc）", "Cancel long capture, nothing saved (Esc)")
        content.addSubview(cancelBtn)
        let btn = NSButton(title: captureL("完成", "Done"), target: self, action: #selector(longDonePressed))
        btn.frame = NSRect(x: w - 84 - 8, y: (h - 28) / 2, width: 84, height: 28)
        btn.bezelStyle = .rounded
        btn.isBordered = true
        btn.appearance = NSAppearance(named: .aqua)
        btn.bezelColor = NSColor(calibratedRed: 0.184, green: 0.42, blue: 1.0, alpha: 1)
        btn.attributedTitle = NSAttributedString(string: captureL("完成", "Done"), attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        btn.toolTip = captureL("完成并拼接（回车）", "Finish and stitch (Return)")
        content.addSubview(btn)
        panel.contentView = content
        panel.onFinish = { [weak self] in
            self?.onMain { _ = self?.longStopAction() }
        }
        panel.onCancel = { [weak self] in
            self?.onMain { _ = self?.longCancelAction() }
        }
        longBarPanel = panel
        longBarLabel = label
        panel.orderFrontRegardless()
        // 不激活本应用、不抢键盘焦点：用户继续在原来的页面里滚动。
    }

    @objc private func longDonePressed() {
        onMain { _ = self.longStopAction() }
    }

    @objc private func longCancelPressed() {
        onMain { _ = self.longCancelAction() }
    }

    private func updateLongBar(_ s: CaptureLongSession) {
        guard longSession === s else { return }
        longBarLabel?.stringValue = s.message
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
    }

    private func teardownLongUI() {
        stopLongKeyMonitors()
        longBarPanel?.orderOut(nil)
        longBarPanel = nil
        longBarLabel = nil
        longFramePanel?.orderOut(nil)
        longFramePanel = nil
    }

    // MARK: NSWindowDelegate

    /// 标题栏红叉 / ⌘W（窗口菜单的 performClose）走这里。
    /// 关闭 = 取消/丢弃：直接关闭、不弹确认、不保存、不写文件（未保存标注丢弃）。
    /// （「替换确认」只在再次截图 / 历史打开时由 openEditorAction 弹出。）
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === editorWindow {
            editorWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "captureBridge")
            editorWindow = nil
            editorWebView = nil
            editorBridge = nil
            editorInPlace = false
            editorCloseApproved = false
            editorClosePending = false
            HotkeyCenter.shared.setWebTextInputFocused(false, source: "capture")
            // 用户关闭编辑器（关闭/完成/Esc/点空白/钉在桌面）后才把本应用窗口放回来。
            self.restoreAppWindows()
            DispatchQueue.main.async { [weak self] in self?.showMainWindowIfNeeded() }
        }
        pinPanels.removeAll { $0 === win }
        if win === longBarPanel {
            longBarPanel = nil
            longBarLabel = nil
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
    var selfTestPinCount: Int { pinPanels.count }
    var selfTestLongPayload: [String: Any] { longStatusPayload() }
    var selfTestLongActive: Bool { longSession?.isActive == true }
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
