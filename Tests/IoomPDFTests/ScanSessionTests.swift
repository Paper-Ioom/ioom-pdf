import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
@testable import IoomPDF

final class ScanSessionTests: XCTestCase {
    func testScanRenderingPreservesRotatedCropsAndAnnotations() throws {
        var box = CGRect(x: 0, y: 0, width: 240, height: 180)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for i in 0..<4 {
            context.beginPDFPage(nil)
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 30 + i * 12, y: 60, width: 30, height: 12))
            context.endPDFPage()
        }
        context.closePDF()
        let original = try XCTUnwrap(PDFDocument(data: data as Data))
        let crop = CGRect(x: 13, y: 17, width: 201, height: 130)
        for i in 0..<4 {
            let page = try XCTUnwrap(original.page(at: i))
            page.setBounds(crop, for: .cropBox)
            page.rotation = i * 90
            let annotation = PDFAnnotation(bounds: CGRect(x: 120, y: 70, width: 40, height: 36),
                                           forType: .square, withProperties: nil)
            annotation.interiorColor = .black
            page.addAnnotation(annotation)
        }
        let source = try XCTUnwrap(original.dataRepresentation())
        let reader = try XCTUnwrap(PDFDocument(data: source))
        let single = ScanOCR.RenderSource(data: source, pageCount: 4)
        let batched = ScanOCR.RenderSource(data: source, pageCount: 128)
        let unavailable = ScanOCR.RenderSource(data: Data(), pageCount: 4)
        for i in [2, 1, 3, 0] {
            let page = try XCTUnwrap(reader.page(at: i))
            XCTAssertEqual(page.annotations.count, 1)
            let geometry = try PageGeometry(page: page, index: i)
            XCTAssertEqual(geometry.page.rotationAngle, Int32(i * 90))
            XCTAssertEqual(geometry.page.getBoxRect(.cropBox), crop)
            let expected = try geometry.render(region: geometry.bounds, dpi: 216, grayscale: true)
            for drawing in [single, batched, unavailable] {
                let actual = try drawing.render(geometry, dpi: 216)
                XCTAssertEqual(actual.width, expected.width)
                XCTAssertEqual(actual.height, expected.height)
                XCTAssertEqual(try XCTUnwrap(actual.dataProvider?.data) as Data,
                               try XCTUnwrap(expected.dataProvider?.data) as Data)
            }
        }
    }

    func testCustomExecutableCannotSelectASiblingLibrary() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let raster = try XCTUnwrap(context.makeImage().flatMap { ScanTextFallback.Raster($0) })
        for path in ["/tmp/bin/tesseract", "/tmp/Cellar/tesseract/5.4/bin/tesseract", "/usr/bin/true"] {
            let executable = URL(fileURLWithPath: path)
            XCTAssertNil(TesseractSession.installation(for: executable))
            let session = TesseractSession(executable: executable)
            XCTAssertNil(session.recognize(executable: executable, raster: raster, dpi: 216, mode: 6))
        }
    }

    func testPoolOnlyReusesReturnedSessions() {
        let pool = TesseractSession.Pool(executable: URL(fileURLWithPath: "/tmp/bin/tesseract"))
        let first = pool.take(), second = pool.take()
        XCTAssertFalse(first === second)
        pool.release(second)
        XCTAssertTrue(second === pool.take())
        XCTAssertFalse(ParseOptions().reuseTesseract)
    }

    func testInvalidRasterInputsCannotReachTheExecutable() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let image = try XCTUnwrap(context.makeImage())
        let missing = URL(fileURLWithPath: "/no-such-tesseract")
        for width: CGFloat in [.leastNonzeroMagnitude, .infinity, .nan, 0] {
            let result = try ScanTextFallback.read(image, size: CGSize(width: width, height: 16), executable: missing)
            XCTAssertTrue(result.isEmpty)
        }
        for x: CGFloat in [-1, 0.25, 12] {
            let result = try ScanTextFallback.read(image, size: CGSize(width: 16, height: 16), executable: missing,
                                                   tablePixels: CGRect(x: x, y: 0, width: 8, height: 8))
            XCTAssertTrue(result.isEmpty)
        }
    }

    func testPaddedRasterCropAtBottomRight() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 11, height: 4, bitsPerComponent: 8,
                                             bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let bytes = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        for i in 0..<64 { bytes[i] = UInt8(i) }
        let image = try XCTUnwrap(context.makeImage())
        let crop = CGRect(x: 8, y: 2, width: 3, height: 2)
        let raster = try XCTUnwrap(ScanTextFallback.Raster(image, crop: crop))
        XCTAssertEqual(raster.width, 3)
        XCTAssertEqual(raster.height, 2)
        XCTAssertTrue(raster.withBytes { start in
            XCTAssertEqual(start[0], 40)
            XCTAssertEqual(start[raster.stride + 2], 58)
        })
    }

    func testPGMStripsPaddingAcrossChunkBoundaries() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 519, height: 269, bitsPerComponent: 8,
                                             bytesPerRow: 544, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let bytes = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        for i in 0..<(544 * 269) { bytes[i] = UInt8(truncatingIfNeeded: i) }
        let image = try XCTUnwrap(context.makeImage())
        let crop = CGRect(x: 6, y: 8, width: 513, height: 261)
        let raster = try XCTUnwrap(ScanTextFallback.Raster(image, crop: crop))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(try raster.writePGM(to: url))
        var expected = Data("P5\n513 261\n255\n".utf8)
        for y in 8..<269 { expected.append(bytes.advanced(by: 544 * y + 6), count: 513) }
        XCTAssertEqual(try Data(contentsOf: url), expected)
    }

    func testReadWithPaddedStrideAndAlternatingWhitelist() throws {
        let locations = ["/opt/homebrew/bin/tesseract", "/usr/local/bin/tesseract"].map { URL(fileURLWithPath: $0) }
        guard let executable = locations.first(where: { TesseractSession.installation(for: $0) != nil }) else {
            throw XCTSkip("No matching optional Homebrew Tesseract 5 installation")
        }
        let session = TesseractSession(executable: executable)
        let context = try XCTUnwrap(CGContext(data: nil, width: 803, height: 240, bitsPerComponent: 8,
                                             bytesPerRow: 832, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 803, height: 240))
        context.setFillColor(gray: 0, alpha: 1)
        let font = CTFontCreateWithName("Helvetica" as CFString, 44, nil)
        for (text, x, y) in [("Sample 42", 100, 152), ("(27)", 520, 44)] {
            let attributed = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        let image = try XCTUnwrap(context.makeImage())
        let size = CGSize(width: 803.0 / 3, height: 80)
        // Check that this deployment actually used the C API, including an offset crop.
        let crop = CGRect(x: 485, y: 125, width: 200, height: 110)
        let raster = try XCTUnwrap(ScanTextFallback.Raster(image, crop: crop))
        let label = try XCTUnwrap(session.recognize(executable: executable, raster: raster, dpi: 216, mode: 7))
        XCTAssertTrue(label.contains("27"))
        for crop in [CGRect(x: 47, y: 15, width: 400, height: 115), nil] {
            let expected = try ScanTextFallback.read(image, size: size, executable: executable, tablePixels: crop)
            let result = try ScanTextFallback.read(image, size: size, executable: executable, tablePixels: crop, session: session)
            XCTAssertTrue(result.map(\.text).joined().contains("Sample"))
            XCTAssertEqual(result.map(\.text), expected.map(\.text))
            XCTAssertEqual(result.map(\.bounds), expected.map(\.bounds))
        }
    }
}
