import Foundation
import CoreGraphics
import UIKit
import Vision

/// On-device comic & manga panel detector combining fast Recursive Gutter XY-Cut
/// with an Apple Vision (`VNDetectContoursRequest`) fallback and LTR/RTL reading-order sorting.
enum PanelDetector {
    /// Returns normalized panel rectangles (0...1, top-left origin) in reading order.
    /// Returns an empty array for full-page splashes or covers (so the reader displays full page).
    static func detectPanels(in image: UIImage, direction: ReadingDirection) async -> [CGRect] {
        await Task.detached(priority: .userInitiated) {
            guard let cgImage = image.cgImage else { return [] }

            let (xyPanels, isDarkGutter) = detectViaRecursiveXYCut(cgImage: cgImage)
            let rawPanels: [CGRect]
            if xyPanels.count >= 2 {
                rawPanels = xyPanels
            } else {
                let visionPanels = detectViaVisionContours(cgImage: cgImage, isDarkGutter: isDarkGutter)
                rawPanels = visionPanels.count >= 2 ? visionPanels : []
            }

            guard rawPanels.count >= 2 else { return [] }
            let padded = rawPanels.map { padNormalizedRect($0, padding: 0.02) }
            return sortReadingOrder(padded, direction: direction)
        }.value
    }

    // MARK: - Method 1: Fast Recursive Gutter XY-Cut

    private static func detectViaRecursiveXYCut(cgImage: CGImage) -> ([CGRect], Bool) {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0 && srcH > 0 else { return ([], false) }
        // Skip extremely tall webtoon strips or ultra-wide banners
        let aspect = Double(srcH) / Double(srcW)
        guard aspect >= 0.3 && aspect <= 3.0 else { return ([], false) }

        let targetW = 360
        let targetH = max(1, Int(round(Double(srcH) * Double(targetW) / Double(srcW))))

        var pixels = [UInt8](repeating: 255, count: targetW * targetH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return ([], false)
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        // Sample page border luminance to determine whether gutters are white or black
        var borderSum: Int = 0
        var borderCount: Int = 0
        for x in 0..<targetW {
            borderSum += Int(pixels[x])
            borderSum += Int(pixels[(targetH - 1) * targetW + x])
            borderCount += 2
        }
        for y in 0..<targetH {
            borderSum += Int(pixels[y * targetW])
            borderSum += Int(pixels[y * targetW + (targetW - 1)])
            borderCount += 2
        }
        let avgBorder = borderCount > 0 ? (borderSum / borderCount) : 255
        let isDarkGutter = avgBorder < 55

        func isGutterPixel(_ value: UInt8) -> Bool {
            isDarkGutter ? (value <= 38) : (value >= 224)
        }

        struct IntRect {
            var x: Int
            var y: Int
            var w: Int
            var h: Int
            var maxX: Int { x + w }
            var maxY: Int { y + h }
        }

        func trimMargins(_ rect: IntRect) -> IntRect? {
            var minX = rect.x
            var maxX = rect.maxX - 1
            var minY = rect.y
            var maxY = rect.maxY - 1

            while minY <= maxY {
                var gutterCount = 0
                for x in minX...maxX where isGutterPixel(pixels[minY * targetW + x]) {
                    gutterCount += 1
                }
                if Double(gutterCount) / Double(max(1, maxX - minX + 1)) >= 0.96 {
                    minY += 1
                } else {
                    break
                }
            }
            while maxY >= minY {
                var gutterCount = 0
                for x in minX...maxX where isGutterPixel(pixels[maxY * targetW + x]) {
                    gutterCount += 1
                }
                if Double(gutterCount) / Double(max(1, maxX - minX + 1)) >= 0.96 {
                    maxY -= 1
                } else {
                    break
                }
            }
            while minX <= maxX {
                var gutterCount = 0
                for y in minY...maxY where isGutterPixel(pixels[y * targetW + minX]) {
                    gutterCount += 1
                }
                if Double(gutterCount) / Double(max(1, maxY - minY + 1)) >= 0.96 {
                    minX += 1
                } else {
                    break
                }
            }
            while maxX >= minX {
                var gutterCount = 0
                for y in minY...maxY where isGutterPixel(pixels[y * targetW + maxX]) {
                    gutterCount += 1
                }
                if Double(gutterCount) / Double(max(1, maxY - minY + 1)) >= 0.96 {
                    maxX -= 1
                } else {
                    break
                }
            }

            let w = maxX - minX + 1
            let h = maxY - minY + 1
            guard w >= Int(Double(targetW) * 0.12), h >= Int(Double(targetH) * 0.08) else { return nil }
            return IntRect(x: minX, y: minY, w: w, h: h)
        }

        func findHorizontalSplits(in rect: IntRect) -> [IntRect] {
            var gutterRows = [Bool](repeating: false, count: rect.h)
            for dy in 0..<rect.h {
                let y = rect.y + dy
                var gutterPixels = 0
                for x in rect.x..<rect.maxX where isGutterPixel(pixels[y * targetW + x]) {
                    gutterPixels += 1
                }
                if Double(gutterPixels) / Double(max(1, rect.w)) >= 0.95 {
                    gutterRows[dy] = true
                }
            }

            var segments: [IntRect] = []
            var start: Int?
            for dy in 0..<rect.h {
                if !gutterRows[dy] {
                    if start == nil { start = dy }
                } else if let s = start {
                    if dy - s >= Int(Double(targetH) * 0.06) {
                        segments.append(IntRect(x: rect.x, y: rect.y + s, w: rect.w, h: dy - s))
                    }
                    start = nil
                }
            }
            if let s = start, rect.h - s >= Int(Double(targetH) * 0.06) {
                segments.append(IntRect(x: rect.x, y: rect.y + s, w: rect.w, h: rect.h - s))
            }
            return segments
        }

        func findVerticalSplits(in rect: IntRect) -> [IntRect] {
            var gutterCols = [Bool](repeating: false, count: rect.w)
            for dx in 0..<rect.w {
                let x = rect.x + dx
                var gutterPixels = 0
                for y in rect.y..<rect.maxY where isGutterPixel(pixels[y * targetW + x]) {
                    gutterPixels += 1
                }
                if Double(gutterPixels) / Double(max(1, rect.h)) >= 0.95 {
                    gutterCols[dx] = true
                }
            }

            var segments: [IntRect] = []
            var start: Int?
            for dx in 0..<rect.w {
                if !gutterCols[dx] {
                    if start == nil { start = dx }
                } else if let s = start {
                    if dx - s >= Int(Double(targetW) * 0.10) {
                        segments.append(IntRect(x: rect.x + s, y: rect.y, w: dx - s, h: rect.h))
                    }
                    start = nil
                }
            }
            if let s = start, rect.w - s >= Int(Double(targetW) * 0.10) {
                segments.append(IntRect(x: rect.x + s, y: rect.y, w: rect.w - s, h: rect.h))
            }
            return segments
        }

        var results: [IntRect] = []

        func splitRecursive(_ rect: IntRect, depth: Int) {
            guard let trimmed = trimMargins(rect) else { return }
            if depth >= 6 {
                results.append(trimmed)
                return
            }

            let hSplits = findHorizontalSplits(in: trimmed)
            if hSplits.count > 1 {
                for sub in hSplits {
                    splitRecursive(sub, depth: depth + 1)
                }
                return
            }

            let vSplits = findVerticalSplits(in: trimmed)
            if vSplits.count > 1 {
                for sub in vSplits {
                    splitRecursive(sub, depth: depth + 1)
                }
                return
            }

            results.append(trimmed)
        }

        splitRecursive(IntRect(x: 0, y: 0, w: targetW, h: targetH), depth: 0)

        let totalArea = Double(targetW * targetH)
        let rects: [CGRect] = results.compactMap { r in
            let areaRatio = Double(r.w * r.h) / totalArea
            guard areaRatio >= 0.025 else { return nil }
            return CGRect(
                x: CGFloat(r.x) / CGFloat(targetW),
                y: CGFloat(r.y) / CGFloat(targetH),
                width: CGFloat(r.w) / CGFloat(targetW),
                height: CGFloat(r.h) / CGFloat(targetH)
            )
        }
        return (rects, isDarkGutter)
    }

    // MARK: - Method 2: Apple Vision Contour Fallback (for slanted/irregular borders)

    private static func detectViaVisionContours(cgImage: CGImage, isDarkGutter: Bool) -> [CGRect] {
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1.6
        request.detectsDarkOnLight = !isDarkGutter
        request.maximumImageDimension = 512

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observation = request.results?.first else { return [] }
        var boxes: [CGRect] = []

        for contour in observation.topLevelContours {
            let bbox = contour.normalizedPath.boundingBox
            let area = bbox.width * bbox.height
            guard area >= 0.04, area <= 0.85, bbox.width >= 0.14, bbox.height >= 0.10 else { continue }
            // Convert Vision's bottom-left origin to top-left origin
            let topLeftRect = CGRect(
                x: bbox.minX,
                y: 1.0 - bbox.maxY,
                width: bbox.width,
                height: bbox.height
            )
            boxes.append(topLeftRect)
        }

        // Remove boxes heavily contained inside larger boxes (guard against CGRect.null whose width/height is .infinity!)
        return boxes.filter { candidate in
            !boxes.contains { other in
                guard other != candidate, other.area > candidate.area else { return false }
                let overlap = other.intersection(candidate)
                return !overlap.isNull && !overlap.isEmpty && (overlap.area / max(candidate.area, 0.0001) > 0.75)
            }
        }
    }

    // MARK: - Reading-Order Sorting (LTR & RTL Manga)

    private static func sortReadingOrder(_ panels: [CGRect], direction: ReadingDirection) -> [CGRect] {
        let sortedByY = panels.sorted { $0.minY < $1.minY }
        var rows: [[CGRect]] = []

        for panel in sortedByY {
            if var lastRow = rows.last {
                let rowMinY = lastRow.map(\.minY).min() ?? 0
                let rowMaxY = lastRow.map(\.maxY).max() ?? 0
                let verticalOverlap = min(panel.maxY, rowMaxY) - max(panel.minY, rowMinY)
                let minHeight = min(panel.height, rowMaxY - rowMinY)
                if minHeight > 0 && (verticalOverlap / minHeight) > 0.35 {
                    lastRow.append(panel)
                    rows[rows.count - 1] = lastRow
                    continue
                }
            }
            rows.append([panel])
        }

        return rows.flatMap { row in
            row.sorted { lhs, rhs in
                if direction == .rightToLeft {
                    return lhs.maxX > rhs.maxX
                } else {
                    return lhs.minX < rhs.minX
                }
            }
        }
    }

    private static func padNormalizedRect(_ rect: CGRect, padding: CGFloat) -> CGRect {
        let minX = max(0, rect.minX - padding)
        let minY = max(0, rect.minY - padding)
        let maxX = min(1, rect.maxX + padding)
        let maxY = min(1, rect.maxY + padding)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
