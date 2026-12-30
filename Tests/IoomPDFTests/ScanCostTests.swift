import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScanCostTests: XCTestCase {
    func testTSVParsesUnicodeAndRecordBoundariesWithoutLosingWords() {
        let prefix = "5\t1\t1\t2\t9\t1\t"
        let records = ["level\tpage_num", "4\t1\t1\t2\t9", "5\t1\t1",
                       prefix + "10\t10\t16\t10\t95\t中文",
                       prefix + "30\t10\t12\t10\t95\te\u{301}",
                       prefix + "invalid\t10\t12\t10\t95\tbad",
                       prefix + "45\t10\t10\t10\t95\t ",
                       "5\t1\t1\t2\t10\t1\t10\t25\t20\t10\t93\tα\tβ"]
        let size = CGSize(width: 100, height: 100)
        for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"] {
            let lines = ScanTextFallback.lines(tsv: records.joined(separator: separator), pixels: size, size: size)
            XCTAssertEqual(lines.map(\.text), ["中文 e\u{301}", "α β"])
            XCTAssertEqual(lines.first?.wordBoxes?.count, 2)
            XCTAssertEqual(lines.last?.bounds, CGRect(x: 10, y: 25, width: 20, height: 10))
        }
    }

    func testUnreadCellsUseUnorderedCentersAndRespectMergedHeader() throws {
        let grid = TableGrid(columns: [0, 30, 60], rows: [0, 20, 40, 60], verticalRules: nil)
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        table.headerGroup = 1..<2
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8,
                                             bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        let image = try XCTUnwrap(context.makeImage())
        let size = CGSize(width: 60, height: 60)
        let centers = [(40, 50), (40, 20), (10, 30), (10, 40), (40, 10)]
        let lines = centers.compactMap { x, y in
            TextLine(text: "A", bounds: CGRect(x: x - 2, y: y - 2, width: 4, height: 4))
        }
        XCTAssertTrue(table.unreadCells(in: image, size: size, lines: lines).isEmpty)
        XCTAssertEqual(table.unreadCells(in: image, size: size, lines: Array(lines.dropFirst())),
                       [CGRect(x: 30, y: 40, width: 30, height: 20)])
    }
}
