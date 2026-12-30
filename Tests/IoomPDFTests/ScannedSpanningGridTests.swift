import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedSpanningGridTests: XCTestCase {
    private enum Fault {
        case none, ordinary, openSide, brokenLine, missedInk, staleRule, nonRectangular, crossingWord, empty
    }

    private func read(_ fault: Fault = .none, scale: Int = 2, thick: Bool = false,
                      pipes: Bool = false, secondStrokeStart: Int? = nil) throws -> PaperTable? {
        let frame = CGRect(x: 5, y: 5, width: 186, height: 118)
        let size = CGSize(width: 196, height: 128)
        let c = try XCTUnwrap(CGContext(data: nil, width: Int(size.width) * scale,
                                      height: Int(size.height) * scale, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.translateBy(x: 0, y: size.height * CGFloat(scale))
        c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(gray: 0, alpha: 1)
        let weight = thick ? 2 : 1
        var rules: [CGRect] = []
        for x in [8, 68, 108, 148, 188] {
            let start = (fault != .ordinary && (x == 108 || x == 148)) ? 28 : 8
            let end = fault == .openSide && x == 188 ? 92 : 120
            c.fill(CGRect(x: x, y: start, width: weight, height: end - start))
        }
        if let start = secondStrokeStart {
            c.fill(CGRect(x: 110, y: start, width: 1, height: 120 - start))
        }
        for y in [8, 28, 52, 74, 96, 120] {
            var left = y == 28 ? 68 : 8
            var right = (y == 74 || y == 96) ? 148 : 188
            if fault == .ordinary { left = 8; right = 188 }
            if fault == .brokenLine && y == 74 { right = 122 }
            if fault == .nonRectangular && y == 28 { left = 108 }
            if fault != .staleRule || y != 96 {
                let end = fault == .missedInk && y == 74 ? 188 : right
                c.fill(CGRect(x: left, y: y, width: end - left + weight, height: weight))
            }
            for dy in 0..<weight {
                rules.append(CGRect(x: left, y: y + dy, width: right - left + weight, height: 1))
            }
        }
        var words: [TextLine] = []
        func word(_ text: String, _ x: Int, _ y: Int, _ width: Int = 14) {
            words.append(TextLine(text: text, bounds: CGRect(x: x - width / 2, y: y - 3, width: width, height: 6))!)
        }
        word("Label", 38, 30)
        if pipes {
            word("X", 96, 18)
            word("|", 108, 18, 2) // The divider starts below the merged heading.
            word("Y", 122, 18)
            word("|", 139, 63, 2) // Content inside a body cell.
            word("|", 148, 63, 2) // Actual vertical rule.
        } else {
            word("Measurements", 128, 18, 66)
        }
        for (j, label) in ["North", "South", "West"].enumerated() { word(label, 88 + j * 40, 40) }
        for (i, y) in [63, 85, 107].enumerated() {
            word("Record", 38, y - 4, 28)
            word("part", 29, y + 4)
            word(String(i), 47, y + 4, 5)
            word("12", 88, y)
            word("34", 128, y)
        }
        word("first", 168, 80)
        word("last", 168, 91)
        if secondStrokeStart != nil {
            words.append(TextLine(text: "I", bounds: CGRect(x: 109, y: 54, width: 1, height: 19))!)
            word("I", 101, 63, 1)
        }
        if fault == .crossingWord { word("overlap", 107, 86, 26) }
        if fault == .empty { words.removeAll() }
        return ScannedSpanningGrid.recognize(in: frame, lines: words.reversed(), segments: rules.reversed(),
                                            image: try XCTUnwrap(c.makeImage()), size: size)?.table
    }

    func testGroupedColumnsAndWrappedRecordsFollowRuleExtents() throws {
        for scale in 1...3 {
            for thick in [true, false] {
                let table = try XCTUnwrap(read(scale: scale, thick: thick))
                XCTAssertEqual(table.columnCount, 4)
                XCTAssertEqual(table.rows.map(\.role), [.header, .header, .data, .data, .data])
                XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 3])
                XCTAssertEqual(table.rows[0].cells[0].rowSpan, 2)
                XCTAssertEqual(table.rows[1].cells[0].rowSpan, 0)
                XCTAssertEqual(table.rows[2].cells[3].rowSpan, 3)
                XCTAssertEqual(table.rows[3].cells[3].rowSpan, 0)
                XCTAssertEqual(table.rows[4].cells[3].rowSpan, 0)
                XCTAssertEqual(table.rectangularRows[2], ["Record part 0", "12", "34", "first last"])
                XCTAssertEqual(table.rectangularRows[3], ["Record part 1", "12", "34", ""])
            }
        }
    }

    func testOnlyPipesOnPhysicalDividersAreDiscarded() throws {
        let table = try XCTUnwrap(read(pipes: true))
        XCTAssertEqual(table.rectangularRows[0][1], "X | Y")
        XCTAssertEqual(table.rectangularRows[2][2], "34 |")
        XCTAssertEqual(table.rectangularRows[2][3], "first last")
    }

    func testDoubleRuleNeedsMatchingExtentsAndPreservesAnInteriorLetter() throws {
        let table = try XCTUnwrap(read(secondStrokeStart: 28))
        XCTAssertEqual(table.columnCount, 4)
        XCTAssertEqual(table.rectangularRows[2][1], "12 I")
        XCTAssertEqual(table.rectangularRows[2][2], "34")
        XCTAssertNil(try read(secondStrokeStart: 52))
    }

    func testUnreliableGridsDoNotAcquireSpans() throws {
        for fault in [Fault.ordinary, .openSide, .brokenLine, .missedInk, .staleRule, .nonRectangular,
                      .crossingWord, .empty] {
            XCTAssertNil(try read(fault), "\(fault)")
        }
    }
}
