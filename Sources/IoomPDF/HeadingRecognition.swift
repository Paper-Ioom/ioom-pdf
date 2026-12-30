import CoreGraphics
import Foundation

struct HeadingFont: Hashable {
    let name: String
    let size: CGFloat
    let bold: Bool
}

private let headingNumber = try! NSRegularExpression(
    pattern: #"^(\d{1,3}(?:\.\d{1,3}){0,5}|[A-Z](?:\.\d{1,3}){1,5}|[IVXLCDM]{1,6}(?=\.)|[A-Z])\.?\s+(?=[\p{Lu}\p{Han}]|\p{Ll}[-‐]\p{Lu})"#
)
private let namedHeadingNumber = try! NSRegularExpression(
    pattern: #"^(?:Chapter|Part|Section|Activity|Experiment|Example|Exercise|Lesson|Unit)\s+\d{1,3}(?:\.\d+)*(?:[.:：]?\s|$)"#,
    options: .caseInsensitive
)
private let stepHeading = try! NSRegularExpression(pattern: #"^\d{1,3}\s*[-–—]\s+\p{Lu}"#)
private let chapterLabel = try! NSRegularExpression(pattern: #"^(?:CHAPTER|PART|UNIT)\s+(?:\d{1,3}|[IVXLCDM]+)\.?$"#)
private let contentsEntry = try! NSRegularExpression(
    pattern: #"(?i)^(?:chapter|section|part)\s+\S+\s|\.{3,}|…|[ ]\|[ ]\d{1,4}$"#
)
private let equationCitation = try! NSRegularExpression(
    pattern: #"\bEq(?:uation)?s?\.?\s*\([A-Z]?\.?\d+(?:\.\d+)*[a-z]?\)"#, options: .caseInsensitive
)
private let publicationDate = try! NSRegularExpression(
    pattern: #"^(?:January|February|March|April|May|June|July|August|September|October|November|December)\s+(?:\d{1,2},?\s+)?\d{4}$"#,
    options: .caseInsensitive
)
private let citationHeading = try! NSRegularExpression(
    pattern: #"^[A-Z]\.\s+\p{Lu}[\p{L}-]+:|\bdoi\s*:|https?://|\[\d+\]"#
)
private let figureLabel = try! NSRegularExpression(
    pattern: #"(?i)^(?:fig(?:ure)?\.?|table|algorithm)\s+\d+[-–]\d+\b"#
)

private func headingPrefix(_ text: String) -> Substring? {
    guard let first = text.first, first.isNumber || first.isUppercase,
          let match = headingNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          let range = Range(match.range(at: 1), in: text) else { return nil }
    return text[range]
}

extension PageLayout {
    // A bullet, a raised reference or a formula can enlarge a line's bounding
    // box without making any of its words larger. Check both title entry points.
    func isTitleCandidate(_ line: TextLine) -> Bool {
        let text = line.text
        guard let first = text.first, !line.startsBullet,
              text.contains(where: \.isLetter), !text.contains("\u{FFFD}") else { return false }
        if text.contains("="), text.contains(where: { "()−+∑∫".contains($0) }) { return false }
        if first.isLowercase && text.contains(". ") { return false }
        let box = line.bounds
        // A drop cap or bad font metrics can make a single line cover several
        // other baselines. Real display lines can touch but do not do this.
        if box.height > bodyHeight * 2, lines.contains(where: { other in
            let b = other.bounds
            return abs(box.midY - b.midY) > bodyHeight * 0.5
                && box.minY < b.midY && b.midY < box.maxY
                && min(box.maxX, b.maxX) - max(box.minX, b.minX) > box.width * 0.35
        }) { return false }
        // Widely spaced running headers often have a course or issue code
        // on the other side of the page, all inside one PDF selection.
        if box.minY < size.height * 0.05, box.width > size.width * 0.65,
           box.height < bodyHeight * 1.55, text.last?.isNumber == true,
           !text.contains(where: \.isLowercase) { return false }
        return true
    }

    // A borderless or bitmap-backed grid can still expose live text. Use
    // repeated column starts to keep its labels (including "Results" and
    // numbered rows) in the text stream even when no table was reconstructed.
    private func cellRows(in lines: [TextLine]) -> Set<Int> {
        guard lines.count >= 6 else { return [] }
        let tolerance = min(4.5, bodyHeight * 0.68)
        var prior: Range<Int>?
        var cells = Set<Int>()
        var start = 0
        // compose supplies the lines in ascending vertical order.
        while start < lines.count {
            var end = start + 1
            let y = lines[start].bounds.midY
            while end < lines.count && lines[end].bounds.midY - y <= tolerance { end += 1 }
            let row = start..<end
            if (3...32).contains(row.count) {
                if let prior, y - lines[prior.lowerBound].bounds.midY <= bodyHeight * 7 {
                    let starts = prior.map { lines[$0].bounds.minX }
                    let shared = row.lazy.filter { index in
                        starts.contains { abs($0 - lines[index].bounds.minX) <= 3 }
                    }
                    if shared.prefix(3).count == 3 {
                        // Include wrapped cells between the matching rows only
                        // when they start in one of the same columns.
                        for i in prior.lowerBound..<end where starts.contains(where: { abs($0 - lines[i].bounds.minX) <= 3 }) {
                            cells.insert(i)
                        }
                    }
                }
                prior = row
            }
            start = end
        }
        return cells
    }

    func recognizeHeadings(in lines: [TextLine], bands: [PageReadingBand], firstPage: Bool, hasContentsTitle: Bool,
                           bylineBand: Range<CGFloat>?, captions: [CGRect], font: ((TextLine) -> HeadingFont?)?,
                           columnHeaders: [ColumnHeader], frontTitle: CGRect?)
        -> (blocks: [PaperBlock], rows: Set<Int>) {
        var blocks: [PaperBlock] = []
        var claimed = Set<Int>()
        let cells = cellRows(in: lines)
        var titleUsed = false
        var fonts: [Int: HeadingFont] = [:]
        var unknownFonts = Set<Int>()
        func style(_ index: Int) -> HeadingFont? {
            if let style = fonts[index] { return style }
            guard !unknownFonts.contains(index), let value = font?(lines[index]) else {
                unknownFonts.insert(index)
                return nil
            }
            fonts[index] = value
            return value
        }

        for band in bands {
            let indices = lines.indices.filter {
                let y = lines[$0].bounds.midY
                return band.bounds.minY <= y && y < band.bounds.maxY
            }
            var lanes = Array(repeating: [Int](), count: band.columnCount + 1)
            for i in indices {
                let column = band.column(for: lines[i].bounds)
                lanes[(column ?? -1) + 1].append(i)
            }
            for lane in lanes where !lane.isEmpty {
                let headers = columnHeaders.filter {
                    band.bounds.contains($0.bounds.center) && band.column(for: $0.bounds) == band.column(for: lines[lane[0]].bounds)
                }
                let hasContents = hasContentsTitle || lane.contains { Self.isContentsHeading(lines[$0].text) }
                    || hasContentsEntries(lane, lines: lines)
                let left = lane.map { lines[$0].bounds.minX }.sorted()
                let right = lane.map { lines[$0].bounds.maxX }.sorted()
                let extent = Lane(minX: left[left.count / 4], maxX: right[right.count * 3 / 4])
                let width = max(extent.width, (band.gutter == nil ? size.width * 0.55 : size.width * 0.58 / CGFloat(band.columnCount)))
                let pitch = laneSpacing(lane, lines: lines, width: width)
                for (position, index) in lane.enumerated() where !claimed.contains(index) {
                    let line = lines[index]
                    let box = line.bounds
                    let text = line.text
                    let header = headers.first { $0.bounds.contains(box.center) }
                    if let header {
                        let rows = lane[position...].prefix { header.bounds.contains(lines[$0].bounds.center) }
                        let number = headingPrefix(text)
                        let depth = number?.filter { $0 == "." }.count ?? 0
                        let level = max(headingLevel(for: line, canBeTitle: false) ?? 2, min(6, depth + 2))
                        blocks.append(PaperBlock(.heading, bounds: header.bounds,
                                                 text: joinProse(rows.map { lines[$0] }), headingLevel: level))
                        claimed.formUnion(rows)
                        continue
                    }
                    if headers.contains(where: { $0.bounds.maxY <= box.midY && box.midY < $0.introBottom }) { continue }
                    if band.gutters == nil && cells.contains(index) { continue }
                    if text.hasSuffix("，") { continue }
                    if text.hasPrefix("第"), text.hasSuffix("期"),
                       text.range(of: #"^第\s*\d+\s*卷\s*第\s*\d+\s*期$"#, options: .regularExpression) != nil { continue }
                    // Cover imprints often use display type. Keep them in the
                    // text flow so a wrapped page range can rejoin its journal.
                    if (text.hasPrefix("在线") || text.lowercased().hasPrefix("view online")) && PublicationInformation.isOnlineCover(text) { continue }
                    if text.contains(","), text.contains("("),
                       PublicationInformation.isArchiveImprint(text) ||
                        nextLineCompletesImprint(text, lane: lane, position: position, lines: lines) { continue }
                    if text.count < 36, PaperSectionKind.fromHeading(text) == .references {
                        blocks.append(PaperBlock(.heading, bounds: box, text: text, headingLevel: 2))
                        claimed.insert(index)
                        continue
                    }
                    let previous = position > 0 ? lines[lane[position - 1]] : nil
                    let next = position + 1 < lane.count ? lines[lane[position + 1]] : nil
                    let before = previous.map { box.minY - $0.bounds.maxY }
                    let after = next.map { $0.bounds.minY - box.maxY }
                    let length = text.count
                    let legacy = headingLevel(for: line, canBeTitle: firstPage && !titleUsed)
                    let contents = box.minY < size.height * 0.27 && Self.isContentsHeading(text)
                    if box.minY > size.height * 0.86, !text.contains(where: \.isLowercase),
                       lane.dropFirst(position + 1).prefix(2).contains(where: { lines[$0].text.contains("@") }) {
                        continue
                    }
                    // Some books place the chapter number on its own display
                    // line. Require a second display line after it, not prose.
                    if position == 0, !hasContents, box.minY < size.height * 0.28,
                       let next, next.bounds.height > bodyHeight * 1.18,
                       next.text.first?.isUppercase == true, next.text.count < 75,
                       let after, (0...bodyHeight * 2).contains(after),
                       (box.height > bodyHeight * 1.75 && length <= 3 && text.allSatisfy(\.isNumber)
                            && abs(box.midX - next.bounds.midX) < bodyHeight
                        || abs(box.minX - next.bounds.minX) < 5
                            && chapterLabel.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil) {
                        blocks.append(PaperBlock(.heading, bounds: box, text: text, headingLevel: 1))
                        claimed.insert(index)
                        titleUsed = true
                        continue
                    }
                    if (legacy == 1 || box.height > bodyHeight * 2) && !isTitleCandidate(line) { continue }
                    if box.minY > size.height * 0.925 && text.first?.isNumber == true { continue }
                    // A smaller introductory line directly above a much larger,
                    // aligned title is a kicker, not a second section.
                    if position == 0, let frontTitle, frontTitle.height > box.height * 1.8,
                       abs(box.midX - frontTitle.midX) < size.width * 0.06,
                       (0...frontTitle.height).contains(frontTitle.minY - box.maxY) { continue }
                    if position == 0, !contents, box.minY < size.height * 0.12,
                       let title = frontTitle ?? (firstPage ? next?.bounds : nil),
                       title.height > box.height * 1.32, abs(title.minX - box.minX) < bodyHeight,
                       (0...box.height).contains(title.minY - box.maxY), text.first?.isUppercase == true { continue }
                    if !contents && (text.hasSuffix("-") || text.hasSuffix("‐") || line.endsInSoftHyphen),
                       legacy != 1, text.count > 27, let next,
                       abs(next.bounds.minX - box.minX) < 12, (after ?? 99) < bodyHeight * 0.45,
                       text.prefix(2).last == ".", citationHeading.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                        continue
                    }
                    if !contents, !text.isEmpty,
                       (hasContents || box.minY < size.height * 0.075 || box.maxY > size.height * 0.92),
                       contentsEntry.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { continue }
                    if legacy == nil && !contents {
                        guard !hasContents, bylineBand?.contains(box.midY) != true, length <= 155,
                              (size.height * 0.065...size.height * 0.94).contains(box.midY) else {
                            continue
                        }
                    }
                    let number = headingPrefix(text)
                    let step = text.first?.isNumber == true && length < 78
                        && stepHeading.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                        && style(index)?.bold == true
                    let numbered = number.map { $0.count > 1 || $0.first?.isNumber == true
                        || text.dropFirst(2).first?.isUppercase == true } ?? step
                    let depth = number?.filter { $0 == "." }.count ?? 0
                    let named = text.first?.isLetter == true && text.first?.isUppercase == true
                        && namedHeadingNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                    let topOfPage = box.minY < band.bounds.minY + bodyHeight * 1.3
                    let freeAbove = (before ?? bodyHeight) >= max(4, bodyHeight * 0.38, pitch * 1.32 - box.height)
                    let freeBelow = (after ?? bodyHeight) >= max(3, bodyHeight * 0.28, pitch * 1.20 - box.height)
                    let insetNumber = numbered && !step && text.first?.isNumber == true
                        && (0...width * 0.12).contains(box.minX - extent.minX)
                        && length < 75 && (text == text.uppercased() || style(index)?.bold == true)
                    let nearMargin = abs(box.minX - extent.minX) <= max(16, bodyHeight) || insetNumber
                        || abs(box.midX - size.width / 2) <= size.width * 0.08
                        || next.map { abs(box.minX - $0.bounds.minX) <= 5 } == true
                    let short = box.width <= width * 0.94
                    let listLabel = (text.last == ":" || text.last == "：") && length <= 60
                        && freeAbove && freeBelow && next.map { $0.bounds.minX - box.minX >= 8 } == true
                        && next?.text.first?.isNumber == true
                    let capitalized = text.first?.isUppercase == true || text.first?.unicodeScalars.contains(where: \.isHanIdeograph) == true
                    let endsSentence = text.last.map { ".。!！".contains($0) } ?? false
                    let bigger = box.height >= bodyHeight * 1.19
                    // Bad font ascent/descent data can make neighboring rows
                    // overlap the heading. Use the actual type and baselines.
                    let overlapping = bodyHeight > box.height * 2.5 && capitalized && short && nearMargin
                        && style(index)?.bold == true && next != nil
                        && style(lane[position + 1])?.bold == false
                        && (next?.bounds.height ?? 0) > box.height * 2.5
                    let candidate = (capitalized || numbered || named) && (nearMargin || listLabel && style(index)?.bold == true)
                        && (short || bigger || numbered)
                        && (freeAbove || freeBelow || bigger || overlapping || insetNumber && position == 0
                            || numbered && (before ?? 0) > 1)
                    if !contents, legacy == nil {
                        guard candidate, text.contains(where: \.isLetter),
                              !text.contains(where: { "=∑∫√≈≤≥≠≪≫¼∈@".contains($0) }),
                              !text.contains(" | "),
                              !text.contains(where: { "∗†‡".contains($0) }),
                              !text.hasPrefix("Diagram "),
                              !((text.last?.isNumber == true) && publicationDate.firstMatch(
                                in: text, range: NSRange(text.startIndex..., in: text)) != nil)
                        else { continue }
                    }
                    if !contents {
                        if isCaptionFragment(line, previous: previous, captions: captions) { continue }
                        if numbered, text.first?.isNumber == true,
                           citationHeading.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { continue }
                        if numbered && length > 80 && (box.height > bodyHeight * 2.5 || text.contains(";")) { continue }
                        if text.last?.isNumber == true, text.dropLast().last == ":", length > 25 { continue }
                        // A raised footnote or a large glyph can make an ordinary
                        // wrapped sentence look taller than the body text.
                        if box.height < bodyHeight * 1.65, numbered || box.width >= width * 0.88,
                           let next, next.text.first?.isLowercase == true,
                           next.bounds.minY - box.maxY < bodyHeight * 0.45 {
                            if let current = style(index), !current.bold, current == style(lane[position + 1]) { continue }
                            if font == nil, !numbered, text.contains(". "), abs(next.bounds.minX - box.minX) < 5 { continue }
                        }
                        if legacy == nil, !numbered, !freeAbove, box.width >= width * 0.9,
                           position > 0, let current = style(index), !current.bold,
                           current == style(lane[position - 1]) { continue }
                    }

                    var level = legacy
                    if contents { level = 1 }
                    if level == nil {
                        let current = style(index)
                        let comparison = lane[(position + 1)...].prefix(4).first {
                            let line = lines[$0]
                            return line.text.count >= 29 && line.bounds.width >= width * 0.39
                                && (bodyHeight * 0.8...bodyHeight * 1.15).contains(line.bounds.height)
                                && line.bounds.minY - box.maxY < bodyHeight * 5
                        } ?? (position > 0 ? lane[position - 1] : nil)
                        let nearby = comparison.flatMap(style)
                        // A short introduction in a narrow rail can be larger
                        // than its label while still wrapping as ordinary prose.
                        if !numbered, !bigger, let next, next.text.first?.isLowercase == true,
                           abs(next.bounds.minX - box.minX) < 4, (after ?? 0) < box.height * 0.6,
                           let current, !current.bold, current == style(lane[position + 1]) { continue }
                        let larger = current.flatMap { f in nearby.map { f.size >= $0.size * 1.095 } } ?? false
                        let bold = current?.bold == true && nearby?.bold != true
                        let geometricSize = bigger && !(current.map { f in nearby.map { f.size <= $0.size * 1.05 } ?? false } ?? false)
                        let emphasized = geometricSize || larger || bold
                        let serialBody = numbered && !bold && (endsSentence || length > 82 || box.width > width * 0.90)
                        let regularNumber = numbered && !serialBody
                            && (depth > 0 || (freeAbove || topOfPage) && freeBelow
                                || insetNumber && position == 0 && !endsSentence
                                   && (after ?? 0) > 1 && (next?.bounds.minX ?? box.minX) < box.minX - 5)
                        // A sentence after a display can be larger than the
                        // references below it, without being a section title.
                        if !numbered, !named, !bold, endsSentence, text.hasSuffix(")."),
                           equationCitation.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                            continue
                        }
                        let standalone = emphasized && (freeAbove || freeBelow || overlapping)
                            && (!endsSentence || larger || named)
                            && (box.height < bodyHeight * 2.35 || short || text.count <= 42)
                            && (length <= 78 || larger || named)
                            && !serialBody && !line.endsInSoftHyphen && !text.hasSuffix("-")
                        let isolated = position == 0 && firstPage && band.gutter == nil
                            && box.minY < size.height * 0.18 && box.width < width * 0.47 && !endsSentence
                            && (after ?? 0) > bodyHeight && abs(box.minX - extent.minX) < 4
                            && (next?.bounds.width ?? 0) > width * 0.84 && !text.contains(where: \.isNumber)
                            && isShortTitle(text)
                        if regularNumber || (named && !serialBody && (freeAbove || freeBelow)) || standalone || listLabel || isolated {
                            level = numbered ? min(6, 2 + depth) : 2
                        }
                    }
                    guard let level else { continue }
                    if level == 1 { titleUsed = true }
                    var title = [line]
                    claimed.insert(index)
                    for offset in 1..<min(4, lane.count - position) {
                        let continuation = lane[position + offset]
                        let last = title.last!
                        let following = lines[continuation]
                        let a = last.bounds, b = following.bounds
                        let gap = b.minY - a.maxY
                        guard !contents, !claimed.contains(continuation), band.gutters != nil || !cells.contains(continuation) else { break }
                        let below = lane.indices.contains(position + offset + 1)
                            ? lines[lane[position + offset + 1]] : nil
                        if numbered, offset == 1, !following.startsBullet, following.text.first?.isUppercase == true,
                           abs(a.minX - b.minX) <= bodyHeight * 2, abs(a.height - b.height) < 1,
                           (0...bodyHeight).contains(gap), following.text.count < 65,
                           let primary = style(index), primary.bold, let secondary = style(continuation), secondary.bold,
                           secondary.name.lowercased().contains("italic"), abs(primary.size - secondary.size) < 0.3,
                           below != nil, style(lane[position + offset + 1])?.bold == false {
                            title.append(following)
                            claimed.insert(continuation)
                            break
                        }
                        // OCR provides no font identity. Only join a centered,
                        // tightly set pair of display lines isolated from prose.
                        if font == nil, !hasContents, offset == 1, !numbered,
                           isStackedHeading(last, following, below: below) {
                            title.append(following)
                            claimed.insert(continuation)
                            break
                        }
                        guard gap >= -bodyHeight * 0.45, gap <= bodyHeight * 0.38,
                              b.midY - a.midY > bodyHeight * 0.56,
                              abs(a.height - b.height) <= max(1, a.height * 0.18),
                              abs(box.minX - b.minX) <= 6 || abs(box.midX - b.midX) <= 8,
                              !last.text.hasSuffix("."), following.text.count >= 5,
                              following.text.first?.isNumber != true,
                              Self.captionKind(following.text) == nil,
                              headingLevel(for: following, canBeTitle: false) == nil,
                              let firstFont = style(index), let nextFont = style(continuation),
                              firstFont.name == nextFont.name, abs(firstFont.size - nextFont.size) <= 0.3 else { break }
                        let trailingGap = below.map { $0.bounds.minY - b.maxY } ?? bodyHeight
                        let sameAsBody = below.map { abs($0.bounds.height - b.height) < bodyHeight * 0.11 } == true
                        let displaySize = a.height >= bodyHeight * 1.55 && (below.map { $0.bounds.height <= a.height * 1.08 } ?? true)
                        let shorterEnd = b.width < a.width * 0.78 && trailingGap > gap + bodyHeight * 0.32
                        guard (firstFont.bold && style(lane[min(position + offset + 1, lane.count - 1)])?.bold != true)
                                || displaySize || !sameAsBody || shorterEnd
                                || (level == 1 && trailingGap > gap + bodyHeight * 0.5) else { break }
                        title.append(following)
                        claimed.insert(continuation)
                    }
                    let bounds = title.reduce(CGRect.null) { $0.union($1.bounds) }
                    blocks.append(PaperBlock(.heading, bounds: bounds, text: joinProse(title), headingLevel: level))
                }
            }
        }
        return (blocks, claimed)
    }

    private func nextLineCompletesImprint(_ text: String, lane: [Int], position: Int, lines: [TextLine]) -> Bool {
        guard position + 1 < lane.count, text.hasSuffix(",") else { return false }
        return PublicationInformation.isArchiveImprint(text + " " + lines[lane[position + 1]].text)
    }

    private func isShortTitle(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        guard (2...7).contains(words.count), words.first?.first?.isUppercase == true,
              words.last?.first?.isUppercase == true, text.contains(where: \.isLowercase) else { return false }
        return words.allSatisfy { $0.first?.isUppercase == true || $0.count <= 3 }
    }

    private func isStackedHeading(_ first: TextLine, _ second: TextLine, below: TextLine?) -> Bool {
        let a = first.bounds, b = second.bounds
        let gap = b.minY - a.maxY
        guard a.height > bodyHeight * 1.1, abs(a.height - b.height) < a.height * 0.2,
              abs(a.midX - b.midX) < a.height * 0.45,
              (-a.height * 0.2...a.height * 0.45).contains(gap),
              below.map({ $0.bounds.minY - b.maxY >= bodyHeight }) ?? true else { return false }
        return [first, second].allSatisfy { line in
            let letters = line.text.filter(\.isLetter)
            return letters.count >= 5 && letters.allSatisfy(\.isUppercase)
                && !line.text.contains(where: \.isNumber) && PaperSectionKind.fromHeading(line.text) == nil
        }
    }

    private func isCaptionFragment(_ line: TextLine, previous: TextLine?, captions: [CGRect]) -> Bool {
        let text = line.text
        if Self.captionKind(text) != nil || figureLabel.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return true
        }
        let box = line.bounds
        if let previous, abs(box.minY - previous.bounds.maxY) < bodyHeight * 0.35,
           Self.captionKind(previous.text) != nil, box.height <= previous.bounds.height * 1.08 { return true }
        return captions.contains { caption in
            guard box.height <= caption.height * 1.1 else { return false }
            let gap = box.minY - caption.maxY
            if box.minX > caption.maxX {
                return box.minX - caption.maxX < bodyHeight * 3 && abs(box.midY - caption.midY) < bodyHeight * 0.5
            }
            return box.maxX > caption.minX && abs(gap) < bodyHeight * 0.3
        }
    }

    // On a continued contents page the title may be on the previous page.
    private func hasContentsEntries(_ lane: [Int], lines: [TextLine]) -> Bool {
        var matches = 0
        for (left, right) in zip(lane, lane.dropFirst()) {
            let page = lines[right]
            guard page.text.first?.isNumber == true, page.text.count <= 4, page.text.allSatisfy(\.isNumber),
                  page.bounds.minX > size.width * 0.65,
                  abs(page.bounds.midY - lines[left].bounds.midY) <= 3,
                  contentsEntry.firstMatch(in: lines[left].text, range: NSRange(lines[left].text.startIndex...,
                                                                               in: lines[left].text)) != nil else { continue }
            matches += 1
            if matches >= 3 { return true }
        }
        return false
    }

    private func laneSpacing(_ lane: [Int], lines: [TextLine], width: CGFloat) -> CGFloat {
        let spacing = zip(lane, lane.dropFirst()).compactMap { first, second -> CGFloat? in
            let a = lines[first].bounds, b = lines[second].bounds
            let distance = b.midY - a.midY
            return a.width >= width * 0.65 && b.width >= width * 0.65
                && (bodyHeight * 0.72...bodyHeight * 1.85).contains(distance) ? distance : nil
        }.sorted()
        return spacing.isEmpty ? bodyHeight * 1.22 : spacing[spacing.count / 2]
    }
}
