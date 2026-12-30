import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedHeaderTableTests: XCTestCase {
    private let frame = CGRect(x: 8, y: 8, width: 244, height: 100)
    private func rule(_ y: Int, _ x: Int = 10, _ width: Int = 240) -> CGRect {
        CGRect(x: x, y: y, width: width, height: 1)
    }
    private func token(_ text: String, _ x: Int, _ y: Int, _ width: Int = 30, _ height: Int = 8) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }
    private var records: [TextLine] {
        [48, 64, 80, 96].flatMap { y in
            [token("name", 15, y), token("East", 110, y), token("70", 215, y)]
        }
    }
    private var leaf: [TextLine] {
        [token("Area", 15, 30), token("Wind", 110, 30), token("Speed", 215, 30)]
    }

    func testGroupRuleSpansOnlyCoveredLeafColumns() throws {
        let segments = [rule(10), rule(26, 99, 151), rule(42), rule(105)]
        let lines = [token("Weather", 153, 14, 48)] + leaf + records
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: lines.reversed(),
                                                                segments: segments, rules: []))
        XCTAssertEqual(result.table.rows.map(\.role), [.header, .header, .data, .data, .data, .data])
        XCTAssertEqual(result.table.rows[0].cells.map(\.columnSpan), [1, 2])
        XCTAssertEqual(result.table.rectangularRows[0], ["", "Weather", ""])
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines + [token("cut", 123, 22)],
                                                 segments: segments, rules: []))
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines + [token("other", 15, 14)],
                                                 segments: segments, rules: []))
    }

    func testMeasuredStubAndSectionBreakRespectAllRecords() throws {
        let stub = [rule(10), rule(42, 98, 152), rule(105)]
        let lines = Array(leaf.dropFirst()) + records
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: lines, segments: stub, rules: []))
        XCTAssertEqual(result.table.rectangularRows[0], ["", "Wind", "Speed"])
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines, segments: [rule(10), rule(42), rule(105)],
                                                 rules: []))
        let full = [rule(10), rule(42), rule(76), rule(105)]
        let table = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: leaf + records,
                                                               segments: full, rules: []))
        XCTAssertEqual(table.table.rows.count, 5)
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: leaf + records,
                                                 segments: [rule(10), rule(42), rule(68), rule(105)], rules: []))
    }

    func testShadedHeadingExcludesLegendButNeverDiscardsAlignedData() throws {
        let segments = [rule(10), rule(92), rule(105)]
        let fill = (10...24).map { CGFloat($0) } + [92, 105]
        let lines = [token("Area", 15, 14), token("Wind", 110, 14), token("Speed", 215, 14)] +
            Array(records.dropLast(3))
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame,
            lines: lines + [token("Legend", 84, 96, 76)], segments: segments, rules: fill))
        XCTAssertEqual(result.table.rows.count, 4)
        XCTAssertEqual(result.frame, frame)
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines + [token("91", 215, 96)],
                                                 segments: segments, rules: fill))
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines, segments: segments, rules: [10, 92, 105]))
    }

    func testLongDefinitionWrapsAfterReachingRightEdge() throws {
        let segments = [rule(10), rule(31, 10, 75), rule(31, 90, 160), rule(105)]
        let lines = [token("Name", 15, 18), token("Definition", 96, 18),
                     token("A", 15, 37), token("a long", 96, 37, 52), token("phrase", 152, 37, 85),
                     token("continued", 96, 50, 48), token("B", 15, 64), token("short", 96, 64),
                     token("C", 15, 79), token("D", 15, 94), token("more", 96, 94)]
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: lines,
                                                                segments: segments, rules: []))
        XCTAssertEqual(result.table.rectangularRows[1], ["A", "a long phrase continued"])
        XCTAssertEqual(result.table.rectangularRows[3], ["C", ""])
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines.filter { $0.text != "phrase" },
                                                 segments: segments, rules: []))
    }
}


extension ScannedHeaderTableTests {
    func testDoubleRulesWithCenteredGroupsAndInternalBlank() throws {
        let segments = [rule(10), rule(13), rule(42), rule(105), rule(107)]
        let xs = [14, 64, 114, 164, 214]
        let labels = xs.map { token("key", $0, 30, 24) }
        let groups = [token("Month", 89, 17, 24), token("Year", 189, 17, 24)]
        var body = [48, 64, 80, 96].flatMap { y in xs.map { token("60", $0, y, 24) } }
        body.remove(at: 7)
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: groups + labels + body,
                                                                segments: segments, rules: []))
        XCTAssertEqual(result.table.rows[0].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(result.table.rectangularRows[3], ["60", "60", "", "60", "60"])
        let shifted = [groups[0], token("Year", 166, 17, 24)]
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: shifted + labels + body,
                                                 segments: segments, rules: []))
    }

    func testTallSingleHeadingWithNotesKeepsCropAndRejectsAlignedContinuation() throws {
        let long = CGRect(x: 8, y: 8, width: 244, height: 137)
        let segments = [rule(10), rule(42), rule(105)]
        let lines = leaf.dropLast() + [token("Speed*", 215, 26, 30, 16)] + records
        let notes = [token("*Mean", 16, 114, 25), token("rate", 44, 114, 19),
                     token("†Daily", 16, 128, 26), token("rate", 44, 128, 19)]
        let table = try XCTUnwrap(ScannedHeaderTable.recognize(in: long, lines: lines + notes, segments: segments,
                                                               rules: []))
        XCTAssertEqual(table.frame, long)
        XCTAssertEqual(table.table.rows.count, 5)
        XCTAssertEqual(table.table.rectangularRows[0][2], "Speed*")
        XCTAssertNil(ScannedHeaderTable.recognize(in: long, lines: lines + notes + [token("32", 215, 128)],
                                                 segments: segments, rules: []))
    }

    func testShortSparseColumnNeedsSupport() throws {
        let segments = [rule(10), rule(42), rule(105)]
        var body = records
        body.remove(at: 5)
        let table = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: leaf + body,
                                                               segments: segments, rules: []))
        XCTAssertEqual(table.table.rectangularRows[2], ["name", "East", ""])
        body.removeLast()
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: leaf + body, segments: segments, rules: []))
    }

    func testPairedBlankStubsRequireConsistentFullPanels() throws {
        let segments = [rule(10), rule(42), rule(105)]
        let xs = [14, 54, 94, 134, 174, 214]
        let labels = [54, 94, 174, 214].map { token("Avg", $0, 30, 24) }
        let body = [48, 64, 80, 96].flatMap { y in xs.map { token("60", $0, y, 24) } }
        let lines = labels + body.dropLast(3)
        let table = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: lines,
                                                               segments: segments, rules: []))
        XCTAssertEqual(table.table.rectangularRows[0], ["", "Avg", "Avg", "", "Avg", "Avg"])
        XCTAssertEqual(table.table.rectangularRows.last, ["60", "60", "60", "", "", ""])
        XCTAssertNil(ScannedHeaderTable.recognize(in: frame, lines: lines + [token("1", 134, 96, 24)],
                                                 segments: segments, rules: []))
    }
}

extension ScannedHeaderTableTests {
    func testClosingDoubleLineAboveShadedLegend() throws {
        let lines = [token("Area", 15, 14), token("Wind", 110, 14), token("Speed", 215, 14)]
            + Array(records.prefix(9)) + [token("Legend", 38, 97, 64)]
        let segments = [rule(10), rule(91), rule(94), rule(105)]
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: frame, lines: lines,
            segments: segments, rules: (10...24).map { CGFloat($0) } + [91, 94, 105]))
        XCTAssertEqual(result.table.rows.count, 4)
        XCTAssertEqual(result.table.rectangularRows.last, ["name", "East", "70"])
    }

    func testSingleSeparatorNeedsAlignedNumericRecords() throws {
        let box = CGRect(x: 8, y: 10, width: 244, height: 48)
        let lines = [token("Prev", 90, 13), token("Mean", 152, 13), token("Next", 215, 13)] +
            [31, 45].flatMap { y in
                [token("Trial", 15, y), token("1.2", 90, y), token("1.7", 152, y), token("1.0", 215, y)]
            }
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: box, lines: lines,
                                                                segments: [rule(26)], rules: [26]))
        XCTAssertEqual(result.table.rectangularRows.first, ["", "Prev", "Mean", "Next"])
        XCTAssertNil(ScannedHeaderTable.recognize(in: box, lines: Array(lines.dropLast()),
                                                 segments: [rule(26)], rules: [26]))
        XCTAssertNil(ScannedHeaderTable.recognize(in: box, lines: lines,
                                                 segments: [rule(26, 10, 192)], rules: [26]))
        XCTAssertNil(ScannedHeaderTable.recognize(in: box, lines: lines.filter { $0.bounds.minY < 41 },
                                                 segments: [rule(26)], rules: [26]))
    }

    func testTinyTextGridNeedsBothBoundariesAndAnAlignedBody() throws {
        let box = CGRect(x: 8, y: 8, width: 90, height: 38)
        let rules = [rule(10, 10, 86), rule(27, 10, 86), rule(43, 10, 86)]
        let lines = [token("Item", 16, 15, 22), token("Count", 61, 15, 28),
                     token("Tea", 16, 31, 17), token("Ten", 61, 31, 16)]
        let result = try XCTUnwrap(ScannedHeaderTable.recognize(in: box, lines: lines,
                                                                segments: rules, rules: []))
        XCTAssertEqual(result.table.rectangularRows, [["Item", "Count"], ["Tea", "Ten"]])
        XCTAssertNil(ScannedHeaderTable.recognize(in: box, lines: lines,
                                                 segments: Array(rules.dropLast()), rules: []))
        XCTAssertNil(ScannedHeaderTable.recognize(in: box, lines: Array(lines.dropLast()),
                                                 segments: rules, rules: []))
    }
}
