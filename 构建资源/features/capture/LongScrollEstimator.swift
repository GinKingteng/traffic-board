// LongScrollEstimator.swift
// 垂直滚动长截图的位移估计器：移植自 ScrollSnap（https://github.com/Brkgng/ScrollSnap）的
// ScrollSnap/Managers/StitchingManager.swift 中 VisionOffsetEstimator + PixelOverlap（MIT License）。
// 仅做长截图匹配用，未改动其算法逻辑。原许可：
//
// MIT License
// 
// Copyright (c) 2025 Berker Gungor
// 
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// 
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
// 
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//
// ---- 以下为移植代码 ----

//
//  StitchingManager.swift
//  ScrollSnap
//

import AppKit
import Vision

enum OffsetEstimateSource: Equatable, Sendable {
    case pixelOverlap
    case fullFrameFallback
}

struct OffsetEstimate: Sendable {
    let translation: CGPoint
    let confidence: Float
    let source: OffsetEstimateSource
}

protocol VerticalOffsetEstimating: Sendable {
    func estimate(from currentImage: CGImage, to previousImage: CGImage) -> OffsetEstimate?
}

struct VisionOffsetEstimator: VerticalOffsetEstimating {
    func estimate(from currentImage: CGImage, to previousImage: CGImage) -> OffsetEstimate? {
        guard let overlap = PixelOverlap(currentImage, previousImage) else { return nil }
        if overlap.current == overlap.previous {
            return OffsetEstimate(translation: .zero, confidence: 1, source: .pixelOverlap)
        }

        // Vision proposes a translation; the actual overlap must agree before it is used.
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: previousImage)
        try? VNImageRequestHandler(cgImage: currentImage, options: [:]).perform([request])
        var proposedOffset: Int?
        if let observation = request.results?.first as? VNImageTranslationAlignmentObservation {
            let translation = observation.alignmentTransform
            if abs(translation.tx) <= 3, abs(translation.ty) <= CGFloat(overlap.maximumOffset) {
                let offset = Int(translation.ty.rounded())
                proposedOffset = offset
                let errors = overlap.columnErrors(at: offset).filter(\.isFinite)
                if abs(offset) <= overlap.maximumOffset,
                   !errors.isEmpty, errors.allSatisfy({ $0 <= 0.05 }) {
                    return OffsetEstimate(translation: CGPoint(x: 0, y: offset),
                                          confidence: observation.confidence, source: .fullFrameFallback)
                }
            }
        }

        // Row summaries shortlist candidates; independent pixel checks decide the offset.
        let coarse = (-overlap.maximumOffset...overlap.maximumOffset)
            .map { (offset: $0, errors: overlap.columnErrors(at: $0, coarse: true)) }
        var offsets: Set<Int> = []
        for column in 0..<3 {
            for candidate in coarse.sorted(by: { $0.errors[column] < $1.errors[column] }).prefix(3) {
                offsets.formUnion(candidate.offset - 2...candidate.offset + 2)
            }
        }
        if let proposedOffset { offsets.formUnion(proposedOffset - 2...proposedOffset + 2) }
        let checked = offsets.filter { abs($0) <= overlap.maximumOffset }
            .map { (offset: $0, errors: overlap.columnErrors(at: $0)) }
        let minima = (0..<3).map { column in checked.map { $0.errors[column] }.min() ?? .infinity }
        // Text antialiasing can change a few grayscale levels during subpixel scrolling.
        let maximumPixelError = 6.0
        let weights = overlap.columnWeights
        let requiredWeight = weights.reduce(0, +) / 2
        let reliable = (0..<3).filter { weights[$0] > 0 && minima[$0] <= maximumPixelError }
        guard reliable.reduce(0, { $0 + weights[$1] }) > requiredWeight else { return nil }
        let agreeing = checked.compactMap { candidate -> (offset: Int, error: Double)? in
            let columns = reliable.filter { column in
                // Subpixel scrolling can rasterize different columns one pixel apart.
                // Keep the error limit and require their best offsets to be adjacent.
                candidate.errors[column] <= maximumPixelError && checked.contains(where: { neighbor in
                    abs(neighbor.offset - candidate.offset) <= 1 && neighbor.errors[column] <= minima[column] + 0.5
                })
            }
            // Header-only columns carry less weight than detail spanning the scrolling body.
            let weight = columns.reduce(0) { $0 + weights[$1] }
            guard weight > requiredWeight else { return nil }
            let error = columns.reduce(0.0) { $0 + candidate.errors[$1] * Double(weights[$1]) } / Double(weight)
            return (offset: candidate.offset, error: error)
        }
        let best = agreeing.min { lhs, rhs in
            lhs.error == rhs.error ? abs(lhs.offset) < abs(rhs.offset) : lhs.error < rhs.error
        }
        guard let best else { return nil }
        return OffsetEstimate(translation: CGPoint(x: 0, y: best.offset), confidence: 1, source: .pixelOverlap)
    }
}

/// A small grayscale sample checks real content while tolerating a pinned header or
/// an animated column. Flat areas alone cannot establish a reliable translation.
private struct PixelOverlap {
    let current: [UInt8]
    let previous: [UInt8]
    private let width: Int
    private let height: Int
    private let currentRows: [RowSignature]
    private let previousRows: [RowSignature]

    private struct RowSignature {
        let mean: Double
        let weightedMean: Double
        let contrast: Int
    }
    var maximumOffset: Int { Int(Double(height) * 0.85) }
    var columnWeights: [Int] {
        (0..<3).map { column in
            let rows = (0..<height).filter { y in
                max(currentRows[y * 3 + column].contrast, previousRows[y * 3 + column].contrast) >= 10
            }
            guard rows.count >= max(4, height / 10), let first = rows.first, let last = rows.last else { return 0 }
            return last - first + 1
        }
    }

    init?(_ currentImage: CGImage, _ previousImage: CGImage) {
        guard currentImage.width == previousImage.width, currentImage.height == previousImage.height,
              currentImage.width >= 3, currentImage.height > 0 else { return nil }
        // 流光适配：1x 抓屏文本对比偏低，取样宽度从 96 提到 192，阈值 20→10
        let width = min(192, currentImage.width)
        let height = currentImage.height
        func pixels(_ image: CGImage) -> [UInt8]? {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                                            count: width * height))
        }
        guard let current = pixels(currentImage), let previous = pixels(previousImage) else { return nil }
        func signatures(_ pixels: [UInt8]) -> [RowSignature] {
            let rows = (0..<height * 3).map { index in
                let y = index / 3
                let column = index % 3
                let range = Self.columnRange(column, width: width)
                let start = range.lowerBound
                let end = range.upperBound
                var sum = 0, weighted = 0, weights = 0, low = 255, high = 0
                for x in start..<end {
                    let value = Int(pixels[y * width + x])
                    let weight = (x - start) % 7 + 1
                    sum += value; weighted += value * weight; weights += weight
                    low = min(low, value); high = max(high, value)
                }
                return RowSignature(mean: Double(sum) / Double(end - start),
                                    weightedMean: Double(weighted) / Double(weights), contrast: high - low)
            }
            // Nearby vertical structure can identify movement beneath a textured header.
            let radius = max(1, height / 20)
            return rows.enumerated().map { index, row in
                let y = index / 3, column = index % 3
                let above = rows[max(0, y - radius) * 3 + column]
                let below = rows[min(height - 1, y + radius) * 3 + column]
                // Use vertical detail within flat regions, preserving text whitespace filtering.
                guard row.contrast < 10, above.contrast < 10, below.contrast < 10 else { return row }
                let verticalContrast = max(row.mean, max(above.mean, below.mean)) - min(row.mean, min(above.mean, below.mean))
                return RowSignature(mean: row.mean, weightedMean: row.weightedMean,
                                    contrast: max(row.contrast, Int(verticalContrast)))
            }
        }
        currentRows = signatures(current)
        previousRows = signatures(previous)
        self.current = current
        self.previous = previous
        self.width = width
        self.height = height
    }

    private static func columnRange(_ column: Int, width: Int) -> Range<Int> {
        // Scrollbars and capture borders can change independently of page content.
        let margin = min(3, width / 12)
        return max(margin, column * width / 3)..<min(width - margin, (column + 1) * width / 3)
    }

    func columnErrors(at offset: Int, coarse: Bool = false) -> [Double] {
        let overlapHeight = height - abs(offset)
        guard overlapHeight > 0 else { return Array(repeating: .infinity, count: 3) }
        let sampleCount = min(coarse ? 32 : 128, overlapHeight)
        var columnErrors: [Double] = []
        for column in 0..<3 {
            let range = Self.columnRange(column, width: width)
            let startX = range.lowerBound
            let endX = range.upperBound
            var rowErrors: [Double] = []
            for sample in 0..<sampleCount {
                let y = (sample * 2 + 1) * overlapHeight / (sampleCount * 2)
                let currentRow = (y + max(0, -offset)) * width
                let previousRow = (y + max(0, offset)) * width
                let a = currentRows[(y + max(0, -offset)) * 3 + column]
                let b = previousRows[(y + max(0, offset)) * 3 + column]
                guard max(a.contrast, b.contrast) >= 10 else { continue }
                if coarse {
                    rowErrors.append((abs(a.mean - b.mean) + abs(a.weightedMean - b.weightedMean)) / 2)
                } else {
                    var difference = 0
                    for x in startX..<endX {
                        difference += abs(Int(current[currentRow + x]) - Int(previous[previousRow + x]))
                    }
                    rowErrors.append(Double(difference) / Double(endX - startX))
                }
            }
            guard rowErrors.count >= 4 else { columnErrors.append(.infinity); continue }
            rowErrors.sort()
            // Ignore the worst third of rows, which can contain a stationary header.
            let count = max(1, rowErrors.count * 2 / 3)
            columnErrors.append(rowErrors.prefix(count).reduce(0, +) / Double(count))
        }
        return columnErrors
    }
}
