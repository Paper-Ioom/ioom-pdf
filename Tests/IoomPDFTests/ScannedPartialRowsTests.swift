import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedPartialRowsTests: XCTestCase {
    func testRepeatedInsetsDefineSpansAndRequireRealLabels() throws {
        let frame = CGRect(x: 0, y: 0, width: 164, height: 85)
        var rules = [CGRect]()
        for i in 0...5 {
            let x = i == 2 || i == 4 ? 32 : 2
            rules.append(CGRect(x: x, y: 2 + i * 16, width: 162 - x, height: 1))
        }
        var lines: [TextLine] = []
        func add(_ text: String, x: Int, y: Int) throws {
            lines.append(try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: 14, height: 8))))
        }
        try add("Item", x: 28, y: 6)
        try add("Q", x: 85, y: 6)
        try add("P", x: 130, y: 6)
        for y in [22, 38, 54, 70] {
            for x in [42, 85, 130] { try add("12", x: x, y: y) }
        }
        func recognize() -> PaperTable? {
            ScannedPartialRows.recognize(in: frame, lines: lines, segments: rules)?.table
        }
        XCTAssertNil(recognize())
        // The labels lie in the lower half of each two-row group.
        try add("A", x: 8, y: 32)
        try add("B", x: 8, y: 64)
        let table = try XCTUnwrap(recognize())
        XCTAssertEqual(table.columnCount, 4)
        XCTAssertEqual(table.rectangularRows.map { $0[0] }, ["Item", "A", "", "B", ""])
        XCTAssertEqual(table.rows[0].cells[0].columnSpan, 2)
        XCTAssertEqual(table.rows.map { $0.cells[0].rowSpan }, [nil, 2, 0, 2, 0])
        rules[2] = CGRect(x: 2, y: 34, width: 160, height: 1)
        XCTAssertNil(recognize())
    }

    func testUnreadGroupKeepsItsSpanWithoutFillingInAName() throws {
        let frame = CGRect(x: 0, y: 0, width: 164, height: 117)
        var rules: [CGRect] = [], lines: [TextLine] = []
        for i in 0...7 {
            let x = i > 0 && i.isMultiple(of: 2) ? 32 : 2
            rules.append(CGRect(x: x, y: 2 + i * 16, width: 162 - x, height: 1))
            if i == 7 { break }
            for column in [42, 85, 130] {
                let box = CGRect(x: column, y: 6 + i * 16, width: 14, height: 8)
                lines.append(try XCTUnwrap(TextLine(text: i == 0 ? "N" : "12", bounds: box)))
            }
        }
        for y in [32, 96] {
            let box = CGRect(x: 8, y: y, width: 14, height: 8)
            lines.append(try XCTUnwrap(TextLine(text: "A", bounds: box)))
        }
        let table = try XCTUnwrap(ScannedPartialRows.recognize(in: frame, lines: lines, segments: rules)?.table)
        XCTAssertEqual(table.rows[3].cells[0].rowSpan, 2)
        XCTAssertEqual(table.rows[3].cells[0].text, "")
        XCTAssertEqual(table.rows[4].cells[0].rowSpan, 0)
        lines.remove(at: 4)
        XCTAssertNil(ScannedPartialRows.recognize(in: frame, lines: lines, segments: rules))
    }
}
