import CoreGraphics
import Foundation

extension ScannedCellContent {
    private struct Reading {
        let row, index, column: Int
        let digits: [Character]
        let decimals: Int
        let minus, percent: Bool
        let ink: PrintedNumber
        let extraDigit, colon, trailingComma: Bool
    }

    private typealias Votes = [Digit: [Character: Set<Int>]]

    /// A new character needs at least two other rows with near-identical
    /// ink, and no competing interpretation within a wider tolerance.
    private func supportedLabel(_ glyph: Digit, outside row: Int, votes: Votes) -> Character? {
        var label: Character?
        var support = Set<Int>()
        for (other, readings) in votes {
            guard abs(glyph.width - other.width) <= 1, abs(glyph.height - other.height) <= 1 else { continue }
            let distance = (glyph.top ^ other.top).nonzeroBitCount + (glyph.bottom ^ other.bottom).nonzeroBitCount
            guard distance <= 8 else { continue }
            for (digit, rows) in readings where rows.contains(where: { $0 != row }) {
                guard label == nil || label == digit else { return nil }
                label = digit
                if distance <= 3 { support.formUnion(rows) }
            }
        }
        support.remove(row)
        return support.count >= 2 ? label : nil
    }

    // When a mask occurs only once, allow one threshold bit to differ.
    // Ignore a row that assigned two labels to the same shape, and veto
    // the change if any other independent row supports the original label.
    private func nearDuplicate(_ glyph: Digit, original: Character, row: Int, votes: Votes) -> Character? {
        var alternative: Character?
        var support = Set<Int>(), disputed = Set<Int>()
        for (other, readings) in votes where other.width == glyph.width && other.height == glyph.height {
            let distance = (glyph.top ^ other.top).nonzeroBitCount + (glyph.bottom ^ other.bottom).nonzeroBitCount
            guard distance <= 1 else { continue }
            for (digit, rows) in readings {
                if digit == original { disputed.formUnion(rows); continue }
                guard alternative == nil || digit == alternative else { return nil }
                alternative = digit
                support.formUnion(rows)
            }
        }
        disputed.remove(row)
        guard disputed.isSubset(of: support) else { return nil }
        support.subtract(disputed)
        support.remove(row)
        return support.count >= 4 ? alternative : nil
    }

    /// Only unambiguous OCR-to-ink alignments can vote. Nothing repaired by
    /// this pass may vote for a second repair.
    func verifiedNumbers(_ table: PaperTable, tight: Bool, sparse: Bool = false) -> PaperTable {
        guard table.rows.count >= 3, table.rows.count <= 256, (2...64).contains(table.columnCount) else {
            return table
        }
        var values: [Reading] = []
        var budget = 1024
        for (r, row) in table.rows.enumerated() where row.role == .data {
            var column = 0
            for (i, cell) in row.cells.enumerated() {
                defer { column += cell.columnSpan }
                guard cell.columnSpan == 1, cell.rowSpan == nil, let box = cell.bounds,
                      cell.runs.count == 1, let token = cell.runs.first?.text,
                      (1...15).contains(token.utf8.count) else { continue }
                let minus = token.first == "-", percent = token.last == "%"
                let colon = sparse && token.contains(":")
                let source = colon ? token.replacingOccurrences(of: ":", with: ".") : token
                // Only full cell bounds can disprove a trailing mark.
                // OCR word boxes sometimes end before a real comma.
                let trailingComma = !tight && !colon && token.last == "," && token.contains(".")
                let number = source.dropFirst(minus ? 1 : 0).dropLast(percent || trailingComma ? 1 : 0)
                guard !number.isEmpty, number.last != ".",
                      number.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) else { continue }
                var digits = Array(number.filter { $0 != "." })
                guard number.count - digits.count <= 1 else { continue }
                budget -= max(4, digits.count)
                guard budget >= 0 else { return table }
                guard let ink = printedNumber(in: box, tight: tight, percent: percent),
                      !minus || ink.minus else { continue }
                let decimals = number.firstIndex(of: ".").map { number.distance(from: $0, to: number.endIndex) - 1 } ?? 0
                guard decimals == 0 || ink.decimals == decimals else { continue }
                // A dot can itself be read as a narrow 1. Require exactly
                // one surplus character at the measured point, never a
                // deletion elsewhere in the number or across joined digits.
                let extra = digits.count != ink.digits.count
                if extra {
                    let point = ink.digits.count - ink.decimals
                    guard ink.decimals > 0, point > 0, digits.count == ink.digits.count + 1,
                          digits[point] == "1", minus == ink.minus,
                          ink.digits.allSatisfy({ $0.width * 5 <= $0.height * 4 }) else { continue }
                    digits.remove(at: point)
                }
                values.append(Reading(row: r, index: i, column: column, digits: digits,
                                      decimals: decimals, minus: minus, percent: percent, ink: ink, extraDigit: extra,
                                      colon: colon, trailingComma: trailingComma))
            }
        }
        guard values.count >= 3 else { return table }

        // Record independent rows, so repeated digits in a single measurement
        // or in multiple columns of the same row cannot form a consensus.
        var votes: Votes = [:]
        var decimals: [Int: [Int: Int]] = [:], negatives = Set<Int>()
        for value in values where !value.extraDigit && !value.colon && !value.trailingComma
            && value.minus == value.ink.minus && value.decimals == value.ink.decimals {
            for (digit, label) in zip(value.ink.digits, value.digits) {
                votes[digit, default: [:]][label, default: []].insert(value.row)
            }
            let key = 2 * value.column + (value.percent ? 1 : 0)
            if value.minus { negatives.insert(key) }
            if value.decimals > 0 { decimals[key, default: [:]][value.decimals, default: 0] += 1 }
        }

        var rows = table.rows
        for value in values {
            let key = 2 * value.column + (value.percent ? 1 : 0)
            let ink = value.ink
            var chars = value.digits
            if value.trailingComma {
                // printedNumber rejects extra ink after the last digit.
                // Require an exact decimal alignment and two clean peers.
                guard !value.extraDigit, value.minus == ink.minus, value.decimals == ink.decimals,
                      ink.decimals >= 1, (decimals[key]?.values.reduce(0, +) ?? 0) >= 2 else { continue }
            } else if value.colon {
                // Distinguish an actual ratio from a damaged measurement.
                // Verify the point and every digit against independent ink.
                guard !value.extraDigit, value.minus == ink.minus, decimals[key]?.count == 1,
                      (decimals[key]?[ink.decimals] ?? 0) >= 2 else { continue }
                chars = ink.digits.compactMap { supportedLabel($0, outside: value.row, votes: votes) }
                guard chars.count == ink.digits.count else { continue }
            } else if value.extraDigit || ink.minus != value.minus || ink.decimals != value.decimals {
                guard value.minus == ink.minus || negatives.contains(key),
                      (!value.extraDigit && value.decimals == ink.decimals) || (decimals[key]?.count == 1 &&
                          (decimals[key]?[ink.decimals] ?? 0) >= 2) else { continue }
                if value.extraDigit {
                    // Two touching ones can collapse to one component and
                    // look like an extra OCR digit. Verify the printed neighbor.
                    let before = chars.count - ink.decimals - 1
                    guard supportedLabel(ink.digits[before], outside: value.row, votes: votes) == chars[before]
                    else { continue }
                }
            } else {
                for (i, digit) in ink.digits.enumerated() {
                    guard let labels = votes[digit], labels[chars[i]]?.count == 1 else { continue }
                    if sparse && labels.count == 1 {
                        chars[i] = nearDuplicate(digit, original: chars[i], row: value.row, votes: votes) ?? chars[i]
                        continue
                    }
                    guard labels.count == 2, let alternative = labels.first(where: { $0.key != chars[i] }),
                          alternative.value.count - (alternative.value.contains(value.row) ? 1 : 0) >= 3
                    else { continue }
                    chars[i] = alternative.key
                }
                if chars == value.digits { continue }
            }
            if ink.decimals > 0 { chars.insert(".", at: chars.count - ink.decimals) }
            if ink.minus { chars.insert("-", at: 0) }
            if value.percent { chars.append("%") }
            let row = rows[value.row]
            var cells = row.cells
            let cell = cells[value.index], run = cell.runs[0]
            cells[value.index] = .init(runs: [.init(text: String(chars), isBold: run.isBold,
                                                   isUnderlined: run.isUnderlined)],
                                       columnSpan: cell.columnSpan, bounds: cell.bounds, rowSpan: cell.rowSpan)
            rows[value.row] = .init(cells: cells, role: row.role, bounds: row.bounds)
        }
        if sparse { recoverSingles(in: &rows, votes: votes) }
        return PaperTable(columnCount: table.columnCount, rows: rows)
    }

    // The sparse recognizer requires the first data record to be complete.
    // Its word centers locate subsequent omissions. Never use its values
    // as defaults, and skip merged rows and the label column entirely.
    private func recoverSingles(in rows: inout [PaperTable.Row], votes: Votes) {
        let reference = rows[1].cells
        guard rows.count * reference.count <= 1024 else { return }
        for i in rows.indices.dropFirst(2) {
            let row = rows[i]
            guard row.role == .data, row.cells.count == reference.count else { continue }
            var cells = row.cells
            var changed = false
            for j in cells.indices.dropFirst() where cells[j].runs.isEmpty && cells[j].bounds == nil {
                guard cells[j].rowSpan == nil, cells[j].columnSpan == 1,
                      let anchor = reference[j].bounds, reference[j].text.allSatisfy(\.isNumber),
                      abs(anchor.height - row.bounds.height) <= anchor.height * 0.4 else { continue }
                let point = CGPoint(x: anchor.midX, y: row.bounds.midY)
                guard let (digit, box) = isolatedDigit(at: point, height: anchor.height),
                      let label = supportedLabel(digit, outside: i, votes: votes),
                      !row.cells.contains(where: { $0.bounds?.intersects(box) == true }) else { continue }
                let run = PaperTable.TextRun(text: String(label), isBold: false, isUnderlined: false)
                cells[j] = .init(runs: [run], columnSpan: 1, bounds: box)
                changed = true
            }
            if changed { rows[i] = .init(cells: cells, role: row.role, bounds: row.bounds) }
        }
    }
}
