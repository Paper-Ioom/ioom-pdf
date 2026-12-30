import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScanQualityTests: XCTestCase {
    private let size = CGSize(width: 360, height: 480)

    private func sample(_ degrees: CGFloat = 0, ink: CGFloat = 0, columns: Bool = true) throws -> CGImage {
        let w = 1080, h = 1440
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 540, y: 720)
        ctx.scaleBy(x: 3, y: -3)
        ctx.rotate(by: degrees * .pi / 180)
        ctx.translateBy(x: -180, y: -240)
        ctx.setFillColor(gray: ink, alpha: 1)
        for y in [80, 110, 140, 170, 200] {
            ctx.fill(CGRect(x: 30, y: y, width: 301, height: 1))
        }
        if columns {
            for x in [30, 130, 230, 330] { ctx.fill(CGRect(x: x, y: 80, width: 1, height: 121)) }
        }
        for y in [90, 120, 150, 180] {
            for x in stride(from: 44, through: 288, by: 12) { ctx.fill(CGRect(x: x, y: y, width: 2, height: 8)) }
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    func testDeskewTransformRestoresOffCenterGridAndCells() throws {
        for degrees: CGFloat in [-1.7, 1.1] {
            let image = try sample(degrees)
            let prepared = ScanQuality.prepare(image, size: size, detectTables: true)
            XCTAssertFalse(prepared.toPage.isIdentity)
            let table = try XCTUnwrap(prepared.tables.first)
            let expected = CGAffineTransform(translationX: -180, y: -240)
                .concatenating(.init(rotationAngle: degrees * .pi / 180))
                .concatenating(.init(translationX: 180, y: 240))
            var lines: [TextLine] = []
            for y in table.grid.rows.dropLast() {
                for x in table.grid.columns.dropLast() {
                    lines.append(try XCTUnwrap(TextLine(text: "test", bounds: CGRect(x: x + 8, y: y + 4,
                                                                                   width: 12, height: 8))))
                }
            }
            let mapped = table.mappedToPage(prepared.toPage, lines: lines)
            let frame = CGRect(x: 30.5, y: 80.5, width: 300, height: 120).applying(expected)
            XCTAssertEqual(mapped.bounds.minX, frame.minX, accuracy: 0.7)
            XCTAssertEqual(mapped.bounds.maxY, frame.maxY, accuracy: 0.7)
            let result = try XCTUnwrap(mapped.recognize([]))
            let first = try XCTUnwrap(result.rows.first?.cells.first?.bounds)
            let cell = CGRect(x: 30.5, y: 80.5, width: 100, height: 30).applying(expected)
            XCTAssertEqual(first.midX, cell.midX, accuracy: 0.7)
            XCTAssertEqual(first.midY, cell.midY, accuracy: 0.7)
        }
    }

    func testClearPagesAndSlopingLinesWithoutGridStayUnchanged() throws {
        for image in [try sample(), try sample(1.3, columns: false), try sample(7)] {
            let prepared = ScanQuality.prepare(image, size: size, detectTables: true)
            XCTAssertTrue(prepared.toPage.isIdentity)
            XCTAssertTrue(prepared.image === image)
        }
        let tilted = try sample(1.5)
        let textOnly = ScanQuality.prepare(tilted, size: size, detectTables: false)
        XCTAssertTrue(textOnly.image === tilted)
        XCTAssertTrue(textOnly.tables.isEmpty)
    }

    func testFaintGridIsEnhancedOnlyInOCRCopy() throws {
        let source = try sample(ink: 0.79)
        let before = try XCTUnwrap(source.dataProvider?.data) as Data
        XCTAssertTrue(ScannedTable.detect(in: source, size: size).isEmpty)
        let prepared = ScanQuality.prepare(source, size: size, detectTables: true)
        XCTAssertEqual(prepared.tables.count, 1)
        XCTAssertTrue(prepared.toPage.isIdentity)
        XCTAssertEqual(before, source.dataProvider?.data as Data?)
        XCTAssertFalse(prepared.image === source)
    }

    func testSoftEdgeContrastImprovesWithoutResampling() throws {
        let w = 600, h = 600
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        memset(bytes, 255, ctx.bytesPerRow * h)
        // Broad ramps reproduce a softened scan even though the darkest
        // strokes still contrast strongly with the surrounding paper.
        let ramp: [UInt8] = [255, 233, 202, 168, 134, 100, 80, 80, 100, 134, 168, 202, 233, 255]
        for y in 60..<540 where y % 40 < 18 {
            for x in stride(from: 60, to: 540, by: 32) {
                for (i, level) in ramp.enumerated() { bytes[y * ctx.bytesPerRow + x + i] = level }
            }
        }
        let image = try XCTUnwrap(ctx.makeImage())
        let prepared = ScanQuality.prepare(image, size: CGSize(width: 200, height: 200), detectTables: false)
        XCTAssertTrue(prepared.toPage.isIdentity)
        XCTAssertEqual(prepared.image.width, image.width)
        let data = try XCTUnwrap(prepared.image.dataProvider?.data)
        withExtendedLifetime(data) {
            XCTAssertLessThan(CFDataGetBytePtr(data)![80 * prepared.image.bytesPerRow + 66], 80)
        }
    }
}
