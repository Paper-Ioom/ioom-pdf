import CoreGraphics
import Foundation

private let operators: Set<Character> = Set("=∑∏∫√≈≤≥≠≪≫∝∂∇∥")
private let notation: Set<Character> = Set("+−±∈⊂×∪∩")
private let equationLabel = try! NSRegularExpression(pattern: #"\(((?:[A-Z]\.?)?\d{1,3}(?:\.\d+)*[a-z]?)\)$"#)
private let codeLineLabel = try! NSRegularExpression(pattern: #"^\d{1,3}:\s*"#)
private let mathFunction = try! NSRegularExpression(pattern: #"\b(?:min|max|lim|argmin|argmax)\b|\p{L}\("#)
private let functionAssignment = try! NSRegularExpression(
    pattern: #"^(?:where\s+)?[a-zA-Z][a-zA-Z0-9_]*(?:\([^() ]*\))?\s*=\s*[a-zA-Z]+\("#)
private let proseOpenings: Set<String> = ["where", "when", "hence", "thus", "since", "therefore",
                                         "however", "otherwise", "suppose", "assume", "lemma", "proof",
                                         "and", "then", "specifically"]
private let sentenceContinuation = try! NSRegularExpression(pattern: #"[.!?]\s+[A-Z][a-z]+(?:\s+[a-z]+){2}"#)
private let proseAfterParenthesis = try! NSRegularExpression(pattern: #"\)\.\s+[A-Z][a-z]{2,}\s+[a-z]{3,}"#)
private let differential = try! NSRegularExpression(pattern: #"d[a-zA-Z]\s*[.,;]?$"#)
private let mathWords: Set<String> = ["arg", "cos", "det", "exp", "inf", "lim", "log", "max",
                                     "min", "mod", "polylog", "sign", "sin", "sup", "tan"]

private struct EquationFragment {
    let text: String
    let bounds: CGRect
    let number: String?
    var numbered: Bool { number != nil }
    let hasOperator: Bool
    let hasNotation: Bool
}

extension PageLayout {
    // Some PDFKit text selections include an invisible opening delimiter
    // of the next display. Its matching closing delimiter starts one prose
    // line lower and shares the bottom edge. Retain the prose in reading order.
    static func trimSharedDelimiters(_ lines: [TextLine], height: CGFloat) -> [TextLine] {
        guard height > 0, lines.contains(where: { $0.bounds.height > height * 5 && $0.text.count > 24 }) else {
            return lines
        }
        return lines.map { line in
            let box = line.bounds
            guard box.height > height * 5, line.text.count > 24,
                  line.text.split(separator: " ").filter({ $0.count >= 3 }).count >= 3 else { return line }
            guard let closing = lines.first(where: {
                $0.text.count <= 3 && abs($0.bounds.maxY - box.maxY) < 1
                    && abs($0.bounds.minX - box.maxX) < height * 2.5
                    && (height * 0.75...height * 1.6).contains($0.bounds.minY - box.minY)
            }) else { return line }
            guard lines.contains(where: {
                $0.bounds.minY >= closing.bounds.minY && $0.bounds.maxY <= box.maxY
                    && $0.bounds.intersects(box) && Self.containsOperator($0.text)
            }) else { return line }
            var trimmed = box
            trimmed.size.height = min(height, closing.bounds.minY - box.minY)
            return TextLine(text: line.text, bounds: trimmed, endsInSoftHyphen: line.endsInSoftHyphen) ?? line
        }
    }

    // A tall fraction denominator joined to its tag can be mistaken for
    // the document title before display detection sees the first page.
    static func isNumberedExpression(_ text: String) -> Bool {
        guard text.hasSuffix(")"), containsOperator(text) || text.contains(where: notation.contains),
              equationNumber(text, allowingAppendix: true) != nil else {
            return false
        }
        return !text.split(whereSeparator: { !$0.isLetter }).contains {
            $0.count > 3 && !mathWords.contains($0.lowercased())
        }
    }

    private static func containsOperator(_ text: String) -> Bool {
        // Only "=" is ASCII. Use grapheme comparison when a candidate is
        // present, including the case of "=" with a combining overlay.
        guard text.utf8.contains(where: { $0 == 61 || $0 >= 128 }) else { return false }
        return text.contains(where: operators.contains)
    }

    static func equationNumber(_ text: String, allowingAppendix: Bool = false) -> String? {
        guard let match = equationLabel.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        if text[range].first?.isUppercase == true {
            // Appendix tags such as (B2a) and (A.1) must be separate tokens
            // in the text layer. A function call like f(B2a) is not a tag.
            guard allowingAppendix else { return nil }
            let opening = text.index(before: range.lowerBound)
            guard opening == text.startIndex || text[text.index(before: opening)].isWhitespace else { return nil }
        }
        return String(text[range])
    }

    // In line-numbered manuscripts PDFKit can concatenate a right-column
    // tag and a line number from the other column. Only recover the tag if
    // the actual glyphs at the right edge independently spell it out.
    private func splitEquationTag(_ line: TextLine, gutter: CGFloat,
                                  characters: (CGRect) -> [SpatialCharacter]) -> TextLine? {
        let box = line.bounds
        guard box.minX < gutter - 8, box.maxX > columns[1].midX, box.height < bodyHeight * 1.6,
              line.text.utf8.count <= 24, let close = line.text.lastIndex(of: ")") else { return nil }
        let trailing = line.text[line.text.index(after: close)...]
        guard (1...5).contains(trailing.count), trailing.allSatisfy(\.isNumber),
              let number = Self.equationNumber(String(line.text[...close]), allowingAppendix: true) else { return nil }
        let token = "(\(number))"
        let left = max(gutter + 8, box.maxX - CGFloat(token.count) * bodyHeight * 2)
        let window = CGRect(x: left, y: box.minY - 1, width: box.maxX - left + bodyHeight, height: box.height + 2)
        let glyphs = characters(window)
        guard let opening = glyphs.first, let closing = glyphs.last,
              glyphs.map(\.text).joined() == token else { return nil }
        var tag = glyphs.dropLast().reduce(CGRect.null) { $0.union($1.bounds) }
        // PDFKit may stretch the last parenthesis back toward the next
        // column's first character. Its mate still has the printed width.
        if closing.bounds.minX < tag.minX && closing.bounds.width > bodyHeight * 2 {
            tag.size.width += opening.bounds.width
        } else {
            tag = tag.union(closing.bounds)
        }
        return TextLine(text: token, bounds: tag)
    }

    func equations(outside visuals: [PaperBlock], scan: CGImage? = nil,
                   marks: () -> PDFTableMarks? = { nil },
                   characters: ((CGRect) -> [SpatialCharacter])? = nil) -> [PaperBlock] {
        var equations = scan.map { scannedEquations(in: $0, outside: visuals) }
            ?? outlinedEquations(outside: visuals, marks: marks)
        let occupied = visuals + equations
        var text = sourceLines.filter { line in
            // A centered folio below a low display can look like its final subscript.
            if line.bounds.midY > size.height * 0.90, Self.isFolio(line.text),
               abs(line.bounds.midX - size.width / 2) < bodyHeight * 1.5,
               line.bounds.height >= bodyHeight * 0.85 { return false }
            let center = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
            return !occupied.contains { $0.bounds.contains(center) || $0.captionBounds?.contains(center) == true
                || $0.noteBounds?.contains(center) == true }
        }
        if scan == nil, let split, let characters {
            for i in text.indices where text[i].bounds.minX < split - 8 && text[i].bounds.maxX > split + 8 {
                if let tag = splitEquationTag(text[i], gutter: split, characters: characters) { text[i] = tag }
            }
        }
        let byColumn = Dictionary(grouping: text, by: { column(for: $0.bounds) })
        let page = CGRect(origin: .zero, size: size)

        let orderedColumns = columns.indices.map(Optional.some) + [nil]
        for column in orderedColumns {
            guard let contents = byColumn[column] else { continue }
            let textLane = column.map { columns[$0] } ?? fullWidth
            var labelled: [Int: String] = [:]
            for (index, line) in contents.enumerated() where line.text.hasSuffix(")") {
                guard let number = Self.equationNumber(line.text, allowingAppendix: scan == nil) else { continue }
                if scan != nil {
                    // A suffix in k(2), or repeated identical superscripts in
                    // the same row, does not identify a display equation.
                    let token = "(\(number))"
                    guard line.text == token || line.text.hasSuffix(" " + token) else { continue }
                    if contents.contains(where: { other in
                        other.text == token && abs(other.bounds.midY - line.bounds.midY) < bodyHeight * 0.5
                            && abs(other.bounds.midX - line.bounds.midX) > bodyHeight
                    }) { continue }
                }
                labelled[index] = number
            }
            let edge = column == 0 ? (split ?? size.width) : size.width
            let labelMargin = equationMargin(labelled.keys.map { contents[$0].bounds.maxX }, edge: edge, lane: textLane)
            let lane = Lane(minX: textLane.minX, maxX: max(textLane.maxX, labelMargin))
            var prose: [TextLine] = []
            var possible: [EquationFragment] = []
            for (index, line) in contents.enumerated() {
                let bounds = line.bounds
                let value = line.text
                let number = abs(bounds.maxX - labelMargin) < max(16, bodyHeight * 1.65) ? labelled[index] : nil
                let numbered = number != nil
                // Use legacy operators for display evidence only. An inline
                // equation must not turn a wrapping prose tail into a display.
                let nonASCII = value.utf8.contains(where: { $0 >= 128 })
                let nativeOperator = nonASCII ? value.contains(where: operators.contains)
                    : value.utf8.contains(UInt8(ascii: "="))
                let legacy = !nativeOperator && nonASCII && value.contains(where: { "“ěď".contains($0) })
                    && marks()?.containsMathA(in: bounds) == true
                let hasOperator = nativeOperator || legacy
                if isProseBoundary(line, lane: lane, hasOperator: hasOperator, numbered: numbered,
                                   legacy: legacy, nonASCII: nonASCII) {
                    prose.append(line)
                } else if numbered || hasOperator || value.count <= 64 {
                    // In some legacy math fonts a relation extracts as ¼.
                    // Use this only as evidence for a tagged display, never
                    // translate a literal quarter into an equality.
                    let damagedRelation = nonASCII
                        && (value.contains("¼") && value.contains(where: \.isUppercase)
                            || value.contains("�") && value.contains("…") && value.contains("þ"))
                    let hasNotation = hasOperator || damagedRelation || value.contains(where: notation.contains)
                        || mathFunction.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
                    possible.append(EquationFragment(text: value, bounds: bounds, number: number,
                                                     hasOperator: hasOperator, hasNotation: hasNotation))
                }
            }

            // Fragments aligned with a prose baseline are inline symbols. Display
            // equations start in the whitespace between prose rows.
            let inlineTolerance = min(7, bodyHeight * 0.68)
            let fragments = possible.filter { fragment in
                fragment.numbered || !prose.contains { line in
                    let y = fragment.bounds.midY
                    return abs(y - line.bounds.midY) < inlineTolerance
                }
            }.sorted { $0.bounds.minY < $1.bounds.minY }

            var band: [EquationFragment] = []
            var bottom: CGFloat = 0
            func flush() {
                guard !band.isEmpty else { return }
                let groups = separateNumbered(band)
                for (index, group) in groups.enumerated() {
                    guard var bounds = displayBounds(group, lane: lane, prose: prose, page: page, scan: scan) else { continue }
                    // Adjacent tagged fractions may have less whitespace than
                    // the two 2pt crop margins. Share that whitespace equally.
                    if groups.count > 1 {
                        if index > 0, let previous = groups[index - 1].map(\.bounds.maxY).max(),
                           let start = group.first?.bounds.minY {
                            let top = max(bounds.minY, (previous + start) / 2)
                            bounds.size.height = bounds.maxY - top
                            bounds.origin.y = top
                        }
                        if index + 1 < groups.count, let next = groups[index + 1].first?.bounds.minY,
                           let end = group.map(\.bounds.maxY).max() {
                            bounds.size.height = min(bounds.maxY, (end + next) / 2) - bounds.minY
                        }
                    }
                    guard !visuals.contains(where: { $0.bounds.intersection(bounds).isFiniteRegion }),
                          !equations.contains(where: { previous in
                              let shared = previous.bounds.intersection(bounds)
                              return shared.isFiniteRegion && shared.height > 1.5
                          })
                    else { continue }
                    let numbers = group.compactMap { fragment in
                        fragment.number.map { PaperEquationNumber(value: $0, bounds: fragment.bounds) }
                    }
                    var block = PaperBlock(.equation, bounds: bounds,
                                           equationNumbers: numbers.isEmpty ? nil : numbers)
                    if numbers.count == 1, let tag = numbers.first, scan == nil {
                        block.equationBodyBounds = marks()?.equationBody(in: bounds, tag: tag, height: bodyHeight)
                    }
                    block.equationPreviewOnly = group.contains { $0.text.contains(where: { "¼�þ".contains($0) }) }
                    equations.append(block)
                }
                band.removeAll(keepingCapacity: true)
            }
            for fragment in fragments {
                let top = fragment.bounds.minY
                if !band.isEmpty, top > bottom,
                   top - bottom > max(7, bodyHeight * 1.23)
                    || prose.contains(where: { $0.bounds.midY > bottom && $0.bounds.midY < top }) {
                    flush()
                }
                bottom = band.isEmpty ? fragment.bounds.maxY : max(bottom, fragment.bounds.maxY)
                band.append(fragment)
            }
            flush()
        }
        return equations.sorted { $0.bounds.midY < $1.bounds.midY }
    }

    private func equationMargin(_ positions: [CGFloat], edge: CGFloat, lane: Lane) -> CGFloat {
        let outerLabels = positions.filter { $0 >= max(lane.midX, edge - size.width * 0.2) }
        var best = (x: lane.maxX, count: 1)
        for x in outerLabels {
            let aligned = outerLabels.filter { abs($0 - x) < 4 }.count
            if aligned > best.count || (aligned == best.count && aligned >= 2 && x > best.x) {
                best = (x, aligned)
            }
        }
        return best.x
    }

    // At the margin two words, one meaningful, suffice for plain prose.
    // Tagged lines and lines with an operator need three meaningful words.
    private static func enoughMarginWords(_ words: Int, meaningful: Int, plain: Bool) -> Bool {
        meaningful >= 3 || (plain && words >= 2 && meaningful >= 1)
    }

    // Stop at the first conclusive prefix, without splitting a whole prose line.
    // Only use UTF-8 indices after the caller has ruled out non-ASCII text.
    private static func isASCIIMarginProse(_ text: String, plain: Bool) -> Bool {
        func letter(_ byte: UInt8) -> Bool { (97...122).contains(byte | 32) }
        let bytes = text.utf8
        var cursor = bytes.startIndex
        var words = 0
        var meaningful = 0
        while let start = bytes[cursor...].firstIndex(where: letter) {
            cursor = bytes[start...].firstIndex { !letter($0) } ?? bytes.endIndex
            words += 1
            if bytes.distance(from: start, to: cursor) >= 3, !mathWords.contains(text[start..<cursor].lowercased()) {
                meaningful += 1
            }
            if enoughMarginWords(words, meaningful: meaningful, plain: plain) { return true }
        }
        return false
    }

    private func isProseBoundary(_ line: TextLine, lane: Lane, hasOperator: Bool, numbered: Bool,
                                 legacy: Bool, nonASCII: Bool) -> Bool {
        let text = line.text
        let margin = abs(line.bounds.minX - lane.minX) < max(15, bodyHeight * 1.35)
        if margin, !nonASCII, Self.isASCIIMarginProse(text, plain: !numbered && !hasOperator) { return true }
        if text.first?.isNumber == true, text.prefix(4).contains(":"),
           codeLineLabel.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return true }
        if Self.captionKind(text) != nil { return true }
        if !numbered, text.utf8.contains(UInt8(ascii: ")")), proseAfterParenthesis.firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)) != nil { return true }
        // Han prose may occupy a full line without a single word separator.
        if nonASCII {
            let han = text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(8).count
            if han >= 8 || (margin && han >= 2 && !numbered && !hasOperator) { return true }
        }

        let words = text.split { char in
            guard let byte = char.asciiValue else { return true }
            return !(65...90).contains(byte) && !(97...122).contains(byte)
        }
        let firstWord = words.first { $0.count >= 2 }?.lowercased()
        if margin, let firstWord, proseOpenings.contains(firstWord) { return true }
        if margin, !hasOperator, !numbered, words.count == 1,
           text.hasSuffix(":") || text.allSatisfy(\.isLowercase) && text.count >= 6
               || (text.hasSuffix(".") && text.dropLast().allSatisfy(\.isLowercase)),
           let firstWord, firstWord.count >= 3, !mathWords.contains(firstWord) { return true }
        if margin, !numbered, sentenceContinuation.firstMatch(in: text,
                range: NSRange(text.startIndex..., in: text)) != nil { return true }
        // Two expressions may share a number, with a conjunction on the
        // second fragment. Uppercase operands in "and lim ABC + DEF" would
        // otherwise count as prose and suppress the entire display row.
        if !margin, firstWord == "and", words.count >= 3, mathWords.contains(words[1].lowercased()),
           words.dropFirst(2).allSatisfy({ $0.count == 1 || $0.allSatisfy(\.isUppercase) }) { return false }
        // A numbered expression may consist of identifiers such as step_num.
        if !margin, numbered || (hasOperator && text.contains("=")), text.contains("_"),
           !text.contains(". "), text.contains(where: { "·−×".contains($0) }) { return false }
        if !margin, hasOperator, text.contains("="),
           functionAssignment.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return false }
        let meaningful = words.filter { $0.count >= 3 && !mathWords.contains($0.lowercased()) }.count
        // Repeated short uppercase identifiers in probability inequalities
        // can look like four prose words, including on a detached tag line.
        if !margin, meaningful >= 3, text.contains(where: { "≪≫".contains($0) }) || numbered && text.contains("¼"),
           words.allSatisfy({ $0.count == 1 || ($0.count <= 4 && $0.last?.isUppercase == true) }) { return false }
        if margin {
            if legacy, meaningful >= 2 { return true }
            return Self.enoughMarginWords(words.count, meaningful: meaningful, plain: !numbered && !hasOperator)
        }
        return meaningful >= 3 && (!hasOperator || meaningful >= 4)
    }

    private func separateNumbered(_ fragments: [EquationFragment]) -> [[EquationFragment]] {
        let labels = fragments.filter(\.numbered)
        guard labels.count > 1 else { return [fragments] }
        // Some text selections overlap vertically even though each equation
        // has its own complete baseline and a separately printed number.
        if fragments.count == labels.count * 2,
           zip(labels, labels.dropFirst()).allSatisfy({ $1.bounds.midY - $0.bounds.midY > bodyHeight }),
           labels.allSatisfy({ $0.text.first == "(" && $0.text.count == ($0.number?.count ?? 0) + 2 }) {
            let bodies = fragments.filter { !$0.numbered }
            if zip(bodies, labels).allSatisfy({ body, label in
                body.text.contains("=") && body.bounds.maxX < label.bounds.minX
                    && body.bounds.height <= bodyHeight * 2.2
                    && abs(body.bounds.midY - label.bounds.midY) < bodyHeight * 0.25
            }) {
                return zip(bodies, labels).map { [$0, $1] }
            }
        }
        var gaps: [(middle: CGFloat, width: CGFloat)] = []
        var bottom = fragments[0].bounds.maxY
        for item in fragments.dropFirst() {
            if item.bounds.minY - bottom >= max(2, bodyHeight * 0.24) {
                gaps.append(((item.bounds.minY + bottom) / 2, item.bounds.minY - bottom))
            }
            bottom = max(bottom, item.bounds.maxY)
        }
        let cuts = zip(labels, labels.dropFirst()).compactMap { first, second in
            gaps.filter { $0.middle > first.bounds.midY && $0.middle < second.bounds.midY }
                .max(by: { $0.width < $1.width })?.middle
        }.sorted()
        guard !cuts.isEmpty else { return [fragments] }
        var groups = [[EquationFragment]](repeating: [], count: cuts.count + 1)
        for fragment in fragments {
            let group = cuts.firstIndex { $0 > fragment.bounds.midY } ?? cuts.count
            groups[group].append(fragment)
        }
        // A label can sit on the far edge of a multiline expression. Keep its
        // entire band if the visual gap would leave a number or operator alone.
        return groups.allSatisfy { $0.contains(where: \.hasNotation) && $0.contains(where: \.numbered) }
            ? groups : [fragments]
    }

    // A long inline expression can fill a whole line. Extending recognition
    // to the column margins needs a stronger guard against surrounding prose.
    private static func hasProseWord(_ fragment: EquationFragment) -> Bool {
        // These words often connect a full-width inline expression to
        // the preceding sentence, even when every variable is one letter.
        if fragment.text.hasPrefix("by ") || fragment.text.hasPrefix("to ")
            || fragment.text.contains(" with ") { return true }
        return fragment.text.split { !$0.isASCII || !$0.isLetter }.contains { word in
            word.count >= 5 && word.allSatisfy(\.isLowercase)
                && !mathWords.contains(String(word))
        }
    }

    private func looksLikeIntegral(_ group: [EquationFragment]) -> Bool {
        // A stretched integral glyph may be absent from the selection, leaving
        // its two limits in tall, overlapping runs alongside the differential.
        guard group.count >= 3, let left = group.lazy.map(\.bounds.minX).min() else { return false }
        var limits = 0
        for part in group where part.bounds.height > 2 * bodyHeight && part.bounds.minX < left + bodyHeight {
            if part.text.count <= 2 { limits += 1 }
        }
        guard limits >= 2 else { return false }
        return group.contains { part in
            part.bounds.minX > left + bodyHeight && part.text.count >= 5
                && differential.firstMatch(in: part.text, range: NSRange(part.text.startIndex..., in: part.text)) != nil
        }
    }

    /// Flush-left displays need evidence beyond an assignment on a short
    /// last line. Require a differential or function, plus whitespace on both sides.
    private func isolatedLeftDisplay(_ group: [EquationFragment], content: CGRect,
                                     lane: Lane, prose: [TextLine]) -> CGRect? {
        guard abs(content.minX - lane.minX) <= bodyHeight * 1.3, content.width < lane.width * 0.9,
              group.contains(where: { $0.text.contains("=") }), !group.contains(where: Self.hasProseWord)
        else { return nil }
        let text = group.map(\.text).joined()
        guard text.contains("∂") || (text.contains("(") && text.contains(")")
                && (text.contains("[") || text.filter({ $0 == "(" }).count > 1)) else { return nil }
        var box = content
        if content.height > bodyHeight * 4 {
            // Vertical evaluation bars often come with excessive PDFKit extents.
            // Anchor the crop to the ordinary numerator and evaluation rows.
            let regular = group.filter { $0.bounds.height < 2 * bodyHeight }
            guard regular.count >= 2, regular.contains(where: \.hasOperator) else { return nil }
            let rows = regular.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: 0, dy: -bodyHeight * 0.2)
            box = CGRect(x: content.minX, y: rows.minY, width: content.width, height: rows.height)
        }
        let padded = box.insetBy(dx: 0, dy: -bodyHeight * 0.45)
        guard !prose.contains(where: { $0.bounds.intersects(padded) }) else { return nil }
        return box
    }

    private func displayBounds(_ group: [EquationFragment], lane: Lane, prose: [TextLine],
                               page: CGRect, scan: CGImage?) -> CGRect? {
        let numbered = group.contains(where: \.numbered)
        let hasMath = group.contains(where: \.hasOperator) || (numbered && group.contains(where: \.hasNotation))
            || looksLikeIntegral(group)
        guard hasMath || (scan != nil && !numbered && group.count >= 3) else { return nil }
        var content = group.reduce(CGRect.null) { $0.union($1.bounds) }
        let centered = abs(content.midX - lane.midX) < lane.width * 0.28
        // A continuation starting with "=" can carry a second large
        // operator and limits below a full-width unnumbered first line.
        let continuation = content.height > bodyHeight * 5 && content.height <= bodyHeight * 7
            && group.contains { $0.text.hasPrefix("=") && $0.bounds.midY > content.midY
                && $0.bounds.minX > lane.minX + lane.width * 0.15 }
            && group.contains { $0.hasOperator && $0.bounds.midY < content.midY }
        let spansColumn = group.count >= 3 && content.height > bodyHeight * 1.3
            && abs(content.midX - lane.midX) < lane.width * 0.055
            && content.width > lane.width * 0.8 && content.width < lane.width * 1.06
            && (content.height <= bodyHeight * 5 || continuation)
        var offset = content.minX > lane.minX + lane.width * 0.08
        if !hasMath {
            // Sparse OCR can miss every relation. Require two separate tall
            // runs, each anchored by its own fraction bar on a shared row.
            guard let scan, spansColumn, !offset, !group.contains(where: Self.hasProseWord),
                  !prose.contains(where: { $0.bounds.intersects(content.insetBy(dx: 0, dy: -bodyHeight * 0.5)) })
            else { return nil }
            let runs = group.map(\.bounds).filter { $0.height >= bodyHeight * 2 }.sorted { $0.minX < $1.minX }
            guard runs.count == 2, runs[0].maxX < runs[1].minX,
                  abs(runs[0].midY - runs[1].midY) < bodyHeight * 0.5,
                  hasAdjacentFractions(in: scan, bounds: content, anchors: (runs[0], runs[1])) else { return nil }
            offset = true
        } else if !numbered, !offset, spansColumn {
            // A tall OCR fragment may include a spurious word made from neighbouring symbols.
            offset = !group.contains(where: Self.hasProseWord)
            if !offset, let scan, content.height >= bodyHeight * 2,
               group.contains(where: { $0.hasOperator && $0.bounds.height >= bodyHeight * 2 }),
               !prose.contains(where: { $0.bounds.intersects(content.insetBy(dx: 0, dy: -bodyHeight * 0.5)) }),
               hasAdjacentFractions(in: scan, bounds: content) {
                // The last punctuation mark may not be a separate OCR word.
                content = content.union(CGRect(x: lane.minX, y: content.minY, width: lane.width, height: content.height))
                offset = true
            }
        }
        guard content.width > 21, content.height >= bodyHeight * 0.55 else { return nil }
        if !numbered && !(centered && offset && (group.count > 1 || content.width > 33)) {
            guard let left = isolatedLeftDisplay(group, content: content, lane: lane, prose: prose) else { return nil }
            content = left
        }
        // A run of inline math can occupy a complete typeset line. A
        // margin-to-margin run touching prose on both sides still belongs
        // to that paragraph. Independently numbered displays take priority.
        if !numbered, content.minX <= lane.minX + lane.width * 0.08, content.height <= bodyHeight * 3 {
            let gap = bodyHeight * 0.27
            let adjacent = prose.map(\.bounds).filter { $0.minX < content.maxX && $0.maxX > content.minX }
            if adjacent.contains(where: { $0.midY < content.minY && $0.maxY > content.minY - gap }),
               adjacent.contains(where: { $0.midY > content.maxY && $0.minY < content.maxY + gap }) {
                return nil
            }
        }
        let stretched = group.contains { $0.bounds.height > bodyHeight * 3 }
        let overlap = prose.filter { line in
            let box = line.bounds
            guard box.intersects(content) else { return false }
            return (box.midY > content.minY && box.midY < content.maxY)
                || (numbered && line.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(2).count == 2)
        }
        if !overlap.isEmpty {
            // CJK PDFs can report very tall boxes for individual math glyphs. Use intact
            // prose edges when a separate equation number anchors the formula baseline.
            let labels = group.filter(\.numbered).map { $0.bounds.midY }
            guard let first = labels.min(), let last = labels.max() else { return nil }
            for line in overlap {
                let han = line.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(2).count == 2
                // Stretched TeX parentheses can extend a selection through the
                // next line. Only trim prose clearly outside the label baselines.
                guard han || ((labels.count > 1 || stretched) && (line.bounds.minY > last + bodyHeight * 0.4
                    || line.bounds.maxY < first - bodyHeight * 0.4)) else { return nil }
                let box = line.bounds
                if box.maxY < first, box.maxY - content.minY < bodyHeight * 1.85 {
                    content.size.height = content.maxY - box.maxY
                    content.origin.y = box.maxY
                } else if box.minY > last, content.maxY - box.minY < bodyHeight * 1.85 {
                    content.size.height = box.minY - content.minY
                } else {
                    return nil
                }
            }
        }

        var bounds = content.insetBy(dx: -3, dy: -2)
        // PDFKit can assign the opening delimiter to the preceding text
        // selection. Recover its width without extending into another column.
        if numbered, stretched, bounds.minX > lane.minX {
            let extra = min(bounds.minX - lane.minX, bodyHeight * 0.55)
            bounds.origin.x -= extra
            bounds.size.width += extra
        }
        for line in prose.lazy.map(\.bounds) where line.maxX > bounds.minX && line.minX < bounds.maxX {
            // Oversized prose selections can themselves contain math
            // delimiters. Only trust an ordinary line to trim the ink.
            let trim = stretched && line.height <= bodyHeight * 2.2
            if line.midY <= content.minY {
                let top = max(bounds.minY, trim ? line.maxY : min(content.minY, line.maxY))
                bounds.size.height = bounds.maxY - top
                bounds.origin.y = top
            } else if line.midY >= content.maxY {
                let limit = trim ? line.minY : max(content.maxY, line.minY)
                bounds.size.height = min(bounds.maxY, limit) - bounds.minY
            }
        }
        let cropped = bounds.intersection(page)
        return cropped.isFiniteRegion ? cropped : nil
    }
}
