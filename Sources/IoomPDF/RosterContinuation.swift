import CoreGraphics
import Foundation

extension FrontMatterExtraction {
    func resolvingRoster(in pages: inout [PaperPage], lines: [[TextLine]] = []) -> PaperFrontMatter {
        if let collaboration = collaboration ?? CollaborationRoster.deferred(front) { return collaboration.resolve(front, pages: &pages, lines: lines) }
        var result = front
        for i in pages.indices.dropFirst() {
            let extended = result.continuingRoster(on: &pages[i], source: lines.indices.contains(i) ? lines[i] : [])
            guard extended.authors?.count != result.authors?.count else { break }
            result = extended
            if pages[i].blocks.contains(where: { $0.kind == .heading || isRosterEnd($0.text ?? "") }) { break }
        }
        return result
    }
}

extension PaperPage {
    func rosterLines(includingHeadings: Bool = false) -> [TextLine] {
        var rows: [TextLine] = []
        for block in blocks {
            guard block.kind == .paragraph || block.kind == .heading else { break }
            if let source = block.sourceLines { rows += source }
            else if let text = block.text, let line = TextLine(text: text, bounds: block.bounds) { rows.append(line) }
            if !includingHeadings && (block.kind == .heading || isRosterEnd(block.text ?? "")) { break }
        }
        return rows
    }

    /// Remove only the proven author lines. Addresses and body text may share
    /// the same paragraph, so retaining just whole blocks would lose content.
    mutating func removeRosterRows(_ rows: [TextLine]) {
        var kept: [PaperBlock] = []
        for block in blocks {
            guard block.kind == .paragraph || block.kind == .heading, let text = block.text,
                  let single = TextLine(text: text, bounds: block.bounds) else { kept.append(block); continue }
            let source = block.sourceLines ?? [single]
            let rest = source.filter { line in
                if rows.contains(where: {
                    $0.bounds == line.bounds && ($0.text == line.text || $0.printedSource == line.text)
                }) { return false }
                // Body reflow can join the left and right columns. Both parts
                // must be confirmed and account for the entire original line.
                let parts = rows.filter { line.bounds.contains($0.bounds) }
                // The paragraph composer can append a detached accent to
                // the original line, expanding its bounds vertically.
                if parts.count == 1, let source = parts[0].printedSource,
                   line.text.hasPrefix(source + " "), line.text.count == source.count + 2,
                   let accent = line.text.last, "ˇ¨´˜ˆ¸˘".contains(accent) { return false }
                guard parts.count >= 2 else { return true }
                let text = parts.sorted { $0.bounds.minX < $1.bounds.minX }
                    .map { $0.printedSource ?? $0.text }.joined(separator: " ")
                return text != line.text
            }
            if rest.count == source.count { kept.append(block) }
            else if !rest.isEmpty {
                let bounds = rest.reduce(CGRect.null) { $0.union($1.bounds) }
                let value = WordReflow(rest.map(\.text)).join(rest)
                kept.append(PaperBlock(.paragraph, bounds: bounds, text: value,
                                       endsInSoftHyphen: rest.last?.endsInSoftHyphen == true, sourceLines: rest))
            }
        }
        self = PaperPage(index: index, size: size, blocks: kept, usedOCR: usedOCR, ocrError: ocrError,
                         margins: margins, readingBands: readingBands)
    }
}

extension PaperFrontMatter {
    func replacingRoster(_ names: [PaperAuthor], evidence: PaperText) -> PaperFrontMatter {
        PaperFrontMatter(title: title, doi: doi, byline: evidence, authors: names, affiliations: affiliations,
                         authorNotes: authorNotes, correspondence: correspondence, publication: publication,
                         abstract: abstract, keywords: keywords, abstractHeading: abstractHeading)
    }

    func continuingRoster(on page: inout PaperPage, source: [TextLine] = []) -> PaperFrontMatter {
        guard let authors, authors.count >= 2, let byline, let anchor = byline.regions.last?.bounds,
              abstract == nil else { return self }
        let hasEmails = authors.contains { $0.email != nil }
        let hasNumbers = authors.contains { $0.affiliationMarkers != nil }
        guard hasEmails || hasNumbers || byline.regions.count >= 2 else { return self }
        var extra: [PaperAuthor] = []
        var rows: [TextLine] = []
        var terminated = false
        let lines = page.rosterLines()
        var seen = Set(authors.map { $0.email?.lowercased() ?? $0.name })
        for (i, line) in lines.enumerated() {
            if isRosterEnd(line.text) {
                terminated = line.text.lowercased().hasPrefix("editor:") || line.text.lowercased().hasPrefix("abstract")
                break
            }
            if rows.isEmpty && line.bounds.minY > page.size.height * 0.20 { break }
            let previous = rows.last?.bounds
            if let previous, line.bounds.minY - previous.maxY > anchor.height * 7 { break }
            let aligned = abs(line.bounds.minX - anchor.minX) < 10 || abs(line.bounds.midX - anchor.midX) < 10
            let sameSize = abs(line.bounds.height - anchor.height) < max(2, anchor.height * 0.3)
            var names: [PaperAuthor] = []
            if aligned && sameSize {
                if hasEmails, let author = Byline.emailAuthor(line) {
                    names = [author]
                } else if hasNumbers && line.text.contains(where: \.isNumber) {
                    names = Byline.numbered(Byline.normalizedAccents(line.text))
                } else if !hasEmails && !hasNumbers, i + 1 < lines.count, isAuthorAffiliation(lines[i + 1].text),
                          !isAuthorAffiliation(line.text), abs(lines[i + 1].bounds.minX - line.bounds.minX) < 10 {
                    names = authorNames(line.text)
                } else if !hasEmails && !hasNumbers && line.text.contains(",") {
                    names = authorNames(line.text)
                    if names.count < 2 { names = [] }
                }
            }
            if names.isEmpty {
                if rows.isEmpty || line.text.contains("@") || line.text.count > 135
                    || (line.text.hasSuffix(".") && !isAuthorAffiliation(line.text)) { break }
                if i > 0 && line.bounds.minY - lines[i - 1].bounds.maxY > anchor.height * 1.5 { break }
                continue
            }
            let unique = names.filter { seen.insert($0.email?.lowercased() ?? $0.name).inserted }
            guard unique.count == names.count else { break }
            extra += unique
            rows.append(line)
        }
        // A one-person tail can also be confirmed by its numbered address table.
        let nextMarkers = Set(extra.flatMap { $0.affiliationMarkers ?? [] })
        let confirmed = !nextMarkers.isEmpty && (source.isEmpty ? lines : source).prefix(18).contains { row in
            nextMarkers.contains(String(row.text.prefix(while: \.isNumber))) && isAuthorAffiliation(row.text)
        }
        guard !extra.isEmpty, terminated || extra.count >= 2 || confirmed else { return self }
        let evidence = PaperText(text: byline.text + " " + rows.map(\.text).joined(separator: " "),
                                 regions: byline.regions + rows.map { PaperRegion(pageIndex: page.index, bounds: $0.bounds) })
        page.removeRosterRows(rows)
        return replacingRoster(authors + extra, evidence: evidence)
    }
}

extension PaperFrontMatter {
    /// Resolve a missing column gap only with independent, comma-delimited
    /// evidence for both names in lists containing other known authors.
    mutating func separateRunOnNames(in lines: [[TextLine]]) {
        guard let names = authors, let byline, let last = byline.regions.last,
              names.count > byline.regions.count, names.contains(where: { $0.email != nil }),
              names.contains(where: { $0.email == nil && $0.name.split(separator: " ").count >= 4 }) else { return }
        let known = Set(names.map(\.name))
        var confirmed = Set<String>()
        for page in lines.dropFirst(last.pageIndex + 1) {
            for row in page where row.text.contains(",") {
                let parts = row.text.split(whereSeparator: { $0 == "," || $0 == ":" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count >= 3 && !known.isDisjoint(with: parts) { confirmed.formUnion(parts) }
            }
        }
        authors = names.flatMap { author -> [PaperAuthor] in
            let words = author.name.split(separator: " ")
            guard words.count >= 4, author.email == nil, author.orcid == nil,
                  author.affiliationMarkers == nil, author.noteMarkers == nil,
                  !confirmed.contains(author.name) else { return [author] }
            let pairs = (2...words.count - 2).compactMap { split -> [String]? in
                let pair = [words.prefix(split).joined(separator: " "), words.dropFirst(split).joined(separator: " ")]
                return pair.allSatisfy { confirmed.contains($0) && !known.contains($0) && Byline.named($0) } ? pair : nil
            }
            guard pairs.count == 1 else { return [author] }
            return pairs[0].map {
                PaperAuthor(name: $0, affiliationMarkers: nil, noteMarkers: nil, isCorresponding: nil, email: nil)
            }
        }
    }
}
