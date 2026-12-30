import CoreGraphics
import Foundation

/// Subdivide a ruled, captioned crop when a value can consist of several OCR
/// tokens. Preserve the tokens (including damaged exponents) as recognized.
enum ScannedExpressionTable {
    static func recognize(in frame: CGRect, lines: [TextLine], rules: [CGFloat]) -> PaperTable? {
        guard rules.count >= 3 else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard (4...1024).contains(local.count),
              local.allSatisfy({ frame.insetBy(dx: -4, dy: -4).contains($0.bounds) }) else { return nil }
        let scan = ScanBand(local)
        let h = min(12, max(4, scan.height))
        let words = scan.words.filter { $0.text != "|" && frame.contains($0.bounds.center) }
        guard (10...2048).contains(words.count) else { return nil }
        let bands = tableBaselines(words, tolerance: min(5, 0.65 * h), bounds: \.bounds).map(ScanBand.init)
        guard (4...120).contains(bands.count), bands.allSatisfy({ $0.words.count <= 64 }),
              bands[0].center > rules[0], bands.last!.center < rules.last!,
              let divider = rules.first(where: { $0 > bands[0].center }) else { return nil }
        let header = Array(bands.prefix { $0.center < divider })
        let body = Array(bands.dropFirst(header.count))
        guard (1...3).contains(header.count), body.count >= 3,
              zip(body, body.dropFirst()).allSatisfy({ $1.center - $0.center < 3 * h }) else { return nil }
        if header.count == 3 {
            return grouped(header, body, rules: rules, height: h)
        }
        return expressions(header, body, height: h)
    }

    private static func cell(_ words: [TextLine], span: Int = 1, rows: Int? = nil) -> PaperTable.Cell {
        let text = words.map(\.text).joined(separator: " ")
        let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
        return .init(runs: runs, columnSpan: span,
                     bounds: words.isEmpty ? nil : words.reduce(CGRect.null) { $0.union($1.bounds) }, rowSpan: rows)
    }

    // A formula can be split into factors, operators and operands. A genuine
    // gutter must survive projecting *all* records onto the horizontal axis.
    private static func expressions(_ header: [ScanBand], _ body: [ScanBand], height h: CGFloat) -> PaperTable? {
        guard body.allSatisfy({ row in
            row.words.count >= 3 && row.words.contains { $0.text.contains("(") }
        }) else { return nil }
        var columns: [CGRect] = []
        for word in body.flatMap(\.words).sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
            if let last = columns.last, word.bounds.minX - last.maxX < 1.35 * h {
                columns[columns.count - 1] = last.union(word.bounds)
            } else { columns.append(word.bounds) }
        }
        guard (3...16).contains(columns.count) else { return nil }
        let cuts = zip(columns, columns.dropFirst()).map { ($0.maxX + $1.minX) / 2 }
        func split(_ words: [TextLine]) -> [[TextLine]] {
            var slots = [[TextLine]](repeating: [], count: columns.count)
            for word in words {
                let index = cuts.firstIndex { $0 > word.bounds.midX } ?? cuts.count
                slots[index].append(word)
            }
            return slots
        }
        let labels = split(header.flatMap(\.words))
        guard labels.filter({ !$0.isEmpty }).count >= 2 else { return nil }
        let box = header.reduce(CGRect.null) { $0.union($1.bounds) }
        var rows = [PaperTable.Row(cells: labels.map { cell($0) }, role: .header, bounds: box)]
        for row in body {
            let parts = split(row.words)
            guard parts[0].contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
            let cells = parts.map { cell($0) }
            // Parentheses around prose or confidence intervals are inadequate.
            // A function name may be split from its opening parenthesis.
            var hasFunction = false
            for (i, entry) in cells.enumerated().dropFirst() {
                let text = entry.text
                guard let bounds = entry.bounds, abs(bounds.midX - columns[i].midX) <= h,
                      text.count <= 48, text.contains("(") || text.contains(")"),
                      text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
                let name = text.prefix(while: \.isLetter)
                if (1...4).contains(name.count), text.dropFirst(name.count).drop(while: \.isWhitespace).first == "(" {
                    hasFunction = true
                }
            }
            guard hasFunction else { return nil }
            rows.append(.init(cells: cells, role: .data, bounds: row.bounds))
        }
        return PaperTable(columnCount: columns.count, rows: rows)
    }

    // Repeated pairs of subheadings identify the value columns even when
    // individual records have blanks or scientific notation split across words.
    private static func grouped(_ header: [ScanBand], _ body: [ScanBand],
                                rules: [CGFloat], height h: CGFloat) -> PaperTable? {
        let top = header[0], stub = header[1], leaf = header[2]
        let xs = leaf.words.map(\.bounds.midX)
        // Rule fragments can be glued to a heading. Normalize only for
        // matching repeated labels, never when emitting the cell.
        let keys = leaf.words.map { $0.text.trimmingCharacters(in: CharacterSet(charactersIn: "_")).lowercased() }
        guard (4...20).contains(xs.count), xs.count.isMultiple(of: 2),
              abs(stub.center - (top.center + leaf.center) / 2) < 0.65 * h,
              stub.bounds.maxX < leaf.bounds.minX - h,
              stub.words.contains(where: { $0.text.contains(where: \.isLetter) }),
              zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 > 2.5 * h }),
              !keys[0].isEmpty, !keys[1].isEmpty, keys[0] != keys[1],
              keys.indices.allSatisfy({ keys[$0] == keys[$0 % 2] }) else { return nil }
        let cuts = [xs[0] - (xs[1] - xs[0]) / 2] + zip(xs, xs.dropFirst()).map { ($0 + $1) / 2 }
        func slot(_ word: TextLine) -> Int {
            cuts.lastIndex(where: { word.bounds.midX >= $0 }) ?? -1
        }
        guard top.words.allSatisfy({ slot($0) >= 0 }) else { return nil }
        let titles = Dictionary(grouping: top.words) { slot($0) / 2 }
        var first = [cell(stub.words, rows: 2)]
        let starts = stride(from: 0, to: xs.count, by: 2)
        for i in starts {
            guard let words = titles[i / 2],
                  words.contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
            let title = cell(words, span: 2)
            guard let bounds = title.bounds, abs(bounds.midX - cuts[i + 1]) < h else { return nil }
            first.append(title)
        }
        let second = [cell([], rows: 0)] + leaf.words.map { cell([$0]) }
        var rows: [PaperTable.Row] = [
            .init(cells: first, role: .header, bounds: top.bounds.union(stub.bounds)),
            .init(cells: second, role: .header, bounds: leaf.bounds)
        ]
        var support = [Int](repeating: 0, count: xs.count)
        var uncertain = [Int](repeating: 0, count: xs.count)
        var sectionStart = 0
        for end in 1...body.count {
            guard end == body.count || rules.contains(where: {
                $0 > body[end - 1].center && $0 < body[end].center
            }) else { continue }
            var sectionSpans: [Int]?
            for band in body[sectionStart..<end] {
                let parts = Dictionary(grouping: band.words, by: slot)
                guard let label = parts[-1], label.contains(where: { $0.text.contains(where: \.isLetter) }),
                      parts.count > 1 else { return nil }
                var cells = [cell(label)]
                for i in starts {
                    let left = parts[i] ?? [], right = parts[i + 1] ?? []
                    // A merged value is compact and centered between the two
                    // anchors on every row of a rule-delimited section.
                    if end - sectionStart >= 2, let start = left.first ?? right.first,
                       let finish = right.last ?? left.last,
                       finish.bounds.maxX - start.bounds.minX < xs[i + 1] - xs[i],
                       abs((start.bounds.minX + finish.bounds.maxX) / 2 - cuts[i + 1]) < 0.65 * h {
                        let joint = cell(left + right, span: 2)
                        guard numeric(joint.text) else { return nil }
                        cells.append(joint)
                        continue
                    }
                    for j in i...i + 1 {
                        let entry = cell(parts[j] ?? [])
                        if let box = entry.bounds {
                            guard abs(box.midX - xs[j]) < h else { return nil }
                            if numeric(entry.text) {
                                support[j] += 1
                            } else {
                                // Isolated OCR damage may survive as short words
                                // within a column of otherwise aligned numbers.
                                guard entry.text.count <= 12, abs(box.midX - xs[j]) < 0.65 * h,
                                      box.width < xs[i + 1] - xs[i] else { return nil }
                                uncertain[j] += 1
                            }
                        }
                        cells.append(entry)
                    }
                }
                let spans = cells.map(\.columnSpan)
                if let sectionSpans, sectionSpans != spans { return nil }
                sectionSpans = spans
                rows.append(.init(cells: cells, role: .data, bounds: band.bounds))
            }
            sectionStart = end
        }
        guard support.indices.allSatisfy({ support[$0] >= max(2, 3 * uncertain[$0]) }) else { return nil }
        return PaperTable(columnCount: xs.count + 1, rows: rows)
    }

    private static func numeric(_ text: String) -> Bool {
        guard text.count <= 32, !text.isEmpty else { return false }
        var digits = 0, other = 0
        for c in text where !c.isWhitespace {
            if c.isNumber { digits += 1 }
            else if c.isLetter && !"eExX".contains(c) { return false }
            else { other += 1 }
        }
        return digits > 0 && digits >= other
    }
}
