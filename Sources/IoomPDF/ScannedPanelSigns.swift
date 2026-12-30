import CoreGraphics
import Foundation

extension ScannedCellContent {
    private struct SignedReading {
        let column: Int
        let prefix: Character
        let digits: String
        let decimals: Int
        let missingPoint: Bool
        let marks: [Glyph]
    }

    /// Recover signs and points from local ink. Never compute a change from
    /// neighboring values or use the result of a repair as evidence.
    func verifiedPanelSigns(_ table: PaperTable) -> PaperTable {
        guard (3...40).contains(table.rows.count), (2...32).contains(table.columnCount),
              table.rows.allSatisfy({ $0.cells.count == table.columnCount }) else { return table }
        var rows = table.rows
        for (i, row) in table.rows.enumerated() where row.role == .data {
            let signed = row.cells.contains { $0.runs.first?.text.first == "+" }
            guard signed || row.cells.contains(where: { $0.runs.first?.text.contains(":") == true }) else { continue }
            var readings: [SignedReading] = []
            var edits: [Int: String] = [:]
            for (j, cell) in row.cells.enumerated() {
                guard cell.columnSpan == 1, cell.rowSpan == nil, cell.runs.count == 1,
                      let box = cell.bounds, let text = cell.runs.first?.text,
                      (2...15).contains(text.utf8.count) else { continue }
                if text.contains(":") {
                    edits[j] = panelPoint(text, in: box, row: i, column: j, table: table)
                    continue
                }
                guard signed, let prefix = text.first, "+4$#".contains(prefix) else { continue }
                let tail = text.dropFirst().drop(while: \.isWhitespace)
                let parts = tail.split(separator: ".", omittingEmptySubsequences: false)
                let digits = parts.joined()
                guard (1...2).contains(parts.count), parts.count == 2 || prefix == "+",
                      parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                      let marks = glyphs(in: box.insetBy(dx: -0.5, dy: -0.5)),
                      let plus = marks.first, plus.isPanelPlus,
                      let decimals = Self.panelDecimals(marks, count: digits.count, signed: true),
                      parts.count == 1 || parts[1].count == decimals else { continue }
                readings.append(.init(column: j, prefix: prefix, digits: digits, decimals: decimals,
                                      missingPoint: parts.count == 1, marks: marks))
            }
            let witnesses = readings.filter { $0.prefix == "+" }
            for reading in readings where reading.missingPoint || reading.prefix != "+" {
                let column = reading.column, places = reading.decimals
                guard witnesses.contains(where: { $0.column != column }),
                      Self.panelPrecision(places, column: column, excluding: i, in: table) else { continue }
                var digits = reading.digits
                if reading.prefix == "$" || reading.prefix == "#" {
                    // A real currency or number sign must be preserved. Require
                    // two other printed crosses with identical complete masks.
                    let peers = witnesses.filter {
                        $0.decimals == places && reading.marks[0].identical(to: $0.marks[0])
                    }
                    guard Set(peers.map { $0.marks[0].x }).count >= 2, peers.contains(where: { !$0.missingPoint })
                    else { continue }
                    if let first = Self.adjacentDigit(reading, peers: peers) {
                        digits = String(first) + digits.dropFirst()
                    }
                }
                edits[column] = "+" + digits.dropLast(places) + "." + digits.suffix(places)
            }
            guard !edits.isEmpty else { continue }
            var cells = row.cells
            for (j, text) in edits {
                let cell = cells[j], run = cell.runs[0]
                cells[j] = .init(runs: [.init(text: text, isBold: run.isBold, isUnderlined: run.isUnderlined)],
                                 columnSpan: 1, bounds: cell.bounds)
            }
            rows[i] = .init(cells: cells, role: row.role, bounds: row.bounds)
        }
        return PaperTable(columnCount: table.columnCount, rows: rows)
    }

    // A damaged sign can also confuse the adjacent digit. Use only exact
    // matches from two distinct, unmodified cells with detached points.
    private static func adjacentDigit(_ reading: SignedReading, peers: [SignedReading]) -> Character? {
        guard reading.marks.count == reading.digits.count + 2 else { return nil }
        let target = reading.marks[1]
        guard target.w >= 6, target.h >= 12, target.rows.contains(where: { $0.count < target.w }) else { return nil }
        var labels = Set<Character>(), columns = Set<Int>()
        for peer in peers where !peer.missingPoint && peer.marks.count == peer.digits.count + 2 {
            let point = peer.digits.count - peer.decimals
            for (i, character) in peer.digits.enumerated() {
                let mark = peer.marks[i + (i < point ? 1 : 2)]
                if target.identical(to: mark) {
                    labels.insert(character)
                    columns.insert(peer.marks[0].x)
                }
            }
        }
        return columns.count >= 2 && labels.count == 1 ? labels.first : nil
    }

    // A genuine ratio has ink above the bottom dot. Check for even a
    // faint upper mark, and require decimal peers along both axes.
    private func panelPoint(_ text: String, in box: CGRect, row: Int, column: Int, table: PaperTable) -> String? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              Self.panelPrecision(parts[1].count, column: column, excluding: row, in: table),
              table.rows[row].cells.filter({ Self.places($0) == parts[1].count }).count >= 2,
              let marks = glyphs(in: box.insetBy(dx: -0.5, dy: -0.5)), marks.count == text.count,
              Self.panelDecimals(marks, count: text.count - 1, signed: false) == parts[1].count else { return nil }
        let dot = marks[parts[0].count], p = dot.pixels
        let left = dot.x - 1, right = dot.x + dot.w
        guard p.x.contains(left), p.x.contains(right), dot.y > p.y.lowerBound + 5,
              (left...right).allSatisfy({ x in
                  (p.y.lowerBound..<(dot.y - 1)).allSatisfy { p[x, $0] > 220 }
              }) else { return nil }
        return parts.joined(separator: ".")
    }

    private static func places(_ cell: PaperTable.Cell) -> Int? {
        guard cell.columnSpan == 1, cell.rowSpan == nil, cell.runs.count == 1,
              let text = cell.runs.first?.text, text.utf8.count <= 15 else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return parts[1].count
    }

    private static func panelPrecision(_ decimals: Int, column: Int, excluding row: Int, in table: PaperTable) -> Bool {
        var support = 0
        for (i, record) in table.rows.enumerated() where i != row && record.role == .data {
            guard let places = places(record.cells[column]) else { continue }
            guard places == decimals else { return false }
            support += 1
        }
        return support >= 2
    }

    private static func panelDecimals(_ marks: [Glyph], count: Int, signed: Bool) -> Int? {
        let body = marks.dropFirst(signed ? 1 : 0)
        guard let tallest = body.max(by: { $0.h < $1.h }), (10...64).contains(tallest.h) else { return nil }
        if signed {
            guard marks[0].h * 2 >= tallest.h, marks[0].h <= tallest.h,
                  abs(marks[0].y + marks[0].h - tallest.y - tallest.h) <= tallest.h / 4 else { return nil }
        }
        let h = tallest.h
        var point: Int?, digits = 0
        for i in body.indices {
            let g = marks[i]
            guard i == 0 || g.x - marks[i - 1].x - marks[i - 1].w <= h / 2,
                  abs(g.y + g.h - tallest.y - h) <= 2 else { return nil }
            if g.h * 3 <= h {
                guard point == nil, digits > 0, g.w >= 2, g.h >= 2, abs(g.h - g.w) <= 1,
                      abs(g.y + g.h - tallest.y - h) <= 1 else { return nil }
                point = digits
            } else {
                guard g.h >= h - 2, g.w >= 3, g.w <= h else { return nil }
                digits += 1
                if g.hasPanelPoint {
                    guard point == nil else { return nil }
                    point = digits
                }
            }
        }
        guard digits == count, let point, point < digits else { return nil }
        return digits - point
    }
}

private extension ScannedCellContent.Glyph {
    func identical(to other: ScannedCellContent.Glyph) -> Bool {
        guard w == other.w, abs(x - other.x) >= w, rows == other.rows else { return false }
        return rows.indices.allSatisfy { j in
            rows[j].allSatisfy { i in
                (pixels[x + i, y + j] < 155) == (other.pixels[other.x + i, other.y + j] < 155)
            }
        }
    }

    var isPanelPlus: Bool {
        guard (8...64).contains(h), w * 4 >= 3 * h, w * 4 <= 5 * h else { return false }
        var bars = 0, lastBar = -1
        for (j, row) in rows.enumerated() {
            guard !row.isEmpty, row.allSatisfy({ pixels[x + $0, y + j] < 155 }) else { return false }
            if row.count * 5 >= 4 * w {
                guard (h / 3...2 * h / 3).contains(j), bars == 0 || j == lastBar + 1 else { return false }
                bars += 1
                lastBar = j
            } else if row.count * 3 > w || abs(row.lowerBound + row.upperBound - w) > 2 { return false }
        }
        return bars > 0 && bars * 3 <= h
    }

    // An italic digit can overhang the decimal. Look for a compact,
    // detached dot in its bottom right, isolated above and to the left.
    var hasPanelPoint: Bool {
        let depth = h / 3
        let base = rows.suffix(depth)
        guard let gap = (w / 2..<w).last(where: { i in
            (h - depth..<h).allSatisfy { pixels[x + i, y + $0] >= 155 }
        }), gap + 2 < w, w - gap - 1 <= depth else { return false }
        let width = w - gap - 1
        let ink = base.indices.filter { rows[$0].upperBound > gap + 1 }
        guard let top = ink.first, let bottom = ink.last, top > h - depth,
              bottom >= h - 2, ink.count >= 2, ink.count == bottom - top + 1,
              abs(width - ink.count) <= 1 else { return false }
        return true
    }
}
