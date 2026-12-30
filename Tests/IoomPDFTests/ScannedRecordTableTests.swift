import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedRecordTableTests: XCTestCase {
    private func word(_ text: String, _ x: Int, _ y: Int, _ width: Int = 18) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func rule(_ y: Int) -> CGRect {
        CGRect(x: 0, y: y, width: 240, height: 1)
    }

    private func parse(_ words: [TextLine], _ height: Int, _ rules: [CGRect] = [],
                       grid: TableGrid? = nil) -> PaperTable? {
        let frame = CGRect(x: 0, y: 0, width: 240, height: height)
        return ScannedRecordTable.recognize(in: frame, lines: words, segments: rules, grid: grid)?.table
    }

    func testShortNumericTablePreservesMissingValue() throws {
        let header = [word("A", 10, 3), word("B", 60, 3), word("C", 110, 3), word("D", 160, 3)]
        let body = [word("1.5", 11, 17), word("−4", 111, 17), word("92", 161, 17)]
        let table = try XCTUnwrap(parse((header + body).reversed(), 30))
        XCTAssertEqual(table.rectangularRows, [["A", "B", "C", "D"], ["1.5", "", "−4", "92"]])
        XCTAssertEqual(table.rows[0].role, .header)
        XCTAssertNil(table.rows[1].cells[1].bounds)
        XCTAssertNil(parse(header + body.dropFirst(), 30))
        XCTAssertNil(parse(header + body.dropLast() + [word("text", 161, 17)], 30))
        XCTAssertNil(parse(header + body.dropLast() + [word("2", 174, 17)], 30))
    }

    func testHangingDefinitionsNeedLiteralKeysAndMatchingIndent() throws {
        let words = [word("x=a", 5, 3), word("use", 110, 3), word("all", 132, 3),
                     word("items", 110, 16), word("size=4", 5, 34), word("four", 110, 34)]
        let table = try XCTUnwrap(parse(words, 46))
        XCTAssertEqual(table.rectangularRows, [["x=a", "use all items"], ["size=4", "four"]])
        XCTAssertEqual(table.rows.first?.role, .data)
        XCTAssertEqual(table.rows.first?.cells.last?.bounds?.height, 21)
        XCTAssertNil(parse([word("The", 5, 3)] + words.dropFirst(), 46))
        var drift = words
        drift[3] = word("items", 126, 16)
        XCTAssertNil(parse(drift, 46))
    }

    func testShadingAndWrappedDefinitionsKeepOneRecordPerKey() throws {
        let words = [word("Key", 5, 3), word("Value", 64, 3), word("Meaning", 130, 3),
                     word("a", 5, 20), word("1", 64, 20), word("first", 130, 20),
                     word("line", 130, 32), word("b", 5, 47), word("2", 64, 47), word("last", 130, 47)]
        let shade = CGRect(x: 0, y: 1, width: 240, height: 12)
        let table = try XCTUnwrap(parse(words, 60, [shade]))
        XCTAssertEqual(table.rectangularRows, [["Key", "Value", "Meaning"], ["a", "1", "first line"], ["b", "2", "last"]])
        XCTAssertNil(parse(words, 60, [shade, rule(30)]))
        let partial = CGRect(x: 52, y: 29, width: 130, height: 1)
        XCTAssertNil(parse(words, 60, [shade, partial]))
    }

    func testClosedIntervalsPreserveWrappedKeysAndValues() throws {
        let words = [word("Key", 6, 4), word("Meaning", 100, 4),
                     word("two", 6, 20), word("first", 100, 20), word("lines", 6, 33), word("part", 100, 33),
                     word("more", 6, 51), word("last", 100, 51), word("lines", 6, 64), word("part", 100, 64)]
        let rules = [76, 46, 15, 1].map(rule)
        let table = try XCTUnwrap(parse(words, 78, rules))
        XCTAssertEqual(table.rectangularRows, [["Key", "Meaning"], ["two lines", "first part"], ["more lines", "last part"]])
        let numeric = words.enumerated().map { i, item in
            [3, 5, 7, 9].contains(i) ? word("\(i)", 100, Int(item.bounds.minY)) : item
        }
        let records = try XCTUnwrap(parse(numeric, 78, rules))
        XCTAssertEqual(records.rectangularRows, [["Key", "Meaning"], ["two", "3"], ["lines", "5"], ["more", "7"], ["lines", "9"]])
    }

    func testRepeatedHeadersRecoverGroupSpansAndCenteredKeys() throws {
        let words = [word("Group", 100, 4, 40), word("Name", 5, 20), word("Meaning", 90, 20),
                     word("a", 5, 43), word("first", 90, 35), word("entry", 90, 51),
                     word("More", 100, 67, 40), word("Name", 5, 83), word("Meaning", 90, 83),
                     word("b", 5, 99), word("second", 90, 99)]
        let rules = [1, 16, 32, 64, 80, 96, 111].map(rule)
        let table = try XCTUnwrap(parse(words, 113, rules))
        XCTAssertEqual(table.rows.map(\.role), [.group, .header, .data, .group, .header, .data])
        XCTAssertEqual(table.rows[0].cells.first?.columnSpan, 2)
        XCTAssertEqual(table.rows[3].cells.first?.columnSpan, 2)
        XCTAssertEqual(table.rectangularRows[2], ["a", "first entry"])
        var unrelated = words
        unrelated[8] = word("Other", 90, 83)
        XCTAssertNil(parse(unrelated, 113, rules))
    }

    func testGridStrokesRequireMatchingMeasuredDividers() throws {
        let lines = [4, 19, 34, 49].flatMap { y in
            [word("|", 1, y, 1), word("aa", 20, y, 20), word("bb", 80, y, 20),
             word("|", 120, y, 1), word("cc", 140, y, 20), word("dd", 200, y, 20)]
        }
        let grid = TableGrid(columns: [1, 120, 239], rows: [1, 16, 31, 46, 61], verticalRules: nil)
        let table = try XCTUnwrap(parse(lines, 63, [1, 61].map(rule), grid: grid))
        XCTAssertEqual(table.rectangularRows, Array(repeating: ["aa", "bb", "cc", "dd"], count: 4))
        let other = TableGrid(columns: [1, 95, 239], rows: grid.rows, verticalRules: nil)
        XCTAssertNil(parse(lines, 63, [1, 61].map(rule), grid: other))
        let merged = TableGrid(columns: grid.columns, rows: grid.rows, verticalRules: [])
        XCTAssertNil(parse(lines, 63, [1, 61].map(rule), grid: merged))
    }

    func testRejectsOverBudgetEvidenceAndIncompleteNumericContinuations() {
        let words = [word("Key", 5, 3), word("Value", 105, 3), word("a", 5, 19),
                     word("10", 105, 19), word("11", 105, 31), word("b", 5, 47), word("13", 105, 47)]
        XCTAssertNil(parse(words, 61, [rule(15)]))
        XCTAssertNil(parse(words, 61, Array(repeating: rule(15), count: 513)))
        XCTAssertNil(parse(Array(repeating: words[0], count: 1025), 61))
    }

    func testNumberRecognitionRetainsUnicodeAndScientificNotation() {
        for value in ["−0.4", "1e3", "３.４", "$1.7", "±5%", "±15%", "4K", "≤12"] {
            XCTAssertTrue(ScanBand.number(value), value)
        }
        for value in ["test", "e04", "K88", "x₁", "", "+"] {
            XCTAssertFalse(ScanBand.number(value), value)
        }
    }

    func testBarsOnlySeparateWhenConfirmedByAllDataRows() throws {
        let header = [word("Kind", 5, 4), word("|", 95, 4, 1), word("#", 101, 4, 6),
                      word("|", 112, 4, 1), word("Size", 118, 4)]
        let lines = [21, 35, 49].flatMap { y in
            [word("word", 5, y, 85), word("2", 101, y, 6), word("5pt", 118, y)]
        }
        let table = try XCTUnwrap(parse(header + lines, 63, [rule(16)]))
        XCTAssertEqual(table.rectangularRows.first, ["Kind", "#", "Size"])
        XCTAssertEqual(table.rectangularRows.last, ["word", "2", "5pt"])
        var crossing = lines
        crossing[1] = word("x", 93, 21, 15)
        let ambiguous = parse(header + crossing, 63, [rule(16)])
        XCTAssertNotEqual(ambiguous?.rectangularRows.first, ["Kind", "#", "Size"])
    }

    func testFilledBackgroundRequiresAnIsolatedNumericColumn() throws {
        let header = [word("Name", 60, 18), word("Amount", 140, 18, 40)]
        let lines = [32, 46, 60].flatMap { y in [word("label", 60, y), word("2,051", 140, y, 40)] }
        let fill = [CGRect(x: 0, y: 0, width: 240, height: 53), CGRect(x: 0, y: 56, width: 240, height: 64)]
        let frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        let result = try XCTUnwrap(ScannedRecordTable.recognize(in: frame, lines: header + lines, segments: fill))
        XCTAssertEqual(result.table.rows.count, 4)
        XCTAssertLessThan(result.frame.width, 130)
        XCTAssertGreaterThan(result.frame.minY, 0)
        XCTAssertNil(parse(header + lines.dropLast() + [word("prose", 140, 60)], 120, fill))
        XCTAssertNil(parse(header + lines + [word("extra", 188, 99)], 120, fill))
    }

    func testSparseEntriesBeforeLabelsDoNotCollapseIntoAHeader() throws {
        var lines = [word("one", 5, 4), word("x", 66, 4)]
        for y in [18, 32, 46, 60, 74, 88, 102] {
            lines += [word("item", y == 32 ? 20 : 5, y), word("shape", 66, y),
                      word("left", 128, y), word("right", 188, y)]
        }
        let rules = [1, 29, 43, 113].map(rule)
        let table = try XCTUnwrap(parse(lines, 116, rules))
        XCTAssertEqual(table.rows.count, 8)
        XCTAssertEqual(table.rows.prefix(4).map(\.role), [.data, .data, .header, .data])
        XCTAssertEqual(table.rectangularRows.first, ["one", "x", "", ""])
    }

    func testOverlappingFragmentsDoNotFormAColumnOfText() {
        let header = [word("Key", 5, 3), word("Output", 135, 3)]
        var words = header
        for y in [19, 66] {
            words.append(word("key", 5, y))
            for start in [y, y + 12, y + 24] {
                words += [word("abc", 133, start, 22), word("xyz", 136, start, 22)]
            }
        }
        XCTAssertNil(parse(words, 111, [1, 15, 61, 109].map(rule)))
    }
}
