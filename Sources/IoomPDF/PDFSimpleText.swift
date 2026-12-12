import CoreGraphics
import Foundation

/// A page-local collector for horizontal, single-byte text. Its output is
/// provisional until the entire content stream has passed the checks below.
final class PDFSimpleText {
    struct Font {
        let ascent: CGFloat
        let descent: CGFloat
        let mapping: [String?]
        let isMathSymbol: Bool
        let customSpace: Bool

        func isSpace(_ code: Int) -> Bool {
            mapping[code] == " " || mapping[code] == "\u{00A0}"
        }

        init?(_ dictionary: CGPDFDictionaryRef) {
            guard ["Type1", "TrueType"].contains(pdfName(dictionary, "Subtype")),
                  let descriptor = pdfDictionary(dictionary, "FontDescriptor"),
                  let up = pdfNumber(descriptor, "Ascent"), (300...1500).contains(up),
                  let down = pdfNumber(descriptor, "Descent"), (-600 ..< 0).contains(down),
                  let first = pdfNumber(dictionary, "FirstChar"), (0...255).contains(first),
                  let widths = pdfArray(dictionary, "Widths"),
                  (1...(256 - Int(first))).contains(CGPDFArrayGetCount(widths)) else { return nil }
            ascent = up / 1000
            descent = down / 1000
            let family = pdfName(dictionary, "BaseFont").split(separator: "+").last ?? ""
            isMathSymbol = family.hasPrefix("CMMI") || family.hasPrefix("CMSY")
            if let stream = pdfStream(dictionary, "ToUnicode") {
                guard let table = Self.unicodeMap(stream) else { return nil }
                mapping = table
            } else {
                guard !pdfHas(dictionary, "ToUnicode") else { return nil }
                if pdfName(dictionary, "Encoding") == "WinAnsiEncoding" {
                    mapping = Self.ascii
                } else {
                    guard let encoding = pdfDictionary(dictionary, "Encoding"),
                          let table = Self.differences(encoding) else { return nil }
                    mapping = table
                }
            }
            customSpace = pdfName(dictionary, "Subtype") == "TrueType" && mapping[32] != " "
        }

        private static let ascii: [String?] = (0...255).map {
            (32...126).contains($0) ? String(UnicodeScalar($0)!) : nil
        }

        // TeX often specifies glyph names at nonstandard byte positions.
        // Never infer a missing mapping from the byte's numeric value.
        private static let names: [String: String] = [
            "space": " ", "quotedbl": "\"", "quoteright": "’", "quoteleft": "‘",
            "quotedblleft": "“", "quotedblright": "”", "parenleft": "(", "parenright": ")",
            "bracketleft": "[", "bracketright": "]", "comma": ",", "period": ".", "colon": ":",
            "semicolon": ";", "hyphen": "-", "endash": "–", "emdash": "—", "question": "?",
            "slash": "/", "underscore": "_", "plus": "+", "ampersand": "&", "percent": "%",
            "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
            "six": "6", "seven": "7", "eight": "8", "nine": "9", "fi": "fi", "fl": "fl",
            "Ccedilla": "Ç", "ccedilla": "ç", "adieresis": "ä", "odieresis": "ö",
            "udieresis": "ü", "Lslash": "Ł", "numbersign": "#", "bullet": "•",
            "equal": "=", "asterisk": "*", "at": "@", "dieresis": "¨"
        ]

        private static func differences(_ encoding: CGPDFDictionaryRef) -> [String?]? {
            guard let array = pdfArray(encoding, "Differences"), CGPDFArrayGetCount(array) <= 512 else { return nil }
            var result = [String?](repeating: nil, count: 256)
            var code: CGPDFInteger = -1
            for i in 0..<CGPDFArrayGetCount(array) {
                var start: CGPDFInteger = 0
                if CGPDFArrayGetInteger(array, i, &start) {
                    guard start >= code, (0...255).contains(start) else { return nil }
                    code = start
                } else {
                    var value: UnsafePointer<CChar>?
                    guard (0...255).contains(code), CGPDFArrayGetName(array, i, &value), let value else { return nil }
                    let name = String(cString: value)
                    result[code] = name.utf8.count == 1 && name.first?.isLetter == true ? name : names[name]
                    code += 1
                }
            }
            return result
        }

        // Only explicit byte -> BMP entries and sequential ranges. Reject
        // inheritance, arrays, overlapping codes and partial mappings in use.
        private static func unicodeMap(_ stream: CGPDFStreamRef) -> [String?]? {
            var format = CGPDFDataFormat.raw
            guard let dict = CGPDFStreamGetDictionary(stream), !pdfHas(dict, "UseCMap"),
                  let length = pdfNumber(dict, "Length"), (1...32768).contains(length),
                  let data = CGPDFStreamCopyData(stream, &format), format == .raw,
                  CFDataGetLength(data) <= 32768,
                  let source = String(data: data as Data, encoding: .ascii) else { return nil }
            return unicodeMap(source)
        }

        static func unicodeMap(_ source: String) -> [String?]? {
            guard !source.contains("usecmap"), !source.contains("begincid") else { return nil }
            // CMaps are ASCII. Parse hex digits directly, without constructing
            // a string or running a Unicode iterator for each number.
            typealias Token = ArraySlice<UInt8>
            func number(_ digits: Token, radix: Int) -> Int? {
                guard !digits.isEmpty, digits.count <= 4 else { return nil }
                var value = 0
                for digit in digits {
                    let part: UInt8
                    switch digit {
                    case 48...57: part = digit - 48
                    case 65...70: part = digit - 55
                    case 97...102: part = digit - 87
                    default: return nil
                    }
                    guard part < radix else { return nil }
                    value = value * radix + Int(part)
                }
                return value
            }
            func hex(_ token: Token) -> Token? {
                guard token.first == 60, token.last == 62 else { return nil }
                return token.dropFirst().dropLast()
            }
            func byte(_ token: Token) -> Int? {
                guard let digits = hex(token), digits.count == 2 else { return nil }
                return number(digits, radix: 16)
            }
            var table = [String?](repeating: nil, count: 256)
            enum Section { case chars, ranges }
            var section: Section?
            var left = 0
            let bytes = Array(source.utf8)
            for raw in bytes.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
                let words = raw.prefix(while: { $0 != 37 }).split(whereSeparator: { $0 == 32 || $0 == 9 || $0 == 12 })
                guard let last = words.last else { continue }
                if let kind = section {
                    let range = kind == .ranges
                    if left == 0 {
                        guard words.count == 1, last.elementsEqual((range ? "endbfrange" : "endbfchar").utf8)
                        else { return nil }
                        section = nil
                        continue
                    }
                    guard words.count == (range ? 3 : 2), let start = byte(words[0]),
                          let digits = hex(last), !digits.isEmpty, digits.count <= 16, digits.count % 4 == 0
                    else { return nil }
                    if range {
                        guard let end = byte(words[1]), end >= start,
                              digits.count == 4, let value = number(digits, radix: 16) else { return nil }
                        for code in start...end {
                            guard table[code] == nil, let scalar = UnicodeScalar(value + code - start) else { return nil }
                            table[code] = String(scalar)
                        }
                    } else {
                        guard table[start] == nil else { return nil }
                        var text = ""
                        var remaining = digits
                        while !remaining.isEmpty {
                            guard let n = number(remaining.prefix(4), radix: 16), let scalar = UnicodeScalar(n)
                            else { return nil }
                            text.unicodeScalars.append(scalar)
                            remaining = remaining.dropFirst(4)
                        }
                        table[start] = text
                    }
                    left -= 1
                } else if last.elementsEqual("beginbfchar".utf8) || last.elementsEqual("beginbfrange".utf8) {
                    guard words.count == 2, let n = number(words[0], radix: 10), (1...256).contains(n)
                    else { return nil }
                    section = last.elementsEqual("beginbfchar".utf8) ? .chars : .ranges
                    left = n
                } else if words.contains(where: {
                    $0.elementsEqual("beginbfchar".utf8) || $0.elementsEqual("beginbfrange".utf8)
                }) { return nil }
            }
            guard section == nil else { return nil }
            for i in table.indices {
                // Horizontal Latin text, punctuation and mapped Greek math symbols.
                if let s = table[i], !s.unicodeScalars.allSatisfy({
                    (32...126).contains($0.value) || (160...591).contains($0.value)
                        || (0x0391...0x03D6).contains($0.value) || $0.value == 0x2212
                        || (0x2010...0x2027).contains($0.value)
                        || (0xFB00...0xFB04).contains($0.value)
                }) { table[i] = nil }
            }
            return table
        }
    }

    private let geometry: PageGeometry
    private var lines: [TextLine] = []
    private var buffer = ""
    private var row = CGRect.null
    private var fragments: [(String, CGRect)] = []
    private var baseline: CGFloat = 0
    private var accent = false
    private var afterMathSymbol = false
    private var wideGaps = 0
    private var ambiguousRow = false
    private var imageCount = 0
    private var wideImageCount = 0
    private var formCount = 0
    private var remainingBytes = 32_768

    init?(geometry: PageGeometry) {
        guard geometry.page.rotationAngle == 0,
              let resources = pdfPageResources(geometry.page),
              let fonts = pdfDictionary(resources, "Font"),
              (1...12).contains(CGPDFDictionaryGetCount(fonts)) else { return nil }
        self.geometry = geometry
    }

    // Read the placement only. Repeated wide charts need the original PDFKit
    // attachment boxes for Vision, so keep that page on the normal path.
    func image(_ transform: CGAffineTransform) -> Bool {
        imageCount += 1
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let box = geometry.upright(unit.applying(transform)).intersection(geometry.bounds)
        guard imageCount <= 64, box.isFiniteRegion else { return false }
        if box.width > geometry.size.width * 0.5 { wideImageCount += 1 }
        return wideImageCount < 2
    }

    func reserveForm() -> Bool {
        formCount += 1
        return formCount <= 4
    }

    // Count even whitespace-only runs, which advance the text position but
    // may never produce a visible line.
    func reserveRun(_ length: Int) -> Bool {
        guard length <= remainingBytes, lines.count < 512 else { return false }
        remainingBytes -= length
        return true
    }

    func append(_ bytes: UnsafePointer<UInt8>, length: Int, font: Font,
                matrix: CGAffineTransform, size: CGFloat, start: CGFloat, end: CGFloat) -> Bool {
        let em = matrix.d * size
        guard matrix.b == 0, matrix.c == 0, (4...64).contains(em),
              (0.85...1.15).contains(matrix.a / matrix.d), end > start else { return false }
        let x = matrix.tx + start * matrix.a
        let y = matrix.ty
        let right = matrix.tx + end * matrix.a
        let box = CGRect(x: x, y: y + font.descent * em, width: right - x,
                         height: (font.ascent - font.descent) * em)
        guard box.isFiniteRegion, geometry.bounds.contains(geometry.upright(box)) else { return false }
        if !row.isNull {
            let gap = x - row.maxX
            if abs(y - baseline) > 0.01 * em {
                guard abs(y - baseline) > 0.72 * em else { return false }
                flush()
            } else if gap > 0.75 * em {
                guard fragments.count < 32, gap < 32 * em else { return false }
                if gap >= 2 * em { wideGaps += 1 }
                fragments.append((buffer, row))
                buffer = ""
                row = .null
            } else if gap > (afterMathSymbol ? 0.4 : 0.13) * em {
                // With remapped space codes a small positive advance may be
                // kerning. An explicit space on either side settles the gap.
                if buffer.last?.isWhitespace != true, !font.isSpace(Int(bytes[0])) {
                    if font.customSpace && gap < 0.25 * em { return false }
                    buffer.append(" ")
                }
            } else if gap < -0.16 * em && !(accent && gap > -0.55 * em) {
                return false
            }
        }
        for i in 0..<length {
            guard let s = font.mapping[Int(bytes[i])] else { return false }
            buffer += s
        }
        accent = length == 1 && (buffer.last == "´" || buffer.last == "¨")
        // TeX math symbols carry extra side bearings. Preserve a normal
        // word break after a separate Latin identifier such as m in m = 8.
        afterMathSymbol = font.isMathSymbol && !(buffer.last.map { $0.isASCII && $0.isLetter } ?? false)
        if row.isNull { baseline = y }
        row = row.union(box)
        return true
    }

    private func flush() {
        guard !row.isNull else { return }
        // A single jump may cross the column gutter. Keep repeated cell
        // and panel gaps as separate fragments for layout analysis.
        if wideGaps == 1 { ambiguousRow = true }
        wideGaps = 0
        // A word in italics can have shorter ascent and descent than the
        // preceding roman text. All pieces share the same line height.
        let extent = fragments.reduce(row) { $0.union($1.1) }
        fragments.append((buffer, row))
        for (text, box) in fragments {
            let frame = CGRect(x: box.minX, y: extent.minY, width: box.width, height: extent.height)
            if let line = TextLine(text: text, bounds: geometry.upright(frame).intersection(geometry.bounds)) {
                lines.append(line)
            }
        }
        fragments.removeAll(keepingCapacity: true)
        row = .null
        buffer.removeAll(keepingCapacity: true)
    }

    func finish() -> [TextLine]? {
        flush()
        guard !ambiguousRow, !lines.isEmpty, lines.count <= 512 else { return nil }
        if imageCount > 0 {
            // Body text alongside a smaller figure caption can be interleaved
            // in the content stream. Leave tight, overlapping bands to PDFKit.
            let ordered = lines.map(\.bounds).sorted { $0.midY < $1.midY }
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                let height = min(a.height, b.height)
                let gap = max(a.minX - b.maxX, b.minX - a.maxX)
                if gap > 0, gap < height * 1.5, a.maxY > b.minY,
                   abs(a.height - b.height) > height * 0.08 { return nil }
            }
        }
        return lines
    }
}
