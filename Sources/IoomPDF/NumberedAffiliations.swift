import CoreGraphics
import Foundation

/// Reads one contiguous sequence of numbered institutions. Candidate rows
/// stay local until the caller accepts the table and removes its evidence.
final class AddressTable {
    private static let number = try! NSRegularExpression(pattern: #"(?:(?<!\d)|(?<=\d{5}))([1-9]\d{0,2})\s*(?=[´¨ˇ˜ˆ¸˘\p{Lu}\p{Han}]|\p{Ll}{1,3}\p{Lu})"#)
    private static let stop = InformationText.pattern(
        #"^(?:[a-z]?formerly at:|\(Dated:|[*∗⋆†‡¶§]|Editor:|Correspond(?:ence|ing)|Received\b|Published by|DOI:|Submitted|Abstract\b|Keywords\b|摘要|关键词|©|https?://|arXiv:|\d+\. +[A-Z])"#)
    private static let separator = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;，；"))
    private let last: Int
    private var number = 0
    private var parts: [String] = []
    private var regions: [PaperRegion] = []
    private var output: [PaperAffiliation] = []
    private var used: [Int: [TextLine]] = [:]
    private(set) var note: String?

    init(last: Int) { self.last = last }

    func removeRows(in pages: inout [PaperPage]) {
        for (index, rows) in used {
            // A correspondence address can share a PDF line with the last label.
            pages[index].removeRosterRows(rows.filter { !$0.text.contains(" ¶") && !$0.text.contains(" ✉") && !$0.text.contains("@") })
        }
    }

    private func finish() {
        let joined = parts.reduce(into: "") { value, part in
            if !value.isEmpty && !value.hasSuffix("-") && !Byline.endsWithAccent(value) { value += " " }
            value += part
        }
        let text = Byline.normalizedAccents(joined)
            .replacingOccurrences(of: #",\s*and$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: Self.separator)
        if number > 0, !text.isEmpty {
            output.append(PaperAffiliation(marker: String(number), name: PaperText(text: text, regions: regions)))
        }
        parts.removeAll(keepingCapacity: true)
        regions.removeAll(keepingCapacity: true)
    }

    // Sort each column separately only where both halves contain a substantial
    // run of narrow lines. A centered full-width list must stay in y order.
    private func ordered(_ rows: [TextLine], width: CGFloat) -> [TextLine] {
        let mid = width / 2
        guard last >= 20,
              rows.prefix(12).filter({ $0.bounds.maxX <= mid + 2 }).count >= 2,
              rows.prefix(12).filter({ $0.bounds.minX >= mid - 2 }).count >= 2,
              rows.filter({ $0.bounds.maxX <= mid + 2 }).count >= 4,
              rows.filter({ $0.bounds.minX >= mid - 2 }).count >= 4 else { return rows }
        let left = rows.filter { $0.bounds.midX < mid }
        var right = rows.filter { $0.bounds.midX >= mid }
        // The footnotes may start at different heights. Body lines preceding
        // the right column are separated from the table by a vertical gap.
        if number > 0, let first = right.firstIndex(where: {
            $0.text.first?.isNumber == true && isAuthorAffiliation($0.text) &&
                Int($0.text.prefix(while: \.isNumber)).map { $0 > number && $0 <= last } == true
        }), first >= 5 {
            if let gap = (1...first).last(where: {
                right[$0].bounds.minY - right[$0 - 1].bounds.maxY > right[$0].bounds.height
            }) { right.removeFirst(gap) }
        }
        return left + right
    }

    func read(after anchor: PaperRegion, lines: [[TextLine]], pages: [PaperPage]) -> [PaperAffiliation]? {
        let first = anchor.pageIndex
        let deferred = lines[first].contains {
            $0.text.localizedCaseInsensitiveContains("affiliations") && $0.text.localizedCaseInsensitiveContains("references")
        }
        var start = first
        if deferred {
            // A post-reference pointer is specific. Isolated numbers earlier
            // in the paper (figures or tables) must not anchor this search.
            guard let page = lines.indices.dropFirst(first + 1).last(where: { i in
                let entries = lines[i].filter { $0.text.hasPrefix("1 ") || $0.text.hasPrefix("2 ") || $0.text.hasPrefix("3 ") }
                return Set(entries.compactMap { $0.text.first }).count == 3 &&
                    entries.contains { isAuthorAffiliation($0.text) }
            }) else { return nil }
            start = page
        }
        scan: for i in lines.indices.dropFirst(start) {
            if number == 0 && !deferred && i > first + 1 { break }
            let previous = number
            let readingOrder = tableRows(lines[i], on: i, after: anchor, size: pages[i].size, deferred: deferred)
            for row in readingOrder {
                // Contact addresses may be printed on an institution row.
                // Preserve that row in the body if it carries additional evidence.
                let raw = row.text
                let text = addressBeforeContact(raw)
                if number > 0, raw.allSatisfy(\.isNumber), row.bounds.minY > pages[i].size.height * 0.85 { break }
                if number > 0, text.contains("@") { break }
                if number == 0 {
                    if !deferred && last < 30 && isRosterEnd(text) { break scan }
                    guard text.hasPrefix("1"), Self.number.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range.location == 0,
                          text.dropFirst().first?.isNumber != true else { continue }
                }
                if text.count == 1 && "´¨ˇ˜ˆ¸˘".contains(text) { continue }
                if number == last, let prior = used[i]?.last, prior.bounds.midY > row.bounds.midY + 10 { break scan }
                if text.contains("@") || Self.stop.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil || isRosterEnd(text) { break scan }
                if let preceding = used[i]?.last, row.bounds.minY - preceding.bounds.maxY > max(13, preceding.bounds.height * 1.6),
                   !text.hasPrefix(String(number + 1)) { break scan }
                if text.lowercased() == "\(number + 1) deceased." {
                    note = String(number + 1)
                    break scan
                }
                if (4...8).contains(text.count), text.first?.isLowercase == true, text.dropFirst().allSatisfy(\.isNumber) { continue }
                if number == last, text.hasSuffix("."), !text.contains(","),
                   text.split(separator: " ").count >= 5 { break scan }
                let value = text.components(separatedBy: " ¶").first ?? text
                consume(value, row: row, index: i, width: pages[i].size.width, deferred: deferred)
                if text != value || (text != raw && !raw.contains("@")) { break scan }
            }
            if number == last || (previous > 0 && number == previous) { break }
        }
        finish()
        if last == number + 1, let page = used.keys.max(),
           lines[page].contains(where: {
               $0.text.hasPrefix("\(last) ") && $0.text.localizedCaseInsensitiveContains("correspondence")
           }) { note = String(last) }
        guard output.count >= 2, output.first?.marker == "1", output[1].marker == "2",
              output.contains(where: { isAuthorAffiliation($0.name.text) }) || output.count >= 3 else { return nil }
        return output
    }

    private func addressBeforeContact(_ raw: String) -> String {
        if raw.contains("@"), let end = raw.firstIndex(of: ";"), !raw[..<end].contains("@") {
            return String(raw[..<end])
        }
        if let end = raw.range(of: " ✉") { return String(raw[..<end.lowerBound]) }
        return raw
    }

    private func tableRows(_ source: [TextLine], on i: Int, after anchor: PaperRegion,
                           size: CGSize, deferred: Bool) -> [TextLine] {
        let rows = source.filter {
            (i != anchor.pageIndex || $0.bounds.midY > anchor.bounds.midY + 1) &&
                !$0.text.hasPrefix("Article number, page") &&
                !($0.bounds.minY > size.height * 0.85 && $0.text.hasPrefix("Published by"))
        }
        // A continuation can sit under body text in either column.
        // Only skip prose if the expected number is followed by the next
        // number, both in the same column of a substantial address table.
        let width = size.width
        var tableRows = rows
        if last >= 20, !deferred, let first = rows.firstIndex(where: {
            $0.bounds.midX < width / 2 && $0.bounds.width < width * 0.49 &&
                containsLabel(number + 1, in: $0) && (number != 0 || $0.text.hasPrefix("1 "))
        }), first >= 4,
           rows[first...].prefix(12).contains(where: { containsLabel(number + 2, in: $0) }) {
            let top = rows[first].bounds.minY - 8
            tableRows.removeAll { $0.bounds.minY < top }
        }
        var readingOrder = ordered(tableRows, width: width)
        if !deferred && number > 0 {
            guard let first = readingOrder.firstIndex(where: { containsLabel(number + 1, in: $0) }) else { return [] }
            if first >= 5 {
                guard last >= 20, readingOrder[first].bounds.width < width * 0.5,
                      readingOrder[first...].prefix(6).contains(where: { containsLabel(number + 2, in: $0) }) else { return [] }
                readingOrder.removeFirst(first)
            }
        }
        return readingOrder
    }

    private func containsLabel(_ label: Int, in row: TextLine) -> Bool {
        InformationText.matches(Self.number, in: row.text).contains {
            InformationText.capture($0, 1, in: row.text) == String(label)
        }
    }

    private func consume(_ value: String, row: TextLine, index i: Int, width: CGFloat, deferred: Bool) {
        var cursor = value.startIndex
        var split = false
        let region = PaperRegion(pageIndex: i, bounds: row.bounds)
        for match in InformationText.matches(Self.number, in: value) {
            guard let range = Range(match.range, in: value),
                  let digits = InformationText.capture(match, 1, in: value), let code = Int(digits),
                  code <= last else { continue }
            // Only a new column or page may jump over clipped entries.
            let gap = deferred && code > number + 1 && range.lowerBound == value.startIndex &&
                (used[i]?.last.map { $0.bounds.midY > row.bounds.midY } ?? true)
            guard code == number + 1 || gap else { continue }
            // In long lists a single physical line can contain a street
            // number. A merged line normally joins the label to the preceding
            // address without whitespace. Do not split on "5 Place ..." or "2RD".
            if last > 20, range.lowerBound > cursor, value[value.index(before: range.lowerBound)].isWhitespace,
               !value[..<range.lowerBound].hasSuffix("; "),
               value[range].hasSuffix(" ") || !value[..<range.lowerBound].hasSuffix(", ") { continue }
            // Avoid interpreting the digit in a postal code like M5S
            // as an inline label. Large tables usually use a space.
            if last > 20, range.lowerBound > cursor, !value[range].hasSuffix(" "),
               value[value.index(before: range.lowerBound)].isLetter { continue }
            if gap && !regions.isEmpty {
                // The previous entry runs off the visible page.
                parts.removeAll()
                regions.removeAll()
            }
            if cursor < range.lowerBound {
                parts.append(String(value[cursor..<range.lowerBound]))
                regions.append(region)
            }
            finish()
            number = code
            split = true
            cursor = range.upperBound
        }
        // A standalone parent institute below short labels is shared.
        // Don't attach it to the last numbered label alone.
        if !split, last < 20, let prev = used[i]?.last, prev.bounds.height > row.bounds.height * 1.1,
           !prev.text.hasSuffix(","), !prev.text.hasSuffix("-"), isAuthorAffiliation(value),
           prev.bounds.width < width * 0.75, !value.hasPrefix("University,"),
           !value.hasSuffix(";"), value.contains(","), prev.text.count > 25, !prev.text.hasSuffix(" of") {
            finish()
            output.append(PaperAffiliation(marker: nil, name: PaperText(text: value, regions: [region])))
        } else {
            parts.append(String(value[cursor...]))
            regions.append(region)
        }
        used[i, default: []].append(row)
    }
}
