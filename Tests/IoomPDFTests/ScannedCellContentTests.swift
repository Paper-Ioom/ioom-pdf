import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedCellContentTests: XCTestCase {
    private let cell = CGRect(x: 0, y: 0, width: 36, height: 80)

    private func content(_ draw: (CGContext) -> Void) throws -> ScannedCellContent {
        let c = try XCTUnwrap(CGContext(data: nil, width: 36, height: 80, bitsPerComponent: 8,
                                       bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(cell)
        c.translateBy(x: 0, y: cell.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 0, alpha: 1)
        draw(c)
        return try XCTUnwrap(ScannedCellContent(image: c.makeImage(), size: cell.size))
    }

    private func line(_ text: String, _ y: Int = 24) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: 4, y: y, width: 28, height: 7))!
    }

    func testIndicatorsRequireSingleOpenRingAndPreserveDigits() throws {
        let rect = CGRect(x: 0, y: 18, width: 36, height: 26)
        for shape in ["ring", "solid", "pair"] {
            let pixels = try content { c in
                c.fill(CGRect(x: 0, y: 19, width: 36, height: 1))
                c.setStrokeColor(gray: 0.42, alpha: 1)
                c.setLineWidth(2)
                let oval = CGRect(x: 10, y: 23, width: 15, height: 16)
                c.strokeEllipse(in: oval)
                if shape == "solid" { c.fillEllipse(in: oval) }
                if shape == "pair" { c.fill(CGRect(x: 3, y: 26, width: 2, height: 10)) }
            }
            for candidate in ["oO", "Oo", "10)", "fe)", "o"] {
                XCTAssertEqual(pixels.indicator(candidate, in: rect), shape == "ring" ? "O" : nil)
            }
            XCTAssertNil(pixels.indicator("0", in: rect))
            XCTAssertNil(pixels.indicator("x", in: rect))
        }
    }

    func testIndicatorCrossHasLongerDescendingStroke() throws {
        for symmetric in [true, false] {
            let pixels = try content { c in
                for i in 0..<16 {
                    c.fill(CGRect(x: 24 - i, y: 23 + i, width: 2, height: 1))
                    if symmetric || i < 14 {
                        let x = symmetric ? 9 + i : 12 + 2 * i / 3
                        c.fill(CGRect(x: x, y: 23 + i, width: 2, height: 1))
                    }
                }
            }
            XCTAssertEqual(pixels.indicator("x", in: cell), symmetric ? nil : "✗")
            XCTAssertNil(pixels.indicator("oO", in: cell))
        }
    }

    func testArrowNeedsBothShaftAndHead() throws {
        for shaft in [true, false] {
            let pixels = try content { c in
                for i in 0...5 {
                    c.fill(CGRect(x: 20 + i, y: 30 - i, width: 2, height: 1))
                    c.fill(CGRect(x: 20 + i, y: 20 + i, width: 2, height: 1))
                }
                if shaft { c.fill(CGRect(x: 6, y: 25, width: 20, height: 1)) }
            }
            XCTAssertEqual(pixels.text([], in: cell), shaft ? "→" : nil)
            XCTAssertEqual(pixels.text([line(">")], in: cell), shaft ? "→" : ">")
        }
        let dash = try content { $0.fill(CGRect(x: 6, y: 25, width: 20, height: 2)) }
        XCTAssertEqual(dash.text([line("—")], in: cell), "—")
    }

    func testUnitRequiresOpenBowlAndDescender() throws {
        for shape in ["μ", "p", "u"] {
            let pixels = try content { c in
                c.fill(CGRect(x: 4, y: 12, width: 2, height: 16))
                c.fill(CGRect(x: 10, y: 16, width: 2, height: shape == "u" ? 12 : 16))
                c.fill(CGRect(x: 18, y: 16, width: 2, height: 12))
                c.fill(CGRect(x: 10, y: 26, width: 10, height: 2))
                if shape == "p" { c.fill(CGRect(x: 10, y: 16, width: 10, height: 2)) }
                c.fill(CGRect(x: 24, y: 12, width: 2, height: 16))
                c.fill(CGRect(x: 24, y: 26, width: 8, height: 2))
            }
            for original in ["1pL", "1 ul", "1wL"] {
                XCTAssertEqual(pixels.text([line(original)], in: cell), shape == "μ" ? "1 μL" : original)
            }
            XCTAssertEqual(pixels.text([line("pL")], in: cell), "pL")
        }
    }

    func testCurrencyCrossbarsArePreserved() throws {
        for bars in [true, false] {
            let pixels = try content { c in
                c.fill(CGRect(x: 7, y: 20, width: 3, height: 20))
                for y in [20, 37] { c.fill(CGRect(x: 7, y: y, width: 16, height: 3)) }
                if bars {
                    for y in [26, 32] { c.fill(CGRect(x: 5, y: y, width: 14, height: 2)) }
                }
            }
            XCTAssertEqual(pixels.text([line("€")], in: cell), bars ? "€" : "C")
        }
    }

    func testCaptionPreservedAndPrintedLabelsNotRemoved() throws {
        let lines = [line("First line", 5), line("Second line", 15), line("&", 33), line("X", 44), line("ab", 57)]
        for illustration in [true, false] {
            let pixels = try content { c in
                c.setFillColor(gray: illustration ? 0.5 : 0, alpha: 1)
                c.fill(CGRect(x: 7, y: 32, width: 8, height: 34))
            }
            let text = pixels.text(lines, in: cell)
            XCTAssertEqual(text, illustration ? "First line Second line" : "First line Second line & X ab")
        }
    }
}
