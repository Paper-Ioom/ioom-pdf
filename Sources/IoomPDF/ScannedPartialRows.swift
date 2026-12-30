import CoreGraphics
import Foundation

/// Captioned grids whose horizontal rules stop at a shared row-label
/// column. Only full-width dividers start groups, regardless of OCR gaps.
enum ScannedPartialRows {
    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect]) -> (frame: CGRect, table: PaperTable)? {
        guard frame.isFiniteRegion, (6...256).contains(segments.count), frame.width >= 90, frame.height >= 45 else { return nil }
        let strokes = segments.filter { $0.width >= max(50, frame.width * 0.32) && frame.contains($0.center) }
            .sorted { $0.midY < $1.midY }
        guard let top = strokes.first, let bottom = strokes.last,
              top.minY - frame.minY <= 6, frame.maxY - bottom.maxY <= 6,
              abs(top.minX - bottom.minX) <= 3,
              strokes.allSatisfy({ abs($0.maxX - top.maxX) <= 3 }) else { return nil }
        var rules: [CGRect] = []
        for stroke in strokes {
            if let last = rules.last, stroke.midY - last.midY <= 3 {
                guard abs(last.minX - stroke.minX) <= 3 else { return nil }
                rules[rules.count - 1] = last.union(stroke)
            } else { rules.append(stroke) }
        }
        guard (6...48).contains(rules.count), let split = rules.map(\.minX).max(),
              (15...top.width * 0.35).contains(split - top.minX),
              rules.allSatisfy({ abs($0.minX - top.minX) <= 3 || abs($0.minX - split) <= 3 }) else { return nil }
        let full = rules.indices.filter { abs(rules[$0].minX - top.minX) <= 3 }
        guard full.count >= 4, full[1] == 1, full.last == rules.count - 1 else { return nil }
        let group = full[2] - 1
        guard (2...8).contains(group),
              zip(full.dropFirst(), full.dropFirst(2)).allSatisfy({ $1 - $0 == group }) else { return nil }
        let ys = rules.map(\.midY)
        let pitch = (bottom.midY - ys[1]) / CGFloat(ys.count - 2)
        guard (8...30).contains(pitch), zip(ys.dropFirst(), ys.dropFirst(2)).allSatisfy({
            abs($1 - $0 - pitch) <= pitch * 0.22
        }) else { return nil }
        let box = rules[0].union(rules.last!)
        let local = lines.filter { box.contains($0.bounds.center) }
        guard (8...1024).contains(local.count), local.allSatisfy({
            box.insetBy(dx: -2, dy: -2).contains($0.bounds)
        }) else { return nil }
        let scan = ScanBand(local)
        let body = scan.words.filter { $0.bounds.midY >= ys[1] && $0.bounds.midX >= split }
        guard (12...1024).contains(body.count), body.filter({ $0.text.contains(where: \.isNumber) }).count >= body.count / 2
        else { return nil }
        // A gutter must remain clear on every body row.
        var spans: [CGRect] = []
        for word in body {
            if let last = spans.last, word.bounds.minX - last.maxX < scan.height * 0.95 {
                spans[spans.count - 1] = last.union(word.bounds)
            } else { spans.append(word.bounds) }
        }
        guard (3...16).contains(spans.count), spans[0].minX >= split else { return nil }
        let gaps = zip(spans, spans.dropFirst()).map { ($0.maxX + $1.minX) / 2 }
        let xs = [box.minX, split] + gaps + [box.maxX]
        let columns = xs.count - 1
        let heading = scan.words.filter { $0.bounds.midY < ys[1] && $0.bounds.midX < xs[2] }
        let extent = heading.reduce(CGRect.null) { $0.union($1.bounds) }
        let merge = !heading.isEmpty && heading.allSatisfy({ $0.bounds.minX < split && $0.bounds.maxX > split })
            && abs(extent.midX - (xs[0] + xs[2]) / 2) <= scan.height
        // Index each word once, folding continuations into their anchor.
        // Require every center to fall inside its measured interval.
        guard scan.words.count <= 2048 else { return nil }
        var slots = Array(repeating: [TextLine](), count: columns * (ys.count - 1))
        for word in scan.words {
            guard var r = ys.lastIndex(where: { $0 <= word.bounds.midY }), r + 1 < ys.count,
                  var c = xs.lastIndex(where: { $0 <= word.bounds.midX }), c < columns else { return nil }
            if r == 0 && c == 1 && merge { c = 0 }
            if r > 0 && c == 0 { r -= (r - 1) % group }
            slots[r * columns + c].append(word)
        }
        var rows: [PaperTable.Row] = []
        var assigned = 0, labels = 0
        for i in 0..<(ys.count - 1) {
            var cells: [PaperTable.Cell] = []
            for j in 0..<columns {
                if i == 0 && merge && j == 1 { continue }
                if i > 0 && j == 0 && (i - 1) % group != 0 {
                    cells.append(.init(runs: [], columnSpan: 1, bounds: nil, rowSpan: 0))
                    continue
                }
                let height = i > 0 && j == 0 ? group : 1
                let width = i == 0 && merge && j == 0 ? 2 : 1
                let cell = CGRect(x: xs[j], y: ys[i], width: xs[j + width] - xs[j], height: ys[i + height] - ys[i])
                let part = slots[i * columns + j]
                guard !part.isEmpty || height > 1 || (i == 0 && j < 2),
                      part.allSatisfy({ cell.insetBy(dx: -2, dy: -2).contains($0.bounds) }) else { return nil }
                assigned += part.count
                if height > 1 && !part.isEmpty { labels += 1 }
                let value = tableBaselines(part, tolerance: 3, bounds: \.bounds)
                    .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }.map(\.text).joined(separator: " ")
                let runs: [PaperTable.TextRun] = value.isEmpty ? [] : [.init(text: value, isBold: false, isUnderlined: false)]
                cells.append(.init(runs: runs, columnSpan: width, bounds: cell, rowSpan: height > 1 ? height : nil))
            }
            let row = CGRect(x: box.minX, y: ys[i], width: box.width, height: ys[i + 1] - ys[i])
            rows.append(.init(cells: cells, role: i == 0 ? .header : .data, bounds: row))
        }
        guard assigned == scan.words.count, labels >= 2 else { return nil }
        return (box.insetBy(dx: -2, dy: -2).intersection(frame), PaperTable(columnCount: columns, rows: rows))
    }
}
