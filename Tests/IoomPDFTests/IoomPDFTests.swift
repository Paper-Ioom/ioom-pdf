import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest
import zlib
@testable import IoomPDF

final class IoomPDFTests: XCTestCase {
    private var simpleFont: String {
        let widths = Array(repeating: "500", count: 95).joined(separator: " ")
        return """
        Helvetica /Encoding /WinAnsiEncoding /FirstChar 32 /LastChar 126 /Widths [\(widths)]
        /FontDescriptor << /Type /FontDescriptor /FontName /Helvetica /Flags 32 /Ascent 750
        /Descent -250 /CapHeight 700 /ItalicAngle 0 /StemV 80 /FontBBox [0 -250 1000 750] >>
        """
    }

    func testDirectTextMeasuresVisibleInkAndReusesMarks() throws {
        let source = "BT /F1 10 Tf 72 720 Td [(Alpha) -250 (Beta )] TJ 0 -14 Td (Next line) Tj ET"
        try withPDF(contents: [source], fonts: [simpleFont]) { url, _ in
            let document = try PaperDocument(url: url)
            let page = try XCTUnwrap(PDFTableMarks.simplePage(document.geometry(at: 0)))
            XCTAssertEqual(page.lines.map(\.text), ["Alpha Beta", "Next line"])
            XCTAssertEqual(page.lines.first?.bounds, CGRect(x: 72, y: 72.5, width: 47.5, height: 10))
            XCTAssertEqual(page.lines.last?.bounds, CGRect(x: 72, y: 86.5, width: 45, height: 10))
            let first = try XCTUnwrap(page.lines.first)
            XCTAssertEqual(page.marks.dominantFont(in: first.bounds)?.name, "Helvetica")
        }
    }

    func testDirectTextRequiresUnambiguousUnicodeMappings() throws {
        let source = """
        1 beginbfchar
        <01> <00660069>
        endbfchar
        1 beginbfrange
        <41> <43> <0041>
        endbfrange
        """
        let table = try XCTUnwrap(PDFSimpleText.Font.unicodeMap(source))
        XCTAssertEqual(table[1], "fi")
        XCTAssertEqual(table[67], "C")
        XCTAssertNil(table[68])
        for invalid in ["\n1 beginbfchar\n<41> <0042>\nendbfchar", "\n/Base usecmap",
                        "\n1 beginbfchar\n<02> <D800>\nendbfchar", "\n1 beginbfrange",
                        "\n1 beginbfchar\n<FG> <0042>\nendbfchar",
                        "\n1 beginbfrange\n<11> <10> <0000>\nendbfrange"] {
            XCTAssertNil(PDFSimpleText.Font.unicodeMap(source + invalid))
        }
        let math = try XCTUnwrap(PDFSimpleText.Font.unicodeMap(
            "2 beginbfchar\r\n<1a> <03C1> % rho\r\n<1E>\t<03D5>\nendbfchar"))
        XCTAssertEqual(math[26], "ρ")
        XCTAssertEqual(math[30], "ϕ")
    }

    func testDirectTextHandlesMixedFontsAndImagePlacements() throws {
        let image = """
        << /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 1 >>
        stream
        A
        endstream
        """
        let text = "BT /F1 10 Tf 50 650 Td (First) Tj /F5 10 Tf [( ) (part)] TJ ET"
        let small = "q 80 0 0 60 50 400 cm /X1 Do Q"
        let wide = "q 450 0 0 110 50 160 cm /X1 Do Q"
        let panels = "BT /F1 10 Tf 50 370 Td [(One) -6000 (Two) -6000 (Three)] TJ ET"
        let sources = ["\(text) \(small) \(panels)", "\(text) \(wide) \(wide)", "\(text) /X2 Do"]
        try withPDF(contents: sources, fonts: Array(repeating: simpleFont, count: 5),
                    extraObjects: [image]) { url, _ in
            let doc = try PaperDocument(url: url)
            let page = try XCTUnwrap(PDFTableMarks.simplePage(doc.geometry(at: 0)))
            XCTAssertEqual(page.lines.map(\.text), ["First part", "One", "Two", "Three"])
            XCTAssertNil(PDFTableMarks.simplePage(try doc.geometry(at: 1)))
            XCTAssertNil(PDFTableMarks.simplePage(try doc.geometry(at: 2)))
        }
    }

    func testDirectFormPreservesPageNumberAndRejectsClippingOrRecursion() throws {
        func form(_ operators: String, box: String = "0 0 600 800", objects: String = "") -> String {
            """
            << /Type /XObject /Subtype /Form /BBox [\(box)] /Length \(operators.utf8.count)
            /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /\(simpleFont) >> >>
            /XObject << \(objects) >> >> >>
            stream
            \(operators)
            endstream
            """
        }
        let footer = "BT /F1 10 Tf 280 36 Td (42) Tj ET"
        let body = "BT /F1 10 Tf 50 610 Td (Body line) Tj ET"
        // With three pages and a single font the first extra object is number ten.
        let objects = [form("/Footer Do", objects: "/Footer 11 0 R"), form(footer),
                       form(footer, box: "0 0 20 20"), form("/Self Do", objects: "/Self 13 0 R")]
        try withPDF(contents: ["\(body) /X1 Do", "\(body) /X3 Do", "\(body) /X4 Do"],
                    fonts: [simpleFont], extraObjects: objects) { url, _ in
            let doc = try PaperDocument(url: url)
            let page = try XCTUnwrap(PDFTableMarks.simplePage(doc.geometry(at: 0)))
            XCTAssertEqual(page.lines.map(\.text), ["Body line", "42"])
            XCTAssertNil(PDFTableMarks.simplePage(try doc.geometry(at: 1)))
            XCTAssertNil(PDFTableMarks.simplePage(try doc.geometry(at: 2)))
        }
    }

    func testDirectTextUsesExplicitGlyphNamesAndRejectsInlineImages() throws {
        let font = simpleFont.replacingOccurrences(of: "/WinAnsiEncoding",
            with: "<< /Differences [65 /fi /n /e] >>")
        let text = "BT /F1 10 Tf 72 720 Td (ABC) Tj ET"
        let image = "q 10 0 0 10 72 630 cm BI /W 1 /H 1 /BPC 8 /CS /G /F /AHx ID 00> EI Q"
        try withPDF(contents: [text, "\(text) \(image)", "\(text) BT /F1 10 Tf 72 660 Td (D) Tj ET"],
                    fonts: [font]) { url, _ in
            let doc = try PaperDocument(url: url)
            let page = try XCTUnwrap(PDFTableMarks.simplePage(doc.geometry(at: 0)))
            XCTAssertEqual(page.lines.map(\.text), ["fine"])
            XCTAssertNil(PDFTableMarks.simplePage(try doc.geometry(at: 1)))
            XCTAssertNil(PDFTableMarks.simplePage(try doc.geometry(at: 2)))
        }
    }

    func testLateUnsupportedOperatorInvalidatesEntireDirectPage() throws {
        let first = "BT /F1 10 Tf 72 720 Td (First line of the page) Tj ET"
        let suffixes = ["3 Tr (Hidden) Tj", "4 Ts (Exponent) Tj", "0 1 -1 0 72 640 Tm (Rotated) Tj",
                        "(\\200) Tj", "/Span << /ActualText (Alt) >> BDC (Original) Tj EMC",
                        "[(Left) -3000 (Right)] TJ", "(Body) Tj 0 3 Td (Raised) Tj"]
        let pages = suffixes.map { "\(first) BT /F1 10 Tf 72 665 Td \($0) ET" }
        try withPDF(contents: pages, fonts: [simpleFont]) { url, _ in
            let document = try PaperDocument(url: url)
            for i in pages.indices {
                XCTAssertNil(PDFTableMarks.simplePage(try document.geometry(at: i)), suffixes[i])
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let automatic = try document.parseArticle(options: .init(useOCR: false))
            let reference = try document.parseArticle(options: .init(useOCR: false, useDirectText: false))
            XCTAssertEqual(try encoder.encode(automatic), try encoder.encode(reference))
        }
    }

    func testMixedDirectAndPDFKitPagesKeepRunningHeadersAndOrder() throws {
        let pages = (1...14).map { n in
            let mode = n.isMultiple(of: 3) ? "0 Tr" : ""
            return """
            BT /F1 10 Tf 72 765 Td (A Repeated Running Title) Tj ET
            BT /F1 10 Tf \(mode) 72 680 Td (The body of page \(n) is here.) Tj ET
            """
        }
        try withPDF(contents: pages, fonts: [simpleFont]) { url, _ in
            let document = try PaperDocument(url: url)
            XCTAssertNotNil(PDFTableMarks.simplePage(try document.geometry(at: 0)))
            XCTAssertNil(PDFTableMarks.simplePage(try document.geometry(at: 2)))
            let serial = try document.parseArticle(options: .init(useOCR: false, maxConcurrentPages: 1))
            let parallel = try document.parseArticle(options: .init(useOCR: false, maxConcurrentPages: 4))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            XCTAssertEqual(try encoder.encode(serial), try encoder.encode(parallel))
            XCTAssertEqual(serial.margins?.filter { $0.kind == .header }.count, pages.count)
        }
    }

    func testReadingOrderAndFigureExport() throws {
        let source = """
        BT /F1 18 Tf 180 758 Td (A Two Column Paper) Tj ET
        BT /F1 10 Tf 50 700 Td (Left column begins with a sentence of body text.) Tj ET
        BT /F1 10 Tf 50 688 Td (Left column continues with enough words to detect it.) Tj ET
        BT /F1 10 Tf 50 676 Td (Left column has another full line of normal prose.) Tj ET
        BT /F1 10 Tf 50 664 Td (Left column adds a fourth line for gutter detection.) Tj ET
        BT /F1 10 Tf 50 652 Td (Left column finishes with its own text.) Tj ET
        BT /F1 10 Tf 320 700 Td (Right column begins with a sentence of body text.) Tj ET
        BT /F1 10 Tf 320 688 Td (Right column continues with another line of prose.) Tj ET
        BT /F1 10 Tf 320 676 Td (Right column has a third line written entirely in prose.) Tj ET
        BT /F1 10 Tf 320 664 Td (Right column has a fourth line to detect the gutter.) Tj ET
        BT /F1 10 Tf 320 652 Td (Right column ends with a final line before the chart.) Tj ET
        0 0.3 1 rg 333 520 190 90 re f
        1 g BT /F1 10 Tf 340 525 Td (Inside plot) Tj ET
        0 g BT /F1 10 Tf 320 503 Td (Figure 1: A test chart.) Tj ET
        BT /F1 10 Tf 320 476 Td (A new right paragraph follows the figure below.) Tj ET
        """
        try withPDF(contents: [source]) { input, directory in
            let paper = try PaperDocument(url: input)
            let page = try paper.parsePage(at: 0)
            XCTAssertFalse(page.usedOCR)
            let figure = try XCTUnwrap(page.blocks.first { $0.kind == .figure })
            XCTAssertEqual(figure.text, "Figure 1: A test chart.")
            XCTAssertTrue(figure.bounds.contains(CGPoint(x: 333, y: 280)))
            XCTAssertTrue(figure.bounds.contains(CGPoint(x: 522, y: 191)))
            XCTAssertLessThan(figure.bounds.maxY, try XCTUnwrap(figure.captionBounds).minY)
            XCTAssertFalse(page.blocks.contains { $0.kind == .paragraph && $0.text?.contains("Inside plot") == true })

            let output = directory.appendingPathComponent("export #1.md")
            let layoutPDF = directory.appendingPathComponent("layout.pdf")
            let result = try paper.exportMarkdown(to: output, options: .init(layoutPDF: layoutPDF))
            let markdown = try String(contentsOf: output, encoding: .utf8)
            let annotated = try XCTUnwrap(PDFDocument(url: layoutPDF)?.page(at: 0))
            XCTAssertEqual(annotated.bounds(for: .mediaBox).size, page.size)
            XCTAssertTrue(annotated.string?.contains("Inside plot") == true)
            XCTAssertTrue(annotated.string?.contains("FIGURE 1") == true)
            XCTAssertTrue(annotated.string?.contains("CAP >") == true)
            XCTAssertEqual(result.images, 1)
            XCTAssertEqual(result.figureImageFallbacks, 0)
            let left = try XCTUnwrap(markdown.range(of: "Left column finishes"))
            let right = try XCTUnwrap(markdown.range(of: "Right column begins"))
            XCTAssertLessThan(left.lowerBound, right.lowerBound)
            XCTAssertTrue(markdown.contains("export%20%231-assets/p1-figure-"))
            let assets = try FileManager.default.contentsOfDirectory(
                at: directory.appendingPathComponent("export #1-assets"),
                includingPropertiesForKeys: nil
            )
            XCTAssertEqual(assets.count, 1)
            let asset = try XCTUnwrap(assets.first)
            XCTAssertEqual(asset.pathExtension, "svg")
            let svg = try String(contentsOf: asset, encoding: .utf8)
            XCTAssertTrue(svg.contains("<path "))
            XCTAssertFalse(svg.contains("<image "))
            XCTAssertTrue(markdown.contains("![Figure 1: A test chart.](export%20%231-assets/\(asset.lastPathComponent))"))
            try paper.exportMarkdown(to: output, options: .init(overwrite: true))
            let repeatedAssets = try FileManager.default.contentsOfDirectory(
                at: directory.appendingPathComponent("export #1-assets"), includingPropertiesForKeys: nil)
            XCTAssertEqual(assets, repeatedAssets)
            let pdfOutput = directory.appendingPathComponent("vector.md")
            try paper.exportMarkdown(to: pdfOutput, options: .init(figureFormat: .pdf))
            let pdf = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
                at: directory.appendingPathComponent("vector-assets"), includingPropertiesForKeys: nil).first)
            let crop = try XCTUnwrap(PDFDocument(url: pdf)?.page(at: 0))
            XCTAssertEqual(crop.bounds(for: .mediaBox).size, figure.bounds.size)
            XCTAssertTrue(crop.string?.contains("Inside plot") == true)
            XCTAssertTrue(try String(contentsOf: pdfOutput, encoding: .utf8).contains("[Open figure PDF]("))
            let pngOutput = directory.appendingPathComponent("preview.md")
            try paper.exportMarkdown(to: pngOutput, options: .init(figureFormat: .png))
            let png = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
                at: directory.appendingPathComponent("preview-assets"), includingPropertiesForKeys: nil).first)
            XCTAssertEqual(Data(try Data(contentsOf: png).prefix(4)), Data([137, 80, 78, 71]))
            let failedOutput = directory.appendingPathComponent("failed.md")
            let failingWorker = FormulaOCR(executable: URL(fileURLWithPath: "/usr/bin/false"))
            XCTAssertThrowsError(try paper.exportMarkdown(to: failedOutput, options: .init(formulaOCR: failingWorker)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: failedOutput.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("failed-assets").path))
            XCTAssertThrowsError(try paper.exportMarkdown(to: output)) { error in
                guard case PaperError.outputExists = error else { return XCTFail("\(error)") }
            }
            XCTAssertThrowsError(try paper.exportMarkdown(to: input, options: .init(overwrite: true)))
            try paper.exportMarkdown(to: output, options: .init(parse: .init(detectVisuals: false), overwrite: true))
            let textOnly = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(textOnly.contains("Inside plot"))
            XCTAssertFalse(textOnly.contains("!["))
        }
    }

    func testCenteredHeadingAboveChartIsSeparateFromBothPlotAndCaption() throws {
        let source = """
        BT /F1 10 Tf 80 720 Td (The following measurements were taken under the same conditions.) Tj ET
        BT /F1 10 Tf 80 706 Td (The two series cover the entire observation period.) Tj ET
        BT /F1 15 Tf 193 666 Td (Daily readings from both stations.) Tj ET
        0 0.3 1 rg 120 490 372 155 re f
        1 g BT /F1 10 Tf 162 530 Td (Series A) Tj ET
        0 g BT /F1 10 Tf 120 475 Td (Figure 1. The temperature comparison.) Tj ET
        BT /F1 10 Tf 80 438 Td (The next paragraph starts after the complete illustration.) Tj ET
        """
        try withPDF(contents: [source]) { input, _ in
            let paper = try PaperDocument(url: input)
            let page = try paper.parsePage(at: 0, options: .init(useOCR: false))
            let title = try XCTUnwrap(page.blocks.first { $0.kind == .heading })
            let figure = try XCTUnwrap(page.blocks.first { $0.kind == .figure })
            XCTAssertEqual(title.text, "Daily readings from both stations.")
            XCTAssertLessThan(title.bounds.maxY, figure.bounds.minY)
            XCTAssertTrue(figure.bounds.contains(CGRect(x: 120, y: 155, width: 372, height: 155)))
            XCTAssertLessThan(figure.bounds.maxY, try XCTUnwrap(figure.captionBounds).minY)
            XCTAssertFalse(page.blocks.contains { $0.text == "Series A" })
            let article = try paper.parseArticle(options: .init(useOCR: false))
            XCTAssertNil(article.frontMatter?.title)
            XCTAssertEqual(article.sections?.compactMap { $0.heading?.text }, [title.text!])
        }
    }

    func testReadingBandsCanUseDifferentGuttersAboveAndBelowSpanningContent() throws {
        let size = CGSize(width: 600, height: 800)
        func column(_ name: String, x: CGFloat, y: CGFloat, width: CGFloat) throws -> [TextLine] {
            try (0..<5).map { row in
                try XCTUnwrap(TextLine(text: "\(name) carries a full line of readable ordinary prose.",
                                       bounds: CGRect(x: x, y: y + CGFloat(row) * 14, width: width, height: 10)))
            }
        }
        let lines = try column("Upper left", x: 50, y: 80, width: 132)
            + column("Upper right", x: 208, y: 80, width: 330)
            + column("Lower left", x: 50, y: 340, width: 306)
            + column("Lower right", x: 376, y: 340, width: 162)
        let figure = PaperBlock(.figure, bounds: CGRect(x: 60, y: 180, width: 480, height: 105), text: "Figure 1")
        let layout = PageLayout(lines: lines, size: size).compose(visuals: [figure], firstPage: false)
        let upper = try XCTUnwrap(layout.bands.first(where: { $0.bounds.minY <= 80 && 80 < $0.bounds.maxY })?.gutter)
        let lower = try XCTUnwrap(layout.bands.first(where: { $0.bounds.minY <= 340 && 340 < $0.bounds.maxY })?.gutter)
        XCTAssertLessThan(upper, 210)
        XCTAssertGreaterThan(lower, 355)
        XCTAssertTrue(layout.bands.contains { $0.gutter == nil && $0.bounds.contains(figure.bounds.center) })
        XCTAssertEqual(layout.blocks.compactMap { $0.text?.split(separator: " ").prefix(2).joined(separator: " ") },
                       ["Upper left", "Upper right", "Figure 1", "Lower left", "Lower right"])
    }

    func testPublicationSidebarSeparatesPDFKitLinesThatCrossTheGutter() throws {
        func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8)))
        }
        var lines = try [line("OPEN ACCESS", x: 48, y: 260, width: 75),
                         line("Citation: A. Example", x: 36, y: 275, width: 148),
                         line("Published: January 1", x: 36, y: 310, width: 142),
                         line("Funding: A grant", x: 36, y: 360, width: 145),
                         line("The funders had no role.", x: 36, y: 385, width: 148),
                         line("Fused native line", x: 36, y: 372, width: 525)]
        for row in 0..<6 {
            lines.append(try line("Body sentence \(row) stays in the main paragraph.", x: 200,
                                  y: 265 + CGFloat(row) * 15, width: 360))
        }
        let aside = SpatialCharacter(text: "Award number 42.", bounds: CGRect(x: 36, y: 372, width: 128, height: 8),
                                     followsSpace: false, offset: 0)
        let main = SpatialCharacter(text: "Body text on the same baseline.",
                                    bounds: CGRect(x: 200, y: 372, width: 270, height: 8), followsSpace: true, offset: 18)
        let sidebar = try XCTUnwrap(PublicationSidebar.extract(from: lines, size: CGSize(width: 612, height: 792),
                                                             characters: { _ in [aside, main] }))
        XCTAssertEqual(sidebar.blocks.count, 4)
        XCTAssertTrue(sidebar.blocks.last?.text?.contains("Award number 42.") == true)
        XCTAssertTrue(sidebar.body.contains { $0.text == main.text })
        XCTAssertFalse(sidebar.body.contains { $0.text.contains("Funding:") })
    }

    func testFigurePreviewKeepsSourcePixelsWithVectorOverlays() throws {
        func stream(_ dictionary: String, _ bytes: String) -> String {
            "<< \(dictionary) /Length \(bytes.utf8.count + 1) >>\nstream\n\(bytes)\nendstream"
        }
        let source = """
        q 1 0 0 1 100 450 cm /X3 Do Q
        0 g BT /F1 10 Tf 110 425 Td (Figure 1: An image with a vector overlay.) Tj ET
        """
        let image = stream("""
        /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8
        /Filter /ASCIIHexDecode /SMask 7 0 R
        """, "FF000000FF000000FFFFFFFF>")
        let mask = stream("""
        /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode
        """, "FF0080FF>")
        let form = stream("""
        /Subtype /Form /BBox [0 0 180 160] /Resources << /XObject << /Im 6 0 R >> >>
        /Group << /S /Transparency /CS /DeviceRGB /I true >>
        """, """
        0 0 180 160 re W n
        q 180 0 0 160 0 0 cm /Im Do Q
        0 G 1 w 20 20 m 50 20 90 140 160 130 c S
        """)
        try withPDF(contents: [source], extraObjects: [image, mask, form]) { input, directory in
            let paper = try PaperDocument(url: input)
            let geometry = try paper.geometry(at: 0)
            let resources = PDFRasterResources.estimate(geometry.page)
            // The form references the same RGB object as the page. The mask also
            // appears as an image resource in this fixture.
            XCTAssertEqual(resources.estimatedBytes, 36)
            XCTAssertEqual(resources.schedulingCost, 0)
            XCTAssertFalse(resources.needsTiledRendering)
            let region = CGRect(x: 90, y: 175, width: 200, height: 195)
            let full = try geometry.bitmap(region: region, dpi: 72, grayscale: true)
            let tiled = try geometry.bitmap(region: region, dpi: 72, grayscale: true, tileSize: (47, 43))
            let fullBytes = try XCTUnwrap(full.data)
            let tiledBytes = try XCTUnwrap(tiled.data)
            for row in 0..<full.height {
                XCTAssertEqual(memcmp(fullBytes.advanced(by: row * full.bytesPerRow),
                                      tiledBytes.advanced(by: row * tiled.bytesPerRow), full.width), 0, "row \(row)")
            }

            let output = directory.appendingPathComponent("mixed.md")
            let result = try paper.exportMarkdown(to: output)
            XCTAssertEqual(result.images, 1)
            XCTAssertEqual(result.figureImageFallbacks, 0)
            let asset = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
                at: directory.appendingPathComponent("mixed-assets"), includingPropertiesForKeys: nil).first)
            XCTAssertEqual(asset.pathExtension, "svg")
            let svg = try String(contentsOf: asset, encoding: .utf8)
            XCTAssertTrue(svg.contains("<clipPath "))
            XCTAssertTrue(svg.contains("C50.0 20.0 90.0 140.0 160.0 130.0"))
            let marker = try XCTUnwrap(svg.range(of: "data:image/png;base64,"))
            let end = try XCTUnwrap(svg[marker.upperBound...].firstIndex(of: "\""))
            let data = try XCTUnwrap(Data(base64Encoded: String(svg[marker.upperBound..<end])))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.width, 2)
            XCTAssertEqual(decoded.height, 2)
            XCTAssertTrue([.last, .first, .premultipliedLast, .premultipliedFirst].contains(decoded.alphaInfo))
        }
    }

    func testLargeImageStreamRestoresTheAllocatorAndPreservesBytes() throws {
        let count = 1024 * 1024
        let pixels = String(repeating: "3FA2", count: count / 2) + ">\n"
        let image = """
        << /Subtype /Image /Width 1024 /Height 1024 /ColorSpace /DeviceGray /BitsPerComponent 8
           /Filter /ASCIIHexDecode /Length \(pixels.utf8.count) >>
        stream
        \(pixels)endstream
        """
        let source = "q 120 0 0 80 57 300 cm /X1 Do Q"
        try withPDF(contents: [source], extraObjects: [image]) { input, _ in
            let paper = try PaperDocument(url: input)
            let placement = PDFImagePlacements.largeImages(on: try paper.geometry(at: 0))
            XCTAssertEqual(placement, [CGRect(x: 57, y: 420, width: 120, height: 80)])
            let document = try XCTUnwrap(CGPDFDocument(input as CFURL))
            let page = try XCTUnwrap(document.page(at: 1))
            let content = CGPDFContentStreamCreateWithPage(page)
            defer { CGPDFContentStreamRelease(content) }
            let object = try XCTUnwrap(CGPDFContentStreamGetResource(content, "XObject", "X1"))
            var stream: CGPDFStreamRef?
            XCTAssertTrue(CGPDFObjectGetValue(object, .stream, &stream))
            let prior = CFAllocatorGetDefault().takeUnretainedValue()
            var format = CGPDFDataFormat.raw
            let data = try XCTUnwrap(PDFImageBuffer.copy(try XCTUnwrap(stream), format: &format, estimatedSize: count))
            XCTAssertTrue(prior === CFAllocatorGetDefault().takeUnretainedValue())
            XCTAssertEqual(format, .raw)
            XCTAssertEqual(CFDataGetLength(data), count)
            let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
            XCTAssertEqual(bytes[0], 0x3F)
            XCTAssertEqual(bytes[count - 1], 0xA2)
            withExtendedLifetime(document) {}
        }
    }

    func testOpaqueMaskAnalysisPreservesTransparentImagesAndSourceDrawing() throws {
        let count = 1_000_000
        func deflate(_ bytes: Data) throws -> Data {
            var length = compressBound(uLong(bytes.count))
            var compressed = Data(count: Int(length))
            let status = bytes.withUnsafeBytes { source in
                compressed.withUnsafeMutableBytes { target in
                    compress2(target.bindMemory(to: UInt8.self).baseAddress, &length,
                              source.bindMemory(to: UInt8.self).baseAddress, uLong(bytes.count), Z_BEST_SPEED)
                }
            }
            XCTAssertEqual(status, Z_OK)
            return Data(compressed.prefix(Int(length)))
        }
        var colors = Data(count: count * 3)
        colors.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            for y in 0..<1000 {
                for x in 0..<1000 {
                    let offset = (y * 1000 + x) * 3
                    pixels[offset] = UInt8(truncatingIfNeeded: (x / 9) * 13)
                    pixels[offset + 1] = UInt8(truncatingIfNeeded: (y / 11) * 17)
                    pixels[offset + 2] = 42
                }
            }
        }
        let color = try deflate(colors)
        let opaque = try deflate(Data(repeating: 255, count: count))
        var alpha = Data(repeating: 255, count: count)
        alpha.resetBytes(in: 0..<(count / 2))
        let translucent = try deflate(alpha)

        let payloads = [color, opaque, color, translucent]
        let labels = zip(["a", "b", "c", "d"], payloads).map { String(repeating: $0, count: $1.count) }
        let properties = ["/DeviceRGB /SMask 7 0 R", "/DeviceGray", "/DeviceRGB /SMask 9 0 R", "/DeviceGray"]
        let objects = zip(labels, properties).map { label, property in
            """
            << /Type /XObject /Subtype /Image /Width 1000 /Height 1000 /BitsPerComponent 8
               /ColorSpace \(property) /Filter /FlateDecode /Length \(label.utf8.count) >>
            stream
            \(label)
            endstream
            """
        }
        let content = """
        q 155.5 0 0 134.8 55.307 415.117 cm /X1 Do Q
        q 155.5 0 0 134.8 230.1 415.1 cm /X3 Do Q
        BT /F1 10 Tf 63 500 Td (Text over the first image.) Tj ET
        BT /F1 10 Tf 55 370 Td (Literal /SMask 7 0 R inside page text.) Tj ET
        """
        try withPDF(contents: [content], extraObjects: objects) { input, _ in
            var bytes = try Data(contentsOf: input)
            for (label, payload) in zip(labels, payloads) {
                let range = try XCTUnwrap(bytes.range(of: Data(label.utf8)))
                bytes.replaceSubrange(range, with: payload)
            }
            try bytes.write(to: input)
            let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
            let original = try XCTUnwrap(CGPDFDocument(provider))
            let analysis = try XCTUnwrap(PDFOpaqueMaskAnalysis.prepare(data: bytes, original: original, pages: [1]))
            let alternate = try XCTUnwrap(analysis.open())
            let before = try XCTUnwrap(original.page(at: 1))
            let after = try XCTUnwrap(alternate.page(at: 1))

            func hasMask(_ page: CGPDFPage, _ name: String) throws -> Bool {
                let resources = try XCTUnwrap(pdfPageResources(page))
                let images = try XCTUnwrap(pdfDictionary(resources, "XObject"))
                let image = try XCTUnwrap(pdfStream(images, name))
                let dictionary = try XCTUnwrap(CGPDFStreamGetDictionary(image))
                return pdfHas(dictionary, "SMask")
            }
            XCTAssertTrue(try hasMask(before, "X1"))
            XCTAssertFalse(try hasMask(after, "X1"))
            XCTAssertTrue(try hasMask(after, "X3"))

            let oldGeometry = try PageGeometry(reference: before, index: 0)
            let newGeometry = try PageGeometry(reference: after, index: 0)
            let originalBitmap = try oldGeometry.bitmap(region: oldGeometry.bounds, dpi: 72, grayscale: true)
            let analysisBitmap = try newGeometry.bitmap(region: newGeometry.bounds, dpi: 72, grayscale: true)
            let originalPixels = try XCTUnwrap(originalBitmap.data)
            let analysisPixels = try XCTUnwrap(analysisBitmap.data)
            XCTAssertEqual(originalBitmap.bytesPerRow, analysisBitmap.bytesPerRow)
            XCTAssertEqual(memcmp(originalPixels, analysisPixels, originalBitmap.bytesPerRow * originalBitmap.height), 0)

            let reader = try XCTUnwrap(analysis.reader())
            let cached = try XCTUnwrap(reader.drawingPage(for: oldGeometry))
            XCTAssertTrue(cached.canDrawWholePage)
            let cachedResources = try XCTUnwrap(pdfPageResources(cached.page))
            let cachedObjects = try XCTUnwrap(pdfDictionary(cachedResources, "XObject"))
            let cachedFirst = try XCTUnwrap(pdfStream(cachedObjects, "X1"))
            XCTAssertEqual(pdfName(CGPDFStreamGetDictionary(cachedFirst), "Subtype"), "Form")
            XCTAssertTrue(try hasMask(cached.page, "X3"))
            let cachedGeometry = try PageGeometry(reference: cached.page, index: 0)
            let cachedBitmap = try cachedGeometry.bitmap(region: cachedGeometry.bounds, dpi: 72, grayscale: true)
            let cachedPixels = try XCTUnwrap(cachedBitmap.data)
            let stride = originalBitmap.bytesPerRow
            XCTAssertEqual(cachedBitmap.bytesPerRow, stride)
            XCTAssertEqual(memcmp(originalPixels, cachedPixels, stride * originalBitmap.height), 0)
            let tiles = (width: 128, height: 160)
            let tiled = try cachedGeometry.bitmap(region: cachedGeometry.bounds, dpi: 72, grayscale: true,
                                                 tileSize: tiles)
            let tiledPixels = try XCTUnwrap(tiled.data)
            XCTAssertEqual(tiled.bytesPerRow, stride)
            XCTAssertEqual(memcmp(originalPixels, tiledPixels, stride * originalBitmap.height), 0)
            XCTAssertEqual(try Data(contentsOf: input), bytes)
        }
    }

    func testRegionalInkVerifiesFigureEdgesAndPaintsUnresolvedInterior() throws {
        let continuous = """
        0 g 95 550 5 178 re f 280 550 6 178 re f 117 677 155 3 re f
        """
        let interrupted = """
        0 g 95 700 5 28 re f 280 700 6 28 re f
        95 550 5 45 re f 280 550 6 45 re f 125 635 130 26 re f
        """
        try withPDF(contents: [continuous, interrupted]) { input, _ in
            let paper = try PaperDocument(url: input)
            let image = CGRect(x: 90, y: 70, width: 200, height: 190)
            let search = CGRect(x: 90, y: 65, width: 200, height: 205)
            let rule = CGRect(x: 118, y: 118, width: 150, height: 8)
            for index in 0..<2 {
                let geometry = try paper.geometry(at: index)
                let full = try InkMap(geometry: geometry)
                let regional = try InkMap(geometry: geometry, regional: true, imageBounds: [image])
                let exact = full.bands(in: search, joiningGap: 25)
                XCTAssertEqual(exact.count, index == 0 ? 1 : 3)
                XCTAssertEqual(regional.bands(in: search, joiningGap: 25, around: image), exact)
                if index == 0 {
                    XCTAssertTrue(regional.hasFigureEvidence(in: try XCTUnwrap(exact.first), text: []))
                    let expectedRules = full.horizontalRules(in: rule)
                    XCTAssertFalse(expectedRules.isEmpty)
                    XCTAssertEqual(regional.horizontalRules(in: rule), expectedRules)
                }
            }
        }
    }

    func testRotationsAndCropBoxUseSameCoordinatesForTextAndRendering() throws {
        let content = """
        0 0 1 rg 130 220 44 24 re f
        0 g BT /F1 12 Tf 140 252 Td (Visible label) Tj ET
        BT /F1 12 Tf 5 660 Td (Outside crop) Tj ET
        """
        let pageExtras = [0, 90, 180, 270].map { "/CropBox [30 40 470 640] /Rotate \($0)" }
        try withPDF(contents: Array(repeating: content, count: 4), pageExtras: pageExtras) { input, _ in
            let paper = try PaperDocument(url: input)
            let expected = [
                CGRect(x: 100, y: 396, width: 44, height: 24),
                CGRect(x: 180, y: 100, width: 24, height: 44),
                CGRect(x: 296, y: 180, width: 44, height: 24),
                CGRect(x: 396, y: 296, width: 24, height: 44)
            ]
            for (index, bounds) in expected.enumerated() {
                let page = try paper.parsePage(at: index, options: .init(useOCR: false))
                XCTAssertEqual(page.size, index.isMultiple(of: 2) ? CGSize(width: 440, height: 600)
                                                                  : CGSize(width: 600, height: 440))
                let label = try XCTUnwrap(page.blocks.first)
                XCTAssertEqual(label.text, "Visible label")
                let image = try paper.renderRegion(page: index, bounds: bounds, dpi: 144)
                XCTAssertEqual(image.width, Int(bounds.width) * 2)
                XCTAssertEqual(image.height, Int(bounds.height) * 2)
                let bytes = try XCTUnwrap(image.dataProvider?.data)
                let data = try XCTUnwrap(CFDataGetBytePtr(bytes))
                let center = image.bytesPerRow * (image.height / 2) + image.width / 2 * 4
                XCTAssertLessThan(data[center], 20)
                XCTAssertGreaterThan(data[center + 2], 230)
                let pdf = try paper.pdfRegion(page: index, bounds: bounds)
                let provider = try XCTUnwrap(CGDataProvider(data: pdf as CFData))
                let vector = try XCTUnwrap(CGPDFDocument(provider)?.page(at: 1))
                XCTAssertEqual(vector.getBoxRect(.mediaBox).size, bounds.size)
                let color = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                   bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                color.scaleBy(x: 1 / bounds.width, y: 1 / bounds.height)
                color.drawPDFPage(vector)
                let pixel = try XCTUnwrap(color.data).assumingMemoryBound(to: UInt8.self)
                XCTAssertLessThan(pixel[0], 20)
                XCTAssertGreaterThan(pixel[2], 230)
            }
            XCTAssertThrowsError(try paper.parsePage(at: -1))
        }
    }

    func testTableFontIndexPreservesSourceOrderForEquidistantBaselines() throws {
        // PDF drawing order is the reverse of the vertical sort order.
        let source = """
        BT /F2 10 Tf 110 699 Td (Bold) Tj ET
        BT /F1 10 Tf 110 701 Td (Plain) Tj ET
        BT /F1 10 Tf 200 700 Td (Other) Tj ET
        """
        try withPDF(contents: [source], fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let paper = try PaperDocument(url: input)
            let marks = PDFTableMarks(geometry: try paper.geometry(at: 0))
            func glyph(_ baseline: CGFloat) -> SpatialCharacter {
                SpatialCharacter(text: "B", bounds: CGRect(x: 110, y: baseline - 8, width: 4, height: 10),
                                 followsSpace: false, offset: 0)
            }
            XCTAssertTrue(marks.bold(glyph(100)))
            XCTAssertFalse(marks.bold(glyph(99)))
            XCTAssertTrue(marks.bold(glyph(101)))
            XCTAssertFalse(marks.bold(glyph(104)))
        }
    }

    func testSampledTablesAndRegularPagesMatchSerialExport() throws {
        let contents = (1...19).map { i in
            let table = i.isMultiple(of: 2) ? """
            BT /F1 10 Tf 100 636 Td (Table \(i). Summary of observations.) Tj ET
            0 G 0.6 w 100 620 m 422 620 l S
            BT /F1 10 Tf 108 607 Td (Method) Tj ET
            BT /F1 10 Tf 220 607 Td (Score) Tj ET
            100 600 m 422 600 l S
            BT /F1 10 Tf 108 586 Td (Sample) Tj ET
            BT /F2 10 Tf 220 586 Td (\(i).5) Tj ET
            100 575 m 422 575 l S
            """ : ""
            return """
            BT /F1 8 Tf 80 758 Td (Repeated publication title) Tj ET
            BT /F1 10 Tf 80 691 Td (The source page for this observation is page \(i).) Tj ET
            \(table)
            """
        }
        try withPDF(contents: contents, fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            func export(_ workers: Int?) throws -> Data {
                let paper = try PaperDocument(url: input)
                let article = try paper.parseArticle(options: .init(useOCR: false, maxConcurrentPages: workers))
                XCTAssertEqual(article.pageCount, contents.count)
                let tables = (article.sections ?? []).flatMap { $0.blocks ?? [] }.compactMap { $0.block.table }
                XCTAssertEqual(tables.count, 9)
                return try encoder.encode(article)
            }
            let serial = try export(1)
            for workers: Int? in [2, 4, nil, 8, nil] {
                XCTAssertEqual(try export(workers), serial)
            }
        }
    }

    func testTableStylesAreLimitedToTheMarkedText() throws {
        let source = """
        BT /F1 10 Tf 100 736 Td (Table 1. Results by method.) Tj ET
        0 G 0.6 w 100 720 m 422 720 l S
        BT /F1 10 Tf 108 707 Td (Method) Tj ET
        BT /F1 10 Tf 220 707 Td (Score) Tj ET
        BT /F1 10 Tf 345 707 Td (Check) Tj ET
        100 700 m 422 700 l S
        BT /F1 10 Tf 108 686 Td (First) Tj ET
        BT /F2 10 Tf 220 686 Td (95.2) Tj /F1 10 Tf [ -250 (pts) ] TJ ET
        BT /F1 10 Tf 345 686 Td (A) Tj ET
        BT /F1 10 Tf 108 673 Td (Second) Tj ET
        BT /F1 10 Tf 220 673 Td (94.1 pts) Tj ET
        q 1 0 0 1 220 672 cm 0.35 w 0 0 m 19.46 0 l S Q
        BT /F1 10 Tf 345 673 Td (B) Tj ET
        100 665 m 422 665 l S
        """
        try withPDF(contents: [source], fonts: ["Helvetica", "Helvetica-Bold"]) { input, directory in
            let paper = try PaperDocument(url: input)
            let table = try XCTUnwrap(paper.parsePage(at: 0).blocks.first { $0.kind == .table }?.table)
            XCTAssertEqual(table.rows[1].cells[1].runs.filter(\.isBold).map(\.text), ["95.2"])
            XCTAssertEqual(table.rows[2].cells[1].runs.filter(\.isUnderlined).map(\.text), ["94.1"])
            let output = directory.appendingPathComponent("styled.md")
            try paper.exportMarkdown(to: output)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains("| First | <strong>95.2</strong> pts | A |"))
            XCTAssertTrue(markdown.contains("| Second | <u>94.1</u> pts | B |"))
        }
    }

    func testAdjacentTablesAndAlgorithmsKeepTheirOwnCaptions() throws {
        let source = """
        0 g BT /F1 10 Tf 100 742 Td (A full line of prose before the material shown below.) Tj ET
        0 G 1 w 111 719 m 289 719 l S 111 681 m 289 681 l S
        BT /F1 10 Tf 112 708 Td (Name) Tj ET
        BT /F1 10 Tf 250 708 Td (Value) Tj ET
        BT /F1 10 Tf 112 698 Td (Alpha) Tj ET
        BT /F1 10 Tf 250 698 Td (10) Tj ET
        BT /F1 10 Tf 112 688 Td (Beta) Tj ET
        BT /F1 10 Tf 250 688 Td (20) Tj ET
        BT /F1 10 Tf 106 664 Td (Table 1: First measurements.) Tj ET
        111 650 m 289 650 l S 111 612 m 289 612 l S
        BT /F1 10 Tf 112 639 Td (Name) Tj ET
        BT /F1 10 Tf 250 639 Td (Value) Tj ET
        BT /F1 10 Tf 112 629 Td (Gamma) Tj ET
        BT /F1 10 Tf 250 629 Td (30) Tj ET
        BT /F1 10 Tf 112 619 Td (Delta) Tj ET
        BT /F1 10 Tf 250 619 Td (40) Tj ET
        BT /F1 10 Tf 106 594 Td (Table 2: Second measurements.) Tj ET
        BT /F1 8 Tf 106 578 Td (Note: Values are reported in points.) Tj ET
        BT /F1 10 Tf 100 554 Td (This paragraph belongs to the main prose in the paper.) Tj ET
        BT /F1 10 Tf 100 542 Td (The two procedures are printed in parallel beneath it.) Tj ET
        BT /F1 10 Tf 100 509 Td (Algorithm 1 Training) Tj ET
        BT /F1 10 Tf 280 509 Td (Algorithm 2 Sampling) Tj ET
        100 503 m 271 503 l S 280 503 m 439 503 l S
        BT /F1 10 Tf 104 492 Td (1: repeat) Tj ET
        BT /F1 10 Tf 284 492 Td (1: sample) Tj ET
        BT /F1 10 Tf 104 482 Td (2:) Tj ET
        BT /F1 10 Tf 127 482 Td (update the counter) Tj ET
        BT /F1 10 Tf 284 482 Td (2: return the sample) Tj ET
        100 472 m 271 472 l S 280 472 m 439 472 l S
        BT /F1 10 Tf 100 445 Td (This next line must stay in the text below the two algorithms.) Tj ET
        """
        try withPDF(contents: [source]) { input, directory in
            let paper = try PaperDocument(url: input)
            let page = try paper.parsePage(at: 0)
            let tables = page.blocks.filter { $0.kind == .table }
            XCTAssertEqual(tables.compactMap(\.text), ["Table 1: First measurements.", "Table 2: Second measurements."])
            XCTAssertEqual(tables.first?.tableRows, [["Name", "Value"], ["Alpha", "10"], ["Beta", "20"]])
            XCTAssertEqual(tables.last?.tableRows, [["Name", "Value"], ["Gamma", "30"], ["Delta", "40"]])
            XCTAssertEqual(tables.last?.note, "Note: Values are reported in points.")
            XCTAssertFalse(page.blocks.contains { $0.kind == .paragraph && $0.text?.hasPrefix("Note:") == true })
            let algorithms = page.blocks.filter { $0.kind == .algorithm }
            XCTAssertEqual(Set(algorithms.compactMap(\.text)), ["Algorithm 1 Training", "Algorithm 2 Sampling"])
            guard algorithms.count == 2 else { return }
            XCTAssertFalse(algorithms[0].bounds.intersects(algorithms[1].bounds))
            let training = try XCTUnwrap(algorithms.first { $0.text == "Algorithm 1 Training" }?.algorithmLines)
            XCTAssertEqual(training.compactMap(\.label), ["1:", "2:"])
            XCTAssertEqual(training.map(\.indentation), [0, 1])
            XCTAssertEqual(training.map(\.text), ["repeat", "update the counter"])
            XCTAssertTrue(page.blocks.contains { $0.text?.hasPrefix("This next line") == true })
            let output = directory.appendingPathComponent("tables.md")
            try paper.exportMarkdown(to: output)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains("| Alpha | 10 |"))
            XCTAssertTrue(markdown.contains("| Gamma | 30 |"))
            XCTAssertTrue(markdown.contains("| --- | --- |"))
            XCTAssertTrue(markdown.contains("`2:` &nbsp;&nbsp;&nbsp;&nbsp;update the counter"))
        }
    }

    func testCaptionedTableResolvesWrappedCellsAndBlankWorksheet() throws {
        let ruled = """
        BT /F1 10 Tf 100 749 Td (Table 1. Results by region.) Tj ET
        0 G 0.7 w 100 733 m 330 733 l 100 710 m 330 710 l 100 673 m 330 673 l 100 647 m 330 647 l S
        100 647 m 100 733 l 225 647 m 225 733 l 330 647 m 330 733 l S
        BT /F2 10 Tf 108 719 Td (Region) Tj ET
        BT /F2 10 Tf 235 719 Td (Total) Tj ET
        BT /F1 10 Tf 108 696 Td (Western) Tj ET
        BT /F1 10 Tf 108 683 Td (districts) Tj ET
        BT /F1 10 Tf 235 688 Td (14) Tj ET
        BT /F1 10 Tf 108 656 Td (South) Tj ET
        BT /F1 10 Tf 235 656 Td (18) Tj ET
        """
        let worksheet = """
        BT /F1 10 Tf 100 749 Td (Table 2. Sample worksheet.) Tj ET
        0 G 0.7 w 100 732 m 330 732 l 100 652 m 330 652 l S
        BT /F2 10 Tf 106 719 Td (Site) Tj ET
        BT /F2 10 Tf 175 719 Td (Observed depth) Tj ET
        BT /F1 10 Tf 106 700 Td (Maple) Tj ET
        BT /F1 10 Tf 106 681 Td (Cedar) Tj ET
        BT /F1 10 Tf 106 662 Td (Aspen) Tj ET
        """
        try withPDF(contents: [ruled, worksheet], fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let paper = try PaperDocument(url: input)
            let wrapped = try XCTUnwrap(paper.parsePage(at: 0).blocks.first { $0.kind == .table })
            XCTAssertEqual(wrapped.text, "Table 1. Results by region.")
            XCTAssertEqual(wrapped.tableRows, [["Region", "Total"], ["Western districts", "14"], ["South", "18"]])
            let blank = try XCTUnwrap(paper.parsePage(at: 1).blocks.first { $0.kind == .table })
            XCTAssertEqual(blank.tableRows, [["Site", "Observed depth"], ["Maple", ""], ["Cedar", ""], ["Aspen", ""]])
            XCTAssertEqual(blank.table?.rows[0].cells[1].runs.first?.isBold, true)
        }
    }

    func testRuledGroupsPreserveAlignedMetricColumns() throws {
        let source = """
        BT /F1 10 Tf 100 746 Td (Table 1. Regional measurements.) Tj ET
        0 G 0.7 w 100 730 m 355 730 l 100 710 m 355 710 l 100 664 m 355 664 l S
        100 664 m 100 730 l 194 664 m 194 730 l 355 664 m 355 730 l S
        BT /F2 10 Tf 108 718 Td (Region) Tj ET
        BT /F2 10 Tf 205 718 Td (Mean) Tj ET
        BT /F2 10 Tf 252 718 Td (SD) Tj ET
        BT /F2 10 Tf 302 718 Td (Range) Tj ET
        BT /F1 10 Tf 108 697 Td (North) Tj ET
        BT /F1 10 Tf 205 697 Td (24.0) Tj ET
        BT /F1 10 Tf 252 697 Td (3.1) Tj ET
        BT /F1 10 Tf 302 697 Td (7.4) Tj ET
        BT /F1 10 Tf 108 678 Td (South) Tj ET
        BT /F1 10 Tf 205 678 Td (18.6) Tj ET
        BT /F1 10 Tf 252 678 Td (2.5) Tj ET
        BT /F1 10 Tf 302 678 Td (5.3) Tj ET
        """
        let allColumnsRuled = source + "\n243 664 m 243 730 l 290 664 m 290 730 l S"
        try withPDF(contents: [source, allColumnsRuled], fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let paper = try PaperDocument(url: input)
            for index in 0..<2 {
                let table = try XCTUnwrap(paper.parsePage(at: index).blocks.first { $0.kind == .table })
                XCTAssertEqual(table.tableRows, [["Region", "Mean", "SD", "Range"],
                                                 ["North", "24.0", "3.1", "7.4"], ["South", "18.6", "2.5", "5.3"]])
            }
        }
    }

    func testGroupedTableHeaderAndEmptyCell() throws {
        let source = """
        BT /F1 10 Tf 100 736 Td (Table 1. Scores across two runs.) Tj ET
        0 G 0.6 w 100 720 m 450 720 l S
        BT /F1 10 Tf 190 706 Td (Run A) Tj ET
        BT /F1 10 Tf 336 706 Td (Run B) Tj ET
        160 700 m 282 700 l S 305 700 m 425 700 l S
        BT /F1 10 Tf 175 687 Td (Left) Tj ET
        BT /F1 10 Tf 246 687 Td (Right) Tj ET
        BT /F1 10 Tf 315 687 Td (Left) Tj ET
        BT /F1 10 Tf 388 687 Td (Right) Tj ET
        100 682 m 450 682 l S
        BT /F1 10 Tf 104 670 Td (Alpha) Tj ET
        BT /F1 10 Tf 177 670 Td (10) Tj ET
        BT /F1 10 Tf 249 670 Td (11) Tj ET
        BT /F1 10 Tf 317 670 Td (12) Tj ET
        BT /F1 10 Tf 390 670 Td (13) Tj ET
        BT /F1 10 Tf 104 658 Td (Beta) Tj ET
        BT /F1 10 Tf 177 658 Td (20) Tj ET
        BT /F1 10 Tf 249 658 Td (21) Tj ET
        BT /F1 10 Tf 317 658 Td (22) Tj ET
        BT /F1 10 Tf 390 658 Td (23) Tj ET
        BT /F1 10 Tf 104 646 Td (Gamma) Tj ET
        BT /F1 10 Tf 177 646 Td (30) Tj ET
        BT /F1 10 Tf 317 646 Td (32) Tj ET
        BT /F1 10 Tf 390 646 Td (33) Tj ET
        100 640 m 450 640 l S
        """
        try withPDF(contents: [source]) { input, directory in
            let paper = try PaperDocument(url: input)
            let block = try XCTUnwrap(paper.parsePage(at: 0).blocks.first { $0.kind == .table })
            let table = try XCTUnwrap(block.table)
            XCTAssertEqual(table.columnCount, 5)
            XCTAssertEqual(table.rows.first?.cells.map(\.columnSpan), [1, 2, 2])
            XCTAssertEqual(table.rows.first?.cells.map(\.text), ["", "Run A", "Run B"])
            XCTAssertEqual(block.tableRows?.last, ["Gamma", "30", "", "32", "33"])
            let output = directory.appendingPathComponent("grouped.md")
            try paper.exportMarkdown(to: output)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains("<th colspan=\"2\">Run A</th>"))
            XCTAssertTrue(markdown.contains("<td>30</td><td></td><td>32</td>"))
        }
    }

    func testGridFindsAnUncaptionedTableAfterTheCaptionedTable() throws {
        let source = """
        BT /F1 10 Tf 100 750 Td (Table 1. Captioned measurements.) Tj ET
        0 G 100 733 m 330 733 l S
        BT /F1 10 Tf 108 722 Td (Name) Tj ET
        BT /F1 10 Tf 240 722 Td (Value) Tj ET
        100 716 m 330 716 l S
        BT /F1 10 Tf 108 703 Td (Alpha) Tj ET
        BT /F1 10 Tf 240 703 Td (11) Tj ET
        BT /F1 10 Tf 108 688 Td (Beta) Tj ET
        BT /F1 10 Tf 240 688 Td (12) Tj ET
        100 680 m 330 680 l S
        BT /F1 10 Tf 100 647 Td (This paragraph separates the tables and belongs to the main text.) Tj ET
        100 598 m 330 598 l 100 574 m 330 574 l 100 542 m 330 542 l S
        100 521 m 330 521 l S
        100 521 0.55 77 re 226 521 0.55 77 re 329.45 521 0.55 77 re f
        BT /F2 10 Tf 108 583 Td (Method) Tj ET
        BT /F2 10 Tf 236 583 Td (Outcome) Tj ET
        BT /F1 10 Tf 108 561 Td (First line) Tj ET
        BT /F1 10 Tf 108 549 Td (second line) Tj ET
        BT /F1 10 Tf 236 560 Td (99.4) Tj ET
        BT /F1 10 Tf 108 529 Td (Next result) Tj ET
        BT /F1 10 Tf 236 529 Td (97.2) Tj ET
        BT /F1 10 Tf 100 490 Td (This prose comes after the table in the original reading order.) Tj ET
        """
        try withPDF(contents: [source], fonts: ["Helvetica", "Helvetica-Bold"]) { input, directory in
            let paper = try PaperDocument(url: input)
            let blocks = try paper.parsePage(at: 0).blocks
            let tables = blocks.filter { $0.kind == .table }
            XCTAssertEqual(tables.count, 2)
            XCTAssertEqual(tables.first?.text, "Table 1. Captioned measurements.")
            XCTAssertEqual(tables.first?.tableRows, [["Name", "Value"], ["Alpha", "11"], ["Beta", "12"]])
            let continuation = try XCTUnwrap(tables.last)
            XCTAssertNil(continuation.captionBounds)
            XCTAssertNil(continuation.text)
            XCTAssertEqual(continuation.tableRows, [["Method", "Outcome"], ["First line second line", "99.4"],
                                                    ["Next result", "97.2"]])
            XCTAssertEqual(continuation.table?.rows.first?.cells.first?.runs.first?.isBold, true)
            XCTAssertTrue(blocks.contains { $0.kind == .paragraph && $0.text?.hasPrefix("This prose comes after") == true })
            let output = directory.appendingPathComponent("continuation.md")
            try paper.exportMarkdown(to: output)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertEqual(markdown.components(separatedBy: "First line second line").count, 2)
        }
    }

    func testCaptionedThreeRuleTablesAllowASingleColumnOrDataRow() throws {
        let source = """
        BT /F1 10 Tf 100 745 Td (The following lists summarize the two trials.) Tj ET
        0 G 0.7 w 100 723 m 260 723 l S 100 705 m 260 705 l S 100 656 m 260 656 l S
        BT /F2 10 Tf 106 711 Td (Method) Tj ET
        BT /F1 10 Tf 106 691 Td (Maple) Tj ET
        BT /F1 10 Tf 106 678 Td (Cedar) Tj ET
        BT /F1 10 Tf 106 665 Td (Aspen) Tj ET
        BT /F1 10 Tf 100 641 Td (Table 4: Included methods.) Tj ET
        100 607 m 285 607 l S 100 589 m 285 589 l S 100 573 m 285 573 l S
        BT /F2 10 Tf 106 595 Td (Maple) Tj ET
        BT /F2 10 Tf 172 595 Td (Cedar) Tj ET
        BT /F2 10 Tf 237 595 Td (Aspen) Tj ET
        BT /F1 10 Tf 110 579 Td (0.48) Tj ET
        BT /F1 10 Tf 176 579 Td (0.61) Tj ET
        BT /F1 10 Tf 241 579 Td (0.74) Tj ET
        BT /F1 10 Tf 100 556 Td (Table 5: Performance by method.) Tj ET
        BT /F1 10 Tf 100 519 Td (The paragraph after both tables remains in the article.) Tj ET
        """
        try withPDF(contents: [source], fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let page = try PaperDocument(url: input).parsePage(at: 0)
            let tables = page.blocks.filter { $0.kind == .table }
            XCTAssertEqual(tables.compactMap(\.text), ["Table 4: Included methods.", "Table 5: Performance by method."])
            XCTAssertEqual(tables.first?.tableRows, [["Method"], ["Maple"], ["Cedar"], ["Aspen"]])
            XCTAssertEqual(tables.last?.tableRows, [["Maple", "Cedar", "Aspen"], ["0.48", "0.61", "0.74"]])
            XCTAssertEqual(tables.last?.table?.rows.first?.cells.first?.runs.first?.isBold, true)
            XCTAssertTrue(page.blocks.contains { $0.kind == .paragraph && $0.text?.hasPrefix("The paragraph after") == true })
        }
    }

    func testAlignedTableDoesNotConsumeTwoColumnProse() throws {
        let source = """
        BT /F1 10 Tf 100 714 Td (Method) Tj ET
        BT /F1 10 Tf 288 714 Td (Score) Tj ET
        BT /F1 10 Tf 100 698 Td (Alpha) Tj ET
        BT /F1 10 Tf 288 698 Td (31.8) Tj ET
        BT /F1 10 Tf 100 682 Td (Beta) Tj ET
        BT /F1 10 Tf 288 682 Td (26.4) Tj ET
        BT /F1 10 Tf 100 666 Td (Gamma) Tj ET
        BT /F1 10 Tf 288 666 Td (21.1) Tj ET
        BT /F1 10 Tf 70 552 Td (The first column discusses observations) Tj ET
        BT /F1 10 Tf 340 552 Td (The second column provides a different) Tj ET
        BT /F1 10 Tf 70 538 Td (that were recorded during the experiment) Tj ET
        BT /F1 10 Tf 340 538 Td (account of the observations reconstructed) Tj ET
        BT /F1 10 Tf 70 524 Td (with careful attention to the measurement) Tj ET
        BT /F1 10 Tf 340 524 Td (by a group that examined the same material) Tj ET
        BT /F1 10 Tf 70 510 Td (conditions described elsewhere in this paper.) Tj ET
        BT /F1 10 Tf 340 510 Td (under somewhat different assumptions.) Tj ET
        """
        try withPDF(contents: [source]) { input, _ in
            let paper = try PaperDocument(url: input)
            let blocks = try paper.parsePage(at: 0).blocks
            let tables = blocks.filter { $0.kind == .table }
            XCTAssertEqual(tables.count, 1)
            XCTAssertEqual(tables.first?.tableRows, [["Method", "Score"], ["Alpha", "31.8"], ["Beta", "26.4"],
                                                   ["Gamma", "21.1"]])
            XCTAssertNil(tables.first?.captionBounds)
            let body = blocks.filter { $0.kind == .paragraph }.compactMap(\.text).joined(separator: " ")
            XCTAssertTrue(body.contains("The first column discusses observations"))
            XCTAssertTrue(body.contains("The second column provides a different"))
        }
    }

    func testUnnumberedTableCaptionSurvivesFrontMatter() throws {
        let source = """
        BT /F2 17 Tf 185 741 Td (Table: Measurements) Tj ET
        0 G 180 724 m 370 724 l S
        BT /F1 9 Tf 186 712 Td (Method) Tj ET
        BT /F1 9 Tf 318 712 Td (Score) Tj ET
        180 705 m 370 705 l S
        BT /F1 9 Tf 186 695 Td (Alpha) Tj ET
        BT /F1 9 Tf 318 695 Td (13) Tj ET
        BT /F1 9 Tf 186 683 Td (Beta) Tj ET
        BT /F1 9 Tf 318 683 Td (21) Tj ET
        180 677 m 370 677 l S
        BT /F1 9 Tf 175 652 Td (The reported measurements were independently reproduced.) Tj ET
        """
        try withPDF(contents: [source], fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let article = try PaperDocument(url: input).parseArticle()
            let tables = (article.sections ?? []).flatMap { $0.blocks ?? [] }.map(\.block).filter { $0.kind == .table }
            XCTAssertNil(article.frontMatter?.title)
            XCTAssertEqual(tables.count, 1)
            XCTAssertEqual(tables.first?.text, "Table: Measurements")
            XCTAssertEqual(tables.first?.tableRows, [["Method", "Score"], ["Alpha", "13"], ["Beta", "21"]])
        }
    }

    func testTallOuterRowNeedsTwoMatchingDividerEnds() throws {
        var rules = PDFGridRules()
        rules.horizontal = [100, 190, 290].map { .init(position: $0, span: 20...410) }
        rules.vertical = [.init(position: 110, span: 100...410), .init(position: 280, span: 100...412)]
        let closed = try XCTUnwrap(TableGrid.ruled(from: rules).first)
        XCTAssertEqual(closed.rows, [100, 190, 290, 411])
        rules.vertical[1].span = 100...435
        let open = try XCTUnwrap(TableGrid.ruled(from: rules).first)
        XCTAssertEqual(open.rows, [100, 190, 290])
    }

    func testSingleColumnTableRequiresClosedRowBands() throws {
        let source = """
        0 G 0.75 w 95 590 270 80 re S
        95 650 m 365 650 l S 95 630 m 365 630 l S 95 610 m 365 610 l S
        BT /F1 10 Tf 102 657 Td (Competency) Tj ET
        BT /F1 10 Tf 102 637 Td (Reading) Tj ET
        BT /F1 10 Tf 102 617 Td (Listening) Tj ET
        BT /F1 10 Tf 102 597 Td (Speaking) Tj ET
        BT /F1 10 Tf 102 550 Td (Unframed list) Tj ET
        BT /F1 10 Tf 102 530 Td (Pencil) Tj ET
        BT /F1 10 Tf 102 510 Td (Eraser) Tj ET
        BT /F1 10 Tf 102 490 Td (Paper) Tj ET
        """
        try withPDF(contents: [source]) { input, _ in
            let blocks = try PaperDocument(url: input).parsePage(at: 0).blocks
            let tables = blocks.filter { $0.kind == .table }
            XCTAssertEqual(tables.count, 1)
            XCTAssertEqual(tables.first?.tableRows, [["Competency"], ["Reading"], ["Listening"], ["Speaking"]])
            XCTAssertTrue(blocks.contains { $0.kind != .table && $0.text?.contains("Eraser") == true })
        }
    }

    func testAlignedNumericSeriesPreservesInteriorBlanks() throws {
        let source = """
        BT /F1 10 Tf 120 650 Td (Year) Tj ET
        BT /F1 10 Tf 230 650 Td (Short) Tj ET
        BT /F1 10 Tf 340 650 Td (Long) Tj ET
        BT /F1 10 Tf 120 635 Td (1) Tj ET
        BT /F1 10 Tf 230 635 Td (10.1) Tj ET
        BT /F1 10 Tf 340 635 Td (40.2) Tj ET
        BT /F1 10 Tf 120 620 Td (2) Tj ET
        BT /F1 10 Tf 230 620 Td (11.2) Tj ET
        BT /F1 10 Tf 340 620 Td (41.3) Tj ET
        BT /F1 10 Tf 120 605 Td (3) Tj ET
        BT /F1 10 Tf 230 605 Td (12.3) Tj ET
        BT /F1 10 Tf 340 605 Td (42.4) Tj ET
        BT /F1 10 Tf 120 590 Td (4) Tj ET
        BT /F1 10 Tf 340 590 Td (43.5) Tj ET
        BT /F1 10 Tf 120 575 Td (5) Tj ET
        BT /F1 10 Tf 340 575 Td (44.6) Tj ET
        BT /F1 10 Tf 120 536 Td (Observations ended after the fifth year.) Tj ET
        """
        try withPDF(contents: [source]) { input, _ in
            let blocks = try PaperDocument(url: input).parsePage(at: 0).blocks
            let tables = blocks.filter { $0.kind == .table }
            XCTAssertEqual(tables.count, 1)
            XCTAssertEqual(tables.first?.tableRows, [["Year", "Short", "Long"], ["1", "10.1", "40.2"],
                                                    ["2", "11.2", "41.3"], ["3", "12.3", "42.4"],
                                                    ["4", "", "43.5"], ["5", "", "44.6"]])
            XCTAssertTrue(blocks.contains { $0.kind != .table && $0.text?.contains("fifth year") == true })
        }
    }

    func testTableCandidatesLeaveContentsEntriesInReadingOrder() throws {
        let first = """
        BT /F1 22 Tf 218 730 Td (Table of contents) Tj ET
        BT /F1 10 Tf 100 680 Td (Introduction) Tj ET
        BT /F1 10 Tf 425 680 Td (3) Tj ET
        BT /F1 10 Tf 100 663 Td (Preliminaries) Tj ET
        BT /F1 10 Tf 425 663 Td (11) Tj ET
        BT /F1 10 Tf 100 646 Td (Experimental notes) Tj ET
        BT /F1 10 Tf 425 646 Td (15) Tj ET
        BT /F1 10 Tf 100 629 Td (Summary of the evidence) Tj ET
        BT /F1 10 Tf 425 629 Td (23) Tj ET
        """
        let continued = """
        BT /F1 10 Tf 100 680 Td (Section 4.1 Data and methods) Tj ET
        BT /F1 10 Tf 425 680 Td (38) Tj ET
        BT /F1 10 Tf 100 663 Td (Section 4.2 The observations) Tj ET
        BT /F1 10 Tf 425 663 Td (45) Tj ET
        BT /F1 10 Tf 100 646 Td (Section 4.3 Analysis) Tj ET
        BT /F1 10 Tf 425 646 Td (49) Tj ET
        BT /F1 10 Tf 100 629 Td (Section 4.4 Results) Tj ET
        BT /F1 10 Tf 425 629 Td (65) Tj ET
        """
        try withPDF(contents: [first, continued]) { input, _ in
            let article = try PaperDocument(url: input).parseArticle()
            let blocks = (article.sections ?? []).flatMap { $0.blocks ?? [] }.map(\.block)
            XCTAssertEqual(article.frontMatter?.title?.text, "Table of contents")
            XCTAssertTrue((article.sections ?? []).compactMap(\.heading).isEmpty)
            XCTAssertTrue(blocks.allSatisfy { $0.kind != .table })
            XCTAssertTrue(blocks.contains { $0.text?.contains("Experimental notes") == true })
            XCTAssertTrue(blocks.contains { $0.text?.contains("Analysis") == true })
        }
    }

    func testMathSubsetEncodingsStayLocalToTheirFont() throws {
        let fonts = [
            "ABCDEF+CMEX10 /Encoding << /Differences [2 /summationdisplay 7 /braceex] >>",
            "IJKLMN+CMEX10 /Encoding << /Differences [2 /summationdisplay 7 /producttext] >>",
            "UVWXYZ+CMSY10 /Encoding << /Differences [2 /element 14 /prime] >>",
            "Helvetica /Encoding << /Differences [2 /arrowleft] >>"
        ]
        try withPDF(contents: ["BT /F1 10 Tf 40 610 Td (X) Tj ET"], fonts: fonts) { input, _ in
            let document = try XCTUnwrap(CGPDFDocument(input as CFURL))
            let page = try XCTUnwrap(document.page(at: 1))
            let names = FormulaOCRRequest.mathGlyphNames(page)
            XCTAssertEqual(names["CMEX10"]?[2], "summationdisplay")
            XCTAssertEqual(names["CMEX10"]?[7], "")
            XCTAssertEqual(names["CMSY10"]?[2], "element")
            XCTAssertEqual(names["CMSY10"]?[14], "prime")
            XCTAssertNil(names["Helvetica"])
        }
    }

    func testCaptionBelowPseudocodeProtectsAssignmentsFromDisplayDetection() throws {
        let source = """
        BT /F1 10 Tf 100 682 Td (Input: an initial vector and iteration count) Tj ET
        BT /F1 10 Tf 100 670 Td (for i = 1 to n do) Tj ET
        BT /F1 10 Tf 114 658 Td (y := x + 1) Tj ET
        BT /F1 10 Tf 114 646 Td (x := y + 2) Tj ET
        BT /F1 10 Tf 100 634 Td (output: x) Tj ET
        BT /F1 10 Tf 125 620 Td (Algorithm 3: Update the vector.) Tj ET
        BT /F1 10 Tf 100 595 Td (The remaining explanation belongs to the main text.) Tj ET
        """
        try withPDF(contents: [source]) { input, _ in
            let page = try PaperDocument(url: input).parsePage(at: 0)
            let code = try XCTUnwrap(page.blocks.first { $0.kind == .algorithm })
            XCTAssertEqual(code.text, "Algorithm 3: Update the vector.")
            XCTAssertEqual(code.algorithmLines?.count, 5)
            XCTAssertTrue(page.blocks.contains { $0.kind == .paragraph && $0.text?.contains("remaining") == true })
            XCTAssertFalse(page.blocks.contains { $0.kind == .equation })
        }
    }

    func testRuledAlgorithmSeparatesItsWrappedCaptionFromInstructions() throws {
        let source = """
        0 G 1 w 100 718 m 486 718 l S 100 686 m 486 686 l S 100 626 m 486 626 l S
        BT /F1 10 Tf 100 706 Td (Algorithm 1: This procedure summarizes an iterative optimization method.) Tj ET
        BT /F1 10 Tf 100 695 Td (The second sentence explains how the stopping criterion is computed.) Tj ET
        BT /F1 10 Tf 100 676 Td (Require: an initial estimate) Tj ET
        BT /F1 10 Tf 108 664 Td (while the estimate changes) Tj ET
        BT /F1 10 Tf 116 652 Td (update the estimate) Tj ET
        BT /F1 10 Tf 108 640 Td (return the estimate) Tj ET
        BT /F1 10 Tf 100 603 Td (The following explanation belongs to the main text of the paper.) Tj ET
        """
        try withPDF(contents: [source]) { input, _ in
            let page = try PaperDocument(url: input).parsePage(at: 0)
            let block = try XCTUnwrap(page.blocks.first { $0.kind == .algorithm })
            XCTAssertTrue(block.text?.contains("the stopping criterion is computed.") == true)
            XCTAssertFalse(block.text?.contains("Require") == true)
            XCTAssertEqual(block.algorithmLines?.map(\.text), ["Require: an initial estimate", "while the estimate changes",
                                                               "update the estimate", "return the estimate"])
            XCTAssertTrue(page.blocks.contains { $0.kind == .paragraph && $0.text?.contains("main text") == true })
        }
    }

    func testArticleStructureRetainsSourcesAndRelations() throws {
        let first = """
        BT /F1 18 Tf 175 724 Td (A Study of Reading Order) Tj ET
        BT /F1 18 Tf 178 703 Td (for Scholarly Articles) Tj ET
        BT /F1 8 Tf 233 687 Td (DOI: 10.1234/sample.article) Tj ET
        BT /F1 11 Tf 192 663 Td (Ada Smith 1 * Ben Jones 2) Tj ET
        BT /F1 12 Tf 272 624 Td (Abstract) Tj ET
        BT /F1 10 Tf 103 600 Td (This abstract describes the paper and its reading order.) Tj ET
        BT /F1 10 Tf 103 589 Td (It also explains the primary objective of the experiment.) Tj ET
        BT /F1 12 Tf 103 557 Td (1. Introduction) Tj ET
        BT /F1 10 Tf 103 539 Td (The introduction discusses the diagram in Figure 1.) Tj ET
        BT /F1 10 Tf 103 528 Td (The discussion belongs in the main reading sequence.) Tj ET
        BT /F1 8 Tf 104 155 Td (*This work was done during an internship.) Tj ET
        BT /F1 8 Tf 104 145 Td (1Alpha University, City A 2Beta Institute, City B.) Tj ET
        BT /F1 8 Tf 104 135 Td (Correspondence to: Ben Jones <ben@example.org>.) Tj ET
        BT /F1 8 Tf 104 115 Td (Proceedings of the Example Conference, 2024.) Tj ET
        """
        let running = """
        BT /F1 9 Tf 200 746 Td (A Study of Reading Order for Scholarly Articles) Tj ET
        0 G 1 w 94 741 m 506 741 l S
        """
        let second = running + "\n" + """
        0.3 0.4 0.7 rg 165 633 260 96 re f
        0 g BT /F1 10 Tf 150 616 Td (Figure 1: A schematic of the method.) Tj ET
        BT /F1 12 Tf 103 570 Td (Acknowledgements) Tj ET
        BT /F1 10 Tf 103 553 Td (This work was supported by Alpha Foundation under grants 12345, 67890,) Tj ET
        BT /F1 10 Tf 103 542 Td (Beta Research Council under grant AB2024, and Gamma through Delta Fund.) Tj ET
        BT /F1 12 Tf 103 510 Td (Impact Statement) Tj ET
        BT /F1 10 Tf 103 493 Td (The authors disclose the impact of the method.) Tj ET
        """
        let third = running + "\n" + """
        BT /F1 12 Tf 106 700 Td (References) Tj ET
        BT /F1 10 Tf 106 682 Td (Smith, A. A reference with a title. Conference, 2020.) Tj ET
        BT /F1 12 Tf 106 640 Td (A. Additional Experiments) Tj ET
        BT /F1 10 Tf 106 619 Td (This appendix provides the extended experiments.) Tj ET
        """
        let info = """
        << /Title (Stored archive title) /Author (Archive publisher) /Creator (Fixture builder)
        /Keywords (one, two) /CreationDate (D:20240203040506+08'00') /Trapped /False
        /CustomLabel (Stored value) /Edition 4 /Reviewed true >>
        """
        let xmp = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <rdf:Description dc:identifier="doi:10.1234/stored.archive"/>
        </rdf:RDF>
        """
        try withPDF(contents: [first, second, third], information: info, xmp: xmp) { input, directory in
            let paper = try PaperDocument(url: input)
            let article = try paper.parseArticle()
            let front = try XCTUnwrap(article.frontMatter)
            XCTAssertEqual(front.title?.text, "A Study of Reading Order for Scholarly Articles")
            XCTAssertEqual(front.title?.regions.count, 2)
            XCTAssertEqual(front.doi?.text, "10.1234/sample.article")
            XCTAssertEqual(front.authors?.map(\.name), ["Ada Smith", "Ben Jones"])
            XCTAssertEqual(front.authors?.first?.affiliationMarkers, ["1"])
            XCTAssertEqual(front.authors?.last?.email, "ben@example.org")
            XCTAssertEqual(front.authors?.last?.isCorresponding, true)
            XCTAssertEqual(front.affiliations?.map(\.marker), ["1", "2"])
            XCTAssertEqual(front.affiliations?.last?.name.text, "Beta Institute, City B")
            XCTAssertTrue(front.abstract?.text.hasSuffix("of the experiment.") == true)
            XCTAssertNil(front.keywords)
            let awards = try XCTUnwrap(article.funding?.first?.awards)
            XCTAssertEqual(awards.map(\.source), ["Alpha Foundation", "Beta Research Council", "Gamma"])
            XCTAssertEqual(awards.first?.identifiers, ["12345", "67890"])
            XCTAssertEqual(awards.last?.program, "Delta Fund")
            XCTAssertEqual(article.funding?.first?.statement.regions.first?.pageIndex, 1)
            let sections = try XCTUnwrap(article.sections)
            XCTAssertEqual(sections.compactMap(\.kind), [.introduction, .acknowledgements, .impactStatement, .references, .appendix])
            let body = sections.flatMap { $0.blocks ?? [] }
            XCTAssertFalse(body.contains { $0.block.text?.contains("internship") == true })
            XCTAssertFalse(body.contains { $0.block.text == front.title?.text })
            let figure = try XCTUnwrap(body.first { $0.identifier == "figure-1" })
            XCTAssertGreaterThan(figure.block.bounds.minY, 62)
            XCTAssertEqual(figure.block.text, "Figure 1: A schematic of the method.")
            XCTAssertTrue(body.contains { $0.references?.first?.target == "figure-1" })

            let encoded = try JSONEncoder().encode(article)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let jsonFront = try XCTUnwrap(json["frontMatter"] as? [String: Any])
            XCTAssertNil(jsonFront["keywords"])
            XCTAssertEqual(jsonFront["abstractHeading"] as? String, "Abstract")
            XCTAssertEqual(json["schemaVersion"] as? Int, 1)
            XCTAssertEqual(json["sourceFileName"] as? String, input.lastPathComponent)
            let metadata = try XCTUnwrap(json["pdfMetadata"] as? [String: Any])
            XCTAssertEqual(metadata["version"] as? String, "1.4")
            XCTAssertEqual(metadata["title"] as? String, "Stored archive title")
            XCTAssertEqual(metadata["author"] as? String, "Archive publisher")
            XCTAssertEqual(metadata["keywords"] as? String, "one, two")
            XCTAssertEqual(metadata["creator"] as? String, "Fixture builder")
            XCTAssertEqual(metadata["doi"] as? String, "10.1234/stored.archive")
            XCTAssertEqual(metadata["creationDate"] as? String, "2024-02-02T20:05:06Z")
            XCTAssertNil(metadata["modificationDate"])
            XCTAssertEqual(metadata["trapped"] as? String, "False")
            XCTAssertEqual((metadata["xmp"] as? String)?.trimmingCharacters(in: .newlines), xmp)
            let attributes = try XCTUnwrap(metadata["additionalAttributes"] as? [String: Any])
            XCTAssertEqual(attributes["CustomLabel"] as? String, "Stored value")
            XCTAssertEqual(attributes["Edition"] as? Int, 4)
            XCTAssertEqual(attributes["Reviewed"] as? Bool, true)
            XCTAssertNil(json["readingBands"])
            XCTAssertNil(json["formulas"])
            let jsonPages = try XCTUnwrap(json["pages"] as? [[String: Any]])
            XCTAssertEqual(jsonPages.compactMap { $0["index"] as? Int }, [0, 1, 2])
            XCTAssertEqual(jsonPages.first?["size"] as? [Double], [600, 800])
            XCTAssertEqual(jsonPages.first?["usedOCR"] as? Bool, false)
            XCTAssertFalse((jsonPages.first?["readingBands"] as? [[String: Any]] ?? []).isEmpty)
            let jsonSections = try XCTUnwrap(json["sections"] as? [[String: Any]])
            XCTAssertEqual(jsonSections.compactMap { $0["kind"] as? String }, sections.compactMap { $0.kind?.rawValue })
            let jsonBlocks = jsonSections.flatMap { $0["blocks"] as? [[String: Any]] ?? [] }
            let jsonFigure = try XCTUnwrap(jsonBlocks.first { $0["identifier"] as? String == "figure-1" })
            let region = try XCTUnwrap(jsonFigure["region"] as? [String: Any])
            XCTAssertEqual(region["pageIndex"] as? Int, 1)
            let bounds = figure.region.bounds
            XCTAssertEqual(region["bounds"] as? [[Double]], [[bounds.origin.x, bounds.origin.y].map(Double.init),
                                                             [bounds.width, bounds.height].map(Double.init)])

            let output = directory.appendingPathComponent("article.md")
            try paper.exportMarkdown(to: output)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains("### Funding"))
            XCTAssertTrue(markdown.contains("[Figure 1](#figure-1)"))
            XCTAssertTrue(markdown.contains("<a id=\"figure-1\"></a>"))
        }
    }

    func testOptionalArticleFieldsStayAbsentWhenNoEvidenceIsAvailable() throws {
        let body = "BT /F1 10 Tf 101 465 Td (This page contains a single paragraph of ordinary text.) Tj ET"
        try withPDF(contents: [body]) { input, _ in
            let paper = try PaperDocument(url: input)
            let article = try paper.parseArticle(options: .init(useOCR: false, detectVisuals: false))
            XCTAssertNil(article.frontMatter)
            XCTAssertNil(article.footnotes)
            XCTAssertNil(article.funding)
            XCTAssertNil(article.sections?.first?.kind)
            XCTAssertNil(article.sections?.first?.heading)
            XCTAssertEqual(article.sections?.first?.blocks?.first?.block.text,
                           "This page contains a single paragraph of ordinary text.")
        }
    }

    func testDisplayEquationsIncludeDetachedRowsAndPreserveShortProse() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 9) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let lines = try [
            line("Here is a full width paragraph that introduces the first mathematical expression.", 50, 106, 450),
            line("formulated as", 50, 119, 61),
            line("N", 201, 136, 8, 10),
            line("f(x) = a + b", 120, 146, 89),
            line("(1)", 487, 153, 13),
            line("k=1", 200, 164, 18, 6),
            line("= c + d", 120, 175, 70),
            line("where the inline equation x = 2 is part of the following sentence.", 50, 195, 450),
            line("The optimization objective is then given by the following expression.", 50, 208, 450),
            line("min", 149, 225, 18),
            line("f(w)", 175, 226, 23),
            line("(2)", 487, 229, 13),
            line("The final line has ordinary text and belongs to the next paragraph.", 50, 252, 450)
        ]
        let page = PageLayout(lines: lines, size: CGSize(width: 600, height: 800))
        let equations = page.equations(outside: [])
        XCTAssertEqual(equations.count, 2)
        XCTAssertEqual(equations.flatMap { $0.equationNumbers?.map(\.value) ?? [] }, ["1", "2"])
        let first = try XCTUnwrap(equations.first)
        XCTAssertLessThanOrEqual(first.bounds.minY, 136)
        XCTAssertGreaterThanOrEqual(first.bounds.maxY, 184)
        XCTAssertLessThan(first.bounds.maxY, 195)
        XCTAssertGreaterThan(first.bounds.minY, 128)
        let text = page.blocks(visuals: equations, firstPage: false).compactMap(\.text).joined(separator: "\n")
        XCTAssertTrue(text.contains("formulated as"))
        XCTAssertTrue(text.contains("inline equation x = 2"))
        XCTAssertTrue(text.contains("The final line has ordinary text"))
        XCTAssertFalse(text.contains("k=1"))
        XCTAssertFalse(text.contains("= c + d"))
    }

    func testHeadingsUseFontAndSpacingAndRetainAppendixDepth() throws {
        let contents = """
        BT /F1 10 Tf 72 699 Td (This paragraph discusses our baseline and explains the collection methods used in the study.) Tj ET
        BT /F1 10 Tf 72 686 Td (The body text keeps its regular font and remains in a paragraph.) Tj ET
        BT /F2 10 Tf 72 659 Td (Evaluation protocol) Tj ET
        BT /F1 10 Tf 72 640 Td (We repeat the evaluation for each of the several independent sample collections.) Tj ET
        BT /F1 10 Tf 72 627 Td (The evaluation continues under the previously recognized section.) Tj ET
        BT /F2 10 Tf 72 600 Td (B.3 Additional checks for the experimental) Tj ET
        BT /F2 10 Tf 72 588 Td (measurements) Tj ET
        BT /F1 10 Tf 72 565 Td (These measurements agree with the other experiments under the same conditions.) Tj ET
        BT /F1 10 Tf 72 552 Td (2. Repeat the measurement for the next sample and record the resulting value.) Tj ET
        BT /F1 10 Tf 72 539 Td (3. Review the reported measurements for each of the different samples.) Tj ET
        """
        try withPDF(contents: [contents], fonts: ["Helvetica", "Helvetica-Bold"]) { input, directory in
            let paper = try PaperDocument(url: input)
            let article = try paper.parseArticle(options: .init(useOCR: false))
            let sections = (article.sections ?? []).filter { $0.heading != nil }
            XCTAssertEqual(sections.compactMap { $0.heading?.text },
                           ["Evaluation protocol", "B.3 Additional checks for the experimental measurements"])
            XCTAssertEqual(sections.compactMap(\.level), [2, 3])
            XCTAssertGreaterThan(try XCTUnwrap(sections.last?.heading?.regions.first?.bounds.height), 20)
            let output = directory.appendingPathComponent("headings.md")
            try paper.exportMarkdown(to: output)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains("### B.3 Additional checks for the experimental measurements"))
            XCTAssertFalse(markdown.contains("## 2. Repeat the measurement"))
        }
    }

    func testHeadingRecognitionLeavesUnseparatedAuthorsBeforeTheAbstract() throws {
        let contents = """
        BT /F2 18 Tf 192 714 Td (Robust Evaluation Protocols) Tj ET
        BT /F1 12 Tf 138 673 Td (Ada Wells Luca Rios Mei Zhang Alex Jones) Tj ET
        BT /F1 12 Tf 207 650 Td (Research Group for Vision) Tj ET
        BT /F2 10 Tf 277 608 Td (Abstract) Tj ET
        BT /F1 10 Tf 72 584 Td (We repeat the evaluation for each of the several independent sample collections.) Tj ET
        BT /F1 10 Tf 72 571 Td (The following protocol specifies how every measurement is computed.) Tj ET
        BT /F2 10 Tf 72 539 Td (1. Introduction) Tj ET
        BT /F1 10 Tf 72 519 Td (These measurements agree with the other experiments under the same conditions.) Tj ET
        """
        try withPDF(contents: [contents], fonts: ["Helvetica", "Helvetica-Bold"]) { input, _ in
            let article = try PaperDocument(url: input).parseArticle(options: .init(useOCR: false))
            XCTAssertEqual(article.frontMatter?.title?.text, "Robust Evaluation Protocols")
            XCTAssertEqual(article.sections?.compactMap { $0.heading?.text }, ["1. Introduction"])
        }
    }

    func testHeadingDetectionKeepsBulletsAndTableIntroductionsInProse() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 10) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let lines = try [
            line("The introduction to our example is ordinary prose.", 80, 65, 430),
            line("Research questions:", 80, 95, 135, 12),
            line("⮚ The first question is answered by considering", 100, 125, 395, 15),
            line("the results across the whole sample.", 118, 142, 330),
            line("A second paragraph discusses how to interpret the example.", 80, 165, 430),
            line("The table below gives the four main categories:", 80, 190, 345),
            line("This publication is supported by a research grant.", 80, 735, 420, 8)
        ]
        let layout = PageLayout(lines: lines, size: CGSize(width: 600, height: 800))
        XCTAssertNil(layout.recognizeFrontMatter()?.front.title)
        let blocks = layout.compose(visuals: [], firstPage: true, headingFont: { row in
            HeadingFont(name: "Regular", size: row.startsBullet ? 10 : row.bounds.height, bold: false)
        }).blocks
        XCTAssertEqual(blocks.filter { $0.kind == .heading }.compactMap(\.text), ["Research questions:"])
        let body = blocks.filter { $0.kind == .paragraph }.compactMap(\.text)
        XCTAssertTrue(body.contains("⮚ The first question is answered by considering the results across the whole sample."))
        XCTAssertTrue(body.contains("The table below gives the four main categories:"))
    }

    func testAlignedCellsDoNotConsumeTheMainHeadingOrCreateSections() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 8) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let rows = try [
            line("A short introductory label", 30, 24, 210, 14),
            line("The Main Heading", 30, 44, 230, 23),
            line("Phase", 35, 90, 45, 11), line("Explanation", 275, 90, 70, 11), line("Outputs", 480, 90, 50, 11),
            line("1. First stage", 35, 112, 75, 10), line("This is the first row of the example.", 275, 113, 160),
            line("Results", 480, 113, 45),
            line("Evaluation", 35, 126, 62),
            line("2. Analysis", 35, 145, 70, 10), line("This is the last row of the example.", 275, 145, 165),
            line("Methods", 480, 142, 50),
            line("B.3 Analysis details", 35, 180, 135, 11),
            line("Here is some ordinary text under the real subsection.", 35, 203, 400)
        ]
        let layout = PageLayout(lines: rows, size: CGSize(width: 720, height: 420))
        XCTAssertNil(layout.recognizeFrontMatter()?.front.title)
        let blocks = layout.blocks(visuals: [], firstPage: true)
        let headings = blocks.filter { $0.kind == .heading }
        XCTAssertEqual(headings.compactMap(\.text), ["The Main Heading", "B.3 Analysis details"])
        XCTAssertEqual(headings.compactMap(\.headingLevel), [1, 3])
        let body = blocks.filter { $0.kind == .paragraph }.compactMap(\.text).joined(separator: " ")
        for row in rows[2...11] { XCTAssertTrue(body.contains(row.text), row.text) }
    }

    func testOversizedDropCapDoesNotDisplaceStackedTitle() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let rows = try [
            line("II.", 65, 74, 40, 38),
            line("Reporting", 65, 111, 150, 35),
            line("standards", 65, 146, 140, 35),
            line("This very large initial starts the body", 270, 70, 260, 85),
            line("in a column beside the chapter title.", 300, 118, 230, 12),
            line("It must not be treated as a heading.", 300, 132, 230, 12),
            line("This text continues the first paragraph.", 270, 146, 260, 12)
        ]
        let layout = PageLayout(lines: rows, size: CGSize(width: 600, height: 800))
        let title = try XCTUnwrap(layout.recognizeFrontMatter()?.front.title)
        XCTAssertEqual(title.text, "II. Reporting standards")
        XCTAssertEqual(title.regions.count, 3)
        let body = PageLayout(lines: Array(rows.dropFirst(3)), size: layout.size)
        XCTAssertFalse(body.blocks(visuals: [], firstPage: true).contains { $0.kind == .heading })
    }

    func testSharedDisplayNumberSurvivesFirstPageTitleDetection() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 10) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let rows = try [
            line("lim ABC", 155, 52, 54, 16),
            line("and lim XYZ + ABC", 245, 52, 92, 16),
            line("(12)", 475, 58, 25),
            line("DEF + GHI", 168, 65, 45, 16),
            line("JKL + MNO", 288, 65, 49, 16),
            line("Here we discuss the implications of these two limits.", 50, 85, 450),
            line("The argument continues with an ordinary sentence.", 50, 97, 450)
        ]
        let layout = PageLayout(lines: rows, size: CGSize(width: 560, height: 750))
        XCTAssertNil(layout.recognizeFrontMatter()?.front.title)
        let equations = layout.equations(outside: [])
        XCTAssertEqual(equations.count, 1)
        let equation = try XCTUnwrap(equations.first)
        XCTAssertEqual(equation.equationNumbers?.map(\.value), ["12"])
        for row in rows.prefix(5) { XCTAssertTrue(equation.bounds.contains(row.bounds)) }
        XCTAssertFalse(equation.bounds.intersects(rows[5].bounds))
    }

    func testScannedHeadingJoinsOnlyIsolatedDisplayLines() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let rows = try [
            line("UNDERSTANDING", 180, 150, 240, 15),
            line("THE RESULTS", 206, 169, 190, 16),
            line("Here is the first sentence. Its purpose is", 70, 230, 460, 13),
            line("to clarify the conclusions of the experiment.", 70, 244, 460, 10),
            line("The next sentence contains ordinary body text.", 70, 257, 460, 10),
            line("The paragraph continues and ends on this line.", 70, 270, 460, 10),
            line("METHODS", 230, 300, 140, 15),
            line("RESULTS", 230, 320, 140, 15)
        ]
        let layout = PageLayout(lines: rows, size: CGSize(width: 600, height: 800))
        let blocks = layout.compose(visuals: [], firstPage: false, classifyLocalTitles: true).blocks
        XCTAssertEqual(blocks.filter { $0.kind == .heading }.compactMap(\.text),
                       ["UNDERSTANDING THE RESULTS", "METHODS", "RESULTS"])
        XCTAssertTrue(blocks.contains { $0.kind == .paragraph && $0.text?.contains("Its purpose is to clarify") == true })
    }

    func testChineseMetadataCaptionsAndEquationBoundaries() throws {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 9) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let frontLines = try [
            line("中文科学论文的版面分析方法", 50, 75, 210, 18),
            line("张 三1，李明1,2", 50, 105, 120, 12),
            line("1(计算机大学信息学院)", 50, 128, 135),
            line("2(自然科学研究院)", 50, 141, 130),
            line("通信作者：李明", 50, 155, 115),
            line("摘 要：本文介绍一种科学论文版面分析方", 50, 178, 437),
            line("法，并验证算法有效性。", 50, 191, 115),
            line("关键词：论文；版面", 50, 204, 115)
        ]
        let size = CGSize(width: 600, height: 800)
        let front = try XCTUnwrap(PageLayout(lines: frontLines, size: size).recognizeFrontMatter()?.front)
        XCTAssertEqual(front.title?.text, "中文科学论文的版面分析方法")
        XCTAssertEqual(front.authors?.map(\.name), ["张三", "李明"])
        XCTAssertEqual(front.affiliations?.compactMap(\.marker), ["1", "2"])
        XCTAssertEqual(front.correspondence?.text, "李明")
        XCTAssertEqual(front.abstract?.text, "本文介绍一种科学论文版面分析方法，并验证算法有效性。")
        XCTAssertEqual(front.keywords?.text, "关键词：论文；版面")
        XCTAssertEqual(PageLayout.captionKind("图 1 模型架构"), .figure)
        XCTAssertEqual(PageLayout.captionKind("表2：实验数据"), .table)
        XCTAssertNil(PageLayout.captionKind("表2显示了不同方法的误差"))
        XCTAssertNil(TextLine(text: "\u{FFFC}", bounds: CGRect(x: 40, y: 40, width: 500, height: 200)))

        let equationLines = try [
            line("在此给出用于说明算法的数学模型，定义如下。", 50, 120, 450),
            line("f(x) = x + 1", 230, 146, 95, 43),
            line("(5)", 485, 161, 15),
            line("下一段解释公式的参数和计算结果及相应的范围。", 50, 179, 450)
        ]
        let layout = PageLayout(lines: equationLines, size: size)
        let equation = try XCTUnwrap(layout.equations(outside: []).first)
        XCTAssertEqual(equation.equationNumbers?.map(\.value), ["5"])
        XCTAssertLessThanOrEqual(equation.bounds.maxY, 179)
        XCTAssertTrue(layout.blocks(visuals: [equation], firstPage: false).contains { $0.text?.hasPrefix("下一段") == true })
    }

    func testFormulaMarkdownPreservesOriginalTagsAndInlinePositions() {
        let expected = [PaperEquationNumber(value: "3.2a", bounds: .zero)]
        let equation = FormulaOCRResult.Display(latex: #"f(x)=\frac{1}{x}"#, number: "3.2a")
        XCTAssertEqual(PaperDocument.displayMath([equation], expected: expected),
                       "$$\nf(x)=\\frac{1}{x}\n\\tag{3.2a}\n$$")
        XCTAssertNil(PaperDocument.displayMath([equation], expected: []))
        let unnumbered = FormulaOCRResult.Display(latex: "x=1", number: nil)
        XCTAssertEqual(PaperDocument.displayMath([unnumbered], expected: []), "$$\nx=1\n$$")

        let prose = "k 🙂 For x²see Figure 2."
        let range = (prose as NSString).range(of: "x²")
        let reference = PaperReference(target: "figure-2", range: (prose as NSString).range(of: "Figure 2"))
        let inline = FormulaOCRResult.Inline(start: range.location, length: range.length,
                                             latex: "x^{2}", prefixSpace: false, suffixSpace: true,
                                             detached: [.init(start: 0, length: 2)])
        XCTAssertEqual(PaperDocument.paragraph(prose, references: [reference], formulas: [inline]),
                       "🙂 For $x^{2}$ see [Figure 2](#figure-2).")
    }

    func testEnglishReflowDistinguishesDiscretionaryHyphensFromCompounds() throws {
        let rows = [
            "We are shar-", "ing large-scale datasets through state-of-the-",
            "art tooling. Plain docu\u{00AD}", "ments on non-", "convex methods stay readable."
        ]
        let lines = try rows.enumerated().map { index, row in
            try XCTUnwrap(TextLine(text: row, bounds: CGRect(x: 15, y: 15 + index * 12, width: 500, height: 9)))
        }
        let page = PageLayout(lines: lines, size: CGSize(width: 600, height: 800))
        XCTAssertEqual(page.joinProse(lines),
                       "We are sharing large-scale datasets through state-of-the-art tooling. Plain documents on non-convex methods stay readable.")
    }

    func testReflowAcrossPagesRetainsBothRegions() throws {
        let first = "BT /F1 10 Tf 80 180 Td (The proposed method uses binariza-) Tj ET"
        let second = """
        BT /F1 10 Tf 81 720 Td (tion in the training step.) Tj ET
        BT /F1 10 Tf 81 680 Td (This paragraph discusses binarization as a general process.) Tj ET
        """
        try withPDF(contents: [first, second]) { input, _ in
            let paper = try PaperDocument(url: input)
            for workers in [1, 2] {
                let article = try paper.parseArticle(options: .init(detectVisuals: false, maxConcurrentPages: workers))
                let paragraphs = (article.sections ?? []).flatMap { $0.blocks ?? [] }
                XCTAssertEqual(paragraphs.map(\.block.text), [
                    "The proposed method uses binarization",
                    "in the training step.",
                    "This paragraph discusses binarization as a general process."
                ])
                XCTAssertEqual(paragraphs.first?.regions.map(\.pageIndex), [0, 1])
            }
        }
    }

    func testMarginsAndFootnotesLeaveAContinuousCrossPageParagraph() throws {
        let first = """
        BT /F1 10 Tf 80 211 Td (This paragraph has already introduced several examples that can be) Tj ET
        BT /F1 8 Tf 298 29 Td (48) Tj ET
        """
        let second = """
        BT /F1 10 Tf 77 706 Td (read independently in the source material.* A new sentence follows.) Tj ET
        BT /F1 10 Tf 77 642 Td (We describe an additional case that helps verify the reading order.) Tj ET
        BT /F1 7 Tf 87 124 Td (* The note belongs to the first paragraph.) Tj ET
        BT /F1 7 Tf 87 108 Td (2 Another printed note has no reference on these pages.) Tj ET
        BT /F1 8 Tf 298 29 Td (49) Tj ET
        """
        try withPDF(contents: [first, second]) { input, directory in
            let paper = try PaperDocument(url: input)
            let article = try paper.parseArticle(options: .init(detectVisuals: false))
            let body = try XCTUnwrap(article.sections?.first?.blocks?.first)
            XCTAssertEqual(body.regions.map(\.pageIndex), [0, 1])
            XCTAssertEqual(body.block.text,
                           "This paragraph has already introduced several examples that can be read independently in the source material.* A new sentence follows.")
            XCTAssertEqual(article.margins?.map(\.text), ["48", "49"])
            XCTAssertEqual(article.footnoteLinks?.map(\.marker), ["*", "2"])
            XCTAssertEqual(article.footnoteLinks?.map { $0.backlinks.count }, [1, 0])
            let markdownURL = directory.appendingPathComponent("article.md")
            let layoutURL = directory.appendingPathComponent("layout.pdf")
            try paper.exportMarkdown(to: markdownURL, options: .init(layoutPDF: layoutURL))
            let markdown = try String(contentsOf: markdownURL, encoding: .utf8)
            XCTAssertTrue(markdown.contains("<sup><a id=\"fnref-1-1\" href=\"#fn-1\">*</a></sup>"))
            XCTAssertTrue(markdown.contains("[↩](#fnref-1-1)"))
            let overlay = try XCTUnwrap(PDFDocument(url: layoutURL)?.page(at: 1)?.string)
            XCTAssertTrue(overlay.contains("PAGE NUMBER"))
            XCTAssertTrue(overlay.contains("CONTINUED"))
            XCTAssertTrue(overlay.contains("FOOTNOTE *"))
        }
    }

    func testSampledMarginsPreserveCrossPageTextAndFootnoteLinks() throws {
        let first = """
        BT /F1 10 Tf 80 211 Td (This paragraph has already introduced several examples that can be) Tj ET
        """
        let continuation = """
        BT /F1 10 Tf 77 706 Td (read independently in the source material.* A new sentence follows.) Tj ET
        BT /F1 10 Tf 77 642 Td (We describe an additional case that helps verify the reading order.) Tj ET
        BT /F1 7 Tf 87 124 Td (* The note belongs to the first paragraph.) Tj ET
        """
        let contents = [first] + (1..<10).map { index in
            let body = index == 1 ? continuation
                : "BT /F1 10 Tf 80 605 Td (This paragraph identifies source page \(index + 1).) Tj ET"
            return """
            BT /F1 8 Tf 80 758 Td (Repeated publication title) Tj ET
            \(body)
            BT /F1 8 Tf 80 34 Td (Collected notes \(48 + index)) Tj ET
            """
        }
        try withPDF(contents: contents) { input, _ in
            let paper = try PaperDocument(url: input)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let serial = try paper.parseArticle(options: .init(detectVisuals: false, maxConcurrentPages: 1))
            for workers in [2, 4] {
                let article = try paper.parseArticle(options: .init(detectVisuals: false, maxConcurrentPages: workers))
                XCTAssertEqual(try encoder.encode(article), try encoder.encode(serial))
            }

            let margins = try XCTUnwrap(serial.margins)
            XCTAssertEqual(margins.filter { $0.kind == .header }.map(\.region.pageIndex), Array(1..<10))
            XCTAssertEqual(margins.filter { $0.kind == .footer }.map(\.text), (49...57).map { "Collected notes \($0)" })
            let firstBlock = try XCTUnwrap(serial.sections?.first?.blocks?.first)
            XCTAssertEqual(firstBlock.regions.map(\.pageIndex), [0, 1])
            XCTAssertEqual(serial.footnoteLinks?.map(\.marker), ["*"])
            XCTAssertEqual(serial.footnoteLinks?.map { $0.backlinks.count }, [1])
        }
    }

    func testFootnoteMarkersStayWithinThePrintedArticle() throws {
        func block(_ kind: PaperBlock.Kind, _ y: CGFloat, _ value: String,
                   marker: String? = nil, startsArticle: Bool = false) -> PaperBlock {
            PaperBlock(kind, bounds: CGRect(x: 50, y: y, width: 350, height: 12), text: value,
                       footnoteMarker: marker, startsArticle: startsArticle)
        }
        func page(_ index: Int, _ blocks: [PaperBlock]) -> PaperPage {
            PaperPage(index: index, size: CGSize(width: 600, height: 800), blocks: blocks,
                      usedOCR: true, ocrError: nil, margins: nil, readingBands: [])
        }
        let byline = block(.byline, 510, "By An Author*")
        var notes = ArticleFootnotes(pages: [
            page(0, [block(.heading, 490, "FIRST TITLE", startsArticle: true), byline,
                     block(.footnote, 350, "* A different author.", marker: "*")]),
            page(1, [block(.heading, 492, "NEXT TITLE", startsArticle: true), byline,
                     block(.footnote, 400, "* The correct author.", marker: "*")])
        ])
        for index in 0...1 {
            let text = PaperText(text: try XCTUnwrap(byline.text),
                                 regions: [PaperRegion(pageIndex: index, bounds: byline.bounds)])
            XCTAssertEqual(notes.references(in: text, byline: true).map(\.target), index == 0 ? ["fn-2"] : [])
        }
        XCTAssertEqual(notes.links.map { $0.backlinks.count }, [0, 1])
    }

    func testArticleJSONIncludesFormulaSourceAndTextRangeWhenRequested() throws {
        let source = "BT /F1 10 Tf 100 465 Td (The article uses x and retains the original text.) Tj ET"
        try withPDF(contents: [source]) { input, directory in
            let document = try PaperDocument(url: input)
            let plain = try document.parseArticle()
            XCTAssertNil(plain.formulas)
            let request = FormulaOCRRequest(document: input, article: plain)
            let paragraph = try XCTUnwrap(request.inline.first)
            let location = (paragraph.text as NSString).range(of: "x").location
            let workerResult: [String: Any] = [
                "display": [:],
                "inline": [paragraph.id: [["start": location, "length": 1, "latex": "x_{1}", "prefixSpace": false]]]
            ]
            let localResult = directory.appendingPathComponent("mock-formulas.json")
            try JSONSerialization.data(withJSONObject: workerResult).write(to: localResult)
            let worker = FormulaOCR(executable: URL(fileURLWithPath: "/bin/sh"),
                                    arguments: ["-c", "exec /bin/cp \"$1\" \"$3\"", "ioom-formula-test", localResult.path])
            let article = try document.parseArticle(formulaOCR: worker)
            let originalBlock = try XCTUnwrap(plain.sections?.first?.blocks?.first)
            let group = try XCTUnwrap(article.formulas?.inline.first)
            XCTAssertEqual(group.regions, originalBlock.regions)
            XCTAssertEqual(group.source.kind, .paragraph)
            XCTAssertEqual(group.source.sectionIndex, 0)
            XCTAssertEqual(group.source.blockIndex, 0)
            XCTAssertEqual(group.formulas.first?.start, location)
            XCTAssertEqual(group.formulas.first?.latex, "x_{1}")
            XCTAssertEqual(article.sections?.first?.blocks?.first?.block.text, originalBlock.block.text)
            let data = try JSONEncoder().encode(article)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let formulas = try XCTUnwrap(json["formulas"] as? [String: Any])
            let inline = try XCTUnwrap((formulas["inline"] as? [[String: Any]])?.first)
            let owner = try XCTUnwrap(inline["source"] as? [String: Any])
            XCTAssertEqual(owner["kind"] as? String, "paragraph")
            XCTAssertEqual(owner["blockIndex"] as? Int, 0)
        }
    }

    func testResearchInformationRetainsDuplicateOccurrencesAndLinksCitations() throws {
        let first = #"""
        BT /F1 21 Tf 104 736 Td (Document Information for Research Articles) Tj ET
        BT /F1 10 Tf 100 699 Td (DOI: 10.1234/paper.1) Tj ET
        BT /F1 15 Tf 72 644 Td (Introduction) Tj ET
        BT /F1 11 Tf 72 620 Td (An earlier study [5] and its repeated citation [17] used the same dataset.) Tj ET
        BT /F1 15 Tf 72 570 Td (Acknowledgements) Tj ET
        BT /F1 11 Tf 72 547 Td (We thank the reviewers. This work was supported by Alpha Foundation under grant 12345.) Tj ET
        BT /F1 15 Tf 72 498 Td (Data Availability) Tj ET
        BT /F1 11 Tf 72 472 Td (Dataset: https://doi.org/10.1234/data.1.) Tj ET
        BT /F1 11 Tf 72 22 Td (Downloaded from https://example.org on 12 Dec 2026.) Tj ET
        """#
        let next = #"""
        BT /F1 15 Tf 72 710 Td (Funding) Tj ET
        BT /F1 11 Tf 72 680 Td (This work was supported by Alpha Foundation under grant 12345.) Tj ET
        BT /F1 11 Tf 72 650 Td (This research received no external funding from Beta Foundation.) Tj ET
        BT /F1 15 Tf 72 590 Td (Data Availability) Tj ET
        BT /F1 11 Tf 72 566 Td (Dataset: 10.1234/data.1.) Tj ET
        BT /F1 15 Tf 72 520 Td (References) Tj ET
        BT /F1 10 Tf 72 493 Td ([5] Smith, J. \(2020\). The First Dataset. Journal of Data.) Tj ET
        BT /F1 10 Tf 85 479 Td (DOI: 10.1234/data.1.) Tj ET
        BT /F1 10 Tf 72 465 Td ([17] Smith, J. \(2020\). The First Dataset. 10.1234/data.1.) Tj ET
        """#
        let xmp = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:prism="http://prismstandard.org/namespaces/basic/2.0/">
          <rdf:Description prism:volume="9" prism:number="2">
            <prism:publicationName>Journal of Evidence</prism:publicationName><prism:doi>10.1234/paper.1</prism:doi>
          </rdf:Description>
        </rdf:RDF>
        """
        try withPDF(contents: [first, next], xmp: xmp) { input, directory in
            let document = try PaperDocument(url: input)
            let options = ParseOptions(useOCR: false, detectVisuals: false, maxConcurrentPages: 1)
            let article = try document.parseArticle(options: options)
            let information = try XCTUnwrap(article.information)
            let publications = try XCTUnwrap(information.publication)
            XCTAssertEqual(publications.first { $0.kind == .journal }?.value, "Journal of Evidence")
            XCTAssertEqual(publications.first { $0.kind == .volume }?.value, "9")
            XCTAssertEqual(publications.first { $0.kind == .doi }?.evidence.map(\.source), [.page, .xmp])
            let bibliography = try XCTUnwrap(information.bibliography)
            XCTAssertEqual(bibliography.count, 1)
            let entry = try XCTUnwrap(bibliography.first)
            XCTAssertEqual(entry.doi, "10.1234/data.1")
            XCTAssertEqual(entry.occurrences.map(\.label), ["5", "17"])
            XCTAssertEqual(entry.occurrences.first?.text.regions.count, 2)
            XCTAssertEqual(information.citations?.flatMap(\.targets), [entry.id, entry.id])
            XCTAssertEqual(information.grants?.map(\.identifier), ["12345"])
            XCTAssertEqual(information.grants?.first?.evidence.count, 2)
            XCTAssertEqual(information.disclosures?.filter { $0.kind == .funding && $0.status == .explicitlyNone }.count, 1)
            let resource = information.resources?.first { $0.kind == .data }
            XCTAssertEqual(resource?.identifier, "10.1234/data.1")
            XCTAssertEqual(resource?.evidence.count, 4)
            XCTAssertEqual(article.margins?.first { $0.kind == .boilerplate }?.region.pageIndex, 0)
            let output = directory.appendingPathComponent("information.md")
            try document.exportMarkdown(to: output, options: .init(parse: options))
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains("(#\(entry.id))"))
            XCTAssertTrue(markdown.contains("We thank the reviewers."))
            XCTAssertFalse(markdown.contains("Downloaded from"))
            let parallel = try document.parseArticle(options: .init(useOCR: false, detectVisuals: false,
                                                                    maxConcurrentPages: 2))
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            XCTAssertEqual(try encoder.encode(parallel.information), try encoder.encode(information))
        }
    }

    func testBibliographyPreservesConflictingDOIsAndHangingEntries() throws {
        let pdf = #"""
        BT /F1 18 Tf 128 720 Td (Evidence for Bibliographic Boundaries) Tj ET
        BT /F1 11 Tf 151 682 Td (Ada Smith \(0000-0002-1825-0097\)) Tj ET
        BT /F1 15 Tf 72 601 Td (References) Tj ET
        BT /F1 11 Tf 72 573 Td ([1] Smith, A. \(2020\). First title. 10.5555/ shared.) Tj ET
        BT /F1 11 Tf 72 550 Td ([2] Clark, J. \(2021\). Second title. 10.5555/shared.) Tj ET
        BT /F1 11 Tf 72 514 Td (Roe, J. An unnumbered entry in a journal with pages 523-) Tj ET
        BT /F1 11 Tf 84 499 Td (568. PMLR, 2018.) Tj ET
        BT /F1 11 Tf 72 475 Td (Sun, C. A second unnumbered work.) Tj ET
        BT /F1 11 Tf 84 460 Td (Proceedings of Example Research, 2024.) Tj ET
        BT /F1 18 Tf 72 380 Td (A. Supporting Evidence) Tj ET
        BT /F1 11 Tf 72 358 Td (The appendix text follows the references.) Tj ET
        """#
        try withPDF(contents: [pdf]) { input, _ in
            let document = try PaperDocument(url: input)
            let article = try document.parseArticle(options: .init(useOCR: false, detectVisuals: false))
            XCTAssertEqual(article.frontMatter?.authors?.first?.orcid, "0000-0002-1825-0097")
            let entries = try XCTUnwrap(article.information?.bibliography)
            XCTAssertEqual(entries.count, 4)
            XCTAssertEqual(entries.prefix(2).map(\.doi), ["10.5555/shared", "10.5555/shared"])
            XCTAssertTrue(entries.prefix(2).allSatisfy { $0.doiConflict == true })
            XCTAssertEqual(entries[2].year, "2018")
            XCTAssertEqual(entries[2].occurrences.first?.text.regions.count, 2)
            XCTAssertEqual(entries[3].year, "2024")
            XCTAssertEqual(article.sections?.last?.kind, .appendix)
        }
    }

    func testAuthorGridSeparatesAuthorsFromAffiliations() throws {
        let rows: [(String, CGRect)] = [
            ("A Detailed Study of Author Grids", .init(x: 150, y: 80, width: 300, height: 21)),
            ("Noam Shazeer∗", .init(x: 255, y: 133, width: 85, height: 12)),
            ("Google Brain", .init(x: 255, y: 148, width: 90, height: 10)),
            ("Ashish Vaswani∗", .init(x: 90, y: 132, width: 93, height: 12)),
            ("Google Research", .init(x: 90, y: 148, width: 90, height: 10)),
            ("Niki Parmar∗†", .init(x: 410, y: 132, width: 90, height: 12)),
            ("UC Berkeley", .init(x: 410, y: 148, width: 72, height: 10)),
            ("Illia Polosukhin∗", .init(x: 240, y: 173, width: 105, height: 12)),
            ("Google Research", .init(x: 242, y: 188, width: 93, height: 10)),
            ("Abstract: Author information is recovered from the first page.",
             .init(x: 88, y: 222, width: 421, height: 10)),
            ("The main article starts in a later section on the first page.",
             .init(x: 88, y: 280, width: 421, height: 10)),
            ("Another body line supplies normal type size for the layout.",
             .init(x: 88, y: 293, width: 405, height: 10)),
        ]
        let layout = PageLayout(lines: rows.compactMap { TextLine(text: $0.0, bounds: $0.1) },
                                size: .init(width: 600, height: 800))
        let front = try XCTUnwrap(layout.recognizeFrontMatter()?.front)
        XCTAssertEqual(front.authors?.map(\.name), ["Ashish Vaswani", "Noam Shazeer", "Niki Parmar", "Illia Polosukhin"])
        XCTAssertEqual(front.authors?[2].noteMarkers, ["∗", "†"])
        XCTAssertTrue(front.affiliations?.contains(where: { $0.name.text.contains("UC Berkeley") }) == true)
    }

    func testSpacedChineseBibliographyHeadingAndBareNumberedEntries() throws {
        XCTAssertEqual(PaperSectionKind.fromHeading("参　考 文 献"), .references)
        XCTAssertEqual(PaperSectionKind.fromHeading("２ 參 考 文 獻"), .references)
        let content = #"""
        BT /F1 18 Tf 140 735 Td (Document Structure with Numbered Works) Tj ET
        BT /F1 15 Tf 72 640 Td (References) Tj ET
        BT /F1 11 Tf 72 614 Td (1 Zhao F, Cheng Y. A title. 2020.) Tj ET
        BT /F1 11 Tf 72 592 Td (2 Wu J G. A second title. 2021.) Tj ET
        BT /F1 11 Tf 72 570 Td (3 Zhang Q H. A third title. 2022.) Tj ET
        BT /F1 11 Tf 90 554 Td (210 A continuation without the look of an author.) Tj ET
        """#
        try withPDF(contents: [content]) { input, _ in
            let article = try PaperDocument(url: input).parseArticle(options: .init(useOCR: false, detectVisuals: false))
            let bibliography = try XCTUnwrap(article.information?.bibliography)
            XCTAssertEqual(bibliography.flatMap(\.occurrences).compactMap(\.label), ["1", "2", "3"])
            XCTAssertTrue(bibliography.last?.occurrences.first?.text.text.contains("210 A continuation") == true)
        }
    }

    func testDisplayTypeInRunningMatterDoesNotEndReferencesBeforeAppendix() throws {
        let first = #"""
        BT /F1 18 Tf 140 735 Td (Document Structure with Numbered Works) Tj ET
        BT /F1 15 Tf 72 640 Td (References) Tj ET
        BT /F1 11 Tf 72 614 Td ([1] Zhao F, Cheng Y. A title. 2020.) Tj ET
        BT /F1 11 Tf 72 592 Td ([2] Wu J G. A second title. 2021.) Tj ET
        BT /F1 15 Tf 72 45 Td (Article number, page 1 of 2) Tj ET
        """#
        let second = #"""
        BT /F1 15 Tf 120 730 Td (Journal of Examples 37) Tj ET
        BT /F1 11 Tf 72 680 Td ([3] Zhang Q H. A third title. 2022.) Tj ET
        BT /F1 11 Tf 72 658 Td ([4] Li Q. A fourth title. 2023.) Tj ET
        BT /F1 15 Tf 72 601 Td (Appendix) Tj ET
        BT /F1 11 Tf 72 572 Td ([5] Chen J. This is an example. 2024.) Tj ET
        """#
        try withPDF(contents: [first, second]) { input, _ in
            let article = try PaperDocument(url: input).parseArticle(options: .init(useOCR: false, detectVisuals: false))
            let bibliography = try XCTUnwrap(article.information?.bibliography)
            XCTAssertEqual(bibliography.flatMap(\.occurrences).compactMap(\.label), ["1", "2", "3", "4"])
            XCTAssertEqual(article.sections?.last?.kind, .appendix)
        }
    }

    func testBracketedReferenceLabelsCanStandOnTheirOwnLine() throws {
        func block(_ text: String, x: CGFloat, y: CGFloat) throws -> PaperArticleBlock {
            let bounds = CGRect(x: x, y: y, width: 150, height: 10)
            let line = try XCTUnwrap(TextLine(text: text, bounds: bounds))
            let region = PaperRegion(pageIndex: 0, bounds: bounds)
            return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: text, sourceLines: [line]),
                                     region: region, regions: [region], identifier: nil, references: nil)
        }
        let section = PaperSection(kind: .references, heading: nil, level: 2, startsArticle: nil, blocks: [
            try block("［1］ First work. 2020.", x: 80, y: 190),
            try block("［2］", x: 80, y: 205),
            try block("Second work. 2021.", x: 102, y: 205),
            try block("［3］ Third work. 2022.", x: 80, y: 230),
            try block("Jane Example, born in 1984. Author biography.", x: 80, y: 270),
        ])
        let entries = Bibliography.parse([section], articleIndices: [0]).entries
        XCTAssertEqual(entries.flatMap(\.occurrences).compactMap(\.label), ["1", "2", "3"])
        XCTAssertTrue(entries[1].occurrences[0].text.text.contains("Second work"))
        XCTAssertFalse(entries[2].occurrences[0].text.text.contains("Author biography"))
    }

    func testNumericDOITailCanFollowAnOCRSpace() {
        XCTAssertEqual(InformationText.normalizedDOI("PLoS Comput Biol. DOI: 10.1371/journal.pcbi. 1004961"),
                       "10.1371/journal.pcbi.1004961")
        XCTAssertEqual(InformationText.normalizedDOI("DOI: 10.5555/article. 2020"), "10.5555/article")
    }

    func testArticleDOICorroboratedByRunningFooterWinsOverAbstractDOI() throws {
        let footer = "BT /F1 9 Tf 45 28 Td (Research Journal 2020. DOI: 10.5555/article.37) Tj ET"
        let first = #"""
        BT /F1 21 Tf 118 728 Td (Source Evidence for Article Identifiers) Tj ET
        BT /F1 11 Tf 176 692 Td (Jane Example, Ada Smith) Tj ET
        BT /F1 11 Tf 82 657 Td (Abstract: The article embeds a separately identified abstract.) Tj ET
        BT /F1 10 Tf 82 640 Td (DOI: 10.5555/article.37.001) Tj ET
        BT /F1 15 Tf 80 576 Td (Introduction) Tj ET
        BT /F1 11 Tf 80 553 Td (We study information in the page margins.) Tj ET
        """# + "\n" + footer
        let middle = "BT /F1 11 Tf 80 550 Td (The discussion continues on another page.) Tj ET\n" + footer
        let last = "BT /F1 11 Tf 80 550 Td (Closing remarks.) Tj ET\n" + footer
        try withPDF(contents: [first, middle, last], information: "<< /DOI (10.5555/article.37.001) >>") { input, _ in
            let article = try PaperDocument(url: input).parseArticle(options: .init(useOCR: false, detectVisuals: false))
            XCTAssertEqual(article.frontMatter?.doi?.text, "10.5555/article.37")
            let facts = try XCTUnwrap(article.information?.publication?.filter { $0.kind == .doi })
            XCTAssertEqual(facts.map(\.value), ["10.5555/article.37"])
            let places = facts.flatMap(\.evidence).flatMap(\.regions)
            XCTAssertEqual(Set(places.map(\.pageIndex)), Set([0, 1, 2]))
            XCTAssertTrue(article.sections?.flatMap { $0.blocks ?? [] }.contains {
                $0.block.text?.contains("10.5555/article.37.001") == true
            } == true)
        }
    }

    func testScannedBylineRecoversAuthorBadgeAndCorroboratedAffiliationNumbers() throws {
        let rows: [(String, CGRect)] = [
            ("Research on Document Reading Order", CGRect(x: 100, y: 85, width: 410, height: 22)),
            ("Anne Example®12*, Robin Smith3, Jean Martin45", CGRect(x: 104, y: 125, width: 290, height: 11)),
            ("1 North University, City, 2 Department of Mathematics, City,", CGRect(x: 104, y: 143, width: 380, height: 9)),
            ("3 School of Science,", CGRect(x: 104, y: 154, width: 140, height: 9)),
            ("City, 4 Example Laboratory, City,", CGRect(x: 104, y: 164, width: 250, height: 7)),
            ("5 Science Institute, City", CGRect(x: 104, y: 174, width: 210, height: 9)),
            ("Abstract: This study evaluates alternate reading order models.", CGRect(x: 104, y: 220, width: 370, height: 10)),
            ("The model uses visible page geometry to preserve reading order.", CGRect(x: 104, y: 240, width: 380, height: 10)),
        ]
        let lines = rows.compactMap { TextLine(text: $0.0, bounds: $0.1) }
        let size = CGSize(width: 600, height: 800)
        let front = try XCTUnwrap(PageLayout(lines: lines, size: size).recognizeFrontMatter(scanned: true)?.front)
        XCTAssertEqual(front.authors?.map(\.name), ["Anne Example", "Robin Smith", "Jean Martin"])
        XCTAssertEqual(front.authors?.compactMap(\.affiliationMarkers), [["1", "2"], ["3"], ["4", "5"]])
        XCTAssertEqual(front.authors?.first?.noteMarkers, ["*"])
        XCTAssertEqual(front.affiliations?.first { $0.marker == "3" }?.name.text, "School of Science, City")
        XCTAssertTrue(front.byline?.text.contains("®12") == true)

        let withoutAffiliations = lines.filter { !(140...180).contains($0.bounds.minY) }
        let partial = PageLayout(lines: withoutAffiliations, size: size).recognizeFrontMatter(scanned: true)?.front
        XCTAssertEqual(partial?.authors?.first?.affiliationMarkers, ["12"])
    }

    func testScannedFooterWithFractionalFolioCorroboratesArticleDOI() throws {
        let size = CGSize(width: 600, height: 800)
        func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 9)))
        }
        var margins: [PaperMargin] = []
        for page in 0..<2 {
            let footer = try line("Journal of Examples | https://doi.org/10.5555/paper.47", x: 35, y: 754, width: 340)
            let folio = try line("\(page + 1)/8", x: 550, y: 754, width: 16)
            let inBody = try line("1/2", x: 80, y: 455, width: 16)
            var lines = [footer, folio, inBody]
            let mapped = PageMargins.extract(from: &lines, repeated: [], pageIndex: page, size: size, scanned: true)
            XCTAssertEqual(mapped.map(\.kind), [.footer, .pageNumber])
            XCTAssertEqual(lines.map(\.text), ["1/2"])
            margins += mapped
        }
        let region = PaperRegion(pageIndex: 0, bounds: CGRect(x: 35, y: 29, width: 400, height: 9))
        margins += [PaperMargin(kind: .header, text: "DOI: 10.5555/paper.47.001", region: region)]
        let facts = PublicationInformation.parse(front: nil, metadata: nil, sidebar: [], margins: margins,
                                                 sections: [], articleIndices: [], firstPageSize: size)
        let dois = facts.filter { $0.kind == .doi }
        XCTAssertEqual(dois.map(\.value), ["10.5555/paper.47"])
        XCTAssertEqual(dois.first?.evidence.flatMap(\.regions).map(\.pageIndex), [0, 1])
    }

    func testPublicationImprintsUsePagePositionAndCitationStructure() {
        func block(_ text: String, y: CGFloat) -> PaperArticleBlock {
            let bounds = CGRect(x: 60, y: y, width: 460, height: 10)
            let region = PaperRegion(pageIndex: 0, bounds: bounds)
            return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: text),
                                     region: region, regions: [region], identifier: nil, references: nil)
        }
        let body = PaperSection(kind: .introduction, heading: nil, level: 1, startsArticle: nil, blocks: [
            block("13th Conference on Unrelated Research (UR 2016), Paris.", y: 320),
            block("24th Annual Conference on Document Analysis (DA 2024), Singapore.", y: 748),
        ])
        let header = PaperSection(kind: nil, heading: nil, level: nil, startsArticle: nil, blocks: [
            block("计算机科学与应用 2025 年 第 9 卷 第 2 期：40−53", y: 45),
        ])
        let footer = PaperMargin(kind: .footer, text: "Martin et al. Example Science 2025;9:e183. DOI: 10.5555/article.183",
                                 region: PaperRegion(pageIndex: 0, bounds: CGRect(x: 60, y: 753, width: 450, height: 10)))
        let size = CGSize(width: 600, height: 800)
        let conference = PublicationInformation.parse(front: nil, metadata: nil, sidebar: [], margins: [],
                                                      sections: [body], articleIndices: [0], firstPageSize: size)
        XCTAssertEqual(conference.filter { $0.kind == .conference }.map(\.value),
                       ["24th Annual Conference on Document Analysis"])
        XCTAssertEqual(conference.first { $0.kind == .year }?.value, "2024")
        let journal = PublicationInformation.parse(front: nil, metadata: nil, sidebar: [], margins: [],
                                                   sections: [header], articleIndices: [0], firstPageSize: size)
        XCTAssertEqual(journal.first { $0.kind == .journal }?.value, "计算机科学与应用")
        XCTAssertEqual(journal.first { $0.kind == .issue }?.value, "2")
        XCTAssertEqual(journal.first { $0.kind == .pages }?.value, "40−53")
        let translated = PaperSection(kind: nil, heading: nil, level: nil, startsArticle: nil, blocks: [
            block("学术研究 9（2）：40-53,2025 Journal of Academic Studies", y: 45),
        ])
        let bilingual = PublicationInformation.parse(front: nil, metadata: nil, sidebar: [], margins: [],
                                                     sections: [translated], articleIndices: [0], firstPageSize: size)
        XCTAssertEqual(bilingual.first { $0.kind == .journal }?.value, "学术研究")
        XCTAssertEqual(bilingual.first { $0.kind == .year }?.value, "2025")
        let running = PublicationInformation.parse(front: nil, metadata: nil, sidebar: [], margins: [footer],
                                                   sections: [], articleIndices: [], firstPageSize: size)
        XCTAssertEqual(running.first { $0.kind == .journal }?.value, "Example Science")
        XCTAssertEqual(running.first { $0.kind == .articleNumber }?.value, "e183")
        XCTAssertEqual(running.first { $0.kind == .journal }?.evidence.first?.regions, [footer.region])
    }

    func testFundingIdentifiersKeepBilingualEvidenceAndDistinguishFunders() {
        func block(_ text: String, y: CGFloat) -> PaperArticleBlock {
            let bounds = CGRect(x: 65, y: y, width: 450, height: 9)
            let region = PaperRegion(pageIndex: 0, bounds: bounds)
            return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: text),
                                     region: region, regions: [region], identifier: nil, references: nil)
        }
        let section = PaperSection(kind: nil, heading: nil, level: nil, startsArticle: nil, blocks: [
            block("收稿日期：2025-01-01；基金项目：国家自然科学基金（批准号：６２３７６１０３、62132702）；地方重点项目（项目编号：AB2025-", y: 155),
            block("CD007）；另一基金（62376103）；数据基金（NCT12345678）；技术基金（2025）", y: 166),
            block("This work was supported by the National Natural Science Foundation of China (62376103, 62132702).", y: 202),
        ])
        let result = ResearchStatements.parse(sections: [section], articleIndices: [0], front: nil,
                                              sidebar: [], footnotes: [], funding: [], bibliography: [])
        XCTAssertEqual(result.grants.map(\.identifier), ["62376103", "62132702", "AB2025-CD007", "62376103"])
        XCTAssertEqual(result.grants[0].funder, "国家自然科学基金")
        XCTAssertEqual(result.grants[0].evidence.count, 2)
        XCTAssertEqual(result.grants[0].evidence[0].regions.count, 2)
        XCTAssertEqual(result.grants.last?.funder, "另一基金")
    }

    func testBilingualGrantCanCorroborateAnAmbiguousIdentifier() {
        let region = PaperRegion(pageIndex: 0, bounds: CGRect(x: 60, y: 610, width: 450, height: 12))
        let chinese = PaperText(text: "基金项目：科技创新2030—新一代人工智能重大项目（2023ZD12O4567）", regions: [region])
        let english = PaperText(text: "This work was supported by the 2030 National Key AI Program of China (2023ZD1204567).",
                                regions: [region])
        let alone = ResearchStatements.parse(sections: [], articleIndices: [], front: nil, sidebar: [chinese],
                                             footnotes: [], funding: [], bibliography: [])
        XCTAssertEqual(alone.grants.map(\.identifier), ["2023ZD12O4567"])
        let bilingual = ResearchStatements.parse(sections: [], articleIndices: [], front: nil, sidebar: [chinese, english],
                                                 footnotes: [], funding: [], bibliography: [])
        XCTAssertEqual(bilingual.grants.map(\.identifier), ["2023ZD1204567"])
        XCTAssertEqual(bilingual.grants.first?.funder, "科技创新2030—新一代人工智能重大项目")
        XCTAssertEqual(Set(bilingual.grants.flatMap(\.evidence).map(\.text)), Set([chinese.text, english.text]))
    }

    func testGrantAgreementAndSupportingFoundationKeepTheirOwnIdentifiers() {
        let statement = PaperText(
            text: "This work was supported by the Data Science Academy (grant agreement 2025-1225), "
                + "which is funded by the Example Foundation (EF25SA1234567).",
            regions: []
        )
        let parsed = ResearchStatements.parse(sections: [], articleIndices: [], front: nil, sidebar: [statement],
                                              footnotes: [], funding: [], bibliography: [])
        XCTAssertEqual(parsed.grants.map(\.identifier), ["2025-1225", "EF25SA1234567"])
        XCTAssertEqual(parsed.grants.map(\.funder), ["Data Science Academy", "Example Foundation"])
    }

    func testAcknowledgementsCanCarryGrantIdentifiersAcrossColumns() {
        func block(_ text: String, x: CGFloat, y: CGFloat) -> PaperArticleBlock {
            let bounds = CGRect(x: x, y: y, width: 210, height: 12)
            let region = PaperRegion(pageIndex: 2, bounds: bounds)
            return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: text),
                                     region: region, regions: [region], identifier: nil, references: nil)
        }
        let section = PaperSection(kind: .acknowledgements, heading: nil, level: 2, startsArticle: nil, blocks: [
            block("We are grateful to our collaborators. This meeting was supported by the Delta Institute", x: 60, y: 700),
            block("(R24AG123456), the Rain and Sun Foundation, and the Grove Foundation (45781). We thank the reviewers.",
                  x: 340, y: 75),
        ])
        let result = ResearchStatements.parse(sections: [section], articleIndices: [0], front: nil,
                                              sidebar: [], footnotes: [], funding: [], bibliography: [])
        XCTAssertEqual(result.grants.map(\.identifier), ["R24AG123456", "45781"])
        XCTAssertEqual(result.grants.map(\.funder), ["Delta Institute", "Grove Foundation"])
        XCTAssertEqual(result.grants.first?.evidence.first?.regions.map { $0.bounds.minX }, [60, 340])
    }

    func testArchiveAndIntroducedBylinesUsePrintedNames() throws {
        func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) throws -> TextLine {
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height)))
        }
        let size = CGSize(width: 600, height: 800)
        let cover = try [
            line("REVUE DE STATISTIQUE", x: 160, y: 115, width: 280, height: 23),
            line("A. B. MARTIN", x: 75, y: 282, width: 75, height: 12),
            line("Études de classification", x: 75, y: 307, width: 155, height: 12),
            line("Revue de statistique, tome 14 (1980), p. 12-18", x: 75, y: 328, width: 240, height: 9),
        ]
        let layout = PageLayout(lines: cover, size: size)
        let archive = try XCTUnwrap(layout.recognizeFrontMatter(metadataTitle: "Études de classification",
                                                                metadataAuthor: "A. B. Martin")?.front)
        XCTAssertEqual(archive.title?.text, "Études de classification")
        XCTAssertEqual(archive.authors?.map(\.name), ["A. B. MARTIN"])
        XCTAssertEqual(archive.byline?.regions.first?.bounds.minY, 282)
        XCTAssertNil(layout.recognizeFrontMatter(metadataTitle: "Études de classification",
                                                 metadataAuthor: "Someone Else")?.front.authors)

        let firstPage = try [
            line("ÉTUDES DE CLASSIFICATION", x: 190, y: 145, width: 220, height: 14),
            line("par", x: 291, y: 170, width: 18, height: 9),
            line("A. B. MARTIN 1", x: 258, y: 188, width: 84, height: 9),
            line("RÉSUMÉ", x: 70, y: 214, width: 48, height: 9),
            line("Ce texte contient le résumé de cette étude.", x: 70, y: 227, width: 260, height: 10),
        ]
        let front = try XCTUnwrap(PageLayout(lines: firstPage, size: size).recognizeFrontMatter()?.front)
        XCTAssertEqual(front.title?.text, "ÉTUDES DE CLASSIFICATION")
        XCTAssertEqual(front.authors?.map(\.name), ["A. B. MARTIN"])
        XCTAssertEqual(front.authors?.first?.affiliationMarkers, ["1"])
    }

    func testDuplicateTextRequiresTheSameLocation() throws {
        let first = try XCTUnwrap(TextLine(text: "A sentence may legitimately appear twice.",
                                           bounds: CGRect(x: 72, y: 183, width: 310, height: 10)))
        let second = try XCTUnwrap(TextLine(text: first.text, bounds: first.bounds.offsetBy(dx: 0, dy: 60)))
        let layout = PageLayout(lines: [first, first, second], size: CGSize(width: 600, height: 800))
        XCTAssertEqual(layout.blocks(visuals: [], firstPage: false).compactMap(\.text), [first.text, second.text])
    }

    private func withPDF(contents: [String], pageExtras: [String] = [], fonts: [String] = ["Helvetica"],
                         extraObjects: [String] = [], information: String? = nil, xmp: String? = nil,
                         _ body: (URL, URL) throws -> Void) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.pdf")
        let font = 3 + contents.count
        let fontReferences = fonts.indices.map { "/F\($0 + 1) \(font + $0) 0 R" }.joined(separator: " ")
        let extra = font + fonts.count + contents.count
        let extraReferences = extraObjects.indices.map { "/X\($0 + 1) \(extra + $0) 0 R" }.joined(separator: " ")
        let kids = contents.indices.map { "\($0 + 3) 0 R" }.joined(separator: " ")
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       "<< /Type /Pages /Count \(contents.count) /Kids [\(kids)] >>"]
        for index in contents.indices {
            let extra = pageExtras.isEmpty ? "" : pageExtras[index]
            objects.append("""
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] \(extra)
            /Resources << /Font << \(fontReferences) >> /XObject << \(extraReferences) >> >> /Contents \(font + fonts.count + index) 0 R >>
            """)
        }
        objects += fonts.map { "<< /Type /Font /Subtype /Type1 /BaseFont /\($0) >>" }
        for content in contents {
            objects.append("<< /Length \(content.utf8.count + 1) >>\nstream\n\(content)\nendstream")
        }
        objects += extraObjects
        if let xmp {
            objects.append("<< /Type /Metadata /Subtype /XML /Length \(xmp.utf8.count + 1) >>\nstream\n\(xmp)\nendstream")
            objects[0] = "<< /Type /Catalog /Pages 2 0 R /Metadata \(objects.count) 0 R >>"
        }
        var infoReference = ""
        if let information {
            objects.append(information)
            infoReference = " /Info \(objects.count) 0 R"
        }
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(infoReference) >>\nstartxref\n\(xref)\n%%EOF\n"
        try pdf.write(to: file, atomically: true, encoding: .ascii)
        try body(file, directory)
    }
}
