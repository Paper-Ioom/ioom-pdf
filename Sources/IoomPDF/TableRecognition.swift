import CoreGraphics
import Foundation

public struct PaperTable: Codable {
    public struct TextRun: Codable {
        public let text: String
        public let isBold: Bool
        public let isUnderlined: Bool
    }

    public struct Cell: Codable {
        public let runs: [TextRun]
        public let columnSpan: Int
        public let bounds: CGRect?

        /// Omitted for ordinary cells. An anchor stores the full height
        /// in rows, and a zero marks its empty continuation below.
        public var rowSpan: Int? = nil

        public var text: String { runs.map(\.text).joined() }
    }

    public struct Row: Codable {
        public enum Role: String, Codable {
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

struct TableLine {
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
        let groupedHeader = restoreHeaderContinuations(in: &cells, grid: grid)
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
                var cell = tableCell(row[start..<end].flatMap { $0 }, span: end - start,
                                     marks: styling, lineTolerance: tolerance)
                if index < 2, end == start + 1, groupedHeader?.contains(start) == true {
                    cell.rowSpan = index == 0 ? 2 : 0
                }
                result.append(cell)
                start = end
            }
            let bounds = CGRect(x: frame.minX, y: grid.rows[index], width: frame.width,
                                height: grid.rows[index + 1] - grid.rows[index])
            let header = (index == 0 && hasHeader) || (groupedHeader != nil && index < 2)
            return PaperTable.Row(cells: result, role: header ? .header : .data, bounds: bounds)
        }
        return PaperTable(columnCount: columnCount, rows: rows)
    }

    /// A partial rule followed by a full one can divide only the grouped
    /// columns of a two-tier header. Text wrapped outside that rule belongs
    /// to the first cell, with an empty placeholder on the next row.
    private func restoreHeaderContinuations(in cells: inout [[[SpatialCharacter]]], grid: TableGrid) -> Set<Int>? {
        let columns = grid.columns
        guard cells.count >= 3, columns.count >= 4, !grid.horizontalRules.isEmpty,
              grid.horizontalRules.contains(where: {
                  abs($0.position - grid.rows[2]) < 1.5 && $0.span.lowerBound <= columns[0] + 2
                      && $0.span.upperBound >= columns.last! - 2
              }) else { return nil }
        let rules = grid.horizontalRules.filter { abs($0.position - grid.rows[1]) < 1.5 }
        guard rules.count == 1, let rule = rules.first,
              let start = columns.firstIndex(where: { abs($0 - rule.span.lowerBound) < 2 }),
              let end = columns.firstIndex(where: { abs($0 - rule.span.upperBound) < 2 }),
              end >= start + 2, end - start < columns.count - 1,
              ((start + 1)..<end).contains(where: { !grid.dividesRow(at: $0, row: 0) && grid.dividesRow(at: $0, row: 1) }),
              (start..<end).allSatisfy({ !cells[1][$0].isEmpty }) else { return nil }
        var anchors = Set<Int>()
        for column in cells[0].indices where !(start..<end).contains(column) {
            let next = cells[1][column]
            guard !cells[0][column].isEmpty || !next.isEmpty,
                  !next.contains(where: { $0.text.contains(where: \.isNumber) }) else { continue }
            if let top = next.map(\.bounds.minY).min(), let bottom = cells[0][column].map(\.bounds.maxY).max(),
               top - bottom >= bodyHeight * 0.55 { continue }
            cells[0][column].append(contentsOf: next)
            cells[1][column] = []
            anchors.insert(column)
        }
        return anchors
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
        return TableGrid(columns: grid.columns, rows: edges, verticalRules: grid.verticalRules,
                         horizontalRules: grid.horizontalRules)
    }

    /// A caption can locate an open-bottom table whose vertical rules run
    /// far past the header. Require aligned endpoints and sequential row labels
    /// before extending the grid, leaving ordinary uncaptioned detection alone.
    private func captionedGrid(_ grid: TableGrid, in bounds: CGRect, characters: [SpatialCharacter]) -> TableGrid? {
        let frame = grid.bounds
        let tolerance = max(5, bodyHeight * 0.7)
        guard abs(frame.minX - bounds.minX) <= tolerance, abs(frame.maxX - bounds.maxX) <= tolerance,
              abs(frame.minY - bounds.minY) <= tolerance else { return nil }
        if abs(frame.maxY - bounds.maxY) <= tolerance {
            guard characters.allSatisfy({ frame.contains($0.bounds.center) }) else { return nil }
            return completeGridRows(grid, characters: characters)
        }
        guard bounds.maxY - frame.maxY >= bodyHeight * 3, let vertical = grid.verticalRules else { return nil }
        let ends = vertical.filter {
            $0.span.lowerBound <= frame.maxY + 2 && abs($0.span.upperBound - bounds.maxY) <= tolerance
        }.map(\.span.upperBound)
        guard ends.count >= 3, let bottom = ends.max(), bottom - ends.min()! <= 3 else { return nil }
        let extended = TableGrid(columns: grid.columns, rows: grid.rows + [bottom], verticalRules: vertical,
                                 horizontalRules: grid.horizontalRules)
        guard characters.allSatisfy({ extended.bounds.contains($0.bounds.center) }) else { return nil }
        let completed = completeGridRows(extended, characters: characters)
        return completed.rows.filter { $0 > frame.maxY }.count >= 3 ? completed : nil
    }

    func recognizeTable(in bounds: CGRect, ink: InkMap, characters: [SpatialCharacter],
                        marks: PDFTableMarks, ruledGrids: () -> [TableGrid],
                        horizontalRules: () -> [PDFGridRules.Line] = { [] }) -> PaperTable? {
        guard !characters.isEmpty else { return nil }
        let lines = captionedTableLines(in: bounds, characters: characters)
        let columns = inferTableColumns(lines)
        // Academic tables can draw rules only between groups of columns. Repeated text gutters
        // reveal those subdivisions. A matching cell grid otherwise preserves multiline cells.
        for candidate in ruledGrids() where (columns?.centers.count ?? 0) <= candidate.columns.count - 1 {
            guard let grid = captionedGrid(candidate, in: bounds, characters: characters) else { continue }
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
        if let comparison = sparseComparisonTable(lines, inferred: count, marks: marks,
                                                  horizontalRules: horizontalRules) {
            return comparison
        }
        var rows: [PaperTable.Row] = []
        var firstDataRow = max(1, firstGridRow)
        var nextLine = 0
        if (1...6).contains(firstGridRow), count >= 3, lines.count >= firstGridRow + 2 {
            let rules = horizontalRules()
            if firstGridRow >= 2,
               let headers = groupedTableHeaders(lines.prefix(firstGridRow), centers: columns.centers,
                                                 rules: rules, marks: marks) {
                rows = headers
                nextLine = firstGridRow
            } else if let headers = pairedTableHeaders(lines, separators: columns.separators,
                                                       centers: columns.centers, rules: rules, marks: marks) {
                rows = headers
                nextLine = 2
                firstDataRow = 2
            }
        }
        for index in lines.indices.dropFirst(nextLine) {
            let line = lines[index]
            let followsHeader = index == firstDataRow && index < firstGridRow && nextLine > 0
            if index > 0, line.fragments.count == 1, let only = line.fragments.first,
               abs(only.midX - bounds.midX) < bounds.width * 0.19,
               (followsHeader && only.width > bounds.width * 0.5) ||
               !ink.horizontalRules(in: CGRect(x: bounds.minX, y: line.bounds.minY, width: bounds.width,
                                                height: line.bounds.height)).isEmpty {
                rows.append(PaperTable.Row(cells: [tableCell(line.letters, span: count, marks: marks)],
                                           role: .group, bounds: line.bounds))
                continue
            }
            let header = index < firstDataRow
            var spans: [Range<Int>] = []
            if header, index < firstGridRow, index + 1 < lines.count {
                let y = line.bounds.maxY - 0.4
                let height = lines[index + 1].bounds.minY - y + 0.5
                if height > 0.8 {
                    let window = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
                    let rules = ink.horizontalSegments(in: window)
                    spans = headerSpans(rules: rules, fragments: line.fragments, centers: columns.centers)
                }
                if spans.isEmpty, index + 2 == firstDataRow, let parent = rows.last, parent.role == .header {
                    spans = nestedHeaderPairs(line, parent: parent, children: lines[index + 1],
                                              centers: columns.centers, separators: columns.separators)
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

    /// Some papers draw only a full rule below the labels. A centered parent
    /// crossing a gutter is ambiguous on its own. Require two disjoint parents,
    /// a label in every child column and the rule below that second tier.
    /// The first dense record may be several rows later in a sparse table.
    private func pairedTableHeaders(_ lines: [TableLine], separators: [CGFloat], centers: [CGFloat],
                                    rules: [PDFGridRules.Line], marks: PDFTableMarks) -> [PaperTable.Row]? {
        guard centers.count >= 4, lines.count >= 4, lines[0].fragments.count >= 2,
              lines[1].fragments.count >= centers.count - 1,
              rules.contains(where: {
                  $0.position > lines[1].bounds.midY && $0.position < lines[2].bounds.midY
                      && $0.span.contains(centers[0]) && $0.span.contains(centers.last!)
              }) else { return nil }

        func column(_ x: CGFloat) -> Int { separators.firstIndex { x < $0 } ?? separators.count }
        var children = Array(repeating: [SpatialCharacter](), count: centers.count)
        var previous = -1
        for fragment in lines[1].fragments {
            let left = column(fragment.minX)
            guard left > previous, left == column(fragment.maxX) else { return nil }
            previous = left
        }
        for glyph in lines[1].letters { children[column(glyph.bounds.midX)].append(glyph) }
        var groups: [Range<Int>] = []
        previous = -1
        for fragment in lines[0].fragments {
            let left = column(fragment.minX), right = column(fragment.maxX)
            guard left > previous else { return nil }
            previous = right
            guard left < right else { continue }
            let middle = (centers[left] + centers[right]) / 2
            guard abs(fragment.midX - middle) < min(6, (centers[right] - centers[left]) / 3),
                  (left...right).allSatisfy({ col in
                      children[col].contains { $0.text.contains(where: \.isLetter) }
                  }) else { return nil }
            groups.append(left..<(right + 1))
        }
        guard groups.count >= 2 else { return nil }
        var parents = Array(repeating: [SpatialCharacter](), count: centers.count)
        for glyph in lines[0].letters { parents[column(glyph.bounds.midX)].append(glyph) }
        var upper: [PaperTable.Cell] = []
        var lower = children.map { tableCell($0, span: 1, marks: marks) }
        var col = 0
        while col < centers.count {
            let span = groups.first(where: { $0.lowerBound == col }) ?? col..<(col + 1)
            let letters = Array(parents[span].joined())
            var cell = tableCell(letters, span: span.count, marks: marks)
            if span.count == 1 && !letters.isEmpty && children[col].isEmpty {
                cell.rowSpan = 2
                lower[col].rowSpan = 0
            }
            upper.append(cell)
            col = span.upperBound
        }
        return [.init(cells: upper, role: .header, bounds: lines[0].bounds),
                .init(cells: lower, role: .header, bounds: lines[1].bounds)]
    }

    /// Short horizontal rules between header levels identify sibling groups
    /// even on a shaded background. The data columns supply the leaf centers.
    private func groupedTableHeaders(_ lines: ArraySlice<TableLine>, centers: [CGFloat],
                                     rules: [PDFGridRules.Line], marks: PDFTableMarks) -> [PaperTable.Row]? {
        let first = lines.first!, last = lines.last!
        let partial = rules.filter {
            $0.position > first.bounds.midY && $0.position < last.bounds.midY
                && $0.span.upperBound >= centers[0] && $0.span.lowerBound <= centers.last!
        }.sorted { $0.span.lowerBound < $1.span.lowerBound }
        guard let rule = partial.first, partial.allSatisfy({ abs($0.position - rule.position) < 1.5 })
        else { return nil }
        var groups: [Range<Int>] = []
        for part in partial {
            let covered = centers.indices.filter { part.span.contains(centers[$0]) }
            guard covered.count >= 2, let start = covered.first, let end = covered.last,
                  groups.isEmpty || groups.last!.upperBound == start else { return nil }
            groups.append(start..<(end + 1))
        }
        let range = groups.first!.lowerBound..<groups.last!.upperBound
        // An optional stub and trailing column can span all header levels.
        guard range.lowerBound <= 1, centers.count - range.upperBound <= 1,
              range.count < centers.count || groups.count > 1 else { return nil }
        let left = rule.span.lowerBound - 1, right = partial.last!.span.upperBound + 1
        var leading: [SpatialCharacter] = [], trailing: [SpatialCharacter] = []
        var tiers: [TableLine] = []
        for line in lines {
            var inner: [SpatialCharacter] = []
            for glyph in line.letters {
                if glyph.bounds.midX < left { leading.append(glyph) }
                else if glyph.bounds.midX > right { trailing.append(glyph) }
                else { inner.append(glyph) }
            }
            if !inner.isEmpty {
                let fragments = line.fragments.filter { left <= $0.midX && $0.midX <= right }
                tiers.append(TableLine(bounds: line.bounds, letters: inner, fragments: fragments))
            }
        }
        guard (2...3).contains(tiers.count), (range.lowerBound == 0) == leading.isEmpty,
              (range.upperBound == centers.count) == trailing.isEmpty,
              tiers[tiers.count - 2].bounds.midY < rule.position, tiers.last!.bounds.midY > rule.position
        else { return nil }

        var headers: [PaperTable.Row] = []
        func outside(_ letters: [SpatialCharacter]) -> PaperTable.Cell {
            var cell = tableCell(headers.isEmpty ? letters : [], span: 1, marks: marks,
                                 lineTolerance: min(3.5, bodyHeight * 0.35))
            cell.rowSpan = headers.isEmpty ? tiers.count : 0
            return cell
        }
        for (i, tier) in tiers.enumerated() {
            let leaf = i == tiers.count - 1
            let spans = leaf ? range.map { $0..<($0 + 1) } : (i == tiers.count - 2 ? groups : [range])
            var cells: [PaperTable.Cell] = []
            if !leading.isEmpty { cells.append(outside(leading)) }
            var start = 0
            for (j, span) in spans.enumerated() {
                let end = span.upperBound
                let boundary: CGFloat
                if end == range.upperBound { boundary = right }
                else if leaf, tier.fragments.count == spans.count {
                    boundary = (tier.fragments[j].maxX + tier.fragments[j + 1].minX) / 2
                } else if leaf { boundary = (centers[end - 1] + centers[end]) / 2 }
                else { boundary = (partial[j].span.upperBound + partial[j + 1].span.lowerBound) / 2 }
                var stop = start
                while stop < tier.letters.count, tier.letters[stop].bounds.midX <= boundary { stop += 1 }
                guard stop > start else { return nil }
                let a = tier.letters[start].bounds.minX, b = tier.letters[stop - 1].bounds.maxX
                // Never cut a word in two or promote unrelated side text to
                // a group label. A leaf must be centered on its data column.
                let center = leaf ? centers[span.lowerBound] : (i == tiers.count - 2
                    ? (partial[j].span.lowerBound + partial[j].span.upperBound) / 2 : (left + right) / 2)
                guard abs((a + b) / 2 - center) <= max(4, tier.bounds.height * 0.75),
                      start == 0 || a - tier.letters[start - 1].bounds.maxX > 1 else { return nil }
                cells.append(tableCell(Array(tier.letters[start..<stop]), span: span.count, marks: marks))
                start = stop
            }
            if !trailing.isEmpty { cells.append(outside(trailing)) }
            headers.append(.init(cells: cells, role: .header, bounds: tier.bounds))
        }
        return headers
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
        let centers = bands.map(\.midY)
        for glyph in characters {
            let midY = glyph.bounds.midY
            // Bands are ordered. Keep the upper row when a glyph is equidistant.
            var index = 0, end = centers.count - 1
            while index < end {
                let mid = (index + end) / 2
                if abs(centers[mid] - midY) <= abs(centers[mid + 1] - midY) {
                    end = mid
                } else {
                    index = mid + 1
                }
            }
            guard abs(centers[index] - midY) < max(3, bands[index].height * 0.75) else { continue }
            lines[index].letters.append(glyph)
        }
        lines.removeAll { $0.letters.isEmpty }
        guard lines.count >= 3 else { return [] }

        let cellGap = min(7, max(3.6, textHeight * 0.68))
        for index in lines.indices {
            lines[index].letters.sort { $0.bounds.minX < $1.bounds.minX }
            restoreColumnGaps(&lines[index].letters)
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

    /// PDFKit may assign the entire inter-column space to two adjacent
    /// character selections. Recover that gap only for a pair of unusually
    /// wide single glyphs whose selection edges meet.
    private func restoreColumnGaps(_ letters: inout [SpatialCharacter]) {
        for i in letters.indices.dropFirst() {
            let left = letters[i - 1], right = letters[i]
            let a = left.bounds, b = right.bounds
            let height = max(a.height, b.height)
            guard min(a.width, b.width) > height, a.width + b.width > height * 2.6,
                  abs(a.maxX - b.minX) < 0.5, left.text.count == 1, right.text.count == 1 else { continue }
            let width = height * 0.85
            letters[i - 1] = SpatialCharacter(text: left.text, bounds: CGRect(x: a.minX, y: a.minY, width: width,
                                                                              height: a.height),
                                               followsSpace: left.followsSpace, offset: left.offset)
            letters[i] = SpatialCharacter(text: right.text, bounds: CGRect(x: b.maxX - width, y: b.minY, width: width,
                                                                           height: b.height),
                                           followsSpace: right.followsSpace, offset: right.offset)
        }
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
                guard let x = columnSeparator(gaps, support: support) else { break }
                separators.append(x)
            }
            if separators.count == count - 1, zip(separators, separators.dropFirst()).allSatisfy({ $1 - $0 > 4 }) {
                return (separators, (0..<count).map { index in median(similar.map { $0.fragments[index].midX }) })
            }
        }
        return nil
    }

    /// The tightest shared gap at a peak runs from the latest start to the
    /// earliest active end. Keep the leftmost peak, including touching edges.
    private func columnSeparator(_ gaps: [ClosedRange<CGFloat>], support: Int) -> CGFloat? {
        guard let left = gaps.lazy.map(\.lowerBound).max(), let right = gaps.lazy.map(\.upperBound).min()
        else { return nil }
        if left <= right { return (left + right) / 2 }
        let ends = gaps.map(\.upperBound).sorted()
        var expired = 0, peak = 0
        var separator: CGFloat?
        for (index, start) in gaps.map(\.lowerBound).sorted().enumerated() {
            while ends[expired] < start { expired += 1 }
            let active = index + 1 - expired
            if active > peak {
                peak = active
                separator = (start + ends[expired]) / 2
            }
        }
        return peak >= support ? separator : nil
    }

    /// A subgroup may lack its own underline. Keep a word straddling
    /// a gutter together only when two centered child labels below it
    /// belong to the same verified parent above it.
    private func nestedHeaderPairs(_ line: TableLine, parent: PaperTable.Row, children: TableLine,
                                   centers: [CGFloat], separators: [CGFloat]) -> [Range<Int>] {
        var first = 0
        var spans: [Range<Int>] = []
        for cell in parent.cells {
            let end = first + cell.columnSpan
            defer { first = end }
            guard cell.columnSpan >= 2, !cell.text.isEmpty else { continue }
            for i in first..<(end - 1) {
                let left = i > 0 ? separators[i - 1] : -CGFloat.infinity
                let right = i + 1 < separators.count ? separators[i + 1] : CGFloat.infinity
                let middle = (centers[i] + centers[i + 1]) / 2
                let labels = line.fragments.filter { $0.minX < right && $0.maxX > left }
                guard labels.count == 1, let label = labels.first,
                      label.minX > left, label.maxX < right,
                      label.minX < separators[i], label.maxX > separators[i],
                      abs(label.midX - middle) < 4,
                      line.letters.contains(where: { label.contains($0.bounds.center) && $0.text.contains(where: \.isLetter) })
                else { continue }
                let lower = children.fragments.filter { $0.minX < right && $0.maxX > left }
                guard lower.count == 2, lower[0].maxX <= separators[i] + 1, lower[1].minX >= separators[i] - 1,
                      abs(lower[0].midX - centers[i]) < 4, abs(lower[1].midX - centers[i + 1]) < 4 else { continue }
                spans.append(i..<(i + 2))
            }
        }
        return spans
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
