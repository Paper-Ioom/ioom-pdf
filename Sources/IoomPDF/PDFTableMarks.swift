import CoreGraphics
import CoreText
import Foundation

struct PDFTableMarks {
    struct TextRun {
        let x: Range<CGFloat>
        let baseline: CGFloat
        let font: HeadingFont

        var bold: Bool { font.bold }
    }

    struct Rule {
        let x: Range<CGFloat>
        let y: CGFloat
    }

    fileprivate var text: [TextRun] = []
    private var baselineOrder: [Int] = []
    fileprivate var rules: [Rule] = []
    /// Small filled outlines, including compound paths such as the two strokes of "=".
    struct Outline {
        let bounds: CGRect
        let contours: Int
        var rightArrow = false
    }
    fileprivate(set) var outlines: [Outline] = []

    init(geometry: PageGeometry) {
        self.init(scanner: TableMarkScanner(geometry: geometry))
    }

    static func simplePage(_ geometry: PageGeometry) -> (lines: [TextLine], marks: Self)? {
        guard let collector = PDFSimpleText(geometry: geometry) else { return nil }
        let scanner = TableMarkScanner(geometry: geometry)
        scanner.collector = collector
        let marks = Self(scanner: scanner)
        guard let lines = scanner.collector?.finish() else { return nil }
        return (lines, marks)
    }

    private init(scanner: TableMarkScanner) {
        self = scanner.scan()
        // Keep the original run order for ties in table styling. The same
        // index serves heading queries, including titles bordering figures.
        baselineOrder = text.indices.sorted { text[$0].baseline < text[$1].baseline }
    }

    fileprivate init() {}

    func bold(_ glyph: SpatialCharacter) -> Bool {
        textRun(for: glyph)?.bold == true
    }

    func underlines(in cell: CGRect) -> [Rule] {
        rules.filter {
            $0.x.lowerBound >= cell.minX - 1.25 && $0.x.upperBound <= cell.maxX + 1.25
                && $0.y >= cell.minY && $0.y <= cell.maxY + 1.25
        }
    }

    func underlined(_ glyph: SpatialCharacter, by rules: [Rule]) -> Bool {
        guard !rules.isEmpty else { return false }
        let baseline = textRun(for: glyph)?.baseline ?? glyph.bounds.maxY - glyph.bounds.height * 0.21
        let depth = max(1.4, glyph.bounds.height * 0.34)
        return rules.contains {
            $0.x.contains(glyph.bounds.midX) && $0.y - baseline >= 0.3 && $0.y - baseline <= depth
        }
    }

    private func textRun(for glyph: SpatialCharacter) -> TextRun? {
        let box = glyph.bounds
        let baseline = box.maxY - box.height * 0.2
        let tolerance = max(1.15, box.height * 0.28)
        var best = Int.max
        var distance = tolerance
        for i in runsStarting(at: baseline - tolerance) {
            let run = text[i]
            let delta = run.baseline - baseline
            if delta > distance { break }
            let d = abs(delta)
            if d < tolerance, d < distance || (d == distance && i < best), run.x.contains(box.midX) {
                best = i
                distance = d
            }
        }
        return best == Int.max ? nil : text[best]
    }

    private func runsStarting(at minY: CGFloat) -> ArraySlice<Int> {
        var lower = 0
        var upper = baselineOrder.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if text[baselineOrder[middle]].baseline < minY { lower = middle + 1 }
            else { upper = middle }
        }
        return baselineOrder[lower...]
    }

    func containsMathA(in box: CGRect) -> Bool {
        for i in runsStarting(at: box.minY) {
            let run = text[i]
            if run.baseline > box.maxY + 1 { break }
            if run.x.overlaps(box.minX..<box.maxX), run.font.name.hasPrefix("TeX-matha") { return true }
        }
        return false
    }

    /// PDFKit may deliver a single selection containing both the expression
    /// and its number. Separate them only across a measured gap in text runs.
    func equationBody(in box: CGRect, tag: PaperEquationNumber, height: CGFloat) -> CGRect? {
        let edge = tag.bounds.maxX
        guard height > 0, edge >= box.midX, box.width > 4 * height else { return nil }
        var runs: [TextRun] = []
        for index in runsStarting(at: box.minY) {
            let run = text[index]
            if run.baseline > box.maxY { break }
            guard run.x.lowerBound >= box.minX - 1, run.x.upperBound <= edge + 1, run.font.size > 0 else { continue }
            runs.append(run)
        }
        runs.sort { $0.x.lowerBound > $1.x.lowerBound }
        guard let last = runs.first, edge - last.x.upperBound < height else { return nil }
        var labelLeft = edge
        var body = CGRect.null
        for run in runs {
            if body.isNull && labelLeft - run.x.upperBound < 1.3 * height {
                labelLeft = min(labelLeft, run.x.lowerBound)
                if edge - labelLeft > height * (2 + CGFloat(tag.value.count)) { return nil }
                continue
            }
            guard run.x.upperBound < labelLeft else { return nil }
            let em = run.font.size
            let rect = CGRect(x: run.x.lowerBound, y: run.baseline - em * 0.82,
                              width: run.x.upperBound - run.x.lowerBound, height: em * 1.08)
            body = body.union(rect)
        }
        guard body.isFiniteRegion, body.width >= height, body.minX - box.minX < height * 1.5,
              body.height >= box.height * 0.37 else { return nil }
        return body.insetBy(dx: -0.75, dy: -0.75).intersection(box)
    }

    func dominantFont(in box: CGRect) -> HeadingFont? {
        let maxY = box.maxY + 1.25
        var weights: [HeadingFont: CGFloat] = [:]
        var width: CGFloat = 0
        for i in runsStarting(at: box.midY) {
            let run = text[i]
            if run.baseline > maxY { break }
            let overlap = min(box.maxX, run.x.upperBound) - max(box.minX, run.x.lowerBound)
            if overlap > 0, run.font.size > 0 {
                weights[run.font, default: 0] += overlap
                width += overlap
            }
        }
        guard let best = weights.max(by: { $0.value < $1.value }), best.value >= max(box.width * 0.52, width * 0.57)
        else { return nil }
        return best.key
    }
}

struct PDFTextMetrics {
    let name: String
    let bold: Bool
    let doubleByte: Bool
    let widths: [Int: CGFloat]
    let defaultWidth: CGFloat?

    init?(_ dictionary: CGPDFDictionaryRef) {
        let base = pdfName(dictionary, "BaseFont").split(separator: "+").last.map(String.init) ?? ""
        name = base
        let subtype = pdfName(dictionary, "Subtype")
        var descriptor: CGPDFDictionaryRef?
        var body = dictionary
        if subtype == "Type0" {
            var descendants: CGPDFArrayRef?
            var font: CGPDFDictionaryRef?
            guard pdfName(dictionary, "Encoding") == "Identity-H",
                  CGPDFDictionaryGetArray(dictionary, "DescendantFonts", &descendants), let descendants,
                  CGPDFArrayGetDictionary(descendants, 0, &font), let font else { return nil }
            body = font
            doubleByte = true
        } else {
            doubleByte = false
        }
        CGPDFDictionaryGetDictionary(body, "FontDescriptor", &descriptor)
        var flags: CGPDFInteger = 0
        var weight: CGPDFReal = 0
        if let descriptor {
            CGPDFDictionaryGetInteger(descriptor, "Flags", &flags)
            CGPDFDictionaryGetNumber(descriptor, "FontWeight", &weight)
        }
        let face = base.lowercased()
        bold = weight >= 650 || flags & (1 << 18) != 0 || face.contains("bold") || face.contains("demi")
            || face.contains("black") || face.contains("heavy") || face.hasPrefix("cmbx") || face.hasPrefix("cmmib")
            || face.hasPrefix("nimbusromno9l-medi")

        if doubleByte {
            var dw: CGPDFReal = 1000
            CGPDFDictionaryGetNumber(body, "DW", &dw)
            defaultWidth = dw
            widths = Self.cidWidths(body)
        } else {
            var first: CGPDFInteger = 0
            var listed: CGPDFArrayRef?
            var missing: CGPDFReal = 0
            defaultWidth = descriptor.flatMap { CGPDFDictionaryGetNumber($0, "MissingWidth", &missing) ? missing : nil }
            if CGPDFDictionaryGetInteger(body, "FirstChar", &first),
               CGPDFDictionaryGetArray(body, "Widths", &listed) {
                widths = Self.arrayWidths(listed, first: Int(first))
            } else if base.hasPrefix("Helvetica") || base.hasPrefix("Times-") || base.hasPrefix("Courier") {
                widths = Self.standardWidths(base)
            } else {
                return nil
            }
        }
    }

    private static func arrayWidths(_ array: CGPDFArrayRef?, first: Int) -> [Int: CGFloat] {
        guard let array else { return [:] }
        let count = CGPDFArrayGetCount(array)
        guard count <= 65536, first >= 0, first <= 65535 else { return [:] }
        var result: [Int: CGFloat] = [:]
        for i in 0..<count {
            var number: CGPDFReal = 0
            if CGPDFArrayGetNumber(array, i, &number) { result[first + i] = number }
        }
        return result
    }

    private static func cidWidths(_ font: CGPDFDictionaryRef) -> [Int: CGFloat] {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(font, "W", &array), let array else { return [:] }
        var result: [Int: CGFloat] = [:]
        var i = 0
        let count = CGPDFArrayGetCount(array)
        while i + 1 < count {
            var first: CGPDFInteger = 0
            var listed: CGPDFArrayRef?
            guard CGPDFArrayGetInteger(array, i, &first), (0...65535).contains(first) else { break }
            if CGPDFArrayGetArray(array, i + 1, &listed) {
                result.merge(arrayWidths(listed, first: Int(first))) { _, new in new }
                i += 2
            } else {
                var last: CGPDFInteger = 0
                var width: CGPDFReal = 0
                guard i + 2 < count, CGPDFArrayGetInteger(array, i + 1, &last), first <= last, last <= 65535,
                      CGPDFArrayGetNumber(array, i + 2, &width) else { break }
                for code in first...last { result[Int(code)] = width }
                i += 3
            }
        }
        return result
    }

    private static func standardWidths(_ name: String) -> [Int: CGFloat] {
        let font = CTFontCreateWithName(name as CFString, 1000, nil)
        var characters = (32...255).map(UniChar.init)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        var advances = [CGSize](repeating: .zero, count: characters.count)
        CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advances, glyphs.count)
        return Dictionary(uniqueKeysWithValues: advances.enumerated().map { ($0.offset + 32, $0.element.width) })
    }
}

private final class TableMarkScanner {
    private struct Graphics {
        var ctm = CGAffineTransform.identity
        var font: PDFTextMetrics?
        var simpleFont: PDFSimpleText.Font?
        var fontSize: CGFloat = 0
        var leading: CGFloat = 0
        var scale: CGFloat = 1
        var characterSpace: CGFloat = 0
        var wordSpace: CGFloat = 0
        var rise: CGFloat = 0
        var rendering: CGFloat = 0
        var stroke: CGFloat = 1
        var dashed = false
    }

    private let geometry: PageGeometry
    private var graphics = Graphics()
    private var stack: [Graphics] = []
    private var line = CGAffineTransform.identity
    private var advance: CGFloat? = 0
    private var fonts: [CGPDFDictionaryRef: PDFTextMetrics] = [:]
    private var simpleFonts: [CGPDFDictionaryRef: PDFSimpleText.Font] = [:]
    // A failed direct read discards both the provisional text and its marks.
    // Standalone style scans must always run to completion.
    private var directScanner: CGPDFScannerRef?
    private var formDepth = 0
    var collector: PDFSimpleText? {
        didSet {
            if collector == nil, let directScanner { CGPDFScannerStop(directScanner) }
        }
    }
    private var inText = false
    private var points: [CGPoint] = []
    private var straight = true
    private var contours = 0
    private var marks = PDFTableMarks()

    init(geometry: PageGeometry) {
        self.geometry = geometry
    }

    func scan() -> PDFTableMarks {
        let stream = CGPDFContentStreamCreateWithPage(geometry.page)
        defer { CGPDFContentStreamRelease(stream) }
        return scan(stream)
    }

    private func scan(_ stream: CGPDFContentStreamRef) -> PDFTableMarks {
        guard let operators = CGPDFOperatorTableCreate() else { collector = nil; return marks }
        defer { CGPDFOperatorTableRelease(operators) }
        for (name, callback) in Self.callbacks { CGPDFOperatorTableSetCallback(operators, name, callback) }
        if collector != nil {
            CGPDFOperatorTableSetCallback(operators, "gs", { scanner, info in
                var state: CGPDFDictionaryRef?
                guard let name = pdfPopName(scanner), let obj = pdfResource(scanner, "ExtGState", name),
                      CGPDFObjectGetValue(obj, .dictionary, &state), let state,
                      !pdfHas(state, "Font"), (pdfNumber(state, "ca") ?? 1) == 1,
                      !pdfHas(state, "SMask") || pdfName(state, "SMask") == "None" else {
                    TableMarkScanner.context(info).collector = nil
                    return
                }
            })
            CGPDFOperatorTableSetCallback(operators, "BDC", { scanner, info in
                var props: CGPDFDictionaryRef?
                guard CGPDFScannerPopDictionary(scanner, &props), let props, !pdfHas(props, "ActualText"),
                      !pdfHas(props, "Alt"), !pdfHas(props, "OC"), let tag = pdfPopName(scanner),
                      String(cString: tag) != "OC" else {
                    TableMarkScanner.context(info).collector = nil
                    return
                }
            })
            // Unsupported painting, marked content or font overrides must
            // invalidate the page even if they occur after the last text run.
            CGPDFOperatorTableSetCallback(operators, "Do", { scanner, info in
                let s = TableMarkScanner.context(info)
                if !s.readObject(scanner) { s.collector = nil }
            })
            for name in ["BI", "EI", "BMC", "W", "W*", "'", "\"", "Ts", "Tr", "Tz"] {
                CGPDFOperatorTableSetCallback(operators, name, { _, info in TableMarkScanner.context(info).collector = nil })
            }
        }
        let scanner = CGPDFScannerCreate(stream, operators, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        let direct = collector != nil
        if direct { directScanner = scanner }
        let complete = CGPDFScannerScan(scanner)
        directScanner = nil
        if !complete || !stack.isEmpty || inText { collector = nil }
        if direct && collector == nil { return PDFTableMarks() }
        return marks
    }

    private func readObject(_ scanner: CGPDFScannerRef) -> Bool {
        var reference: CGPDFStreamRef?
        guard let collector, !inText, let name = pdfPopName(scanner),
              let object = pdfResource(scanner, "XObject", name),
              CGPDFObjectGetValue(object, .stream, &reference), let reference,
              let dict = CGPDFStreamGetDictionary(reference), !pdfHas(dict, "OC") else { return false }
        switch pdfName(dict, "Subtype") {
        case "Image":
            return collector.image(graphics.ctm)
        case "Form":
            // Some publishers overlay a small page-number stream on the main
            // article. Restrict recursion to unclipped, full-page overlays.
            guard formDepth < 2, graphics.ctm.isIdentity, collector.reserveForm(),
                  !pdfHas(dict, "Group"), !pdfHas(dict, "Ref"),
                  let length = pdfNumber(dict, "Length"), (1...4096).contains(length),
                  let resources = pdfDictionary(dict, "Resources"),
                  let box = pdfArray(dict, "BBox").flatMap({ pdfNumbers($0, limit: 4) }), box.count == 4,
                  CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1])
                    .contains(geometry.page.getBoxRect(.cropBox)) else { return false }
            if pdfHas(dict, "Matrix") {
                guard let m = pdfArray(dict, "Matrix"), pdfNumbers(m, limit: 6) == [1, 0, 0, 1, 0, 0] else { return false }
            }
            let stream = CGPDFContentStreamCreateWithStream(reference, resources, CGPDFScannerGetContentStream(scanner))
            defer { CGPDFContentStreamRelease(stream) }
            let child = TableMarkScanner(geometry: geometry)
            child.collector = collector
            child.graphics = graphics
            child.formDepth = formDepth + 1
            _ = child.scan(stream)
            return child.collector != nil
        default:
            return false
        }
    }

    private static func context(_ info: UnsafeMutableRawPointer?) -> TableMarkScanner {
        Unmanaged<TableMarkScanner>.fromOpaque(info!).takeUnretainedValue()
    }

    private static let callbacks: [(String, CGPDFOperatorCallback)] = [
        ("q", { _, info in let s = context(info); s.stack.append(s.graphics) }),
        ("Q", { _, info in
            let s = context(info)
            if let saved = s.stack.popLast() { s.graphics = saved } else { s.collector = nil }
        }),
        ("cm", { scanner, info in
            let s = context(info)
            if let matrix = pdfPopMatrix(scanner) { s.graphics.ctm = matrix.concatenating(s.graphics.ctm) }
            else { s.collector = nil }
        }),
        ("BT", { _, info in
            let s = context(info)
            if s.inText { s.collector = nil }
            s.inText = true
            s.line = .identity
            s.advance = 0
        }),
        ("ET", { _, info in
            let s = context(info)
            if !s.inText { s.collector = nil }
            s.inText = false
        }),
        ("Tf", { scanner, info in context(info).selectFont(scanner) }),
        ("Tm", { scanner, info in
            let s = context(info)
            if let matrix = pdfPopMatrix(scanner) { s.line = matrix; s.advance = 0 }
            else { s.collector = nil }
        }),
        ("Td", { scanner, info in context(info).moveLine(scanner, setLeading: false) }),
        ("TD", { scanner, info in context(info).moveLine(scanner, setLeading: true) }),
        ("T*", { _, info in let s = context(info); s.move(x: 0, y: -s.graphics.leading) }),
        ("TL", { scanner, info in
            guard let n = pop(scanner) else { context(info).collector = nil; return }
            context(info).graphics.leading = n
        }),
        ("Tz", { scanner, info in if let n = pop(scanner) { context(info).graphics.scale = n / 100 } }),
        ("Tc", { scanner, info in
            guard let n = pop(scanner) else { context(info).collector = nil; return }
            context(info).graphics.characterSpace = n
        }),
        ("Tw", { scanner, info in
            guard let n = pop(scanner) else { context(info).collector = nil; return }
            context(info).graphics.wordSpace = n
        }),
        ("Ts", { scanner, info in if let n = pop(scanner) { context(info).graphics.rise = n } }),
        ("Tr", { scanner, info in if let n = pop(scanner) { context(info).graphics.rendering = n } }),
        ("Tj", { scanner, info in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { context(info).show(string) }
            else { context(info).collector = nil }
        }),
        ("TJ", { scanner, info in context(info).showArray(scanner) }),
        ("'", { scanner, info in context(info).showNextLine(scanner, setSpacing: false) }),
        ("\"", { scanner, info in context(info).showNextLine(scanner, setSpacing: true) }),
        ("w", { scanner, info in if let n = pop(scanner) { context(info).graphics.stroke = n } }),
        ("d", { scanner, info in
            var array: CGPDFArrayRef?
            _ = pop(scanner)
            if CGPDFScannerPopArray(scanner, &array), let array {
                context(info).graphics.dashed = CGPDFArrayGetCount(array) != 0
            }
        }),
        ("m", { scanner, info in context(info).pathPoint(scanner, move: true) }),
        ("l", { scanner, info in context(info).pathPoint(scanner, move: false) }),
        ("re", { scanner, info in context(info).rectangle(scanner) }),
        ("c", { scanner, info in context(info).curve(scanner) }),
        ("v", { scanner, info in context(info).curve(scanner) }),
        ("y", { scanner, info in context(info).curve(scanner) }),
        ("S", { _, info in context(info).finishPath(stroke: true, fill: false) }),
        ("s", { _, info in context(info).finishPath(stroke: true, fill: false) }),
        ("f", { _, info in context(info).finishPath(stroke: false, fill: true) }),
        ("F", { _, info in context(info).finishPath(stroke: false, fill: true) }),
        ("f*", { _, info in context(info).finishPath(stroke: false, fill: true) }),
        ("B", { _, info in context(info).finishPath(stroke: true, fill: true) }),
        ("B*", { _, info in context(info).finishPath(stroke: true, fill: true) }),
        ("b", { _, info in context(info).finishPath(stroke: true, fill: true) }),
        ("b*", { _, info in context(info).finishPath(stroke: true, fill: true) }),
        ("n", { _, info in context(info).finishPath(stroke: false, fill: false) })
    ]

    private static func pop(_ scanner: CGPDFScannerRef) -> CGFloat? {
        pdfPopNumber(scanner)
    }

    private func selectFont(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        guard let size = Self.pop(scanner), CGPDFScannerPopName(scanner, &name), let name else {
            collector = nil
            return
        }
        graphics.fontSize = size
        let reference = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Font", name)
        var dictionary: CGPDFDictionaryRef?
        guard let reference, CGPDFObjectGetValue(reference, .dictionary, &dictionary), let dictionary else {
            graphics.font = nil
            collector = nil
            return
        }
        if collector != nil {
            if simpleFonts[dictionary] == nil {
                guard simpleFonts.count < 8, let font = PDFSimpleText.Font(dictionary) else {
                    collector = nil
                    return
                }
                simpleFonts[dictionary] = font
            }
            graphics.simpleFont = simpleFonts[dictionary]
        }
        if fonts[dictionary] == nil { fonts[dictionary] = PDFTextMetrics(dictionary) }
        graphics.font = fonts[dictionary]
    }

    private func moveLine(_ scanner: CGPDFScannerRef, setLeading: Bool) {
        guard let y = Self.pop(scanner), let x = Self.pop(scanner) else { collector = nil; return }
        if setLeading { graphics.leading = -y }
        move(x: x, y: y)
    }

    private func move(x: CGFloat, y: CGFloat) {
        line = CGAffineTransform(translationX: x, y: y).concatenating(line)
        advance = 0
    }

    private func showNextLine(_ scanner: CGPDFScannerRef, setSpacing: Bool) {
        var string: CGPDFStringRef?
        guard CGPDFScannerPopString(scanner, &string), let string else { return }
        if setSpacing, let character = Self.pop(scanner), let word = Self.pop(scanner) {
            graphics.characterSpace = character
            graphics.wordSpace = word
        }
        move(x: 0, y: -graphics.leading)
        show(string)
    }

    private func showArray(_ scanner: CGPDFScannerRef) {
        var array: CGPDFArrayRef?
        guard CGPDFScannerPopArray(scanner, &array), let array else { collector = nil; return }
        for i in 0..<CGPDFArrayGetCount(array) {
            if directScanner != nil && collector == nil { return }
            var string: CGPDFStringRef?
            var adjustment: CGPDFReal = 0
            if CGPDFArrayGetString(array, i, &string), let string {
                show(string)
            } else if CGPDFArrayGetNumber(array, i, &adjustment), let advance {
                self.advance = advance - adjustment / 1000 * graphics.fontSize * graphics.scale
            } else {
                collector = nil
            }
        }
    }

    private func show(_ string: CGPDFStringRef) {
        let count = CGPDFStringGetLength(string)
        if count == 0 { return }
        guard let start = advance, let font = graphics.font, let bytes = CGPDFStringGetBytePtr(string) else {
            collector = nil
            advance = nil
            return
        }
        let strideLength = font.doubleByte ? 2 : 1
        guard count % strideLength == 0 else { collector = nil; advance = nil; return }
        if let collector, !inText || abs(graphics.characterSpace) > 0.1 * graphics.fontSize
            || !collector.reserveRun(count) {
            self.collector = nil
            return
        }
        var end = start
        var firstInk: CGFloat?
        var lastInk = start
        for i in stride(from: 0, to: count, by: strideLength) {
            let code = font.doubleByte ? Int(bytes[i]) * 256 + Int(bytes[i + 1]) : Int(bytes[i])
            let explicit = font.widths[code]
            guard let width = explicit ?? font.defaultWidth else { collector = nil; advance = nil; return }
            let word = !font.doubleByte && code == 32 ? graphics.wordSpace : 0
            if collector != nil, let face = graphics.simpleFont {
                // Space advances still move the next glyph but do not widen
                // a selection at either end of the line.
                if explicit == nil || width <= 0 || face.mapping[code] == nil {
                    collector = nil
                    return
                } else if !face.isSpace(code) {
                    if firstInk == nil { firstInk = end }
                    lastInk = end + width / 1000 * graphics.fontSize
                }
            }
            end += (width / 1000 * graphics.fontSize + graphics.characterSpace + word) * graphics.scale
        }
        advance = end
        guard graphics.rendering != 3, graphics.rendering != 7 else { return }
        let matrix = line.concatenating(graphics.ctm)
        if let collector, let face = graphics.simpleFont, let firstInk,
           !collector.append(bytes, length: count, font: face, matrix: matrix,
                             size: graphics.fontSize, start: firstInk, end: lastInk) {
            self.collector = nil
        }
        let a = upright(CGPoint(x: start, y: graphics.rise).applying(matrix))
        let b = upright(CGPoint(x: end, y: graphics.rise).applying(matrix))
        if a.y.isFinite, abs(a.y - b.y) < 0.7, a.x.isFinite, b.x.isFinite, abs(a.x - b.x) > 0.1 {
            let height = abs(graphics.fontSize) * hypot(matrix.c, matrix.d)
            let style = HeadingFont(name: font.name, size: (height * 100).rounded() / 100, bold: font.bold)
            marks.text.append(.init(x: min(a.x, b.x)..<max(a.x, b.x), baseline: (a.y + b.y) / 2, font: style))
        }
    }

    private func upright(_ point: CGPoint) -> CGPoint {
        let p = point.applying(geometry.pdfToQuartz)
        return CGPoint(x: p.x, y: geometry.size.height - p.y)
    }

    private func pathPoint(_ scanner: CGPDFScannerRef, move: Bool) {
        guard let y = Self.pop(scanner), let x = Self.pop(scanner) else { return }
        if move {
            contours += 1
            if !points.isEmpty { straight = false }
        }
        points.append(upright(CGPoint(x: x, y: y).applying(graphics.ctm)))
    }

    // All three PDF cubic operators end with the destination point.
    private func curve(_ scanner: CGPDFScannerRef) {
        straight = false
        guard points.count < 160, marks.outlines.count < 2048 else { return }
        pathPoint(scanner, move: false)
    }

    private func rectangle(_ scanner: CGPDFScannerRef) {
        guard let h = Self.pop(scanner), let w = Self.pop(scanner),
              let y = Self.pop(scanner), let x = Self.pop(scanner) else { return }
        if !points.isEmpty { straight = false }
        for corner in [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h),
                       CGPoint(x: x, y: y + h)] {
            points.append(upright(corner.applying(graphics.ctm)))
        }
    }

    private func finishPath(stroke: Bool, fill: Bool) {
        defer { points.removeAll(keepingCapacity: true); straight = true; contours = 0 }
        if fill, !straight, contours > 0, (4..<160).contains(points.count), marks.outlines.count < 2048 {
            var minX = points[0].x, maxX = minX, minY = points[0].y, maxY = minY
            for p in points {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minY = min(minY, p.y)
                maxY = max(maxY, p.y)
            }
            if (0.4...36).contains(maxX - minX), (0.4...42).contains(maxY - minY) {
                let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                // A thin shaft spans both horizontal extremes. The top and
                // bottom extremes belong to the head on its right.
                let arrow = contours == 1 && (1.4...2.8).contains(box.width / box.height)
                    && points.allSatisfy { p in
                        if p.x == minX || p.x == maxX { return abs(p.y - box.midY) < box.height * 0.1 }
                        if p.y == minY || p.y == maxY { return p.x > minX + 0.6 * box.width }
                        return true
                    }
                marks.outlines.append(.init(bounds: box, contours: contours, rightArrow: arrow))
            }
        }
        guard straight, (fill || (stroke && !graphics.dashed)), points.count >= 2 else { return }
        let xs = points.map(\.x), ys = points.map(\.y)
        let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!
        let strokeWidth = graphics.stroke * max(hypot(graphics.ctm.a, graphics.ctm.b),
                                                hypot(graphics.ctm.c, graphics.ctm.d))
        if x0.isFinite, x1.isFinite, y0.isFinite, y1.isFinite, x1 - x0 >= 1.6, y1 - y0 <= 1.05,
           fill || (points.count == 2 && strokeWidth <= 1.15) {
            marks.rules.append(.init(x: x0..<x1, y: (y0 + y1) / 2))
        }
    }
}
