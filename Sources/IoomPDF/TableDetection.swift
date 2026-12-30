import CoreGraphics
import Foundation

struct TableGrid {
    let columns: [CGFloat]
    let rows: [CGFloat]
    /// Nil for a grid inferred from text alignment. Those column breaks apply to every row.
    let verticalRules: [PDFGridRules.Line]?
    var horizontalRules: [PDFGridRules.Line] = []

    var bounds: CGRect {
        CGRect(x: columns[0], y: rows[0], width: columns.last! - columns[0], height: rows.last! - rows[0])
    }

    func dividesRow(at column: Int, row: Int) -> Bool {
        guard let verticalRules else { return true }
        let x = columns[column]
        let middle = (rows[row] + rows[row + 1]) / 2
        return verticalRules.contains { abs($0.position - x) <= 1.5 && $0.span.contains(middle) }
    }

    static func ruled(from rules: PDFGridRules) -> [TableGrid] {
        let horizontal = rules.horizontal.filter { $0.span.upperBound - $0.span.lowerBound >= 16 }
        let vertical = rules.vertical
        guard (2...256).contains(horizontal.count), (2...256).contains(vertical.count) else { return [] }

        var connections = RuleConnections(count: horizontal.count + vertical.count)
        var hits: [Int] = []
        for (i, h) in horizontal.enumerated() {
            let crossings = vertical.indices.filter { j in
                let v = vertical[j]
                return v.position >= h.span.lowerBound - 1.8 && v.position <= h.span.upperBound + 1.8
                    && h.position >= v.span.lowerBound - 6 && h.position <= v.span.upperBound + 6
            }
            guard crossings.count >= 2 else { continue }
            hits.append(i)
            for j in crossings { connections.join(i, horizontal.count + j) }
        }

        var groups: [Int: [PDFGridRules.Line]] = [:]
        for i in hits { groups[connections.root(i), default: []].append(horizontal[i]) }
        var separators: [Int: [PDFGridRules.Line]] = [:]
        for (j, v) in vertical.enumerated() { separators[connections.root(horizontal.count + j), default: []].append(v) }
        return groups.compactMap { key, rules -> TableGrid? in
            guard let dividers = separators[key], dividers.count >= 2 else { return nil }
            let left = rules.map(\.span.lowerBound).min()!, right = rules.map(\.span.upperBound).max()!
            guard right - left >= 35 else { return nil }
            let ys = rowEdges(rules, dividers: dividers)
            let xs = separated([left, right] + dividers.map(\.position), minimumGap: 5)
            guard (2...33).contains(xs.count), (3...161).contains(ys.count), ys.last! - ys[0] >= 14 else { return nil }
            if xs.count == 2 {
                // A single-column table needs repeated closed bands. Decorative
                // boxes and disconnected rules alone are insufficient.
                let sides = dividers.filter { $0.span.lowerBound <= ys[0] + 2 && $0.span.upperBound >= ys.last! - 2 }
                guard ys.count >= 5, xs.allSatisfy({ x in sides.contains { abs($0.position - x) <= 2 } }),
                      rules.allSatisfy({ abs($0.span.lowerBound - xs[0]) <= 2
                                         && abs($0.span.upperBound - xs[1]) <= 2 }) else { return nil }
            }
            return TableGrid(columns: xs, rows: ys, verticalRules: dividers, horizontalRules: rules)
        }.sorted {
            if $0.bounds.minY == $1.bounds.minY { return $0.bounds.minX < $1.bounds.minX }
            return $0.bounds.minY < $1.bounds.minY
        }
    }

    private static func rowEdges(_ rules: [PDFGridRules.Line], dividers: [PDFGridRules.Line]) -> [CGFloat] {
        var positions = separated(rules.map(\.position), minimumGap: 4)
        let top = positions[0], bottom = positions.last!
        let topReach = min(160, max(75, ((positions.dropFirst().first ?? top) - top) * 1.5))
        let bottomReach = min(160, max(75, (bottom - (positions.dropLast().last ?? bottom)) * 1.5))
        let starts = dividers.map(\.span.lowerBound).filter { (5...topReach).contains(top - $0) }.sorted()
        let ends = dividers.map(\.span.upperBound).filter { (5...bottomReach).contains($0 - bottom) }.sorted(by: >)
        // Two aligned divider endpoints can mark an outer edge even where there is no horizontal stroke.
        if let pair = zip(starts, starts.dropFirst()).first(where: { $1 - $0 <= (top - $0 > 75 ? 4 : 3) }) {
            positions.append((pair.0 + pair.1) / 2)
        }
        if let pair = zip(ends, ends.dropFirst()).first(where: { $0 - $1 <= ($0 - bottom > 75 ? 4 : 3) }) {
            positions.append((pair.0 + pair.1) / 2)
        }
        return separated(positions, minimumGap: 4)
    }

    private static func separated(_ positions: [CGFloat], minimumGap: CGFloat) -> [CGFloat] {
        var result: [CGFloat] = []
        for position in positions.sorted() {
            if let last = result.last, position - last < minimumGap { continue }
            result.append(position)
        }
        return result
    }
}

private struct RuleConnections {
    private var parent: [Int]

    init(count: Int) { parent = Array(0..<count) }

    mutating func root(_ index: Int) -> Int {
        var node = index
        while parent[node] != node {
            parent[node] = parent[parent[node]]
            node = parent[node]
        }
        return node
    }

    mutating func join(_ first: Int, _ second: Int) {
        let head = root(first)
        let tail = root(second)
        parent[tail] = head
    }
}

extension PageLayout {
    static func isContentsHeading(_ text: String) -> Bool {
        switch text.lowercased() {
        case "contents", "table of contents", "目录", "目 录", "sommaire", "inhaltsverzeichnis": return true
        default: return false
        }
    }

    /// Uses the existing line boxes to limit where character boxes are requested.
    func alignedTableWindows(excluding occupied: [CGRect]) -> [CGRect] {
        guard !sourceLines.contains(where: {
            $0.bounds.minY < size.height * 0.25 && Self.isContentsHeading($0.text)
        }) else { return [] }
        let unused = sourceLines.compactMap { line -> (bounds: CGRect, short: Bool, wide: Bool)? in
            let y = line.bounds.midY
            guard topLimit <= y, y <= bottomLimit, !occupied.contains(where: { $0.contains(line.bounds.center) })
            else { return nil }
            // A line participates in both the full-page and column passes. Classify its text once.
            let length = line.text.count
            let short = length <= 44
            let spaced = short && line.bounds.width >= CGFloat(length + 8) * line.bounds.height * 0.62
            guard spaced || line.text.contains(where: \.isNumber) else { return (line.bounds, short, false) }
            let words = line.text.split(whereSeparator: \.isWhitespace)
            let candidate = (words.count <= 8 && spaced)
                || (words.count <= 20 && words.lazy.filter(isTableValue).prefix(2).count == 2)
            let wide = candidate && !line.text.contains(where: { "=∑∏∫√≈≤≥≠".contains($0) })
            return (line.bounds, short, wide)
        }
        let tolerance = min(3.5, bodyHeight * 0.35)
        let columnGap = max(10, min(15, bodyHeight * 0.95))
        let scopes = split == nil ? [unused] : [unused] + columns.indices.map { i in
            unused.filter { column(for: $0.bounds) == i }
        }
        var windows: [CGRect] = []
        for scope in scopes where scope.count >= 3 {
            let rows = tableBaselines(scope, tolerance: tolerance, bounds: \.bounds)
            var run: [CGRect] = []
            func finishRun() {
                defer { run.removeAll(keepingCapacity: true) }
                guard run.count >= 3 else { return }
                let area = run.reduce(CGRect.null) { $0.union($1) }
                windows.append(CGRect(x: area.minX - 4, y: max(topLimit, area.minY - bodyHeight * 1.9),
                                      width: area.width + min(65, size.width * 0.12), height: area.maxY + 2
                                        - max(topLimit, area.minY - bodyHeight * 1.9)))
            }
            for row in rows {
                let frame = row.reduce(CGRect.null) { $0.union($1.bounds) }
                let hasWideText = row.contains(where: \.wide)
                let parts = row.sorted { $0.bounds.minX < $1.bounds.minX }
                let hasFragments = parts.allSatisfy(\.short)
                    && zip(parts, parts.dropFirst()).contains { $1.bounds.minX - $0.bounds.maxX >= columnGap }
                guard frame.width >= 50, hasWideText || hasFragments else { finishRun(); continue }
                if let first = run.first, let last = run.last,
                   abs(frame.minX - first.minX) > max(9, bodyHeight)
                    || abs(frame.maxX - first.maxX) > max(19, bodyHeight * 1.7)
                    || frame.midY - last.midY > max(31, bodyHeight * 2.65) {
                    finishRun()
                }
                run.append(frame)
            }
            finishRun()
        }
        let page = CGRect(origin: .zero, size: size)
        return windows.prefix(12).map { $0.intersection(page) }
    }

    func alignedTableGrids(in glyphs: [SpatialCharacter]) -> [TableGrid] {
        let tolerance = min(3.5, bodyHeight * 0.38)
        let gap = max(9, min(14, bodyHeight * 0.95))
        let rows = tableBaselines(glyphs, tolerance: tolerance, bounds: \.bounds)
        var results: [TableGrid] = []
        var run: [AlignedTableRow] = []

        func finishRun() {
            defer { run.removeAll(keepingCapacity: true) }
            guard let first = run.first, run.count >= 3 else { return }
            // A contents continuation can retain its page numbers after the heading is gone.
            guard run.filter(\.sectionWithPageNumber).count * 2 < run.count else { return }
            let valueRows = run.filter(\.containsValues).count
            guard valueRows >= 2 || (run.count >= 4 && run.allSatisfy(\.compact)) else { return }
            let columns = first.cells.count
            if first.containsValues, first.baseline > 0,
               let header = alignedTableHeader(rows[first.baseline - 1], above: first),
               !results.contains(where: { $0.bounds.intersects(header.bounds) }),
               (1..<columns).allSatisfy({ column in
                   let left = max(header.cells[column - 1].maxX, columnBounds(column - 1).maxX)
                   let right = min(header.cells[column].minX, columnBounds(column).minX)
                   return right - left >= 3
               }) {
                run.insert(header, at: 0)
            }
            let minimumGap: CGFloat = run[0].baseline == first.baseline ? 5 : 3
            var x = [max(0, run.map { $0.bounds.minX }.min()! - 1)]
            for c in 1..<columns {
                let left = columnBounds(c - 1).maxX
                let right = columnBounds(c).minX
                guard right - left >= minimumGap else { return }
                x.append((left + right) / 2)
            }
            x.append(min(size.width, run.map { $0.bounds.maxX }.max()! + 1))
            var y = [max(0, run[0].bounds.minY - 1)]
            y += zip(run, run.dropFirst()).map { ($0.bounds.midY + $1.bounds.midY) / 2 }
            y.append(min(size.height, run.last!.bounds.maxY + 1))
            results.append(TableGrid(columns: x, rows: y, verticalRules: nil))
        }

        func columnBounds(_ index: Int) -> CGRect {
            run.reduce(CGRect.null) { $0.union($1.cells[index]) }
        }

        for (baseline, row) in rows.enumerated() {
            var chunks: [[SpatialCharacter]] = []
            var right: CGFloat = -.infinity
            for glyph in row.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                if glyph.bounds.minX - right >= gap { chunks.append([]) }
                chunks[chunks.count - 1].append(glyph)
                right = max(right, glyph.bounds.maxX)
            }
            guard (2...16).contains(chunks.count),
                  !chunks.contains(where: { $0.count > 58 }) else { finishRun(); continue }
            var candidate = AlignedTableRow(chunks, baseline: baseline)
            guard candidate.bounds.width >= 50, !candidate.hasDotLeaders,
                  candidate.compact || candidate.containsValues else {
                finishRun()
                continue
            }
            if let first = run.first, let last = run.last {
                if candidate.bounds.midY - last.bounds.midY > max(31, bodyHeight * 2.65) {
                    finishRun()
                } else if !candidate.matches(first) {
                    if run.count >= 3, let cells = candidate.sparseColumns(matching: first) {
                        candidate.cells = cells
                    } else {
                        finishRun()
                    }
                }
            }
            run.append(candidate)
        }
        finishRun()
        return results
    }

    private func alignedTableHeader(_ glyphs: [SpatialCharacter], above first: AlignedTableRow) -> AlignedTableRow? {
        let letters = glyphs.sorted { $0.bounds.minX < $1.bounds.minX }
        guard let left = letters.first, abs(left.bounds.minX - first.cells[0].minX) <= 6,
              (5...max(22, bodyHeight * 1.9)).contains(first.bounds.midY - left.bounds.midY)
        else { return nil }
        // Right-aligned values often have a long header ending at the same
        // coordinate. Prefer actual gutters when they separate every label.
        var labels: [[SpatialCharacter]] = []
        for glyph in letters {
            if let previous = labels.last?.last, glyph.bounds.minX - previous.bounds.maxX < max(7, bodyHeight * 0.7) {
                labels[labels.count - 1].append(glyph)
            } else {
                labels.append([glyph])
            }
        }
        if labels.count == first.cells.count, labels.allSatisfy({ $0.count <= 48 }) {
            let header = AlignedTableRow(labels, baseline: first.baseline - 1)
            if !header.containsValues, !header.hasDotLeaders, header.matches(first) { return header }
        }
        // Column names can be considerably wider than the numerical values underneath.
        var chunks: [[SpatialCharacter]] = []
        var start = 0
        for column in first.cells.dropFirst() {
            guard let split = letters.indices.dropFirst(start + 1).filter({ index in
                abs(letters[index].bounds.minX - column.minX) <= 7
                    && letters[index].bounds.minX - letters[index - 1].bounds.maxX >= 3
            }).min(by: { abs(letters[$0].bounds.minX - column.minX) < abs(letters[$1].bounds.minX - column.minX) })
            else { return nil }
            chunks.append(Array(letters[start..<split]))
            start = split
        }
        chunks.append(Array(letters[start...]))
        let row = AlignedTableRow(chunks, baseline: first.baseline - 1)
        return row.compact && !row.containsValues && !row.hasDotLeaders ? row : nil
    }
}

private struct AlignedTableRow {
    let baseline: Int
    var cells: [CGRect]
    let bounds: CGRect
    let compact: Bool
    let containsValues: Bool
    let hasDotLeaders: Bool
    let sectionWithPageNumber: Bool

    init(_ chunks: [[SpatialCharacter]], baseline: Int) {
        self.baseline = baseline
        cells = chunks.map { $0.reduce(CGRect.null) { $0.union($1.bounds) } }
        bounds = cells.reduce(CGRect.null) { $0.union($1) }
        let text = chunks.map(spatialText)
        hasDotLeaders = text.contains { $0.contains("...") || $0.contains("…") }
        compact = text.allSatisfy {
            $0.count <= 29 && !$0.hasSuffix(".")
        } && cells.allSatisfy { $0.width <= 115 }
        containsValues = text.contains {
            let words = $0.split(whereSeparator: \.isWhitespace)
            return (1...3).contains(words.count) && isTableValue(words[0])
        }
        let label = text[0].lowercased()
        sectionWithPageNumber = text.count == 2 && text[1].allSatisfy(\.isNumber)
            && ["section ", "chapter ", "part ", "appendix "].contains { label.hasPrefix($0) }
    }

    func matches(_ other: AlignedTableRow) -> Bool {
        cells.count == other.cells.count && zip(cells, other.cells).allSatisfy(Self.aligned)
    }

    /// Some numeric series end sooner than others. Keep the empty cells only
    /// when each occupied cell still has a unique column in the established grid.
    func sparseColumns(matching first: AlignedTableRow) -> [CGRect]? {
        guard containsValues, cells.count < first.cells.count else { return nil }
        var result = Array(repeating: CGRect.null, count: first.cells.count)
        var previous = -1
        for cell in cells {
            let matches = first.cells.indices.filter { Self.aligned(cell, first.cells[$0]) }
            guard matches.count == 1, let index = matches.first, index > previous else { return nil }
            result[index] = cell
            previous = index
        }
        return result
    }

    private static func aligned(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 6 || abs(a.midX - b.midX) <= 6 || abs(a.maxX - b.maxX) <= 6
    }
}

private func isTableValue(_ text: Substring) -> Bool {
    let number = text.drop(while: { "+−-*±($".contains($0) })
    return number.first?.isNumber == true
        && number.allSatisfy { $0.isNumber || ".,%‰)−+eE/".contains($0) }
}

func tableBaselines<Value>(_ values: [Value], tolerance: CGFloat, bounds: (Value) -> CGRect) -> [[Value]] {
    var rows: [[Value]] = []
    var baseline = -CGFloat.infinity
    for value in values.sorted(by: { bounds($0).midY < bounds($1).midY }) {
        let y = bounds(value).midY
        if y - baseline > tolerance {
            rows.append([])
            baseline = y
        }
        rows[rows.count - 1].append(value)
    }
    return rows
}
