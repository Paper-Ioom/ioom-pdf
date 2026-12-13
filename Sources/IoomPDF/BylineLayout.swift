import CoreGraphics
import Foundation

/// A self-contained signature where the author-to-address links can be
/// established before reflow. Keep all original boxes for both roles.
struct BylineLayout {
    var byline = Byline()
    var addresses: [PaperAffiliation] = []
    var addressRows: [TextLine] = []
    let page: Int

    mutating func append(_ text: String, rows: [TextLine], marker: String? = nil) -> Int {
        addresses.record(text, rows: rows, page: page, marker: marker)
    }

    static func detect(_ input: ArraySlice<TextLine>, page: Int = 0, cover: String? = nil,
                       characters: (CGRect) -> [SpatialCharacter]) -> Self? {
        let lines = Array(input.prefix(65).prefix { !isRosterEnd($0.text) || ($0.text.dropFirst().hasPrefix(". ") && Byline.named($0.text)) })
        guard lines.count >= 2 else { return nil }
        if let grid = grid(lines, page: page) { return grid }
        if let labels = labeled(lines, page: page, cover: cover, characters: characters) { return labels }
        if page == 0 {
            if let matrix = sharedGrid(lines, characters: characters) { return matrix }
            return inlineAddresses(lines)
        }
        return nil
    }

    /// A row of names above matching address cells. Pair only across
    /// adjacent baselines, with the same column count and aligned centers.
    private static func grid(_ lines: [TextLine], page: Int) -> Self? {
        guard abs(lines[0].bounds.midY - lines[1].bounds.midY) < 3 else { return nil }
        var bands: [[TextLine]] = []
        for line in lines {
            if let first = bands.last?.first, abs(first.bounds.midY - line.bounds.midY) < 3 {
                bands[bands.count - 1].append(line)
            } else { bands.append([line]) }
        }
        var result = Self(page: page)
        var i = 0
        while i + 1 < bands.count {
            let names = bands[i].sorted { $0.bounds.minX < $1.bounds.minX }
            let orgs = bands[i + 1].sorted { $0.bounds.minX < $1.bounds.minX }
            guard !names.isEmpty, orgs.count == names.count, orgs.allSatisfy({ isAuthorAffiliation($0.text) }),
                  zip(names, orgs).allSatisfy({ a, b in
                      abs(a.bounds.midX - b.bounds.midX) < max(a.bounds.height, b.bounds.width * 0.18)
                          && b.bounds.minY - a.bounds.maxY < a.bounds.height
                  }) else { return nil }
            i += 2
            // A repeated location can appear between the institution and
            // each email. Do not treat that location as a second name row.
            var locations: [TextLine] = []
            if i + 1 < bands.count, bands[i].count == orgs.count,
               bands[i + 1].allSatisfy({ $0.text.contains("@") }),
               Set(bands[i].map(\.text)).count == 1, !bands[i][0].text.contains("@"),
               bands[i][0].bounds.minY - orgs[0].bounds.maxY < orgs[0].bounds.height {
                locations = bands[i].sorted { $0.bounds.minX < $1.bounds.minX }
                i += 1
            }
            let mail = i < bands.count && bands[i].count == orgs.count && bands[i].allSatisfy { $0.text.contains("@") }
                ? bands[i].sorted { $0.bounds.minX < $1.bounds.minX } : []
            if !mail.isEmpty { i += 1 }
            for j in names.indices {
                let people = authorNames(names[j].text)
                guard !people.isEmpty, people.allSatisfy({ $0.affiliationMarkers == nil }) else { return nil }
                let rows = [orgs[j]] + (locations.isEmpty ? [] : [locations[j]])
                let link = result.append(Byline.joined(rows), rows: rows)
                for person in people {
                    var author = person
                    if people.count == 1, !mail.isEmpty, !mail[j].text.contains(" "),
                       !mail[j].text.contains("{"), abs(mail[j].bounds.midX - names[j].bounds.midX) < 12 {
                        author = PaperAuthor(name: person.name, affiliationMarkers: nil, noteMarkers: person.noteMarkers,
                                             isCorresponding: nil, email: mail[j].text)
                    }
                    author.affiliationIndices = [link]
                    result.byline.authors.append(author)
                }
            }
            result.byline.rows += names
            result.addressRows += orgs + locations
        }
        return result.addresses.isEmpty || i != bands.count ? nil : result
    }

    private static func sharedGrid(_ lines: [TextLine], characters: (CGRect) -> [SpatialCharacter]) -> Self? {
        guard lines.count >= 3, let tail = lines.last, tail.text.count < 70,
              isAuthorAffiliation(tail.text) || tail.text.range(of: #"^[A-Z]{2,}, \p{Lu}\p{L}+$"#, options: .regularExpression) != nil,
              lines.dropLast().allSatisfy({ !$0.text.contains("@") && !$0.text.contains(",") &&
                  $0.text.split(separator: " ").count >= 4 && !isAuthorAffiliation($0.text) }) else { return nil }
        var layout = Self(page: 0)
        let id = layout.append(tail.text, rows: [tail])
        var count: Int?
        for row in lines.dropLast() {
            let cells = Byline.columnPeople(row, characters: characters)
            guard cells.count >= 2, cells.count == (count ?? cells.count), cells.allSatisfy({ $0.count == 1 }) else { return nil }
            count = cells.count
            for cell in cells {
                var person = cell[0]
                guard person.affiliationMarkers == nil else { return nil }
                person.affiliationIndices = [id]
                layout.byline.authors.append(person)
            }
            layout.byline.rows.append(row)
        }
        layout.addressRows = [tail]
        return layout
    }

    /// Inline employer, confirmed by a repeated mail domain and by the
    /// same employer token following at least three different names.
    private static func inlineAddresses(_ rows: [TextLine]) -> Self? {
        guard rows.count >= 4, rows.prefix(3).contains(where: { $0.text.contains("@") }),
              rows.contains(where: { $0.text.contains(",") && !$0.text.contains("@") }) else { return nil }
        var result = Self(page: 0)
        var i = 0
        var counts: [String: Int] = [:]
        while i < rows.count {
            let start = i
            if !rows[i].text.contains("@"), i + 1 < rows.count,
               abs(rows[i + 1].bounds.midY - rows[i].bounds.midY) < 2 { i += 1 }
            let cells = Array(rows[start...i])
            let value = Byline.joined(cells)
            guard let gap = value.lastIndex(of: " ") else { return nil }
            let email = String(value[value.index(after: gap)...])
            let parts = email.split(separator: "@")
            guard parts.count == 2, let domain = parts[1].split(separator: ".").first, domain.count >= 3 else { return nil }
            let text = String(value[..<gap])
            let tokens = text.split(separator: " ")
            let split = tokens.indices.dropFirst(2).first { tokens[$0].lowercased() == domain.lowercased() }
            let person = tokens.prefix(split ?? tokens.count).joined(separator: " ")
            guard Byline.named(person) else { return nil }
            i += 1
            var address: String
            var evidence = [rows[start]]
            if let split {
                address = tokens[split...].joined(separator: " ")
                counts[domain.lowercased(), default: 0] += 1
            } else {
                let tail = Array(rows[i...].prefix { !$0.text.contains("@") && $0.bounds.height < rows[start].bounds.height * 0.95 })
                guard let first = tail.first, first.text.lowercased().hasPrefix(domain.lowercased() + " ") else { return nil }
                evidence = tail
                address = Byline.joined(tail)
                result.addressRows += tail
                i += tail.count
            }
            let links = address.components(separatedBy: "; ").map { result.append($0, rows: evidence) }
            result.byline.rows += cells
            result.byline.authors.append(PaperAuthor(name: person, affiliationMarkers: nil, affiliationIndices: links,
                                                      noteMarkers: nil, isCorresponding: nil, email: email))
        }
        return counts.values.contains(where: { $0 >= 3 }) ? result : nil
    }
}

extension BylineLayout {
    /// Recognize a proceedings cover only when the actual article repeats
    /// its title and all of the detected names occur on the cover too.
    static func afterCover(_ rows: [[TextLine]], pages: inout [PaperPage]) -> PaperFrontMatter? {
        guard rows.count > 1, pages.count > 1,
              rows[0].contains(where: { $0.text.localizedCaseInsensitiveContains("included in the") }) else { return nil }
        let cover = Byline.joined(rows[0])
        guard cover.localizedCaseInsensitiveContains("included in the proceedings") else { return nil }
        let titleKey = cover.filter(\.isLetter).lowercased()
        var title: [TextLine] = []
        for line in rows[1].prefix(5) {
            let key = (title + [line]).map(\.text).joined().filter(\.isLetter).lowercased()
            guard titleKey.hasPrefix(key), title.isEmpty || line.bounds.minY - title.last!.bounds.maxY < 16 else { break }
            title.append(line)
        }
        guard !title.isEmpty, Byline.joined(title).count > 12,
              let layout = detect(rows[1].dropFirst(title.count), page: 1, cover: cover, characters: { _ in [] }),
              layout.byline.authors.allSatisfy({ cover.contains($0.name) }) else { return nil }
        func evidence(_ lines: [TextLine]) -> PaperText {
            PaperText(text: Byline.joined(lines), regions: lines.map { PaperRegion(pageIndex: 1, bounds: $0.bounds) })
        }
        pages[1].removeRosterRows(title + layout.byline.rows + layout.addressRows)
        return PaperFrontMatter(title: evidence(title), doi: nil, byline: evidence(layout.byline.rows),
            authors: layout.byline.authors, affiliations: layout.addresses, authorNotes: nil, correspondence: nil,
            publication: nil, abstract: nil, keywords: nil, abstractHeading: nil)
    }
}

extension Array where Element == PaperAffiliation {
    /// Reuse an exact label/address pair and keep the printed boxes of every occurrence.
    mutating func record(_ text: String, rows: [TextLine], page: Int, marker: String? = nil) -> Int {
        let prior = firstIndex { $0.marker == marker && $0.name.text == text }
        var regions = prior.map { self[$0].name.regions } ?? []
        regions += rows.map { PaperRegion(pageIndex: page, bounds: $0.bounds) }
        let entry = PaperAffiliation(marker: marker, name: PaperText(text: text, regions: regions))
        if let prior {
            self[prior] = entry
            return prior
        }
        append(entry)
        return count - 1
    }
}
