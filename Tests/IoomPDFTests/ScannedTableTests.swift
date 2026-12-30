import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScannedTableTests: XCTestCase {
    private let size = CGSize(width: 220, height: 180)

    private func raster(_ scale: Int = 2, withRules: Bool = true, partial: Bool = false, shaded: Bool = false,
                        fringe: Int = 0) throws -> CGImage {
        let width = 220 * scale, height = 180 * scale
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                         bitsPerComponent: 8, bytesPerRow: ((width + 63) / 64) * 64,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        if shaded {
            ctx.setFillColor(gray: 0.58, alpha: 1)
            ctx.fill(CGRect(x: 20, y: 20, width: 180, height: 25))
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        for y in [20, 45, 70, 95, 120] {
            ctx.fill(CGRect(x: 20, y: y, width: partial && y == 70 ? 100 : 180, height: 1))
        }
        if fringe > 0 {
            ctx.setFillColor(gray: 0.55, alpha: 1)
            ctx.fill(CGRect(x: 20, y: 46, width: 180, height: CGFloat(fringe) / CGFloat(scale)))
            ctx.setFillColor(gray: 0, alpha: 1)
        }
        if withRules {
            for x in [20, 80, 140, 200] {
                let y = x == 80 ? 45 : 20
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 101 - (y - 20)))
            }
        }
        ctx.fill(CGRect(x: 33, y: 30, width: 32, height: 6))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat = 16) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 7))!
    }

    func testRuleSuppressionPreservesSourceAndCoordinates() throws {
        for scale in [1, 2, 3, 5] {
            let image = try raster(scale)
            let tables = ScannedTable.detect(in: image, size: size)
            let table = try XCTUnwrap(tables.first)
            XCTAssertEqual(tables.count, 1)
            XCTAssertEqual(table.bounds.minY, 20.5, accuracy: 0.01)
            XCTAssertEqual(table.bounds.width, 180, accuracy: 0.01)
            let cleaned = ScannedTable.forRecognition(image, tables: tables)
            func pixel(_ image: CGImage, x: Int, y: Int) -> UInt8 {
                let data = image.dataProvider!.data!
                return withExtendedLifetime(data) { CFDataGetBytePtr(data)![(y * image.bytesPerRow + x) * scale] }
            }
            XCTAssertEqual(pixel(image, x: 42, y: 45), 0)
            XCTAssertEqual(pixel(cleaned, x: 42, y: 45), 255)
            XCTAssertEqual(pixel(cleaned, x: 42, y: 32), 0)
            XCTAssertEqual(pixel(cleaned, x: 80, y: 79), 255)
        }
    }

    func testShadedBandKeepsBothDarkEdgesAndInk() throws {
        let image = try raster(3, shaded: true)
        let table = try XCTUnwrap(ScannedTable.detect(in: image, size: size).first)
        XCTAssertEqual(table.grid.rows, [20.5, 45.5, 70.5, 95.5, 120.5])
        let cleaned = ScannedTable.forRecognition(image, tables: [table])
        XCTAssertEqual(table.unreadCells(in: cleaned, size: size, lines: []).count, 1)
        let original = try XCTUnwrap(image.dataProvider?.data)
        let copy = try XCTUnwrap(cleaned.dataProvider?.data)
        withExtendedLifetime((original, copy)) {
            XCTAssertLessThan(CFDataGetBytePtr(original)![32 * 3 * image.bytesPerRow + 88 * 3], 160)
            XCTAssertEqual(CFDataGetBytePtr(copy)![32 * 3 * cleaned.bytesPerRow + 88 * 3], 255)
            XCTAssertEqual(CFDataGetBytePtr(copy)![32 * 3 * cleaned.bytesPerRow + 42 * 3], 0)
        }
    }

    func testResampledBorderAcceptsOnlyOnePixelOutsideTheDarkRule() throws {
        for scale in [2, 3, 4] {
            let image = try raster(scale, shaded: true, fringe: 1)
            let table = try XCTUnwrap(ScannedTable.detect(in: image, size: size).first)
            XCTAssertEqual(table.grid.rows, [20.5, 45.5, 70.5, 95.5, 120.5])
            let thick = try raster(scale, shaded: true, fringe: 3)
            XCTAssertTrue(ScannedTable.detect(in: thick, size: size).isEmpty)
        }
    }

    func testWhiteGuttersNeedAlignedBodyAndPreserveOriginalHeader() throws {
        func tinted(_ scale: Int, gutters: Bool) throws -> CGImage {
            let w = 220 * scale, h = 180 * scale
            let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
            for y in [20, 45, 70, 95] {
                ctx.setFillColor(gray: y == 20 ? 0.35 : 0.92, alpha: 1)
                for x in [20, 80, 140] {
                    ctx.fill(CGRect(x: x, y: y, width: y == 20 || gutters ? 59 : 60, height: 24))
                }
            }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 30, y: 30, width: 16, height: 6))
            return try XCTUnwrap(ctx.makeImage())
        }
        for scale in [1, 2, 3, 5] {
            XCTAssertTrue(ScannedTable.detect(in: try tinted(scale, gutters: false), size: size).isEmpty)
            let image = try tinted(scale, gutters: true)
            let table = try XCTUnwrap(ScannedTable.detect(in: image, size: size).first)
            XCTAssertEqual(table.grid.columns.count, 4)
            XCTAssertEqual(table.grid.rows.count, 5)
            let clean = ScannedTable.forRecognition(image, tables: [table])
            let source = try XCTUnwrap(image.dataProvider?.data)
            let copy = try XCTUnwrap(clean.dataProvider?.data)
            withExtendedLifetime((source, copy)) {
                XCTAssertEqual(CFDataGetBytePtr(source)![32 * scale * image.bytesPerRow + 37 * scale], 255)
                XCTAssertEqual(CFDataGetBytePtr(copy)![32 * scale * clean.bytesPerRow + 37 * scale], 0)
                XCTAssertEqual(CFDataGetBytePtr(copy)![32 * scale * clean.bytesPerRow + 52 * scale], 255)
            }
            let labels = [28, 53, 78, 103].flatMap { y in
                [30, 90, 150].map { x in line("abc", CGFloat(x), CGFloat(y)) }
            }
            XCTAssertEqual(table.recognize(labels)?.rows.first?.role, .header)
        }
    }

    func testPartialRulesAndProseCannotBecomeCells() throws {
        XCTAssertTrue(ScannedTable.detect(in: try raster(withRules: false), size: size).isEmpty)
        XCTAssertTrue(ScannedTable.detect(in: try raster(partial: true), size: size).isEmpty)
        let candidate = try XCTUnwrap(ScannedTable.detect(in: raster(), size: size).first)
        let prose = [25, 50, 75, 100].map { line("A line crossing two dividers", 24, CGFloat($0), width: 152) }
        XCTAssertNil(candidate.recognize(prose))
        XCTAssertNil(candidate.recognize(prose.map { line("x", 30, $0.bounds.minY) }))
    }

    func testWrappedCellsEmptyCellsAndMergedColumn() throws {
        let candidate = try XCTUnwrap(ScannedTable.detect(in: raster(), size: size).first)
        let lines = [line("Features", 44, 25, width: 61), line("Cost", 150, 26),
                     line("first", 24, 49), line("line", 52, 49), line("second", 24, 59),
                     line("4", 153, 49), line("C", 26, 75), line("D", 96, 75), line("6", 157, 75),
                     line("E", 22, 100), line("F", 90, 100), line("9", 162, 100)]
        let table = try XCTUnwrap(candidate.recognize(lines.reversed()))
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.rows.first?.cells.first?.columnSpan, 2)
        XCTAssertEqual(table.rectangularRows, [["Features", "", "Cost"], ["first line second", "", "4"],
                                               ["C", "D", "6"], ["E", "F", "9"]])
        XCTAssertNil(candidate.recognize(lines + [line("spills", 66, 78, width: 36)]))
    }

    func testWordGroupsSplitAtDividersButNotInsideSpans() throws {
        let tables = ScannedTable.detect(in: try raster(), size: size)
        let rows = [30, 55].flatMap { y in
            ["5\t1\t1\t1\t\(y)\t1\t68\t\(y)\t10\t8\t97\tword",
             "5\t1\t1\t1\t\(y)\t2\t83\t\(y)\t8\t8\t95\t42"]
        }
        let lines = ScanTextFallback.lines(tsv: rows.joined(separator: "\n"), pixels: size, size: size, tables: tables)
        XCTAssertEqual(lines.map(\.text), ["word 42", "word", "42"])
        let crop = ScanTextFallback.lines(tsv: rows.prefix(2).joined(separator: "\n"), pixels: size, size: size,
                                          tables: tables, origin: CGPoint(x: 0, y: 25))
        XCTAssertEqual(crop.map(\.bounds), lines.dropFirst().map(\.bounds))
    }

    func testSparseBatchUsesPrintedBoundsAndRejectsMergedOrAmbiguousReads() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 460, bitsPerComponent: 8,
                                             bytesPerRow: 672, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 460))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 42, y: 368, width: 12, height: 16))
        context.fill(CGRect(x: 262, y: 248, width: 16, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let cells = [CGRect(x: 15, y: 25, width: 80, height: 50), CGRect(x: 110, y: 79, width: 80, height: 49)]
        let scale = CGAffineTransform(scaleX: 2, y: 2)
        let sparse = CGRect(x: 0, y: 0, width: 640, height: 460)
        let batch = try XCTUnwrap(ScanTextFallback.packedCells(image, missing: cells, scale: scale, frame: sparse))
        XCTAssertEqual(batch.ink, [CGRect(x: 21, y: 38, width: 6, height: 8), CGRect(x: 131, y: 98, width: 8, height: 8)])
        let size = CGSize(width: batch.image.width / 2, height: batch.image.height / 2)
        let words = [line("N", 16, 6, width: 8), line("Y", 55, 6, width: 10)]
        let restored = ScanTextFallback.restoreCells(words.reversed(), ink: batch.ink, size: size)
        XCTAssertEqual(restored.map(\.text), ["N", "Y"])
        XCTAssertEqual(restored.map(\.bounds), batch.ink)
        let noisy = [line("NY", 12, 7, width: 52), line("N", 20, 5), line("Y", 58, 5)]
        XCTAssertTrue(ScanTextFallback.restoreCells(noisy, ink: batch.ink, size: size).isEmpty)
        XCTAssertNil(ScanTextFallback.packedCells(image, missing: cells, scale: scale,
                                                  frame: CGRect(x: 0, y: 0, width: 400, height: 300)))
    }

    func testOnlyEmptyInkedCellsNeedAnotherRead() throws {
        for scale in [1, 3, 5] {
            let image = try raster(scale)
            let table = try XCTUnwrap(ScannedTable.detect(in: image, size: size).first)
            let cleaned = ScannedTable.forRecognition(image, tables: [table])
            let missing = table.unreadCells(in: cleaned, size: size, lines: [])
            XCTAssertEqual(missing, [CGRect(x: 20.5, y: 20.5, width: 120, height: 25)])
            XCTAssertTrue(table.unreadCells(in: cleaned, size: size, lines: [line("a", 35, 29)]).isEmpty)
        }
    }
}
