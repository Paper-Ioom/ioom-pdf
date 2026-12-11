import CoreGraphics
import CoreText
import Foundation

struct PDFTableMarks {
    struct TextRun {
        let x: Range<CGFloat>
        let baseline: CGFloat
        let bold: Bool
    }

    struct Rule {
        let x: Range<CGFloat>
        let y: CGFloat
    }

    fileprivate var text: [TextRun] = []
    fileprivate var rules: [Rule] = []

    init(geometry: PageGeometry) {
        self = TableMarkScanner(geometry: geometry).scan()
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
        return text.lazy.filter {
            $0.x.contains(box.midX) && abs($0.baseline - baseline) < max(1.15, box.height * 0.28)
        }.min { abs($0.baseline - baseline) < abs($1.baseline - baseline) }
    }
}

struct PDFTextMetrics {
    let bold: Bool
    let doubleByte: Bool
    let widths: [Int: CGFloat]
    let defaultWidth: CGFloat?

    init?(_ dictionary: CGPDFDictionaryRef) {
        let base = pdfName(dictionary, "BaseFont").split(separator: "+").last.map(String.init) ?? ""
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
    private var points: [CGPoint] = []
    private var straight = true
    private var marks = PDFTableMarks()

    init(geometry: PageGeometry) {
        self.geometry = geometry
    }

    func scan() -> PDFTableMarks {
        guard let operators = CGPDFOperatorTableCreate() else { return marks }
        defer { CGPDFOperatorTableRelease(operators) }
        for (name, callback) in Self.callbacks { CGPDFOperatorTableSetCallback(operators, name, callback) }
        let stream = CGPDFContentStreamCreateWithPage(geometry.page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, operators, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        _ = CGPDFScannerScan(scanner)
        return marks
    }

    private static func context(_ info: UnsafeMutableRawPointer?) -> TableMarkScanner {
        Unmanaged<TableMarkScanner>.fromOpaque(info!).takeUnretainedValue()
    }

    private static let callbacks: [(String, CGPDFOperatorCallback)] = [
        ("q", { _, info in let s = context(info); s.stack.append(s.graphics) }),
        ("Q", { _, info in let s = context(info); if let saved = s.stack.popLast() { s.graphics = saved } }),
        ("cm", { scanner, info in
            let s = context(info)
            if let matrix = pdfPopMatrix(scanner) { s.graphics.ctm = matrix.concatenating(s.graphics.ctm) }
        }),
        ("BT", { _, info in let s = context(info); s.line = .identity; s.advance = 0 }),
        ("Tf", { scanner, info in context(info).selectFont(scanner) }),
        ("Tm", { scanner, info in
            let s = context(info)
            if let matrix = pdfPopMatrix(scanner) { s.line = matrix; s.advance = 0 }
        }),
        ("Td", { scanner, info in context(info).moveLine(scanner, setLeading: false) }),
        ("TD", { scanner, info in context(info).moveLine(scanner, setLeading: true) }),
        ("T*", { _, info in let s = context(info); s.move(x: 0, y: -s.graphics.leading) }),
        ("TL", { scanner, info in if let n = pop(scanner) { context(info).graphics.leading = n } }),
        ("Tz", { scanner, info in if let n = pop(scanner) { context(info).graphics.scale = n / 100 } }),
        ("Tc", { scanner, info in if let n = pop(scanner) { context(info).graphics.characterSpace = n } }),
        ("Tw", { scanner, info in if let n = pop(scanner) { context(info).graphics.wordSpace = n } }),
        ("Ts", { scanner, info in if let n = pop(scanner) { context(info).graphics.rise = n } }),
        ("Tr", { scanner, info in if let n = pop(scanner) { context(info).graphics.rendering = n } }),
        ("Tj", { scanner, info in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { context(info).show(string) }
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
        ("c", { _, info in context(info).straight = false }),
        ("v", { _, info in context(info).straight = false }),
        ("y", { _, info in context(info).straight = false }),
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
        guard let size = Self.pop(scanner), CGPDFScannerPopName(scanner, &name), let name else { return }
        graphics.fontSize = size
        let reference = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Font", name)
        var dictionary: CGPDFDictionaryRef?
        guard let reference, CGPDFObjectGetValue(reference, .dictionary, &dictionary), let dictionary else {
            graphics.font = nil
            return
        }
        if fonts[dictionary] == nil { fonts[dictionary] = PDFTextMetrics(dictionary) }
        graphics.font = fonts[dictionary]
    }

    private func moveLine(_ scanner: CGPDFScannerRef, setLeading: Bool) {
        guard let y = Self.pop(scanner), let x = Self.pop(scanner) else { return }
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
        guard CGPDFScannerPopArray(scanner, &array), let array else { return }
        for i in 0..<CGPDFArrayGetCount(array) {
            var string: CGPDFStringRef?
            var adjustment: CGPDFReal = 0
            if CGPDFArrayGetString(array, i, &string), let string {
                show(string)
            } else if CGPDFArrayGetNumber(array, i, &adjustment), let advance {
                self.advance = advance - adjustment / 1000 * graphics.fontSize * graphics.scale
            }
        }
    }

    private func show(_ string: CGPDFStringRef) {
        guard let start = advance, let font = graphics.font, let bytes = CGPDFStringGetBytePtr(string) else {
            advance = nil
            return
        }
        let count = CGPDFStringGetLength(string)
        let strideLength = font.doubleByte ? 2 : 1
        guard count % strideLength == 0 else { advance = nil; return }
        var end = start
        for i in stride(from: 0, to: count, by: strideLength) {
            let code = font.doubleByte ? Int(bytes[i]) * 256 + Int(bytes[i + 1]) : Int(bytes[i])
            guard let width = font.widths[code] ?? font.defaultWidth else { advance = nil; return }
            let word = !font.doubleByte && code == 32 ? graphics.wordSpace : 0
            end += (width / 1000 * graphics.fontSize + graphics.characterSpace + word) * graphics.scale
        }
        advance = end
        guard graphics.rendering != 3, graphics.rendering != 7 else { return }
        let matrix = line.concatenating(graphics.ctm)
        let a = upright(CGPoint(x: start, y: graphics.rise).applying(matrix))
        let b = upright(CGPoint(x: end, y: graphics.rise).applying(matrix))
        if a.y.isFinite, abs(a.y - b.y) < 0.7, a.x.isFinite, b.x.isFinite, abs(a.x - b.x) > 0.1 {
            marks.text.append(.init(x: min(a.x, b.x)..<max(a.x, b.x), baseline: (a.y + b.y) / 2, bold: font.bold))
        }
    }

    private func upright(_ point: CGPoint) -> CGPoint {
        let p = point.applying(geometry.pdfToQuartz)
        return CGPoint(x: p.x, y: geometry.size.height - p.y)
    }

    private func pathPoint(_ scanner: CGPDFScannerRef, move: Bool) {
        guard let y = Self.pop(scanner), let x = Self.pop(scanner) else { return }
        if move && !points.isEmpty { straight = false }
        points.append(upright(CGPoint(x: x, y: y).applying(graphics.ctm)))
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
        defer { points.removeAll(keepingCapacity: true); straight = true }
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
