import CoreGraphics
import Foundation

/// Translates the drawing commands that touch a figure into a self-contained SVG.
/// An unsupported visible operation invalidates the preview so callers can render the full crop in Quartz.
final class SVGFigure {
    private let page: CGPDFPage
    private let viewport: CGRect
    private var graphics: Graphics
    private var stack: [Graphics] = []
    private var path = CGMutablePath()
    private var pendingClip: Bool?
    private var text = TextPosition()
    private var fonts: [CGPDFDictionaryRef: PDFPreviewFont] = [:]
    private var colorSpaces: [CGPDFArrayRef: CGColorSpace] = [:]
    private var streams: Set<CGPDFStreamRef> = []
    private var imageIDs: [CGPDFStreamRef: Int] = [:]
    private var definitions: [String] = []
    private var body: [String] = []
    private var openClips: [Int] = []
    private(set) var rasterDPI: CGFloat = 0
    private(set) var unsupportedOperation: String?

    private struct Graphics {
        var matrix: CGAffineTransform
        var visible: CGRect
        var clips: [Int] = []
        var fill: String? = "#000"
        var stroke: String? = "#000"
        var fillSpace: CGColorSpace? = PDFColorSpace.gray
        var strokeSpace: CGColorSpace? = PDFColorSpace.gray
        var fillAlpha: CGFloat = 1
        var strokeAlpha: CGFloat = 1
        var width: CGFloat = 1
        var cap = 0
        var join = 0
        var miter: CGFloat = 10
        var dash: [CGFloat] = []
        var dashPhase: CGFloat = 0
        var font: CGPDFDictionaryRef?
        var fontSize: CGFloat = 0
        var textScale: CGFloat = 1
        var leading: CGFloat = 0
        var characterSpace: CGFloat = 0
        var wordSpace: CGFloat = 0
        var rise: CGFloat = 0
        var textMode = 0
        var regularBlend = true
        var regularMask = true
        var overprint = false
    }

    private struct TextPosition {
        var line = CGAffineTransform.identity
        var offset: CGFloat = 0
    }

    private struct Paint: OptionSet {
        let rawValue: Int
        static let fill = Self(rawValue: 1)
        static let stroke = Self(rawValue: 2)
    }

    init(geometry: PageGeometry, region: CGRect) {
        page = geometry.page
        viewport = CGRect(origin: .zero, size: region.size)
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -region.minX,
                                     ty: geometry.size.height - region.minY)
        graphics = Graphics(matrix: geometry.pdfToQuartz.concatenating(flip), visible: viewport)
    }

    func encode() -> Data? {
        let content = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(content) }
        scan(content)
        guard unsupportedOperation == nil, !body.isEmpty else { return nil }
        let w = number(viewport.width)
        let h = number(viewport.height)
        let head = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="\(w)" height="\(h)" viewBox="0 0 \(w) \(h)" overflow="hidden">
        <rect width="\(w)" height="\(h)" fill="white"/>
        """
        var svg = head + "\n"
        if !definitions.isEmpty { svg += "<defs>\n" + definitions.joined(separator: "\n") + "\n</defs>\n" }
        svg += body.joined(separator: "\n") + "\n"
        svg += String(repeating: "</g>\n", count: openClips.count) + "</svg>\n"
        return Data(svg.utf8)
    }

    private func scan(_ content: CGPDFContentStreamRef) {
        guard let operators = Self.operators else { unsupportedOperation = "operator table"; return }
        let scanner = CGPDFScannerCreate(content, operators, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        if !CGPDFScannerScan(scanner) { unsupportedOperation = "content stream" }
    }

    private func scan(_ child: CGPDFStreamRef, resources: CGPDFDictionaryRef, parent: CGPDFContentStreamRef,
                      matrix: CGAffineTransform, box: CGRect? = nil) {
        guard streams.count < 16, streams.insert(child).inserted else { unsupportedOperation = "recursive form"; return }
        let saved = (graphics, stack, path, pendingClip, text)
        defer {
            (graphics, stack, path, pendingClip, text) = saved
            streams.remove(child)
        }
        graphics.matrix = matrix
        stack = []
        path = CGMutablePath()
        pendingClip = nil
        text = TextPosition()
        if let box {
            let boundary = CGPath(rect: box, transform: &graphics.matrix)
            clip(boundary, evenOdd: false)
            guard graphics.visible.isFiniteRegion else { return }
        }
        let content = CGPDFContentStreamCreateWithStream(child, resources, parent)
        defer { CGPDFContentStreamRelease(content) }
        scan(content)
    }

    private static func current(_ info: UnsafeMutableRawPointer?) -> SVGFigure {
        Unmanaged<SVGFigure>.fromOpaque(info!).takeUnretainedValue()
    }

    private static let operators: CGPDFOperatorTableRef? = {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        let callbacks: [(String, CGPDFOperatorCallback)] = [
            ("q", { _, i in let s = current(i); s.stack.append(s.graphics) }),
            ("Q", { _, i in let s = current(i); if let saved = s.stack.popLast() { s.graphics = saved } }),
            ("cm", { r, i in
                let s = current(i)
                if let m = pdfPopMatrix(r) { s.graphics.matrix = m.concatenating(s.graphics.matrix) }
            }),
            ("m", { r, i in current(i).movePath(r, start: true) }),
            ("l", { r, i in current(i).movePath(r, start: false) }),
            ("c", { r, i in current(i).curve(r, mode: 0) }),
            ("v", { r, i in current(i).curve(r, mode: 1) }),
            ("y", { r, i in current(i).curve(r, mode: 2) }),
            ("h", { _, i in current(i).path.closeSubpath() }),
            ("re", { r, i in current(i).rectangle(r) }),
            ("W", { _, i in current(i).pendingClip = false }),
            ("W*", { _, i in current(i).pendingClip = true }),
            ("n", { _, i in current(i).finish([]) }),
            ("S", { _, i in current(i).finish(.stroke) }),
            ("s", { _, i in current(i).finish(.stroke, close: true) }),
            ("f", { _, i in current(i).finish(.fill) }),
            ("F", { _, i in current(i).finish(.fill) }),
            ("f*", { _, i in current(i).finish(.fill, evenOdd: true) }),
            ("B", { _, i in current(i).finish([.fill, .stroke]) }),
            ("B*", { _, i in current(i).finish([.fill, .stroke], evenOdd: true) }),
            ("b", { _, i in current(i).finish([.fill, .stroke], close: true) }),
            ("b*", { _, i in current(i).finish([.fill, .stroke], evenOdd: true, close: true) }),
            ("w", { r, i in current(i).setNumber(r, \.width) }),
            ("J", { r, i in if let value = pdfPopNumber(r), (0...2).contains(value) { current(i).graphics.cap = Int(value) } }),
            ("j", { r, i in if let value = pdfPopNumber(r), (0...2).contains(value) { current(i).graphics.join = Int(value) } }),
            ("M", { r, i in current(i).setNumber(r, \.miter) }),
            ("d", { r, i in current(i).dash(r) }),
            ("g", { r, i in current(i).color(r, stroke: false, device: PDFColorSpace.gray) }),
            ("G", { r, i in current(i).color(r, stroke: true, device: PDFColorSpace.gray) }),
            ("rg", { r, i in current(i).color(r, stroke: false, device: PDFColorSpace.rgb) }),
            ("RG", { r, i in current(i).color(r, stroke: true, device: PDFColorSpace.rgb) }),
            ("k", { r, i in current(i).color(r, stroke: false, device: PDFColorSpace.cmyk) }),
            ("K", { r, i in current(i).color(r, stroke: true, device: PDFColorSpace.cmyk) }),
            ("cs", { r, i in current(i).colorSpace(r, stroke: false) }),
            ("CS", { r, i in current(i).colorSpace(r, stroke: true) }),
            ("sc", { r, i in current(i).color(r, stroke: false) }),
            ("SC", { r, i in current(i).color(r, stroke: true) }),
            ("scn", { r, i in current(i).color(r, stroke: false) }),
            ("SCN", { r, i in current(i).color(r, stroke: true) }),
            ("gs", { r, i in current(i).extendedState(r) }),
            ("Do", { r, i in current(i).drawObject(r) }),
            ("sh", { _, i in current(i).unsupported("shading") }),
            ("BI", { _, i in current(i).unsupported("inline image") }),
            ("EI", { _, i in current(i).unsupported("inline image") }),
            ("BT", { _, i in current(i).text = TextPosition() }),
            ("Tm", { r, i in
                if let line = pdfPopMatrix(r) { current(i).text = TextPosition(line: line) }
            }),
            ("Td", { r, i in current(i).moveLine(r, leading: false) }),
            ("TD", { r, i in current(i).moveLine(r, leading: true) }),
            ("T*", { _, i in current(i).nextLine() }),
            ("Tf", { r, i in current(i).selectFont(r) }),
            ("Tz", { r, i in if let scale = pdfPopNumber(r) { current(i).graphics.textScale = scale / 100 } }),
            ("TL", { r, i in current(i).setNumber(r, \.leading) }),
            ("Tc", { r, i in current(i).setNumber(r, \.characterSpace) }),
            ("Tw", { r, i in current(i).setNumber(r, \.wordSpace) }),
            ("Ts", { r, i in current(i).setNumber(r, \.rise) }),
            ("Tr", { r, i in
                if let mode = pdfPopNumber(r), (0...7).contains(mode) { current(i).graphics.textMode = Int(mode) }
            }),
            ("Tj", { r, i in current(i).showString(r) }),
            ("TJ", { r, i in current(i).showArray(r) }),
            ("'", { r, i in current(i).showString(r, onNextLine: true) }),
            ("\"", { r, i in current(i).showString(r, onNextLine: true, spacing: true) }),
            ("BDC", { r, i in current(i).markedContent(r) })
        ]
        for (name, callback) in callbacks { CGPDFOperatorTableSetCallback(table, name, callback) }
        return table
    }()

    private func unsupported(_ operation: String) {
        if graphics.visible.isFiniteRegion, unsupportedOperation == nil { unsupportedOperation = operation }
    }

    private func setNumber(_ scanner: CGPDFScannerRef, _ field: WritableKeyPath<Graphics, CGFloat>) {
        if let value = pdfPopNumber(scanner) { graphics[keyPath: field] = value }
    }

    private func markedContent(_ scanner: CGPDFScannerRef) {
        var properties: CGPDFObjectRef?
        if CGPDFScannerPopObject(scanner, &properties), let tag = pdfPopName(scanner), String(cString: tag) == "OC" {
            unsupported("optional content")
        }
    }

    private func movePath(_ scanner: CGPDFScannerRef, start: Bool) {
        guard let point = point(scanner) else { return }
        if start { path.move(to: point) } else { path.addLine(to: point) }
    }

    private func point(_ scanner: CGPDFScannerRef) -> CGPoint? {
        guard let y = pdfPopNumber(scanner), let x = pdfPopNumber(scanner) else { return nil }
        return CGPoint(x: x, y: y).applying(graphics.matrix)
    }

    private func curve(_ scanner: CGPDFScannerRef, mode: Int) {
        guard let end = point(scanner), let middle = point(scanner) else { return }
        let first = mode == 0 ? point(scanner) : (mode == 1 ? path.currentPoint : middle)
        guard let first else { return }
        path.addCurve(to: end, control1: first, control2: mode == 2 ? end : middle)
    }

    private func rectangle(_ scanner: CGPDFScannerRef) {
        guard let h = pdfPopNumber(scanner), let w = pdfPopNumber(scanner),
              let y = pdfPopNumber(scanner), let x = pdfPopNumber(scanner) else { return }
        let corners = [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y),
                       CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)]
        path.move(to: corners[0], transform: graphics.matrix)
        for corner in corners.dropFirst() { path.addLine(to: corner, transform: graphics.matrix) }
        path.closeSubpath()
    }

    private func finish(_ paint: Paint, evenOdd: Bool = false, close: Bool = false) {
        if close { path.closeSubpath() }
        draw(path, paint: paint, evenOdd: evenOdd)
        if let pendingClip { clip(path, evenOdd: pendingClip) }
        path = CGMutablePath()
        pendingClip = nil
    }

    private func clip(_ shape: CGPath, evenOdd: Bool) {
        graphics.visible = graphics.visible.intersection(shape.boundingBoxOfPath)
        guard graphics.visible.isFiniteRegion else { return }
        let id = definitions.count
        let rule = evenOdd ? "evenodd" : "nonzero"
        definitions.append("<clipPath id=\"s\(id)\"><path d=\"\(pathData(shape))\" clip-rule=\"\(rule)\"/></clipPath>")
        graphics.clips.append(id)
    }

    private func draw(_ shape: CGPath, paint: Paint, evenOdd: Bool = false) {
        guard unsupportedOperation == nil, !shape.isEmpty, !paint.isEmpty else { return }
        let wantsFill = paint.contains(.fill)
        let wantsStroke = paint.contains(.stroke)
        let transform = graphics.matrix
        let width = max(0, graphics.width)
        let stretch = hypot(hypot(transform.a, transform.b), hypot(transform.c, transform.d))
        let margin = wantsStroke ? max(0.5, width / 2 * stretch * max(2, graphics.join == 0 ? graphics.miter : 1)) : 0
        guard graphics.visible.intersects(shape.boundingBoxOfPath.insetBy(dx: -margin, dy: -margin)) else { return }
        guard canPaint, !wantsFill || graphics.fill != nil, !wantsStroke || graphics.stroke != nil else {
            unsupported("path paint")
            return
        }
        let fill = wantsFill ? graphics.fill! : "none"
        let rule = evenOdd ? "evenodd" : "nonzero"
        var svg = "fill=\"\(fill)\" fill-rule=\"\(rule)\" fill-opacity=\"\(number(graphics.fillAlpha))\""
        var local = shape
        if wantsStroke {
            let determinant = transform.a * transform.d - transform.b * transform.c
            guard determinant.isFinite, determinant != 0 else { unsupported("path transform"); return }
            var inverse = transform.inverted()
            guard let transformed = shape.copy(using: &inverse) else { unsupported("path transform"); return }
            local = transformed
            let cap = ["butt", "round", "square"][graphics.cap]
            let join = ["miter", "round", "bevel"][graphics.join]
            svg += " transform=\"\(matrix(transform))\" stroke=\"\(graphics.stroke!)\""
                + " stroke-opacity=\"\(number(graphics.strokeAlpha))\" stroke-width=\"\(number(width == 0 ? 1 : width))\""
                + " stroke-linecap=\"\(cap)\" stroke-linejoin=\"\(join)\" stroke-miterlimit=\"\(number(max(1, graphics.miter)))\""
            if width == 0 { svg += " vector-effect=\"non-scaling-stroke\"" }
            if !graphics.dash.isEmpty {
                svg += " stroke-dasharray=\"\(graphics.dash.map(number).joined(separator: " "))\""
                    + " stroke-dashoffset=\"\(number(graphics.dashPhase))\""
            }
        }
        emit("<path d=\"\(pathData(local))\" \(svg)/>")
    }

    private var canPaint: Bool { graphics.regularBlend && graphics.regularMask && !graphics.overprint }

    private func emit(_ element: String) {
        let clips = graphics.clips
        let shared = zip(clips, openClips).prefix { $0.0 == $0.1 }.count
        for _ in shared..<openClips.count { body.append("</g>") }
        for id in clips.dropFirst(shared) { body.append("<g clip-path=\"url(#s\(id))\">") }
        openClips = clips
        body.append(element)
    }

    private func dash(_ scanner: CGPDFScannerRef) {
        guard let phase = pdfPopNumber(scanner), let array = pdfPopArray(scanner),
              let values = pdfNumbers(array), values.allSatisfy({ $0 >= 0 }) else { return }
        graphics.dash = values
        graphics.dashPhase = phase
    }

    private func colorSpace(_ scanner: CGPDFScannerRef, stroke: Bool) {
        guard let name = pdfPopName(scanner) else { return }
        let space = PDFColorSpace.device(String(cString: name)) ?? namedColorSpace(scanner, name: name)
        setColor(stroke: stroke, space: space, value: space == nil ? nil : "#000")
    }

    private func namedColorSpace(_ scanner: CGPDFScannerRef, name: UnsafePointer<CChar>) -> CGColorSpace? {
        guard let resource = pdfResource(scanner, "ColorSpace", name) else { return nil }
        var alias: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(resource, .name, &alias), let alias {
            return PDFColorSpace.device(String(cString: alias))
        }
        var array: CGPDFArrayRef?
        guard CGPDFObjectGetValue(resource, .array, &array), let array else { return nil }
        if let cached = colorSpaces[array] { return cached }
        guard let space = PDFColorSpace.array(array), [.monochrome, .rgb, .cmyk].contains(space.model) else { return nil }
        colorSpaces[array] = space
        return space
    }

    private func color(_ scanner: CGPDFScannerRef, stroke: Bool, device: CGColorSpace? = nil) {
        let space = device ?? (stroke ? graphics.strokeSpace : graphics.fillSpace)
        guard let space else { return }
        var components: [CGFloat] = []
        for _ in 0..<space.numberOfComponents {
            guard let value = pdfPopNumber(scanner) else {
                setColor(stroke: stroke, space: space, value: nil)
                return
            }
            components.append(value)
        }
        components.reverse()
        var result: String?
        if space === PDFColorSpace.gray {
            result = rgb(components[0], components[0], components[0])
        } else if space === PDFColorSpace.rgb {
            result = rgb(components[0], components[1], components[2])
        } else if let color = CGColor(colorSpace: space, components: components + [1]),
                  let channels = color.converted(to: PDFColorSpace.rgb, intent: .defaultIntent, options: nil)?.components {
            result = rgb(channels[0], channels[1], channels[2])
        }
        setColor(stroke: stroke, space: space, value: result)
    }

    private func setColor(stroke: Bool, space: CGColorSpace?, value: String?) {
        if stroke { graphics.strokeSpace = space; graphics.stroke = value }
        else { graphics.fillSpace = space; graphics.fill = value }
    }

    private func extendedState(_ scanner: CGPDFScannerRef) {
        guard let name = pdfPopName(scanner), let object = pdfResource(scanner, "ExtGState", name) else { return }
        var reference: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(object, .dictionary, &reference), let state = reference else { return }
        if let width = pdfNumber(state, "LW") { graphics.width = width }
        if let cap = pdfNumber(state, "LC"), (0...2).contains(cap) { graphics.cap = Int(cap) }
        if let join = pdfNumber(state, "LJ"), (0...2).contains(join) { graphics.join = Int(join) }
        if let miter = pdfNumber(state, "ML") { graphics.miter = miter }
        if let alpha = pdfNumber(state, "ca") { graphics.fillAlpha = unit(alpha) }
        if let alpha = pdfNumber(state, "CA") { graphics.strokeAlpha = unit(alpha) }
        if let dash = pdfArray(state, "D") {
            var array: CGPDFArrayRef?
            var phase: CGPDFReal = 0
            if CGPDFArrayGetArray(dash, 0, &array), let array, let values = pdfNumbers(array),
               CGPDFArrayGetNumber(dash, 1, &phase), phase.isFinite {
                graphics.dash = values
                graphics.dashPhase = phase
            }
        }
        if pdfHas(state, "BM") { graphics.regularBlend = ["Normal", "Compatible"].contains(pdfName(state, "BM")) }
        if pdfHas(state, "SMask") { graphics.regularMask = pdfName(state, "SMask") == "None" }
        var overprint = false
        if CGPDFDictionaryGetBoolean(state, "OP", &overprint) { graphics.overprint = overprint }
        if CGPDFDictionaryGetBoolean(state, "op", &overprint), overprint { graphics.overprint = true }
        if pdfHas(state, "Font") { unsupported("graphics state font") }
    }

    private func drawObject(_ scanner: CGPDFScannerRef) {
        guard graphics.visible.isFiniteRegion, let name = pdfPopName(scanner),
              let object = pdfResource(scanner, "XObject", name) else { return }
        var reference: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &reference), let stream = reference,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return }
        if pdfName(dictionary, "Subtype") == "Image" {
            drawImage(stream, dictionary: dictionary)
            return
        }
        guard pdfName(dictionary, "Subtype") == "Form",
              let box = pdfArray(dictionary, "BBox").flatMap({ pdfNumbers($0) }), box.count == 4 else {
            unsupported("XObject")
            return
        }
        var transform = graphics.matrix
        if let values = pdfArray(dictionary, "Matrix").flatMap({ pdfNumbers($0) }), values.count == 6 {
            transform = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3],
                                          tx: values[4], ty: values[5]).concatenating(transform)
        }
        let bounds = CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1])
        guard graphics.visible.intersects(bounds.applying(transform)) else { return }
        guard !pdfHas(dictionary, "OC"), supportsGroup(pdfDictionary(dictionary, "Group")) else {
            unsupported("form group")
            return
        }
        scan(stream, resources: pdfDictionary(dictionary, "Resources") ?? dictionary,
             parent: CGPDFScannerGetContentStream(scanner), matrix: transform, box: bounds)
    }

    private func supportsGroup(_ group: CGPDFDictionaryRef?) -> Bool {
        guard let group else { return true }
        var knockout = false
        CGPDFDictionaryGetBoolean(group, "K", &knockout)
        let simpleColorSpace = !pdfHas(group, "CS") || ["DeviceRGB", "DeviceGray"].contains(pdfName(group, "CS"))
        return pdfName(group, "S") == "Transparency" && !knockout && simpleColorSpace
            && canPaint && graphics.fillAlpha == 1 && graphics.strokeAlpha == 1
    }

    private func drawImage(_ stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef) {
        let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1).concatenating(graphics.matrix)
        guard graphics.visible.intersects(CGRect(x: 0, y: 0, width: 1, height: 1).applying(transform)) else { return }
        let horizontal = hypot(transform.a, transform.b), vertical = hypot(transform.c, transform.d)
        if horizontal > 0, vertical > 0 {
            let dpi = max((pdfNumber(dictionary, "Width") ?? 0) * 72 / horizontal,
                          (pdfNumber(dictionary, "Height") ?? 0) * 72 / vertical)
            if dpi.isFinite { rasterDPI = max(rasterDPI, dpi) }
        }
        guard unsupportedOperation == nil else { return }
        guard canPaint, !pdfHas(dictionary, "OC") else { unsupported("image paint"); return }
        let id: Int
        if let existing = imageIDs[stream] {
            id = existing
        } else {
            guard let image = autoreleasepool(invoking: { PDFPreviewImage.read(stream, dictionary: dictionary) }) else {
                unsupported("image encoding")
                return
            }
            id = definitions.count
            imageIDs[stream] = id
            definitions.append("<image id=\"s\(id)\" width=\"1\" height=\"1\" preserveAspectRatio=\"none\""
                + " xlink:href=\"data:\(image.mediaType);base64,\(image.data.base64EncodedString())\"/>")
        }
        emit("<use xlink:href=\"#s\(id)\" transform=\"\(matrix(transform))\" opacity=\"\(number(graphics.fillAlpha))\"/>")
    }

    private func selectFont(_ scanner: CGPDFScannerRef) {
        guard let size = pdfPopNumber(scanner), let name = pdfPopName(scanner) else { return }
        graphics.fontSize = size
        var dictionary: CGPDFDictionaryRef?
        if let resource = pdfResource(scanner, "Font", name) { CGPDFObjectGetValue(resource, .dictionary, &dictionary) }
        graphics.font = dictionary
    }

    private func moveLine(_ scanner: CGPDFScannerRef, leading: Bool) {
        guard let y = pdfPopNumber(scanner), let x = pdfPopNumber(scanner) else { return }
        if leading { graphics.leading = -y }
        moveLine(x: x, y: y)
    }

    private func moveLine(x: CGFloat, y: CGFloat) {
        text = TextPosition(line: CGAffineTransform(translationX: x, y: y).concatenating(text.line))
    }

    private func nextLine() { moveLine(x: 0, y: -graphics.leading) }

    private func showString(_ scanner: CGPDFScannerRef, onNextLine: Bool = false, spacing: Bool = false) {
        var string: CGPDFStringRef?
        guard CGPDFScannerPopString(scanner, &string), let string else { return }
        if spacing, let character = pdfPopNumber(scanner), let word = pdfPopNumber(scanner) {
            graphics.characterSpace = character
            graphics.wordSpace = word
        }
        if onNextLine { nextLine() }
        show(string, scanner: scanner)
    }

    private func showArray(_ scanner: CGPDFScannerRef) {
        guard let array = pdfPopArray(scanner) else { return }
        for index in 0..<CGPDFArrayGetCount(array) {
            var string: CGPDFStringRef?
            var adjustment: CGPDFReal = 0
            if CGPDFArrayGetString(array, index, &string), let string {
                show(string, scanner: scanner)
            } else if CGPDFArrayGetNumber(array, index, &adjustment) {
                text.offset -= adjustment / 1000 * graphics.fontSize * graphics.textScale
            }
        }
    }

    private func show(_ string: CGPDFStringRef, scanner: CGPDFScannerRef) {
        guard unsupportedOperation == nil, graphics.visible.isFiniteRegion, let bytes = CGPDFStringGetBytePtr(string),
              graphics.fontSize != 0, graphics.textScale != 0 else { return }
        let font = graphics.font.map { dictionary in
            if let existing = fonts[dictionary] { return existing }
            let newFont = PDFPreviewFont(dictionary)
            fonts[dictionary] = newFont
            return newFont
        }
        let metrics = font?.metrics
        let count = CGPDFStringGetLength(string)
        let step = metrics?.doubleByte == true ? 2 : 1
        guard count % step == 0 else { unsupported("text encoding"); return }
        let mode = graphics.textMode
        if mode >= 4 { unsupported("text clipping"); return }
        let textMatrix = text.line.concatenating(graphics.matrix)
        let parent = CGPDFScannerGetContentStream(scanner)
        let box = font?.bounds ?? PDFPreviewFont.estimatedBounds
        let size = graphics.fontSize
        let scale = graphics.textScale
        let paint: Paint = mode == 2 ? [.fill, .stroke] : (mode == 1 ? .stroke : .fill)
        let outline = CGMutablePath()
        for index in stride(from: 0, to: count, by: step) {
            let code = step == 2 ? Int(bytes[index]) * 256 + Int(bytes[index + 1]) : Int(bytes[index])
            let wordSpace = step == 1 && code == 32 ? graphics.wordSpace : 0
            let width = metrics?.widths[code] ?? metrics?.defaultWidth
            let glyphMatrix = CGAffineTransform(a: size * scale, b: 0, c: 0, d: size,
                                               tx: text.offset, ty: graphics.rise).concatenating(textMatrix)
            text.offset += ((width ?? 1000) * (font?.glyphMatrix.a ?? 0.001) * size
                            + graphics.characterSpace + wordSpace) * scale
            guard mode != 3, graphics.visible.intersects(box.applying(glyphMatrix).insetBy(dx: -1, dy: -1)) else { continue }
            guard let font, let glyph = font.glyph(code), width != nil else { unsupported("font glyph"); return }
            switch glyph {
            case .outline(let shape):
                if graphics.fillAlpha < 1 || graphics.strokeAlpha < 1 {
                    var transform = glyphMatrix
                    if let transformed = shape.copy(using: &transform) { draw(transformed, paint: paint) }
                } else {
                    outline.addPath(shape, transform: glyphMatrix)
                }
            case .program(let program):
                guard mode == 0, let resources = font.resources ?? CGPDFStreamGetDictionary(program) else {
                    unsupported("Type 3 font")
                    return
                }
                scan(program, resources: resources, parent: parent, matrix: font.glyphMatrix.concatenating(glyphMatrix))
            }
        }
        draw(outline, paint: paint)
    }
}

private func unit(_ value: CGFloat) -> CGFloat { min(1, max(0, value)) }

private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> String {
    let channels = [r, g, b].map { String(Int((unit($0) * 255).rounded())) }
    return "rgb(\(channels.joined(separator: ",")))"
}

private func number(_ value: CGFloat) -> String { String(Double(value)) }

private func matrix(_ value: CGAffineTransform) -> String {
    let values = [value.a, value.b, value.c, value.d, value.tx, value.ty].map(number)
    return "matrix(\(values.joined(separator: " ")))"
}

private func pathData(_ path: CGPath) -> String {
    var result = ""
    path.applyWithBlock { pointer in
        let element = pointer.pointee
        let command: String
        let count: Int
        switch element.type {
        case .moveToPoint: command = "M"; count = 1
        case .addLineToPoint: command = "L"; count = 1
        case .addQuadCurveToPoint: command = "Q"; count = 2
        case .addCurveToPoint: command = "C"; count = 3
        case .closeSubpath: command = "Z"; count = 0
        @unknown default: return
        }
        result += command
        for index in 0..<count {
            let point = element.points[index]
            if index > 0 { result += " " }
            result += "\(number(point.x)) \(number(point.y))"
        }
    }
    return result
}
