import CoreGraphics
import Dispatch
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct PaperBlock: Encodable {
    public enum Kind: String, Encodable {
        case heading, paragraph, figure, table, equation, algorithm, footnote
        case byline, affiliation, sidebar
        /// The original scan to display when OCR cannot read this page.
        case scannedPage
    }

    public let kind: Kind
    /// Coordinates in the upright, visible page, in points from the top left.
    public let bounds: CGRect
    public let text: String?
    public let headingLevel: Int?
    public let captionBounds: CGRect?
    public let tableRows: [[String]]?
    public let note: String?
    public let noteBounds: CGRect?
    public let equationNumbers: [PaperEquationNumber]?
    public let algorithmLines: [PaperAlgorithmLine]?
    public let table: PaperTable?
    public let footnoteMarker: String?
    let endsInSoftHyphen: Bool
    let startsArticle: Bool
    let sourceLines: [TextLine]?

    private enum CodingKeys: String, CodingKey {
        case kind, bounds, text, headingLevel, captionBounds, tableRows, note, noteBounds
        case equationNumbers, algorithmLines, table, footnoteMarker
    }

    init(_ kind: Kind, bounds: CGRect, text: String? = nil,
         headingLevel: Int? = nil, captionBounds: CGRect? = nil, tableRows: [[String]]? = nil,
         note: String? = nil, noteBounds: CGRect? = nil, endsInSoftHyphen: Bool = false,
         equationNumbers: [PaperEquationNumber]? = nil, algorithmLines: [PaperAlgorithmLine]? = nil,
         table: PaperTable? = nil, footnoteMarker: String? = nil, startsArticle: Bool = false,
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
        self.footnoteMarker = footnoteMarker
        self.startsArticle = startsArticle
        self.sourceLines = sourceLines
    }
}

public struct PaperMargin: Encodable {
    public enum Kind: String, Encodable {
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

    public init(useOCR: Bool = true, detectVisuals: Bool = true, recognitionLanguages: [String] = [],
                maxConcurrentPages: Int? = nil) {
        self.useOCR = useOCR
        self.detectVisuals = detectVisuals
        self.recognitionLanguages = recognitionLanguages
        self.maxConcurrentPages = maxConcurrentPages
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
        try readPage(at: index, options: options, margins: [], recognizeFront: false).page
    }

    typealias ParsedPage = (page: PaperPage, frontMatter: FrontMatterExtraction?, lines: [TextLine])

    func readArticlePages(options: ParseOptions, metadata: PaperPDFMetadata?) throws -> [ParsedPage] {
        let margins = runningMatter()
        let count = pageCount
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        let automatic = min(4, max(1, count / 4))
        let workers = max(1, min(options.maxConcurrentPages ?? automatic, count, cpus))
        let frontMetadata = (title: metadata?.title, author: metadata?.author)
        let read: @Sendable (PaperDocument, Int) throws -> ParsedPage = { reader, index in
            try reader.readPage(at: index, options: options, margins: margins, recognizeFront: index == 0,
                                frontMetadata: frontMetadata)
        }
        guard workers > 1 else { return try (0..<count).map { try read(self, $0) } }

        let work = PageWork(count: count)
        let readAvailable: @Sendable (PaperDocument) -> Void = { reader in
            while let index = work.takePage() {
                work.finish(Result { try read(reader, index) }, at: index)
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
        readAvailable(self)
        group.wait()
        return try work.orderedPages()
    }

    func readPage(at index: Int, options: ParseOptions, margins: Set<RunningLine>, recognizeFront: Bool,
                  frontMetadata: (title: String?, author: String?) = (nil, nil)) throws -> ParsedPage {
        try autoreleasepool {
            guard (0..<pageCount).contains(index), let page = document.page(at: index) else {
                throw PaperError.invalidPage(index)
            }
            let geometry = try PageGeometry(page: page, index: index)
            var lines = nativeLines(page, geometry: geometry)
            lines = PageLayout.recoverSpanningFragment(in: lines, size: geometry.size) {
                guard let data = try? pdfRegion(page: index, bounds: geometry.bounds),
                      let redrawn = PDFDocument(data: data), let native = redrawn.page(at: 0),
                      let upright = try? PageGeometry(page: native, index: 0) else { return [] }
                return nativeLines(native, geometry: upright)
            }
            var scan: ScanOCR.Page?
            var usedOCR = false
            var ocrError: String?
            if options.useOCR && !hasUsableText(lines, pageHeight: geometry.size.height) {
                do {
                    let recognized = try ScanOCR.recognize(geometry, languages: options.recognitionLanguages)
                    if !recognized.rows.isEmpty {
                        scan = recognized
                        lines = recognized.rows.map(\.line)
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
            let visuals = options.detectVisuals ? try layout.findVisuals(
                geometry: geometry, cellText: usedOCR ? nil : { page.selection(for: geometry.pdfRect($0))?.string },
                characters: usedOCR ? nil : readCharacters
            ) : []
            let pageLayout = layout.compose(visuals: visuals, firstPage: index == 0 && front?.front.title == nil,
                                            classifyLocalTitles: usedOCR,
                                            recognizeScannedNotes: scan.map { recognized in
                { rows, starts in ScanFootnotes.extract(from: rows, before: starts, layout: layout, scan: recognized) }
            }, markNativeReferences: usedOCR ? nil : { body, notes in
                FootnoteMark.raiseNativeReferences(in: body, to: notes, geometry: geometry, characters: readCharacters)
            })
            let result = PaperPage(index: index, size: geometry.size,
                                   blocks: (sidebar?.blocks ?? []) + pageLayout.blocks,
                                   usedOCR: usedOCR, ocrError: ocrError,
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

    func runningMatter() -> Set<RunningLine> {
        guard pageCount >= 3 else { return [] }
        let count = min(8, pageCount - 1)
        var occurrences: [RunningLine: Int] = [:]
        for offset in 0..<count {
            autoreleasepool {
                let index = 1 + offset * (pageCount - 2) / (count - 1)
                guard let page = document.page(at: index), let geometry = try? PageGeometry(page: page, index: index)
                else { return }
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
                for key in Set(pageMargins) { occurrences[key, default: 0] += 1 }
            }
        }
        return Set(occurrences.compactMap { key, count in count >= 2 ? key : nil })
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
        guard (0..<pageCount).contains(index), let page = document.page(at: index) else {
            throw PaperError.invalidPage(index)
        }
        return try PageGeometry(page: page, index: index)
    }

    private func nativeLines(_ page: PDFPage, geometry: PageGeometry) -> [TextLine] {
        let count = page.numberOfCharacters
        guard count > 0, let selection = page.selection(for: NSRange(location: 0, length: count)) else {
            return []
        }
        return selection.selectionsByLine().compactMap { selection in
            guard let text = selection.string else { return nil }
            let bounds = geometry.upright(selection.bounds(for: page)).intersection(geometry.bounds)
            return TextLine(text: text, bounds: bounds)
        }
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

private final class PageWork: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    private var pages: [Result<PaperDocument.ParsedPage, Error>?]

    init(count: Int) { pages = Array(repeating: nil, count: count) }

    func takePage() -> Int? {
        lock.withLock {
            guard next < pages.count else { return nil }
            defer { next += 1 }
            return next
        }
    }

    func finish(_ result: Result<PaperDocument.ParsedPage, Error>, at index: Int) {
        lock.withLock {
            pages[index] = result
            // Pages before a failure have already been assigned. Let those finish first.
            if case .failure = result { next = pages.count }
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
                tileSize: (width: Int, height: Int)? = nil) throws -> CGContext {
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
