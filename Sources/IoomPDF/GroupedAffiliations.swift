import CoreGraphics
import Foundation

extension PaperFrontMatter {
    // A run of aligned names followed by a smaller address belongs to that
    // address. An intervening name starts the next group. Keep a single entry
    // for a repeated address, preserving every occurrence as evidence.
    mutating func resolveGroups(people: inout [PaperAuthor], byline: PaperText,
                                        lines: [[TextLine]], pages: inout [PaperPage]) {
        let anchors = byline.regions
        guard people.count >= 2,
              let first = anchors.first, let last = anchors.last else { return }
        if !people.contains(where: { $0.email != nil }) {
            resolveSharedAddress(people: &people, anchors: anchors, lines: lines, pages: &pages)
            return
        }
        let onePerLine = anchors.count == people.count
        var groups: [(Range<Int>, Int, [TextLine])] = []
        var start = 0
        for (i, anchor) in anchors.enumerated() where onePerLine || i == anchors.count - 1 {
            let page = anchor.pageIndex
            let next = i + 1 < anchors.count && anchors[i + 1].pageIndex == page ? anchors[i + 1].bounds.midY : .infinity
            var address: [TextLine] = []
            let between = lines[page].filter { $0.bounds.midY > anchor.bounds.midY && $0.bounds.midY < next }
            for row in Byline.joinAccentFragments(between) {
                if row.text.count == 1 && "´¨ˇ˜ˆ¸˘".contains(row.text) { continue }
                let postal = !address.isEmpty && row.text.first?.isNumber == true &&
                    row.text.split(separator: " ").first?.allSatisfy(\.isNumber) == true &&
                    row.text.count < 80
                guard !isRosterEnd(row.text), !row.text.contains("@"), !row.text.contains(":"),
                      !Byline.endsWithAccent(row.text),
                      (!row.text.hasSuffix(".") || isAuthorAffiliation(row.text) || row.text.hasSuffix("U.S.")),
                      (postal || Byline.normalizedAccents(row.text).first?.isUppercase == true ||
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

        let individual = Set(groups.compactMap { _, _, rows in rows.count == 1 ? rows.first?.text : nil })
        var table: [PaperAffiliation] = []
        for (indices, page, address) in groups {
            let chunks = splitAddresses(address, standalone: individual, rightEdge: first.bounds.maxX)
            var links: [Int] = []
            for chunk in chunks {
                let index = table.record(Byline.joined(chunk), rows: chunk, page: page)
                if !links.contains(index) { links.append(index) }
            }
            for i in indices { people[i].affiliationIndices = links }
            pages[page].removeRosterRows(address)
        }
        affiliations = table
    }

    private func splitAddresses(_ address: [TextLine], standalone: Set<String>, rightEdge: CGFloat) -> [[TextLine]] {
        var chunks: [[TextLine]] = []
        for row in address {
            let newAddress: Bool
            if let prior = chunks.last?.last {
                let previous = prior.text
                let department = previous.hasPrefix("Department") || previous.hasPrefix("School") ||
                    previous.hasPrefix("Faculty") || previous.hasPrefix("Division")
                let distinct = !department && !previous.contains(",") &&
                    (previous.contains("University") || previous.contains("Institute"))
                let hasNumber = previous.contains(where: \.isNumber)
                let nextNumber = row.text.contains(where: \.isNumber)
                let starts = isAuthorAffiliation(row.text) && (hasNumber || (distinct && !nextNumber))
                // A city and postcode before the first comma continue the
                // address. A second full street address can stand alone.
                let postal = row.text.prefix(while: { $0 != "," }).contains(where: \.isNumber)
                let paired = previous.contains(",") && !previous.hasSuffix(",") &&
                    prior.bounds.maxX < rightEdge - 5 && row.text.contains(",") &&
                    (isAuthorAffiliation(row.text) && !nextNumber || nextNumber && (!postal || hasNumber) && row.text.first?.isNumber == false)
                newAddress = starts || standalone.contains(row.text) || paired
            } else { newAddress = true }
            if newAddress { chunks.append([row]) }
            else { chunks[chunks.count - 1].append(row) }
        }
        return chunks
    }

    private mutating func resolveSharedAddress(people: inout [PaperAuthor], anchors: [PaperRegion],
                                               lines: [[TextLine]], pages: inout [PaperPage]) {
        guard let last = anchors.last, anchors.allSatisfy({ $0.pageIndex == last.pageIndex }),
              let first = anchors.first, last.bounds.midY - first.bounds.midY < 9 * first.bounds.height,
              (affiliations?.count ?? 0) <= 1 else { return }
        let page = last.pageIndex
        let rows = lines[page].drop(while: { $0.bounds.midY <= last.bounds.midY + 2 })
        var parts: [TextLine] = []
        for row in rows {
            let prior = parts.last?.bounds ?? last.bounds
            if row.text.contains("@") || isRosterEnd(row.text) || row.bounds.minY - prior.maxY > prior.height * 1.7 { break }
            guard parts.count < 4, row.bounds.height <= first.bounds.height * 1.15,
                  abs(row.bounds.midX - prior.midX) < 20 || abs(row.bounds.minX - prior.minX) < 8,
                  row.bounds.midY - prior.midY > 3, row.text.first?.isNumber != true,
                  !row.text.contains(";"), !row.text.contains(":") else { return }
            parts.append(row)
        }
        guard !parts.isEmpty, parts.filter({ isAuthorAffiliation(Byline.normalizedAccents($0.text)) }).count == 1,
              !parts.contains(where: { $0.text.count > 120 }) else { return }
        let name = PaperText(text: Byline.joined(parts), regions: parts.map { PaperRegion(pageIndex: page, bounds: $0.bounds) })
        affiliations = [PaperAffiliation(marker: nil, name: name)]
        for i in people.indices { people[i].affiliationIndices = [0] }
        pages[page].removeRosterRows(parts)
    }
}
