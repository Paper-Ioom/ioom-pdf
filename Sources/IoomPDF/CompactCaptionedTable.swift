import CoreGraphics

extension PageLayout {
    /// Short tables often have only a top rule, a header divider, and a bottom rule.
    /// The enclosing caption supplies the table identity even with a single data row or column.
    func compactCaptionedTable(in bounds: CGRect, glyphs: [SpatialCharacter], rules: PDFGridRules,
                               marks: PDFTableMarks) -> (frame: CGRect, table: PaperTable)? {
        let strokes = rules.horizontal.filter {
            bounds.minY - 1 <= $0.position && $0.position <= bounds.maxY + 1
                && abs($0.span.lowerBound - bounds.minX) <= 5 && abs($0.span.upperBound - bounds.maxX) <= 5
        }.sorted { $0.position < $1.position }
        guard strokes.count == 3 else { return nil }
        let top = strokes[0], divider = strokes[1].position, bottom = strokes[2].position
        let frame = CGRect(x: top.span.lowerBound, y: top.position, width: top.span.upperBound - top.span.lowerBound,
                           height: bottom - top.position)
        let letters = glyphs.filter { frame.contains($0.bounds.center) }
        let lines = tableBaselines(letters, tolerance: min(3, bodyHeight * 0.3), bounds: \.bounds)
            .map { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
        guard (2...64).contains(lines.count),
              lines[0].allSatisfy({ $0.bounds.midY < divider }),
              lines[1].allSatisfy({ $0.bounds.midY > divider }) else { return nil }
        // A gutter needs whitespace on both lines. Wider-than-word gaps inside a header
        // alone are insufficient to infer the number of columns in a two-row table.
        let height = letters.map(\.bounds.height).sorted()[letters.count / 2]
        let gap = max(3.5, height * 0.56)
        let separators: [CGFloat]
        if lines.count == 2 {
            var edges: [CGFloat] = []
            var right = frame.minX
            for letter in letters.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                let left = letter.bounds.minX
                if right > frame.minX, left - right >= gap { edges.append((left + right) / 2) }
                right = max(right, letter.bounds.maxX)
            }
            guard (1...31).contains(edges.count) else { return nil }
            separators = edges
        } else {
            let left = lines[0][0].bounds.minX
            let aligned = lines.allSatisfy { line in
                abs(line[0].bounds.minX - left) <= 3 && !zip(line, line.dropFirst()).contains {
                    $1.bounds.minX - $0.bounds.maxX >= gap
                }
            }
            guard aligned else { return nil }
            separators = []
        }
        let columnEdges = [frame.minX] + separators + [frame.maxX]
        var rows: [PaperTable.Row] = []
        for (index, line) in lines.enumerated() {
            var cells: [PaperTable.Cell] = []
            for (left, right) in zip(columnEdges, columnEdges.dropFirst()) {
                let members = line.filter { $0.bounds.midX >= left && $0.bounds.midX < right }
                guard !members.isEmpty else { return nil }
                cells.append(tableCell(members, span: 1, marks: marks))
            }
            rows.append(.init(cells: cells, role: index == 0 ? .header : .data,
                              bounds: line.reduce(CGRect.null) { $0.union($1.bounds) }))
        }
        return (bounds.intersection(frame.insetBy(dx: -2, dy: -2)),
                PaperTable(columnCount: columnEdges.count - 1, rows: rows))
    }
}
