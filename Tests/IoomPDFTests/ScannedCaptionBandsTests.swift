import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedCaptionBandsTests: XCTestCase {
    private let page = CGRect(x: 0, y: 0, width: 270, height: 360)
    private let caption = CGRect(x: 96, y: 22, width: 78, height: 8)

    private func word(_ text: String, _ x: Int, _ y: Int, width: Int = 18) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func recover(_ words: [TextLine], _ rules: [CGRect], near title: CGRect? = nil,
                         marks: [CGRect] = []) throws -> PaperTable? {
        let c = try XCTUnwrap(CGContext(data: nil, width: 270, height: 360, bitsPerComponent: 8,
                                       bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(page)
        c.translateBy(x: 0, y: page.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(rules + marks)
        let content = try XCTUnwrap(ScannedCellContent(image: c.makeImage(), size: page.size))
        let result = ScannedCaptionBands.recover(near: title ?? caption, page: page, lines: words.reversed(),
                                                  height: 10, content: content, segments: { _ in rules })
        if let result {
            for row in result.table.rows {
                XCTAssertTrue(result.frame.contains(row.bounds))
            }
        }
        return result?.table
    }

    func testShadedHeaderAboveOffsetCaptionRequiresRepeatedPitch() throws {
        let header = CGRect(x: 60, y: 36, width: 150, height: 20)
        let title = CGRect(x: 8, y: 105, width: 39, height: 8)
        let words = [42, 62, 82].flatMap { y in [66, 117, 168].map { x in word("Field", x, y) } }
        let table = try XCTUnwrap(recover(words, [header], near: title))
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertNil(try recover(words, [], near: title))
        XCTAssertNil(try recover(Array(words.dropLast()), [header], near: title))
        let shifted = words.prefix(6) + [66, 117, 168].map { word("Field", $0, 92) }
        XCTAssertNil(try recover(Array(shifted), [header], near: title))
    }

    func testRuledRecordsWrapInBothColumnsWithoutBorrowingFromNextRow() throws {
        let rules = [48, 85, 101, 120].map { CGRect(x: 20, y: $0, width: 230, height: 1) }
        let words = [word("Key", 26, 39), word("Label", 96, 39),
                     word("a", 26, 54), word("first", 96, 54), word("line", 125, 54),
                     word("b", 26, 70), word("more", 96, 70),
                     word("c", 26, 89), word("other", 96, 89),
                     word("d", 26, 106), word("last", 96, 106)]
        let table = try XCTUnwrap(recover(words, rules))
        XCTAssertEqual(table.rectangularRows, [["Key", "Label"], ["a b", "first line more"],
                                               ["c", "other"], ["d", "last"]])
        XCTAssertNil(try recover(words + [word("intruder", 80, 68)], rules))
        XCTAssertNil(try recover(Array(words.dropLast()), rules))
    }

    func testMissingMiddleColumnNeedsIsolatedInkInEveryRow() throws {
        let rules = [50, 90, 190].map { CGRect(x: 25, y: $0, width: 220, height: 1) }
        let words = [word("Name", 34, 66), word("Symbol", 122, 66), word("Unit", 204, 66)]
            + [110, 140, 170].flatMap { [word("Foo", 34, $0), word("Bar", 204, $0)] }
        let marks = [110, 140, 170].map { CGRect(x: 129, y: $0, width: 4, height: 6) }
        let table = try XCTUnwrap(recover(words, rules, marks: marks))
        XCTAssertEqual(table.rectangularRows.last, ["Foo", "", "Bar"])
        XCTAssertEqual(table.rows[1].cells[1].bounds, marks[0])
        XCTAssertNil(try recover(words, rules, marks: Array(marks.dropLast())))
    }

    func testCompactMatrixNeedsIndependentLabelsAndAnUnbrokenDivider() throws {
        let rule = CGRect(x: 105, y: 49, width: 60, height: 1)
        let divider = CGRect(x: 143, y: 36, width: 1, height: 69)
        let matrix = [39, 54, 67, 80, 93].flatMap { y in
            [112, 132, 152].map { x in CGRect(x: x, y: y, width: 5, height: 8) }
        }
        let examples = [word("7", 40, 210, width: 5), word("7", 65, 220, width: 5)]
        let marks = matrix + examples.map(\.bounds)
        let table = try XCTUnwrap(recover(examples, [rule], marks: marks + [divider]))
        XCTAssertEqual(table.rows.count, 5)
        XCTAssertEqual(table.rectangularRows[2], ["7", "7", "7"])
        XCTAssertNil(try recover(examples, [rule], marks: marks))
        XCTAssertNil(try recover([examples[0]], [rule], marks: marks + [divider]))
        XCTAssertNil(try recover(examples + [word("other", 108, 67)], [rule], marks: marks + [divider]))
        XCTAssertNil(try recover(examples, [rule], marks: Array(marks.dropFirst()) + [divider]))
    }

    func testUnruledDictionaryUsesBothMarginsAndPreservesContinuations() {
        let lines = [("Name", "Description"), ("a", "first"), ("", "line"),
                     ("b", "item"), ("c", "third"), ("", "line"), ("d", "last")]
        let bands = lines.enumerated().map { i, pair in
            ScanBand((pair.0.isEmpty ? [] : [word(pair.0, 30, 16 * i)]) + [word(pair.1, 90, 16 * i)])
        }
        let table = ScannedCaptionBands.dictionary(bands, h: 9)
        XCTAssertEqual(table?.rectangularRows[1], ["a", "first line"])
        XCTAssertEqual(table?.rows.count, 5)
        XCTAssertNil(ScannedCaptionBands.dictionary(bands + [ScanBand([word("prose", 60, 150)])], h: 9))
    }

    func testDashCaptionDoesNotMatchRangeOrTextReference() {
        XCTAssertEqual(PageLayout.captionKind("TaBLE 9 — Groupes de colonnes"), .table)
        XCTAssertNil(PageLayout.captionKind("Table 3 – 5"))
        XCTAssertNil(PageLayout.captionKind("Figure 4 — report"))
        XCTAssertNil(PageLayout.captionKind("Table 3 shows the breakdown."))
    }
}
