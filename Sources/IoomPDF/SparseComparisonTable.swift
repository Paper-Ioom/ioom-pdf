import CoreGraphics
import Foundation

extension PageLayout {
    /// In ablation tables the baseline lists all settings, while most experiments
    /// print only the changed settings. The most frequent field count can be far
    /// too small. Require a ruled baseline, matching headers and independent
    /// evidence for every column before replacing the normal gutter estimate.
    func sparseComparisonTable(_ lines: [TableLine], inferred: Int, marks: PDFTableMarks,
                               horizontalRules: () -> [PDFGridRules.Line]) -> PaperTable? {
        guard lines.count >= 6,
              let anchor = lines.indices.dropFirst().prefix(3).max(by: {
                  lines[$0].fragments.count < lines[$1].fragments.count
              }), (6...32).contains(lines[anchor].fragments.count),
              lines[anchor].fragments.count >= inferred * 2, lines.count >= anchor + 4 else { return nil }
        let centers = lines[anchor].fragments.map(\.midX)
        let count = centers.count
        let rules = horizontalRules().filter {
            $0.span.contains(centers[0]) && $0.span.contains(centers[count - 1])
        }
        guard rules.count >= 3 else { return nil }
        var breaks: [Int] = []
        var cursor = anchor
        for y in rules.map(\.position).sorted() {
            while cursor < lines.count && lines[cursor].bounds.midY <= y { cursor += 1 }
            guard cursor < lines.count else { break }
            if lines[cursor - 1].bounds.midY < y && breaks.last != cursor { breaks.append(cursor) }
        }
        guard breaks.starts(with: [anchor, anchor + 1]), breaks.count >= 3 else { return nil }
        breaks.append(lines.count)
        let gutters = zip(centers, centers.dropFirst()).map { ($0 + $1) / 2 }
        func column(_ x: CGFloat) -> Int { gutters.firstIndex { x < $0 } ?? count - 1 }

        var support = Array(repeating: 0, count: count)
        var rows: [PaperTable.Row] = []
        // Header labels may be vertically centered beside two-line labels.
        // Every field must lie on one of the baseline's column centers.
        var header = Array(repeating: [SpatialCharacter](), count: count)
        for line in lines.prefix(anchor) {
            for box in line.fragments {
                let col = column(box.midX)
                guard abs(box.midX - centers[col]) < 4, column(box.minX) == column(box.maxX) else { return nil }
            }
            for glyph in line.letters { header[column(glyph.bounds.midX)].append(glyph) }
        }
        guard header.dropFirst().allSatisfy({ !$0.isEmpty }) else { return nil }
        let cells = header.map { tableCell($0, span: 1, marks: marks, lineTolerance: 3) }
        let bounds = lines.prefix(anchor).reduce(CGRect.null) { $0.union($1.bounds) }
        rows.append(.init(cells: cells, role: .header, bounds: bounds))

        for (start, end) in zip(breaks, breaks.dropFirst()) {
            let band = lines[start..<end]
            let records = band.filter { $0.fragments.count > 1 }
            guard let first = records.first, let last = records.last else { return nil }
            let stubs = band.filter { ($0.fragments.first?.midX ?? .infinity) < gutters[0] }
            let separateStub = stubs.first?.fragments.count == 1
            guard stubs.count <= 1, band.count == records.count + (separateStub ? 1 : 0),
                  band.allSatisfy({ line in
                      !line.fragments.contains { $0.minX < gutters[0] && gutters[0] < $0.maxX }
                  }) else { return nil }
            let stub = stubs.first?.letters.filter { $0.bounds.midX < gutters[0] } ?? []
            let merged = records.count > 1 && !stub.isEmpty
            if merged {
                let middle = (first.bounds.midY + last.bounds.midY) / 2
                guard abs(stubs[0].bounds.midY - middle) < max(4, first.bounds.height * 0.7) else { return nil }
            }
            for (index, line) in records.enumerated() {
                var row = [tableCell(index == 0 ? stub : [], span: 1, marks: marks)]
                if merged { row[0].rowSpan = index == 0 ? records.count : 0 }
                var next = 1
                for (i, box) in line.fragments.enumerated() where box.midX >= gutters[0] {
                    var col = column(box.midX), stop = col + 1
                    let glyphs = line.letters.filter { box.contains($0.bounds.center) }
                    guard !glyphs.isEmpty else { return nil }
                    if column(box.minX) != column(box.maxX) {
                        // A centered textual replacement may span several blank
                        // settings. Keep the phrase intact, never split a value.
                        guard i + 1 < line.fragments.count,
                              glyphs.contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
                        col = next
                        stop = column(line.fragments[i + 1].midX)
                        guard stop > col + 1, abs(box.midX - (centers[col] + centers[stop - 1]) / 2) < 5
                        else { return nil }
                    } else {
                        guard abs(box.midX - centers[col]) < 4 else { return nil }
                        support[col] += 1
                    }
                    guard col >= next else { return nil }
                    for _ in next..<col { row.append(.init(runs: [], columnSpan: 1, bounds: nil)) }
                    row.append(tableCell(glyphs, span: stop - col, marks: marks))
                    next = stop
                }
                for _ in next..<count { row.append(.init(runs: [], columnSpan: 1, bounds: nil)) }
                if start == anchor {
                    let numbers = row.filter { Double($0.text)?.isFinite == true }
                    guard numbers.count * 2 >= count else { return nil }
                }
                rows.append(.init(cells: row, role: .data, bounds: line.bounds))
            }
        }
        guard support.dropFirst().allSatisfy({ $0 >= 2 }) else { return nil }
        return PaperTable(columnCount: count, rows: rows)
    }
}
