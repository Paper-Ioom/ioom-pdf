import CoreGraphics
import Foundation

/// A three-rule table can contain only words. Require the same gutters
/// across the heading and all records, plus a shared edge or center per
/// column. Only subdivide a previously located table with a caption.
enum ScannedTextTable {
    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect]) -> (frame: CGRect, table: PaperTable)? {
        guard frame.width >= 70, frame.height >= 32, (3...1024).contains(segments.count) else { return nil }
        var rules: [CGRect] = []
        for segment in segments where segment.width >= max(68, frame.width * 0.48) {
            if let previous = rules.last, segment.minY - previous.maxY < 1,
               abs(segment.minX - previous.minX) < 3, abs(segment.maxX - previous.maxX) < 3 {
                rules[rules.count - 1] = previous.union(segment)
            } else {
                guard rules.count < 3 else { return nil }
                rules.append(segment)
            }
        }
        guard rules.count == 3, rules.allSatisfy({
            $0.height <= 3 && abs($0.minX - rules[0].minX) <= 3 && abs($0.maxX - rules[0].maxX) <= 3
        }) else { return nil }
        let box = rules[0].union(rules[2])
        guard box.height >= 0.65 * frame.height,
              rules[1].minY - rules[0].maxY >= 6, rules[2].minY - rules[1].maxY >= 18 else { return nil }
        let local = lines.filter { box.contains($0.bounds.center) }
        return rows(in: box, lines: local, separator: rules[1].midY, frame: frame)
    }

    /// A narrow caption or a column split can clip the text labels of
    /// a borderless matrix. Inspect only the same vertical band. Outside
    /// the crop, every baseline including the heading must agree.
    static func unruled(in frame: CGRect, caption: CGRect, lines: [TextLine],
                        content: ScannedCellContent? = nil) -> (frame: CGRect, table: PaperTable)? {
        guard frame.width >= 65, (35...600).contains(frame.height),
              (0...30).contains(frame.minY - caption.maxY) || (0...30).contains(caption.minY - frame.maxY)
        else { return nil }
        let local = lines.filter { (frame.minY...frame.maxY).contains($0.bounds.midY) }
        guard (4...1024).contains(local.count) else { return nil }
        let box = local.reduce(CGRect.null) { $0.union($1.bounds) }
        guard box.width <= 2 * frame.width, abs(box.midX - caption.midX) <= 0.25 * box.width,
              abs(box.minY - frame.minY) <= 5, abs(box.maxY - frame.maxY) <= 5,
              let result = rows(in: box, lines: local, separator: nil, frame: frame.union(box), content: content)
        else { return nil }
        let table = result.table
        guard let heading = table.rows.first, heading.cells.allSatisfy({ $0.text.contains(where: \.isLetter) })
        else { return nil }
        // Require a fixed, rightmost run of numeric cells on every
        // record. A two-column list needs a repeated decimal measurement.
        let n = table.columnCount
        let start = table.rows[1].cells.firstIndex { ScanBand.number($0.text) }
        guard let start, start > 0, n - start >= 2 || n == 2,
              table.rows.dropFirst().allSatisfy({ row in
                  row.cells.prefix(start).allSatisfy { $0.text.contains(where: \.isLetter) } &&
                  row.cells.suffix(n - start).allSatisfy { cell in
                      ScanBand.number(cell.text) && (n > 2 || cell.text.contains("."))
                  }
              }) else { return nil }
        return result
    }

    private static func rows(in box: CGRect, lines local: [TextLine], separator: CGFloat?,
                             frame: CGRect, content: ScannedCellContent? = nil) -> (frame: CGRect, table: PaperTable)? {
        guard (4...1024).contains(local.count), local.allSatisfy({ box.insetBy(dx: -2, dy: -2).contains($0.bounds) })
        else { return nil }
        let scan = ScanBand(local)
        let h = min(14, max(4, scan.height))
        guard (8...2048).contains(scan.words.count), !scan.words.contains(where: { $0.text == "|" }) else { return nil }
        let bands = tableBaselines(scan.words, tolerance: 0.60 * h, bounds: \.bounds).map(ScanBand.init)
        guard (4...128).contains(bands.count),
              separator.map({ bands[0].bounds.maxY <= $0 + 1 && bands[1].bounds.minY >= $0 - 1 }) ?? true,
              bands.allSatisfy({ (2...64).contains($0.words.count) && $0.bounds.height < 1.8 * h }),
              zip(bands, bands.dropFirst()).allSatisfy({
                  (0.95 * h...3.5 * h).contains($1.center - $0.center)
              }) else { return nil }

        // Word boxes in ScanBand are already ordered left to right. Project
        // the full set once, so a long multiword label cannot create a column.
        var spans: [CGRect] = []
        for word in scan.words {
            if let last = spans.last, word.bounds.minX - last.maxX < 0.95 * h {
                spans[spans.count - 1] = last.union(word.bounds)
            } else {
                guard spans.count < 16 else { return nil }
                spans.append(word.bounds)
            }
        }
        guard spans.count >= 2, let first = spans.first, let last = spans.last,
              first.minX - box.minX <= 3 * h, box.maxX - last.maxX <= 3 * h
        else { return nil }
        var rows: [PaperTable.Row] = []
        for band in bands {
            var cells: [PaperTable.Cell] = []
            var rest = band.words[...]
            for span in spans {
                let part = rest.prefix { $0.bounds.midX <= span.maxX }
                guard !part.isEmpty, zip(part, part.dropFirst()).allSatisfy({
                    $1.bounds.minX - $0.bounds.maxX < 1.5 * h && $1.bounds.minX >= $0.bounds.maxX - 1
                }) else { return nil }
                let value = part.map(\.text).joined(separator: " ")
                let bounds = part.reduce(CGRect.null) { $0.union($1.bounds) }
                let run = PaperTable.TextRun(text: value, isBold: false, isUnderlined: false)
                cells.append(.init(runs: [run], columnSpan: 1, bounds: bounds))
                rest = rest.dropFirst(part.count)
            }
            rows.append(.init(cells: cells, role: rows.isEmpty ? .header : .data, bounds: band.bounds))
        }
        for index in spans.indices {
            let boxes = rows.dropFirst().compactMap { $0.cells[index].bounds }
            let aligned = [\CGRect.minX, \.midX, \.maxX].contains(where: { key in
                let positions = boxes.map { $0[keyPath: key] }
                guard let lo = positions.min(), let hi = positions.max() else { return false }
                return hi - lo <= 0.55 * h
            })
            if aligned { continue }
            // Decimal-aligned values may share no edge. A fragmented
            // number needs a measured point and exactly the digits on
            // either side in every row before removing any whitespace.
            guard separator == nil, index == spans.count - 1, let content else { return nil }
            var positions: [CGFloat] = []
            for i in rows.indices.dropFirst() {
                let row = rows[i], cell = row.cells[index]
                let digits = cell.text.replacingOccurrences(of: " ", with: "")
                let parts = digits.split(separator: ".")
                guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                      let box = cell.bounds, let ink = content.printedNumber(in: box, tight: true, percent: false),
                      !ink.minus, let point = ink.decimalX, ink.decimals == parts[1].count,
                      ink.digits.count + 1 == digits.count else { return nil }
                positions.append(point)
                var cells = row.cells
                cells[index] = .init(runs: [.init(text: digits, isBold: false, isUnderlined: false)],
                                     columnSpan: 1, bounds: box)
                rows[i] = .init(cells: cells, role: row.role, bounds: row.bounds)
            }
            guard let lo = positions.min(), let hi = positions.max(), hi - lo <= 1.5 else { return nil }
        }
        return (box.insetBy(dx: -2, dy: -2).intersection(frame), PaperTable(columnCount: spans.count, rows: rows))
    }
}
