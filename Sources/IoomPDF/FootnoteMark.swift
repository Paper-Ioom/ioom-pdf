import Foundation

enum FootnoteMark {
    private static let digits = Dictionary(uniqueKeysWithValues: zip("⁰¹²³⁴⁵⁶⁷⁸⁹", "0123456789"))
    private static let superscripts = Dictionary(uniqueKeysWithValues: digits.map { ($1, $0) })
    private static let symbols = "*∗†‡§"
    private static let leadingMark = try! NSRegularExpression(
        pattern: #"^([0-9⁰¹²³⁴⁵⁶⁷⁸⁹]{1,3}|[*∗†‡§•&?‘’'“\"])(\s*)(?=\p{L}(?:\p{L}|\()|\(\p{L})"#
    )
    private static let inlineMark = try! NSRegularExpression(pattern: #"[⁰¹²³⁴⁵⁶⁷⁸⁹]{1,3}|[*∗†‡§]"#)
    private static let inlineNumber = try! NSRegularExpression(
        pattern: #"(?:\p{L}{4,}|[\])])(?:[.!?\"”’])?([0-9]{1,3})(?=$|[\s.,;:!?])"#
    )

    struct Lead {
        let token: String
        let marker: String?
        let body: String
    }

    static func leading(_ line: String) -> Lead? {
        guard let match = leadingMark.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let prefix = Range(match.range, in: line), let tokenRange = Range(match.range(at: 1), in: line)
        else { return nil }
        let token = String(line[tokenRange])
        let marker = canonical(token)
        // This also rejects tokens such as a year or the start of a quoted sentence.
        let attachedNumber = marker.flatMap(Int.init) != nil && line[prefix.upperBound].isUppercase
        guard token.allSatisfy({ symbols.contains($0) || digits[$0] != nil })
                || match.range(at: 2).length > 0 || attachedNumber
        else { return nil }
        return Lead(token: token, marker: marker, body: String(line[prefix.upperBound...]))
    }

    static func canonical(_ token: String) -> String? {
        if token.count == 1, let mark = token.first, symbols.contains(mark) { return token }
        let value = String(token.map { digits[$0] ?? $0 })
        return (1...3).contains(value.count) && value.utf8.allSatisfy { (48...57).contains($0) } ? value : nil
    }

    static func raised(_ marker: String) -> String {
        String(marker.map { superscripts[$0] ?? $0 })
    }

    static func references(in text: String, byline: Bool) -> [(marker: String, range: NSRange)] {
        inlineMark.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), range.lowerBound > text.startIndex,
                  let marker = canonical(String(text[range])) else { return nil }
            let previous = text[text.index(before: range.lowerBound)]
            let next = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            let attached = previous.isLetter || previous.isNumber || previous.isPunctuation
            guard attached || (byline && previous.isWhitespace),
                  next == nil || next?.isWhitespace == true || next?.isPunctuation == true else { return nil }
            if marker == "*" || marker == "∗" { guard byline || previous.isPunctuation else { return nil } }
            if !byline, Int(marker) != nil, previous.isASCII, previous.isLetter,
               text[..<range.lowerBound].reversed().prefix(while: \.isLetter).count < 4 { return nil }
            return (marker, match.range)
        }
    }

    static func raiseNativeReferences(in lines: [TextLine], to notes: [PaperBlock],
                                      geometry: PageGeometry, characters: (CGRect) -> [SpatialCharacter]) -> [TextLine] {
        let markers = Set(notes.compactMap(\.footnoteMarker).filter { Int($0) != nil })
        guard !markers.isEmpty else { return lines }
        return lines.map { line in
            let text = line.text
            let matches = inlineNumber.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                Range(match.range(at: 1), in: text).flatMap { markers.contains(String(text[$0])) ? $0 : nil }
            }
            guard !matches.isEmpty else { return line }
            let glyphs = characters(line.bounds).flatMap { glyph -> [(Character, CGRect)] in
                guard let normalized = TextLine(text: glyph.text, bounds: glyph.bounds) else { return [] }
                return normalized.text.filter { !$0.isWhitespace }.map { ($0, glyph.bounds) }
            }
            let value = NSMutableString(string: text)
            for range in matches.reversed() {
                let original = String(text[range])
                let before = text[..<range.lowerBound].filter { !$0.isWhitespace }
                let after = text[range.upperBound...].filter { !$0.isWhitespace }
                let left = String(before.suffix(6))
                let context = left + original + String(after.prefix(4))
                let sequence = String(glyphs.map(\.0))
                guard let found = sequence.range(of: context),
                      sequence[found.upperBound...].range(of: context) == nil else { continue }
                let start = sequence.distance(from: sequence.startIndex, to: found.lowerBound) + left.count
                guard start >= 2, start + original.count <= glyphs.count else { continue }
                let mark = glyphs[start..<(start + original.count)].reduce(CGRect.null) { $0.union($1.1) }
                let base = glyphs[max(0, start - 6)..<start].filter { $0.0.isLetter }
                    .reduce(CGRect.null) { $0.union($1.1) }
                let crop = mark.union(base).insetBy(dx: -0.5, dy: -0.5).intersection(geometry.bounds)
                guard mark.isFiniteRegion, base.isFiniteRegion, crop.isFiniteRegion, crop.width < 70,
                      let bitmap = try? geometry.render(region: crop, dpi: 324, grayscale: true),
                      let ink = ScanPixels(bitmap, size: crop.size),
                      ink.isRaised(mark.offsetBy(dx: -crop.minX, dy: -crop.minY),
                                   above: base.offsetBy(dx: -crop.minX, dy: -crop.minY)) else { continue }
                value.replaceCharacters(in: NSRange(range, in: text), with: raised(original))
            }
            return TextLine(text: String(value), bounds: line.bounds, endsInSoftHyphen: line.endsInSoftHyphen) ?? line
        }
    }
}

struct ArticleFootnotes {
    private struct Key: Hashable {
        let article: Int
        let marker: String
    }

    private let starts: [PaperRegion]
    private var noteIndices: [Key: [Int]] = [:]
    private var markers: [Int: String] = [:]
    private var backlinks: [Int: [String]] = [:]
    private(set) var texts: [PaperText] = []

    init(pages: [PaperPage]) {
        starts = pages.flatMap { page in
            page.blocks.filter(\.startsArticle).map { PaperRegion(pageIndex: page.index, bounds: $0.bounds) }
        }.sorted(by: Self.isBefore)
        for page in pages {
            for block in page.blocks where block.kind == .footnote {
                guard let text = block.text else { continue }
                let region = PaperRegion(pageIndex: page.index, bounds: block.bounds)
                let index = texts.count
                texts.append(PaperText(text: text, regions: [region]))
                if let marker = block.footnoteMarker {
                    markers[index] = marker
                    noteIndices[Key(article: scope(region), marker: marker), default: []].append(index)
                }
            }
        }
    }

    var links: [PaperFootnoteLink] {
        texts.indices.compactMap { index in
            markers[index].map { marker in
                PaperFootnoteLink(index: index, identifier: Self.noteID(index), marker: marker,
                                  backlinks: backlinks[index] ?? [])
            }
        }
    }

    mutating func references(in text: PaperText, byline: Bool) -> [PaperReference] {
        guard !noteIndices.isEmpty, let region = text.regions.first else { return [] }
        let article = scope(region)
        let page = region.pageIndex
        return FootnoteMark.references(in: text.text, byline: byline).compactMap { hit in
            let key = Key(article: article, marker: hit.marker)
            guard let indices = noteIndices[key] else { return nil }
            let samePage = indices.filter { texts[$0].regions[0].pageIndex == page }
            let nearby = samePage.isEmpty ? indices.filter { abs(texts[$0].regions[0].pageIndex - page) == 1 } : samePage
            guard nearby.count == 1, let index = nearby.first else { return nil }
            let id = Self.noteID(index)
            let anchor = "fnref-\(index + 1)-\((backlinks[index]?.count ?? 0) + 1)"
            backlinks[index, default: []].append(anchor)
            return PaperReference(target: id, range: hit.range,
                                  note: PaperFootnoteReference(marker: hit.marker, identifier: anchor))
        }
    }

    private func scope(_ region: PaperRegion) -> Int {
        starts.lastIndex { Self.isBefore($0, region) }.map { $0 + 1 } ?? 0
    }

    private static func isBefore(_ a: PaperRegion, _ b: PaperRegion) -> Bool {
        a.pageIndex == b.pageIndex ? a.bounds.minY < b.bounds.minY : a.pageIndex < b.pageIndex
    }

    private static func noteID(_ index: Int) -> String { "fn-\(index + 1)" }
}
