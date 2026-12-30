import CoreGraphics
import Foundation

public struct PaperTablePanel: Codable {
    public let label: String
    public let caption: String
    public let captionBounds: CGRect
    public let bounds: CGRect
    public let table: PaperTable
}

extension ScannedCellContent {
    /// A multi-panel caption is one reference target. Require every panel to
    /// have its own header rule, labels and aligned numeric rows. Never flatten
    /// adjacent tables of different widths into one matrix.
    func panels(in frame: CGRect, lines: [TextLine], rules: [CGRect]) -> [PaperTablePanel]? {
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard (4...1024).contains(local.count) else { return nil }
        let band = ScanBand(local)
        let words = band.words.filter { frame.contains($0.bounds.center) && $0.text != "|" }
        guard words.count <= 2048 else { return nil }
        let h = max(4, min(12, band.height))
        let anchors = words.filter { word in
            let s = word.text
            return s.count == 3 && (s.first == "(" || s.first == "（") && (s.last == ")" || s.last == "）")
                && s.dropFirst().first?.isLowercase == true
        }
        guard (2...12).contains(anchors.count) else { return nil }
        let groups = tableBaselines(anchors, tolerance: h, bounds: \.bounds)
        var result: [PaperTablePanel] = []
        let segments = rules.filter { $0.width >= 8 * h }.sorted { $0.minY < $1.minY }
        for (i, group) in groups.enumerated() {
            let labels = group.sorted { $0.bounds.minX < $1.bounds.minX }
            let y = labels[0].bounds.minY
            // Parallel rules at the left edges of all labels select one
            // common header line, distinct from a partial section divider.
            let nearby = segments.filter { y - $0.midY > 2 * h && y - $0.midY < 14 * h }
            guard labels.count >= 2, nearby.count <= 128, let guide = nearby.first(where: { rule in
                labels.allSatisfy { label in
                    nearby.contains { abs($0.midY - rule.midY) < 2 && abs($0.minX - label.bounds.minX) < h }
                }
            }) else { return nil }
            // A missing final label must not fold an entire panel into
            // the preceding caption. A thick rule may cover two scanlines.
            let aligned = nearby.filter { abs($0.midY - guide.midY) < 2 }
            guard aligned.allSatisfy({ rule in
                labels.filter { abs($0.bounds.minX - rule.minX) < h }.count == 1
            }) else { return nil }
            for (j, label) in labels.enumerated() {
                let name = String(label.text.dropFirst().dropLast())
                guard name == String(UnicodeScalar(97 + result.count)!),
                      let rule = aligned.first(where: { abs($0.minX - label.bounds.minX) < h }) else { return nil }
                let left = label.bounds.minX - 1
                let right = j + 1 < labels.count ? labels[j + 1].bounds.minX - 1 : frame.maxX
                guard left < right, rule.maxX <= right + 1 else { return nil }
                let top = max(frame.minY, rule.minY - 2.1 * h)
                let grid = CGRect(x: rule.minX, y: top, width: rule.width, height: y - h / 2 - top)
                let body = words.filter { grid.contains($0.bounds.center) }
                let sections = nearby.filter { abs($0.minX - rule.minX) < 2 && abs($0.maxX - rule.maxX) < 2 }
                guard let table = panelGrid(body, divider: rule, sections: sections, height: h),
                      !result.contains(where: { $0.bounds.intersects(grid) }) else { return nil }

                let bottom = i + 1 < groups.count ? min(frame.maxY, groups[i + 1][0].bounds.minY) : frame.maxY
                guard bottom > y else { return nil }
                let description = words.filter {
                    (left..<right).contains($0.bounds.midX) && $0.bounds.midY >= y && $0.bounds.midY < bottom
                }
                let lines = tableBaselines(description, tolerance: h * 0.65, bounds: \.bounds).map(ScanBand.init)
                var text: [String] = [], caption = CGRect.null
                for line in lines {
                    if !caption.isNull && line.bounds.minY - caption.maxY > h { break }
                    text += line.words.map(\.text)
                    caption = caption.union(line.bounds)
                }
                guard text.first == label.text, text.count > 1 else { return nil }
                result.append(.init(label: name, caption: text.joined(separator: " "), captionBounds: caption,
                                    bounds: grid, table: verifiedPanelSigns(verifiedNumbers(table, tight: true))))
            }
        }
        return result
    }

    private func panelGrid(_ words: [TextLine], divider: CGRect, sections: [CGRect],
                           height h: CGFloat) -> PaperTable? {
        guard (6...512).contains(words.count) else { return nil }
        let heading = words.filter { $0.bounds.midY < divider.midY }
        let data = words.filter { $0.bounds.midY > divider.midY }
        guard let top = heading.map(\.bounds.minY).min(), let bottom = data.map(\.bounds.maxY).max() else { return nil }
        let area = CGRect(x: divider.minX, y: top, width: divider.width, height: bottom - top)
        // The first raster pixel can start just outside a fractional
        // page coordinate. Neither outer border is an interior divider.
        let cuts = panelDividers(in: area).filter { $0 > area.minX + 2 && $0 < area.maxX - 2 }
        guard (1...12).contains(cuts.count), let last = cuts.last else { return nil }
        let records = tableBaselines(data.filter { $0.bounds.midX > last },
                                     tolerance: h * 0.65, bounds: \.bounds).map(ScanBand.init)
        guard (2...32).contains(records.count), (2...16).contains(records[0].words.count),
              zip(records, records.dropFirst()).allSatisfy({ $1.center - $0.center > h && $1.center - $0.center < 3 * h })
        else { return nil }
        let centers = records.map(\.center)
        var rows = Array(repeating: [PaperTable.Cell](), count: records.count + 1)
        func cell(_ words: [TextLine], rows: Int? = nil) -> PaperTable.Cell {
            let text = words.map(\.text).joined(separator: " ")
            let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
            return .init(runs: runs, columnSpan: 1,
                         bounds: words.isEmpty ? nil : words.reduce(CGRect.null) { $0.union($1.bounds) }, rowSpan: rows)
        }
        for (index, interval) in zip([area.minX] + cuts, cuts + [area.maxX]).enumerated() {
            guard interval.0 < interval.1 else { return nil }
            let x = interval.0..<interval.1
            let header = heading.filter { x.contains($0.bounds.midX) }
            let values = data.filter { x.contains($0.bounds.midX) }
            var slots = Array(repeating: [TextLine](), count: records.count)
            var spans: [Int: Int] = [:]
            for word in values {
                let y = word.bounds.midY
                let row = centers.indices.min { abs(centers[$0] - y) < abs(centers[$1] - y) }!
                if abs(centers[row] - y) <= 0.55 * h {
                    slots[row].append(word)
                } else {
                    // A stub centered across a section can sit between rows.
                    guard index == 0 else { return nil }
                    let start = sections.filter { $0.midY < y }.map(\.midY).max() ?? divider.midY
                    let end = sections.filter { $0.midY > y }.map(\.midY).min() ?? bottom + h / 2
                    let range = centers.indices.filter { (start..<end).contains(centers[$0]) }
                    guard let first = range.first, let last = range.last, first != last,
                          abs((centers[first] + centers[last]) / 2 - y) < h / 2 else { return nil }
                    slots[first].append(word)
                    spans[first] = range.count
                    for j in (first + 1)...last { spans[j] = 0 }
                }
            }
            // The same metric can split into a sign and a magnitude or
            // disappear in one row. Use a fully numeric row for centers and
            // require two independent readings at every proposed column.
            if let template = slots.first(where: {
                (2...16).contains($0.count) && $0.allSatisfy { ScanBand.number($0.text) }
            }) {
                let anchors = template.map(\.bounds.midX)
                guard zip(anchors, anchors.dropFirst()).allSatisfy({ $1 - $0 > 2 * h }) else { return nil }
                let gaps = zip(anchors, anchors.dropFirst()).map { ($0 + $1) / 2 }
                func split(_ words: [TextLine]) -> [[TextLine]] {
                    var columns = Array(repeating: [TextLine](), count: anchors.count)
                    for word in words {
                        let column = gaps.firstIndex { word.bounds.midX < $0 } ?? gaps.count
                        columns[column].append(word)
                    }
                    return columns
                }
                let titles = split(header)
                guard titles.allSatisfy({ !$0.isEmpty }) else { return nil }
                rows[0] += titles.map { cell($0) }
                var support = Array(repeating: 0, count: anchors.count)
                for (i, line) in slots.enumerated() {
                    let parts = split(line)
                    for (k, part) in parts.enumerated() {
                        let item = cell(part)
                        if let box = item.bounds {
                            guard abs(box.midX - anchors[k]) < h else { return nil }
                            if part.count == 1 && ScanBand.number(item.text) { support[k] += 1 }
                        }
                        rows[i + 1].append(item)
                    }
                }
                guard support.allSatisfy({ $0 >= 2 }) else { return nil }
            } else {
                guard index < cuts.count else { return nil }
                rows[0].append(cell(header))
                for i in slots.indices {
                    guard spans[i] != 0 || slots[i].isEmpty else { return nil }
                    rows[i + 1].append(cell(slots[i], rows: spans[i]))
                }
            }
        }
        let width = rows[1].count
        guard rows.allSatisfy({ $0.reduce(0) { $0 + $1.columnSpan } == width }) else { return nil }
        let result = rows.enumerated().map { i, cells in
            PaperTable.Row(cells: cells, role: i == 0 ? .header : .data,
                           bounds: cells.compactMap(\.bounds).reduce(CGRect.null) { $0.union($1) })
        }
        return PaperTable(columnCount: width, rows: result)
    }
}
