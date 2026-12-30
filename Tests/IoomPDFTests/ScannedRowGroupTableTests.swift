import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedRowGroupTableTests: XCTestCase {
    func testPartialRulesRequireBothVerticalBordersAndARealGap() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.scaleBy(x: 3, y: 3)
        ctx.translateBy(x: 0, y: 100)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        ctx.setFillColor(gray: 0, alpha: 1)
        var rules: [CGRect] = [], lines: [TextLine] = []
        for i in 0...5 {
            let x = i == 2 || i == 4 ? 60 : 10
            rules.append(CGRect(x: x, y: 10 + 12 * i, width: 160 - x, height: 1))
            if i == 5 { break }
            for j in 0..<3 where j > 0 || i == 0 {
                let rect = CGRect(x: 18 + 50 * j, y: 12 + 12 * i, width: 20, height: 8)
                lines.append(try XCTUnwrap(TextLine(text: "Data", bounds: rect)))
            }
        }
        func table() -> PaperTable? {
            ScannedRowGroupTable.recognize(in: CGRect(x: 8, y: 8, width: 154, height: 65),
                lines: lines, segments: rules, image: ctx.makeImage(), size: CGSize(width: 200, height: 100))?.table
        }
        ctx.fill(rules)
        XCTAssertNil(table())
        for x in [10, 60, 110, 160] { ctx.fill(CGRect(x: x, y: 10, width: 1, height: 61)) }
        XCTAssertEqual(try XCTUnwrap(table()).rows.map { $0.cells[0].rowSpan }, [nil, 2, 0, 2, 0])
        ctx.fill(CGRect(x: 10, y: 34, width: 50, height: 1))
        XCTAssertNil(table())
    }
}
