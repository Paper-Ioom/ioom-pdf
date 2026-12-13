import CoreGraphics
import Foundation

extension PaperFrontMatter {
    /// Resolve against original rows, before paragraph reflow can mix columns,
    /// or treat the addresses as part of the bibliography.
    mutating func resolveAffiliations(lines: [[TextLine]], pages: inout [PaperPage]) {
        guard var people = authors, let byline, let anchor = byline.regions.last,
              lines.indices.contains(anchor.pageIndex), lines.count == pages.count else { return }
        let markers = Set(people.flatMap { $0.affiliationMarkers ?? [] })
        if markers.isEmpty {
            resolveGroups(people: &people, byline: byline, lines: lines, pages: &pages)
        } else if markers.allSatisfy({ $0.count == 1 && "*∗†‡§".contains($0) }) {
            let definitions = symbolAddresses(lines[anchor.pageIndex])
            if definitions.count == markers.count, Set(definitions.map({ $0.0 })) == markers {
                affiliations = definitions.map { mark, text, row in
                    let region = PaperRegion(pageIndex: anchor.pageIndex, bounds: row.bounds)
                    return PaperAffiliation(marker: mark, name: PaperText(text: text, regions: [region]))
                }
            }
        } else if let last = markers.compactMap(Int.init).max(), last > 1 {
            let table = AddressTable(last: last)
            if let rows = table.read(after: anchor, lines: lines, pages: pages),
               Set(rows.compactMap(\.marker)).isSuperset(of: (affiliations ?? []).compactMap(\.marker)) {
                affiliations = rows
                table.removeRows(in: &pages)
                if let note = table.note {
                    for i in people.indices where people[i].affiliationMarkers?.contains(note) == true {
                        let rest = people[i].affiliationMarkers?.filter { $0 != note }
                        people[i].affiliationMarkers = rest?.isEmpty == true ? nil : rest
                        people[i].noteMarkers = (people[i].noteMarkers ?? []) + [note]
                    }
                }
            }
        }
        if let affiliations, !markers.isEmpty {
            let indices = Dictionary(grouping: affiliations.indices, by: { affiliations[$0].marker })
            for i in people.indices {
                let links = (people[i].affiliationMarkers ?? []).compactMap { marker -> Int? in
                    guard let matches = indices[marker], matches.count == 1, let index = matches.first,
                          !affiliations[index].name.text.localizedCaseInsensitiveContains("authors contributed equally")
                    else { return nil }
                    return index
                }
                if !links.isEmpty {
                    var seen: Set<Int> = []
                    people[i].affiliationIndices = links.filter { seen.insert($0).inserted }
                }
            }
        }
        authors = people
    }
}

private final class AddressTable {
    private static let number = try! NSRegularExpression(pattern: #"(?:(?<!\d)|(?<=\d{5}))([1-9]\d{0,2})\s*(?=[\p{Lu}\p{Han}]|\p{Ll}{1,3}\p{Lu})"#)
    private static let stop = InformationText.pattern(
        #"^(?:[*∗⋆†‡¶§]|Editor:|Correspond(?:ence|ing)|Received\b|Published by|DOI:|Submitted|Abstract\b|Keywords\b|摘要|关键词|©|https?://|arXiv:|\d+\. +[A-Z])"#)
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
            pages[index].removeRosterRows(rows.filter { !$0.text.contains(" ¶") && !$0.text.contains(" ✉") })
        }
    }

    private func finish() {
        let joined = parts.reduce(into: "") { value, part in
            if !value.isEmpty && !value.hasSuffix("-") { value += " " }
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
        guard last >= 20, rows.filter({ $0.bounds.maxX <= mid + 2 }).count >= 4,
              rows.filter({ $0.bounds.minX >= mid - 2 }).count >= 4 else { return rows }
        return rows.filter { $0.bounds.midX < mid } + rows.filter { $0.bounds.midX >= mid }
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
            var rows = lines[i].filter {
                (i != first || $0.bounds.midY > anchor.bounds.midY + 1) &&
                    !$0.text.hasPrefix("Article number, page") &&
                    !($0.bounds.minY > pages[i].size.height * 0.85 && $0.text.hasPrefix("Published by"))
            }
            // Full-width prose above a two-column footnote table can precede
            // either column. Anchor a continuation with its next actual ID.
            if last >= 20, !deferred, let head = rows.first(where: {
                $0.text.range(of: "(?<![0-9])\(number + 1) +[A-Z]", options: .regularExpression) != nil
            }), head.bounds.width < pages[i].size.width * 0.5,
               rows.prefix(while: { $0.bounds.midY < head.bounds.midY }).contains(where: { isRosterEnd($0.text) }) {
                rows.removeAll { $0.bounds.minY < head.bounds.minY - head.bounds.height }
            }
            let previous = number
            let readingOrder = ordered(rows, width: pages[i].size.width)
            // A short tail can wrap onto a new page. Require the expected ID
            // near the start before treating unrelated prose as a continuation.
            if number > 0 && !deferred && !readingOrder.prefix(5).contains(where: { row in
                InformationText.matches(Self.number, in: row.text).contains {
                    InformationText.capture($0, 1, in: row.text) == String(number + 1)
                }
            }) { break }
            for row in readingOrder {
                let text = row.text.components(separatedBy: " ✉").first ?? row.text
                if number == 0 {
                    if !deferred && last < 30 && isRosterEnd(text) { break scan }
                    guard text.hasPrefix("1"), Self.number.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range.location == 0,
                          text.dropFirst().first?.isNumber != true else { continue }
                }
                if text.count == 1 && "´¨ˇ˜ˆ¸˘".contains(text) { continue }
                if number == last, let prior = used[i]?.last, prior.bounds.midY > row.bounds.midY + 10 { break scan }
                if text.contains("@") || !InformationText.matches(Self.stop, in: text).isEmpty || isRosterEnd(text) { break scan }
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
                if text != value || text != row.text { break scan }
            }
            if number == last || (previous > 0 && number == previous) { break }
        }
        finish()
        guard output.count >= 2, output.first?.marker == "1", output[1].marker == "2",
              output.contains(where: { isAuthorAffiliation($0.name.text) }) || output.count >= 3 else { return nil }
        return output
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

// Symbol footnotes may instead be contribution or contact notes. Only
// interpret a complete set of definitions with institutional evidence.
private func symbolAddresses(_ rows: [TextLine]) -> [(String, String, TextLine)] {
    var result: [(String, String, TextLine)] = []
    for line in rows {
        guard let mark = line.text.first, "*∗†‡§".contains(mark),
              line.text.dropFirst().hasPrefix(". ") else { continue }
        let address = String(line.text.dropFirst(3)).components(separatedBy: ". Corresponding").first ?? ""
        guard !address.contains("@"), address.contains(","), !address.hasSuffix("."),
              !address.localizedCaseInsensitiveContains("contribution") else { continue }
        result.append((String(mark), address, line))
    }
    return result
}

extension PageLayout {
    func symbolByline(in head: [TextLine]) -> Byline? {
        guard let start = head.firstIndex(where: { $0.text.contains(",") && $0.text.contains(where: { "*∗†‡§".contains($0) }) })
        else { return nil }
        let addresses = symbolAddresses(lines)
        let symbols = Set(addresses.map { $0.0 })
        guard symbols.count >= 2, symbols.count == addresses.count,
              addresses.contains(where: { isAuthorAffiliation($0.1) }) else { return nil }
        let rows = Array(head[start...].prefix { row in !isRosterEnd(row.text) && !row.text.contains("@") })
        var people: [PaperAuthor] = []
        for part in Byline.joined(rows).split(separator: ",") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard let symbol = piece.last, symbols.contains(String(symbol)) else { return nil }
            let name = String(piece.dropLast()).trimmingCharacters(in: .whitespaces)
            guard Byline.named(name) else { return nil }
            people.append(PaperAuthor(name: name, affiliationMarkers: [String(symbol)], noteMarkers: nil,
                                      isCorresponding: nil, email: nil))
        }
        guard Set(people.flatMap { $0.affiliationMarkers ?? [] }) == symbols else { return nil }
        return Byline(authors: people, rows: rows)
    }
}

extension PaperFrontMatter {
    // A run of aligned names followed by a smaller address belongs to that
    // address. An intervening name starts the next group. Keep a single entry
    // for a repeated address, preserving every occurrence as evidence.
    private mutating func resolveGroups(people: inout [PaperAuthor], byline: PaperText,
                                        lines: [[TextLine]], pages: inout [PaperPage]) {
        let anchors = byline.regions
        guard people.count >= 2, people.contains(where: { $0.email != nil }),
              let first = anchors.first, let last = anchors.last else { return }
        let onePerLine = anchors.count == people.count
        var groups: [(Range<Int>, Int, [TextLine])] = []
        var start = 0
        for (i, anchor) in anchors.enumerated() where onePerLine || i == anchors.count - 1 {
            let page = anchor.pageIndex
            let next = i + 1 < anchors.count && anchors[i + 1].pageIndex == page ? anchors[i + 1].bounds.midY : .infinity
            var address: [TextLine] = []
            for row in lines[page] where row.bounds.midY > anchor.bounds.midY && row.bounds.midY < next {
                if row.text.count == 1 && "´¨ˇ˜ˆ¸˘".contains(row.text) { continue }
                guard !isRosterEnd(row.text), !row.text.contains("@"), !row.text.contains(":"),
                      (!row.text.hasSuffix(".") || row.text.hasSuffix("U.S.")),
                      (Byline.normalizedAccents(row.text).first?.isUppercase == true ||
                        (row.text.contains(".") && row.text.contains(","))),
                      abs(row.bounds.minX - first.bounds.minX) < 8,
                      row.bounds.height <= max(anchor.bounds.height, first.bounds.height) * 1.05,
                      row.bounds.minY - (address.last?.bounds ?? anchor.bounds).maxY < first.bounds.height * 2.1
                else { break }
                address.append(row)
            }
            guard !address.isEmpty else { continue }
            let end = onePerLine ? i + 1 : people.count
            groups.append((start..<end, page, address))
            start = end
        }
        guard start == people.count, !groups.isEmpty else { return }
        let corroborated = groups.contains { $0.2.contains { isAuthorAffiliation($0.text) } }
        let shared = groups.count == 1 && groups[0].2.count == 1 && first.pageIndex == last.pageIndex
        let company = shared ? groups[0].2[0].text.lowercased() : ""
        guard corroborated || (!company.isEmpty && people.filter({
            $0.email?.lowercased().contains("@\(company).") == true
        }).count >= 2) else { return }

        var table: [PaperAffiliation] = []
        for (indices, page, address) in groups {
            var chunks: [[TextLine]] = []
            for row in address {
                if let prior = chunks.last?.last, prior.text.contains(","), !prior.text.hasSuffix(","),
                   prior.bounds.maxX < first.bounds.maxX - 5, row.text.contains(",") {
                    chunks.append([row])
                } else if chunks.isEmpty { chunks.append([row]) }
                else { chunks[chunks.count - 1].append(row) }
            }
            var links: [Int] = []
            for chunk in chunks {
                let text = Byline.joined(chunk)
                let index = table.firstIndex { $0.name.text == text } ?? table.count
                var regions = chunk.map { PaperRegion(pageIndex: page, bounds: $0.bounds) }
                if index < table.count { regions = table[index].name.regions + regions }
                let entry = PaperAffiliation(marker: nil, name: PaperText(text: text, regions: regions))
                if index < table.count { table[index] = entry } else { table.append(entry) }
                if !links.contains(index) { links.append(index) }
            }
            for i in indices { people[i].affiliationIndices = links }
            pages[page].removeRosterRows(address)
        }
        affiliations = table
    }
}
