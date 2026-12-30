import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedNumbersTests: XCTestCase {
    // Deliberately substitute OCR strings after drawing, independently of
    // the platform OCR provider, fonts and its installed language packs.
    private func read(_ pairs: [(String, String)], scale: Int = 1, tight: Bool = false,
                      faint: Bool = false, sparse: Bool = false) throws -> PaperTable {
        let size = CGSize(width: 100, height: 30 * pairs.count)
        let c = try XCTUnwrap(CGContext(data: nil, width: Int(size.width) * scale,
                                       height: Int(size.height) * scale, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.translateBy(x: 0, y: CGFloat(scale) * size.height)
        c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(gray: faint ? 0.85 : 0, alpha: 1)
        let rows = pairs.enumerated().map { i, pair -> PaperTable.Row in
            let y = 30 * i + 5
            var x = 6
            func bar(_ a: Int, _ b: Int, _ w: Int, _ h: Int) {
                c.fill(CGRect(x: x + a, y: y + b, width: w, height: h))
            }
            for marker in pair.0 {
                switch marker {
                case "7", "T":
                    // T denotes a 7 with one missing sample at the top left.
                    bar(marker == "T" ? 1 : 0, 0, marker == "T" ? 9 : 10, 1)
                    bar(0, 1, 10, 1)
                    for j in 2..<18 { bar(8 - j / 3, j, 2, 1) }
                    x += 13
                case "I": bar(0, 0, 8, 18); x += 12 // Two touching ones
                case "1": bar(0, 0, 4, 18); x += 8
                case "0": bar(0, 0, 10, 18); x += 13
                case ":": bar(0, 5, 3, 3); bar(0, 15, 3, 3); x += 6
                case ".": bar(0, 15, 3, 3); x += 6
                case ",": bar(0, 15, 3, 5); x += 6
                case "-": bar(0, 9, 7, 2); x += 10
                case "%": bar(0, 0, 16, 18); x += 19
                default: XCTFail("unexpected test marker")
                }
            }
            let box = CGRect(x: 0, y: y - 5, width: 80, height: 30)
            let run = PaperTable.TextRun(text: pair.1, isBold: true, isUnderlined: false)
            let cell = PaperTable.Cell(runs: [run], columnSpan: 1, bounds: box)
            return .init(cells: [cell, .init(runs: [], columnSpan: 1, bounds: nil)], role: .data, bounds: box)
        }
        let view = try XCTUnwrap(ScannedCellContent(image: c.makeImage(), size: size))
        let table = PaperTable(columnCount: 2, rows: rows)
        return view.verifiedNumbers(table, tight: tight, sparse: sparse)
    }

    func testIndependentRowsCorrectOneOutlierAndKeepGenuineDigits() throws {
        let data = [("10.1", "10.1"), ("17.1", "17.1"), ("7.0", "7.0"), ("77.0", "71.0"), ("70.1", "70.1")]
        for scale in 1...3 {
            let result = try read(data, scale: scale, tight: scale != 1)
            XCTAssertEqual(result.rectangularRows.map { $0[0] }, data.map { $0.0 })
            XCTAssertEqual(result.rows[3].cells[0].bounds, CGRect(x: 0, y: 90, width: 80, height: 30))
            XCTAssertTrue(result.rows[3].cells[0].runs[0].isBold)
        }
        XCTAssertEqual(try read(data, faint: true).rectangularRows[3][0], "71.0")
    }

    func testTrailingCommaNeedsFullCellEvidenceAndTwoCleanRows() throws {
        let peers = [("10.1", "10.1"), ("7.0", "7.0")]
        let stray = ("17.07", "17.07,")
        let samples = peers + [stray, ("17.07,", "17.07,"), ("17,0", "17,0"), ("17", "17,")]
        XCTAssertEqual(try read(samples).rectangularRows.map { $0[0] },
                       ["10.1", "7.0", "17.07", "17.07,", "17,0", "17,"])
        XCTAssertEqual(try read(samples, tight: true).rectangularRows[2][0], "17.07,")
        XCTAssertEqual(try read([peers[0], stray, stray]).rectangularRows[1][0], "17.07,")
    }

    func testOneRowCannotVoteMultipleTimesAndConflictsAbstain() throws {
        for pairs in [[("777", "777"), ("77", "77"), ("71", "11")],
                      [("7", "7"), ("7", "7"), ("7", "7"), ("7", "1"), ("7", "1")]] {
            XCTAssertEqual(try read(pairs).rectangularRows.map { $0[0] }, pairs.map { $0.1 })
        }
    }

    func testSpuriousOneOnlyAtTheObservedDecimal() throws {
        let pairs = [("17.0", "17.0"), ("7.1", "7.1"), ("77.0", "7710"), ("7.0", "71.0"),
                     ("7.0", "717.0"), ("71.0", "71.0"), ("7.0", "770"), ("7.0", "17.0")]
        XCTAssertEqual(try read(pairs).rectangularRows.map { $0[0] },
                       ["17.0", "7.1", "77.0", "7.0", "717.0", "71.0", "770", "17.0"])
    }

    func testTouchingOnesAreNotRemovedAsAnExtraDigit() throws {
        let data = [("17.0", "17.0"), ("7.1", "7.1"), ("I.0", "11.0")]
        XCTAssertEqual(try read(data).rectangularRows[2][0], "11.0")
    }

    func testSparseRecoveryNeedsCenteredInkAndIndependentRows() throws {
        let size = CGSize(width: 150, height: 240)
        let c = try XCTUnwrap(CGContext(data: nil, width: 150, height: 240, bitsPerComponent: 8,
                                       bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(gray: 0, alpha: 1)
        let empty = PaperTable.Cell(runs: [], columnSpan: 1, bounds: nil)
        let rows = (0..<8).map { i -> PaperTable.Row in
            let y = i * 30 + 6
            let target = CGRect(x: 40, y: y, width: 5, height: 18)
            if (1...4).contains(i) || i == 6 { c.fill(target) }
            if i == 6 { c.fill(target.offsetBy(dx: 8, dy: 0)) }
            if i == 7 { c.fill(target.offsetBy(dx: 7, dy: 0)) }
            let run = PaperTable.TextRun(text: "1", isBold: false, isUnderlined: false)
            let one = PaperTable.Cell(runs: [run], columnSpan: 1, bounds: target)
            let marker = PaperTable.Cell(runs: [run], columnSpan: 1,
                                         bounds: CGRect(x: 99, y: y, width: 5, height: 18))
            return .init(cells: [empty, i <= 3 ? one : empty, marker], role: i == 0 ? .header : .data,
                         bounds: CGRect(x: 10, y: y, width: 125, height: 18))
        }
        let view = try XCTUnwrap(ScannedCellContent(image: c.makeImage(), size: size))
        let table = PaperTable(columnCount: 3, rows: rows)
        let result = view.verifiedNumbers(table, tight: true, sparse: true)
        XCTAssertEqual(result.rectangularRows.dropFirst(4).map { $0[1] }, ["1", "", "", ""])
        XCTAssertEqual(result.rows[4].cells[1].bounds, CGRect(x: 40, y: 126, width: 5, height: 18))
        XCTAssertEqual(view.verifiedNumbers(table, tight: true).rectangularRows[4][1], "")
    }

    func testSparseOneBitDifferenceNeedsFourUndisputedRows() throws {
        let examples = Array(repeating: ("7", "7"), count: 4)
        let outlier = [("T", "1")]
        XCTAssertEqual(try read(examples + outlier, sparse: true).rectangularRows.last?[0], "7")
        XCTAssertEqual(try read(examples.dropLast() + outlier, sparse: true).rectangularRows.last?[0], "1")
        XCTAssertEqual(try read(examples + [("7", "1")] + outlier, sparse: true).rectangularRows.last?[0], "1")
        XCTAssertEqual(try read(examples + outlier).rectangularRows.last?[0], "1")
    }

    func testActualRatioIsPreservedEvenInDecimalColumn() throws {
        let samples = [("7.1", "7.1"), ("7.1", "7.1"), ("7.1", "1:7"), ("7:1", "7:1")]
        let rows = try read(samples, sparse: true).rectangularRows
        XCTAssertEqual(rows[2][0], "7.1")
        XCTAssertEqual(rows[3][0], "7:1")
        XCTAssertEqual(try read(samples).rectangularRows[2][0], "1:7")
    }

    func testPunctuationNeedsInkAndIndependentColumnSupport() throws {
        let data = [("-1.0%", "-1.0%"), ("1.1%", "1.1%"), ("-7.1%", "71%"), ("7.1%", "71%"),
                    ("71%", "71%"), ("7,1%", "71%"), ("-71", "71"), ("7.1", "71")]
        XCTAssertEqual(try read(data).rectangularRows.map { $0[0] },
                       ["-1.0%", "1.1%", "-7.1%", "7.1%", "71%", "71%", "71", "71"])
        let unsupported = [("7.0", "7.0"), ("7.00", "7.00"), ("7.0", "70"), ("7.0", "7.0")]
        XCTAssertEqual(try read(unsupported).rectangularRows[2][0], "70")
    }
}
