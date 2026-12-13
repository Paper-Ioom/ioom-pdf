import CoreGraphics

/// Collects the placement of large image XObjects without reading their pixels.
/// These bounds are hints for which parts of the original page to draw first.
final class PDFImagePlacements {
    struct Placement {
        let bounds: CGRect
        let transform: CGAffineTransform
        let dictionary: CGPDFDictionaryRef
        let canReuseSamples: Bool
    }

    private let geometry: PageGeometry
    private var transform = CGAffineTransform.identity
    private var simpleGraphics = true
    private var stack: [(CGAffineTransform, Bool)] = []
    private var forms: Set<CGPDFStreamRef> = []
    private var images: [Placement] = []
    private var complete = true
    private var hasInlineImages = false

    private init(geometry: PageGeometry) {
        self.geometry = geometry
    }

    static func largeImages(on geometry: PageGeometry) -> [CGRect] {
        placements(on: geometry).map(\.bounds)
    }

    static func placements(on geometry: PageGeometry, allowInlineImages: Bool = true) -> [Placement] {
        let placements = PDFImagePlacements(geometry: geometry)
        let content = CGPDFContentStreamCreateWithPage(geometry.page)
        defer { CGPDFContentStreamRelease(content) }
        placements.scan(content)
        return placements.complete && (allowInlineImages || !placements.hasInlineImages) ? placements.images : []
    }

    private static let operators: CGPDFOperatorTableRef? = {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let context = PDFImagePlacements.context(info)
            guard context.stack.count < 128 else { context.complete = false; return }
            context.stack.append((context.transform, context.simpleGraphics))
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let context = PDFImagePlacements.context(info)
            guard let saved = context.stack.popLast() else { context.complete = false; return }
            (context.transform, context.simpleGraphics) = saved
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let context = PDFImagePlacements.context(info)
            guard let matrix = pdfPopMatrix(scanner) else { context.complete = false; return }
            context.transform = matrix.concatenating(context.transform)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            PDFImagePlacements.context(info).drawObject(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "BI") { _, info in
            PDFImagePlacements.context(info).hasInlineImages = true
        }
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in
            PDFImagePlacements.context(info).hasInlineImages = true
        }
        CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
            _ = pdfPopName(scanner)
            PDFImagePlacements.context(info).simpleGraphics = false
        }
        CGPDFOperatorTableSetCallback(table, "W") { _, info in
            PDFImagePlacements.context(info).simpleGraphics = false
        }
        CGPDFOperatorTableSetCallback(table, "W*") { _, info in
            PDFImagePlacements.context(info).simpleGraphics = false
        }
        return table
    }()

    private static func context(_ info: UnsafeMutableRawPointer?) -> PDFImagePlacements {
        Unmanaged<PDFImagePlacements>.fromOpaque(info!).takeUnretainedValue()
    }

    private func scan(_ content: CGPDFContentStreamRef) {
        guard let operators = Self.operators else { complete = false; return }
        let scanner = CGPDFScannerCreate(content, operators, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        if !CGPDFScannerScan(scanner) { complete = false }
    }

    private func drawObject(_ scanner: CGPDFScannerRef) {
        guard complete, let name = pdfPopName(scanner),
              let resource = pdfResource(scanner, "XObject", name) else { return }
        var reference: CGPDFStreamRef?
        guard CGPDFObjectGetValue(resource, .stream, &reference), let stream = reference,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return }
        switch pdfName(dictionary, "Subtype") {
        case "Image":
            guard let width = pdfNumber(dictionary, "Width"), let height = pdfNumber(dictionary, "Height"),
                  width > 0, height > 0, width * height >= 1_000_000 else { return }
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            let image = geometry.upright(unit.applying(transform)).intersection(geometry.bounds)
            guard image.isFiniteRegion else { return }
            guard images.count < 256 else { complete = false; return }
            images.append(Placement(bounds: image, transform: transform.concatenating(geometry.pdfToQuartz),
                                    dictionary: dictionary, canReuseSamples: forms.isEmpty && simpleGraphics))
        case "Form":
            scanForm(stream, dictionary: dictionary, parent: CGPDFScannerGetContentStream(scanner))
        default: break
        }
    }

    private func scanForm(_ stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef,
                          parent: CGPDFContentStreamRef) {
        guard forms.count < 16, forms.insert(stream).inserted else { complete = false; return }
        let saved = (transform, simpleGraphics, stack)
        defer {
            (transform, simpleGraphics, stack) = saved
            forms.remove(stream)
        }
        stack = []
        if let matrix = pdfArray(dictionary, "Matrix").flatMap({ pdfNumbers($0) }), matrix.count == 6 {
            transform = CGAffineTransform(a: matrix[0], b: matrix[1], c: matrix[2], d: matrix[3],
                                          tx: matrix[4], ty: matrix[5]).concatenating(transform)
        }
        let content = CGPDFContentStreamCreateWithStream(stream, pdfDictionary(dictionary, "Resources") ?? dictionary,
                                                        parent)
        defer { CGPDFContentStreamRelease(content) }
        scan(content)
    }
}
