import Foundation

/// In a hanging bibliography the first line returns to the column edge even when
/// the paragraph builder joins several references. Learn that edge within each column.
struct AuthorYearReferenceLayout {
    private static let authorPrefix = try! NSRegularExpression(pattern:
        #"^(?:(?:\p{Lu}\.(?:\s*\p{Lu}\.)*|\p{Lu})\s+\p{Lu}[\p{L}’'-]+\b|(?:\p{Lu}[\p{L}\p{M}’'-]+\s+){0,3}\p{Lu}[\p{L}\p{M}’'-]+,\s*\p{Lu}[.\p{Ll}])"#)
    // A personal or institutional byline followed by a year and a marked Chinese title.
    // Requiring both separators and a title opener excludes prose that merely mentions a year.
    private static let eastAsianTitle = try! NSRegularExpression(pattern:
        #"^\p{Han}{2,14}(?:\s*[、，,]\s*\p{Han}{2,10})*\s*。\s*(?:18|19|20)\d{2}[a-z]?\s*。\s*[《〈「“]"#)
    private static let givenNameWithInitial = try! NSRegularExpression(pattern:
        #"^\p{Lu}[\p{L}’'-]+\s+(?:\p{Lu}\.\s*)+\p{Lu}[\p{L}’'-]+,\s*\p{Lu}[\p{L}’'-]+\s+\p{Lu}[\p{L}’'-]+"#)
    private static let collective = try! NSRegularExpression(pattern:
        #"^(?:\p{Lu}[\p{L}-]+\s+){1,5}(?:Collaboration|Consortium|Committee|Group|Team),\s+\p{Lu}"#)
    private static let datedSingleLine = try! NSRegularExpression(pattern:
        #"^\p{Lu}[^:;]{1,90}\.\s+.+\b(?:18|19|20)\d{2}[a-z]?[.)]$"#)
    private let edges: [CGFloat]

    init(_ lines: [TextLine]) {
        var candidates: [CGFloat: Int] = [:]
        for (first, next) in zip(lines, lines.dropFirst()) {
            guard Self.hasHangingContinuation(first, next), Self.hasAuthorPrefix(first.text) else { continue }
            let x = first.bounds.minX.rounded()
            candidates[x, default: 0] += 1
        }
        edges = candidates.keys.filter { x in
            (candidates[x - 1] ?? 0) + (candidates[x] ?? 0) + (candidates[x + 1] ?? 0) >= 2
        }
    }

    static func hasAuthorPrefix(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return authorPrefix.firstMatch(in: text, range: range) != nil
            || eastAsianTitle.firstMatch(in: text, range: range) != nil
            || givenNameWithInitial.firstMatch(in: text, range: range) != nil
            || isCollective(text)
    }

    static func isCollective(_ text: String) -> Bool {
        collective.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func hasHangingContinuation(_ first: TextLine, _ next: TextLine) -> Bool {
        let inset = next.bounds.minX - first.bounds.minX
        return (4...max(4, 2 * first.bounds.height)).contains(inset) && next.bounds.minY > first.bounds.minY
            && next.bounds.minY - first.bounds.maxY < first.bounds.height * 1.5
    }

    /// nil leaves the ordinary text-based recognizer in charge outside a demonstrated layout.
    func startsEntry(_ line: TextLine, followedBy next: TextLine?) -> Bool? {
        let x = line.bounds.minX
        if edges.contains(where: { abs($0 - x) <= 2 }) {
            if Self.hasAuthorPrefix(line.text) { return true }
            // Corporate names and long author lists may have no textual start cue.
            // Accept the established layout when this particular entry also exhibits it.
            if line.text.first?.isLetter == true, let next, Self.hasHangingContinuation(line, next) { return true }
            let text = line.text
            return Self.datedSingleLine.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil ? true : nil
        }
        if edges.contains(where: { (3...max(3, 2.5 * line.bounds.height)).contains(x - $0) }) {
            return false
        }
        return nil
    }
}
