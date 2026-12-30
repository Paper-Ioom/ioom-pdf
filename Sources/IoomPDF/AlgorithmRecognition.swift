import CoreGraphics
import Foundation

public struct PaperAlgorithmLine: Codable {
    public let label: String?
    public let indentation: Int
    public let text: String
    /// Bounds of the instruction and any wrapped continuation, excluding the line number.
    public let bounds: CGRect
}

private let algorithmStepLabel = try! NSRegularExpression(pattern: #"^((\d{1,4})\s*[:.)])(?=\s|[^\d]|$)"#)
private let algorithmDeclaration = try! NSRegularExpression(pattern: #"^(?:require|ensure|input|output|data|result)\s*:"#,
                                                             options: .caseInsensitive)
private let standaloneMathAccents: Set<String> = ["¯", "ˆ", "˜", "˙", "\u{0308}", "\u{20D7}"]
private let algorithmLeads: Set<String> = ["input", "output", "require", "ensure", "function", "procedure", "for",
                                           "while", "if", "else", "return", "repeat", "until", "end"]

func algorithmCommands(in lines: [TextLine]) -> Set<String> {
    Set(lines.compactMap { line in
        line.text.split(whereSeparator: { !$0.isLetter }).first?.lowercased()
    }).intersection(algorithmLeads)
}

extension PageLayout {
    /// A bottom caption in algorithm2e can follow an entire block without rules
    /// or assignments. Require declarations, control flow and a continuous body.
    func declaredAlgorithmBody(_ preceding: [TextLine]) -> CGRect? {
        guard let data = preceding.lastIndex(where: {
            let name = $0.text.prefix { $0.isLetter }.lowercased()
            return (name == "data" || name == "input") &&
                ($0.text.count == name.count || $0.text.dropFirst(name.count).first == ":")
        }), preceding[data...].prefix(6).contains(where: {
            $0.text.lowercased().hasPrefix("result:") || $0.text.lowercased().hasPrefix("output:")
        }) else { return nil }
        // Function headers and an opening brace can be numbered before Data.
        let start = preceding[..<data].suffix(4).lastIndex {
            $0.text.hasPrefix("1 ") && $0.text.contains("(")
        } ?? data
        let body = Array(preceding[start...])
        let commands = algorithmCommands(in: body)
        guard body.count >= 6, !commands.isDisjoint(with: ["for", "while", "repeat"]),
              !commands.isDisjoint(with: ["if", "until", "end", "else"]),
              body.contains(where: { $0.text.hasSuffix(";") || $0.text.contains("←") }) else { return nil }
        var box = body[0].bounds
        for line in body.dropFirst() {
            guard line.bounds.minY - box.maxY < bodyHeight * 1.45 else { return nil }
            box = box.union(line.bounds)
        }
        return box
    }

    func algorithmLines(in bounds: CGRect, readingCharacters: ((CGRect) -> [SpatialCharacter])?) -> [PaperAlgorithmLine]? {
        let window = bounds.insetBy(dx: -0.6, dy: -0.6)
        let fragments = sourceLines.filter { window.contains($0.bounds.center) }
            .sorted { $0.bounds.midY < $1.bounds.midY }
        var anchors = fragments.compactMap { line -> (line: TextLine, label: String, number: Int)? in
            let value = line.text
            guard let match = algorithmStepLabel.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let label = Range(match.range(at: 1), in: value),
                  let digits = Range(match.range(at: 2), in: value), let number = Int(value[digits]) else { return nil }
            return (line, String(value[label]), number)
        }
        let bareNumbers = anchors.isEmpty
        if bareNumbers {
            let bare = fragments.compactMap { line -> (line: TextLine, label: String, number: Int)? in
                let digits = line.text.prefix { $0.isNumber }
                guard (1...4).contains(digits.count), let number = Int(digits),
                      line.text.count == digits.count || line.text.dropFirst(digits.count).first == " " else { return nil }
                return (line, String(digits), number)
            }
            if !bare.isEmpty {
                guard bare.count >= 3, bare[0].number == 1, algorithmCommands(in: fragments).count >= 2 else { return nil }
                anchors = bare
            }
        }
        guard anchors.count >= 2, let left = anchors.map({ $0.line.bounds.minX }).min(),
              anchors.allSatisfy({ $0.line.bounds.minX - left < max(14, bodyHeight * 1.4) }),
              zip(anchors, anchors.dropFirst()).allSatisfy({ $1.number == $0.number + 1 }) else {
            if bareNumbers && !anchors.isEmpty { return nil }
            return unnumberedAlgorithm(fragments, hasPossibleLabels: !anchors.isEmpty)
        }

        // A number can be preceded by unnumbered contracts in algorithmic(x).
        // Keep these at depth zero without shifting the numbered indentation.
        let firstY = anchors[0].line.bounds.midY - bodyHeight * 0.83
        let prefix = fragments.prefix { $0.bounds.midY < firstY }
        var declarations: [PaperAlgorithmLine] = []
        var cursor = prefix.startIndex
        while cursor < prefix.endIndex {
            let y = prefix[cursor].bounds.midY
            let row = prefix[cursor...].prefix { $0.bounds.midY - y <= bodyHeight * 0.44 }
                .sorted { $0.bounds.minX < $1.bounds.minX }
            cursor += row.count
            let text = joinProse(row)
            guard algorithmDeclaration.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            else { continue }
            let box = row.reduce(CGRect.null) { $0.union($1.bounds) }
            declarations.append(PaperAlgorithmLine(label: nil, indentation: 0, text: text, bounds: box))
        }

        // Index by height once. Each step only visits its own glyphs and the
        // narrow strip holding its label, including for wrapped instructions.
        let glyphs = (readingCharacters?(bounds) ?? []).sorted { $0.bounds.midY < $1.bounds.midY }
        func lowerBound(_ y: CGFloat) -> Int {
            var lo = 0, hi = glyphs.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if glyphs[mid].bounds.midY < y { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        var instructions: [(label: String?, text: String, x: CGFloat, bounds: CGRect)] = []
        for (index, anchor) in anchors.enumerated() {
            let label = anchor.line.bounds
            let y = label.midY
            let radius = max(3.5, label.height * 0.61)
            let onRow = glyphs[lowerBound(y - radius)..<lowerBound(y + radius)]
                .filter { abs($0.bounds.midY - y) < radius }.sorted { $0.bounds.minX < $1.bounds.minX }
            let labelLength = anchor.label.filter { !$0.isWhitespace }.count
            let prefix = onRow.prefix(labelLength)
            let matchesLabel = prefix.map(\.text).joined() == anchor.label.filter { !$0.isWhitespace }
            let edge = matchesLabel ? (prefix.last?.bounds.maxX ?? left) : left
            let firstBody = matchesLabel
                ? onRow.dropFirst(labelLength).first { !standaloneMathAccents.contains($0.text) } : nil
            var x = firstBody?.bounds.minX ?? (label.minX + CGFloat(labelLength) * label.height * 0.55)
            let top = max(bounds.minY, y - bodyHeight * 0.83)
            let bottom = anchors.indices.contains(index + 1)
                ? anchors[index + 1].line.bounds.midY - bodyHeight * 0.83 : bounds.maxY
            let start = edge + 0.45
            let region = CGRect(x: start, y: top, width: bounds.maxX - start, height: bottom - top)
            guard region.isFiniteRegion else { return nil }
            let content = matchesLabel && !bareNumbers ? glyphs[lowerBound(top)..<lowerBound(bottom)]
                .filter { region.contains($0.bounds.center) } : []
            let text: String
            if content.isEmpty {
                // For bare-number templates the PDF stream can place a
                // right-aligned comment terminator before its opening text.
                while cursor < fragments.count, fragments[cursor].bounds.midY < top { cursor += 1 }
                var nearby: [TextLine] = []
                while cursor < fragments.count, fragments[cursor].bounds.midY < bottom {
                    let limit = min(bottom, fragments[cursor].bounds.midY + 3)
                    let row = fragments[cursor...].prefix { $0.bounds.midY < limit }
                    nearby.append(contentsOf: row.sorted { $0.bounds.minX < $1.bounds.minX })
                    cursor += row.count
                }
                if firstBody == nil, anchor.line.text == anchor.label, nearby.count > 1 {
                    x = nearby[1].bounds.minX
                }
                let joined = joinProse(nearby)
                text = joined.hasPrefix(anchor.label) ? String(joined.dropFirst(anchor.label.count)) : joined
            } else {
                // The region already excludes the label. A leading decimal
                // or parenthesized expression belongs to the instruction.
                text = spatialText(content.sorted { $0.offset < $1.offset })
            }
            guard let line = TextLine(text: text, bounds: region) else { return nil }
            instructions.append((anchor.label, line.text, x, region))
        }
        return declarations + finishAlgorithm(instructions)
    }

    private func unnumberedAlgorithm(_ fragments: [TextLine], hasPossibleLabels: Bool) -> [PaperAlgorithmLine]? {
        guard fragments.count >= 3, algorithmCommands(in: fragments).count >= 2 else { return nil }
        // PDFKit can give an accented variable or trailing comment a box
        // spanning several lines. Its top still belongs to the source row.
        let placed = fragments.map { line -> (line: TextLine, box: CGRect) in
            var box = line.bounds
            if box.height > bodyHeight * 2 { box.size.height = bodyHeight * 1.5 }
            return (line, box)
        }.sorted { $0.box.midY < $1.box.midY }
        var rows: [(label: String?, text: String, x: CGFloat, bounds: CGRect)] = []
        var start = 0
        while start < placed.count {
            var end = start + 1
            while end < placed.count, placed[end].box.midY - placed[start].box.midY <= bodyHeight * 0.44 {
                end += 1
            }
            let pieces = placed[start..<end].sorted { $0.box.minX < $1.box.minX }
            let first = pieces[0]
            // A subscript followed by ")" can resemble a label inside a
            // formula. Never relabel an inconsistent sequence at the left edge.
            let value = first.line.text
            if hasPossibleLabels, algorithmStepLabel.firstMatch(
                in: value, range: NSRange(value.startIndex..., in: value)) != nil { return nil }
            var box = first.box
            for part in pieces.dropFirst() {
                guard part.box.minX >= box.maxX - bodyHeight * 0.45 ||
                        (part.line.bounds.height > bodyHeight * 2 && part.box.maxX > box.maxX) else { return nil }
                box = box.union(part.box)
            }
            let text = pieces.count == 1 ? value : joinProse(pieces.map(\.line))
            rows.append((nil, text, box.minX, box))
            start = end
        }
        return rows.count >= 3 ? finishAlgorithm(rows) : nil
    }

    private func finishAlgorithm(_ lines: [(label: String?, text: String, x: CGFloat, bounds: CGRect)])
        -> [PaperAlgorithmLine] {
        var clusters: [[CGFloat]] = []
        let tolerance = max(2.2, bodyHeight * 0.35)
        for x in lines.map(\.x).sorted() {
            if let start = clusters.last?.first, x - start < tolerance {
                clusters[clusters.count - 1].append(x)
            } else {
                clusters.append([x])
            }
        }
        let repeated = clusters.filter { $0.count >= 2 }.map { $0[$0.count / 2] }
        let gaps = zip(repeated, repeated.dropFirst()).map { $1 - $0 }.sorted()
        let snap = gaps.isEmpty ? 0 : gaps[gaps.count / 2] * 0.55
        let columns = clusters.compactMap { group -> CGFloat? in
            let center = group[group.count / 2]
            return group.count == 1 && repeated.contains(where: { abs(center - $0) <= snap }) ? nil : center
        }
        return lines.map { line in
            let depth = columns.indices.min { abs(columns[$0] - line.x) < abs(columns[$1] - line.x) } ?? 0
            return PaperAlgorithmLine(label: line.label, indentation: depth, text: line.text, bounds: line.bounds)
        }
    }
}
