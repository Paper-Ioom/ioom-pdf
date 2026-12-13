import CoreGraphics
import Foundation

private let operators: Set<Character> = Set("=∑∏∫√≈≤≥≠∝∂∇∥")
private let notation: Set<Character> = Set("+−∈⊂×")
private let equationLabel = try! NSRegularExpression(pattern: #"\((\d{1,3}(?:\.\d+)*[a-z]?)\)$"#)
private let codeLineLabel = try! NSRegularExpression(pattern: #"^\d{1,3}:\s*"#)
private let mathFunction = try! NSRegularExpression(pattern: #"\b(?:min|max|lim|argmin|argmax)\b|\p{L}\("#)
private let proseOpenings: Set<String> = ["where", "when", "hence", "thus", "since", "therefore",
                                         "however", "otherwise", "suppose", "assume", "lemma", "proof",
                                         "and", "then", "specifically"]
private let sentenceContinuation = try! NSRegularExpression(pattern: #"[.!?]\s+[A-Z][a-z]+(?:\s+[a-z]+){2}"#)
private let mathWords: Set<String> = ["arg", "cos", "det", "exp", "inf", "lim", "log", "max",
                                     "min", "mod", "sign", "sin", "sup", "tan"]

private struct EquationFragment {
    let bounds: CGRect
    let number: String?
    var numbered: Bool { number != nil }
    let hasOperator: Bool
    let hasNotation: Bool
}

extension PageLayout {
    private static func containsOperator(_ text: String) -> Bool {
        // Only "=" is ASCII. Use grapheme comparison when a candidate is
        // present, including the case of "=" with a combining overlay.
        guard text.utf8.contains(where: { $0 == 61 || $0 >= 128 }) else { return false }
        return text.contains(where: operators.contains)
    }

    func equations(outside visuals: [PaperBlock]) -> [PaperBlock] {
        let text = sourceLines.filter { line in
            let center = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
            return !visuals.contains { $0.bounds.contains(center) || $0.captionBounds?.contains(center) == true
                || $0.noteBounds?.contains(center) == true }
        }
        let byColumn = Dictionary(grouping: text, by: { column(for: $0.bounds) })
        let page = CGRect(origin: .zero, size: size)
        var equations: [PaperBlock] = []

        let orderedColumns = columns.indices.map(Optional.some) + [nil]
        for column in orderedColumns {
            guard let contents = byColumn[column] else { continue }
            let textLane = column.map { columns[$0] } ?? fullWidth
            var labelled: [Int: String] = [:]
            for (index, line) in contents.enumerated() where line.text.hasSuffix(")") {
                let value = line.text
                if let match = equationLabel.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                   let range = Range(match.range(at: 1), in: value) {
                    labelled[index] = String(value[range])
                }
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
                let hasOperator = Self.containsOperator(value)
                if isProseBoundary(line, lane: lane, hasOperator: hasOperator, numbered: numbered) {
                    prose.append(line)
                } else if numbered || hasOperator || value.count <= 64 {
                    let hasNotation = hasOperator || value.contains(where: notation.contains)
                        || mathFunction.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
                    possible.append(EquationFragment(bounds: bounds, number: number,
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
                for group in separateNumbered(band) {
                    guard let bounds = displayBounds(group, lane: lane, prose: prose, page: page),
                          !visuals.contains(where: { $0.bounds.intersection(bounds).isFiniteRegion }),
                          !equations.contains(where: { previous in
                              let shared = previous.bounds.intersection(bounds)
                              return shared.isFiniteRegion && shared.height > 1.5
                          })
                    else { continue }
                    let numbers = group.compactMap { fragment in
                        fragment.number.map { PaperEquationNumber(value: $0, bounds: fragment.bounds) }
                    }
                    equations.append(PaperBlock(.equation, bounds: bounds,
                                                 equationNumbers: numbers.isEmpty ? nil : numbers))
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

    private func isProseBoundary(_ line: TextLine, lane: Lane, hasOperator: Bool, numbered: Bool) -> Bool {
        let text = line.text
        let margin = abs(line.bounds.minX - lane.minX) < max(15, bodyHeight * 1.35)
        if text.first?.isNumber == true, text.prefix(4).contains(":"),
           codeLineLabel.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return true }
        if Self.captionKind(text) != nil { return true }
        // Han prose may occupy a full line without a single word separator.
        let han = text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(8).count
        if han >= 8 || (margin && han >= 2 && !numbered && !hasOperator) { return true }

        let words = text.split { char in
            guard let byte = char.asciiValue else { return true }
            return !(65...90).contains(byte) && !(97...122).contains(byte)
        }
        let firstWord = words.first { $0.count >= 2 }?.lowercased()
        if margin, let firstWord, proseOpenings.contains(firstWord) { return true }
        if margin, !numbered, sentenceContinuation.firstMatch(in: text,
                range: NSRange(text.startIndex..., in: text)) != nil { return true }
        // Two expressions may share a number, with a conjunction on the
        // second fragment. Uppercase operands in "and lim ABC + DEF" would
        // otherwise count as prose and suppress the entire display row.
        if !margin, firstWord == "and", words.count >= 3, mathWords.contains(words[1].lowercased()),
           words.dropFirst(2).allSatisfy({ $0.count == 1 || $0.allSatisfy(\.isUppercase) }) { return false }
        let meaningful = words.filter { $0.count >= 3 && !mathWords.contains($0.lowercased()) }.count
        if meaningful >= 3, !hasOperator || meaningful >= 4 || margin { return true }
        // Preserve short wrapping tails, for example “formulated as”.
        return margin && !hasOperator && !numbered && meaningful >= 1 && words.count >= 2
    }

    private func separateNumbered(_ fragments: [EquationFragment]) -> [[EquationFragment]] {
        let labels = fragments.filter(\.numbered)
        guard labels.count > 1 else { return [fragments] }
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

    private func displayBounds(_ group: [EquationFragment], lane: Lane, prose: [TextLine], page: CGRect) -> CGRect? {
        let numbered = group.contains(where: \.numbered)
        guard group.contains(where: \.hasOperator) || (numbered && group.contains(where: \.hasNotation)) else {
            return nil
        }
        var content = group.reduce(CGRect.null) { $0.union($1.bounds) }
        let centered = abs(content.midX - lane.midX) < lane.width * 0.28
        let offset = content.minX > lane.minX + lane.width * 0.08
        guard content.width > 21, content.height >= bodyHeight * 0.55,
              numbered || (centered && offset && (group.count > 1 || content.width > 33)) else { return nil }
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
                guard line.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(2).count == 2 else { return nil }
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
        for line in prose.lazy.map(\.bounds) where line.maxX > bounds.minX && line.minX < bounds.maxX {
            if line.midY <= content.minY {
                let top = max(bounds.minY, min(content.minY, line.maxY))
                bounds.size.height = bounds.maxY - top
                bounds.origin.y = top
            } else if line.midY >= content.maxY {
                bounds.size.height = min(bounds.maxY, max(content.maxY, line.minY)) - bounds.minY
            }
        }
        let cropped = bounds.intersection(page)
        return cropped.isFiniteRegion ? cropped : nil
    }
}
