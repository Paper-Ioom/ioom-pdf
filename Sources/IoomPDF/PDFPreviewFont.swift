import CoreGraphics
import CoreText
import Foundation

final class PDFPreviewFont {
    enum Glyph {
        case outline(CGPath)
        case program(CGPDFStreamRef)
    }

    let metrics: PDFTextMetrics?
    let bounds: CGRect
    let glyphMatrix: CGAffineTransform
    let resources: CGPDFDictionaryRef?
    private let subtype: String
    private let name: String
    private let encoding: String
    private let body: CGPDFDictionaryRef
    private let charProcs: CGPDFDictionaryRef?
    private let differences: [Int: String]
    private lazy var face = makeFace()
    private lazy var cidToGlyph = makeGlyphMap()
    private var glyphs: [Int: Glyph] = [:]

    init(_ dictionary: CGPDFDictionaryRef) {
        metrics = PDFTextMetrics(dictionary)
        subtype = pdfName(dictionary, "Subtype")
        name = pdfName(dictionary, "BaseFont").split(separator: "+").last.map(String.init) ?? ""
        var descendant: CGPDFDictionaryRef?
        if let array = pdfArray(dictionary, "DescendantFonts") {
            CGPDFArrayGetDictionary(array, 0, &descendant)
        }
        body = descendant ?? dictionary
        let encodingDictionary = pdfDictionary(dictionary, "Encoding")
        encoding = encodingDictionary.map { pdfName($0, "BaseEncoding") } ?? pdfName(dictionary, "Encoding")
        differences = encodingDictionary.map(Self.glyphNames) ?? [:]
        charProcs = pdfDictionary(dictionary, "CharProcs")
        resources = pdfDictionary(dictionary, "Resources")
        if subtype == "Type3", let values = pdfArray(dictionary, "FontMatrix").flatMap({ pdfNumbers($0) }),
           values.count == 6 {
            glyphMatrix = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3],
                                            tx: values[4], ty: values[5])
        } else {
            glyphMatrix = CGAffineTransform(scaleX: 0.001, y: 0.001)
        }
        let descriptor = pdfDictionary(body, "FontDescriptor")
        let box = pdfArray(dictionary, "FontBBox") ?? descriptor.flatMap { pdfArray($0, "FontBBox") }
        if let values = box.flatMap({ pdfNumbers($0) }), values.count == 4 {
            let rect = CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
            bounds = rect.isFiniteRegion ? rect.applying(glyphMatrix) : Self.estimatedBounds
        } else {
            bounds = Self.estimatedBounds
        }
    }

    static let estimatedBounds = CGRect(x: -0.2, y: -0.35, width: 1.7, height: 1.55)

    func glyph(_ code: Int) -> Glyph? {
        if let known = glyphs[code] { return known }
        let result: Glyph
        if subtype == "Type3" {
            guard let charProcs, let name = differences[code], let program = pdfStream(charProcs, name) else { return nil }
            result = .program(program)
        } else {
            guard let face else { return nil }
            let id: CGGlyph
            if subtype == "Type0" {
                guard encoding == "Identity-H", pdfName(body, "Subtype") == "CIDFontType2" else { return nil }
                if let map = cidToGlyph {
                    guard code * 2 + 1 < map.count else { return nil }
                    id = UInt16(map[code * 2]) << 8 | UInt16(map[code * 2 + 1])
                } else {
                    guard !pdfHas(body, "CIDToGIDMap") || pdfName(body, "CIDToGIDMap") == "Identity" else { return nil }
                    id = CGGlyph(code)
                }
            } else if let name = differences[code] {
                id = CTFontGetGlyphWithName(face, name as CFString)
            } else if (encoding.isEmpty || encoding == "StandardEncoding"), code == 39 || code == 96 {
                id = CTFontGetGlyphWithName(face, (code == 39 ? "quoteright" : "quoteleft") as CFString)
            } else {
                guard var character = unicode(code) else { return nil }
                var glyph: CGGlyph = 0
                guard CTFontGetGlyphsForCharacters(face, &character, &glyph, 1) else { return nil }
                id = glyph
            }
            guard id != 0 else { return nil }
            result = .outline(CTFontCreatePathForGlyph(face, id, nil) ?? CGMutablePath())
        }
        glyphs[code] = result
        return result
    }

    private func unicode(_ code: Int) -> UniChar? {
        switch encoding {
        case "WinAnsiEncoding":
            return String(bytes: [UInt8(code)], encoding: .windowsCP1252)?.utf16.first
        case "MacRomanEncoding":
            return String(bytes: [UInt8(code)], encoding: .macOSRoman)?.utf16.first
        case "", "StandardEncoding":
            return (32...126).contains(code) ? UniChar(code) : nil
        default:
            return nil
        }
    }

    private func makeFace() -> CTFont? {
        if let descriptor = pdfDictionary(body, "FontDescriptor") {
            for key in ["FontFile", "FontFile2", "FontFile3"] {
                var format = CGPDFDataFormat.raw
                if let stream = pdfStream(descriptor, key), let bytes = CGPDFStreamCopyData(stream, &format),
                   format == .raw, let provider = CGDataProvider(data: bytes), let font = CGFont(provider) {
                    return CTFontCreateWithGraphicsFont(font, 1, nil, nil)
                }
            }
        }
        // Quartz supplies the standard Latin PDF faces when a page omits the font program.
        guard Self.standardFaces.contains(name) else { return nil }
        return CTFontCreateWithName(name as CFString, 1, nil)
    }

    private func makeGlyphMap() -> Data? {
        var format = CGPDFDataFormat.raw
        guard let stream = pdfStream(body, "CIDToGIDMap"), let data = CGPDFStreamCopyData(stream, &format),
              format == .raw, CFDataGetLength(data) <= 131072
        else { return nil }
        return data as Data
    }

    private static func glyphNames(_ encoding: CGPDFDictionaryRef) -> [Int: String] {
        guard let array = pdfArray(encoding, "Differences"), CGPDFArrayGetCount(array) <= 512 else { return [:] }
        var result: [Int: String] = [:]
        var code: CGPDFInteger = 0
        for index in 0..<CGPDFArrayGetCount(array) {
            var new: CGPDFInteger = 0
            var name: UnsafePointer<CChar>?
            if CGPDFArrayGetInteger(array, index, &new) {
                code = new
            } else if (0...255).contains(code), CGPDFArrayGetName(array, index, &name), let name {
                result[code] = String(cString: name)
                code += 1
            }
        }
        return result
    }

    private static let standardFaces: Set<String> = [
        "Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
        "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
        "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique"
    ]
}
