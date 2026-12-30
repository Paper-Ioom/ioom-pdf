import CoreGraphics
import Foundation

/// A closed, captioned grid where partial horizontal and vertical rules
/// describe rectangular spans. Row breaks come from strokes, never OCR lines.
enum ScannedSpanningGrid {
    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect], image: CGImage,
                          size: CGSize) -> (frame: CGRect, table: PaperTable)? {
        guard (5...512).contains(segments.count), frame.width >= 60, frame.height >= 40,
              image.bitsPerPixel == 8, image.bitsPerComponent == 8, image.bytesPerRow >= image.width,
              size.width > 0, size.height > 0,
              CGRect(origin: .zero, size: size).insetBy(dx: -3, dy: -3).contains(frame) else { return nil }
        // Reject ordinary grids, prose and isolated underlines before touching
        // the image provider. A thick rule can produce several adjacent runs.
        let strokes = segments.filter { $0.width >= 15 && frame.contains($0.center) }.sorted { $0.midY < $1.midY }
        // A paragraph can touch both sides of the table. Only consider
        // an inset grid when enough independent horizontal edges agree.
        var wide = strokes.filter { $0.width >= frame.width * 0.88 }
        let inset = wide.isEmpty
        if inset {
            wide = strokes.filter { $0.width >= frame.width * 0.65 }
            guard wide.count >= 6, let seed = wide.first,
                  wide.allSatisfy({ abs($0.minX - seed.minX) <= 2 && abs($0.maxX - seed.maxX) <= 2 }),
                  abs(seed.midX - frame.midX) < frame.width * 0.08 else { return nil }
        }
        guard wide.count >= 3, let top = wide.first, let bottom = wide.last, top.width <= frame.width + 3,
              bottom.midY - top.midY >= (inset ? 0.55 : 0.78) * frame.height,
              abs(top.minX - bottom.minX) <= 2, abs(top.maxX - bottom.maxX) <= 2,
              inset || strokes.contains(where: { $0.width < top.width - 6 && $0.midY > top.midY && $0.midY < bottom.midY })
        else { return nil }
        var bands: [[CGRect]] = []
        for rule in strokes where rule.midY >= top.midY && rule.midY <= bottom.midY {
            if let first = bands.last?.first, rule.midY - first.midY <= 3.5 {
                bands[bands.count - 1].append(rule)
            } else { bands.append([rule]) }
        }
        let ys = bands.map { ($0.first!.midY + $0.last!.midY) / 2 }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        guard (5...81).contains(ys.count), zip(ys, ys.dropFirst()).allSatisfy({ $1 - $0 >= 6 }),
              inset || bands.dropFirst(2).contains(where: { $0.allSatisfy { $0.width < top.width - 5 } }),
              (1...12).contains(sx), (1...12).contains(sy), frame.width * sx <= 6000,
              let data = image.dataProvider?.data, CFDataGetLength(data) / image.bytesPerRow >= image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let x0 = max(0, Int((top.minX - 3) * sx)), x1 = min(image.width, Int((top.maxX + 3) * sx))
        guard x0 < x1, ys[0] >= 0, ys.last! <= size.height else { return nil }
        let strips = zip(ys, ys.dropFirst()).map { a, b in Int((a + 1.5) * sy)..<Int((b - 1.5) * sy) }
        guard let rawColumns = dividers(in: x0..<x1, strips: strips, pixels: bytes, pitch: image.bytesPerRow, scale: sx, inset: inset)
        else { return nil }
        // A double stroke is one logical divider only where the two
        // strokes have identical vertical support.
        var columns: [Divider] = []
        for col in rawColumns {
            if let last = columns.last, col.x - last.x <= 3.5, col.edges == last.edges {
                columns[columns.count - 1] = Divider(x: (col.x + last.x) / 2, edges: col.edges, double: true)
            } else { columns.append(col) }
        }
        let xs = columns.map(\.x)
        guard (4...25).contains(xs.count), abs(xs[0] - top.minX) < 2.5, abs(xs.last! - top.maxX) < 2.5,
              zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 >= 8 }),
              columns[0].edges.allSatisfy({ $0 }), columns.last!.edges.allSatisfy({ $0 }) else { return nil }
        let n = xs.count - 1
        var horizontal: [[Bool]] = []
        for band in bands {
            var edges = Array(repeating: false, count: n)
            for rule in band {
                // A gap in mid-cell is a damaged stroke, not a span.
                guard let left = xs.firstIndex(where: { abs(rule.minX - $0) <= 2.5 }),
                      let right = xs.firstIndex(where: { abs(rule.maxX - $0) <= 2.5 }), left < right else { return nil }
                for j in left..<right { edges[j] = true }
            }
            horizontal.append(edges)
        }
        guard horizontal[0].allSatisfy({ $0 }), horizontal.last!.allSatisfy({ $0 }),
              let header = horizontal.indices.dropFirst().first(where: { horizontal[$0].allSatisfy { $0 } }),
              header <= 4, header + 2 < ys.count else { return nil }
        if inset {
            guard header == 1, ys.count >= 6, columns.allSatisfy({ !$0.edges.contains(false) }),
                  horizontal.allSatisfy({ !$0.contains(false) }) else { return nil }
        } else {
            guard horizontal.dropFirst(header + 1).contains(where: { $0.contains(false) }),
                  header == 1 || columns.contains(where: { $0.edges.prefix(header).contains(false) })
            else { return nil }
        }
        // A faint inner stroke may disappear in the small page preview.
        // Verify the actual measurements before joining adjacent records.
        for (i, edges) in horizontal.enumerated() {
            let low = max(0, Int((bands[i].first!.midY - 1.5) * sy))
            let high = min(image.height, Int(ceil((bands[i].last!.midY + 1.5) * sy)))
            for j in 0..<n {
                let left = Int((xs[j] + 1.5) * sx), right = Int((xs[j + 1] - 1.5) * sx)
                let step = max(1, Int(sx))
                let total = (right - left + step - 1) / step
                var best = 0
                for y in low..<high {
                    let line = bytes.advanced(by: y * image.bytesPerRow)
                    var hits = 0
                    for x in stride(from: left, to: right, by: step) where line[x] < 205 { hits += 1 }
                    best = max(best, hits)
                    if best == total { break }
                }
                guard edges[j] ? best * 10 >= 9 * total : best * 2 <= total else { return nil }
            }
        }
        let bounds = CGRect(x: xs[0], y: ys[0], width: xs[n] - xs[0], height: ys.last! - ys[0])
        let local = lines.filter { bounds.contains($0.bounds.center) }
        guard (3...2048).contains(local.count) else { return nil }
        let scan = ScanBand(local)
        guard scan.words.count <= 4096,
              let table = assemble(xs: xs, ys: ys, vertical: columns.map(\.edges), horizontal: horizontal,
                                   header: header, scan: scan, inset: inset, double: columns.map(\.double)) else { return nil }
        return (bounds, table)
    }

    private struct Divider {
        let x: CGFloat
        let edges: [Bool]
        var double = false
    }

    /// Most columns of pixels are blank at one of the three probes. Only
    /// inspect full vertical runs where several records agree on their x.
    private static func dividers(in range: Range<Int>, strips: [Range<Int>], pixels: UnsafePointer<UInt8>,
                                 pitch: Int, scale: CGFloat, inset: Bool) -> [Divider]? {
        var result: [Divider] = []
        var start: Int?
        let samples = strips.map { span in
            [1, 2, 3].map { (span.lowerBound + span.count * $0 / 4) * pitch }
        }
        for x in range.lowerBound...range.upperBound {
            if x < range.upperBound {
                var support = 0
                for row in samples where row.allSatisfy({ pixels[$0 + x] < 205 }) { support += 1 }
                if inset ? support == strips.count : support * 2 >= strips.count {
                    if start == nil { start = x }
                    continue
                }
            }
            guard let a = start else { continue }
            start = nil
            guard CGFloat(x - a) <= 3 * scale, result.count < 25 else { return nil }
            var edges = [Bool]()
            for strip in strips {
                var best = 0
                for col in a..<x {
                    var hits = 0
                    for y in strip where pixels[y * pitch + col] < 205 { hits += 1 }
                    best = max(best, hits)
                }
                guard best * 10 >= 9 * strip.count || best * 2 <= strip.count else { return nil }
                edges.append(best * 10 >= 9 * strip.count)
            }
            result.append(Divider(x: CGFloat(a + x) / (2 * scale), edges: edges))
        }
        return result
    }

    private static func assemble(xs: [CGFloat], ys: [CGFloat], vertical: [[Bool]], horizontal: [[Bool]],
                                 header: Int, scan: ScanBand, inset: Bool, double: [Bool]) -> PaperTable? {
        let m = ys.count - 1, n = xs.count - 1
        var slots = Array(repeating: [TextLine](), count: m * n)
        for word in scan.words {
            guard let i = ys.lastIndex(where: { $0 <= word.bounds.midY }), i < m else { return nil }
            // OCR can report a grid stroke as a pipe. Keep mathematical bars
            // inside cells, including where a merged cell interrupts a rule.
            if word.text == "|" || word.text == "I",
               word.bounds.width <= max(1.5, 0.4 * scan.height),
               xs.indices.contains(where: { j in
                   vertical[j][i] && abs(xs[j] - word.bounds.midX) <= 1.5 &&
                       (word.text == "|" || (double[j] && word.bounds.height >= 0.8 * (ys[i + 1] - ys[i])))
               }) {
                continue
            }
            guard let j = xs.lastIndex(where: { $0 <= word.bounds.midX }), j < n else { return nil }
            slots[i * n + j].append(word)
        }
        var rows: [PaperTable.Row] = []
        var until = Array(repeating: 0, count: n)
        var widths = Array(repeating: 1, count: n)
        var populated = 0, anchors = 0, mergedHeading = false, mergedRecord = false
        let tolerance = min(4, max(2, 0.55 * scan.height))
        for i in 0..<m {
            var cells: [PaperTable.Cell] = []
            var j = 0
            while j < n {
                if until[j] > i {
                    cells.append(.init(runs: [], columnSpan: widths[j], bounds: nil, rowSpan: 0))
                    j += widths[j]
                    continue
                }
                var right = j + 1, bottom = i + 1
                while right < n && !vertical[right][i] { right += 1 }
                while bottom < m && !horizontal[bottom][j] { bottom += 1 }
                // Every perimeter must close, and its interior must contain
                // no dividers. Reject L shapes and inconsistent continuations.
                var words: [TextLine] = []
                for r in i..<bottom {
                    guard vertical[j][r], vertical[right][r] else { return nil }
                    for c in j..<right {
                        guard horizontal[i][c], horizontal[bottom][c],
                              c == j || !vertical[c][r], r == i || !horizontal[r][c] else { return nil }
                        words += slots[r * n + c]
                    }
                }
                let box = CGRect(x: xs[j], y: ys[i], width: xs[right] - xs[j], height: ys[bottom] - ys[i])
                guard words.allSatisfy({ box.insetBy(dx: -1.5, dy: -1.5).contains($0.bounds) }) else { return nil }
                let text = tableBaselines(words, tolerance: tolerance, bounds: \.bounds)
                    .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }.map(\.text).joined(separator: " ")
                let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
                let width = right - j, height = bottom - i
                cells.append(.init(runs: runs, columnSpan: width, bounds: box, rowSpan: height > 1 ? height : nil))
                until[j] = bottom
                widths[j] = width
                anchors += 1
                if !text.isEmpty {
                    populated += 1
                    if i < header && width > 1 { mergedHeading = true }
                    if i >= header && height > 1 { mergedRecord = true }
                }
                j = right
            }
            let rect = CGRect(x: xs[0], y: ys[i], width: xs[n] - xs[0], height: ys[i + 1] - ys[i])
            rows.append(.init(cells: cells, role: i < header ? .header : .data, bounds: rect))
        }
        guard mergedHeading || header == 1, mergedRecord || inset, populated * 2 >= anchors else { return nil }
        return PaperTable(columnCount: n, rows: rows)
    }
}
