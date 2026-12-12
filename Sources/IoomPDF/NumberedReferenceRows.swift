import Foundation

enum NumberedReferenceRows {
    // A plain integer or closing parenthesis needs evidence from adjacent entries:
    // both also occur in prose, volume/page ranges and numbered section titles.
    private static let prefix = try! NSRegularExpression(pattern: #"^([1-9]\d{0,3})(?:(\))\s*|\s+)(?=\p{L})"#)
    private static let byline = try! NSRegularExpression(pattern:
        #"^(?:\p{Han}{2,5}(?:\s*[,、]\s*\p{Han}{2,5}){1,12}(?:等)?\s*[.。:]|\p{Lu}[\p{L}’'-]+(?:\s+\p{Lu}[\p{L}.’'-]+){1,3}(?:,\s+|\s+and\s+)\p{Lu}[\p{L}.’'-]+\s+\p{Lu}[\p{L}’'-]+(?=\s*[,.;:]))"#
    )
    private static let editorialDate = try! NSRegularExpression(pattern:
        #"^[（(]?\s*(?:19|20)\d{2}[\s./年-]+\d{1,2}[\s./月-]+\d{1,2}\s*日?\s*(?:受付|受理|收稿|收到)\s*[）)]?$"#
    )
    private static let appendixTitle = try! NSRegularExpression(pattern: #"^(?:Appendix\s+)?[A-Z]\s+\p{Lu}[\p{L}\s’'-]{3,70}$"#)

    private static let journalHeader = try! NSRegularExpression(pattern:
        #"^(?:(?:19|20)\d{2}\s*年\s*第\s*\d+\s*卷|第\s*\d+\s*期\s+.{3,130}\s+\d{1,6})$"#
    )

    // Only remove co-baseline rows after identifying a folio or a complete issue header.
    // An isolated number can be an entry label or part of a page range.
    static func runningHeaders(in lines: [TextLine], pages: [Int]) -> Set<Int> {
        var result: Set<Int> = []
        var folios: [String: [[Int]]] = [:]
        for (page, indices) in Dictionary(grouping: lines.indices, by: { pages[$0] }) {
            guard let top = indices.map({ lines[$0].bounds.minY }).min(), top < 100 else { continue }
            let band = indices.filter { abs(lines[$0].bounds.minY - top) <= 2 }
            for index in band {
                let text = lines[index].text
                if journalHeader.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                    result.formUnion(band)
                    break
                }
                let parts = text.split(separator: ":", omittingEmptySubsequences: false)
                if parts.count == 2, parts.allSatisfy({ (1...4).contains($0.count) && $0.allSatisfy(\.isNumber) }),
                   let folio = Int(parts[1]) {
                    // A published article number stays fixed while the folio increments with the page.
                    folios["\(parts[0])/\(folio - page)", default: []].append(band)
                    break
                }
            }
        }
        for bands in folios.values where bands.count >= 2 {
            for band in bands { result.formUnion(band) }
        }
        return result
    }

    private struct Candidate {
        let number: Int
        let parenthesized: Bool
    }

    private static func candidate(_ text: String) -> Candidate? {
        guard text.first?.isNumber == true else { return nil }
        let text = text.precomposedStringWithCompatibilityMapping
        guard let match = prefix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let digits = Range(match.range(at: 1), in: text), let number = Int(text[digits]) else { return nil }
        return Candidate(number: number, parenthesized: match.range(at: 2).location != NSNotFound)
    }

    static func labels(in lines: [TextLine]) -> [Int: String] {
        let candidates = lines.indices.compactMap { index in candidate(lines[index].text).map { (index, $0) } }
        guard let first = candidates.first(where: { $0.1.number == 1 }) else { return [:] }
        let compatible = candidates.filter { $0.0 >= first.0 && $0.1.parenthesized == first.1.parenthesized }
        var labels: [Int: String] = [:]
        var last = 0
        for (offset, (index, item)) in compatible.enumerated() {
            guard item.number > last else { continue }
            let next = offset + 1
            // After a gap, another consecutive label confirms that numbering has resumed.
            if item.number == last + 1 || (last >= 3 && next < compatible.count && compatible[next].1.number == item.number + 1) {
                labels[index] = String(item.number)
                last = item.number
            }
        }
        return labels.count >= 3 ? labels : [:]
    }

    static func hasAuthorList(_ raw: String) -> Bool {
        guard raw.first?.isNumber == true else { return false }
        let text = raw.precomposedStringWithCompatibilityMapping
        guard let start = prefix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(start.range, in: text) else { return false }
        let tail = String(text[range.upperBound...])
        return byline.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) != nil
    }

    static func startsAfterword(_ line: TextLine, lastEntry: TextLine, previous: TextLine?) -> Bool {
        let text = line.text.precomposedStringWithCompatibilityMapping
        let range = NSRange(text.startIndex..., in: text)
        if editorialDate.firstMatch(in: text, range: range) != nil { return true }
        return line.bounds.height > lastEntry.bounds.height * 1.12
            && line.bounds.minX <= lastEntry.bounds.minX + lastEntry.bounds.height
            && previous.map { line.bounds.minY - $0.bounds.maxY > $0.bounds.height } == true
            && appendixTitle.firstMatch(in: text, range: range) != nil
    }

    static func numberedBottomRows(_ lines: [TextLine], layout: PageLayout) -> Set<Int> {
        let headings = lines.filter { $0.text.count < 36 && PaperSectionKind.fromHeading($0.text) == .references }
        var protected: Set<Int> = []
        for heading in headings {
            let lane = layout.column(for: heading.bounds)
            let below = lines.indices.filter { lines[$0].bounds.minY >= heading.bounds.maxY
                && (lane == nil || layout.column(for: lines[$0].bounds) == lane) }
                .sorted { lines[$0].bounds.minY < lines[$1].bounds.minY }
            var found: [Int] = []
            for index in below {
                guard let item = candidate(lines[index].text), item.number == found.count + 1 else { continue }
                found.append(index)
            }
            if found.count >= 2 { protected.formUnion(found) }
        }
        return protected
    }
}
