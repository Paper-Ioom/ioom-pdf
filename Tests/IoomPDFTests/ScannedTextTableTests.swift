import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedTextTableTests: XCTestCase {
    private let frame = CGRect(x: 5, y: 10, width: 192, height: 90)
    private var rules: [CGRect] {
        [12, 30, 31, 97].map { CGRect(x: 7, y: $0, width: 188, height: 1) }
    }

    private func lines(rightOffset: CGFloat = 0) -> [TextLine] {
        func token(_ text: String, _ x: CGFloat, _ width: CGFloat, _ y: CGFloat) -> TextLine {
            TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
        }
        var words = [token("City", 14, 22, 18), token("Wind", 78, 21, 18),
                     token("speed", 102, 23, 18), token("Season", 150, 35, 18)]
        for i in 0..<4 {
            let y = 36 + CGFloat(i) * 15
            let w = CGFloat(9 + 3 * i)
            var name = token("New York", 14, 49, y)
            name.wordBoxes = [CGRect(x: 14, y: y, width: 22, height: 8),
                              CGRect(x: 39, y: y, width: 24, height: 8)]
            words.append(i == 0 ? name : token("Paris", 14, 23, y))
            words.append(token("mild", 125 - w, w, y))
            words.append(token("spring", 150 + (i == 2 ? rightOffset : 0), 30, y))
        }
        return words
    }

    func testSharedGuttersPreserveNamesAndRightAlignedText() throws {
        let result = try XCTUnwrap(ScannedTextTable.recognize(in: frame, lines: lines().reversed(), segments: rules))
        XCTAssertEqual(result.table.columnCount, 3)
        XCTAssertEqual(result.table.rows.count, 5)
        XCTAssertEqual(result.table.rows.first?.role, .header)
        XCTAssertEqual(result.table.rectangularRows[0], ["City", "Wind speed", "Season"])
        XCTAssertEqual(result.table.rectangularRows[1], ["New York", "mild", "spring"])
    }

    func testUnruledMatrixCanRecoverACroppedLabelColumn() throws {
        let caption = CGRect(x: 75, y: 0, width: 55, height: 10)
        let clipped = CGRect(x: 60, y: 18, width: 130, height: 71)
        func word(_ text: String, _ x: Int, _ y: Int) -> TextLine {
            TextLine(text: text, bounds: CGRect(x: x, y: y, width: 27, height: 8))!
        }
        var field = [word("Area", 14, 19), word("Land", 84, 19), word("Sea", 157, 19)]
        for i in 1...4 {
            let y = 19 + 15 * i
            field += [word("North", 14, y), word("15", 84, y), word("20", 157, y)]
        }
        let result = try XCTUnwrap(ScannedTextTable.unruled(in: clipped, caption: caption, lines: field))
        XCTAssertEqual(result.table.rectangularRows[1], ["North", "15", "20"])
        XCTAssertLessThan(result.frame.minX, clipped.minX)
        XCTAssertNil(ScannedTextTable.unruled(in: clipped, caption: caption, lines: field.dropLast()))
        field[5] = word("mild", 157, 34)
        XCTAssertNil(ScannedTextTable.unruled(in: clipped, caption: caption, lines: field))
    }

    func testBrokenDecimalNeedsAlignedPrintedPointsAndExactGlyphCounts() throws {
        let size = CGSize(width: 230, height: 140)
        let frame = CGRect(x: 16, y: 17, width: 186, height: 103)
        let caption = CGRect(x: 60, y: 0, width: 80, height: 9)
        func parse(shift: Int = 0, extra: Bool = false) throws -> [[String]]? {
            let context = try XCTUnwrap(CGContext(data: nil, width: 230, height: 140, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(gray: 0, alpha: 1)
            func token(_ text: String, _ x: Int, _ y: Int, _ width: Int) -> TextLine {
                TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 14))!
            }
            var lines = [token("Area", 16, 18, 36), token("Rate", 138, 18, 58)]
            for (i, pair) in [(1, 5), (2, 3), (3, 1)].enumerated() {
                let y = 46 + 28 * i, point = 150 + (i == 1 ? shift : 0)
                let left = point - 8 * pair.0
                lines.append(token("West", 16, y, 34))
                for j in 0..<pair.0 { context.fill(CGRect(x: left + 8 * j, y: y, width: 6, height: 14)) }
                context.fill(CGRect(x: point, y: y + 12, width: 2, height: 2))
                for j in 0..<pair.1 { context.fill(CGRect(x: point + 4 + 8 * j, y: y, width: 6, height: 14)) }
                let prefix = String(repeating: "1", count: pair.0) + "."
                if i == 0 {
                    lines.append(token(prefix + "111", left, y, 34))
                    lines.append(token(extra ? "111" : "11", point + 28, y, 14))
                } else {
                    let text = prefix + String(repeating: "1", count: pair.1)
                    lines.append(token(text, left, y, 8 * (pair.0 + pair.1) + 2))
                }
            }
            let content = try XCTUnwrap(ScannedCellContent(image: context.makeImage(), size: size))
            return ScannedTextTable.unruled(in: frame, caption: caption, lines: lines,
                                            content: content)?.table.rectangularRows
        }
        XCTAssertEqual(try parse()?[1], ["West", "1.11111"])
        XCTAssertNil(try parse(shift: 4))
        XCTAssertNil(try parse(extra: true))
    }

    func testUnruledTextAndDistantCaptionsDoNotExpandTheCrop() {
        let caption = CGRect(x: 50, y: 0, width: 60, height: 8)
        let frame = CGRect(x: 10, y: 16, width: 180, height: 76)
        XCTAssertNil(ScannedTextTable.unruled(in: frame, caption: caption, lines: lines()))
        XCTAssertNil(ScannedTextTable.unruled(in: frame, caption: caption.offsetBy(dx: 0, dy: 160),
                                              lines: lines()))
    }

    func testRejectsIncompleteUnalignedAndAmbiguousRecords() {
        XCTAssertNil(ScannedTextTable.recognize(in: frame, lines: lines().dropLast(), segments: rules))
        XCTAssertNil(ScannedTextTable.recognize(in: frame, lines: lines(rightOffset: 9), segments: rules))
        XCTAssertNil(ScannedTextTable.recognize(in: frame, lines: lines(), segments: Array(rules.dropFirst())))
        let extra = CGRect(x: 7, y: 70, width: 188, height: 1)
        XCTAssertNil(ScannedTextTable.recognize(in: frame, lines: lines(), segments: Array(rules.prefix(3)) + [extra, rules[3]]))
    }
}
