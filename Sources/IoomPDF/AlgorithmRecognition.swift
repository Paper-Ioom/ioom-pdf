import CoreGraphics
import Foundation

public struct PaperAlgorithmLine: Encodable {
    public let label: String?
    public let indentation: Int
    public let text: String
    /// Bounds of the instruction and any wrapped continuation, excluding the line number.
    public let bounds: CGRect
}

private let algorithmStepLabel = try! NSRegularExpression(pattern: #"^((\d{1,4})\s*[:.)])(?=\s|[^\d]|$)"#)
private let standaloneMathAccents: Set<String> = ["¯", "ˆ", "˜", "˙", "\u{0308}", "\u{20D7}"]
private let algorithmLeads: Set<String> = ["input", "output", "require", "ensure", "function", "procedure", "for",
                                           "while", "if", "else", "return", "repeat", "until", "end"]

func algorithmCommands(in lines: [TextLine]) -> Set<String> {
    Set(lines.compactMap { line in
        line.text.split(whereSeparator: { !$0.isLetter }).first?.lowercased()
    }).intersection(algorithmLeads)
}

extension PageLayout {
    func algorithmLines(in bounds: CGRect, readingCharacters: ((CGRect) -> [SpatialCharacter])?) -> [PaperAlgorithmLine]? {
        let fragments = sourceLines.filter { bounds.insetBy(dx: -0.6, dy: -0.6).contains($0.bounds.center) }
        let anchors = fragments.compactMap { line -> (line: TextLine, label: String, number: Int)? in
            let value = line.text
            guard let match = algorithmStepLabel.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let label = Range(match.range(at: 1), in: value),
                  let digits = Range(match.range(at: 2), in: value), let number = Int(value[digits]) else { return nil }
            return (line, String(value[label]), number)
        }.sorted { $0.line.bounds.midY < $1.line.bounds.midY }
        if anchors.isEmpty { return unnumberedAlgorithm(fragments) }
        guard anchors.count >= 2, let left = anchors.map({ $0.line.bounds.minX }).min(),
              anchors.allSatisfy({ $0.line.bounds.minX - left < max(14, bodyHeight * 1.4) }),
              zip(anchors, anchors.dropFirst()).allSatisfy({ $1.number == $0.number + 1 }) else { return nil }

        let glyphs = readingCharacters?(bounds) ?? []
        var instructions: [(label: String?, text: String, x: CGFloat, bounds: CGRect)] = []
        for (index, anchor) in anchors.enumerated() {
            let label = anchor.line.bounds
            let y = label.midY
            let onRow = glyphs.filter { abs($0.bounds.midY - y) < max(3.5, label.height * 0.61) }
                .sorted { $0.bounds.minX < $1.bounds.minX }
            let labelLength = anchor.label.filter { !$0.isWhitespace }.count
            let prefix = onRow.prefix(labelLength)
            let matchesLabel = prefix.map(\.text).joined() == anchor.label.filter { !$0.isWhitespace }
            let edge = matchesLabel ? (prefix.last?.bounds.maxX ?? left) : left
            let firstBody = matchesLabel
                ? onRow.dropFirst(labelLength).first { !standaloneMathAccents.contains($0.text) } : nil
            let x = firstBody?.bounds.minX ?? (label.minX + CGFloat(labelLength) * label.height * 0.55)
            let top = max(bounds.minY, y - bodyHeight * 0.83)
            let bottom = anchors.indices.contains(index + 1)
                ? anchors[index + 1].line.bounds.midY - bodyHeight * 0.83 : bounds.maxY
            let start = edge + 0.45
            let region = CGRect(x: start, y: top, width: bounds.maxX - start, height: bottom - top)
            guard region.isFiniteRegion else { return nil }
            let content = matchesLabel ? glyphs.filter { region.contains($0.bounds.center) } : []
            let selection = content.isEmpty ? nil : spatialText(content.sorted { $0.offset < $1.offset })
            let nearby = fragments.filter { top <= $0.bounds.midY && $0.bounds.midY < bottom }
                .sorted {
                    if abs($0.bounds.midY - $1.bounds.midY) < 3 { return $0.bounds.minX < $1.bounds.minX }
                    return $0.bounds.midY < $1.bounds.midY
                }
            let text = selection ?? joinProse(nearby)
            let trimmed = text.replacingOccurrences(of: #"^\s*\d{1,4}\s*[:.)]\s*"#, with: "",
                                                     options: .regularExpression)
            guard let line = TextLine(text: trimmed, bounds: region) else { return nil }
            instructions.append((anchor.label, line.text, x, region))
        }
        return finishAlgorithm(instructions)
    }

    private func unnumberedAlgorithm(_ fragments: [TextLine]) -> [PaperAlgorithmLine]? {
        let sorted = fragments.sorted { $0.bounds.midY < $1.bounds.midY }
        guard algorithmCommands(in: sorted).count >= 2, sorted.count >= 3,
              zip(sorted, sorted.dropFirst()).allSatisfy({ $1.bounds.midY - $0.bounds.midY > bodyHeight * 0.44 })
        else { return nil }
        return finishAlgorithm(sorted.map { (nil, $0.text, $0.bounds.minX, $0.bounds) })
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
