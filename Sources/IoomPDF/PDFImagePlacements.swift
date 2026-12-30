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

    private struct Graphics {
        var visible: CGRect
        var transform = CGAffineTransform.identity
        var simple = true
    }

    // Keep only conservative bounds. A path with curves or other non-rectangle
    // segments must not hide a visible image just because it also contains a re.
    private struct Path {
        var rectangles = CGRect.null
        var hasOtherSegments = false
        var clip = false
    }

    private let geometry: PageGeometry
    private let minimumPixels: CGFloat
    private var graphics: Graphics
    private var stack: [Graphics] = []
    private var path = Path()
    private var forms: Set<CGPDFStreamRef> = []
    private var images: [Placement] = []
    private var complete = true
    private var hasInlineImages = false

    private init(geometry: PageGeometry, minimumPixels: CGFloat) {
        self.minimumPixels = minimumPixels
        self.geometry = geometry
        graphics = Graphics(visible: geometry.bounds)
    }

    static func largeImages(on geometry: PageGeometry) -> [CGRect] {
        placements(on: geometry).map(\.bounds)
    }

    /// A page-size scan can justify extra preview pixels. A small inset or logo cannot.
    static func scanDPI(on geometry: PageGeometry) -> CGFloat {
        let pageArea = geometry.size.width * geometry.size.height
        // A low-resolution scan still needs a preview. Keep the large-image
        // threshold for tile and mask planning elsewhere.
        let largest = placements(on: geometry, minimumPixels: 1).max {
            $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
        }
        guard let largest, largest.bounds.width * largest.bounds.height >= pageArea / 2 else { return 0 }
        return imageDPI(largest.dictionary, at: largest.transform)
    }

    static func imageDPI(_ dictionary: CGPDFDictionaryRef, at transform: CGAffineTransform) -> CGFloat {
        guard let width = pdfNumber(dictionary, "Width"), let height = pdfNumber(dictionary, "Height"),
              width > 0, height > 0 else { return 0 }
        // Use the spacing between pixel columns and rows, even under shear.
        // A clip changes the visible extent but never the sampling density.
        let area = abs(transform.a * transform.d - transform.b * transform.c)
        guard area > 0 else { return 0 }
        let dpi = 72 * max(width * hypot(transform.c, transform.d),
                           height * hypot(transform.a, transform.b)) / area
        return dpi.isFinite ? dpi : 0
    }

    static func placements(on geometry: PageGeometry, allowInlineImages: Bool = true,
                           minimumPixels: CGFloat = 1_000_000) -> [Placement] {
        let placements = PDFImagePlacements(geometry: geometry, minimumPixels: minimumPixels)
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
            context.stack.append(context.graphics)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let context = PDFImagePlacements.context(info)
            guard let saved = context.stack.popLast() else { context.complete = false; return }
            context.graphics = saved
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let context = PDFImagePlacements.context(info)
            guard let matrix = pdfPopMatrix(scanner) else { context.complete = false; return }
            context.graphics.transform = matrix.concatenating(context.graphics.transform)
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
            PDFImagePlacements.context(info).graphics.simple = false
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            let context = PDFImagePlacements.context(info)
            guard !context.path.hasOtherSegments,
                  let h = pdfPopNumber(scanner), let w = pdfPopNumber(scanner),
                  let y = pdfPopNumber(scanner), let x = pdfPopNumber(scanner) else {
                context.path.hasOtherSegments = true
                return
            }
            let rect = CGRect(x: x, y: y, width: w, height: h).standardized
            context.path.rectangles = context.path.rectangles.union(rect.applying(context.graphics.transform))
        }
        for op in ["m", "l", "c", "v", "y"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                PDFImagePlacements.context(info).path.hasOtherSegments = true
            }
        }
        for op in ["W", "W*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                let context = PDFImagePlacements.context(info)
                context.graphics.simple = false
                context.path.clip = true
            }
        }
        for op in ["n", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                let context = PDFImagePlacements.context(info)
                if context.path.clip, !context.path.hasOtherSegments, !context.path.rectangles.isNull {
                    let clip = context.geometry.upright(context.path.rectangles)
                    context.graphics.visible = context.graphics.visible.intersection(clip)
                }
                context.path = Path()
            }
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
        guard complete, graphics.visible.isFiniteRegion, let name = pdfPopName(scanner),
              let resource = pdfResource(scanner, "XObject", name) else { return }
        var reference: CGPDFStreamRef?
        guard CGPDFObjectGetValue(resource, .stream, &reference), let stream = reference,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return }
        switch pdfName(dictionary, "Subtype") {
        case "Image":
            guard let width = pdfNumber(dictionary, "Width"), let height = pdfNumber(dictionary, "Height"),
                  width > 0, height > 0, width * height >= minimumPixels else { return }
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            let image = geometry.upright(unit.applying(graphics.transform)).intersection(graphics.visible)
            guard image.isFiniteRegion else { return }
            guard images.count < 256 else { complete = false; return }
            images.append(Placement(bounds: image, transform: graphics.transform.concatenating(geometry.pdfToQuartz),
                                    dictionary: dictionary, canReuseSamples: forms.isEmpty && graphics.simple))
        case "Form":
            scanForm(stream, dictionary: dictionary, parent: CGPDFScannerGetContentStream(scanner))
        default: break
        }
    }

    private func scanForm(_ stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef,
                          parent: CGPDFContentStreamRef) {
        guard forms.count < 16, forms.insert(stream).inserted else { complete = false; return }
        let saved = (graphics, stack, path)
        defer {
            (graphics, stack, path) = saved
            forms.remove(stream)
        }
        stack = []
        path = Path()
        if let matrix = pdfArray(dictionary, "Matrix").flatMap({ pdfNumbers($0) }), matrix.count == 6 {
            let local = CGAffineTransform(a: matrix[0], b: matrix[1], c: matrix[2], d: matrix[3],
                                          tx: matrix[4], ty: matrix[5])
            graphics.transform = local.concatenating(graphics.transform)
        }
        if let box = pdfArray(dictionary, "BBox").flatMap({ pdfNumbers($0) }), box.count == 4 {
            let bounds = CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1])
            let clip = geometry.upright(bounds.standardized.applying(graphics.transform))
            graphics.visible = graphics.visible.intersection(clip)
            guard graphics.visible.isFiniteRegion else { return }
        }
        let content = CGPDFContentStreamCreateWithStream(stream, pdfDictionary(dictionary, "Resources") ?? dictionary,
                                                        parent)
        defer { CGPDFContentStreamRelease(content) }
        scan(content)
    }
}
