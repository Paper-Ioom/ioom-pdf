import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedTextGridTests: XCTestCase {
    private func detect(omitBar: Bool = false, dashes: Bool = true, bodyRules: Bool = true,
                        fused: String = "two|middle", excluding: [ScannedTable] = []) throws -> ScannedTable? {
        let size = CGSize(width: 240, height: 200)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 720, height: 600, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.translateBy(x: 0, y: 600)
        ctx.scaleBy(x: 3, y: -3)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(gray: 0, alpha: 1)
        var lines: [TextLine] = []
        func token(_ text: String, _ x: Int, _ y: Int, _ width: Int) {
            lines.append(TextLine(text: text, bounds: CGRect(x: x, y: y - 4, width: width, height: 8))!)
        }
        for y in [20, 50, 80, 110, 160] where bodyRules || y <= 50 || y == 160 {
            if dashes {
                for x in stride(from: 20, to: 200, by: 4) {
                    ctx.fill(CGRect(x: x, y: y, width: 3, height: 1))
                }
            }
            token("+", 20, y, 4)
            token("+", 60, y, 4)
        }
        for y in [35, 65, 95, 125, 144] {
            for x in [20, 59, 193] where !(omitBar && y == 95 && x == 59) {
                ctx.fill(CGRect(x: CGFloat(x), y: CGFloat(y - 5), width: 0.6, height: 10))
            }
            token("|", 20, y, 1)
            token("|", 193, y, 1)
        }
        token("ID", 25, 35, 16)
        token("Description", 68, 35, 60)
        token("one", 25, 65, 20)
        token("|first", 59, 65, 35)
        token(fused, 36, 95, 63)
        token("three", 25, 125, 25)
        token("last", 68, 125, 20)
        token("[note]", 59, 144, 26)
        return ScannedTextGrid.detect(in: try XCTUnwrap(ctx.makeImage()), size: size, lines: lines.reversed(),
                                      excluding: excluding)
    }

    func testPhysicalRulesAndRepeatedKeysAgreeOnWrappedText() throws {
        for ruled in [false, true] {
            let grid = try XCTUnwrap(detect(bodyRules: ruled))
            XCTAssertEqual(grid.inferred?.rectangularRows, [
                ["ID", "Description"], ["one", "first"], ["two", "middle"], ["three", "last [note]"]
            ])
            XCTAssertNil(try detect(bodyRules: ruled, excluding: [grid]))
        }
    }

    func testTextAloneCannotInventGridOrSplitUnreadWord() throws {
        XCTAssertNil(try detect(omitBar: true))
        XCTAssertNil(try detect(dashes: false))
        XCTAssertNil(try detect(fused: "unreadable"))
    }
}
