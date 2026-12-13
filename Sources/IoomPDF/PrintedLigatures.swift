import CoreGraphics
import Foundation

/// Some PDFs use a separate font for ligatures with control-character codes.
/// PDFKit reports a space instead. Use the embedded single-byte mapping only
/// when the adjacent text operators confirm the same two fragments on paper.
final class PrintedLigatures {
    private let fonts: [String: [UInt8: String]]
    private var font = ""
    private var previous = ""
    private var pending: String?
    private var replacements: [String: Set<String>] = [:]

    private init(fonts: [String: [UInt8: String]]) { self.fonts = fonts }

    static func repair(_ rows: inout [TextLine], on page: CGPDFPage) {
        guard let dictionary = page.dictionary, let resources = pdfDictionary(dictionary, "Resources"),
              let entries = pdfDictionary(resources, "Font") else { return }
        var maps: [String: [UInt8: String]] = [:]
        CGPDFDictionaryApplyBlock(entries, { key, value, _ in
            var object: CGPDFDictionaryRef?
            var format = CGPDFDataFormat.raw
            guard CGPDFObjectGetValue(value, .dictionary, &object), let object,
                  let last = pdfNumber(object, "LastChar"), last < 32,
                  let source = pdfStream(object, "ToUnicode"), let data = CGPDFStreamCopyData(source, &format) as Data?,
                  data.count < 8192, let text = String(data: data, encoding: .ascii) else { return true }
            let glyphs = mapping(text)
            if !glyphs.isEmpty { maps[String(cString: key)] = glyphs }
            return true
        }, nil)
        guard !maps.isEmpty, let table = CGPDFOperatorTableCreate() else { return }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            _ = pdfPopNumber(scanner)
            PrintedLigatures.current(info).font = pdfPopName(scanner).map { String(cString: $0) } ?? ""
        }
        CGPDFOperatorTableSetCallback(table, "BT") { _, info in PrintedLigatures.current(info).reset() }
        CGPDFOperatorTableSetCallback(table, "Tm") { _, info in PrintedLigatures.current(info).reset() }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { PrintedLigatures.current(info).show(string) }
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, info in
            guard let array = pdfPopArray(scanner) else { return }
            for i in 0..<CGPDFArrayGetCount(array) {
                var string: CGPDFStringRef?
                if CGPDFArrayGetString(array, i, &string), let string { PrintedLigatures.current(info).show(string) }
            }
        }
        let decoder = PrintedLigatures(fonts: maps)
        let content = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(content) }
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(decoder).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        guard CGPDFScannerScan(scanner) else { return }
        for i in rows.indices {
            let row = rows[i]
            let text = decoder.repaired(row.text)
            if text != row.text, let corrected = TextLine(text: text, bounds: row.bounds, endsInSoftHyphen: row.endsInSoftHyphen) {
                rows[i] = corrected
                rows[i].printedSource = row.printedSource ?? row.text
            }
        }
    }

    private static func current(_ info: UnsafeMutableRawPointer?) -> PrintedLigatures {
        Unmanaged<PrintedLigatures>.fromOpaque(info!).takeUnretainedValue()
    }

    static func mapping(_ cmap: String) -> [UInt8: String] {
        let pattern = InformationText.pattern(#"<([0-9a-f]{2})>\s*<(fb0[0-4])>"#)
        var result: [UInt8: String] = [:]
        for section in cmap.components(separatedBy: "beginbfchar").dropFirst() {
            guard let end = section.range(of: "endbfchar") else { continue }
            let text = String(section[..<end.lowerBound])
            for match in InformationText.matches(pattern, in: text) {
                guard let key = InformationText.capture(match, 1, in: text).flatMap({ UInt8($0, radix: 16) }),
                      let code = InformationText.capture(match, 2, in: text).flatMap({ UInt32($0, radix: 16) }),
                      let scalar = UnicodeScalar(code) else { continue }
                result[key] = String(scalar).precomposedStringWithCompatibilityMapping
            }
        }
        return result
    }

    private func reset() {
        previous = ""
        pending = nil
    }

    private func show(_ string: CGPDFStringRef) {
        let count = CGPDFStringGetLength(string)
        guard count > 0, count <= 256, let pointer = CGPDFStringGetBytePtr(string) else { reset(); return }
        if count == 1, let glyph = fonts[font]?[pointer.pointee] {
            pending = glyph
            return
        }
        let bytes = UnsafeBufferPointer(start: pointer, count: count)
        let text = String(decoding: bytes, as: UTF8.self)
        if let pending, !previous.isEmpty {
            let right = text.prefix(while: \.isLetter)
            if !right.isEmpty, previous.count + right.count >= 4 {
                replacements[previous + " " + right, default: []].insert(previous + pending + right)
            }
        }
        previous = String(text.reversed().prefix(while: \.isLetter).reversed())
        pending = nil
    }

    private func repaired(_ text: String) -> String {
        var result = text
        for (fragment, variants) in replacements where variants.count == 1 {
            guard let replacement = variants.first, let range = result.range(of: fragment),
                  range.lowerBound == result.startIndex || !result[result.index(before: range.lowerBound)].isLetter,
                  range.upperBound == result.endIndex || !result[range.upperBound].isLetter else { continue }
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }
}
