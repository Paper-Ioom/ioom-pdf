import CoreGraphics
import Foundation

extension PaperFrontMatter {
    /// Resolve against original rows, before paragraph reflow can mix columns,
    /// or treat the addresses as part of the bibliography.
    mutating func resolveAffiliations(lines: [[TextLine]], pages: inout [PaperPage]) {
        guard var people = authors, let byline, let anchor = byline.regions.last,
              lines.indices.contains(anchor.pageIndex), lines.count == pages.count else { return }
        guard !people.contains(where: { $0.affiliationIndices != nil }) else { return }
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
