import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import IoomPDF

final class FigureQualityTests: XCTestCase {
    func testFigureLabelWithoutPunctuationRequiresPrintedGapAndArtwork() throws {
        let artwork = "1 w 105 535 375 95 re S"
        let label = "BT /F1 10 Tf 140 515 Td (Fig. 1) Tj 31 0 Td (A comparison of the two methods) Tj ET"
        let prose = "BT /F1 10 Tf 140 515 Td (Fig. 1 A comparison follows in the next section.) Tj ET"
        let body = "BT /F1 10 Tf 100 485 Td (We now discuss the results of this experiment in detail below.) Tj ET"
        for (source, expected) in [([artwork, label], true), ([artwork, prose], false), ([label], false)] {
            try withPage((source + [body]).joined(separator: "\n")) { paper, _ in
                let page = try paper.parsePage(at: 0, options: .init(useOCR: false))
                let figures = page.blocks.filter { $0.kind == .figure }
                XCTAssertEqual(figures.count, expected ? 1 : 0, String(describing: page.blocks.map { $0.text }))
                if expected {
                    XCTAssertEqual(figures.first?.text, "Fig. 1 A comparison of the two methods")
                }
            }
        }
    }

    func testFrontPagePhotographExcludesAuthorGrid() throws {
        let source = """
        BT /F1 17 Tf 190 724 Td (Learning New Representations) Tj ET
        BT /F1 11 Tf 160 699 Td (Alex Jones) Tj ET
        BT /F1 11 Tf 360 699 Td (Dana Bell) Tj ET
        BT /F1 10 Tf 150 684 Td (aj@example.edu) Tj ET
        BT /F1 10 Tf 350 684 Td (db@example.edu) Tj ET
        q 450 0 0 120 75 550 cm /Im Do Q
        BT /F1 10 Tf 160 532 Td (Figure 1: Overview of the acquisition setup.) Tj ET
        BT /F1 10 Tf 75 498 Td (The following discussion describes the setup in detail.) Tj ET
        """
        try withPage(source) { paper, _ in
            let page = try paper.parsePage(at: 0, options: .init(useOCR: false))
            let figure = try XCTUnwrap(page.blocks.first { $0.kind == .figure })
            XCTAssertEqual(figure.bounds.minY, 130, accuracy: 3)
            XCTAssertEqual(figure.bounds.maxY, 250, accuracy: 3)
            XCTAssertTrue(figure.bounds.contains(CGRect(x: 76, y: 131, width: 448, height: 118)))
        }
    }

    func testWideFigureStopsBeforeDetachedMarginInk() throws {
        let source = """
        1 w 100 535 430 95 re S
        558 552 12 10 re f
        BT /F1 10 Tf 240 579 Td (The wide figure) Tj ET
        BT /F1 10 Tf 100 515 Td (Fig. 2. An image that extends beyond the text area.) Tj ET
        BT /F1 10 Tf 100 485 Td (The next paragraph of this paper discusses its results.) Tj ET
        """
        try withPage(source) { paper, _ in
            let page = try paper.parsePage(at: 0, options: .init(useOCR: false))
            let figure = try XCTUnwrap(page.blocks.first { $0.kind == .figure })
            XCTAssertEqual(figure.bounds.minX, 100, accuracy: 4)
            XCTAssertEqual(figure.bounds.maxX, 530, accuracy: 4)
        }
    }

    func testRunningRuleAloneDoesNotExpandFigureToPageMargins() throws {
        try withPage("0 g 50 575 500 1 re f 100 500 165 60 re f") { paper, _ in
            let geometry = try paper.geometry(at: 0)
            let ink = try InkMap(geometry: geometry)
            let band = CGRect(x: 80, y: 224, width: 245, height: 76)
            XCTAssertEqual(ink.extendingSides(of: band, within: geometry.bounds), band)
        }
    }

    func testFullLengthCaptionEndsBeforeBodyAndParagraphTailStaysOutsideFigure() throws {
        let middle = (1...10).map { i in
            "BT /F1 10 Tf 100 \(510 - 12 * i) Td (the measurement of the response for the next group) Tj ET"
        }.joined(separator: "\n")
        let source = """
        BT /F1 10 Tf 100 665 Td (The following plots give the results for each of these) Tj ET
        BT /F1 10 Tf 100 653 Td (experiments.) Tj ET
        120 530 200 105 re f
        BT /F1 10 Tf 100 510 Td (Figure 3: Every panel shows a separate condition and) Tj ET
        \(middle)
        BT /F1 10 Tf 100 378 Td (of experiments.) Tj ET
        BT /F1 10 Tf 100 366 Td (We then compare the results with the earlier runs.) Tj ET
        """
        try withPage(source) { paper, _ in
            let page = try paper.parsePage(at: 0, options: .init(useOCR: false))
            let figure = try XCTUnwrap(page.blocks.first { $0.kind == .figure })
            XCTAssertEqual(figure.bounds.minY, 165, accuracy: 3)
            XCTAssertTrue(figure.text?.hasSuffix("of experiments.") == true)
            XCTAssertTrue(page.blocks.contains { $0.kind == .paragraph && $0.text?.contains("earlier runs") == true })
            XCTAssertTrue(page.blocks.contains { $0.kind == .paragraph && $0.text?.contains("experiments.") == true })
        }
    }

    func testInkMapUsesUprightScanWithoutDrawingPageAgain() throws {
        try withPage("0 g 55 50 130 42 re f") { paper, _ in
            let geometry = try paper.geometry(at: 0)
            let context = try geometry.bitmap(region: geometry.bounds, dpi: 216, grayscale: true, drawPage: false)
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 90 * 3, y: 700 * 3, width: 100 * 3, height: 15 * 3))
            let map = try InkMap(geometry: geometry, scan: XCTUnwrap(context.makeImage()))
            let bands = map.bands(in: geometry.bounds, joiningGap: 2)
            XCTAssertEqual(bands.count, 1)
            let band = try XCTUnwrap(bands.first)
            XCTAssertEqual(band.minX, 90, accuracy: 1)
            XCTAssertEqual(band.minY, 85, accuracy: 1)
            XCTAssertEqual(band.height, 15, accuracy: 2)
        }
    }

    func testUnsupportedGroupStillUsesNativeImageResolutionForPNG() throws {
        let source = """
        q 1 0 0 1 100 450 cm /Form Do Q
        BT /F1 10 Tf 100 425 Td (Figure 1: A high resolution chart.) Tj ET
        """
        try withPage(source, group: "/Group << /S /Transparency /CS /DeviceRGB /K true >>") { paper, directory in
            let preview = try paper.svgFigure(page: 0, bounds: CGRect(x: 100, y: 206, width: 144, height: 144))
            XCTAssertNil(preview.data)
            XCTAssertEqual(preview.rasterDPI, 512, accuracy: 0.01)

            func export(_ format: FigureFormat) throws -> (MarkdownExportResult, CGImage) {
                let url = directory.appendingPathComponent(format.rawValue + ".md")
                let result = try paper.exportMarkdown(to: url, options: .init(
                    parse: .init(useOCR: false), imageDPI: 72, figureFormat: format))
                let assets = directory.appendingPathComponent(format.rawValue + "-assets")
                let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
                    at: assets, includingPropertiesForKeys: nil).first { $0.pathExtension == "png" })
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                return (result, image)
            }
            let (automatic, image) = try export(.auto)
            XCTAssertEqual(automatic.figureImageFallbacks, 1)
            XCTAssertGreaterThanOrEqual(image.width, 1024)
            // The one-bit fixture has four transitions per byte (01000001).
            // Check for real stripe detail, not just a larger PNG canvas.
            let row = try XCTUnwrap(CGContext(data: nil, width: image.width, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            row.draw(image, in: CGRect(x: 0, y: -image.height / 2, width: image.width, height: image.height))
            let samples = try XCTUnwrap(row.data).assumingMemoryBound(to: UInt8.self)
            let transitions = (1..<image.width).filter { (samples[$0 - 1] < 128) != (samples[$0] < 128) }
            XCTAssertGreaterThan(transitions.count, 400)
            withExtendedLifetime(row) {}
            let (explicit, requested) = try export(.png)
            XCTAssertEqual(explicit.figureImageFallbacks, 0)
            XCTAssertEqual(requested.width, 144, accuracy: 10)
            XCTAssertEqual(Double(image.width), Double(requested.width) * 512 / 72, accuracy: 1)
        }
    }

    func testScanDensityUsesFullTransformAndIgnoresSmallOverlays() throws {
        let source = """
        q 144 0 0 144 100 450 cm /Im Do Q
        q 12 0 0 12 115 465 cm /Im Do Q
        """
        try withPage(source, page: "/CropBox [100 450 228 578] /Rotate 90") { paper, _ in
            let geometry = try paper.geometry(at: 0)
            let dpi = PDFImagePlacements.scanDPI(on: geometry)
            XCTAssertEqual(dpi, 512, accuracy: 0.01)
            let image = try geometry.render(region: geometry.bounds, dpi: Double(dpi))
            XCTAssertEqual(image.width, 911)
            XCTAssertEqual(image.height, 911)
        }
        try withPage(source) { paper, _ in
            XCTAssertEqual(PDFImagePlacements.scanDPI(on: try paper.geometry(at: 0)), 0)
        }
    }

    func testScanWithoutOCRKeepsSourcePreviewAndExplicitPDF() throws {
        try withPage("q 144 0 0 144 100 450 cm /Im Do Q", page: "/CropBox [100 450 244 594]") { paper, directory in
            let options = ParseOptions(useOCR: false)
            let scan = try paper.parsePage(at: 0, options: options)
            XCTAssertEqual(scan.blocks.map(\.kind), [.scannedPage])
            XCTAssertNil(scan.ocrError)
            XCTAssertFalse(scan.usedOCR)
            let text = try paper.parsePage(at: 0, options: .init(useOCR: false, detectVisuals: false))
            XCTAssertTrue(text.blocks.isEmpty)
            for format in [FigureFormat.auto, .png, .pdf] {
                let output = directory.appendingPathComponent(format.rawValue + ".md")
                let result = try paper.exportMarkdown(to: output, options: .init(
                    parse: options, imageDPI: 72, figureFormat: format))
                XCTAssertTrue(result.ocrErrors.isEmpty)
                let markdown = try String(contentsOf: output, encoding: .utf8)
                XCTAssertFalse(markdown.contains("OCR failed"))
                let assets = directory.appendingPathComponent(format.rawValue + "-assets")
                let files = try FileManager.default.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)
                XCTAssertEqual(files.count, 1)
                let file = try XCTUnwrap(files.first)
                XCTAssertTrue(markdown.contains(file.lastPathComponent))
                if format == .pdf {
                    XCTAssertEqual(file.pathExtension, "pdf")
                    XCTAssertEqual(try PaperDocument(url: file).pageCount, 1)
                } else {
                    let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                    XCTAssertEqual(image.width, format == .auto ? 1024 : 144)
                }
            }
        }
    }

    func testSmallPageScanSurvivesWithoutChangingTilePlanning() throws {
        try withPage("q 144 0 0 144 100 450 cm /Im Do Q", page: "/CropBox [100 450 244 594]",
                     pixels: 512) { paper, _ in
            let geometry = try paper.geometry(at: 0)
            XCTAssertTrue(PDFImagePlacements.largeImages(on: geometry).isEmpty)
            XCTAssertEqual(PDFImagePlacements.scanDPI(on: geometry), 256, accuracy: 0.01)
            let page = try paper.parsePage(at: 0, options: .init(useOCR: false))
            XCTAssertEqual(page.blocks.map(\.kind), [.scannedPage])
        }
    }

    func testShearedImageUsesPerpendicularPixelSpacing() throws {
        try withPage("q 144 0 72 54 100 450 cm /Im Do Q") { paper, _ in
            let region = CGRect(x: 100, y: 296, width: 216, height: 54)
            let preview = try paper.svgFigure(page: 0, bounds: region)
            XCTAssertEqual(preview.rasterDPI, 1024 * 72 / 54.0, accuracy: 0.01)
        }
    }

    func testPlacementsRespectFormBoxPageClipAndRestoredGraphics() throws {
        let source = """
        q 1 0 0 1 100 450 cm 32 15 96 70 re W n /Form Do Q
        q 40 40 20 20 re W* n 144 0 0 144 200 200 cm /Im Do Q
        q 144 0 0 144 300 200 cm /Im Do Q
        """
        try withPage(source, box: "20 30 108 110") { paper, _ in
            let placements = PDFImagePlacements.placements(on: try paper.geometry(at: 0))
            XCTAssertEqual(placements.map(\.bounds), [
                CGRect(x: 132, y: 265, width: 76, height: 55),
                CGRect(x: 300, y: 456, width: 144, height: 144)
            ])
            XCTAssertEqual(placements.map(\.canReuseSamples), [false, true])
        }
    }

    private func withPage(_ operators: String, group: String = "", box: String = "0 0 144 144", page: String = "",
                          pixels: Int = 1024, _ body: (PaperDocument, URL) throws -> Void) throws {
        func stream(_ content: String, _ fields: String = "") -> String {
            "<< \(fields) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            """
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] \(page) /Contents 4 0 R
            /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >>
            /XObject << /Im 5 0 R /Form 6 0 R >> >> >>
            """,
            stream(operators),
            stream(String(repeating: "A", count: pixels * pixels / 8),
                   "/Subtype /Image /Width \(pixels) /Height \(pixels) /ColorSpace /DeviceGray /BitsPerComponent 1"),
            stream("q 144 0 0 144 0 0 cm /Im Do Q",
                   "/Subtype /Form /BBox [\(box)] \(group) /Resources << /XObject << /Im 5 0 R >> >>")
        ]
        var pdf = "%PDF-1.4\n"
        var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            xref += String(format: "%010d 00000 n \n", pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        pdf += "\(xref)trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(pdf.utf8.count)\n%%EOF\n"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("figure.pdf")
        try Data(pdf.utf8).write(to: input)
        try body(PaperDocument(url: input), directory)
    }
}
