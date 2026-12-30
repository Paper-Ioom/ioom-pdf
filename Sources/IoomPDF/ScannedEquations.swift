import CoreGraphics
import Foundation

extension PageLayout {
    /// A single tag has no neighbours to establish its column. Look for a
    /// repeated prose margin and a gap on its left, including on two-column pages.
    static func isIsolatedScanLabel(_ box: CGRect, in lines: [TextLine], size: CGSize) -> Bool {
        guard box.maxX > size.width * 0.36, box.height > 0 else { return false }
        var aligned = 0
        for line in lines {
            let other = line.bounds
            if other.width >= size.width * 0.2, abs(other.maxX - box.maxX) < max(3, box.height * 0.4) {
                aligned += 1
            }
            if other.midX < box.minX, other.maxX > box.minX - box.height * 0.8,
               other.minY < box.midY, other.maxY > box.midY { return false }
        }
        return aligned >= 3
    }

    /// Look for two separate fraction bars on the same row. Each must
    /// have clear space on both sides vertically, then ink above and below.
    func hasAdjacentFractions(in image: CGImage, bounds: CGRect,
                              anchors: (CGRect, CGRect)? = nil) -> Bool {
        guard image.bitsPerPixel == 8, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data), CFDataGetLength(data) >= image.bytesPerRow * image.height,
              size.width > 0, size.height > 0 else { return false }
        defer { withExtendedLifetime(data) {} }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        let x0 = max(0, Int(bounds.minX * sx)), x1 = min(image.width, Int(bounds.maxX * sx))
        let y0 = max(0, Int(bounds.minY * sy)), y1 = min(image.height, Int(bounds.maxY * sy))
        let gap = max(2, Int(0.24 * bodyHeight * sy))
        let half = min((y1 - y0) / 4, Int(bodyHeight * sy * 0.5))
        let mid = (y0 + y1) / 2
        guard x1 > x0, half >= gap, mid - half - gap > y0, mid + half + gap < y1 else { return false }
        for y in (mid - half)...(mid + half) {
            let row = bytes.advanced(by: y * image.bytesPerRow)
            var bars = 0
            var x = x0
            while x < x1 {
                while x < x1 && row[x] >= 155 { x += 1 }
                let start = x
                while x < x1 && row[x] < 155 { x += 1 }
                let width = CGFloat(x - start) / sx
                guard width >= bodyHeight * 1.3, width <= bodyHeight * 4 else { continue }
                if let anchors {
                    let center = CGPoint(x: CGFloat(start + x) / (2 * sx), y: (CGFloat(y) + 0.5) / sy)
                    guard (bars == 0 ? anchors.0 : anchors.1).contains(center) else { continue }
                }
                func hasInk(_ rowIndex: Int) -> Bool {
                    let probe = bytes.advanced(by: rowIndex * image.bytesPerRow)
                    return (start..<x).contains { probe[$0] < 155 }
                }
                guard !hasInk(y - gap), !hasInk(y + gap),
                      (y0..<(y - gap)).contains(where: hasInk), ((y + gap + 1)..<y1).contains(where: hasInk)
                else { continue }
                bars += 1
                if bars == 2 { return true }
            }
        }
        return false
    }

    /// Text OCR often reports a fraction as several isolated words and misses
    /// its bar. Use printed margin tags as anchors, then measure the actual ink.
    func scannedEquations(in image: CGImage, outside visuals: [PaperBlock]) -> [PaperBlock] {
        guard image.bitsPerPixel == 8, size.width > 0, size.height > 0 else { return [] }
        let page = CGRect(origin: .zero, size: size)
        let tags = sourceLines.compactMap { line -> PaperEquationNumber? in
            guard line.bounds.maxX > size.width * 0.36, page.contains(line.bounds),
                  line.text.first == "(", line.text.count <= 10,
                  let value = Self.equationNumber(line.text), line.text == "(\(value))" else { return nil }
            return PaperEquationNumber(value: value, bounds: line.bounds)
        }
        // On pages without equation tags there is no need for a page-sized
        // provider copy. Keep the backing bytes alive throughout the search.
        guard !tags.isEmpty, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data), CFDataGetLength(data) >= image.bytesPerRow * image.height else { return [] }
        defer { withExtendedLifetime(data) {} }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        let prose = sourceLines.filter { line in
            let words = line.text.split(whereSeparator: { !$0.isLetter })
            return words.lazy.filter { $0.count >= 4 }.prefix(2).count == 2
                || (line.text.hasSuffix(".") && line.text.dropLast().allSatisfy(\.isLowercase) && line.text.count >= 5)
        }
        var result: [PaperBlock] = []
        for tag in tags {
            let box = tag.bounds
            let peers = tags.filter { abs($0.bounds.maxX - box.maxX) < max(4, box.height * 0.45) }
            let paired = peers.contains { $0.value != tag.value && abs($0.bounds.midY - box.midY) > box.height }
            guard paired || (peers.count == 1 && Self.isIsolatedScanLabel(box, in: sourceLines, size: size)) else { continue }
            let h = max(6, min(24, box.height))
            let previous = tags.lazy.map(\.bounds.maxX).filter { $0 < box.maxX - size.width * 0.25 }.max()
            let left = max(previous ?? 0, split.flatMap { $0 < box.minX ? $0 : nil } ?? 0)
            let right = box.minX - 1
            guard right - left > h * 5 else { continue }
            let x0 = max(0, Int(ceil(left * sx))), x1 = min(image.width, Int(right * sx))
            guard x0 < x1 else { continue }
            var top = max(0, box.midY - h * 3.15)
            var bottom = min(size.height, box.midY + h * 3.15)
            for other in peers {
                let distance = abs(box.midY - other.bounds.midY)
                guard distance > h, distance < h * 8 else { continue }
                var mid = (box.midY + other.bounds.midY) / 2
                // The midpoint of adjacent labels can run through the
                // limits of a sum. Place the cut inside an actual gap.
                let radius = min(h, distance * 0.25)
                let first = max(0, Int(ceil((mid - radius) * sy)))
                let end = min(image.height, Int((mid + radius) * sy))
                var start = first
                var longest = 0
                var cut = mid
                guard first < end else { continue }
                for y in first...end {
                    if y < end {
                        let row = bytes.advanced(by: y * image.bytesPerRow)
                        if !(x0..<x1).contains(where: { row[$0] < 155 }) { continue }
                    }
                    if y - start > longest {
                        longest = y - start
                        cut = CGFloat(y + start) / (2 * sy)
                    }
                    start = y + 1
                }
                if CGFloat(longest) >= sy * 3 { mid = cut }
                if mid < box.midY { top = max(top, mid) }
                if mid > box.midY { bottom = min(bottom, mid) }
            }
            for line in prose where line.bounds.midX > left && line.bounds.midX < box.maxX {
                // Named functions can look like prose to word OCR.
                if abs(line.bounds.midY - box.midY) < h * 0.65, line.bounds.maxX < box.minX - h,
                   line.text.contains("=") || line.text.contains("_") { continue }
                if line.bounds.midY < box.midY { top = max(top, line.bounds.maxY) }
                else { bottom = min(bottom, line.bounds.minY) }
            }
            guard top <= box.minY + 1, bottom >= box.maxY - 1 else { continue }

            // Walk outwards from the label's center. A short blank run can
            // separate a limit from its operator or a numerator from its bar.
            let y0 = max(0, Int(ceil(top * sy))), y1 = min(image.height, Int(bottom * sy))
            guard y0 < y1 else { continue }
            let center = min(y1 - 1, max(y0, Int(box.midY * sy)))
            var ink = CGRect.null
            for direction in [-1, 1] {
                var blank = 0
                for y in stride(from: center, to: direction < 0 ? y0 - 1 : y1, by: direction) {
                    let row = bytes.advanced(by: y * image.bytesPerRow)
                    var first = x0, last = x1 - 1
                    while first < x1 && row[first] >= 155 { first += 1 }
                    if first == x1 {
                        blank += 1
                        if CGFloat(blank) > h * sy * 0.88 { break }
                        continue
                    }
                    blank = 0
                    while last > first && row[last] >= 155 { last -= 1 }
                    ink = ink.union(CGRect(x: CGFloat(first) / sx, y: CGFloat(y) / sy,
                                           width: CGFloat(last - first + 1) / sx, height: 1 / sy))
                }
            }
            guard ink.isFiniteRegion, ink.width > h * 1.5, ink.height > h * 0.5,
                  ink.maxX < box.minX - h * 0.36, ink.minX > left + h,
                  ink.midX > left + (right - left) * 0.27 else { continue }
            if !paired {
                // Reject ordinary lines ending in a parenthesized reference.
                let margin = columns.first(where: { abs($0.maxX - box.maxX) < h })?.minX ?? left
                guard ink.minX > margin + h * 0.5, ink.maxX < box.minX - h * 0.8,
                      ink.height > h * 1.4 || sourceLines.contains(where: {
                          ink.contains($0.bounds.center) && $0.text.contains("=")
                      }) else { continue }
            }
            let bounds = ink.union(box).insetBy(dx: -2, dy: -1.5).intersection(page)
            guard !visuals.contains(where: { $0.bounds.intersects(bounds) || $0.captionBounds?.intersects(bounds) == true }),
                  !result.contains(where: { $0.bounds.contains(box.center) }) else { continue }
            var block = PaperBlock(.equation, bounds: bounds, equationNumbers: [tag])
            block.equationBodyBounds = ink
            result.append(block)
        }
        return result
    }
}
