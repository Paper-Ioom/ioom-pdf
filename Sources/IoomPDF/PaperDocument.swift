import CoreGraphics
import Dispatch
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct PaperBlock: Codable {
    public enum Kind: String, Codable {
        case heading, paragraph, figure, table, equation, algorithm, footnote
        case byline, affiliation, sidebar
        /// Source preview for an image-only page without recognized text.
        case scannedPage
    }

    public let kind: Kind
    /// Coordinates in the upright, visible page, in points from the top left.
    public let bounds: CGRect
    public let text: String?
    public let headingLevel: Int?
    public let captionBounds: CGRect?
    public private(set) var tableRows: [[String]]?
    public let note: String?
    public let noteBounds: CGRect?
    public let equationNumbers: [PaperEquationNumber]?
    /// Optional selection rectangle excluding a detached equation number.
    /// Use bounds for a complete source preview, including the number.
    public internal(set) var equationBodyBounds: CGRect?
    public let algorithmLines: [PaperAlgorithmLine]?
    public private(set) var table: PaperTable?

    mutating func replaceTable(_ result: PaperTable) {
        table = result
        tableRows = result.rectangularRows
    }

    /// Panels in reading order, when one caption covers independent grids.
    /// Ordinary tables keep using table and tableRows.
    public let tablePanels: [PaperTablePanel]?
    public let footnoteMarker: String?
    // Page assembly only. These values are deliberately absent from an article export.
    private(set) var endsInSoftHyphen = false
    private(set) var startsArticle = false
    private(set) var sourceLines: [TextLine]? = nil
    var equationPreviewOnly = false

    private enum CodingKeys: String, CodingKey {
        case kind, bounds, text, headingLevel, captionBounds, tableRows, note, noteBounds
        case equationNumbers, equationBodyBounds, algorithmLines, table, tablePanels, footnoteMarker
    }

    init(_ kind: Kind, bounds: CGRect, text: String? = nil,
         headingLevel: Int? = nil, captionBounds: CGRect? = nil, tableRows: [[String]]? = nil,
         note: String? = nil, noteBounds: CGRect? = nil, endsInSoftHyphen: Bool = false,
         equationNumbers: [PaperEquationNumber]? = nil, algorithmLines: [PaperAlgorithmLine]? = nil,
         table: PaperTable? = nil, tablePanels: [PaperTablePanel]? = nil,
         footnoteMarker: String? = nil, startsArticle: Bool = false,
         sourceLines: [TextLine]? = nil) {
        self.kind = kind
        self.bounds = bounds
        self.text = text
        self.headingLevel = headingLevel
        self.captionBounds = captionBounds
        self.tableRows = tableRows
        self.note = note
        self.noteBounds = noteBounds
        self.endsInSoftHyphen = endsInSoftHyphen
        self.equationNumbers = equationNumbers
        self.algorithmLines = algorithmLines
        self.table = table
        self.tablePanels = tablePanels
        self.footnoteMarker = footnoteMarker
        self.startsArticle = startsArticle
        self.sourceLines = sourceLines
    }
}

public struct PaperMargin: Codable {
    public enum Kind: String, Codable {
        case header, footer, pageNumber, boilerplate
    }

    public let kind: Kind
    public let text: String
    public let region: PaperRegion
}

public struct PaperPage: Encodable {
    public let index: Int
    public let size: CGSize
    public let blocks: [PaperBlock]
    public let usedOCR: Bool
    public let ocrError: String?
    public let margins: [PaperMargin]?
    public let readingBands: [PageReadingBand]

    private enum CodingKeys: String, CodingKey {
        case index, size, blocks, usedOCR, ocrError, margins, readingBands
    }
}

public struct ParseOptions: Sendable {
    public var useOCR: Bool
    public var detectVisuals: Bool
    public var recognitionLanguages: [String]
    /// Maximum number of page readers for article parsing. Nil selects a limit for the document.
    public var maxConcurrentPages: Int?
    /// Try simple horizontal text in Core Graphics before requesting PDFKit selections.
    public var useDirectText: Bool
    /// Optional local Tesseract executable for English or Chinese scans when Vision is unavailable.
    public var tesseractFallback: URL? = nil
    /// Allow reuse of the matching Homebrew Tesseract 5 library across page and region reads.
    /// Disabled by default so embedding apps retain subprocess isolation.
    public var reuseTesseract = false
    /// Requested resolution for page OCR, subject to the renderer's pixel limits.
    public var ocrDPI: Double = 216

    public init(useOCR: Bool = true, detectVisuals: Bool = true, recognitionLanguages: [String] = [],
                maxConcurrentPages: Int? = nil, useDirectText: Bool = true) {
        self.useOCR = useOCR
        self.detectVisuals = detectVisuals
        self.recognitionLanguages = recognitionLanguages
        self.maxConcurrentPages = maxConcurrentPages
        self.useDirectText = useDirectText
    }
}

public enum PaperError: LocalizedError {
    case openFailed
    case locked
    case invalidPage(Int)
    case invalidRegion
    case renderingFailed
    case encodingFailed
    case outputMatchesInput
    case overlayMatchesMarkdown
    case outputExists

    public var errorDescription: String? {
        switch self {
        case .openFailed: return "Could not open the file as a PDF."
        case .locked: return "The PDF is password protected."
        case .invalidPage(let index): return "The page at index \(index) is unavailable or has invalid dimensions."
        case .invalidRegion: return "The requested region or resolution is invalid."
        case .renderingFailed: return "Could not render the PDF region."
        case .encodingFailed: return "Could not encode the PDF region."
        case .outputMatchesInput: return "The output path points to the input PDF."
        case .overlayMatchesMarkdown: return "The layout PDF path matches the Markdown path."
        case .outputExists: return "The output file exists. Choose another path or use --overwrite."
        }
    }
}

/// A local PDF. Call methods on an instance serially. Article parsing manages its own page readers.
public final class PaperDocument {
    public let url: URL
    let data: Data
    private let document: PDFDocument

    public convenience init(url: URL) throws {
        guard url.isFileURL, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw PaperError.openFailed
        }
        try self.init(url: url, data: data)
    }

    private init(url: URL, data: Data) throws {
        guard let document = PDFDocument(data: data), document.pageCount > 0 || document.isLocked else {
            throw PaperError.openFailed
        }
        guard !document.isLocked else { throw PaperError.locked }
        self.url = url
        self.data = data
        self.document = document
    }

    public var pageCount: Int { document.pageCount }

    public var pdfMetadata: PaperPDFMetadata? { document.documentRef.map(PaperPDFMetadata.init) }

    public func parsePage(at index: Int, options: ParseOptions = .init()) throws -> PaperPage {
        guard options.detectVisuals, (0..<pageCount).contains(index),
              let reference = document.documentRef, let page = reference.page(at: index + 1) else {
            return try readPage(at: index, options: options, margins: [], recognizeFront: false).page
        }
        let resources = PDFRasterResources.estimate(page)
        let analysis = resources.needsTiledRendering && resources.canSimplifySoftMasks
            ? PDFOpaqueMaskAnalysis.prepare(data: data, original: reference, pages: [index + 1])?.reader() : nil
        return try readPage(at: index, options: options, margins: [], recognizeFront: false,
                            rasterResources: resources, analysisReader: analysis).page
    }

    typealias ParsedPage = (page: PaperPage, frontMatter: FrontMatterExtraction?, lines: [TextLine])

    func readArticlePages(options: ParseOptions, metadata: PaperPDFMetadata?) throws -> [ParsedPage] {
        let count = pageCount
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        let automatic = count < 6 ? 1 : min(6, (count + 2) / 3)
        let workers = max(1, min(options.maxConcurrentPages ?? automatic, count, cpus))
        let frontMetadata = (title: metadata?.title, author: metadata?.author)
        // A full scan retains a grayscale image through footnote recognition.
        // Limit simultaneous large rasters unless the caller sets an explicit budget.
        let scanLimit = min(options.ocrDPI > 216 ? 2 : 4, max(1, count / 4))
        let scanSlots = options.useOCR && options.maxConcurrentPages == nil && workers > scanLimit
            ? DispatchSemaphore(value: scanLimit) : nil
        let reference = options.detectVisuals || (workers > 1 && options.useOCR) ? document.documentRef : nil
        let rasterPlan = reference.map { reference in
            (1...count).map { reference.page(at: $0).map(PDFRasterResources.estimate) }
        }
        let maskPages: [Int]
        if options.detectVisuals, let rasterPlan {
            maskPages = rasterPlan.enumerated().compactMap { index, estimate -> Int? in
                guard let estimate, estimate.needsTiledRendering, estimate.canSimplifySoftMasks else { return nil }
                return index + 1
            }
        } else {
            maskPages = []
        }
        let rasterCosts = workers > 1 ? rasterPlan?.map { $0?.schedulingCost ?? 0 } ?? [] : []
        let work = PageWork(count: count, rasterCosts: rasterCosts, preparesAnalysis: !maskPages.isEmpty)
        // A single page can also require several local reads. Keep those on
        // the same lazy session as its full-page pass when reuse is enabled.
        let sessions = options.useOCR && options.reuseTesseract
            ? options.tesseractFallback.map(TesseractSession.Pool.init) : nil
        let readAvailable: @Sendable (PaperDocument) -> Void = { reader in
            var preferred: [Int] = []
            while let index = work.takeSample() {
                let sample = reader.sampleMargins(at: index, options: options)
                // PDFKit keeps its text index on the document that read the
                // sample. A table or algorithm needs that index again for glyphs.
                if workers > 1, options.detectVisuals, rasterCosts.isEmpty || rasterCosts[index] == 0,
                   let sample, sample.native.lines.contains(where: {
                       let kind = PageLayout.captionKind($0.text)
                       return kind == .table || kind == .algorithm
                   }) {
                    preferred.append(index)
                }
                work.finishSample(sample, at: index)
            }
            // Warm one more text index while slower samples are still in flight.
            // Keep the PDFKit page on this reader and defer layout until the
            // running headers and footers are known.
            var warmed: (index: Int, lines: NativePageText?)?
            if preferred.isEmpty, let index = work.reserveWhileSampling() {
                let native: NativePageText? = autoreleasepool {
                    guard let (page, geometry) = try? reader.sourcePage(at: index) else { return nil }
                    return reader.nativeLines(page, geometry: geometry, options: options)
                }
                warmed = (index, native)
            }
            let margins = work.repeatedMargins()
            let renderSource = options.useOCR && count > 1
                ? ScanOCR.RenderSource(data: reader.data, pageCount: count) : nil
            var analysisReader: PDFOpaqueMaskAnalysis.Reader?
            var openedAnalysis = maskPages.isEmpty
            while let (index, lines) = work.takePage(preferred: &preferred, warmed: &warmed) {
                let resources = rasterPlan?[index]
                if !openedAnalysis, resources?.needsTiledRendering == true {
                    analysisReader = work.openAnalysis()
                    openedAnalysis = true
                }
                work.finish(Result {
                    try reader.readPage(at: index, options: options, margins: margins,
                                        recognizeFront: index == 0, frontMetadata: frontMetadata,
                                        preparedLines: lines,
                                        rasterResources: resources, analysisReader: analysisReader, scanSlots: scanSlots,
                                        sessions: sessions, renderSource: renderSource)
                }, at: index)
            }
        }
        let source = data
        let input = url
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        for _ in 1..<workers {
            queue.async(group: group) {
                autoreleasepool {
                    // Independent PDFKit documents can read the same immutable input.
                    if let reader = try? PaperDocument(url: input, data: source) { readAvailable(reader) }
                }
            }
        }
        if let reference, !maskPages.isEmpty {
            // Verify opaque masks while the other readers gather their margin samples.
            let analysis = PDFOpaqueMaskAnalysis.prepare(data: data, original: reference, pages: maskPages)
            work.finishAnalysis(analysis)
        }
        readAvailable(self)
        group.wait()
        return try work.orderedPages()
    }

    private func readPage(at index: Int, options: ParseOptions, margins: Set<RunningLine>, recognizeFront: Bool,
                          frontMetadata: (title: String?, author: String?) = (nil, nil),
                          preparedLines: NativePageText? = nil, rasterResources: PDFRasterResources? = nil,
                          analysisReader: PDFOpaqueMaskAnalysis.Reader? = nil, scanSlots: DispatchSemaphore? = nil,
                          sessions: TesseractSession.Pool? = nil, renderSource: ScanOCR.RenderSource? = nil)
        throws -> ParsedPage {
        try autoreleasepool {
            let (page, geometry) = try sourcePage(at: index)
            let native = preparedLines ?? nativeLines(page, geometry: geometry, options: options)
            var lines = native.lines
            lines = PageLayout.recoverSpanningFragment(in: lines, size: geometry.size) {
                guard let data = try? pdfRegion(page: index, bounds: geometry.bounds),
                      let redrawn = PDFDocument(data: data), let native = redrawn.page(at: 0),
                      let upright = try? PageGeometry(page: native, index: 0) else { return [] }
                return nativeLines(native, geometry: upright, options: options).lines
            }
            var scan: ScanOCR.Page?
            var usedOCR = false
            var ocrError: String?
            let needsScan = options.useOCR && !hasUsableText(lines, pageHeight: geometry.size.height)
            defer { if needsScan { scanSlots?.signal() } }
            if needsScan {
                scanSlots?.wait()
                do {
                    let session = sessions?.take()
                    defer { if let session { sessions?.release(session) } }
                    let recognized = try ScanOCR.recognize(geometry, languages: options.recognitionLanguages,
                                                           fallback: options.tesseractFallback, dpi: options.ocrDPI,
                                                           detectTables: options.detectVisuals, session: session,
                                                           renderSource: renderSource)
                    let recognizedLines = recognized.lines
                    if !recognizedLines.isEmpty {
                        ocrError = recognized.partialError
                        scan = recognized
                        lines = recognizedLines
                        usedOCR = true
                    }
                } catch {
                    ocrError = error.localizedDescription
                    if options.detectVisuals {
                        let preview = PaperBlock(.scannedPage, bounds: geometry.bounds)
                        return (PaperPage(index: index, size: geometry.size, blocks: [preview],
                                          usedOCR: false, ocrError: ocrError, margins: nil, readingBands: []), nil, [])
                    }
                }
            }
            if options.detectVisuals, lines.isEmpty, PDFImagePlacements.scanDPI(on: geometry) > 0 {
                // An image-only page still has content if recognition was
                // disabled or returned no text without raising an error.
                let preview = PaperBlock(.scannedPage, bounds: geometry.bounds)
                return (PaperPage(index: index, size: geometry.size, blocks: [preview],
                                  usedOCR: false, ocrError: nil, margins: nil, readingBands: []), nil, [])
            }
            let removed = lines.filter { line in
                RunningLine(line, size: geometry.size).map(margins.contains) ?? false
            }
            if !removed.isEmpty {
                lines.removeAll { line in RunningLine(line, size: geometry.size).map(margins.contains) ?? false }
            }
            let headerBottom = removed.filter { $0.bounds.midY < geometry.size.height / 2 }
                .map { min($0.bounds.maxY, $0.bounds.minY + 15) }.max()
            let footerTop = removed.filter { $0.bounds.midY > geometry.size.height / 2 }
                .map { max($0.bounds.minY, $0.bounds.maxY - 15) }.min()
            let pageMargins = PageMargins.extract(from: &lines, repeated: removed, pageIndex: index,
                                                  size: geometry.size, scanned: usedOCR)
            var spatialPage: [SpatialCharacter]?
            func readCharacters(_ rect: CGRect) -> [SpatialCharacter] {
                if spatialPage == nil { spatialPage = spatialCharacters(on: page, geometry: geometry) }
                return (spatialPage ?? []).filter { rect.contains($0.bounds.center) }
            }
            func readRegionCharacters(_ rect: CGRect) -> [SpatialCharacter] {
                if let spatialPage { return spatialPage.filter { rect.contains($0.bounds.center) } }
                return spatialCharacters(on: page, geometry: geometry, in: rect)
            }
            let sidebar = !usedOCR
                ? PublicationSidebar.extract(from: lines, size: geometry.size, characters: readCharacters) : nil
            if let sidebar { lines = sidebar.body }
            if !usedOCR && recognizeFront {
                Byline.repairBylineGlyphs(&lines, size: geometry.size, characters: readCharacters)
            }
            let initial = recognizeFront ? PageLayout(lines: lines, size: geometry.size,
                                                       ligatureSource: usedOCR ? nil : page.pageRef) : nil
            let front = initial?.recognizeFrontMatter(metadataTitle: frontMetadata.title, metadataAuthor: frontMetadata.author,
                                                      scanned: usedOCR, characters: readCharacters)
            if let front {
                lines.removeAll { line in
                    let center = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
                    return front.boxes.contains { $0.contains(center) }
                }
            }
            let top = headerBottom.map { min($0 + 7, geometry.size.height) } ?? 0
            let bottom = footerTop.map { $0 - 4 } ?? geometry.size.height
            let layout = PageLayout(lines: lines, size: geometry.size,
                                    topLimit: top, bottomLimit: bottom, preferredGutter: initial?.split)
            let analysis = rasterResources?.needsTiledRendering == true && rasterResources?.canSimplifySoftMasks == true
                ? analysisReader : nil
            var pageMarks = native.marks
            func marks() -> PDFTableMarks {
                if let pageMarks { return pageMarks }
                let result = PDFTableMarks(geometry: geometry)
                pageMarks = result
                return result
            }
            let hasContentsTitle = front?.front.title.map { PageLayout.isContentsHeading($0.text) } ?? false
            // Some bylines have no explicit name separators. Geometry still identifies the front-matter band.
            let bylineBand: Range<CGFloat>?
            if let titleBottom = front?.front.title?.regions.map(\.bounds.maxY).max(),
               let abstractTop = front?.front.abstract?.regions.map(\.bounds.minY).min(),
               abstractTop > titleBottom {
                bylineBand = titleBottom..<abstractTop
            } else {
                bylineBand = nil
            }
            let visuals = options.detectVisuals ? try layout.findVisuals(
                geometry: geometry, scan: scan?.image, scannedTables: scan?.tables ?? [],
                recoverPrintedHan: scan?.recoverPrintedHan ?? false,
                cellText: usedOCR ? nil : { page.selection(for: geometry.pdfRect($0))?.string },
                characters: usedOCR ? nil : readCharacters, tableCharacters: usedOCR ? nil : readRegionCharacters,
                hasContentsTitle: hasContentsTitle, frontTitle: front?.front.title?.regions.first?.bounds,
                marks: marks, rasterResources: rasterResources, analysis: analysis
            ) : []
            var chartTitles: [PaperBlock] = []
            if options.useOCR, options.detectVisuals, !usedOCR, visuals.isEmpty, native.wideImages.count >= 2 {
                do {
                    chartTitles = try ScanOCR.chartTitles(in: native.wideImages, lines: lines,
                                                          geometry: geometry, languages: options.recognitionLanguages)
                } catch {
                    ocrError = error.localizedDescription
                }
            }
            let pageLayout = layout.compose(visuals: visuals + chartTitles, firstPage: index == 0 && front?.front.title == nil,
                                            classifyLocalTitles: usedOCR,
                                            recognizeScannedNotes: scan.map { recognized in
                { rows, starts in ScanFootnotes.extract(from: rows, before: starts, layout: layout, scan: recognized) }
            }, markNativeReferences: usedOCR ? nil : { body, notes in
                FootnoteMark.raiseNativeReferences(in: body, to: notes, geometry: geometry, characters: readCharacters)
            }, headingFont: usedOCR ? nil : { line in
                marks().dominantFont(in: line.bounds)
            }, hasContentsTitle: hasContentsTitle, bylineBand: bylineBand,
               frontTitle: front?.front.title?.regions.first?.bounds,
               columnCharacters: usedOCR ? nil : readRegionCharacters)
            let result = PaperPage(index: index, size: geometry.size,
                                   blocks: (sidebar?.blocks ?? []) + pageLayout.blocks,
                                   usedOCR: usedOCR || !chartTitles.isEmpty, ocrError: ocrError,
                                   margins: pageMargins.isEmpty ? nil : pageMargins, readingBands: pageLayout.bands)
            // Keep native rows until article assembly. By then layout blocks can
            // have absorbed a numbered address into a heading or a footnote.
            // Repair detached glyphs in a separate copy. Altering the main
            // layout here can change reading order and reference numbering.
            var evidence = usedOCR ? [] : initial?.lines ?? layout.lines
            if !recognizeFront, evidence.contains(where: { $0.text.count == 1 && "ˇ¨´˜ˆ¸˘".contains($0.text) }),
               evidence.contains(where: { $0.text.first?.isNumber == true && isAuthorAffiliation($0.text) }) {
                Byline.repairBylineGlyphs(&evidence, size: geometry.size, firstPage: false, characters: readCharacters)
            }
            if !recognizeFront, !usedOCR, let reference = page.pageRef {
                PrintedLigatures.repair(&evidence, on: reference)
            }
            if !recognizeFront {
                AddressColumns.separate(&evidence, width: geometry.size.width, characters: readCharacters)
            }
            return (result, front, evidence)
        }
    }

    private func sampleMargins(at index: Int, options: ParseOptions) -> PageMarginSample? {
        autoreleasepool {
            guard let (page, geometry) = try? sourcePage(at: index) else { return nil }
            let lines = nativeLines(page, geometry: geometry, options: options)
            if lines.marks != nil {
                // RunningLine uses the outer edge of the line box to test the margin.
                let margins = lines.lines.compactMap { RunningLine($0, size: geometry.size) }
                return PageMarginSample(native: lines, margins: Set(margins))
            }
            // Edge selections can truncate a line differently from the full text layer.
            // Read them from the same warmed PDFKit page to preserve the margin keys.
            let height = geometry.size.height * RunningLine.marginFraction
            let top = CGRect(x: 0, y: 0, width: geometry.size.width, height: height)
            let bottom = top.offsetBy(dx: 0, dy: geometry.size.height - height)
            let pageMargins = [top, bottom].flatMap { area in
                let selection = page.selection(for: geometry.pdfRect(area))
                return (selection?.selectionsByLine() ?? []).compactMap { selection -> RunningLine? in
                    guard let text = selection.string,
                          let line = TextLine(text: text, bounds: geometry.upright(selection.bounds(for: page)))
                    else { return nil }
                    return RunningLine(line, size: geometry.size)
                }
            }
            return PageMarginSample(native: lines, margins: Set(pageMargins))
        }
    }

    /// Draws an upright PDF region into a rectangle in a Quartz context (origin at bottom left).
    /// A PDF context can use the same method to retain vector drawing operations.
    public func drawRegion(page index: Int, bounds: CGRect, in destination: CGRect, to context: CGContext) throws {
        try geometry(at: index).draw(region: bounds, in: destination, to: context)
    }

    public func renderRegion(page index: Int, bounds: CGRect, dpi: Double = 216) throws -> CGImage {
        try autoreleasepool {
            try geometry(at: index).render(region: bounds, dpi: dpi)
        }
    }

    func svgFigure(page index: Int, bounds: CGRect) throws -> (data: Data?, rasterDPI: Double) {
        try autoreleasepool {
            let geometry = try geometry(at: index)
            let region = geometry.bounds.intersection(bounds)
            guard bounds.isFiniteRegion, region.isFiniteRegion else { throw PaperError.invalidRegion }
            let figure = SVGFigure(geometry: geometry, region: region)
            let data = figure.encode()
            return (data, Double(figure.rasterDPI))
        }
    }

    /// Exports an upright single-page crop using a PDF graphics context.
    public func pdfRegion(page index: Int, bounds: CGRect) throws -> Data {
        try autoreleasepool {
            let geometry = try geometry(at: index)
            let region = geometry.bounds.intersection(bounds)
            guard bounds.isFiniteRegion, region.isFiniteRegion else { throw PaperError.invalidRegion }
            var mediaBox = CGRect(origin: .zero, size: region.size)
            let output = NSMutableData()
            guard let consumer = CGDataConsumer(data: output as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
                throw PaperError.encodingFailed
            }
            // PDF consumers finalize the page and cross-reference table on close.
            do {
                context.beginPDFPage(nil)
                defer { context.endPDFPage(); context.closePDF() }
                try geometry.draw(region: region, in: mediaBox, to: context)
            }
            guard output.length > 0 else { throw PaperError.encodingFailed }
            return output as Data
        }
    }

    func geometry(at index: Int) throws -> PageGeometry {
        try sourcePage(at: index).geometry
    }

    private func sourcePage(at index: Int) throws -> (page: PDFPage, geometry: PageGeometry) {
        guard (0..<pageCount).contains(index), let page = document.page(at: index) else {
            throw PaperError.invalidPage(index)
        }
        return (page, try PageGeometry(page: page, index: index))
    }

    private func nativeLines(_ page: PDFPage, geometry: PageGeometry, options: ParseOptions) -> NativePageText {
        if options.useDirectText, let simple = PDFTableMarks.simplePage(geometry) {
            return NativePageText(lines: simple.lines, wideImages: [], marks: simple.marks)
        }
        let count = page.numberOfCharacters
        guard count > 0, let selection = page.selection(for: NSRange(location: 0, length: count)) else {
            return NativePageText(lines: [], wideImages: [])
        }
        var wideImages: [CGRect] = []
        let lines: [TextLine] = selection.selectionsByLine().compactMap { selection in
            guard let text = selection.string else { return nil }
            let bounds = geometry.upright(selection.bounds(for: page)).intersection(geometry.bounds)
            // Keep only the placement, never the decoded image, during margin sampling.
            if text.first == "\u{FFFC}", bounds.width > geometry.size.width * 0.5,
               bounds.width > bounds.height * 1.6, bounds.height > geometry.size.height * 0.12,
               bounds.height < geometry.size.height * 0.4, wideImages.count < 5 {
                wideImages.append(bounds)
            }
            return TextLine(text: text, bounds: bounds)
        }
        return NativePageText(lines: lines, wideImages: wideImages)
    }

    private func hasUsableText(_ lines: [TextLine], pageHeight: CGFloat) -> Bool {
        let alphabet = CharacterSet.letters
        var letters = 0
        var replacements = 0
        for line in lines {
            // A printable running header or footer is insufficient evidence of a text layer.
            guard line.bounds.midY > pageHeight * 0.075 && line.bounds.midY < pageHeight * 0.925 else { continue }
            for character in line.text.unicodeScalars {
                if character.value == 0xFFFD { replacements += 1 }
                if alphabet.contains(character) { letters += 1 }
            }
        }
        return letters > 0 && letters >= replacements * 2
    }
}

private struct NativePageText {
    let lines: [TextLine]
    let wideImages: [CGRect]
    var marks: PDFTableMarks?
}

private struct PageMarginSample {
    let native: NativePageText
    let margins: Set<RunningLine>
}

private final class PageWork: @unchecked Sendable {
    // This is a budget for estimated source decode work. Raster analysis draws clips,
    // so the sum of these estimates can be much larger than the process's peak RSS.
    private static let decodeCapacity = 512 * 1024 * 1024
    private let lock = NSCondition()
    private let pendingSamples = DispatchGroup()
    private let pendingAnalysis = DispatchGroup()
    private var analysis: PDFOpaqueMaskAnalysis?
    private let sampleIndices: [Int]
    private var nextSample = 0
    private var marginOccurrences: [RunningLine: Int] = [:]
    private var preparedLines: [Int: NativePageText] = [:]
    private let heavyPages: [Int]
    private let regularPages: [Int]
    private let rasterCharges: [Int]
    private var nextHeavy = 0
    private var nextRegular = 0
    private var takenEarly = Set<Int>()
    private var decodeAvailable = PageWork.decodeCapacity
    private var firstFailure: Int
    private var pages: [Result<PaperDocument.ParsedPage, Error>?]

    init(count: Int, rasterCosts: [Int], preparesAnalysis: Bool) {
        let priority = rasterCosts.indices.filter { rasterCosts[$0] > 0 }.sorted {
            let first = rasterCosts[$0], second = rasterCosts[$1]
            return first == second ? $0 < $1 : first > second
        }
        heavyPages = priority
        regularPages = priority.isEmpty ? Array(0..<count) : rasterCosts.indices.filter { rasterCosts[$0] == 0 }
        // An oversized page can always run once all other heavy pages have finished.
        rasterCharges = priority.isEmpty ? [] : rasterCosts.map { min($0, Self.decodeCapacity) }
        firstFailure = count
        pages = Array(repeating: nil, count: count)
        if count >= 3 {
            let sampleCount = min(8, count - 1)
            sampleIndices = (0..<sampleCount).map { 1 + $0 * (count - 2) / (sampleCount - 1) }
        } else {
            sampleIndices = []
        }
        for _ in sampleIndices { pendingSamples.enter() }
        if preparesAnalysis { pendingAnalysis.enter() }
    }

    func finishAnalysis(_ source: PDFOpaqueMaskAnalysis?) {
        lock.withLock { analysis = source }
        pendingAnalysis.leave()
    }

    func openAnalysis() -> PDFOpaqueMaskAnalysis.Reader? {
        pendingAnalysis.wait()
        let source = lock.withLock { analysis }
        return source?.reader()
    }

    func takeSample() -> Int? {
        lock.withLock {
            guard nextSample < sampleIndices.count else { return nil }
            defer { nextSample += 1 }
            return sampleIndices[nextSample]
        }
    }

    func finishSample(_ result: PageMarginSample?, at index: Int) {
        defer { pendingSamples.leave() }
        guard let result else { return }
        lock.withLock {
            preparedLines[index] = result.native
            for key in result.margins { marginOccurrences[key, default: 0] += 1 }
        }
    }

    func repeatedMargins() -> Set<RunningLine> {
        pendingSamples.wait()
        return lock.withLock { Set(marginOccurrences.compactMap { key, count in count >= 2 ? key : nil }) }
    }

    func reserveWhileSampling() -> Int? {
        guard pendingSamples.wait(timeout: .now()) == .timedOut else { return nil }
        return lock.withLock {
            // Another reader can start the main queue between the wait and lock.
            guard nextRegular == 0, let index = regularPages.reversed().first(where: {
                !sampleIndices.contains($0) && !takenEarly.contains($0)
            }) else { return nil }
            takenEarly.insert(index)
            return index
        }
    }

    func takePage(preferred: inout [Int], warmed: inout (index: Int, lines: NativePageText?)?)
        -> (index: Int, lines: NativePageText?)? {
        lock.withLock {
            while true {
                // Only regular pages qualify. Other readers may already have
                // taken a preferred page from the ordinary queue.
                while let index = preferred.popLast() {
                    if index < firstFailure, let native = preparedLines.removeValue(forKey: index) {
                        takenEarly.insert(index)
                        return (index, native)
                    }
                }
                while nextHeavy < heavyPages.count, heavyPages[nextHeavy] >= firstFailure { nextHeavy += 1 }
                if nextHeavy < heavyPages.count {
                    let index = heavyPages[nextHeavy]
                    let charge = rasterCharges[index]
                    if charge <= decodeAvailable {
                        decodeAvailable -= charge
                        nextHeavy += 1
                        return (index, preparedLines.removeValue(forKey: index))
                    }
                }
                if let ready = warmed, ready.index < firstFailure {
                    warmed = nil
                    return ready
                }
                while nextRegular < regularPages.count, regularPages[nextRegular] < firstFailure {
                    let index = regularPages[nextRegular]
                    nextRegular += 1
                    if takenEarly.remove(index) != nil { continue }
                    return (index, preparedLines.removeValue(forKey: index))
                }
                guard nextHeavy < heavyPages.count else { return nil }
                // Wait once the only remaining work requires budget held by another reader.
                lock.wait()
            }
        }
    }

    func finish(_ result: Result<PaperDocument.ParsedPage, Error>, at index: Int) {
        lock.withLock {
            pages[index] = result
            let released = rasterCharges.isEmpty ? 0 : rasterCharges[index]
            decodeAvailable += released
            // A prioritized page can fail before an earlier source page has started.
            if case .failure = result {
                firstFailure = min(firstFailure, index)
                lock.broadcast()
            } else if released > 0 {
                lock.broadcast()
            }
        }
    }

    func orderedPages() throws -> [PaperDocument.ParsedPage] {
        try lock.withLock {
            try pages.enumerated().map { index, result in
                guard let result else { throw PaperError.invalidPage(index) }
                return try result.get()
            }
        }
    }
}

struct RunningLine: Hashable, Sendable {
    static let marginFraction: CGFloat = 0.09
    private let text: String
    private let row: Int
    private let bottom: Bool

    init?(_ line: TextLine, size: CGSize) {
        let isBottom = line.bounds.midY > size.height / 2
        // The inward edge of a PDFKit line box can extend into nearby formula fragments.
        let distance = isBottom ? size.height - line.bounds.maxY : line.bounds.minY
        let offset = distance / size.height
        guard offset <= Self.marginFraction,
              line.text.filter(\.isLetter).count >= 3 else { return nil }
        // A varying page number at the edge can share a line with the running title.
        let normalized = line.text.lowercased()
            .replacingOccurrences(of: #"^\d+\s+|\s+\d+$"#, with: "", options: .regularExpression)
        text = normalized
        row = Int((offset * 100).rounded())
        bottom = isBottom
    }
}

struct PageGeometry {
    let page: CGPDFPage
    let size: CGSize
    let pdfToQuartz: CGAffineTransform

    init(page: PDFPage, index: Int) throws {
        guard let reference = page.pageRef else { throw PaperError.invalidPage(index) }
        try self.init(reference: reference, index: index)
    }

    init(reference: CGPDFPage, index: Int) throws {
        let crop = reference.getBoxRect(.cropBox).intersection(reference.getBoxRect(.mediaBox))
        guard crop.isFiniteRegion else { throw PaperError.invalidPage(index) }
        let quarterTurn = reference.rotationAngle % 180 != 0
        self.size = quarterTurn ? CGSize(width: crop.height, height: crop.width) : crop.size
        self.page = reference
        self.pdfToQuartz = reference.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                       rotate: 0, preserveAspectRatio: true)
    }

    var bounds: CGRect { CGRect(origin: .zero, size: size) }

    func upright(_ pdfRect: CGRect) -> CGRect {
        let rect = pdfRect.applying(pdfToQuartz)
        return CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    func pdfRect(_ uprightRect: CGRect) -> CGRect {
        let quartz = CGRect(x: uprightRect.minX, y: size.height - uprightRect.maxY,
                            width: uprightRect.width, height: uprightRect.height)
        return quartz.applying(pdfToQuartz.inverted())
    }

    func draw(region: CGRect, in destination: CGRect, to context: CGContext) throws {
        guard region.isFiniteRegion, destination.isFiniteRegion else { throw PaperError.invalidRegion }
        let clipped = bounds.intersection(region)
        guard clipped.isFiniteRegion else { throw PaperError.invalidRegion }
        let scale = min(destination.width / clipped.width, destination.height / clipped.height)
        guard scale.isFinite, scale > 0 else { throw PaperError.invalidRegion }
        paint(clipped: clipped, scale: scale, in: destination, to: context)
    }

    func paintPage(in canvas: CGRect, to context: CGContext) {
        let scale = min(canvas.width / size.width, canvas.height / size.height)
        paint(clipped: bounds, scale: scale, in: canvas, to: context)
    }

    private func paint(clipped: CGRect, scale: CGFloat, in destination: CGRect, to context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: destination)
        context.translateBy(x: destination.midX - clipped.midX * scale,
                            y: destination.midY - (size.height - clipped.midY) * scale)
        context.scaleBy(x: scale, y: scale)
        context.clip(to: CGRect(x: clipped.minX, y: size.height - clipped.maxY,
                                width: clipped.width, height: clipped.height))
        context.concatenate(pdfToQuartz)
        context.drawPDFPage(page)
    }

    func render(region: CGRect, dpi: Double, grayscale: Bool = false) throws -> CGImage {
        let context = try bitmap(region: region, dpi: dpi, grayscale: grayscale)
        guard let image = context.makeImage() else { throw PaperError.renderingFailed }
        return image
    }

    func bitmap(region: CGRect, dpi: Double, grayscale: Bool,
                tileSize: (width: Int, height: Int)? = nil, drawPage: Bool = true) throws -> CGContext {
        guard region.isFiniteRegion, dpi.isFinite, dpi > 0 else { throw PaperError.invalidRegion }
        let clipped = bounds.intersection(region)
        guard clipped.isFiniteRegion else { throw PaperError.invalidRegion }
        let scale = min(dpi / 72, 8192 / max(clipped.width, clipped.height),
                        sqrt(12_000_000 / clipped.width / clipped.height))
        let width = max(1, Int(ceil(clipped.width * scale)))
        let height = max(1, Int(ceil(clipped.height * scale)))
        let space = grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let format: CGImageAlphaInfo = grayscale ? .none : .noneSkipLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: format.rawValue) else {
            throw PaperError.renderingFailed
        }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(canvas)
        guard drawPage else { return context }
        if let tileSize {
            // Clip in bitmap pixels and use the same page transform in every tile.
            for y in stride(from: 0, to: height, by: tileSize.height) {
                for x in stride(from: 0, to: width, by: tileSize.width) {
                    try autoreleasepool {
                        context.saveGState()
                        defer { context.restoreGState() }
                        context.clip(to: CGRect(x: x, y: y, width: min(width - x, tileSize.width),
                                                height: min(height - y, tileSize.height)))
                        try draw(region: clipped, in: canvas, to: context)
                    }
                }
            }
        } else {
            try draw(region: clipped, in: canvas, to: context)
        }
        return context
    }
}

extension CGRect {
    var isFiniteRegion: Bool {
        !isNull && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite && width > 0 && height > 0
    }
}

func pngData(_ image: CGImage, properties: CFDictionary? = nil) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw PaperError.encodingFailed }
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination) else { throw PaperError.encodingFailed }
    return data as Data
}
