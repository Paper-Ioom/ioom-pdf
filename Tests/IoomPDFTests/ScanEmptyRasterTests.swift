import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScanEmptyRasterTests: XCTestCase {
    private func raster(_ marks: [(Int, Int)], tone: UInt8 = 255) throws -> CGImage {
        let width = 407, height = 413, stride = 448
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: stride, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let data = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        data.initialize(repeating: tone, count: stride * height)
        // Distinct row padding must be ignored, even at the last visible pixel.
        for y in 0..<height { data[(y + 1) * stride - 1] = UInt8(truncatingIfNeeded: y) }
        for (x, y) in marks { data[y * stride + x] = tone == 255 ? 254 : 255 }
        return try XCTUnwrap(ctx.makeImage())
    }

    func testUniformPageOnlySkipsAfterExhaustiveVerification() throws {
        let size = CGSize(width: 140, height: 143)
        for tone in [UInt8(255), 241, 0] {
            let image = try raster([], tone: tone)
            let result = ScanQuality.prepare(image, size: size, detectTables: true)
            XCTAssertTrue(result.blank)
            XCTAssertTrue(result.tables.isEmpty)
            XCTAssertTrue(result.image === image)
        }
        for (x, y) in [(0, 0), (406, 0), (123, 245), (406, 412)] {
            let result = ScanQuality.prepare(try raster([(x, y)]), size: size, detectTables: false)
            XCTAssertFalse(result.blank)
        }
    }

    func testOnlyEmptySubregionsSkipTheWorker() throws {
        let missing = URL(fileURLWithPath: "/missing/bin/tesseract")
        let image = try raster([(7, 7), (301, 202)])
        let size = CGSize(width: 407, height: 413)
        let blank = CGRect(x: 200, y: 104, width: 101, height: 99)
        let lines = try ScanTextFallback.read(image, size: size, executable: missing, tablePixels: blank)
        XCTAssertTrue(lines.isEmpty)
        let marked = blank.offsetBy(dx: 1, dy: 0)
        XCTAssertThrowsError(try ScanTextFallback.read(image, size: size, executable: missing, tablePixels: marked))
    }

    func testUnpaddedPGMIsExact() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 128, height: 1025, bitsPerComponent: 8,
                                         bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let data = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        for i in 0..<(128 * 1025) { data[i] = UInt8(truncatingIfNeeded: i) }
        let image = try XCTUnwrap(ctx.makeImage())
        let raster = try XCTUnwrap(ScanTextFallback.Raster(image))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try raster.writePGM(to: file))
        var expected = Data("P5\n128 1025\n255\n".utf8)
        expected.append(data, count: 128 * 1025)
        XCTAssertEqual(try Data(contentsOf: file), expected)
    }

    func testPaddedAndOffsetPGMHonorsRowStrideAcrossBatches() throws {
        let marks = [(7, 5), (12, 260), (106, 261), (10, 309)]
        let image = try raster(marks)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for height in [255, 256, 257, 305] {
            let rect = CGRect(x: 7, y: 5, width: 100, height: height)
            let raster = try XCTUnwrap(ScanTextFallback.Raster(image, crop: rect))
            XCTAssertTrue(try raster.writePGM(to: file))
            var expected = Data("P5\n100 \(height)\n255\n".utf8)
            var pixels = Data(repeating: 255, count: 100 * height)
            for (x, y) in marks where y - 5 < height { pixels[(y - 5) * 100 + x - 7] = 254 }
            expected.append(pixels)
            XCTAssertEqual(try Data(contentsOf: file), expected)
        }
    }
}
