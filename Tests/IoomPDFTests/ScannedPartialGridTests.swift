import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedPartialGridTests: XCTestCase {
    let size = CGSize(width: 310, height: 240)

    private func fixture(scale: Int = 3, sparse: Bool = false,
                         shortDivider: Bool = false) throws -> (CGImage, [TextLine]) {
        let width = 310 * scale, height = 240 * scale
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        // No outer border. The middle divider begins in the second header band.
        context.setFillColor(gray: 0.78, alpha: 1)
        context.fill(CGRect(x: 150, y: 50, width: 1, height: shortDivider ? 133 : 150))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 90, y: 20, width: 1, height: 180))
        context.fill(CGRect(x: 210, y: 20, width: 1, height: 180))
        context.fill(CGRect(x: 90, y: 50, width: 121, height: 1))
        context.fill(CGRect(x: 30, y: 80, width: 241, height: 1))
        var lines: [TextLine] = []
        func add(_ text: String, _ x: Int, _ y: Int, _ w: Int = 14) {
            let box = CGRect(x: x, y: y, width: w, height: 7)
            context.fill(box)
            lines.append(TextLine(text: text, bounds: box)!)
        }
        add("Series", 50, 47)
        add("Reading", 132, 30, 38)
        add("Left", 110, 60)
        add("Right", 170, 60)
        add("Final", 223, 33)
        add("score", 225, 58)
        for (i, y) in [90, 114, 149, 173].enumerated() {
            add(String(i), 74, y)
            add("X", 118, y)
            if !sparse {
                add("Y", 174, y)
                add("Z", 230, y)
            }
        }
        add("wrapped", 105, 126)
        return try (XCTUnwrap(context.makeImage()), lines)
    }

    func testOpenGridKeepsHeaderSpansAndWrappedRecords() throws {
        for scale in [1, 2, 3] {
            let (image, lines) = try fixture(scale: scale)
            let tables = ScannedTable.detect(in: image, size: size)
            XCTAssertEqual(tables.count, 1)
            let candidate = try XCTUnwrap(tables.first)
            let cleaned = ScannedTable.forRecognition(image, tables: tables)
            XCTAssertTrue(candidate.unreadCells(in: cleaned, size: size, lines: lines).isEmpty)
            let table = try XCTUnwrap(candidate.recognize(lines.reversed()))
            XCTAssertEqual(table.rows.prefix(2).map(\.role), [.header, .header])
            XCTAssertEqual(table.rows[0].cells.map(\.rowSpan), [2, nil, 2])
            XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2, 1])
            XCTAssertEqual(table.rows[1].cells.map(\.rowSpan), [0, nil, nil, 0])
            XCTAssertEqual(table.rectangularRows, [["Series", "Reading", "", "Final score"],
                                                   ["", "Left", "Right", ""], ["0", "X", "Y", "Z"],
                                                   ["1", "X wrapped", "Y", "Z"], ["2", "X", "Y", "Z"],
                                                   ["3", "X", "Y", "Z"]])
            let pixels = try XCTUnwrap(cleaned.dataProvider?.data)
            withExtendedLifetime(pixels) {
                let row = CFDataGetBytePtr(pixels)!.advanced(by: cleaned.bytesPerRow * 92 * scale)
                XCTAssertEqual(row[87 * scale], 0)
                XCTAssertEqual(row[90 * scale], 255)
                XCTAssertEqual(row[150 * scale], 255)
            }
        }
    }

    func testPartialRulesNeedAlignedEndpointsAndRepeatedBodyInk() throws {
        let sparse = try fixture(sparse: true)
        XCTAssertTrue(ScannedTable.detect(in: sparse.0, size: size).isEmpty)
        let short = try fixture(shortDivider: true)
        XCTAssertTrue(ScannedTable.detect(in: short.0, size: size).isEmpty)
    }
}
