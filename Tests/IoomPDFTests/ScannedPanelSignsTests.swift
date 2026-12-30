import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedPanelSignsTests: XCTestCase {
    private func read(_ text: String, peer: String = "+3.5", precision: String = "10.3",
                      cross: Bool = true, peerCross: Bool = true, dot: Bool = true,
                      overhang: Bool = false) throws -> PaperTable.Cell {
        let size = CGSize(width: 128, height: 96)
        let c = try XCTUnwrap(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(gray: 0, alpha: 1)
        for x in [4, 68] {
            c.fill(CGRect(x: x, y: 77, width: 12, height: 2))
            if x == 4 ? cross : peerCross {
                c.fill(CGRect(x: x + 5, y: 72, width: 2, height: 12))
            }
            c.fill(CGRect(x: x + 16, y: 68, width: 9, height: 16))
            if overhang { c.fill(CGRect(x: x + 16, y: 68, width: 12, height: 2)) }
            if dot || x == 68 { c.fill(CGRect(x: x + 28, y: 82, width: 2, height: 2)) }
            c.fill(CGRect(x: x + 33, y: 68, width: 9, height: 16))
        }
        let rows = [["42.1", "88.5"], [precision, "20.0"], [text, peer]].enumerated().map { r, values in
            let cells = values.enumerated().map { j, value in
                PaperTable.Cell(runs: [.init(text: value, isBold: true, isUnderlined: false)], columnSpan: 1,
                                bounds: CGRect(x: j * 64, y: r * 32, width: 60, height: 30))
            }
            return PaperTable.Row(cells: cells, role: .data, bounds: CGRect(x: 0, y: r * 32, width: 128, height: 30))
        }
        let content = try XCTUnwrap(ScannedCellContent(image: c.makeImage(), size: size))
        return content.verifiedPanelSigns(PaperTable(columnCount: 2, rows: rows)).rows[2].cells[0]
    }

    func testObservedPlusAndDotPreserveMagnitudeAndStyle() throws {
        for overhang in [true, false] {
            let value = try read("46.2", overhang: overhang)
            XCTAssertEqual(value.text, "+6.2")
            XCTAssertTrue(value.runs[0].isBold)
            XCTAssertEqual(try read("+62", overhang: overhang).text, "+6.2")
        }
    }

    func testOtherSignsOrAmbiguousDigitsArePreserved() throws {
        for value in ["$6.2", "#6.2", "-6.2", "46.20", "+6.2%", "4.2", "462", "+612", "+6e2"] {
            XCTAssertEqual(try read(value).text, value)
        }
    }

    func testRequireIndependentPlusPrecisionAndPrintedMarks() throws {
        XCTAssertEqual(try read("+62", peer: "3.5").text, "+62")
        XCTAssertEqual(try read("46.2", peerCross: false).text, "46.2")
        XCTAssertEqual(try read("46.2", cross: false).text, "46.2")
        XCTAssertEqual(try read("+62", dot: false).text, "+62")
        XCTAssertEqual(try read("+62", precision: "1.03").text, "+62")
    }
    // The first measurement and two peers show a repeated sloped digit.
    // Its true label is independent of the OCR token supplied for column one.
    private func witnessed(_ text: String, ink: String = "+", other: String = "+3.7",
                           brokenDigit: Bool = false, precision: String = "32.5",
                           duplicate: Bool = false) throws -> PaperTable.Cell {
        let size = CGSize(width: 192, height: 96)
        let c = try XCTUnwrap(CGContext(data: nil, width: 192, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: size))
        let ratio = text.contains(":")
        for j in 0..<3 {
            let x = 4 + 64 * j
            func fill(_ offset: Int, _ y: Int, _ w: Int, _ h: Int, gray: CGFloat = 0) {
                c.setFillColor(gray: gray, alpha: 1)
                c.fill(CGRect(x: x + offset, y: y, width: w, height: h))
            }
            if !ratio {
                switch j == 0 ? ink : "+" {
                case "$":
                    fill(5, 70, 2, 16)
                    for y in [72, 77, 82] { fill(1, y, 10, 2) }
                    fill(1, 73, 2, 5)
                    fill(9, 78, 2, 5)
                case "#":
                    for x in [3, 8] { fill(x, 72, 2, 12) }
                    for y in [75, 79] { fill(0, y, 12, 2) }
                case "narrow":
                    fill(5, 72, 2, 12)
                    fill(1, 77, 10, 2)
                default:
                    fill(5, 72, 2, 12)
                    fill(0, 77, 12, 2)
                }
            }
            let sloped = j == 2 ? 33 : 16
            fill(sloped, 68, 9, 2)
            for k in 0..<14 { fill(sloped + 7 - k / 2, 70 + k, 2, 1) }
            if brokenDigit && j == 0 { fill(sloped + 2, 69, 1, 1, gray: 1) }
            fill(j == 2 ? 16 : 33, 68, 9, 16)
            fill(28, 82, 2, 2)
            if j == 0 && (ink == ":" || ink == "faint") {
                fill(28, 73, 2, 2, gray: ink == "faint" ? 0.8 : 0)
            }
        }
        let values = [["12.5", "26.0", "31.4"], [precision, "29.3", "37.6"],
                      [text, ratio ? "7.6" : "+7.6", duplicate ? "+7.6" : other]]
        let rows = values.enumerated().map { i, cells in
            PaperTable.Row(cells: cells.enumerated().map { j, value in
                .init(runs: [.init(text: value, isBold: false, isUnderlined: true)], columnSpan: 1,
                      bounds: CGRect(x: (duplicate && j == 2 ? 1 : j) * 64, y: i * 32, width: 60, height: 30))
            }, role: .data, bounds: CGRect(x: 0, y: i * 32, width: 192, height: 30))
        }
        let view = try XCTUnwrap(ScannedCellContent(image: c.makeImage(), size: size))
        return view.verifiedPanelSigns(PaperTable(columnCount: 3, rows: rows)).rows[2].cells[0]
    }

    func testSignNeedsTwoIdenticalPrintedPeersAndIndependentPrecision() throws {
        for sign in ["$", "#"] {
            let token = sign + "7.5"
            let corrected = try witnessed(token)
            XCTAssertEqual(corrected.text, "+7.5")
            XCTAssertTrue(corrected.runs[0].isUnderlined)
            XCTAssertEqual(try witnessed(token, ink: sign).text, token)
            XCTAssertEqual(try witnessed(token, ink: "narrow").text, token)
            XCTAssertEqual(try witnessed(token, other: "3.7").text, token)
            XCTAssertEqual(try witnessed(token, duplicate: true).text, token)
            XCTAssertEqual(try witnessed(token, precision: "32.50").text, token)
        }
    }

    func testAdjacentDigitRequiresExactAgreementInTwoOtherCells() throws {
        XCTAssertEqual(try witnessed("#8.5").text, "+7.5")
        XCTAssertEqual(try witnessed("#8.5", brokenDigit: true).text, "+8.5")
        XCTAssertEqual(try witnessed("#8.5", other: "+3.1").text, "+8.5")
        XCTAssertEqual(try witnessed("#8.5", ink: "#").text, "#8.5")
    }

    func testColonNeedsOneBaselinePointAndTwoDecimalPeersOnBothAxes() throws {
        XCTAssertEqual(try witnessed("7:5", ink: ".", other: "3.7").text, "7.5")
        for ink in [":", "faint"] {
            XCTAssertEqual(try witnessed("7:5", ink: ink, other: "3.7").text, "7:5")
        }
        XCTAssertEqual(try witnessed("7:5", ink: ".", other: "3:7").text, "7:5")
        XCTAssertEqual(try witnessed("7:5", ink: ".", other: "3.7", precision: "32").text, "7:5")
        XCTAssertEqual(try witnessed("7:5:2", ink: ".", other: "3.7").text, "7:5:2")
    }
}
