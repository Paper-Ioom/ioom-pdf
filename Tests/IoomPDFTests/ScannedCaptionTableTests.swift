import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedCaptionTableTests: XCTestCase {
    private let size = CGSize(width: 240, height: 200)

    private func raster(scale: Int, _ draw: (CGContext) -> Void) throws -> CGImage {
        let w = 240 * scale, h = 200 * scale
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.setFillColor(gray: 0, alpha: 1)
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 22) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: w, height: 7))!
    }

    func testPartialRulesRetainWrappedTextAndBlankIndex() throws {
        let lines = [line("Table: Elected members", 20, 10, 120),
                     line("No.", 24, 36), line("Name", 62, 36), line("Votes", 169, 36),
                     line("1", 24, 54), line("First", 62, 54), line("123", 170, 54),
                     line("Last", 62, 66),
                     line("2", 24, 82), line("Jane", 62, 82), line("74", 170, 82),
                     line("Total", 62, 102), line("197", 170, 102)]
        for scale in [1, 2, 4] {
            let image = try raster(scale: scale) { context in
                for x in [52, 151] { context.fill(CGRect(x: x, y: 30, width: 1, height: 85)) }
                for y in [48, 96] { context.fill(CGRect(x: 20, y: y, width: 190, height: 1)) }
            }
            let tables = ScannedTable.captionTables(in: image, size: size, lines: lines, excluding: [])
            let result = try XCTUnwrap(tables.first?.inferred)
            XCTAssertEqual(result.rectangularRows, [["No.", "Name", "Votes"], ["1", "First Last", "123"],
                                                   ["2", "Jane", "74"], ["", "Total", "197"]])
            XCTAssertEqual(result.rows.first?.role, .header)
            XCTAssertTrue(ScannedTable.captionTables(in: image, size: size, lines: lines, excluding: tables).isEmpty)
            XCTAssertTrue(ScannedTable.captionTables(in: image, size: size, lines: Array(lines.dropFirst()), excluding: []).isEmpty)
        }
    }

    func testOneDividerNeedsAlignedNumericBody() throws {
        let image = try raster(scale: 3) { context in
            context.fill(CGRect(x: 20, y: 40, width: 200, height: 1))
            context.fill(CGRect(x: 95, y: 40, width: 1, height: 80))
        }
        var lines = [line("Table 2. Levels", 20, 132, 80), line("Low", 105, 44), line("High", 170, 44)]
        for y: CGFloat in [64, 84, 104] {
            lines += [line("Sample", 25, y), line("10", 110, y), line("40", 175, y)]
        }
        func detect() -> [ScannedTable] {
            ScannedTable.captionTables(in: image, size: size, lines: lines, excluding: [])
        }
        let result = try XCTUnwrap(detect().first?.inferred)
        XCTAssertEqual(result.rectangularRows[0], ["", "Low", "High"])
        let caption = lines[0]
        lines[0] = line("Table 2. Levels", 20, 132, 230)
        XCTAssertTrue(detect().isEmpty)
        lines[0] = caption
        lines[5] = line("note", 175, 64)
        lines[8] = line("word", 175, 84)
        XCTAssertTrue(detect().isEmpty)
    }

    func testReverseHeaderRequiresShadingAndClearGutter() throws {
        var lines = [line("‘Table 3. Plant species", 20, 138, 120), line("Plant species", 29, 46, 85)]
        for y: CGFloat in [64, 84, 104] {
            var merged = line("Oak Quercus", 25, y, 145)
            merged.wordBoxes = [line("Oak", 25, y, 55).bounds, line("Quercus", 110, y, 60).bounds]
            lines.append(merged)
        }
        func detect(shaded: Bool) throws -> [ScannedTable] {
            let image = try raster(scale: 2) { context in
                context.fill(CGRect(x: 20, y: 40, width: 190, height: 18))
                context.fill(CGRect(x: 20, y: 120, width: 190, height: 1))
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 29, y: 45, width: shaded ? 45 : 175, height: 9))
            }
            return ScannedTable.captionTables(in: image, size: size, lines: lines, excluding: [])
        }
        let result = try XCTUnwrap(detect(shaded: true).first?.inferred)
        XCTAssertEqual(result.rows[0].cells.first?.columnSpan, 2)
        XCTAssertEqual(result.rectangularRows[1], ["Oak", "Quercus"])
        XCTAssertTrue(try detect(shaded: false).isEmpty)
        lines[3] = line("Wide paragraph", 25, 84, 145)
        XCTAssertTrue(try detect(shaded: true).isEmpty)
    }
}
