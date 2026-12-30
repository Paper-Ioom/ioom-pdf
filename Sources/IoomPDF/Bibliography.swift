import Foundation

public struct PaperBibliographicOccurrence: Codable {
    public let label: String?
    public let sectionIndex: Int
    public let blockIndex: Int
    public let text: PaperText
}

public struct PaperBibliographicEntry: Codable {
    public let id: String
    public let articleIndex: Int
    public let doi: String?
    public let authorText: String?
    public let title: String?
    public let year: String?
    public internal(set) var doiConflict: Bool?
    public internal(set) var occurrences: [PaperBibliographicOccurrence]
}

public struct PaperCitation: Codable {
    public let sectionIndex: Int
    public let blockIndex: Int
    /// UTF-16 range in the original article block.
    public let range: NSRange
    public let targets: [String]
}

enum Bibliography {
    private static let label = InformationText.pattern(#"^(?:\[(\d{1,4})\]|［(\d{1,4})］|(\d{1,3})[.)、])\s*(?=\p{L}|\d)"#)
    private static let dottedLabel = InformationText.pattern(#"^(\d{1,3})[.)、]\s*(?=\p{L}|\d)"#)
    private static let authorBiography = InformationText.pattern(
        #"^(?:\p{L}[\p{L}\p{M}’'-]+\s+){1,5}\p{L}[\p{L}\p{M}’'-]+\s*,\s*born in\s+\d{4}\b|^\p{Han}{2,5}\s*[,，]\s*\d{4}\s*年\s*生"#
    )
    private static let translatedAbstract = InformationText.pattern(#"^(?:Abstract|摘\s*要)\s*[:：]?\s+\p{L}"#)
    private static let bracketLabel = InformationText.pattern(#"^\[(\d{1,4})\]\s*(?=\p{L}|\d|$)"#)
    private static let plainLabel = InformationText.pattern(#"^(\d{1,3})\s+(?=\p{L})"#)
    private static let plainAuthorStart = try! NSRegularExpression(
        pattern: #"^(?:\p{Lu}[\p{L}\p{M}’'-]+(?:\s+\p{Lu}{1,3}){1,3}(?=[,.;:，．(]|\s+and\s)|\p{Han}{2,5}[，、。])"#
    )
    private static let nameYear = InformationText.pattern(
        #"^((?:\p{Lu}|\p{Han})[^!?。:]{1,120}?)\s*(?:\(((?:18|19|20)\d{2}[a-z]?)\)\s*[.。]?|[.。]\s+((?:18|19|20)\d{2}[a-z]?)[.。])\s*(.*)$"#
    )
    private static let authorStart = InformationText.pattern(
        #"^(?:\p{Lu}[\p{L}\p{M}’'-]+,\s*(?:\p{Lu}\.|[\p{Lu}][\p{Ll}])|\p{Han}{2,5}[，、])"#
    )
    private static let numberedAuthorStart = InformationText.pattern(
        #"^(?:\p{Lu}\.\s+\p{Lu}[\p{L}\p{M}’'-]+|\p{L}[\p{L}\p{M}’'-]+\s+\p{Lu}{1,3}(?:\b|\.)|\p{Han}{2,6}[，、])"#
    )
    private static let initialsAndTitle = InformationText.pattern(
        #"^((?:\p{L}[\p{L}\p{M}’'-]+,\s+(?:\p{Lu}\.(?:[-\s]+)?){1,4}(?:,\s*(?:and\s+)?|\s+and\s+)?){1,30})\s+(\p{Lu}[^.]{4,220})\."#
    )
    private static let quotedTitle = InformationText.pattern(#"[“\"]([^”\"]{4,250})[”\"]"#)
    private static let numberedCitation = InformationText.pattern(
        #"(?<![\p{Latin}\d_])[\[［]([1-9]\d{0,3}(?:\s*[,，;；–—-]\s*[1-9]\d{0,3})*)[\]］]"#
    )
    // Keep the original UTF-16 offsets, including for individual works in a
    // semicolon-separated group. Accept both "Lee et al. (2020)" and "(Lee, 2020)".
    private static let person = #"([\p{Lu}\p{Han}][\p{L}\p{M}’'-]+)(?:\s+et\s+al\.?|\s+(?:and|&)\s+([\p{Lu}\p{Han}][\p{L}\p{M}’'-]+))?"#
    private static let parenthetical = try! NSRegularExpression(
        pattern: #"(?<=[(（;；])\s*"# + person + #"[,，]\s*((?:18|19|20)\d{2}[a-z]?)(?=\s*[;；)）])"#
    )
    private static let narrative = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{M}’'-])"# + person + #"\s*[(（]((?:18|19|20)\d{2}[a-z]?)[)）]"#
    )
    private static let yearWithSuffix = InformationText.pattern(#"\b(?:18|19|20)\d{2}[a-z]?\b"#)
    private static let firstAuthor = try! NSRegularExpression(
        pattern: #"^([\p{Lu}\p{Han}][\p{L}\p{M}’'-]+),\s+\p{Lu}"#
    )

    private static func familyName(_ entry: PaperBibliographicEntry) -> String? {
        guard let author = entry.authorText else {
            guard let raw = entry.occurrences.first?.text.text else { return nil }
            return InformationText.captures(firstAuthor, in: raw, group: 1).first
        }
        // "Smith, J." and "Jane A. Smith, John Lee" use opposite name orders.
        let first = author.components(separatedBy: ",").first ?? author
        let individual = first.components(separatedBy: " and ")[0].components(separatedBy: " & ")[0]
        guard let last = individual.split(whereSeparator: \.isWhitespace).last else { return nil }
        if last.count > 1, last.first?.isUppercase == true, !last.hasSuffix(".") { return String(last) }
        return InformationText.captures(surname, in: author).first
    }
    private static let digits = InformationText.pattern(#"\d+"#)
    private static let dash = InformationText.pattern(#"(\d+)\s*[–—-]\s*(\d+)"#)
    private static let separator = InformationText.pattern(#"\s*[,，;；]\s*"#)
    private static let surname = InformationText.pattern(#"^(?:\p{Lu}[\p{L}\p{M}’'-]+|\p{Han}{2,5})(?=[,\s]|$)"#)

    private struct Row {
        let sectionIndex: Int
        let blockIndex: Int
        let line: TextLine
        let region: PaperRegion
    }

    static func parse(_ sections: [PaperSection], articleIndices: [Int], pageSizes: [CGSize] = [],
                      articleTitle: String? = nil)
        -> (entries: [PaperBibliographicEntry], citations: [PaperCitation]) {
        guard sections.contains(where: { $0.kind == .references }) else { return ([], []) }
        var entries: [PaperBibliographicEntry] = []
        var entryIndices: [String: [Int]] = [:]
        let exclusions = ReferenceExclusions(sections: sections, articleIndices: articleIndices,
                                             pageSizes: pageSizes, articleTitle: articleTitle)
        for (sectionIndex, section) in sections.enumerated() where section.kind == .references {
            let articleIndex = articleIndices[sectionIndex]
            let sectionRows = referenceRows(in: section, sectionIndex: sectionIndex, pageSizes: pageSizes, exclusions: exclusions)
            let reflow = WordReflow(sectionRows.map { $0.line.text })
            // A bare number starts a reference when the section itself shows a numbered list.
            let plainNumbers = Set(sectionRows.compactMap { plainEntryLabel(in: $0.line.text).flatMap(Int.init) })
            let allowsPlainLabels = plainNumbers.contains(1) && plainNumbers.contains(2)
                && (plainNumbers.contains(3) || plainNumbers.count == 2)
            let bracketNumbers = Set(sectionRows.compactMap { bracketEntryLabel(in: $0.line.text) })
            let explicitlyBracketed = ["1", "2", "3"].allSatisfy(bracketNumbers.contains)
            let ordinaryNumbers = Set(sectionRows.compactMap { entryLabel(in: $0.line.text) })
            let sequential = NumberedReferenceRows.labels(in: sectionRows.map(\.line))
            let headers = sequential.isEmpty ? [] : NumberedReferenceRows.runningHeaders(
                in: sectionRows.map(\.line), pages: sectionRows.map(\.region.pageIndex))
            let explicitlyNumbered = explicitlyBracketed || allowsPlainLabels || !sequential.isEmpty
                || ["1", "2", "3"].allSatisfy(ordinaryNumbers.contains)
            let hangingLayout = AuthorYearReferenceLayout(explicitlyNumbered ? [] : sectionRows.map(\.line))
            var pending: [Row] = []
            var currentLabel: String?
            var lastNumber: Int?
            func flush() {
                guard let first = pending.first else { return }
                let text = reflow.join(pending.map(\.line))
                let doi = InformationText.normalizedDOI(text)
                let detail = details(of: text, allowPlainLabel: currentLabel != nil && (allowsPlainLabels || !sequential.isEmpty))
                let fingerprint = doi ?? InformationText.identity(text)
                let key = "\(articleIndex)/\(doi == nil ? "text" : "doi")/\(fingerprint)"
                let occurrence = PaperBibliographicOccurrence(
                    label: currentLabel, sectionIndex: first.sectionIndex, blockIndex: first.blockIndex,
                    text: PaperText(text: text, regions: pending.map(\.region))
                )
                let possible = entryIndices[key] ?? []
                let compatible = possible.filter { agrees(entries[$0], with: detail) }
                if compatible.count == 1, let index = compatible.first {
                    entries[index].occurrences.append(occurrence)
                } else {
                    if doi != nil {
                        for index in possible { entries[index].doiConflict = true }
                    }
                    entryIndices[key, default: []].append(entries.count)
                    entries.append(PaperBibliographicEntry(id: "bib-\(entries.count + 1)", articleIndex: articleIndex,
                                                          doi: doi, authorText: detail.author, title: detail.title,
                                                          year: detail.year, doiConflict: doi != nil && !possible.isEmpty ? true : nil,
                                                          occurrences: [occurrence]))
                }
                pending.removeAll(keepingCapacity: true)
            }
            for (index, row) in sectionRows.enumerated() where !headers.contains(index) {
                let text = row.line.text
                let number: String?
                if explicitlyBracketed {
                    number = bracketEntryLabel(in: text)
                } else if let confirmed = sequential[index] {
                    number = confirmed
                } else if allowsPlainLabels {
                    number = plainEntryLabel(in: text)
                } else if let label = entryLabel(in: text) {
                    number = label
                } else if explicitlyNumbered, let lastNumber,
                          let label = InformationText.captures(dottedLabel,
                              in: text.precomposedStringWithCompatibilityMapping, group: 1).first,
                          Int(label) == lastNumber + 1 {
                    // Organizations can be reference authors in a confirmed dotted list.
                    number = label
                } else {
                    number = nil
                }
                if number == nil, !sequential.isEmpty, let first = pending.first,
                   NumberedReferenceRows.startsAfterword(row.line, lastEntry: first.line, previous: pending.last?.line) { break }
                if number == nil, lastNumber != nil, !InformationText.matches(authorBiography, in: text).isEmpty,
                   !sectionRows.dropFirst(index + 1).contains(where: { entryLabel(in: $0.line.text) != nil }) {
                    break
                }
                if allowsPlainLabels, number == nil, let first = pending.first,
                   row.line.bounds.height >= first.line.bounds.height * 1.45, text.count >= 15,
                   sectionRows.dropFirst(index + 1).prefix(24).contains(where: {
                       !InformationText.matches(translatedAbstract, in: $0.line.text).isEmpty
                   }) {
                    // The translated front matter printed after the bibliography is a separate region.
                    break
                }
                let startsNamed = !explicitlyNumbered && startsNamedEntry(
                    row, first: pending.first, previous: pending.last,
                    next: index + 1 < sectionRows.count ? sectionRows[index + 1] : nil, layout: hangingLayout
                )
                if number != nil || startsNamed {
                    flush()
                    currentLabel = number
                    if let number = number.flatMap(Int.init) { lastNumber = number }
                    pending.append(row)
                } else if !pending.isEmpty {
                    pending.append(row)
                }
            }
            flush()
        }
        return (entries, citations(in: sections, articleIndices: articleIndices, entries: entries))
    }

    private static func rows(in section: PaperSection, sectionIndex: Int, exclusions: ReferenceExclusions) -> [Row] {
        (section.blocks ?? []).enumerated().flatMap { blockIndex, item -> [Row] in
            guard !exclusions.contains(section: sectionIndex, block: blockIndex),
                  item.block.kind == .paragraph, let value = item.block.text,
                  let single = TextLine(text: value, bounds: item.region.bounds,
                                        endsInSoftHyphen: item.block.endsInSoftHyphen) else { return [] }
            return (item.block.sourceLines ?? [single]).map { line in
                Row(sectionIndex: sectionIndex, blockIndex: blockIndex, line: line,
                    region: PaperRegion(pageIndex: item.region.pageIndex, bounds: line.bounds))
            }
        }
    }

    private static func referenceRows(in section: PaperSection, sectionIndex: Int, pageSizes: [CGSize],
                                      exclusions: ReferenceExclusions) -> [Row] {
        let all = rows(in: section, sectionIndex: sectionIndex, exclusions: exclusions)
        guard !pageSizes.isEmpty else { return all }
        // A repeated citation in the page furniture can look exactly like a reference.
        // Allow a variable final folio, and require matching text and position across pages.
        var positions: [String: [Int]] = [:]
        var repeated = Set<Int>()
        for (i, row) in all.enumerated() {
            let page = row.region.pageIndex
            guard pageSizes.indices.contains(page) else { continue }
            let y = row.line.bounds.midY / pageSizes[page].height
            guard y < 0.075 || y > 0.9 else { continue }
            let text = row.line.text
            guard let token = text.split(separator: " ").last, token.count <= 5,
                  token.allSatisfy(\.isNumber), let folio = Int(token) else { continue }
            // The printed folio advances with the physical page. Duplicate pages
            // or two real references ending in the same year do not meet this test.
            let key = "\(folio - page)/\(text.dropLast(token.count))"
            if let j = positions[key]?.first(where: {
                let other = all[$0].region
                return other.pageIndex != page && abs(row.line.bounds.minX - other.bounds.minX) < 5
                    && abs(y - other.bounds.midY / pageSizes[other.pageIndex].height) < 0.005
            }) {
                repeated.insert(j)
                repeated.insert(i)
            } else {
                positions[key, default: []].append(i)
            }
        }
        return all.enumerated().compactMap { repeated.contains($0.offset) ? nil : $0.element }
    }

    static func isNumberedEntry(_ text: String) -> Bool {
        entryLabel(in: text) != nil && details(of: text).author != nil
            || plainEntryLabel(in: text) != nil || NumberedReferenceRows.hasAuthorList(text)
    }

    private static func entryLabel(in raw: String) -> String? {
        let text = raw.precomposedStringWithCompatibilityMapping
        guard let match = InformationText.matches(label, in: text).first else { return nil }
        if let bracketed = InformationText.capture(match, 1, in: text)
            ?? InformationText.capture(match, 2, in: text) { return bracketed }
        guard let prefix = Range(match.range, in: text) else { return nil }
        let remainder = String(text[prefix.upperBound...])
        guard !InformationText.matches(nameYear, in: remainder).isEmpty
            || !InformationText.matches(authorStart, in: remainder).isEmpty
            || !InformationText.matches(numberedAuthorStart, in: remainder).isEmpty else { return nil }
        return InformationText.capture(match, 3, in: text)
    }

    private static func bracketEntryLabel(in text: String) -> String? {
        InformationText.captures(bracketLabel, in: text.precomposedStringWithCompatibilityMapping, group: 1).first
    }

    private static func plainEntryLabel(in raw: String) -> String? {
        let text = raw.precomposedStringWithCompatibilityMapping
        guard let match = InformationText.matches(plainLabel, in: text).first,
              let prefix = Range(match.range, in: text) else { return nil }
        let remainder = String(text[prefix.upperBound...])
        guard !InformationText.matches(plainAuthorStart, in: remainder).isEmpty
            || !InformationText.matches(authorStart, in: remainder).isEmpty else { return nil }
        return InformationText.capture(match, 1, in: text)
    }

    private static func startsNamedEntry(_ row: Row, first: Row?, previous: Row?,
                                         next: Row?, layout: AuthorYearReferenceLayout) -> Bool {
        let continuation = next?.region.pageIndex == row.region.pageIndex ? next?.line : nil
        if let decision = layout.startsEntry(row.line, followedBy: continuation) { return decision }
        let newBlock = previous?.blockIndex != row.blockIndex
        let x = row.line.bounds.minX
        let separated = previous.map { $0.region.pageIndex == row.region.pageIndex
            && row.line.bounds.minY - $0.line.bounds.maxY > 0.35 * row.line.bounds.height } ?? false
        let atStart = (newBlock || separated) && ((first.map { $0.line.bounds.minX + 4 >= x } ?? true)
            || (previous.map { x + 4 < $0.line.bounds.minX } ?? false))
        // In a flush-left list, a corporate author list can wrap onto a second
        // name-and-year line without starting another citation.
        if !newBlock && !separated, let opening = first?.line.text, let previous = previous?.line.text,
           AuthorYearReferenceLayout.isCollective(opening),
           previous.hasSuffix(",") || previous.range(of: #"\b\p{Lu}\.$"#, options: .regularExpression) != nil {
            return false
        }
        let text = row.line.text
        return isNamedEntry(text, atBlockStart: atStart) || (atStart && AuthorYearReferenceLayout.isCollective(text))
    }

    private static func isNamedEntry(_ text: String, atBlockStart: Bool) -> Bool {
        if let match = InformationText.matches(nameYear, in: text).first,
           let author = InformationText.capture(match, 1, in: text),
           author.count <= 120, author.split(separator: " ").count <= 13 { return true }
        return atBlockStart && !InformationText.matches(authorStart, in: text).isEmpty
    }

    private static func details(of raw: String, allowPlainLabel: Bool = false)
        -> (author: String?, title: String?, year: String?) {
        let text = raw.precomposedStringWithCompatibilityMapping
        let leading = allowPlainLabel && !InformationText.matches(plainLabel, in: text).isEmpty ? plainLabel : label
        let body = leading.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                     withTemplate: "")
        let quoted = InformationText.captures(quotedTitle, in: body, group: 1).first
        guard let match = InformationText.matches(nameYear, in: body).first else {
            let years = InformationText.captures(yearWithSuffix, in: body)
            let match = InformationText.matches(initialsAndTitle, in: body).first
            let author = match.flatMap { InformationText.capture($0, 1, in: body) }
            let title = match.flatMap { InformationText.capture($0, 2, in: body) }
            return (author, quoted ?? title, years.last)
        }
        let author = InformationText.capture(match, 1, in: body)
        let year = InformationText.capture(match, 2, in: body) ?? InformationText.capture(match, 3, in: body)
        let tail = InformationText.capture(match, 4, in: body)
        // A title ending at a sentence boundary has a stronger boundary than an arbitrary comma.
        let firstSentence = tail.flatMap { value in
            value.range(of: ". ").map { String(value[..<$0.lowerBound]) }
        }
        return (author, quoted ?? firstSentence, year)
    }

    private static func agrees(_ entry: PaperBibliographicEntry, with detail: (author: String?, title: String?, year: String?))
        -> Bool {
        if let year = entry.year, let other = detail.year, year.lowercased() != other.lowercased() { return false }
        if let title = entry.title, let other = detail.title,
           InformationText.identity(title) != InformationText.identity(other) { return false }
        if let author = entry.authorText, let other = detail.author,
           let first = InformationText.captures(surname, in: author).first,
           let second = InformationText.captures(surname, in: other).first,
           InformationText.identity(first) != InformationText.identity(second) { return false }
        return true
    }

    private static func citations(in sections: [PaperSection], articleIndices: [Int],
                                  entries: [PaperBibliographicEntry]) -> [PaperCitation] {
        guard !entries.isEmpty else { return [] }
        var labels: [Int: [String: Set<String>]] = [:]
        var names: [Int: [String: Set<String>]] = [:]
        var authors: [String: Set<String>] = [:]
        for entry in entries {
            for label in entry.occurrences.compactMap(\.label) {
                labels[entry.articleIndex, default: [:]][label, default: []].insert(entry.id)
            }
            if let family = familyName(entry), let year = entry.year {
                let list = entry.authorText ?? entry.occurrences.first?.text.text.components(separatedBy: ". ").first ?? ""
                authors[entry.id] = Set(list.split { !$0.isLetter && !"’'-".contains($0) }
                    .map { InformationText.identity(String($0)) })
                names[entry.articleIndex, default: [:]][InformationText.identity(family + " " + year), default: []]
                    .insert(entry.id)
            }
        }

        var result: [PaperCitation] = []
        for (sectionIndex, section) in sections.enumerated() where section.kind != .references {
            let article = articleIndices[sectionIndex]
            for (blockIndex, item) in (section.blocks ?? []).enumerated() {
                guard item.block.kind == .paragraph || item.block.kind == .figure,
                      let text = item.block.text else { continue }
                var matches: [(NSRange, [String])] = []
                if let index = labels[article] {
                    for match in InformationText.matches(numberedCitation, in: text) {
                        guard let list = InformationText.capture(match, 1, in: text) else { continue }
                        let numbers = citationNumbers(list)
                        let targets = numbers.compactMap { index[$0]?.count == 1 ? index[$0]?.first : nil }
                        if !targets.isEmpty, targets.count == numbers.count { matches.append((match.range, targets)) }
                    }
                }
                if let index = names[article] {
                    for expression in [parenthetical, narrative] {
                        for match in InformationText.matches(expression, in: text) {
                            guard let name = InformationText.capture(match, 1, in: text),
                                  let year = InformationText.capture(match, 3, in: text),
                                  let targets = index[InformationText.identity(name + " " + year)] else { continue }
                            var candidates = targets
                            if let other = InformationText.capture(match, 2, in: text) {
                                candidates = candidates.filter { authors[$0]?.contains(InformationText.identity(other)) == true }
                            }
                            guard candidates.count == 1, let target = candidates.first else { continue }
                            var span = match.range
                            if expression === parenthetical {
                                let body = text as NSString
                                let end = NSMaxRange(span)
                                if span.location > 0, end < body.length,
                                   [40, 0xFF08].contains(Int(body.character(at: span.location - 1))),
                                   [41, 0xFF09].contains(Int(body.character(at: end))) {
                                    span = NSRange(location: span.location - 1, length: span.length + 2)
                                } else {
                                    span = NSRange(location: match.range(at: 1).location,
                                                   length: end - match.range(at: 1).location)
                                }
                            }
                            matches.append((span, [target]))
                        }
                    }
                }
                for (range, targets) in matches.sorted(by: { $0.0.location < $1.0.location }) {
                    var seen = Set<String>()
                    result.append(PaperCitation(sectionIndex: sectionIndex, blockIndex: blockIndex, range: range,
                                                targets: targets.filter { seen.insert($0).inserted }))
                }
            }
        }
        return result
    }

    private static func citationNumbers(_ list: String) -> [String] {
        var result: [String] = []
        let source = list as NSString
        var start = 0
        let separators = InformationText.matches(separator, in: list).map(\.range)
        for range in separators + [NSRange(location: source.length, length: 0)] {
            let part = source.substring(with: NSRange(location: start, length: range.location - start))
            start = NSMaxRange(range)
            if let run = InformationText.matches(dash, in: part).first {
                guard let lower = InformationText.capture(run, 1, in: part).flatMap(Int.init),
                      let upper = InformationText.capture(run, 2, in: part).flatMap(Int.init),
                      (0...100).contains(upper - lower) else { return [] }
                result.append(contentsOf: (lower...upper).map(String.init))
            } else {
                result += InformationText.captures(digits, in: part)
            }
        }
        return result
    }
}
