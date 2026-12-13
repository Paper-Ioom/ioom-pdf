import CoreGraphics
import Foundation

public struct PaperTable: Encodable {
    public struct TextRun: Encodable {
        public let text: String
        public let isBold: Bool
        public let isUnderlined: Bool
    }

    public struct Cell: Encodable {
        public let runs: [TextRun]
        public let columnSpan: Int
        public let bounds: CGRect?

        public var text: String { runs.map(\.text).joined() }
    }

    public struct Row: Encodable {
        public enum Role: String, Encodable {
            case header, group, data
        }

        public let cells: [Cell]
        public let role: Role
        public let bounds: CGRect
    }

    public let columnCount: Int
    public let rows: [Row]

    var rectangularRows: [[String]] {
        rows.map { row in
            row.cells.flatMap { [$0.text] + Array(repeating: "", count: $0.columnSpan - 1) }
        }
    }
}

private struct TableLine {
    let bounds: CGRect
    var letters: [SpatialCharacter]
    var fragments: [CGRect] = []
}

extension PageLayout {
    func recognizeTable(on candidate: TableGrid, characters: [SpatialCharacter],
                        marks: () -> PDFTableMarks) -> PaperTable? {
        recognizeCells(on: completeGridRows(candidate, characters: characters), characters: characters, marks: marks)
    }

    private func recognizeCells(on grid: TableGrid, characters: [SpatialCharacter],
                                marks: () -> PDFTableMarks) -> PaperTable? {
        let rowCount = grid.rows.count - 1
        let columnCount = grid.columns.count - 1
        let frame = grid.bounds
        let emptyRow = Array(repeating: [SpatialCharacter](), count: columnCount)
        var cells = Array(repeating: emptyRow, count: rowCount)
        for glyph in characters {
            let point = glyph.bounds.center
            guard frame.contains(point),
                  let rowEnd = grid.rows.firstIndex(where: { $0 > point.y }),
                  let columnEnd = grid.columns.firstIndex(where: { $0 > point.x }) else { continue }
            cells[rowEnd - 1][columnEnd - 1].append(glyph)
        }
        let populated = cells.map { $0.filter { !$0.isEmpty }.count }
        let fullRows = populated.filter { $0 >= 2 }.count
        // A ruled worksheet can have blank data cells below an otherwise complete header.
        let sparseGrid = grid.verticalRules != nil && fullRows >= 1
            && populated.filter { $0 > 0 }.count >= max(3, (rowCount + 1) / 2)
        if columnCount == 1 {
            let boxes = cells.compactMap { row -> CGRect? in
                let box = row[0].reduce(CGRect.null) { $0.union($1.bounds) }
                return box.isNull ? nil : box
            }
            guard grid.verticalRules != nil, rowCount >= 4, boxes.count * 4 >= rowCount * 3 else { return nil }
            let allowance = max(3, bodyHeight * 0.6)
            let aligned = [\CGRect.minX, \CGRect.midX, \CGRect.maxX].contains { edge in
                let anchor = median(boxes.map { $0[keyPath: edge] })
                return boxes.filter { abs($0[keyPath: edge] - anchor) <= allowance }.count * 4 >= boxes.count * 3
            }
            guard aligned else { return nil }
        } else if fullRows < 2 && !sparseGrid {
            return nil
        }
        let styling = marks()
        let first = cells[0].flatMap { $0 }
        let hasHeader = first.filter(styling.bold).count > first.count / 2
        let tolerance = min(3.5, bodyHeight * 0.35)
        let rows = cells.enumerated().map { index, row in
            var result: [PaperTable.Cell] = []
            var start = 0
            for end in 1...columnCount where end == columnCount || grid.dividesRow(at: end, row: index)
                || gapBetweenCells(row[end - 1], row[end]) >= 8 {
                result.append(tableCell(row[start..<end].flatMap { $0 }, span: end - start,
                                        marks: styling, lineTolerance: tolerance))
                start = end
            }
            let bounds = CGRect(x: frame.minX, y: grid.rows[index], width: frame.width,
                                height: grid.rows[index + 1] - grid.rows[index])
            return PaperTable.Row(cells: result, role: index == 0 && hasHeader ? .header : .data, bounds: bounds)
        }
        return PaperTable(columnCount: columnCount, rows: rows)
    }

    private func gapBetweenCells(_ left: [SpatialCharacter], _ right: [SpatialCharacter]) -> CGFloat {
        guard let last = left.map(\.bounds.maxX).max(), let first = right.map(\.bounds.minX).min() else { return 0 }
        return first - last
    }

    private func completeGridRows(_ grid: TableGrid, characters: [SpatialCharacter]) -> TableGrid {
        guard grid.verticalRules != nil else { return grid }
        let firstColumn = grid.columns[0]..<grid.columns[1]
        let labels = characters.filter { firstColumn.contains($0.bounds.midX) }
        var edges = [grid.rows[0]]
        for (top, bottom) in zip(grid.rows, grid.rows.dropFirst()) {
            if bottom - top >= bodyHeight * 3 {
                let lines = tableBaselines(labels.filter { (top..<bottom).contains($0.bounds.midY) },
                                           tolerance: min(3.5, bodyHeight * 0.35), bounds: \.bounds)
                // Sequential row numbers distinguish missing horizontal rules from wrapped cell text.
                let numbers = lines.compactMap { Int(spatialText($0.sorted { $0.bounds.minX < $1.bounds.minX })) }
                if lines.count >= 3, numbers.count == lines.count,
                   zip(numbers, numbers.dropFirst()).allSatisfy({ $0 >= 0 && $0 < 10_000 && $1 == $0 + 1 }) {
                    let centers = lines.map { $0[0].bounds.midY }
                    edges += zip(centers, centers.dropFirst()).map { ($0 + $1) / 2 }
                }
            }
            edges.append(bottom)
        }
        guard edges.count <= 161 else { return grid }
        return TableGrid(columns: grid.columns, rows: edges, verticalRules: grid.verticalRules)
    }

    func recognizeTable(in bounds: CGRect, ink: InkMap, characters: [SpatialCharacter],
                        marks: PDFTableMarks, ruledGrids: () -> [TableGrid]) -> PaperTable? {
        guard !characters.isEmpty else { return nil }
        let lines = captionedTableLines(in: bounds, characters: characters)
        let columns = inferTableColumns(lines)
        // Academic tables can draw rules only between groups of columns. Repeated text gutters
        // reveal those subdivisions. A matching cell grid otherwise preserves multiline cells.
        if let candidate = ruledGrids().first(where: {
            let frame = $0.bounds
            let tolerance = max(5, bodyHeight * 0.7)
            return abs(frame.minX - bounds.minX) <= tolerance && abs(frame.maxX - bounds.maxX) <= tolerance
                && abs(frame.minY - bounds.minY) <= tolerance && abs(frame.maxY - bounds.maxY) <= tolerance
                && characters.allSatisfy { frame.contains($0.bounds.center) }
        }), (columns?.centers.count ?? 0) <= candidate.columns.count - 1 {
            let grid = completeGridRows(candidate, characters: characters)
            if (columns?.centers.count != grid.columns.count - 1 || !hasMultipleRecords(in: grid, lines: lines)),
               let table = recognizeCells(on: grid, characters: characters, marks: { marks }) {
                return table
            }
        }
        guard let columns,
              let firstGridRow = lines.firstIndex(where: { $0.fragments.count == columns.centers.count }) else {
            return worksheet(lines, in: bounds, ink: ink, marks: marks)
        }
        let count = columns.centers.count
        var rows: [PaperTable.Row] = []
        for index in lines.indices {
            let line = lines[index]
            if index > 0, line.fragments.count == 1, let only = line.fragments.first,
               abs(only.midX - bounds.midX) < bounds.width * 0.19,
               !ink.horizontalRules(in: CGRect(x: bounds.minX, y: line.bounds.minY, width: bounds.width,
                                                height: line.bounds.height)).isEmpty {
                rows.append(PaperTable.Row(cells: [tableCell(line.letters, span: count, marks: marks)],
                                           role: .group, bounds: line.bounds))
                continue
            }
            let header = index < max(1, firstGridRow)
            var spans: [Range<Int>] = []
            if index < firstGridRow, index + 1 < lines.count {
                let y = line.bounds.maxY - 0.4
                let height = lines[index + 1].bounds.minY - y + 0.5
                if height > 0.8 {
                    let window = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
                    let rules = ink.horizontalSegments(in: window)
                    spans = headerSpans(rules: rules, fragments: line.fragments, centers: columns.centers)
                }
            }
            let role: PaperTable.Row.Role = header || !spans.isEmpty ? .header : .data
            var cells: [PaperTable.Cell] = []
            var col = 0
            while col < count {
                let span = spans.first(where: { $0.lowerBound == col }) ?? col..<(col + 1)
                let minX = col == 0 ? bounds.minX - 1 : columns.separators[col - 1]
                let maxX = span.upperBound == count ? bounds.maxX + 1 : columns.separators[span.upperBound - 1]
                let members = line.letters.filter { minX <= $0.bounds.midX && $0.bounds.midX < maxX }
                cells.append(tableCell(members, span: span.count, marks: marks))
                col = span.upperBound
            }
            rows.append(PaperTable.Row(cells: cells, role: role, bounds: line.bounds))
        }
        guard rows.filter({ $0.role == .data }).count >= 2 else { return nil }
        return PaperTable(columnCount: count, rows: rows)
    }

    /// A horizontal rule may separate groups of records. Two complete lines in one band, with
    /// individual numbers in the same column, distinguish that case from a wrapped label.
    private func hasMultipleRecords(in grid: TableGrid, lines: [TableLine]) -> Bool {
        guard lines.count > grid.rows.count - 1 else { return false }
        var numericColumns: [Int: Set<Int>] = [:]
        for line in lines where line.fragments.count == grid.columns.count - 1 {
            guard let bottom = grid.rows.firstIndex(where: { $0 > line.bounds.midY }), bottom >= 2,
                  line.fragments.enumerated().allSatisfy({ column, box in
                      box.minX >= grid.columns[column] - 1 && box.maxX <= grid.columns[column + 1] + 1
                  }) else { continue }
            for (column, box) in line.fragments.enumerated() {
                let value = spatialText(line.letters.filter { box.contains($0.bounds.center) })
                let number = value.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "−", with: "-")
                let magnitude = number.hasSuffix("%") ? number.dropLast() : number[...]
                if Double(magnitude)?.isFinite == true, !numericColumns[bottom, default: []].insert(column).inserted {
                    return true
                }
            }
        }
        return false
    }

    private func captionedTableLines(in bounds: CGRect, characters: [SpatialCharacter]) -> [TableLine] {
        let fragments = sourceLines.filter { bounds.contains($0.bounds.center) }.map(\.bounds)
            .sorted { $0.midY < $1.midY }
        guard !fragments.isEmpty else { return [] }
        let textHeight = median(fragments.map(\.height))
        let rowTolerance = max(1.8, textHeight * 0.36)
        var bands: [CGRect] = []
        for fragment in fragments {
            if let last = bands.last, fragment.midY - last.midY < rowTolerance {
                bands[bands.count - 1] = last.union(fragment)
            } else {
                bands.append(fragment)
            }
        }
        guard (3...160).contains(bands.count) else { return [] }
        var lines = bands.map { TableLine(bounds: $0, letters: []) }
        for glyph in characters {
            let midY = glyph.bounds.midY
            guard let index = bands.indices.min(by: { abs(bands[$0].midY - midY) < abs(bands[$1].midY - midY) }),
                  abs(bands[index].midY - midY) < max(3, bands[index].height * 0.75) else { continue }
            lines[index].letters.append(glyph)
        }
        lines.removeAll { $0.letters.isEmpty }
        guard lines.count >= 3 else { return [] }

        let cellGap = min(7, max(3.6, textHeight * 0.68))
        for index in lines.indices {
            lines[index].letters.sort { $0.bounds.minX < $1.bounds.minX }
            for glyph in lines[index].letters {
                if let previous = lines[index].fragments.last, glyph.bounds.minX - previous.maxX < cellGap {
                    let last = lines[index].fragments.count - 1
                    lines[index].fragments[last] = previous.union(glyph.bounds)
                } else {
                    lines[index].fragments.append(glyph.bounds)
                }
            }
        }
        return lines
    }

    /// A blank worksheet can have column names and row labels as its only printed text.
    private func worksheet(_ lines: [TableLine], in bounds: CGRect, ink: InkMap,
                           marks: PDFTableMarks) -> PaperTable? {
        guard lines.count >= 4, let header = lines.first, (2...12).contains(header.fragments.count),
              let label = header.fragments.first, let last = lines.last else { return nil }
        let spacing = zip(lines, lines.dropFirst()).map { $1.bounds.midY - $0.bounds.midY }
        let step = median(spacing)
        guard spacing.allSatisfy({ abs($0 - step) <= max(2, step * 0.22) }),
              lines.dropFirst().allSatisfy({ line in
                  line.fragments.count == 1 && abs(line.bounds.minX - label.minX) <= 3.5
                      && line.bounds.maxX < header.fragments[1].minX - 2
              }) else { return nil }
        let rules = ink.horizontalRules(in: bounds)
        guard let top = rules.first, let bottom = rules.last, top < header.bounds.midY,
              header.bounds.minY - top < step, bottom > last.bounds.midY, bottom - last.bounds.maxY < step
        else { return nil }
        let empty = tableCell([], span: 1, marks: marks)
        let names = header.fragments.map { box in
            tableCell(header.letters.filter { box.contains($0.bounds.center) }, span: 1, marks: marks)
        }
        let headerRow = PaperTable.Row(cells: names, role: .header, bounds: header.bounds)
        let blanks = Array(repeating: empty, count: names.count - 1)
        let data = lines.dropFirst().map { line in
            PaperTable.Row(cells: [tableCell(line.letters, span: 1, marks: marks)] + blanks,
                           role: .data, bounds: line.bounds)
        }
        return PaperTable(columnCount: names.count, rows: [headerRow] + data)
    }

    private func inferTableColumns(_ lines: [TableLine]) -> (separators: [CGFloat], centers: [CGFloat])? {
        let counts = Dictionary(grouping: lines, by: { $0.fragments.count })
        let candidates = counts.filter { (2...32).contains($0.key) && $0.value.count >= 2 }
            .sorted { $0.value.count == $1.value.count ? $0.key > $1.key : $0.value.count > $1.value.count }
        for (count, similar) in candidates {
            let support = Int(ceil(Double(similar.count) * 0.66))
            var separators: [CGFloat] = []
            for index in 0..<(count - 1) {
                let gaps = similar.map { $0.fragments[index].maxX...$0.fragments[index + 1].minX }
                let edges = gaps.flatMap { [$0.lowerBound, $0.upperBound] }.sorted()
                let positions = zip(edges, edges.dropFirst()).map { ($0 + $1) / 2 }
                let best = positions.max { left, right in
                    gaps.filter { $0.contains(left) }.count < gaps.filter { $0.contains(right) }.count
                }
                guard let best else { break }
                let agreeing = gaps.filter { $0.contains(best) }
                guard agreeing.count >= support, let left = agreeing.map(\.lowerBound).max(),
                      let right = agreeing.map(\.upperBound).min() else { break }
                separators.append((left + right) / 2)
            }
            if separators.count == count - 1, zip(separators, separators.dropFirst()).allSatisfy({ $1 - $0 > 4 }) {
                return (separators, (0..<count).map { index in median(similar.map { $0.fragments[index].midX }) })
            }
        }
        return nil
    }

    private func headerSpans(rules: [CGRect], fragments: [CGRect], centers: [CGFloat]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for rule in rules.sorted(by: { $0.width > $1.width }) {
            let candidates = centers.indices.filter { rule.minX - 1 <= centers[$0] && centers[$0] <= rule.maxX + 1 }
            guard candidates.count >= 2, let first = candidates.first, let last = candidates.last,
                  fragments.filter({ rule.minX - 2 <= $0.midX && $0.midX <= rule.maxX + 2 }).count == 1,
                  !result.contains(where: { $0.overlaps(first..<(last + 1)) }) else { continue }
            result.append(first..<(last + 1))
        }
        return result
    }

    func tableCell(_ letters: [SpatialCharacter], span: Int, marks: PDFTableMarks,
                   lineTolerance: CGFloat? = nil) -> PaperTable.Cell {
        let bounds = letters.reduce(CGRect.null) { $0.union($1.bounds) }
        let underlines = marks.underlines(in: bounds)
        let chunks: [(text: String, glyph: SpatialCharacter)]
        if let lineTolerance {
            chunks = tableBaselines(letters, tolerance: lineTolerance, bounds: \.bounds).enumerated().flatMap { index, row in
                var line = spatialChunks(row.sorted { $0.bounds.minX < $1.bounds.minX })
                if index > 0 { line[0].text = " " + line[0].text }
                return line
            }
        } else {
            chunks = spatialChunks(letters)
        }
        var runs: [PaperTable.TextRun] = []
        for (text, glyph) in chunks {
            let bold = marks.bold(glyph)
            let underlined = marks.underlined(glyph, by: underlines)
            if let last = runs.last, last.isBold == bold, last.isUnderlined == underlined {
                runs[runs.count - 1] = .init(text: last.text + text, isBold: bold, isUnderlined: underlined)
            } else {
                runs.append(.init(text: text, isBold: bold, isUnderlined: underlined))
            }
        }
        return PaperTable.Cell(runs: runs, columnSpan: span, bounds: bounds.isNull ? nil : bounds)
    }

    private func median(_ values: [CGFloat]) -> CGFloat {
        values.sorted()[values.count / 2]
    }
}
