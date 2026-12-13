import CoreGraphics
import Foundation

/// A collaboration can print one continuous numbered list or several lists
/// under contribution headings. Keep the heading evidence distinct from names.
struct CollaborationRoster {
    private static let label = InformationText.pattern(
        #"^(.{2,65}\b(?:Collaboration|Consortium|Team|Workshop))\s*[*∗†‡]?\s*(?:[:,]\s*|$)"#
    )
    private static let contributorHeading = InformationText.pattern(#"^(?:Major |Main |Core )?(?:Contributors|Authors)$"#)
    private static let end = InformationText.pattern(
        #"^(?:Corresponding author|Affiliations?\b|E-mail:|[*∗†‡].*correspondence|[1-9]\d*\s*(?:Department|Institute|Center|University))"#
    )
    private static let role = InformationText.pattern(#"^\(.{0,50}(?:Authors|Contributors)\)$"#)
    private let team: String
    private var atEnd = false
    private let grouped: Bool
    private let height: CGFloat
    let byline: Byline

    static func detect(in layout: PageLayout) -> Self? {
        let lines = layout.lines
        for i in lines.indices where lines[i].bounds.midY < layout.size.height * 0.36 && i + 2 < lines.count {
            let first = lines[i]
            guard let match = InformationText.matches(label, in: first.text).first,
                  let name = InformationText.capture(match, 1, in: first.text) else { continue }
            let grouped = !InformationText.matches(contributorHeading, in: lines[i + 1].text).isEmpty
            if !grouped && !first.text.contains(where: \.isNumber) {
                // Do not search the bibliography for names unless the paper
                // explicitly points to an end-matter list under this team.
                let cue = lines[i + 1].text.lowercased()
                if cue.contains("end"), cue.contains("list of authors") {
                    let author = PaperAuthor(name: name, affiliationMarkers: nil, noteMarkers: nil,
                                             isCorresponding: nil, email: nil)
                    return Self(team: name, atEnd: true, grouped: false, height: first.bounds.height,
                                byline: Byline(authors: [author], rows: [first]))
                }
                continue
            }
            let height = lines[i + (grouped ? 2 : 1)].bounds.height
            let rows = collect(lines.dropFirst(i + 1), grouped: grouped, height: height)
            guard rows.count >= 2 else { continue }
            let team = PaperAuthor(name: name, affiliationMarkers: nil, noteMarkers: nil, isCorresponding: nil, email: nil)
            let roster = Self(team: name, grouped: grouped, height: height,
                              byline: Byline(authors: [team], rows: [first] + rows))
            if roster.people(in: roster.byline.rows).count >= 5 { return roster }
        }
        // Some large rosters have no collective author. Require multiple
        // dense numbered rows continuing down most of the first page.
        if let i = lines.indices.first(where: {
            let line = lines[$0]
            return line.bounds.minY < layout.size.height * 0.32 && line.text.contains(",")
                && line.text.first?.isUppercase == true && line.text.filter(\.isNumber).count >= 4
                && Byline.numbered(line.text, recovering: true).count >= 3
        }) {
            let height = lines[i].bounds.height
            let rows = collect(lines[i...], grouped: false, height: height)
            let follows = rows.last.flatMap { end in lines.first { $0.bounds.midY > end.bounds.maxY } }
            let hasTable = follows.map { $0.text.hasPrefix("1") && isAuthorAffiliation(String($0.text.dropFirst())) } ?? false
            if rows.count >= 8, let end = rows.last, end.bounds.maxY > layout.size.height * 0.7 || hasTable,
               Byline.numbered(Byline.joined(rows), recovering: true).count >= 30 {
                return Self(team: "", grouped: false, height: height, byline: Byline(rows: rows))
            }
        }
        return nil
    }

    private static func collect(_ input: ArraySlice<TextLine>, grouped: Bool, height: CGFloat) -> [TextLine] {
        var result: [TextLine] = []
        for i in input.indices {
            let row = input[i]
            let text = row.text
            if row.bounds.height > height * 3 { continue }
            if text.hasPrefix("Draft version ") || text.contains("@") || text.hasPrefix("Article number, page") || text.allSatisfy(\.isNumber) { break }
            if !grouped, let prior = result.last, abs(prior.bounds.midY - row.bounds.midY) < height * 0.33 {
                result.append(row)
                continue
            }
            if !grouped, i + 1 < input.endIndex, abs(input[i + 1].bounds.midY - row.bounds.midY) < height * 0.33,
               input[i + 1].text.contains(",") {
                result.append(row)
                continue
            } // vertical margin stamp
            if !InformationText.matches(end, in: text).isEmpty { break }
            if !grouped, text.hasPrefix("1 "), text.dropFirst(2).first?.isUppercase == true { break }
            if !grouped, text.hasPrefix("1"), text.dropFirst().first?.isUppercase == true,
               isAuthorAffiliation(String(text.dropFirst())) { break }
            if !grouped, text.first?.isNumber == true,
               text.range(of: #"^\d+\s+\p{Lu}\p{Ll}{2,}"#, options: .regularExpression) != nil { break }
            if isRosterEnd(text) {
                // A role can also be a section name. Require another dense line
                // of people immediately below it before crossing the heading.
                guard grouped, PaperSectionKind.fromHeading(text) != nil, i + 1 < input.endIndex,
                      row.bounds.height > height * 1.05,
                      input[i + 1].text.split(separator: ",").filter({
                          Byline.named(String($0).trimmingCharacters(in: .whitespaces))
                      }).count >= 3 else { break }
            }
            if let previous = result.last, row.bounds.minY - previous.bounds.maxY > height * 2.5 { break }
            // Prose may follow the last author without an abstract heading.
            if text.hasSuffix("."), text != "et al.", text.filter(\.isNumber).count < 2, text.split(separator: " ").contains(where: {
                $0.count > 3 && $0.first?.isLowercase == true
            }) { break }
            if grouped {
                if text.first?.isNumber == true || text.contains("@") || text.contains(":") { break }
                if !text.contains(",") && text.count > 45 { break }
            } else if !text.contains(where: \.isNumber) && !text.hasSuffix(",")
                        && text != "et al." && InformationText.matches(role, in: text).isEmpty {
                break
            }
            result.append(row)
        }
        return result
    }

    /// A group named on the opening page can repeat as a heading above
    /// a numbered roster. Never infer a roster from a passing citation.
    static func deferred(_ front: PaperFrontMatter) -> Self? {
        guard let authors = front.authors, authors.count == 1, let name = authors.first?.name,
              let byline = front.byline, let box = byline.regions.first?.bounds,
              let match = InformationText.matches(label, in: name).first,
              InformationText.capture(match, 1, in: name) == name else { return nil }
        return Self(team: name, atEnd: true, grouped: false, height: box.height,
                    byline: Byline(authors: authors))
    }

    func resolve(_ front: PaperFrontMatter, pages: inout [PaperPage], lines: [[TextLine]]) -> PaperFrontMatter {
        guard let first = front.byline else { return front }
        var rows = byline.rows
        var regions = first.regions
        var next = 1
        var rowHeight = height
        if atEnd {
            for i in lines.indices.dropFirst().reversed() {
                let header = team.lowercased()
                let marks = CharacterSet(charactersIn: " ,:*∗†‡⋆")
                guard let pos = lines[i].firstIndex(where: { $0.text.lowercased().trimmingCharacters(in: marks) == header }),
                      pos + 1 < lines[i].count else { continue }
                let start = lines[i][pos + 1]
                let block = Self.collect(lines[i].dropFirst(pos + 1), grouped: false, height: start.bounds.height)
                guard block.count >= 2, Byline.numbered(Byline.joined(Array(block.prefix(4))), recovering: true).count >= 5 else { continue }
                rowHeight = start.bounds.height
                rows += block
                regions += block.map { PaperRegion(pageIndex: i, bounds: $0.bounds) }
                pages[i].removeRosterRows([lines[i][pos]] + block)
                next = i + 1
                break
            }
            if next == 1 { return front }
        }
        for i in pages.indices.dropFirst(next) {
            let page = pages[i]
            let source = !grouped && lines.indices.contains(i) ? lines[i] : page.rosterLines(includingHeadings: grouped)
            let input = source.drop(while: {
                $0.bounds.maxY < page.size.height * 0.11 && !$0.text.contains(",")
                    && (($0.text.count < 22 && $0.bounds.height < height) || $0.text.localizedCaseInsensitiveContains(team))
            })
            guard let start = input.first, start.bounds.minY < page.size.height * 0.2,
                  abs(start.bounds.height - rowHeight) < rowHeight * 0.4 else { break }
            let block = Self.collect(input, grouped: grouped, height: rowHeight)
            let tail = !grouped && block.count == 1 && rows.last.map { $0.bounds.maxY > page.size.height * 0.7 } == true
            guard !block.isEmpty, block.prefix(4).filter({ $0.text.contains(",") }).count >= (tail ? 1 : 2),
                  people(in: block).count >= 3 else { break }
            rows += block
            regions += block.map { PaperRegion(pageIndex: page.index, bounds: $0.bounds) }
            pages[i].removeRosterRows(block)
            if let last = block.last, last.bounds.maxY < page.size.height * 0.60 { break }
        }
        let prefix = byline.rows.isEmpty ? [first.text] : []
        let evidence = PaperText(text: (prefix + rows.map(\.text)).joined(separator: " "), regions: regions)
        return front.replacingRoster(byline.authors + people(in: rows), evidence: evidence)
    }

    private func people(in rows: [TextLine]) -> [PaperAuthor] {
        var result: [PaperAuthor] = []
        var indices: [String: Int] = [:]
        var current: String?
        var pending: [TextLine] = []
        func append(_ author: PaperAuthor, group: String?) {
            let key = author.name.lowercased().filter { !$0.isWhitespace }
            if grouped, let index = indices[key] {
                if let group, result[index].contributionGroups?.contains(group) != true {
                    result[index].contributionGroups = (result[index].contributionGroups ?? []) + [group]
                }
                return
            }
            indices[key] = result.count
            var person = author
            if let group { person.contributionGroups = [group] }
            result.append(person)
        }
        func finishGroup() {
            for part in Byline.joined(pending).split(separator: ",") {
                var name = part.trimmingCharacters(in: .whitespaces)
                if !name.contains(" ") {
                    name = name.replacingOccurrences(of: #"(?<!Mc)(?<=\p{Ll})(?=\p{Lu})"#, with: " ",
                                                     options: .regularExpression)
                }
                // A comma-delimited roster can preserve a lowercase last
                // component of a compound surname.
                let words = name.split(separator: " ")
                let compound = words.count == 3 && words.prefix(2).allSatisfy { $0.first?.isUppercase == true }
                    && words.allSatisfy { $0.allSatisfy(\.isLetter) }
                guard Byline.named(name) || compound else { continue }
                append(PaperAuthor(name: name, affiliationMarkers: nil, noteMarkers: nil,
                                   isCorresponding: nil, email: nil), group: current)
            }
            pending.removeAll(keepingCapacity: true)
        }

        func finishNumbered() {
            // Overlapping TeX accents may put the suffix before the prefix
            // in PDF stream order. Reorder only within a physical line.
            var ordered: [TextLine] = []
            var row: [TextLine] = []
            for part in pending {
                if let first = row.first, abs(part.bounds.midY - first.bounds.midY) >= first.bounds.height * 0.33 {
                    ordered += row.sorted { $0.bounds.minX < $1.bounds.minX }
                    row = []
                }
                row.append(part)
            }
            ordered += row.sorted { $0.bounds.minX < $1.bounds.minX }
            let raw = Byline.joined(ordered)
            var text = raw
            if !team.isEmpty && text.hasPrefix(team) {
                text = String(text.dropFirst(team.count)).trimmingCharacters(
                    in: CharacterSet(charactersIn: " ,:⋆*∗†‡"))
            }
            for author in Byline.numbered(text, recovering: true) { append(author, group: nil) }
            pending.removeAll(keepingCapacity: true)
        }

        var groupStart = 0
        for row in rows {
            if grouped {
                if row.text.hasPrefix(team) { continue }
                if !row.text.contains(","), row.bounds.height > height * 1.05, row.text.count <= 45 {
                    finishGroup()
                    current = row.text
                } else { pending.append(row) }
                continue
            }
            if !InformationText.matches(Self.role, in: row.text).isEmpty {
                finishNumbered()
                let name = String(row.text.dropFirst().dropLast())
                for j in groupStart..<result.count { result[j].contributionGroups = [name] }
                groupStart = result.count
                continue
            }
            if row.text != "et al." { pending.append(row) }
        }
        if grouped { finishGroup() } else { finishNumbered() }
        return result
    }
}
