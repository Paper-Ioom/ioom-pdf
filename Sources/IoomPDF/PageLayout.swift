import CoreGraphics
import Foundation

struct TextLine {
    let text: String
    let bounds: CGRect
    let endsInSoftHyphen: Bool
    /// Original text when the evidence copy contains a repaired accent or ligature.
    var printedSource: String?
    /// OCR word boxes in text order, retained only for layout inference.
    var wordBoxes: [CGRect]?

    private static let substitutions = CharacterSet(charactersIn: "\u{FB00}\u{FB01}\u{FB02}\u{FB03}\u{FB04}\u{00AD}")

    var startsBullet: Bool {
        guard let first = text.first, !first.isASCII else { return false }
        return "•◦▪‣●➢➤⮚►▶".contains(first)
    }

    init?(text: String, bounds: CGRect, endsInSoftHyphen: Bool = false) {
        guard bounds.isFiniteRegion, !text.isEmpty else { return nil }
        self.bounds = bounds
        // Most selections are already clean. Do not allocate a copy for
        // every fragment, paragraph, and running header on an ASCII page.
        if Self.isCleanASCII(text) {
            self.text = text
            self.endsInSoftHyphen = endsInSoftHyphen
            return
        }
        var value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.endsInSoftHyphen = endsInSoftHyphen || value.hasSuffix("\u{00AD}")
        if value.rangeOfCharacter(from: Self.substitutions) != nil {
            value = value.replacingOccurrences(of: "\u{FB00}", with: "ff")
                .replacingOccurrences(of: "\u{FB01}", with: "fi")
                .replacingOccurrences(of: "\u{FB02}", with: "fl")
                .replacingOccurrences(of: "\u{FB03}", with: "ffi")
                .replacingOccurrences(of: "\u{FB04}", with: "ffl")
                .replacingOccurrences(of: "\u{00AD}", with: "")
        }
        // PDFKit can expose an image attachment as a line covering the entire image.
        guard value.contains(where: { $0 != "\u{FFFC}" && !$0.isWhitespace }) else { return nil }
        self.text = value
    }

    private static func isCleanASCII(_ text: String) -> Bool {
        var space = true
        for byte in text.utf8 {
            if byte < 32 || byte >= 128 || (space && byte == 32) { return false }
            space = byte == 32
        }
        return !space
    }
}

public struct PageReadingBand: Codable {
    public let bounds: CGRect
    /// First column gap, retained for existing single- and two-column consumers.
    public let gutter: CGFloat?
    /// All column gaps from left to right, present for three or more columns.
    public let gutters: [CGFloat]?

    public var columnCount: Int { (gutters?.count ?? (gutter == nil ? 0 : 1)) + 1 }
    var dividers: [CGFloat] { gutters ?? gutter.map { [$0] } ?? [] }

    init(bounds: CGRect, gutter: CGFloat?) {
        self.bounds = bounds
        self.gutter = gutter
        self.gutters = nil
    }

    init(bounds: CGRect, gutters: [CGFloat]) {
        self.bounds = bounds
        self.gutter = gutters.first
        self.gutters = gutters.count > 1 ? gutters : nil
    }

    func column(for rect: CGRect) -> Int? {
        guard let gutter else { return 0 }
        if let gutters {
            if gutters.contains(where: { rect.minX < $0 - 8 && rect.maxX > $0 + 8 }) { return nil }
            return gutters.firstIndex(where: { rect.midX < $0 }) ?? gutters.count
        }
        if rect.minX < gutter - 8 && rect.maxX > gutter + 8 { return nil }
        return rect.midX < gutter ? 0 : 1
    }
}

struct PageLayout {
    struct Lane {
        let minX: CGFloat
        let maxX: CGFloat

        var width: CGFloat { maxX - minX }
        var midX: CGFloat { (minX + maxX) / 2 }
    }

    private static let section = try! NSRegularExpression(
        pattern: #"^(\d+(?:\.\d+){0,5})\.?\s+(?:\p{Lu}|\p{Han})"#
    )
    private static let specialHeading: Set<String> = ["abstract", "acknowledgments", "acknowledgements",
                                                       "appendix", "references", "bibliography"]
    private static let articleByline = try! NSRegularExpression(pattern: #"^By\s+\p{L}[\p{L} .,'’*∗†\-]+$"#,
                                                                 options: .caseInsensitive)
    private static let articleAffiliation = try! NSRegularExpression(
        pattern: #"\b(?:university|college|department|institute|academy|laboratory)\b"#, options: .caseInsensitive
    )
    private static let ruleTitle = try! NSRegularExpression(pattern: #"^Rule\s+\d{1,2}\s*[:：]\s+"#,
                                                          options: .caseInsensitive)
    private static let pageCounter = try! NSRegularExpression(pattern: #"^\d{1,4}\s*/\s*\d{1,4}$"#)

    let size: CGSize
    let lines: [TextLine]
    let sourceLines: [TextLine]
    let bodyHeight: CGFloat
    let columns: [Lane]
    let fullWidth: Lane
    let split: CGFloat?
    let topLimit: CGFloat
    let bottomLimit: CGFloat
    private let reflow: WordReflow

    init(lines: [TextLine], size: CGSize, topLimit: CGFloat = 0, bottomLimit: CGFloat? = nil,
         preferredGutter: CGFloat? = nil, ligatureSource: CGPDFPage? = nil) {
        var lines = Self.uniqueSourceLines(lines)
        self.size = size
        self.topLimit = topLimit
        self.bottomLimit = bottomLimit ?? size.height
        self.reflow = WordReflow(lines.contains { $0.endsInSoftHyphen || $0.text.hasSuffix("-") || $0.text.hasSuffix("‐") }
            ? lines.map(\.text) : [])
        let prose = lines.filter { $0.text.count >= 32 && $0.bounds.height < 30 }
        let sample = prose.isEmpty ? lines : prose
        bodyHeight = Self.quantile(sample.map(\.bounds.height), at: 0.5) ?? 10
        lines = Self.trimSharedDelimiters(lines, height: bodyHeight)
        self.sourceLines = lines
        fullWidth = Self.textExtent(sample, default: Lane(minX: 0, maxX: size.width))
        if let gutter = preferredGutter ?? Self.findGutter(prose, width: size.width)
            ?? Self.findTableGutter(lines, width: size.width, bodyHeight: bodyHeight) {
            self.split = gutter
            columns = [
                Self.textExtent(prose.filter { $0.bounds.maxX < gutter + 3 },
                                default: Lane(minX: 0, maxX: gutter)),
                Self.textExtent(prose.filter { $0.bounds.minX > gutter - 3 },
                                default: Lane(minX: gutter, maxX: size.width))
            ]
        } else {
            split = nil
            columns = [fullWidth]
        }
        var merged = Self.mergeFragments(lines, split: split).filter { !Self.isPageNumber($0, height: size.height) }
        // A font change at the ligature can split one word across two PDF selections.
        if let ligatureSource { PrintedLigatures.repair(&merged, on: ligatureSource) }
        self.lines = merged
    }

    func column(for rect: CGRect) -> Int? {
        guard let split else { return 0 }
        let crossesGutter = rect.minX < split - 8 && rect.maxX > split + 8
        return crossesGutter ? nil : (rect.midX < split ? 0 : 1)
    }

    func blocks(visuals: [PaperBlock], firstPage: Bool) -> [PaperBlock] {
        compose(visuals: visuals, firstPage: firstPage).blocks
    }

    func compose(visuals: [PaperBlock], firstPage: Bool, classifyLocalTitles: Bool = false,
                 recognizeScannedNotes: (([TextLine], [CGFloat]) -> ScanFootnotes.Result)? = nil,
                 markNativeReferences: (([TextLine], [PaperBlock]) -> [TextLine])? = nil,
                 headingFont: ((TextLine) -> HeadingFont?)? = nil, hasContentsTitle: Bool = false,
                 bylineBand: Range<CGFloat>? = nil, frontTitle: CGRect? = nil,
                 columnCharacters: ((CGRect) -> [SpatialCharacter])? = nil)
        -> (blocks: [PaperBlock], bands: [PageReadingBand]) {
        struct Item {
            let bounds: CGRect
            let line: TextLine?
            let block: PaperBlock?
        }

        let surviving = sourceLines.filter { line in
            !visuals.contains { visual in
                let center = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
                return visual.bounds.contains(center) || visual.captionBounds?.contains(center) == true
                    || visual.noteBounds?.contains(center) == true
            }
        }
        let objects = visuals.map { block in
            let bounds = block.captionBounds.map { block.bounds.union($0) } ?? block.bounds
            return Item(bounds: bounds, line: nil, block: block)
        }
        let base = readingBands(lines: surviving, objects: objects.map(\.bounds))
        let flow = parallelColumns(in: surviving, bands: base, objects: objects.map(\.bounds), characters: columnCharacters)
        let bands = flow.bands
        let freeLines = bands.flatMap { band in
            Self.mergeFragments(flow.lines.filter { owns($0.bounds, in: band) }, split: band.gutter,
                                gutters: band.gutters, joinInlineSymbols: true)
        }
            .filter { !Self.isPageNumber($0, height: size.height) }
        let local = classifyLocalTitles ? localArticleHeaders(in: freeLines) : (blocks: [], rows: Set<Int>())
        let rules = numberedRuleHeadings(in: freeLines)
        let claimed = local.rows.union(rules.rows)
        var body = freeLines.enumerated().filter { !claimed.contains($0.offset) }.map(\.element)
        let notes: [PaperBlock]
        if let recognizeScannedNotes {
            let scanned = recognizeScannedNotes(body, local.blocks.filter(\.startsArticle).map(\.bounds.minY))
            body = scanned.body
            notes = scanned.notes
        } else {
            notes = footnotes(in: body)
        }
        body = body.filter { line in
            !notes.contains { $0.bounds.contains(CGPoint(x: line.bounds.midX, y: line.bounds.midY)) }
        }
        if !notes.isEmpty, let markNativeReferences { body = markNativeReferences(body, notes) }
        let headings = recognizeHeadings(in: body, bands: bands, firstPage: firstPage,
                                         hasContentsTitle: hasContentsTitle, bylineBand: bylineBand,
                                         captions: visuals.compactMap(\.captionBounds), font: headingFont,
                                         columnHeaders: flow.headers, frontTitle: frontTitle)
        let items = body.enumerated().compactMap { index, line in
            headings.rows.contains(index) ? nil : Item(bounds: line.bounds, line: line, block: nil)
        } + objects + (local.blocks + rules.blocks + headings.blocks).map { Item(bounds: $0.bounds, line: nil, block: $0) }
        let sorted = items.sorted {
            if abs($0.bounds.midY - $1.bounds.midY) < 0.001 { return $0.bounds.minX < $1.bounds.minX }
            return $0.bounds.midY < $1.bounds.midY
        }
        var result: [PaperBlock] = []
        var paragraph: [TextLine] = []
        var paragraphBounds = CGRect.null
        var paragraphColumn: Int?

        func flush() {
            guard !paragraph.isEmpty else { return }
            result.append(PaperBlock(.paragraph, bounds: paragraphBounds, text: joinProse(paragraph),
                                     endsInSoftHyphen: paragraph.last?.endsInSoftHyphen == true,
                                     sourceLines: paragraph.count > 1 ? paragraph : nil))
            paragraph.removeAll(keepingCapacity: true)
            paragraphBounds = .null
        }

        func append(_ item: Item, in band: PageReadingBand) {
            if let block = item.block {
                flush()
                result.append(block)
                return
            }
            guard let line = item.line else { return }
            let column = band.column(for: line.bounds)
            if let previous = paragraph.last {
                let gap = line.bounds.minY - previous.bounds.maxY
                let inset = line.bounds.minX - previous.bounds.minX
                let hangingIndent = paragraph.first?.startsBullet == true
                let continuesWord = reflow.repair(previous.text, next: line.text,
                                                   soft: previous.endsInSoftHyphen, requireEvidence: true) != nil
                let indent = inset > bodyHeight * 0.7 && inset < bodyHeight * 4 && !hangingIndent && !continuesWord
                let listStart = line.startsBullet || line.text.hasPrefix("– ")
                let sameBaseline = abs(line.bounds.midY - previous.bounds.midY) < min(5.8, bodyHeight * 0.65)
                if column != paragraphColumn || listStart
                    || (!sameBaseline && (gap > max(5, bodyHeight * 0.66) || gap < -bodyHeight || indent)) {
                    flush()
                }
            }
            paragraph.append(line)
            paragraphBounds = paragraphBounds.union(line.bounds)
            paragraphColumn = column
        }

        for band in bands {
            let bandItems = sorted.filter { owns($0.bounds, in: band) }
            if band.gutter == nil {
                for item in bandItems { append(item, in: band) }
                flush()
                continue
            }
            let spanning = bandItems.filter { band.column(for: $0.bounds) == nil }
            var lanes = Array(repeating: [Item](), count: band.columnCount)
            for item in bandItems {
                if let column = band.column(for: item.bounds) { lanes[column].append(item) }
            }
            var offsets = Array(repeating: 0, count: lanes.count)
            for boundary in spanning {
                for lane in lanes.indices {
                    while offsets[lane] < lanes[lane].count,
                          lanes[lane][offsets[lane]].bounds.midY < boundary.bounds.midY {
                        append(lanes[lane][offsets[lane]], in: band)
                        offsets[lane] += 1
                    }
                    flush()
                }
                append(boundary, in: band)
                flush()
            }
            for lane in lanes.indices {
                for item in lanes[lane].dropFirst(offsets[lane]) { append(item, in: band) }
                flush()
            }
        }
        let visibleBands = bands.filter { band in sorted.contains { owns($0.bounds, in: band) } }
        return (result + notes, visibleBands)
    }

    private func owns(_ rect: CGRect, in band: PageReadingBand) -> Bool {
        rect.midY >= band.bounds.minY && rect.midY < band.bounds.maxY
    }

    private func localArticleHeaders(in lines: [TextLine]) -> (blocks: [PaperBlock], rows: Set<Int>) {
        var blocks: [PaperBlock] = []
        var claimed: Set<Int> = []
        func centered(_ line: TextLine) -> Bool {
            abs(line.bounds.midX - fullWidth.midX) < size.width * 0.09
        }
        for index in lines.indices.dropFirst() {
            let byline = lines[index]
            let range = NSRange(byline.text.startIndex..., in: byline.text)
            guard centered(byline), byline.text.count <= 75,
                  Self.articleByline.firstMatch(in: byline.text, range: range) != nil else { continue }

            var start = index
            for prior in (max(0, index - 3)..<index).reversed() {
                let line = lines[prior]
                let gap = lines[start].bounds.minY - line.bounds.maxY
                let letters = line.text.filter(\.isLetter)
                guard !claimed.contains(prior), centered(line), gap < bodyHeight * 2, gap >= -2,
                      letters.count >= 7, letters.allSatisfy(\.isUppercase),
                      !line.text.contains(where: \.isNumber) else { break }
                start = prior
            }
            guard start < index else { continue }
            let title = Array(lines[start..<index])
            let titleBounds = title.reduce(CGRect.null) { $0.union($1.bounds) }
            blocks.append(PaperBlock(.heading, bounds: titleBounds, text: joinProse(title), headingLevel: 2,
                                     startsArticle: true))
            blocks.append(PaperBlock(.byline, bounds: byline.bounds, text: byline.text))
            claimed.formUnion(start...index)
            if lines.indices.contains(index + 1) {
                let affiliation = lines[index + 1]
                let range = NSRange(affiliation.text.startIndex..., in: affiliation.text)
                if centered(affiliation), affiliation.bounds.minY - byline.bounds.maxY < bodyHeight * 2,
                   Self.articleAffiliation.firstMatch(in: affiliation.text, range: range) != nil {
                    blocks.append(PaperBlock(.affiliation, bounds: affiliation.bounds, text: affiliation.text))
                    claimed.insert(index + 1)
                }
            }
        }
        return (blocks, claimed)
    }

    private func numberedRuleHeadings(in lines: [TextLine]) -> (blocks: [PaperBlock], rows: Set<Int>) {
        var blocks: [PaperBlock] = []
        var claimed: Set<Int> = []
        for index in lines.indices where !claimed.contains(index) {
            let line = lines[index]
            let range = NSRange(line.text.startIndex..., in: line.text)
            guard line.text.first == "R", line.bounds.height >= bodyHeight * 1.09,
                  Self.ruleTitle.firstMatch(in: line.text, range: range) != nil else { continue }
            var title = [line]
            claimed.insert(index)
            if lines.indices.contains(index + 1), line.bounds.width > fullWidth.width * 0.63 {
                let next = lines[index + 1]
                let gap = next.bounds.minY - line.bounds.maxY
                if gap >= -1, gap <= bodyHeight * 0.56, abs(next.bounds.minX - line.bounds.minX) < 4,
                   abs(next.bounds.height - line.bounds.height) < line.bounds.height * 0.105,
                   next.bounds.width < line.bounds.width * 0.7, !next.text.contains(":") {
                    title.append(next)
                    claimed.insert(index + 1)
                }
            }
            let bounds = title.reduce(CGRect.null) { $0.union($1.bounds) }
            blocks.append(PaperBlock(.heading, bounds: bounds, text: joinProse(title), headingLevel: 2))
        }
        return (blocks, claimed)
    }

    private func readingBands(lines: [TextLine], objects: [CGRect]) -> [PageReadingBand] {
        let page = CGRect(origin: .zero, size: size)
        let prose = lines.filter { $0.text.count >= 30 && $0.bounds.height < max(24, bodyHeight * 2) }
        if split == nil, let gutter = referenceColumnGap(in: lines) {
            // A spanning item is still ordered between the columns by the band composer.
            return [PageReadingBand(bounds: page, gutter: gutter)]
        }
        let defaultBand = PageReadingBand(bounds: page, gutter: split)
        // Use the physical text width rather than the length of a heading or a narrow footnote.
        let width = max(fullWidth.width, size.width * 0.68)
        let margin = width * 0.23
        let separators = (prose.map(\.bounds) + objects).filter { box in
            box.width >= width * 0.58 && box.minX <= fullWidth.minX + margin && box.maxX >= fullWidth.maxX - margin
        }.sorted { $0.minY < $1.minY }
        var spans: [CGRect] = []
        for box in separators {
            if let last = spans.last, box.minY <= last.maxY + max(5, bodyHeight * 0.7) {
                spans[spans.count - 1] = last.union(box)
            } else {
                spans.append(box)
            }
        }

        // A broad run or float separates adjacent tiers, even if the gutters above and below differ.
        var cuts: [CGFloat] = [0, size.height]
        for span in spans {
            cuts.append(max(0, span.minY - 0.5))
            cuts.append(min(size.height, span.maxY + 0.5))
        }
        let footprints = (lines.map(\.bounds) + objects).sorted { $0.minY < $1.minY }
        var bottom: CGFloat = 0
        for box in footprints {
            if bottom > 0, box.minY - bottom > max(24, bodyHeight * 2.7) {
                cuts.append((box.minY + bottom) / 2)
            }
            bottom = max(bottom, box.maxY)
        }
        cuts = Array(Set(cuts)).sorted()

        var bands: [PageReadingBand] = []
        for (top, end) in zip(cuts, cuts.dropFirst()) {
            let bandBounds = CGRect(x: 0, y: top, width: size.width, height: end - top)
            let sample = prose.filter { $0.bounds.midY >= top && $0.bounds.midY < end }
            let local = Self.findGutter(sample, width: size.width, positions: [0.30, 0.34, 0.38, 0.42, 0.46,
                                                                              0.50, 0.54, 0.58, 0.62, 0.66, 0.70])
            let fullWidth = spans.contains { $0.minY <= bandBounds.midY && $0.maxY >= bandBounds.midY }
            let gutter = local.map { guess in
                split.flatMap { abs($0 - guess) < 10 ? $0 : nil } ?? guess
            } ?? (fullWidth ? nil : split)
            if let last = bands.last, last.gutter == gutter {
                bands[bands.count - 1] = PageReadingBand(bounds: last.bounds.union(bandBounds), gutter: gutter)
            } else {
                bands.append(PageReadingBand(bounds: bandBounds, gutter: gutter))
            }
        }
        return bands.contains { $0.gutter != nil } ? bands : [defaultBand]
    }

    /// A damaged PDFKit selection can span both columns and almost the entire page.
    /// A vector redraw can recover its native line box without changing the text.
    static func recoverSpanningFragment(in lines: [TextLine], size: CGSize,
                                        redrawnLines: () -> [TextLine]) -> [TextLine] {
        let middle = size.width / 2
        let damaged = lines.indices.filter {
            let line = lines[$0]
            return line.bounds.height > size.height * 0.5 && line.bounds.minX < middle - 8
                && line.bounds.maxX > middle + 8 && line.text.count <= 24
        }
        guard !damaged.isEmpty,
              let gutter = findGutter(lines.filter { $0.text.count >= 20 && $0.bounds.height < size.height * 0.06 },
                                      width: size.width) else { return lines }
        let redrawn = redrawnLines()
        let page = CGRect(origin: .zero, size: size)
        var result = lines
        for index in damaged {
            let original = lines[index]
            guard original.bounds.minX < gutter - 8, original.bounds.maxX > gutter + 8,
                  !lines.indices.contains(where: { $0 != index && lines[$0].text == original.text }) else { continue }
            let matches = redrawn.filter { $0.text == original.text }
            guard matches.count == 1, let match = matches.first, page.contains(match.bounds),
                  match.bounds.height < size.height * 0.06,
                  match.bounds.maxX < gutter || match.bounds.minX > gutter,
                  let relocated = TextLine(text: original.text, bounds: match.bounds,
                                           endsInSoftHyphen: original.endsInSoftHyphen) else { continue }
            result[index] = relocated
        }
        return result
    }

    private func referenceColumnGap(in lines: [TextLine]) -> CGFloat? {
        guard lines.contains(where: { $0.text.count < 36 && PaperSectionKind.fromHeading($0.text) == .references })
        else { return nil }
        let center = size.width / 2
        let prose = lines.filter {
            $0.bounds.height < max(24, bodyHeight * 2)
                && ($0.text.count >= 30 || $0.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(14).count == 14)
        }
        let left = prose.filter { $0.bounds.maxX < center && $0.bounds.width > size.width * 0.22 }
        let right = prose.filter { $0.bounds.minX > center && $0.bounds.width > size.width * 0.22 }
        guard left.count >= 4, right.count >= 4,
              let leftEdge = Self.quantile(left.map(\.bounds.maxX), at: 0.8),
              let rightEdge = Self.quantile(right.map(\.bounds.minX), at: 0.2),
              rightEdge - leftEdge >= max(8, bodyHeight), rightEdge - leftEdge < size.width * 0.16,
              let leftTop = left.map(\.bounds.minY).min(), let leftBottom = left.map(\.bounds.maxY).max(),
              let rightTop = right.map(\.bounds.minY).min(), let rightBottom = right.map(\.bounds.maxY).max(),
              min(leftBottom, rightBottom) - max(leftTop, rightTop) >= bodyHeight * 5 else { return nil }
        return (leftEdge + rightEdge) / 2
    }

    func looksLikeProse(_ line: TextLine, lane: Lane) -> Bool {
        let rect = line.bounds
        let atMargin = abs(rect.minX - lane.minX) < 17
        let aligned = atMargin && rect.width >= lane.width * 0.62
        if aligned || rect.width >= lane.width * 0.78 {
            if line.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(12).count == 12 { return true }
        }
        let words = line.text.split(separator: " ")
        let ordinaryWords = words.filter {
            $0.count >= 2 && $0.first?.isLowercase == true && $0.filter(\.isLetter).count >= $0.count - 1
        }
        guard ordinaryWords.count >= 3, line.text.count >= 25 else { return false }
        return aligned || (ordinaryWords.count >= 5 && rect.width >= lane.width * 0.84)
    }

    func headingLevel(for line: TextLine, canBeTitle: Bool) -> Int? {
        let text = line.text
        if text.last == "-" || line.endsInSoftHyphen || (text.first?.isNumber == true && Bibliography.isNumberedEntry(text)) {
            return nil
        }
        if canBeTitle, line.bounds.minY < size.height * 0.27, line.bounds.height > bodyHeight * 1.67,
           text.count > 8, text.count < 160 { return 1 }
        if Self.specialHeading.contains(text.lowercased()) { return 2 }
        guard text.count < 118, text.last.map({ !".,。，".contains($0) }) == true else { return nil }
        if let kind = PaperSectionKind.fromHeading(text) {
            if kind != .appendix || line.bounds.height >= bodyHeight * 0.97 {
                let subheading = text.range(of: #"^(?:\d+|[A-Z])\.\d+"#, options: .regularExpression) != nil
                return subheading ? 3 : 2
            }
        }
        if let match = Self.section.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text) {
            let title = text[range.upperBound...].drop(while: { $0 == "." || $0.isWhitespace })
            let hasWord = title.range(of: #"\p{L}{2,}"#, options: .regularExpression) != nil
            let isMath = title.contains(where: { "∑∫√≈≤≥=±−".contains($0) })
            let depth = text[range].filter { $0 == "." }.count
            if hasWord, !isMath, depth > 0 || line.bounds.height >= bodyHeight * 1.12 {
                return min(6, depth + 2)
            }
        }
        let realLetters = text.filter(\.isLetter)
        if realLetters.count > 3, realLetters.count < 65, !text.contains(where: \.isNumber),
           line.bounds.height > bodyHeight * 1.16,
           realLetters.allSatisfy(\.isUppercase) { return 2 }
        return nil
    }

    private func footnotes(in lines: [TextLine]) -> [PaperBlock] {
        var result: [PaperBlock] = []
        let referenceRows = NumberedReferenceRows.numberedBottomRows(lines, layout: self)
        for (index, anchor) in lines.enumerated() {
            guard anchor.bounds.minY >= size.height * 0.79, anchor.bounds.height <= bodyHeight * 1.02,
                  !referenceRows.contains(index),
                  let lead = FootnoteMark.leading(anchor.text), let marker = lead.marker,
                  !result.contains(where: { $0.bounds.contains(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)) })
            else { continue }
            let lane = column(for: anchor.bounds)
            if anchor.bounds.height > bodyHeight * 0.92 {
                // The raised marker can make the first line's box as tall as a body line.
                let left = lane.map { columns[$0].minX } ?? fullWidth.minX
                let indent = anchor.bounds.minX - left
                let prior = lines[..<index].last { column(for: $0.bounds) == lane }
                guard (bodyHeight * 0.5...bodyHeight * 1.9).contains(indent),
                      let prior, anchor.bounds.minY - prior.bounds.maxY >= bodyHeight * 0.5 else { continue }
            }
            var bounds = anchor.bounds
            guard let marked = TextLine(text: marker + " " + lead.body, bounds: anchor.bounds,
                                        endsInSoftHyphen: anchor.endsInSoftHyphen) else { continue }
            var rows = [marked]
            for line in lines.dropFirst(index + 1) where column(for: line.bounds) == lane {
                if line.bounds.minY > bounds.maxY + max(5, bodyHeight * 0.75)
                    || line.bounds.height > bodyHeight * 0.92
                    || abs(line.bounds.minX - anchor.bounds.minX) > 24
                    || FootnoteMark.leading(line.text)?.marker != nil { break }
                rows.append(line)
                bounds = bounds.union(line.bounds)
            }
            result.append(PaperBlock(.footnote, bounds: bounds, text: joinProse(rows), footnoteMarker: marker))
        }
        return result
    }

    func joinProse(_ lines: [TextLine]) -> String { reflow.join(lines) }

    static func isPageNumber(_ line: TextLine, height: CGFloat) -> Bool {
        let atEdge = line.bounds.midY > height * 0.925 || line.bounds.midY < height * 0.065
        return atEdge && isFolio(line.text)
    }

    static func isFolio(_ text: String) -> Bool {
        if (1...5).contains(text.count) && text.allSatisfy(\.isNumber) { return true }
        let range = NSRange(text.startIndex..., in: text)
        return text.count <= 12 && pageCounter.firstMatch(in: text, range: range) != nil
    }

    private static func uniqueSourceLines(_ lines: [TextLine]) -> [TextLine] {
        var seen: [String: [CGRect]] = [:]
        return lines.filter { line in
            let bounds = line.bounds
            if seen[line.text]?.contains(where: {
                abs($0.minX - bounds.minX) <= 0.75 && abs($0.minY - bounds.minY) <= 0.75
                    && abs($0.maxX - bounds.maxX) <= 0.75 && abs($0.maxY - bounds.maxY) <= 0.75
            }) == true { return false }
            seen[line.text, default: []].append(bounds)
            return true
        }
    }

    private static func mergeFragments(_ lines: [TextLine], split: CGFloat?, gutters: [CGFloat]? = nil,
                                       joinInlineSymbols: Bool = false) -> [TextLine] {
        let sorted = lines.sorted { $0.bounds.midY < $1.bounds.midY }
        var result: [TextLine] = []
        var row: [TextLine] = []
        let verticalTolerance: CGFloat = joinInlineSymbols ? 5.8 : 3.5

        func flush() {
            for line in row.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                if let last = result.last, abs(last.bounds.midY - line.bounds.midY) <= verticalTolerance {
                    let gap = line.bounds.minX - last.bounds.maxX
                    let acrossGutter = gutters?.contains {
                        last.bounds.maxX <= $0 + 2 && line.bounds.minX >= $0 - 2
                    } ?? split.map {
                        last.bounds.maxX <= $0 + 2 && line.bounds.minX >= $0 - 2
                    } ?? false
                    let maxGap = min(20, max(last.bounds.height, line.bounds.height) * 1.65)
                    let minGap: CGFloat = joinInlineSymbols ? -8 : -2
                    let inlineAttachment = joinInlineSymbols && gap < minGap && line.text.count <= 6
                        && line.bounds.width < 20 && line.bounds.minX >= last.bounds.minX
                        && line.bounds.maxX <= last.bounds.maxX + 3
                    let touchesInline = joinInlineSymbols && gap < 2
                        && (last.text.last == "′" || last.text.last == "ˆ"
                            || (gap < 0 && line.text.prefix(4).contains(where: { "+−′".contains($0) })))
                    let divider = touchesInline ? "" : " "
                    // A rotated margin stamp may cross an entire line of names.
                    if !acrossGutter,
                       joinInlineSymbols || max(last.bounds.height, line.bounds.height) < 5 * min(last.bounds.height, line.bounds.height),
                       gap <= maxGap, gap >= minGap || inlineAttachment,
                       let merged = TextLine(text: last.text + divider + line.text,
                                             bounds: last.bounds.union(line.bounds),
                                             endsInSoftHyphen: line.endsInSoftHyphen) {
                        result[result.count - 1] = merged
                        continue
                    }
                }
                result.append(line)
            }
            row.removeAll(keepingCapacity: true)
        }

        for line in sorted {
            if let first = row.first, line.bounds.midY - first.bounds.midY > verticalTolerance { flush() }
            row.append(line)
        }
        flush()
        return result.sorted {
            abs($0.bounds.midY - $1.bounds.midY) < 0.001
                ? $0.bounds.minX < $1.bounds.minX
                : $0.bounds.midY < $1.bounds.midY
        }
    }

    private static func findGutter(_ prose: [TextLine], width: CGFloat,
                                   positions: [CGFloat] = [0.5, 0.485, 0.515, 0.47, 0.53, 0.45, 0.55, 0.42, 0.58]) -> CGFloat? {
        guard !prose.isEmpty else { return nil }
        let candidates = positions.map { width * $0 }
        var best: (position: CGFloat, score: Int)?
        for position in candidates {
            let left = prose.filter { $0.bounds.maxX < position - 1 && $0.bounds.width > width * 0.18 }
            let right = prose.filter { $0.bounds.minX > position + 1 && $0.bounds.width > width * 0.18 }
            let count = min(left.count, right.count)
            guard count >= 1, left.count + right.count >= prose.count / 2 else { continue }
            let parallelCaptions = left.contains { first in
                captionKind(first.text) != nil && right.contains { second in
                    abs(first.bounds.minY - second.bounds.minY) < 8 && captionKind(second.text) != nil
                }
            }
            let top = max(left.map(\.bounds.minY).min()!, right.map(\.bounds.minY).min()!)
            let bottom = min(left.map(\.bounds.maxY).max()!, right.map(\.bounds.maxY).max()!)
            guard parallelCaptions || (count >= 4 && bottom - top > 36) else { continue }
            let score = count + (parallelCaptions ? 4 : 0)
            let gutterLeft = quantile(left.map(\.bounds.maxX), at: 0.87) ?? position
            let gutterRight = quantile(right.map(\.bounds.minX), at: 0.13) ?? position
            if score > (best?.score ?? 0) { best = ((gutterLeft + gutterRight) / 2, score) }
        }
        return best?.position
    }

    private static func findTableGutter(_ lines: [TextLine], width: CGFloat, bodyHeight: CGFloat) -> CGFloat? {
        let captions = lines.filter { captionKind($0.text) == .table }
        for left in captions where left.bounds.midX < width / 2 {
            if let right = captions.first(where: {
                $0.bounds.midX > width / 2 && $0.bounds.minX - left.bounds.maxX >= bodyHeight
                    && abs($0.bounds.midY - left.bounds.midY) < bodyHeight * 0.55
            }) {
                return (left.bounds.maxX + right.bounds.minX) / 2
            }
        }
        return nil
    }

    private static func textExtent(_ lines: [TextLine], default fallback: Lane) -> Lane {
        guard let left = quantile(lines.map(\.bounds.minX), at: 0.14),
              let right = quantile(lines.map(\.bounds.maxX), at: 0.86),
              right - left > 35 else { return fallback }
        return Lane(minX: left, maxX: right)
    }

    private static func quantile(_ values: [CGFloat], at fraction: CGFloat) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[Int((CGFloat(sorted.count - 1) * fraction).rounded())]
    }
}
