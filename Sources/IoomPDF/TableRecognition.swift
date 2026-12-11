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
    func recognizeTable(in bounds: CGRect, ink: InkMap, characters: [SpatialCharacter],
                        marks: PDFTableMarks) -> PaperTable? {
        let fragments = sourceLines.filter { bounds.contains($0.bounds.center) }.map(\.bounds)
            .sorted { $0.midY < $1.midY }
        guard !characters.isEmpty, !fragments.isEmpty else { return nil }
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
        guard (3...160).contains(bands.count) else { return nil }
        var lines = bands.map { TableLine(bounds: $0, letters: []) }
        for glyph in characters {
            let midY = glyph.bounds.midY
            guard let index = bands.indices.min(by: { abs(bands[$0].midY - midY) < abs(bands[$1].midY - midY) }),
                  abs(bands[index].midY - midY) < max(3, bands[index].height * 0.75) else { continue }
            lines[index].letters.append(glyph)
        }
        lines.removeAll { $0.letters.isEmpty }
        guard lines.count >= 3 else { return nil }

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
        guard let columns = inferTableColumns(lines),
              let firstGridRow = lines.firstIndex(where: { $0.fragments.count == columns.centers.count }) else { return nil }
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

    private func tableCell(_ letters: [SpatialCharacter], span: Int, marks: PDFTableMarks) -> PaperTable.Cell {
        let bounds = letters.reduce(CGRect.null) { $0.union($1.bounds) }
        let underlines = marks.underlines(in: bounds)
        var runs: [PaperTable.TextRun] = []
        for (text, glyph) in spatialChunks(letters) {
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
