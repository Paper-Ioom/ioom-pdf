import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedShortTableTests: XCTestCase {
    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 18) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func numeric(_ lines: [TextLine], width: CGFloat = 120, bottom: CGFloat = 46,
                         extra: [CGRect] = []) -> PaperTable? {
        let frame = CGRect(x: 8, y: 8, width: width + 4, height: bottom - 5)
        let rules = [10, 26, bottom].map { CGRect(x: 10, y: $0, width: width, height: 1) }
        return ScannedShortTable.recognize(in: frame, lines: lines, segments: rules + extra,
                                           image: nil, size: CGSize(width: 200, height: 300))?.table
    }

    func testTwoRecordsStayInTheirCaptionedCrop() {
        let lines = [line("Mean", 28, 14, 24), line("Median", 84, 14, 32),
                     line("1.2", 13, 28), line("× 10", 34, 28), line("2.3", 82, 28),
                     line("1.234", 13, 37, 30), line("4.567", 82, 37, 30),
                     line("Table 7", 28, 55), line("Other", 80, 75)]
        XCTAssertEqual(numeric(lines)?.rectangularRows, [["Mean", "Median"], ["1.2 × 10", "2.3"], ["1.234", "4.567"]])
        XCTAssertNil(numeric(lines.filter { $0.text != "4.567" }))
        XCTAssertNil(numeric(lines + [line("extra", 58, 37, 30)]))
        XCTAssertNil(numeric(lines + [line("1", 129.5, 37, 1)]))
        XCTAssertNil(numeric(lines + [line("1", 9, 37, 1)]))
        XCTAssertNil(numeric(lines, extra: [CGRect(x: 10, y: 68, width: 120, height: 1)]))
    }

    func testSingleColumnNeedsThreeRecordsAndNoProse() {
        let rows = [line("Amount", 22, 14, 36), line("1.20", 30, 28),
                    line("2.30", 30, 39), line("3.40", 30, 50)]
        XCTAssertEqual(numeric(rows, width: 60, bottom: 61)?.columnCount, 1)
        XCTAssertNil(numeric(Array(rows.dropLast()), width: 60, bottom: 50))
        XCTAssertNil(numeric(Array(rows.dropLast()) + [line("see page 3", 15, 50, 48)], width: 60, bottom: 61))
        XCTAssertNil(numeric(rows, width: 120, bottom: 61))
    }

    func testAmbiguousNumbersAndNarrowProseAreRejected() {
        let header = line("Amount", 22, 14, 36)
        let pairs = [28, 39, 50].flatMap { y in
            [line("12", 14, CGFloat(y)), line("34", 46, CGFloat(y))]
        }
        XCTAssertNil(numeric([header] + pairs, width: 60, bottom: 61))
        XCTAssertNil(numeric([header, line("text", 30, 28), line("rows", 30, 39), line("only", 30, 50)],
                             width: 60, bottom: 61))
    }

    func testMovingEdgesAndMergedCellsRequireVerticalInk() throws {
        let size = CGSize(width: 180, height: 100)
        let context = try XCTUnwrap(CGContext(data: nil, width: 540, height: 300, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.scaleBy(x: 3, y: 3)
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let frame = CGRect(x: 8, y: 8, width: 154, height: 53)
        let rules = [CGRect(x: 10, y: 10, width: 120, height: 1), CGRect(x: 10, y: 58, width: 150, height: 1)]
        let lines = [line("A", 18, 12), line("B", 55, 12), line("C", 98, 12),
                     line("Summary", 18, 24, 80), line("Subtotal", 18, 36, 55), line("75", 120, 36),
                     line("Total", 18, 48), line("25", 65, 48), line("100", 120, 48)]
        func result(extra: [TextLine] = []) -> PaperTable? {
            ScannedShortTable.recognize(in: frame, lines: lines + extra, segments: rules, image: context.makeImage(), size: size)?.table
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(rules)
        XCTAssertNil(result())
        let edges = [[10, 50, 90, 130], [10, 150], [10, 100, 160], [10, 50, 100, 160]]
        for (i, columns) in edges.enumerated() {
            for x in columns { context.fill(CGRect(x: x, y: 10 + i * 12, width: 1, height: 12)) }
        }
        let table = try XCTUnwrap(result())
        XCTAssertEqual(table.rows.map { $0.cells.map(\.columnSpan) }, [[1, 1, 1], [3], [2, 1], [1, 1, 1]])
        XCTAssertEqual(table.rectangularRows[2], ["Subtotal", "", "75"])
        XCTAssertNotNil(result(extra: [line("|", 50, 12, 1), line("!", 130, 12, 1)]))
        XCTAssertNil(result(extra: [line("!", 42, 12, 1)]))
        XCTAssertNil(result(extra: [line("|", 50, 24, 1)]))
        let acrossGap = try XCTUnwrap(TextLine(text: "|", bounds: CGRect(x: 50, y: 12, width: 1, height: 20)))
        XCTAssertNil(result(extra: [acrossGap]))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 9, y: 23, width: 3, height: 10))
        XCTAssertNil(result())
    }
}
