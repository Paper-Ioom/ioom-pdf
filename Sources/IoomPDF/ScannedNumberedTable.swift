import CoreGraphics
import Foundation

extension ScannedTextGrid {
    /// Sparse OCR often skips short serials. Five aligned consecutive numbers
    /// nominate a grid. Confirm the other fields using the page, not the count.
    static func numbered(in image: CGImage, size: CGSize, lines: [TextLine], excluding: [ScannedTable],
                         fallback: URL?, session: TesseractSession?) -> ScannedTable? {
        guard (5...2048).contains(lines.count), image.bitsPerPixel == 8, image.bitsPerComponent == 8,
              image.width > 0, image.height > 0, image.bytesPerRow >= image.width else { return nil }
        let digits = lines.filter {
            (1...4).contains($0.text.utf8.count) && $0.bounds.midX < size.width / 2 &&
                $0.text.utf8.allSatisfy { (48...57).contains($0) }
        }.sorted { $0.bounds.midY < $1.bounds.midY }
        guard (5...128).contains(digits.count) else { return nil }
        var remaining = 2_500_000
        for i in 0...(digits.count - 5) {
            let seed = digits[i], edge = seed.bounds.maxX, start = seed.bounds.midY
            let step = (digits[i + 4].bounds.midY - start) / 4
            guard let number = Int(seed.text), (9...30).contains(step),
                  (0..<5).allSatisfy({ j in
                      let word = digits[i + j]
                      return Int(word.text) == number + j && abs(word.bounds.maxX - edge) < 2 &&
                          abs(word.bounds.midY - start - CGFloat(j) * step) < 1.5
                  }), CGRect(origin: .zero, size: size).contains(seed.bounds), !excluding.contains(where: { $0.bounds.intersects(seed.bounds) }) else { continue }
            let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
            guard (1...6).contains(sx), (1...6).contains(sy), let data = image.dataProvider?.data,
                  CFDataGetLength(data) / image.bytesPerRow >= image.height,
                  let bytes = CFDataGetBytePtr(data) else { return nil }
            defer { withExtendedLifetime(data) {} }
            var exhausted = false
            func fields(_ j: Int) -> [CGRect]? {
                let y = start + CGFloat(j) * step
                let a = Int((y - step * 0.43) * sy), b = Int((y + step * 0.43) * sy)
                guard a >= 0, b <= image.height, b > a else { return nil }
                guard b - a <= remaining / image.width else { exhausted = true; return nil }
                remaining -= (b - a) * image.width
                var ink = [Bool](repeating: false, count: image.width)
                for v in a..<b {
                    let row = bytes + v * image.bytesPerRow
                    for u in ink.indices where row[u] < 170 { ink[u] = true }
                }
                var spans: [CGRect] = []
                for x in ink.indices where ink[x] {
                    let pixel = CGRect(x: CGFloat(x) / sx, y: y - step / 2, width: 1 / sx, height: step)
                    if let last = spans.last, pixel.minX - last.maxX < step * 0.9 {
                        spans[spans.count - 1] = last.union(pixel)
                    } else {
                        guard spans.count < 3 else { return nil }
                        spans.append(pixel)
                    }
                }
                guard spans.count == 3, abs(spans[0].maxX - edge) < 2, spans[0].width < step * 2 else { return nil }
                return spans
            }
            guard let base = fields(0) else { return nil }
            var records = [base]
            var lo = 0
            func aligned(_ j: Int) -> [CGRect]? {
                guard let next = fields(j), abs(next[1].minX - base[1].minX) < 3,
                      abs(next[2].minX - base[2].minX) < step else { return nil }
                return next
            }
            while records.count <= 80, let row = aligned(lo - 1) { lo -= 1; records.insert(row, at: 0) }
            while records.count <= 80, let row = aligned(lo + records.count) { records.append(row) }
            guard !exhausted, (8...80).contains(records.count), lo + records.count >= 5, lo < 0, number + lo + 1 >= 0,
                  let first = records.first, first[0].width >= seed.bounds.width * 1.3,
                  records.dropFirst().allSatisfy({ $0[0].width < step * 1.3 }) else { return nil }
            guard let left = records.map({ $0[0].minX }).min(), let right = records.map({ $0[2].maxX }).max(),
                  let end = records.map({ $0[1].maxX }).max(), let third = records.map({ $0[2].minX }).min(),
                  third - end > 0.8 * step, right - left > step * 8 else { return nil }
            let xs = [left - 1, (edge + base[1].minX) / 2, (end + third) / 2, right + 1]
            let ys = (0...records.count).map { start + (CGFloat(lo + $0) - 0.5) * step }
            let grid = TableGrid(columns: xs, rows: ys, verticalRules: nil)
            let frame = grid.bounds
            guard CGRect(origin: .zero, size: size).contains(frame),
                  !excluding.contains(where: { $0.bounds.intersects(frame) }) else { return nil }
            let visible = lines.filter { frame.contains($0.bounds.center) }
            guard visible.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 1024 else { return nil }
            let words = ScanBand(visible).words
            var serials: [TextLine] = []
            if let fallback, digits.lazy.filter({ frame.contains($0.bounds.center) && $0.bounds.maxX < xs[1] }).count < records.count - 1 {
                let box = CGRect(x: xs[0] - 2, y: ys[1], width: xs[1] - xs[0] + 2, height: frame.maxY - ys[1])
                let crop = box.applying(CGAffineTransform(scaleX: sx, y: sy)).integral
                    .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                guard crop.isFiniteRegion, crop.width * crop.height <= 300_000 else { return nil }
                serials = (try? ScanTextFallback.read(image, size: size, executable: fallback,
                                                     tablePixels: crop, session: session)) ?? []
            }
            var rows: [PaperTable.Row] = []
            for j in records.indices {
                let cells = (0..<3).map { k -> PaperTable.Cell in
                    let rect = CGRect(x: xs[k], y: ys[j], width: xs[k + 1] - xs[k], height: step)
                    var text = words.filter { rect.contains($0.bounds.center) }.map(\.text).joined(separator: " ")
                    if k == 0 && j > 0 && text.isEmpty {
                        text = serials.first { rect.contains($0.bounds.center) && Int($0.text) == number + lo + j }?.text ?? ""
                    }
                    let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
                    return .init(runs: runs, columnSpan: 1, bounds: rect)
                }
                rows.append(.init(cells: cells, role: j == 0 ? .header : .data,
                                  bounds: CGRect(x: xs[0], y: ys[j], width: frame.width, height: step)))
            }
            // Reject partial runs, prose with line numbers, and incidental
            // alignments. Never synthesize a missing digit from its neighbors.
            let body = rows.dropFirst()
            guard Int(rows[0].cells[0].text) == nil,
                  body.enumerated().filter({ offset, row in
                      Int(row.cells[0].text) == number + lo + 1 + offset
                  }).count * 4 >= body.count * 3,
                  [1, 2].allSatisfy({ col in
                      body.filter { !$0.cells[col].text.isEmpty }.count * 3 >= body.count * 2
                  }) else { return nil }
            var result = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
            result.inferred = .init(columnCount: 3, rows: rows)
            return result
        }
        return nil
    }
}
