import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedTableRegionTests: XCTestCase {
    private func word(_ text: String, _ x: Int, _ y: Int, _ width: Int = 18, _ height: Int = 8) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }

    func testCompactCandidateEitherSideAndNoTruncation() throws {
        let page = CGRect(x: 0, y: 0, width: 400, height: 600)
        let lines = [90, 104, 118].flatMap { y in
            [word("12", 165, y, 10), word("36", 195, y, 10), word("52", 225, y, 10)]
        }
        for below in [true, false] {
            let caption = CGRect(x: 156, y: below ? 72 : 136, width: 88, height: 8)
            let region = try XCTUnwrap(ScannedTableRegion.compact(near: caption, lines: lines.reversed(),
                                                                  below: below, page: page))
            XCTAssertTrue(lines.allSatisfy { region.contains($0.bounds) })
            XCTAssertFalse(region.intersects(caption))
            XCTAssertNil(ScannedTableRegion.compact(near: caption, lines: lines + [word("label", 104, 104, 28)],
                                                    below: below, page: page))
        }
    }

    func testContentsNeedsAContinuedSequenceWithAlignedPageNumbers() {
        func entry(_ i: Int, _ page: Int, _ x: Int = 264) -> ScanBand {
            var line = [word("3.\(i)", 38, i * 16), word("Heading", 72, i * 16, 50), word("\(page)", x, i * 16)]
            if i >= 4 { line.append(word("\(i)", 12, i * 16, 5)) }
            return ScanBand(line)
        }
        let list = (1...5).map { entry($0, $0 + 12) }
        XCTAssertTrue(ScannedTableRegion.continuesContents(list, start: 3))
        XCTAssertFalse(ScannedTableRegion.continuesContents(list, start: 2))
        XCTAssertFalse(ScannedTableRegion.continuesContents(list.dropLast() + [entry(5, 12)], start: 3))
        XCTAssertFalse(ScannedTableRegion.continuesContents(list.dropLast() + [entry(5, 17, 210)], start: 3))
        XCTAssertFalse(ScannedTableRegion.continuesContents(list.dropLast() + [entry(8, 20)], start: 3))
    }

    func testWrappedCaptionRequiresTextMatchAndDistinctLeafLabels() throws {
        func row(_ a: String, _ b: String, _ y: Int, _ role: PaperTable.Row.Role = .data) -> PaperTable.Row {
            let cells = [a, b].map { label in
                PaperTable.Cell(runs: [.init(text: label, isBold: false, isUnderlined: false)],
                                columnSpan: 1, bounds: nil)
            }
            return .init(cells: cells, role: role, bounds: CGRect(x: 10, y: y, width: 170, height: 14))
        }
        let frame = CGRect(x: 10, y: 20, width: 170, height: 56)
        let caption = CGRect(x: 12, y: 9, width: 126, height: 22)
        let intro = row("Daily", "change", 20, .header)
        let data = [row("0.3", "1.5", 48), row("0.7", "2.2", 62)]
        let table = PaperTable(columnCount: 2, rows: [intro, row("A", "B", 34)] + data)
        let text = "Table 6. Daily change"
        let (rect, clipped) = try XCTUnwrap(ScannedTableRegion.excludeCaption(caption, text: text,
                                                                            frame: frame, table: table))
        XCTAssertEqual(rect.minY, 34)
        XCTAssertEqual(clipped.rows.map(\.role), [.header, .data, .data])
        XCTAssertEqual(clipped.rectangularRows, [["A", "B"], ["0.3", "1.5"], ["0.7", "2.2"]])
        XCTAssertNil(ScannedTableRegion.excludeCaption(caption, text: "Table 6. Daily report", frame: frame,
                                                       table: table))
        let headerless = PaperTable(columnCount: 2, rows: [intro, row("1", "2", 34)] + data)
        XCTAssertNil(ScannedTableRegion.excludeCaption(caption, text: text, frame: frame, table: headerless))
    }
}
