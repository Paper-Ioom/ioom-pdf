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
            if !grouped && !first.text.contains(where: \.isNumber) { continue }
            let height = lines[i + (grouped ? 2 : 1)].bounds.height
            let rows = collect(lines.dropFirst(i + 1), grouped: grouped, height: height)
            guard rows.count >= 2 else { continue }
            let team = PaperAuthor(name: name, affiliationMarkers: nil, noteMarkers: nil, isCorresponding: nil, email: nil)
            let roster = Self(team: name, grouped: grouped, height: height,
                              byline: Byline(authors: [team], rows: [first] + rows))
            if roster.people(in: roster.byline.rows).count >= 5 { return roster }
        }
        return nil
    }

    private static func collect(_ input: ArraySlice<TextLine>, grouped: Bool, height: CGFloat) -> [TextLine] {
        var result: [TextLine] = []
        for i in input.indices {
            let row = input[i]
            let text = row.text
            if row.bounds.height > height * 3 { continue } // vertical margin stamp
            if !InformationText.matches(end, in: text).isEmpty { break }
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
            if text.hasSuffix("."), text != "et al.", text.split(separator: " ").contains(where: {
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

    func resolve(_ front: PaperFrontMatter, pages: inout [PaperPage]) -> PaperFrontMatter {
        guard let first = front.byline else { return front }
        var rows = byline.rows
        var regions = first.regions
        for i in pages.indices.dropFirst() {
            let page = pages[i]
            let input = page.rosterLines(includingHeadings: grouped).drop(while: {
                $0.bounds.maxY < page.size.height * 0.11 && !$0.text.contains(",")
                    && (($0.text.count < 22 && $0.bounds.height < height) || $0.text.localizedCaseInsensitiveContains(team))
            })
            guard let start = input.first, start.bounds.minY < page.size.height * 0.2,
                  abs(start.bounds.height - height) < height * 0.4 else { break }
            let block = Self.collect(input, grouped: grouped, height: height)
            guard block.count >= 2, block.prefix(4).filter({ $0.text.contains(",") }).count >= 2,
                  people(in: block).count >= 3 else { break }
            rows += block
            regions += block.map { PaperRegion(pageIndex: page.index, bounds: $0.bounds) }
            pages[i].removeRosterRows(block)
            if let last = block.last, last.bounds.maxY < page.size.height * 0.60 { break }
        }
        let evidence = PaperText(text: rows.map(\.text).joined(separator: " "), regions: regions)
        return front.replacingRoster(byline.authors + people(in: rows), evidence: evidence)
    }

    private func people(in rows: [TextLine]) -> [PaperAuthor] {
        var result: [PaperAuthor] = []
        var indices: [String: Int] = [:]
        var current: String?
        var pending: [TextLine] = []
        func append(_ author: PaperAuthor, group: String?) {
            let key = author.name.lowercased().filter { !$0.isWhitespace }
            if let index = indices[key] {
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

        // Superscripts sometimes have a lower y coordinate than the name to
        // their left. Put overlapping fragments back into reading order.
        var groupStart = 0
        var i = 0
        while i < rows.count {
            let row = rows[i]
            i += 1
            if grouped {
                if row.text.hasPrefix(team) { continue }
                if !row.text.contains(","), row.bounds.height > height * 1.05, row.text.count <= 45 {
                    finishGroup()
                    current = row.text
                } else { pending.append(row) }
                continue
            }
            if !InformationText.matches(Self.role, in: row.text).isEmpty {
                let name = String(row.text.dropFirst().dropLast())
                for j in groupStart..<result.count { result[j].contributionGroups = [name] }
                groupStart = result.count
                continue
            }
            var pieces = [row]
            while i < rows.count && abs(rows[i].bounds.midY - row.bounds.midY) < height * 0.45 {
                pieces.append(rows[i])
                i += 1
            }
            let raw = Byline.joined(pieces.sorted { $0.bounds.minX < $1.bounds.minX })
            let text = Self.label.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw),
                                                           withTemplate: "")
            for author in Byline.numbered(text) { append(author, group: nil) }
        }
        if grouped { finishGroup() }
        return result
    }
}
