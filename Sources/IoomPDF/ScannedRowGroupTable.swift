import CoreGraphics
import Foundation

/// A partial horizontal rule must end on a continuous vertical border.
/// Determine every span from the raster before assigning any OCR words.
enum ScannedRowGroupTable {
    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect],
                          image: CGImage?, size: CGSize) -> (frame: CGRect, table: PaperTable)? {
        guard let image, frame.isFiniteRegion, CGRect(origin: .zero, size: size).contains(frame),
              (6...256).contains(segments.count), frame.width >= 100, frame.height >= 50,
              image.bitsPerPixel == 8, image.bitsPerComponent == 8, image.bytesPerRow >= image.width else { return nil }
        var bands: [[CGRect]] = []
        for s in segments where s.width >= 24 {
            guard frame.insetBy(dx: -1, dy: -1).contains(s) else { return nil }
            if let last = bands.last?.first, abs(last.midY - s.midY) <= 3 {
                bands[bands.count - 1].append(s)
            } else { bands.append([s]) }
        }
        let ys = bands.map { group in group.reduce(CGRect.null) { $0.union($1) }.midY }
        guard (6...64).contains(ys.count), ys[0] - frame.minY <= 5, frame.maxY - ys.last! <= 5,
              zip(ys, ys.dropFirst()).allSatisfy({ (7...40).contains($1 - $0) }),
              bands.contains(where: { $0.contains(where: { $0.width < frame.width * 0.9 }) }) else { return nil }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        guard (2...8).contains(sx), (2...8).contains(sy), frame.width * sx <= 6000,
              frame.width * sx * frame.height * sy <= 12_000_000,
              let data = image.dataProvider?.data, CFDataGetLength(data) / image.bytesPerRow >= image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let y0 = Int((ys[0] + 1) * sy), y1 = Int((ys.last! - 1) * sy)
        guard y0 >= 0, y1 <= image.height, y0 < y1 else { return nil }
        var xs: [CGFloat] = []
        for x in max(0, Int(frame.minX * sx))..<min(image.width, Int(frame.maxX * sx)) {
            guard bytes[y0 * image.bytesPerRow + x] < 210,
                  (y0..<y1).lazy.filter({ bytes[$0 * image.bytesPerRow + x] >= 210 }).prefix(Int(3 * sy) + 1).count <= Int(3 * sy) else { continue }
            let point = CGFloat(x) / sx
            if let last = xs.last, point - last < 2 { continue }
            xs.append(point)
        }
        guard (4...16).contains(xs.count), xs[0] - frame.minX <= 5, frame.maxX - xs.last! <= 5,
              zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 >= 18 }) else { return nil }
        let count = xs.count - 1
        var cuts = [[Bool]]()
        for group in bands {
            var present = [Bool](repeating: false, count: count)
            for segment in group {
                guard let start = xs.firstIndex(where: { abs(segment.minX - $0) <= 3 }),
                      let end = xs.firstIndex(where: { abs(segment.maxX - $0) <= 3 }), start < end else { return nil }
                for i in start..<end { present[i] = true }
            }
            guard present.suffix(2).allSatisfy({ $0 }) else { return nil }
            // An omitted segment in the low-resolution map is insufficient:
            // reject a possible rule in the full-resolution image too.
            let y = Int(ys[cuts.count] * sy)
            for i in 0..<count where !present[i] {
                let range = Int((xs[i] + 2) * sx)..<Int((xs[i + 1] - 2) * sx)
                let margin = Int(1.5 * sy)
                for row in max(0, y - margin)..<min(image.height, y + margin + 1) {
                    let line = bytes.advanced(by: row * image.bytesPerRow)
                    guard range.lazy.filter({ line[$0] < 210 }).count * 2 < range.count else { return nil }
                }
            }
            cuts.append(present)
        }
        guard [0, 1, cuts.count - 1].allSatisfy({ !cuts[$0].contains(false) }),
              cuts.filter({ $0.contains(false) }).count >= 2 else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard (6...1024).contains(local.count) else { return nil }
        let words = ScanBand(local).words.filter { w in
            !(w.text == "|" && w.bounds.width < 1.5 && xs.contains { abs($0 - w.bounds.midX) < 1 })
        }
        guard words.count <= 2048 else { return nil }
        // Index each word once, including words on continuation rows.
        // Slices are disjoint because a cell ends on the next measured cut.
        var slots = Array(repeating: [TextLine](), count: count * (ys.count - 1))
        for word in words {
            guard let r = ys.lastIndex(where: { $0 <= word.bounds.midY }), r < ys.count - 1,
                  let c = xs.lastIndex(where: { $0 <= word.bounds.midX }), c < count else { return nil }
            slots[r * count + c].append(word)
        }
        var rows: [PaperTable.Row] = []
        for i in 0..<(ys.count - 1) {
            var cells: [PaperTable.Cell] = []
            for j in 0..<count {
                if !cuts[i][j] {
                    cells.append(.init(runs: [], columnSpan: 1, bounds: nil, rowSpan: 0))
                    continue
                }
                guard let end = ((i + 1)..<ys.count).first(where: { cuts[$0][j] }) else { return nil }
                let box = CGRect(x: xs[j], y: ys[i], width: xs[j + 1] - xs[j], height: ys[end] - ys[i])
                let part = (i..<end).flatMap { slots[$0 * count + j] }
                guard (end > i + 1 || !part.isEmpty),
                      part.allSatisfy({ box.insetBy(dx: -2, dy: -2).contains($0.bounds) }) else { return nil }
                let text = tableBaselines(part, tolerance: 3, bounds: \.bounds)
                    .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }.map(\.text).joined(separator: " ")
                let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
                cells.append(.init(runs: runs, columnSpan: 1, bounds: box, rowSpan: end > i + 1 ? end - i : nil))
            }
            let row = CGRect(x: xs[0], y: ys[i], width: xs[count] - xs[0], height: ys[i + 1] - ys[i])
            rows.append(.init(cells: cells, role: i == 0 ? .header : .data, bounds: row))
        }
        return (frame, PaperTable(columnCount: count, rows: rows))
    }
}
