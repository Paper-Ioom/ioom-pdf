import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScanAdaptiveRetryTests: XCTestCase {
    private let frame = CGRect(x: 120, y: 60, width: 1200, height: 900)
    private let scale = CGAffineTransform(scaleX: 3, y: 3)

    func testRetryPreservesPageOffsetAndContextAtGridEdges() throws {
        let missing = [CGRect(x: 40, y: 20, width: 22, height: 18),
                       CGRect(x: 62, y: 38, width: 16, height: 18)]
        let crop = try XCTUnwrap(ScanTextFallback.retryRegion(missing, scale: scale, frame: frame))
        XCTAssertEqual(crop, CGRect(x: 120, y: 60, width: 124, height: 118))
        XCTAssertTrue(missing.allSatisfy { crop.contains($0.applying(scale)) })
        XCTAssertTrue(frame.contains(crop))
    }

    func testDispersedLargeOrInvalidRequestsKeepDenseContext() {
        let cell = CGRect(x: 40, y: 20, width: 22, height: 18)
        let far = cell.offsetBy(dx: 300, dy: 220)
        for cells in [[], [cell, far], [cell.offsetBy(dx: -5, dy: 0)], Array(repeating: cell, count: 49)] {
            XCTAssertNil(ScanTextFallback.retryRegion(cells, scale: scale, frame: frame))
        }
        let small = CGRect(x: 120, y: 60, width: 300, height: 300)
        XCTAssertNil(ScanTextFallback.retryRegion([cell], scale: scale, frame: small))
    }

    func testLargerSheetRequiresSpatiallyBoundedRetryAndInkInEveryCell() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1400, height: 1000, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let data = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        data.initialize(repeating: 255, count: ctx.bytesPerRow * ctx.height)
        let missing = (0..<18).map { i in
            CGRect(x: 40 + 16 * (i % 2), y: 20 + 18 * (i / 2), width: 16, height: 18)
        }
        for cell in missing {
            let rect = cell.applying(scale)
            for y in Int(rect.midY - 9)..<Int(rect.midY + 9) {
                for x in Int(rect.midX - 5)..<Int(rect.midX + 5) { data[y * ctx.bytesPerRow + x] = 0 }
            }
        }
        let image = try XCTUnwrap(ctx.makeImage())
        XCTAssertNil(ScanTextFallback.packedCells(image, missing: missing, scale: scale, frame: frame))
        let crop = try XCTUnwrap(ScanTextFallback.retryRegion(missing, scale: scale, frame: frame))
        let packed = try XCTUnwrap(ScanTextFallback.packedCells(image, missing: missing, scale: scale,
                                                               frame: frame, allowLocalRetry: true))
        let area = CGFloat(packed.image.width * packed.image.height) + crop.width * crop.height
        XCTAssertLessThanOrEqual(area, frame.width * frame.height * 0.325)
        XCTAssertEqual(packed.ink.count, missing.count)
        XCTAssertTrue(zip(missing, packed.ink).allSatisfy { $0.contains($1) })
        let blank = missing[0].offsetBy(dx: 32, dy: 0)
        let damaged = [blank] + missing.dropFirst()
        XCTAssertNil(ScanTextFallback.packedCells(image, missing: damaged, scale: scale,
                                                  frame: frame, allowLocalRetry: true))
    }
}
