import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedMetricTableTests: XCTestCase {
    private let frame = CGRect(x: 20, y: 20, width: 222, height: 106)

    private func token(_ text: String, _ x: Int, _ y: Int, _ width: Int = 15) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x - width / 2, y: y - 3, width: width, height: 6))!
    }

    private var records: [TextLine] {
        var lines = [token("Method", 52, 28), token("Dev", 142, 28), token("Test", 202, 28)]
        for (i, x) in [127, 157, 187, 217].enumerated() {
            lines.append(token(i.isMultiple(of: 2) ? "EM" : "F1", x, 39))
            for (r, value) in ["41", "52", "63"].enumerated() {
                lines.append(token(r == 1 && i == 1 ? "-" : value, x, 67 + 14 * r))
            }
        }
        lines.append(token("Baselines", 130, 54, 40))
        for (i, name) in ["A", "B", "C"].enumerated() { lines.append(token(name, 50, 67 + 14 * i)) }
        return lines
    }

    func testGroupedResultsStayInCaptionColumnAndPreserveMissingValues() throws {
        let lines = records + [token("neighbor", 290, 67), token("column", 290, 81)]
        let table = try XCTUnwrap(ScannedMetricTable.recognize(in: frame, lines: lines.reversed(), rules: [21, 46, 119]))
        XCTAssertEqual(table.columnCount, 5)
        XCTAssertEqual(table.rows.map(\.role), [.header, .header, .group, .data, .data, .data])
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(table.rows[2].cells.map(\.columnSpan), [5])
        XCTAssertEqual(table.rectangularRows[4], ["B", "52", "-", "52", "52"])
    }

    func testProseAndUnseparatedColumnsCannotSupplyMetrics() {
        XCTAssertNil(ScannedMetricTable.recognize(in: frame, lines: records, rules: []))
        XCTAssertNil(ScannedMetricTable.recognize(in: frame, lines: records, rules: [21, 119]))
        let prose = records + [token("This line extends into another column", 175, 67, 180)]
        XCTAssertNil(ScannedMetricTable.recognize(in: frame, lines: prose, rules: [21, 46, 119]))
        let irregular = records.filter { $0.bounds.midY < 70 }
        XCTAssertNil(ScannedMetricTable.recognize(in: frame, lines: irregular, rules: [21, 46]))
    }

    func testSingleNumericVoteNeedsHeaderAndAnotherAlignedRow() throws {
        var input = [token("Plan", 52, 30), token("A", 157, 30), token("B", 187, 30), token("C", 217, 30)]
        for y in [50, 64, 78, 92] {
            input += [token("Blue", 52, y), token("12", 157, y), token("36", 217, y)]
        }
        input += [token("24", 187, 50), token("n/a", 187, 92)]
        func parse(_ lines: [TextLine]) -> PaperTable? {
            ScannedMetricTable.recognize(in: frame, lines: lines, rules: [21, 41, 107])
        }
        let table = try XCTUnwrap(parse(input))
        XCTAssertEqual(table.columnCount, 4)
        XCTAssertEqual(table.rectangularRows[1], ["Blue", "12", "24", "36"])
        XCTAssertEqual(table.rectangularRows[2], ["Blue", "12", "", "36"])
        XCTAssertEqual(table.rectangularRows[4], ["Blue", "12", "n/a", "36"])
        XCTAssertNil(parse(input.filter { $0.text != "B" }))
        XCTAssertNil(parse(input.filter { $0.text != "n/a" }))
    }

    func testDamagedRecordRetryRequiresRepeatedEvidenceAndCaption() throws {
        let caption = token("Table 2. Monthly totals", 118, 24, 120)
        var lines = [token("Site", 50, 42), token("A", 110, 42), token("B", 170, 42)]
        for y in [56, 70, 84] {
            lines += [token("35", 50, y), token("42", 110, y), token(y == 56 ? "31" : "*?4", 170, y)]
        }
        let size = CGSize(width: 240, height: 130)
        XCTAssertNil(ScanTextFallback.damagedRecordRegion(lines, size: size, excluding: []))
        lines.insert(caption, at: 0)
        let rect = try XCTUnwrap(ScanTextFallback.damagedRecordRegion(lines, size: size, excluding: []))
        XCTAssertTrue(rect.contains(lines.last!.bounds))
        XCTAssertFalse(rect.intersects(caption.bounds))
        XCTAssertNil(ScanTextFallback.damagedRecordRegion(Array(lines.dropLast(3)), size: size, excluding: []))
    }
}
