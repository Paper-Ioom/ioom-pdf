import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedTableTitleTests: XCTestCase {
    private func line(_ text: String, _ x: Int, _ y: Int, _ width: Int = 30) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func matches(_ text: String, before: Bool = false, wrapped: Bool = false,
                         offset: Int = 0, extra: Int = 0, noTable: Bool = false) -> Bool {
        let y = wrapped ? 55 : 44
        var lines = [line(text, 40 + offset, 20, 220),
                     line("This is a normal line of prose at full width.", 40, 160, 220)]
        if before { lines.append(line("Previous prose continues directly into", 40, 10, 220)) }
        if wrapped { lines.append(line("after normalization.", 40, 31, 75)) }
        if !noTable {
            lines += [line("Run", 52, y), line("Rate", 138, y), line("Time", 215, y),
                      line("Test A", 52, y + 13), line("1.5", 138, y + 13), line("27", 215, y + 13),
                      line("Test B", 52, y + 37), line("2.4", 138 + extra, y + 37), line("38", 215, y + 37)]
            if wrapped { lines.append(line("continued", 52, y + 25)) }
        }
        let page = PageLayout(lines: lines, size: CGSize(width: 300, height: 190))
        let index = page.lines.firstIndex { $0.text == text }!
        return page.scannedTableTitle(at: index)
    }

    func testDetachedTitlesAboveNumericColumns() {
        XCTAssertTrue(matches("Table 7 Measured rates"))
        XCTAssertTrue(matches("TABLE 3.4 Daily results for two sites", wrapped: true))
        XCTAssertNil(PageLayout.captionKind("Table 7 Measured rates"))
        XCTAssertEqual(PageLayout.captionKind("Table 7. Measured rates"), .table)
    }

    func testUnpunctuatedReferencesNeedIndependentLayoutEvidence() {
        XCTAssertFalse(matches("Table 5 shows the prediction error"))
        XCTAssertFalse(matches("Table 5 and Table 6 are compared"))
        XCTAssertFalse(matches("Table 5 Overall averages", noTable: true))
        XCTAssertFalse(matches("Table 5 Overall averages", before: true))
        XCTAssertFalse(matches("Table 5 Overall averages", extra: 21))
        XCTAssertFalse(matches("Table 5 Overall averages", offset: 48))
    }
}
