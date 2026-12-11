import CoreGraphics
import Foundation

private let abstractLabel = try! NSRegularExpression(pattern: #"^(Abstract|摘\s*要)(?:\s*[:：.—–]\s*|\s*$)"#,
                                                      options: .caseInsensitive)
private let keywordsLabel = try! NSRegularExpression(pattern: #"^(?:Key\s*words|Index Terms|关\s*键\s*词)\s*[:：.—–]"#,
                                                      options: .caseInsensitive)
private let explicitDOI = try! NSRegularExpression(
    pattern: #"^(?:DOI\s*[:：]\s*(?:https?://(?:dx\.)?doi\.org/)?|https?://(?:dx\.)?doi\.org/)(10\.\d{4,9}/[^\s]+)$"#,
    options: .caseInsensitive
)
private let markedAuthor = try! NSRegularExpression(
    pattern: #"((?:[\p{L}\p{M}.'’\-]+\s+){1,5}[\p{L}\p{M}.'’\-]+)\s*([1-9]\d?(?:\s*,\s*[1-9]\d?)*)\s*([*†‡§]*)"#
)
private let orcid = InformationText.pattern(
    #"(?:https?://orcid\.org/|ORCID\s*:?\s*|\()?\b(\d{4}-\d{4}-\d{4}-\d{3}[\dX])\b\)?"#
)
private let authorName = try! NSRegularExpression(
    pattern: #"^\p{Lu}[\p{L}\p{M}.'’\-]*(?:\s+\p{Lu}[\p{L}\p{M}.'’\-]*){1,4}$"#
)
private let markedHanAuthor = try! NSRegularExpression(
    pattern: #"^((?:\p{Han}\s*){2,6})([1-9]\d?(?:\s*[,，]\s*[1-9]\d?)*)\s*([*∗†‡§]*)(?:\s*[,，]\s*|$)"#
)
private let parenthesizedAffiliation = try! NSRegularExpression(pattern: #"^([1-9]\d?)\s*[(（](.*)[)）]$"#)
private let affiliationMarker = try! NSRegularExpression(pattern: #"(?<![\p{L}\d])([1-9]\d?)\s*(?=\p{Lu})"#)
private let correspondenceLabel = try! NSRegularExpression(
    pattern: #"(?:\b(?:Correspon-?dence(?:\s+to)?|Corresponding\s+authors?)|通信作者|通讯作者)\s*[:：]"#,
    options: .caseInsensitive
)
private let contact = try! NSRegularExpression(
    pattern: #"([\p{L}\p{M} .’'\-]+?)\s*<([^<>\r\n]*@[^<>\r\n]+)>"#
)
private let markedEmail = try! NSRegularExpression(
    pattern: #"^[*∗†‡]\s*([A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,})$"#, options: .caseInsensitive
)
private let organization = try! NSRegularExpression(
    pattern: #"\b(?:University|Universit[eéä]|School|Department|Institute|Laborator(?:y|ies)|College|Academy|Centre|Center)\b|大学|研究院|研究所"#
)

struct FrontMatterExtraction {
    let front: PaperFrontMatter
    let boxes: [CGRect]
}

extension PageLayout {
    func recognizeFrontMatter() -> FrontMatterExtraction? {
        let top = lines.indices.filter { lines[$0].bounds.minY < size.height * 0.49 }
        let abstractIndex = top.first { index in matches(abstractLabel, lines[index].text) }
        let titleLimit = abstractIndex.map { lines[$0].bounds.minY - 8 } ?? size.height * 0.28
        let titleCandidates = top.filter { index in
            let line = lines[index]
            return line.bounds.minY < titleLimit && line.bounds.minY < size.height * 0.26
                && line.bounds.height >= bodyHeight * 1.25 && line.text.count < 165
                && PaperSectionKind.fromHeading(line.text) == nil
        }
        var titleRows: [Int] = []
        if let position = titleCandidates.firstIndex(where: { index in
            let line = lines[index]
            let centered = abs(line.bounds.midX - size.width / 2) < size.width * 0.15
            let matchingHanAbstract = abstractIndex.map {
                lines[$0].text.hasPrefix("摘") && abs(line.bounds.minX - lines[$0].bounds.minX) < 12
            } ?? false
            return line.text.count > 8 && (centered || matchingHanAbstract)
        }) {
            let first = titleCandidates[position]
            titleRows.append(first)
            for index in titleCandidates.dropFirst(position + 1) {
                let prior = lines[titleRows.last!]
                let next = lines[index]
                let gap = next.bounds.minY - prior.bounds.maxY
                let sameAlignment = abs(prior.bounds.minX - next.bounds.minX) < 8
                    || abs(prior.bounds.midX - next.bounds.midX) < size.width * 0.09
                if gap < -2 || gap > max(8, bodyHeight * 1.2)
                    || !sameAlignment || abs(prior.bounds.height - next.bounds.height) > bodyHeight * 0.45 { break }
                titleRows.append(index)
            }
        }

        var authorRows: [Int] = []
        var inlineAffiliations: [Int] = []
        var inlineCorrespondence: Int?
        if let last = titleRows.last {
            let titleEnd = lines[last].bounds.maxY
            let limit = abstractIndex.map { lines[$0].bounds.minY } ?? titleEnd + min(92, size.height * 0.15)
            for index in top where lines[index].bounds.minY > titleEnd + 2 && lines[index].bounds.maxY < limit {
                let line = lines[index]
                if !authorRows.isEmpty, matches(correspondenceLabel, line.text) {
                    inlineCorrespondence = index
                } else if !authorRows.isEmpty,
                          matches(organization, line.text) || matches(parenthesizedAffiliation, line.text) {
                    inlineAffiliations.append(index)
                } else if !authorNames(line.text).isEmpty, inlineAffiliations.isEmpty {
                    authorRows.append(index)
                }
            }
        }

        var abstractRows: [Int] = []
        var abstractLines: [TextLine] = []
        var abstractHeading = "Abstract"
        var keywordRows: [Int] = []
        if let abstractIndex {
            let anchor = lines[abstractIndex]
            let column = column(for: anchor.bounds)
            if let prefix = abstractLabel.firstMatch(in: anchor.text, range: fullRange(anchor.text)),
               let range = Range(prefix.range, in: anchor.text) {
                if anchor.text.hasPrefix("摘") { abstractHeading = "摘要" }
                if let content = TextLine(text: String(anchor.text[range.upperBound...]), bounds: anchor.bounds) {
                    abstractLines.append(content)
                }
            }
            var lower = anchor.bounds.maxY
            for index in lines.indices.dropFirst(abstractIndex + 1) {
                let line = lines[index]
                if let column, column != self.column(for: line.bounds) { continue }
                let maxGap = abstractLines.isEmpty ? max(22, bodyHeight * 2.6) : max(7, bodyHeight * 1.1)
                if line.bounds.minY > lower + maxGap || line.bounds.minY > size.height * 0.76 { break }
                if matches(keywordsLabel, line.text) {
                    keywordRows.append(index)
                    break
                }
                if line.bounds.minY < lower - bodyHeight * 0.4 || headingLevel(for: line, canBeTitle: false) != nil
                    || Self.captionKind(line.text) != nil { break }
                abstractRows.append(index)
                abstractLines.append(line)
                lower = line.bounds.maxY
            }
            if !abstractLines.isEmpty { abstractRows.insert(abstractIndex, at: 0) }
        }
        if keywordRows.isEmpty, let abstractIndex {
            keywordRows = lines.indices.filter { index in
                index > abstractIndex && lines[index].bounds.minY < size.height * 0.75
                    && matches(keywordsLabel, lines[index].text)
            }.prefix(1).map { $0 }
        }

        let bottom = lines.indices.filter { lines[$0].bounds.minY >= size.height * 0.70 }
        var notes: [Int] = []
        var publication: [Int] = []
        if !authorRows.isEmpty {
            if let start = bottom.first(where: { index in
                let line = lines[index].text
                return line.range(of: #"^[*†‡§]\s*(?:This work|Work (?:done|performed)|Equal contribution|Both authors)"#,
                                  options: [.caseInsensitive, .regularExpression]) != nil
                    || matches(correspondenceLabel, line)
                    || (matches(affiliationMarker, line) && matches(organization, line))
            }) {
                notes = noteRows(startingAt: start, among: bottom, stopAtPublication: true)
            }
        }
        if !titleRows.isEmpty, let start = bottom.first(where: { isPublicationLine(lines[$0].text) }) {
            publication = noteRows(startingAt: start, among: bottom, stopAtPublication: false)
        }

        let rawAuthors = authorRows.flatMap { authorNames(lines[$0].text) }
        let markers = Set(rawAuthors.flatMap { $0.affiliationMarkers ?? [] })
        var numberedAffiliationRows: [Int] = []
        if let start = inlineAffiliations.first, markers.count >= 2 {
            let anchor = lines[start]
            if let match = affiliationMarker.firstMatch(in: anchor.text, range: fullRange(anchor.text)),
               match.range.location == 0,
               let number = Range(match.range(at: 1), in: anchor.text), markers.contains(String(anchor.text[number])) {
                numberedAffiliationRows = [start]
                for index in lines.indices.dropFirst(start + 1) {
                    let line = lines[index]
                    let previous = lines[numberedAffiliationRows.last!]
                    if line.bounds.minY - previous.bounds.maxY > max(6, anchor.bounds.height * 0.8) { break }
                    guard abs(line.bounds.minX - anchor.bounds.minX) < 9 else { continue }
                    if index == abstractIndex || abs(line.bounds.height - anchor.bounds.height) > 1.7
                        || line.text.contains("@") { break }
                    numberedAffiliationRows.append(index)
                }
                if inlineCorrespondence == nil, let last = numberedAffiliationRows.last {
                    inlineCorrespondence = lines.indices.dropFirst(last + 1).prefix(4).first { index in
                        lines[index].bounds.minY - lines[last].bounds.maxY < bodyHeight * 3
                            && abs(lines[index].bounds.minX - anchor.bounds.minX) < 9
                            && matches(markedEmail, lines[index].text)
                    }
                }
                let numbered = Set(numberedAffiliationRows)
                inlineAffiliations.removeAll { numbered.contains($0) }
            }
        }

        let doiIndex = top.first { matches(explicitDOI, lines[$0].text) }
        let used = titleRows + authorRows + inlineAffiliations + abstractRows + keywordRows + notes + publication
            + numberedAffiliationRows + [doiIndex, inlineCorrespondence].compactMap { $0 }
        guard !used.isEmpty else { return nil }
        func content(_ indices: [Int]) -> PaperText? {
            guard !indices.isEmpty else { return nil }
            let selected = indices.map { lines[$0] }
            return PaperText(text: joinProse(selected),
                             regions: selected.map { PaperRegion(pageIndex: 0, bounds: $0.bounds) })
        }

        let byline = content(authorRows)
        let rawNotes = content(notes)
        let noteParts = rawNotes.map { splitAuthorNotes($0, markers: markers) }
        let correspondence = inlineCorrespondence.flatMap { content([$0]) }.flatMap { value -> PaperText? in
            if let match = markedEmail.firstMatch(in: value.text, range: fullRange(value.text)),
               let email = Range(match.range(at: 1), in: value.text) {
                return PaperText(text: String(value.text[email]), regions: value.regions)
            }
            return splitAuthorNotes(value, markers: markers).correspondence
        } ?? noteParts?.correspondence
        var affiliations = noteParts?.affiliations ?? []
        if let numbered = content(numberedAffiliationRows) {
            affiliations += splitAuthorNotes(numbered, markers: markers).affiliations
        }
        for index in inlineAffiliations {
            guard let value = content([index]) else { continue }
            if let match = parenthesizedAffiliation.firstMatch(in: value.text, range: fullRange(value.text)),
               let marker = Range(match.range(at: 1), in: value.text), markers.contains(String(value.text[marker])),
               let name = Range(match.range(at: 2), in: value.text) {
                affiliations.append(PaperAffiliation(marker: String(value.text[marker]),
                    name: PaperText(text: String(value.text[name]), regions: value.regions)))
                continue
            }
            let parsed = splitAuthorNotes(value, markers: markers).affiliations
            affiliations += parsed.isEmpty ? [PaperAffiliation(marker: nil, name: value)] : parsed
        }
        let authors = rawAuthors.map { author -> PaperAuthor in
            guard let correspondence else { return author }
            let name = author.name
            let mentioned = correspondence.text.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            let email = contact.matches(in: correspondence.text, range: fullRange(correspondence.text))
                .compactMap { match -> String? in
                    guard let person = Range(match.range(at: 1), in: correspondence.text),
                          let address = Range(match.range(at: 2), in: correspondence.text),
                          correspondence.text[person].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame
                    else { return nil }
                    let value = correspondence.text[address]
                    return value.contains(where: \.isWhitespace) ? nil : String(value)
                }.first
            return PaperAuthor(name: name, affiliationMarkers: author.affiliationMarkers,
                               noteMarkers: author.noteMarkers, isCorresponding: mentioned ? true : nil, email: email,
                               orcid: author.orcid)
        }
        let abstract = abstractLines.isEmpty ? nil : PaperText(text: joinProse(abstractLines),
                                                               regions: content(abstractRows)?.regions ?? [])
        let doi = doiIndex.flatMap { index -> PaperText? in
            let text = lines[index].text
            guard let match = explicitDOI.firstMatch(in: text, range: fullRange(text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return PaperText(text: text[range].trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                             regions: [PaperRegion(pageIndex: 0, bounds: lines[index].bounds)])
        }
        let front = PaperFrontMatter(title: content(titleRows), doi: doi, byline: byline,
                                     authors: authors.isEmpty ? nil : authors,
                                     affiliations: affiliations.isEmpty ? nil : affiliations,
                                     authorNotes: noteParts?.notes, correspondence: correspondence,
                                     publication: content(publication), abstract: abstract, keywords: content(keywordRows),
                                     abstractHeading: abstract == nil ? nil : abstractHeading)
        return FrontMatterExtraction(front: front, boxes: used.map { lines[$0].bounds })
    }

    private func noteRows(startingAt start: Int, among candidates: [Int], stopAtPublication: Bool) -> [Int] {
        var rows = [start]
        let lane = column(for: lines[start].bounds)
        var lower = lines[start].bounds.maxY
        for index in candidates where index > start && column(for: lines[index].bounds) == lane {
            let line = lines[index]
            if line.bounds.minY > lower + max(8, bodyHeight * 1.15)
                || line.text.allSatisfy(\.isNumber) || (stopAtPublication && isPublicationLine(line.text)) {
                break
            }
            rows.append(index)
            lower = max(lower, line.bounds.maxY)
        }
        return rows
    }
}

private func authorNames(_ raw: String) -> [PaperAuthor] {
    let ids = InformationText.captures(orcid, in: raw, group: 1)
    guard !ids.isEmpty else { return authorsWithoutORCID(raw) }
    let text = orcid.stringByReplacingMatches(in: raw, range: fullRange(raw), withTemplate: "")
        .trimmingCharacters(in: .whitespaces)
    var authors = authorsWithoutORCID(text)
    if authors.count == 1, ids.count == 1, validORCID(ids[0]) { authors[0].orcid = ids[0].uppercased() }
    return authors
}

private func validORCID(_ id: String) -> Bool {
    let digits = id.filter { $0 != "-" }
    guard digits.count == 16 else { return false }
    let total = digits.dropLast().compactMap(\.wholeNumberValue).reduce(0) { ($0 + $1) * 2 }
    let check = (12 - total % 11) % 11
    return digits.last.map(String.init)?.uppercased() == (check == 10 ? "X" : String(check))
}

private func authorsWithoutORCID(_ text: String) -> [PaperAuthor] {
    var remainder = text[...]
    var hanAuthors: [PaperAuthor] = []
    while let match = markedHanAuthor.firstMatch(in: text, range: NSRange(remainder.startIndex..., in: text)),
          let range = Range(match.range, in: text), range.lowerBound == remainder.startIndex,
          let name = Range(match.range(at: 1), in: text), let affiliation = Range(match.range(at: 2), in: text),
          let note = Range(match.range(at: 3), in: text) {
        let markers = text[affiliation].split { $0 == "," || $0 == "，" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let notes = text[note].map(String.init)
        hanAuthors.append(PaperAuthor(name: text[name].filter { !$0.isWhitespace }, affiliationMarkers: markers,
                                      noteMarkers: notes.isEmpty ? nil : notes, isCorresponding: nil, email: nil))
        remainder = text[range.upperBound...]
    }
    if remainder.isEmpty, !hanAuthors.isEmpty { return hanAuthors }

    let matches = markedAuthor.matches(in: text, range: fullRange(text))
    let marked = matches.compactMap { match -> PaperAuthor? in
        guard let nameRange = Range(match.range(at: 1), in: text),
              let markRange = Range(match.range(at: 2), in: text),
              let noteRange = Range(match.range(at: 3), in: text) else { return nil }
        let name = String(text[nameRange])
        guard authorName.firstMatch(in: name, range: fullRange(name)) != nil else { return nil }
        let markers = text[markRange].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let notes = text[noteRange].map(String.init)
        return PaperAuthor(name: name, affiliationMarkers: markers, noteMarkers: notes.isEmpty ? nil : notes,
                           isCorresponding: nil, email: nil)
    }
    if !marked.isEmpty { return marked }
    let names = text.replacingOccurrences(of: " and ", with: ", ")
        .split(whereSeparator: { ",;·".contains($0) })
        .map { $0.trimmingCharacters(in: .whitespaces) }
    guard !names.isEmpty, names.allSatisfy({ authorName.firstMatch(in: $0, range: fullRange($0)) != nil }) else {
        return []
    }
    return names.map { PaperAuthor(name: $0, affiliationMarkers: nil, noteMarkers: nil,
                                   isCorresponding: nil, email: nil) }
}

private func splitAuthorNotes(_ input: PaperText, markers: Set<String>)
    -> (affiliations: [PaperAffiliation], notes: PaperText?, correspondence: PaperText?) {
    let raw = input.text as NSString
    let correspondenceMatch = correspondenceLabel.firstMatch(in: input.text, range: fullRange(input.text))
    let end = correspondenceMatch?.range.location ?? raw.length
    let correspondence = correspondenceMatch.map { match in
        PaperText(text: raw.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces),
                  regions: input.regions)
    }
    let delimiters = affiliationMarker.matches(in: input.text, range: NSRange(location: 0, length: end)).filter {
        markers.contains(raw.substring(with: $0.range(at: 1)))
    }
    var affiliations: [PaperAffiliation] = []
    for (index, match) in delimiters.enumerated() {
        let start = NSMaxRange(match.range)
        let next = index + 1 < delimiters.count ? delimiters[index + 1].range.location : end
        let name = raw.substring(with: NSRange(location: start, length: next - start))
            .trimmingCharacters(in: CharacterSet(charactersIn: ",. ").union(.whitespacesAndNewlines))
        if !name.isEmpty {
            affiliations.append(PaperAffiliation(marker: raw.substring(with: match.range(at: 1)),
                                                   name: PaperText(text: name, regions: input.regions)))
        }
    }
    let noteEnd = delimiters.first?.range.location ?? end
    let note = raw.substring(to: noteEnd).trimmingCharacters(in: .whitespaces)
    return (affiliations, note.isEmpty ? nil : PaperText(text: note, regions: input.regions),
            correspondence?.text.isEmpty == true ? nil : correspondence)
}

private func isPublicationLine(_ text: String) -> Bool {
    text.hasPrefix("©") || text.range(of: #"^(?:Proceedings of|Copyright\b|Published in\b)"#,
                                       options: [.caseInsensitive, .regularExpression]) != nil
}

private func fullRange(_ text: String) -> NSRange { NSRange(text.startIndex..., in: text) }

private func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
    expression.firstMatch(in: text, range: fullRange(text)) != nil
}
