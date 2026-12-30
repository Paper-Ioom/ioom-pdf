import CoreGraphics
import Foundation

/// Last resort inside an already captioned crop. Do not look for new
/// regions on the page or run a second OCR pass.
enum ScannedShortTable {
    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect],
                          image: CGImage?, size: CGSize) -> (frame: CGRect, table: PaperTable)? {
        guard frame.isFiniteRegion, (35...260).contains(frame.width), (25...110).contains(frame.height),
              (2...48).contains(segments.count) else { return nil }
        var rules: [CGRect] = []
        for segment in segments where segment.width >= 28 && segment.minX - frame.minX <= 5 {
            guard segment.isFiniteRegion, frame.insetBy(dx: -1, dy: -1).contains(segment) else { return nil }
            if let last = rules.last, segment.minY - last.maxY <= 1, abs(segment.maxX - last.maxX) <= 3 {
                rules[rules.count - 1] = last.union(segment)
            } else {
                rules.append(segment)
            }
        }
        guard (2...3).contains(rules.count), let top = rules.first, let bottom = rules.last,
              rules.allSatisfy({ $0.height <= 3 && abs($0.minX - top.minX) <= 3 }),
              top.minY - frame.minY <= 5, frame.maxY - bottom.maxY <= 5,
              abs(max(top.maxX, bottom.maxX) - frame.maxX) <= 5 else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard (3...96).contains(local.count), local.allSatisfy({
            frame.insetBy(dx: -1, dy: -1).contains($0.bounds) && $0.text.utf8.count < 192
        }) else { return nil }
        let scan = ScanBand(local)
        // OCR can include vertical separators as punctuation on the same
        // baseline. Only discard these if the ruled-grid path confirms ink.
        var separators: [CGRect] = []
        let words = rules.count == 3 ? scan.words : scan.words.filter { line in
            guard line.bounds.width <= 1.5, line.bounds.height > 5, line.text == "|" || line.text == "!"
            else { return true }
            separators.append(line.bounds)
            return false
        }
        guard (3...96).contains(words.count) else { return nil }
        let h = scan.height
        guard (4...16).contains(h) else { return nil }
        let bands = tableBaselines(words, tolerance: 0.55 * h, bounds: \.bounds).map(ScanBand.init)
        guard (3...8).contains(bands.count),
              zip(bands, bands.dropFirst()).allSatisfy({ $1.bounds.minY >= $0.bounds.maxY - 0.5 }) else { return nil }
        let result: PaperTable?
        if rules.count == 3 {
            guard rules.allSatisfy({ abs($0.maxX - top.maxX) <= 3 }) else { return nil }
            result = numeric(bands, rules: rules, height: h)
        } else {
            guard let image else { return nil }
            result = ruled(bands, frame: frame, top: top, bottom: bottom, separators: separators,
                           image: image, size: size)
        }
        guard let table = result else { return nil }
        // Keep the rule endpoints and any wider intermediate rows. Do not
        // expand into a neighboring caption or a second table.
        let occupied = table.rows.reduce(top.union(bottom)) { $0.union($1.bounds) }
        return (occupied.insetBy(dx: -2, dy: -2).intersection(frame), table)
    }

    private static func cell(_ words: [TextLine], span: Int = 1, box: CGRect? = nil) -> PaperTable.Cell {
        let value = words.map(\.text).joined(separator: " ")
        let bounds = box ?? words.reduce(CGRect.null) { $0.union($1.bounds) }
        return .init(runs: [.init(text: value, isBold: false, isUnderlined: false)], columnSpan: span, bounds: bounds)
    }

    /// A short numeric table has too few baselines to infer recurring gutters.
    /// Require one or two distinct title anchors and complete, aligned records.
    private static func numeric(_ bands: [ScanBand], rules: [CGRect], height h: CGFloat) -> PaperTable? {
        let titles = bands[0].words, box = rules[0].union(rules[2])
        guard (1...2).contains(titles.count), box.width <= CGFloat(titles.count) * 90,
              bands.count >= (titles.count == 1 ? 4 : 3),
              bands[0].bounds.minY >= rules[0].midY, bands[0].bounds.maxY <= rules[1].midY,
              bands[1].bounds.minY >= rules[1].midY, let last = bands.last, last.bounds.maxY <= rules[2].midY,
              titles.allSatisfy({ $0.text.filter(\.isLetter).count >= 2 }),
              zip(bands, bands.dropFirst()).allSatisfy({ (1.05 * h...3 * h).contains($1.center - $0.center) })
        else { return nil }
        let pitch = box.width / CGFloat(titles.count)
        guard titles.enumerated().allSatisfy({
            abs($1.bounds.midX - (box.minX + pitch * (CGFloat($0) + 0.5))) <= 0.15 * pitch
        }) else { return nil }
        var rows = [PaperTable.Row(cells: titles.map { cell([$0]) }, role: .header, bounds: bands[0].bounds)]
        for band in bands.dropFirst() {
            guard band.bounds.minX >= box.minX - 1, band.bounds.maxX <= box.maxX + 1 else { return nil }
            var cells: [PaperTable.Cell] = []
            var assigned = 0
            for i in titles.indices {
                let left = box.minX + CGFloat(i) * pitch
                let part = band.words.filter { $0.bounds.midX >= left && $0.bounds.midX < left + pitch }
                guard let first = part.first, let last = part.last,
                      first.bounds.minX >= left - 1, last.bounds.maxX <= left + pitch + 1,
                      zip(part, part.dropFirst()).allSatisfy({ $1.bounds.minX - $0.bounds.maxX <= 2.2 * h })
                else { return nil }
                // Separate unmarked numbers are competing column anchors.
                guard !zip(part, part.dropFirst()).contains(where: {
                    $0.text.last?.isNumber == true && $1.text.first?.isNumber == true
                }) else { return nil }
                let entry = cell(part)
                let text = entry.text
                guard text.count <= 28, text.contains(where: \.isNumber),
                      text.filter(\.isLetter).count <= 3,
                      !text.contains(where: { "|\\={}#".contains($0) }),
                      text.filter(\.isNumber).count * 3 >= text.count else { return nil }
                assigned += part.count
                cells.append(entry)
            }
            guard assigned == band.words.count else { return nil }
            if cells.count == 2, let left = cells[0].bounds, let right = cells[1].bounds,
               right.minX - left.maxX < 0.7 * h { return nil }
            rows.append(.init(cells: cells, role: .data, bounds: band.bounds))
        }
        for i in titles.indices {
            let boxes = rows.dropFirst().compactMap { $0.cells[i].bounds }
            guard [\CGRect.minX, \.midX, \.maxX].contains(where: { key in
                let values = boxes.map { $0[keyPath: key] }
                guard let lo = values.min(), let hi = values.max() else { return false }
                return hi - lo <= (titles.count == 1 ? 1.2 : 0.65) * h
            }) else { return nil }
        }
        return PaperTable(columnCount: titles.count, rows: rows)
    }

    /// In a partially closed grid the outer edge can move from row to row.
    /// Check vertical strokes separately in each band.
    private static func ruled(_ bands: [ScanBand], frame: CGRect, top: CGRect, bottom: CGRect,
                              separators: [CGRect], image: CGImage, size: CGSize) -> PaperTable? {
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        let pitch = (bottom.midY - top.midY) / CGFloat(bands.count)
        guard (2...8).contains(sx), (2...8).contains(sy), (8...22).contains(pitch),
              CGRect(origin: .zero, size: size).contains(frame),
              image.bitsPerPixel == 8, image.bitsPerComponent == 8, image.bytesPerRow >= image.width,
              let data = image.dataProvider?.data, CFDataGetLength(data) / image.bytesPerRow >= image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let left = max(0, Int(frame.minX * sx)), right = min(image.width, Int(frame.maxX * sx))
        guard left < right else { return nil }
        var edges: [[CGFloat]] = []
        for (i, band) in bands.enumerated() {
            let y = top.midY + CGFloat(i) * pitch
            guard abs(band.center - y - pitch / 2) <= pitch * 0.24 else { return nil }
            let rows = Int(ceil((y + 0.8) * sy))..<Int((y + pitch - 0.8) * sy)
            guard rows.lowerBound >= 0, rows.upperBound <= image.height else { return nil }
            var xs: [CGFloat] = []
            for x in left..<right {
                guard bytes[rows.lowerBound * image.bytesPerRow + x] < 218,
                      rows.allSatisfy({ bytes[$0 * image.bytesPerRow + x] < 218 }) else { continue }
                let point = CGFloat(x) / sx
                if let previous = xs.last, point - previous < 1.5 { continue }
                xs.append(point)
            }
            guard (2...8).contains(xs.count), abs(xs[0] - top.minX) <= 2,
                  zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 >= 9 }) else { return nil }
            edges.append(xs)
        }
        // A real exclamation mark or bar must never silently disappear.
        // Check each crossed row, including a rule spanning several baselines.
        for mark in separators {
            guard mark.minY >= top.midY - 1, mark.maxY <= bottom.midY + 1 else { return nil }
            var matched = false
            for (i, xs) in edges.enumerated() {
                let y = top.midY + CGFloat(i) * pitch
                guard min(mark.maxY, y + pitch) - max(mark.minY, y) > 1 else { continue }
                guard xs.contains(where: { abs($0 - mark.midX) <= max(0.65, 1.5 / sx) }) else { return nil }
                matched = true
            }
            guard matched else { return nil }
        }
        let n = edges[0].count - 1
        guard n >= 2, let last = edges.last, last.count == n + 1,
              abs(edges[0][n] - top.maxX) <= 2, abs(last[n] - bottom.maxX) <= 2,
              edges.allSatisfy({ $0.count <= n + 1 }) else { return nil }
        let fullRows = edges.filter { $0.count == n + 1 }
        var rows: [PaperTable.Row] = []
        for (i, band) in bands.enumerated() {
            let xs = edges[i], y = top.midY + CGFloat(i) * pitch
            let row = CGRect(x: xs[0], y: y, width: xs[xs.count - 1] - xs[0], height: pitch)
            var cells: [PaperTable.Cell] = []
            var previous = 0
            for j in 1..<xs.count {
                let box = CGRect(x: xs[j - 1], y: y, width: xs[j] - xs[j - 1], height: pitch)
                let part = band.words.filter { box.contains($0.bounds.center) }
                guard !part.isEmpty, part.allSatisfy({ box.insetBy(dx: -0.8, dy: -1).contains($0.bounds) })
                else { return nil }
                let next: Int
                if xs.count == n + 1 { next = j }
                else if j == xs.count - 1 { next = n }
                else {
                    // Compare against the complete row with the closest outer edge.
                    // A divider near the midpoint between two anchors is ambiguous.
                    guard let reference = fullRows.min(by: { abs($0[n] - row.maxX) < abs($1[n] - row.maxX) }),
                          let index = (1..<n).min(by: { abs(reference[$0] - xs[j]) < abs(reference[$1] - xs[j]) }),
                          index > previous, abs(reference[index] - xs[j]) <
                            0.45 * min(reference[index] - reference[index - 1], reference[index + 1] - reference[index])
                    else { return nil }
                    next = index
                }
                cells.append(cell(part, span: next - previous, box: box))
                previous = next
            }
            guard band.words.allSatisfy({ row.contains($0.bounds.center) }) else { return nil }
            rows.append(.init(cells: cells, role: i == 0 ? .header : .data, bounds: row))
        }
        return PaperTable(columnCount: n, rows: rows)
    }
}
