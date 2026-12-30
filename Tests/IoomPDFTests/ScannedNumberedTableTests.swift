import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedNumberedTableTests: XCTestCase {
    private func sample(columns: Int = 3) throws -> (CGImage, [TextLine]) {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 310, height: 180, bitsPerComponent: 8,
                                         bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let pixels = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        pixels.initialize(repeating: 255, count: ctx.bytesPerRow * ctx.height)
        var words: [TextLine] = []
        for i in 0...9 {
            let y = 12 + i * 16
            func mark(_ x: Int, _ width: Int, _ text: String?) throws {
                for v in y..<(y + 8) {
                    for u in x..<(x + width) { pixels[v * ctx.bytesPerRow + u] = 0 }
                }
                if let text {
                    words.append(try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))))
                }
            }
            if i == 0 {
                try mark(20, 20, "Item")
            } else {
                try mark(29, 11, i == 8 ? nil : (i == 9 ? "77" : String(40 + i)))
            }
            try mark(70, 44, "Field")
            if columns >= 3 { try mark(145, 50, "Description") }
            if columns >= 4 { try mark(240, 30, "Extra") }
        }
        return (try XCTUnwrap(ctx.makeImage()), words)
    }

    func testSerialEvidenceDoesNotSupplyOrRewriteNumbers() throws {
        let (image, words) = try sample()
        let size = CGSize(width: 310, height: 180)
        let grid = try XCTUnwrap(ScannedTextGrid.numbered(in: image, size: size, lines: words,
                                                         excluding: [], fallback: nil, session: nil))
        let rows = try XCTUnwrap(grid.inferred?.rows)
        XCTAssertEqual(rows.count, 10)
        XCTAssertEqual(rows[0].cells.count, 3)
        XCTAssertEqual(rows[8].cells[0].text, "")
        XCTAssertEqual(rows[9].cells[0].text, "77")
        XCTAssertNil(ScannedTextGrid.numbered(in: image, size: size, lines: words,
                                               excluding: [grid], fallback: nil, session: nil))
    }

    func testLineNumbersAndExtraColumnsCannotFormThreeFields() throws {
        for columns in [2, 4] {
            let (image, words) = try sample(columns: columns)
            XCTAssertNil(ScannedTextGrid.numbered(in: image, size: CGSize(width: 310, height: 180), lines: words,
                                                   excluding: [], fallback: nil, session: nil))
        }
    }
}
