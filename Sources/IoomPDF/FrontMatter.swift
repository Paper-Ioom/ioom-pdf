import CoreGraphics
import Foundation

private let abstractLabel = try! NSRegularExpression(pattern: #"^(Abstract|摘\s*要|Résumé)(?:\s*[:：.—–]\s*|\s+|$)"#,
                                                      options: .caseInsensitive)
private let bylineLead = InformationText.pattern(#"^(?:by|par)\s*:?$"#)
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
    pattern: #"^\p{Lu}[\p{L}\p{M}.'’\-]*(?:\s+(?:\p{Lu}[\p{L}\p{M}.'’\-]*|de|del|della|da|di|van|von|der|den|du|la|le|al|ibn)){1,5}$"#
)
private let bilingualName = try! NSRegularExpression(
    pattern: #"^(\p{Han}{2,5})\s+(\p{Lu}[\p{L}’-]+(?:\s+\p{Lu}[\p{L}.’-]+){1,3})([∗*†‡]?)$"#
)
private let romanSuffix = InformationText.pattern(#",\s+(?:Jr|Sr)\.?$"#)
private let leadingNote = try! NSRegularExpression(pattern: #"(?<=\p{L})\s*([*∗†‡])\s*,?\s*([1-9]\d?(?:\s*,\s*\d{1,3})*)(?=\s+\p{Lu}|$)"#)
private let markedHanAuthor = try! NSRegularExpression(
    pattern: #"^((?:\p{Han}\s*){2,6})([1-9]\d?(?:\s*[,，]\s*[1-9]\d?)*)\s*([*∗†‡§]*)(?:\s*[,，・]\s*|$)"#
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
    pattern: #"\b(?:University|Universit[eéä]|School|Department|Institute|Laborator(?:y|ies)|College|Academy|Centre|Center|Research|Inc\.?|Ltd\.?|Corporation)\b|^UC\s+\p{Lu}|^Google\s+Brain\b|大学|学院|研究院|研究所|实验室|研究中心|公司"#,
    options: .caseInsensitive
)
// Vision can read a small author ID badge as a registered trademark symbol.
private let scannedAuthorBadge = InformationText.pattern(#"(?<=\p{L})\s*®(?=\s*[1-9]\d?(?:\s*[,，*∗†‡§]|$))"#)
private let listedAffiliation = InformationText.pattern(#"(?:^|,\s*)([1-9]\d?)\s+(?=\p{Lu})"#)
private let nameSeparators = InformationText.pattern(#"[,，](?!\s*(?:\d|(?:Jr|Sr)\.?(?=$|,|\s+and\b)))|[;；·&]|\band\b|(?<=[∗*†‡§⋆¶Φι])\s+(?=\p{Lu})"#)
private let authorSuffix = try! NSRegularExpression(
    pattern: #"(?:(\d{1,2}(?:\s*[,，]\s*\d{1,2})*)\s*)?([∗*†‡§⋆¶Φι](?:\s*[∗*†‡§⋆¶Φι])*)?$"#
)
private let continuationSurname = try! NSRegularExpression(pattern: #"^\p{Lu}[\p{L}\p{M}’'-]+\d{1,2}(?=[,，∗*†‡§]|$)"#)
private let groupAuthor = InformationText.pattern(#"^([\p{L}\d][\p{L}\d .’'-]+\b(?:Team|Consortium|Collaboration))\s*,\s*[^,]+@[^,]+$"#)
private let permissionNotice = InformationText.pattern(#"^(?:Provided proper attribution\b|Permission is granted\b)"#)
private let trailingAuthorEmail = InformationText.pattern(#"\s+<?([a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,})>?$"#)
private let titleFurniture = InformationText.pattern(
    #"^(?:POINT OF VIEW|FEATURE ARTICLE|RESEARCH ARTICLE|DATA DESCRIPTOR|OPEN ACCESS|Provided proper attribution\b|Copyright\b)"#
)

struct FrontMatterExtraction {
    let front: PaperFrontMatter
    let boxes: [CGRect]
    var collaboration: CollaborationRoster? = nil
}

extension PageLayout {
    func recognizeFrontMatter(metadataTitle: String? = nil, metadataAuthor: String? = nil,
                              scanned: Bool = false,
                              characters: (CGRect) -> [SpatialCharacter] = { _ in [] }) -> FrontMatterExtraction? {
        if panelBand(in: lines) != nil { return nil }
        let top = lines.indices.filter { lines[$0].bounds.minY < size.height * 0.49 }
        let abstractIndex = top.first { index in matches(abstractLabel, lines[index].text) }
        let titleLimit = abstractIndex.map { lines[$0].bounds.minY - 4 } ?? size.height * 0.38
        let notice = permissionRows(in: top)
        let titleCandidates = top.filter { index in
            let line = lines[index]
            return line.bounds.minY < titleLimit && line.bounds.minY < size.height * 0.38
                && line.bounds.height >= bodyHeight * 1.25 && line.text.count < 165
                && !notice.contains(index) && !matches(titleFurniture, line.text)
                && !Self.isNumberedExpression(line.text) && isTitleCandidate(line)
                && PaperSectionKind.fromHeading(line.text) == nil
                && Self.captionKind(line.text) == nil
        }
        // A centered table cell has company along its baseline. Text in an
        // adjacent column beside a much larger display title can be ignored.
        func hasPeer(_ index: Int) -> Bool {
            let box = lines[index].bounds
            return [index - 1, index + 1].contains { other in
                guard lines.indices.contains(other) else { return false }
                let peer = lines[other].bounds
                return peer.height >= box.height * 0.6 && abs(peer.midY - box.midY) < min(5, box.height * 0.4)
            }
        }
        var titleRows: [Int] = []
        if var position = titleCandidates.firstIndex(where: { index in
            let line = lines[index]
            let centered = abs(line.bounds.midX - size.width / 2) < size.width * 0.15
            let matchingHanAbstract = abstractIndex.map {
                lines[$0].text.hasPrefix("摘") && abs(line.bounds.minX - lines[$0].bounds.minX) < 12
            } ?? false
            let prominent = (size.height >= size.width || abstractIndex != nil)
                && line.bounds.height >= bodyHeight * 1.65 && line.bounds.width > size.width * 0.28
            guard line.bounds.minY < size.height * 0.27, line.text.count > 8,
                  centered || matchingHanAbstract || prominent,
                  !hasPeer(index) || metadataTitle?.hasPrefix(line.text) == true else { return false }
            // Keep a separate chapter label ahead of its display title.
            // Stacked side titles are handled by the aligned-row pass below.
            if abstractIndex == nil, titleCandidates.prefix(while: { $0 < index }).contains(where: { earlier in
                let previous = lines[earlier]
                return abs(previous.bounds.minX - line.bounds.minX) < 8
                    && previous.bounds.height >= line.bounds.height * 0.65
                    && previous.text.range(of: #"^(?:Chapter\s+\d+|[IVXLCDM]+\.)$"#,
                                           options: [.caseInsensitive, .regularExpression]) != nil
            }) { return false }
            // A centered chart title may follow a paragraph on the first
            // page. Leave it in the flow for the figure boundary check.
            if index >= 2, abstractIndex == nil {
                let a = lines[index - 2], b = lines[index - 1]
                if a.text.count >= 40, b.text.count >= 32, b.text.last == ".",
                   abs(a.bounds.minX - b.bounds.minX) < 4,
                   (0...bodyHeight * 0.65).contains(b.bounds.minY - a.bounds.maxY),
                   line.bounds.minY - b.bounds.maxY > bodyHeight,
                   looksLikeProse(a, lane: fullWidth) { return false }
            }
            return true
        }) {
            // A short, centered kicker can turn the headline into names.
            // Keep a full-width first line even if the next line is taller.
            if position + 1 < titleCandidates.count {
                let a = lines[titleCandidates[position]].bounds
                let b = lines[titleCandidates[position + 1]].bounds
                if a.minY < size.height * 0.08, a.width < b.width * 0.65, b.height > a.height * 1.8,
                   abs(a.midX - b.midX) < size.width * 0.06, b.minY >= a.maxY,
                   b.minY - a.maxY < b.height, !hasPeer(titleCandidates[position + 1]) {
                    position += 1
                }
            }
            let first = titleCandidates[position]
            titleRows.append(first)
            for index in titleCandidates.dropFirst(position + 1) {
                let prior = lines[titleRows.last!]
                let next = lines[index]
                let gap = next.bounds.minY - prior.bounds.maxY
                let sameAlignment = abs(prior.bounds.minX - next.bounds.minX) < 8
                    || abs(prior.bounds.midX - next.bounds.midX) < size.width * 0.09
                let authorMarkers = next.text.contains(",") && next.text.filter { "∗†‡*".contains($0) }.count >= 2
                if authorMarkers || hasPeer(index) || gap < -max(2, prior.bounds.height * 0.2) || gap > max(8, bodyHeight * 1.2)
                    || !sameAlignment || abs(prior.bounds.height - next.bounds.height) > bodyHeight * 0.45 { break }
                titleRows.append(index)
            }
        }
        // Some chapter openers stack the title beside the first paragraph.
        // The drop cap in that paragraph can be taller than the title itself.
        if titleRows.isEmpty, titleCandidates.count >= 2 {
            for index in titleCandidates {
                let box = lines[index].bounds
                guard box.height > bodyHeight * 2, box.maxX < size.width * 0.5, !hasPeer(index) else { continue }
                if let last = titleRows.last {
                    let prior = lines[last].bounds
                    guard abs(box.minX - prior.minX) < 6, abs(box.minY - prior.maxY) < bodyHeight * 0.5,
                          abs(box.height - prior.height) < prior.height * 0.2 else { break }
                }
                titleRows.append(index)
            }
            if titleRows.count < 2 { titleRows.removeAll() }
        }

        // A tall OCR line inside a dictionary can look like a centered
        // title. Keep it in the layout when the preceding detached caption
        // and the aligned fields below it have already been verified.
        if scanned, abstractIndex == nil, titleRows.count == 1, let first = titleRows.first,
           lines[first].bounds.height < 1.7 * bodyHeight,
           top.prefix(while: { $0 < first }).contains(where: {
               lines[first].bounds.midY - lines[$0].bounds.midY < 12 * bodyHeight && scannedTableTitle(at: $0)
           }) { titleRows.removeAll() }

        var byline = Byline()
        var inlineAffiliations: [Int] = []
        var inlineCorrespondence: Int?
        var bylineLeadRow: Int?
        var titleWithoutNote: String?
        let collaboration = CollaborationRoster.detect(in: self)
        var linked: BylineLayout?
        if let collaboration {
            byline = collaboration.byline
            titleRows = titleAbove(byline.rows[0], denseRoster: byline.rows.count >= 8 && titleRows.isEmpty) ?? titleRows
        } else if let matched = metadataByline(in: top, title: metadataTitle, author: metadataAuthor) {
            titleRows = matched.titleRows
            titleWithoutNote = matched.titleWithoutNote
            byline = matched.byline
        } else if let cover = bilingualCover(in: top) {
            titleRows = [cover.title]
            byline = cover.byline
        } else if titleRows.isEmpty, let abstractIndex,
                  let introduced = introducedByline(in: top, before: abstractIndex) {
            titleRows = [introduced.title]
            byline = introduced.byline
            bylineLeadRow = introduced.lead
        }
        let contents = titleRows.last.map { Self.isContentsHeading(lines[$0].text) } ?? false
        if !scanned, !contents, collaboration == nil, let last = titleRows.last {
            linked = BylineLayout.detect(lines.dropFirst(last + 1), characters: characters)
            if let linked { byline = linked.byline }
        }
        // Find the byline independently. A strong roster is also an upper bound on
        // the title, even when the paper uses the same type size for both.
        let tryIndependent = byline.rows.isEmpty && !scanned && !contents
        if tryIndependent,
           let candidate = independentByline(before: abstractIndex, characters: characters),
           let first = candidate.rows.first {
            byline = candidate
            titleRows.removeAll { lines[$0].bounds.midY >= first.bounds.minY }
            if let recovered = titleAbove(first), titleRows.isEmpty || recovered.starts(with: titleRows) {
                titleRows = recovered
            }
        }
        if let last = titleRows.last, !contents {
            let titleEnd = lines[last].bounds.maxY
            var limit = abstractIndex.map { lines[$0].bounds.minY } ?? titleEnd + min(132, size.height * 0.20)
            // Apply the same boundary to both names and addresses. A Roman
            // section like "I. Introduction" may look like an initial and surname.
            if let section = top.first(where: { index in
                let line = lines[index]
                guard line.bounds.minX < size.width * 0.25, line.bounds.minY - titleEnd > bodyHeight * 2,
                      line.bounds.minY < limit,
                      let prefix = line.text.range(of: #"^[IVXLCDM]{1,6}\.\s+(?=\p{Lu})"#, options: .regularExpression)
                else { return false }
                return PaperSectionKind.fromHeading(String(line.text[prefix.upperBound...])) != nil
            }) { limit = lines[section].bounds.minY }
            // On a slide, title-case column labels can look like several
            // authors. Stop the byline at a confirmed row of parallel titles.
            if abstractIndex == nil, size.width > size.height {
                let sample = top.map { lines[$0] }.filter { $0.bounds.minY > titleEnd + 2 }
                if sample.count >= 6, !sample.contains(where: { matches(organization, $0.text) || $0.text.contains("@") }) {
                    let flow = parallelColumns(in: sample, bands: [], objects: [], characters: nil)
                    if let first = flow.headers.map(\.bounds.minY).min() { limit = min(limit, first) }
                }
            }
            if byline.authors.isEmpty && collaboration == nil {
                byline = recognizeByline(below: titleEnd, above: limit, scanned: scanned)
            } else if tryIndependent && !byline.authors.contains(where: { $0.email != nil }) {
                // An aligned subset can miss a short, centered final line. Prefer
                // the original fragments when they cover the same or more people.
                let existing = recognizeByline(below: titleEnd, above: limit, scanned: scanned)
                let names = byline.authors.map(\.name)
                if existing.authors.map(\.name).starts(with: names),
                   existing.authors.dropFirst(names.count).allSatisfy({ $0.affiliationMarkers != nil }) {
                    byline = existing
                }
            }
            if linked == nil, collaboration == nil, byline.authors.count >= 3, byline.authors.allSatisfy({ $0.email != nil }),
               abstractIndex == nil, let anchor = byline.rows.first {
                // A roster can span the page with address blocks interleaved between authors.
                for line in lines where line.bounds.minY > titleEnd && line.bounds.midY >= limit {
                    if isRosterEnd(line.text) { break }
                    guard let author = rosterAuthor(line, alignedWith: anchor.bounds),
                          !byline.authors.contains(where: { $0.email == author.email }) else { continue }
                    byline.authors.append(author)
                    byline.rows.append(line)
                }
            }
            let hasSeparatedNames = byline.rows.contains { $0.text.contains("・") }
            let affiliationLimit = hasSeparatedNames && abstractIndex == nil ? size.height * 0.4 : limit
            for index in top where linked == nil && lines[index].bounds.minY > titleEnd + 2 && lines[index].bounds.maxY < affiliationLimit {
                let line = lines[index]
                guard !byline.rows.contains(where: { $0.bounds.intersects(line.bounds) }) else { continue }
                if !byline.authors.isEmpty && matches(correspondenceLabel, line.text) {
                    inlineCorrespondence = index
                } else if !byline.authors.isEmpty && isAuthorAffiliation(line.text) {
                    inlineAffiliations.append(index)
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
                if line.bounds.minY < lower - bodyHeight * 0.4 || matches(explicitDOI, line.text)
                    || (line.text.hasPrefix("Abstract ") && !abstractLines.isEmpty)
                    || headingLevel(for: line, canBeTitle: false) != nil
                    || Self.captionKind(line.text) != nil { break }
                abstractRows.append(index)
                abstractLines.append(line)
                lower = line.bounds.maxY
            }
            if !abstractLines.isEmpty { abstractRows.insert(abstractIndex, at: 0) }
        }
        if byline.authors.isEmpty, !titleRows.isEmpty, let last = abstractRows.last {
            let abstractEnd = lines[last].bounds.maxY
            if let candidate = lines.indices.dropFirst(last + 1).prefix(6).first(where: {
                lines[$0].bounds.minY > abstractEnd && matches(explicitDOI, lines[$0].text)
            }) {
                let doiEnd = lines[candidate].bounds.maxY
                byline = recognizeByline(below: doiEnd, above: min(doiEnd + bodyHeight * 7, size.height * 0.52),
                                         scanned: scanned)
            }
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
        if linked == nil && !byline.authors.isEmpty && collaboration == nil {
            if let start = bottom.first(where: { index in
                let line = lines[index].text
                return line.range(of: #"^[*†‡§]\s*(?:This work|Work (?:done|performed)|Equal contribution|Both authors)"#,
                                  options: [.caseInsensitive, .regularExpression]) != nil
                    || matches(correspondenceLabel, line)
                    || (matches(affiliationMarker, line) && matches(organization, line)
                        && byline.authors.contains { $0.affiliationMarkers != nil })
            }) {
                notes = noteRows(startingAt: start, among: bottom, stopAtPublication: true)
            }
        }
        if !titleRows.isEmpty, let start = bottom.first(where: { isPublicationLine(lines[$0].text) }) {
            publication = noteRows(startingAt: start, among: bottom, stopAtPublication: false)
        }

        // A vertical identifier may otherwise merge with the remaining
        // preprint banner when the full-page collaboration list is lifted.
        if collaboration != nil, publication.isEmpty, let stamp = lines.firstIndex(where: {
            $0.bounds.height > size.height * 0.25 && $0.text.hasPrefix("arXiv:")
        }) { publication = [stamp] }

        let rawAuthors = scanned ? scannedAffiliationMarkers(in: byline, rows: inlineAffiliations) : byline.authors
        let markers = Set(rawAuthors.flatMap { $0.affiliationMarkers ?? [] })
        var numberedAffiliationRows: [Int] = []
        if let start = inlineAffiliations.first, markers.count >= 2 {
            let anchor = lines[start]
            if let match = affiliationMarker.firstMatch(in: anchor.text, range: fullRange(anchor.text)),
               match.range.location == 0,
               let number = Range(match.range(at: 1), in: anchor.text), markers.contains(String(anchor.text[number])) {
                numberedAffiliationRows = [start]
                let heightTolerance = scanned ? max(1.7, anchor.bounds.height * 0.35) : 1.7
                for index in lines.indices.dropFirst(start + 1) {
                    let line = lines[index]
                    let previous = lines[numberedAffiliationRows.last!]
                    if line.bounds.minY - previous.bounds.maxY > max(6, anchor.bounds.height * 0.8) { break }
                    guard abs(line.bounds.minX - anchor.bounds.minX) < 9 else { continue }
                    if index == abstractIndex || abs(line.bounds.height - anchor.bounds.height) > heightTolerance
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

        let doiIndex = top.first { index in
            if let abstractIndex, lines[index].bounds.midY >= lines[abstractIndex].bounds.midY { return false }
            return matches(explicitDOI, lines[index].text)
        }
        let used = titleRows + inlineAffiliations + abstractRows + keywordRows + notes + publication
            + numberedAffiliationRows + [doiIndex, inlineCorrespondence, bylineLeadRow].compactMap { $0 }
        guard !used.isEmpty || !byline.rows.isEmpty else { return nil }
        func content(_ indices: [Int]) -> PaperText? {
            guard !indices.isEmpty else { return nil }
            let selected = indices.map { lines[$0] }
            return PaperText(text: joinProse(selected),
                             regions: selected.map { PaperRegion(pageIndex: 0, bounds: $0.bounds) })
        }

        let bylineText = byline.rows.isEmpty ? nil : PaperText(text: joinProse(byline.rows),
            regions: byline.rows.map { PaperRegion(pageIndex: 0, bounds: $0.bounds) })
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
            let number = String(value.text.prefix(while: \.isNumber))
            if !number.isEmpty, markers.contains(number), let initial = value.text.dropFirst(number.count).first,
               initial.isLetter && !initial.isASCII {
                let name = PaperText(text: String(value.text.dropFirst(number.count)), regions: value.regions)
                affiliations.append(PaperAffiliation(marker: number, name: name))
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
                               affiliationIndices: author.affiliationIndices, noteMarkers: author.noteMarkers,
                               isCorresponding: mentioned ? true : nil, email: email ?? author.email,
                               contributionGroups: author.contributionGroups, orcid: author.orcid)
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
        var title = content(titleRows)
        if let titleWithoutNote, let regions = title?.regions {
            title = PaperText(text: titleWithoutNote, regions: regions)
        }
        if let original = title, let colon = original.text.firstIndex(of: ":") {
            let prefix = original.text[..<colon].split(separator: " ")
            if prefix.count >= 3, prefix.dropFirst().allSatisfy({ $0.count == 1 && $0.first?.isLowercase == true }) {
                title = PaperText(text: prefix.joined() + original.text[colon...], regions: original.regions)
            }
        }
        if let linked { affiliations = linked.addresses }
        let front = PaperFrontMatter(title: title, doi: doi, byline: bylineText,
                                     authors: authors.isEmpty ? nil : authors,
                                     affiliations: affiliations.isEmpty ? nil : affiliations,
                                     authorNotes: noteParts?.notes, correspondence: correspondence,
                                     publication: content(publication), abstract: abstract, keywords: content(keywordRows),
                                     abstractHeading: abstract == nil ? nil : abstractHeading)
        let boxes = used.map { lines[$0].bounds } + byline.rows.map(\.bounds)
        return FrontMatterExtraction(front: front, boxes: boxes + (linked?.addressRows.map(\.bounds) ?? []),
                                     collaboration: collaboration)
    }

    private func permissionRows(in candidates: [Int]) -> Set<Int> {
        var result: Set<Int> = []
        var previous: TextLine?
        for index in candidates {
            let line = lines[index]
            if matches(permissionNotice, line.text) {
                result.insert(index)
                previous = line
            } else if let prior = previous,
                      (-5...max(5, prior.bounds.height * 0.55)).contains(line.bounds.minY - prior.bounds.maxY),
                      abs(prior.bounds.height - line.bounds.height) <= prior.bounds.height * 0.25,
                      abs(prior.bounds.midX - line.bounds.midX) < size.width * 0.12 {
                result.insert(index)
                previous = line
            } else {
                previous = nil
            }
        }
        return result
    }

    // Only use metadata to disambiguate a title and byline that are both visible.
    private func metadataByline(in top: [Int], title: String?, author: String?)
        -> (titleRows: [Int], titleWithoutNote: String?, byline: Byline)? {
        guard let title, let author, title.count >= 6, !author.isEmpty else { return nil }
        func key(_ value: String) -> String {
            InformationText.identity(value.precomposedStringWithCompatibilityMapping)
                .replacingOccurrences(of: "’", with: "'")
        }
        let titleKey = key(title)
        let authorKey = key(author)
        for index in top where key(lines[index].text) == authorKey {
            let row = lines[index]
            let authors = authorNames(row.text)
            guard !authors.isEmpty else { continue }
            let byline = Byline(authors: authors, rows: [row])
            if index > 0 {
                let prior = lines[index - 1]
                let gap = row.bounds.minY - prior.bounds.maxY
                if prior.bounds.height >= row.bounds.height * 1.1, (0...bodyHeight * 5).contains(gap) {
                    if key(prior.text) == titleKey { return ([index - 1], nil, byline) }
                    let mark = String(prior.text.reversed().prefix(while: \.isNumber).reversed())
                    if (1...2).contains(mark.count), key(String(prior.text.dropLast(mark.count))) == titleKey,
                       lines.contains(where: { $0.bounds.minY > size.height * 0.7 && $0.text.hasPrefix(mark + " ") }) {
                        return ([index - 1], String(prior.text.dropLast(mark.count)), byline)
                    }
                }
            }
            // Archive covers put the author above the title and the journal citation immediately below.
            var rows: [Int] = []
            for next in top where next > index && next <= index + 5 {
                let imprint = lines[next].text
                let wraps = next + 1 < lines.count && lines[next + 1].bounds.minY - lines[next].bounds.maxY < bodyHeight
                    && PublicationInformation.isArchiveImprint(imprint + " " + lines[next + 1].text)
                if PublicationInformation.isArchiveImprint(imprint) || wraps {
                    if !rows.isEmpty, key(joinProse(rows.map { lines[$0] })) == titleKey {
                        return (rows, nil, byline)
                    }
                    break
                }
                guard abs(row.bounds.minX - lines[next].bounds.minX) < 12 else { break }
                rows.append(next)
            }
        }
        return nil
    }

    private func bilingualCover(in top: [Int]) -> (title: Int, byline: Byline)? {
        guard let link = top.first(where: { PublicationInformation.isOnlineCover(lines[$0].text) }),
              link >= 4, top.contains(where: { $0 > link && PublicationInformation.isRecommendation(lines[$0].text) })
        else { return nil }
        let title = lines[link - 4]
        let row = lines[link - 3]
        let translation = lines[link - 2]
        let romanized = lines[link - 1]
        let pieces = row.text.split(whereSeparator: { ",，、".contains($0) })
        guard title.text.count >= 8, title.text.unicodeScalars.allSatisfy({ $0.isHanIdeograph || $0 == " " }),
              title.bounds.height >= row.bounds.height * 0.85, abs(row.bounds.minX - title.bounds.minX) < 8,
              translation.text.split(separator: " ").count >= 4, pieces.count >= 2,
              romanized.text.first?.isUppercase == true, authorNames(romanized.text).count == pieces.count
        else { return nil }
        let names = pieces.map { $0.filter { !$0.isWhitespace } }
        guard names.allSatisfy({ (2...5).contains($0.count) && $0.unicodeScalars.allSatisfy(\.isHanIdeograph) })
        else { return nil }
        let authors = names.map { PaperAuthor(name: $0, affiliationMarkers: nil, noteMarkers: nil,
                                              isCorresponding: nil, email: nil) }
        return (link - 4, Byline(authors: authors, rows: [row]))
    }

    private func introducedByline(in top: [Int], before abstract: Int)
        -> (title: Int, lead: Int, byline: Byline)? {
        for index in top.dropFirst() where index + 1 < abstract && matches(bylineLead, lines[index].text) {
            let title = lines[index - 1]
            let lead = lines[index]
            let row = lines[index + 1]
            guard (6...160).contains(title.text.count),
                  title.bounds.height >= row.bounds.height * 1.15,
                  lines[abstract].bounds.minY - row.bounds.maxY < bodyHeight * 5,
                  [title, lead, row].allSatisfy({ abs($0.bounds.midX - size.width / 2) < size.width * 0.12 })
            else { continue }
            let authors = authorNames(row.text)
            if !authors.isEmpty { return (index - 1, index, Byline(authors: authors, rows: [row])) }
        }
        return nil
    }

    private func scannedAffiliationMarkers(in byline: Byline, rows: [Int]) -> [PaperAuthor] {
        guard let first = rows.first, let authorBottom = byline.rows.map(\.bounds.maxY).max() else {
            return byline.authors
        }
        let anchor = lines[first]
        guard (0...bodyHeight * 3).contains(anchor.bounds.minY - authorBottom) else { return byline.authors }
        let listed = rows.map { lines[$0] }.filter {
            abs($0.bounds.minX - anchor.bounds.minX) < 10 && $0.bounds.minY < anchor.bounds.minY + bodyHeight * 9
        }.flatMap { InformationText.captures(listedAffiliation, in: $0.text, group: 1) }
        guard listed.count >= 2, listed == (1...listed.count).map(String.init) else { return byline.authors }
        let known = Set(listed)
        return byline.authors.map { author in
            guard let markers = author.affiliationMarkers, markers.contains(where: { !known.contains($0) }) else {
                return author
            }
            let recovered = markers.flatMap { marker -> [String] in
                let digits = marker.map(String.init)
                return marker.count == 2 && !known.contains(marker) && digits.allSatisfy(known.contains)
                    && digits[0] < digits[1] ? digits : [marker]
            }
            return PaperAuthor(name: author.name, affiliationMarkers: recovered, noteMarkers: author.noteMarkers,
                               isCorresponding: author.isCorresponding, email: author.email, orcid: author.orcid)
        }
    }

    private func recognizeByline(below start: CGFloat, above end: CGFloat, scanned: Bool) -> Byline {
        let fragments = recognizeByline(in: sourceLines, below: start, above: end, scanned: scanned)
        let merged = recognizeByline(in: lines, below: start, above: end, scanned: scanned)
        let result = merged.authors.count > fragments.authors.count ? merged : fragments
        // Stacked table labels can both look like two-word names. Require
        // matching type size when the two unmarked labels share a prefix.
        if result.rows.count == 2, result.authors.count == 2,
           result.authors.allSatisfy({ $0.affiliationMarkers == nil && $0.noteMarkers == nil && $0.email == nil }),
           result.rows[0].text.split(separator: " ").first == result.rows[1].text.split(separator: " ").first {
            let a = result.rows[0].bounds, b = result.rows[1].bounds
            if abs(a.minX - b.minX) < 4, b.minY - a.maxY > bodyHeight,
               max(a.height, b.height) > min(a.height, b.height) * 1.3 { return Byline() }
        }
        return result
    }

    private func recognizeByline(in rows: [TextLine], below start: CGFloat, above end: CGFloat, scanned: Bool) -> Byline {
        let candidates = rows.filter {
            $0.bounds.minY > start + 1 && $0.bounds.midY < end && $0.bounds.height < bodyHeight * 1.85
        }.sorted { $0.bounds.midY < $1.bounds.midY }
        var bands: [[TextLine]] = []
        for line in candidates {
            if let first = bands.last?.first, abs(first.bounds.midY - line.bounds.midY) <= 2.4 {
                bands[bands.count - 1].append(line)
            } else {
                bands.append([line])
            }
        }
        let ordered = bands.flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
        var result = Byline()
        var skipNext = false
        for (index, line) in ordered.enumerated() {
            if skipNext { skipNext = false; continue }
            if matches(abstractLabel, line.text) || line.text.caseInsensitiveCompare("Summary") == .orderedSame
                || (looksLikeProse(line, lane: fullWidth) && !line.text.contains(",") && !isAuthorAffiliation(line.text)) {
                break
            }
            var text = line.text
            var contributors = [line]
            if index + 1 < ordered.count {
                let next = ordered[index + 1]
                if abs(line.bounds.minX - next.bounds.minX) < 10,
                   (0...bodyHeight * 1.35).contains(next.bounds.minY - line.bounds.maxY),
                   markedAuthor.numberOfMatches(in: text, range: fullRange(text)) >= 2,
                   text.last?.isLetter == true, matches(continuationSurname, next.text) {
                    text += " " + next.text
                    contributors.append(next)
                }
            }
            let parsed = scanned
                ? scannedAuthorBadge.stringByReplacingMatches(in: text, range: fullRange(text), withTemplate: "")
                : text
            var authors = authorNames(parsed)
            if authors.isEmpty, scanned, parsed.hasSuffix("!"), result.authors.isEmpty,
               ordered.dropFirst(index + 1).prefix(3).contains(where: {
                   $0.text.hasPrefix("1 ") && isAuthorAffiliation($0.text)
               }) {
                authors = authorNames(String(parsed.dropLast()) + "1")
            }
            guard !authors.isEmpty else { continue }
            if let first = result.authors.first,
               first.name.unicodeScalars.contains(where: \.isHanIdeograph)
                   != authors[0].name.unicodeScalars.contains(where: \.isHanIdeograph) { break }
            result.authors.append(contentsOf: authors)
            result.rows.append(contentsOf: contributors)
            skipNext = contributors.count > 1
        }
        return result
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

func authorNames(_ raw: String) -> [PaperAuthor] {
    let ids = InformationText.captures(orcid, in: raw, group: 1)
    let text = ids.isEmpty ? raw : orcid.stringByReplacingMatches(in: raw, range: fullRange(raw), withTemplate: "")
        .trimmingCharacters(in: .whitespaces)
    if let match = InformationText.matches(trailingAuthorEmail, in: text).first,
       let range = Range(match.range, in: text), let email = InformationText.capture(match, 1, in: text) {
        // Legacy TeX fonts place a standalone accent before its base letter.
        let name = Byline.normalizedAccents(String(text[..<range.lowerBound]))
        let candidates = authorsWithoutORCID(name)
        if candidates.count == 1, let author = candidates.first {
            return [PaperAuthor(name: author.name, affiliationMarkers: author.affiliationMarkers,
                                noteMarkers: author.noteMarkers, isCorresponding: nil, email: email,
                                orcid: ids.count == 1 && validORCID(ids[0]) ? ids[0].uppercased() : nil)]
        }
    }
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

func isAuthorAffiliation(_ text: String) -> Bool {
    matches(organization, text) || matches(parenthesizedAffiliation, text)
}

private func authorsWithoutORCID(_ raw: String) -> [PaperAuthor] {
    let text = raw.precomposedStringWithCompatibilityMapping
        .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",，、")))
    if let team = InformationText.captures(groupAuthor, in: text, group: 1).first {
        return [PaperAuthor(name: team, affiliationMarkers: nil, noteMarkers: nil, isCorresponding: nil, email: nil)]
    }
    guard !isAuthorAffiliation(text), !text.contains("@"), !matches(titleFurniture, text) else { return [] }
    if let pair = InformationText.matches(bilingualName, in: text).first,
       let name = InformationText.capture(pair, 1, in: text),
       let marker = InformationText.capture(pair, 3, in: text) {
        return [PaperAuthor(name: name, affiliationMarkers: nil, noteMarkers: marker.isEmpty ? nil : [marker],
                            isCorresponding: nil, email: nil)]
    }
    var remainder = text[...]
    var hanAuthors: [PaperAuthor] = []
    while let match = markedHanAuthor.firstMatch(in: text, range: NSRange(remainder.startIndex..., in: text)),
          let range = Range(match.range, in: text), range.lowerBound == remainder.startIndex,
          let name = Range(match.range(at: 1), in: text), let affiliation = Range(match.range(at: 2), in: text),
          let note = Range(match.range(at: 3), in: text) {
        let markers = text[affiliation].split { $0 == "," || $0 == "，" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let notes = text[note].map(String.init)
        let spelling = text.contains("・") ? text[name].trimmingCharacters(in: .whitespaces)
            : text[name].filter { !$0.isWhitespace }
        hanAuthors.append(PaperAuthor(name: spelling, affiliationMarkers: markers,
                                      noteMarkers: notes.isEmpty ? nil : notes, isCorresponding: nil, email: nil))
        remainder = text[range.upperBound...]
    }
    if remainder.isEmpty, !hanAuthors.isEmpty { return hanAuthors }

    let words = text.split(whereSeparator: { $0.isWhitespace || ",，、".contains($0) })
    if words.count >= 2, words.allSatisfy({ (2...4).contains($0.count) && $0.unicodeScalars.allSatisfy(\.isHanIdeograph) }) {
        return words.map { PaperAuthor(name: String($0), affiliationMarkers: nil, noteMarkers: nil,
                                       isCorresponding: nil, email: nil) }
    }

    let reordered = leadingNote.stringByReplacingMatches(in: text, range: fullRange(text), withTemplate: "$2$1")
    let separated = nameSeparators.stringByReplacingMatches(in: reordered, range: fullRange(reordered), withTemplate: ";")
    let markersOnly = CharacterSet(charactersIn: "0123456789,， ∗*†‡§⋆¶Φι✉︎️")
    let names = separated.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.unicodeScalars.allSatisfy(markersOnly.contains) }
    let parsed = names.compactMap { piece -> PaperAuthor? in
        guard let suffix = authorSuffix.firstMatch(in: piece, range: fullRange(piece)),
              let range = Range(suffix.range, in: piece) else { return nil }
        let name = piece[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let base = romanSuffix.stringByReplacingMatches(in: name, range: fullRange(name), withTemplate: "")
        guard matches(authorName, base) else { return nil }
        let affiliations = InformationText.capture(suffix, 1, in: piece)?.split(whereSeparator: { ",，".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let notes = InformationText.capture(suffix, 2, in: piece)?.filter { !$0.isWhitespace }.map(String.init)
        return PaperAuthor(name: name, affiliationMarkers: affiliations, noteMarkers: notes,
                           isCorresponding: nil, email: nil)
    }
    if parsed.count == names.count { return parsed }

    let marked = markedAuthor.matches(in: text, range: fullRange(text))
    guard marked.count > 1 else { return [] }
    return marked.compactMap { match in
        guard let name = InformationText.capture(match, 1, in: text), matches(authorName, name),
              let markers = InformationText.capture(match, 2, in: text),
              let notes = InformationText.capture(match, 3, in: text) else { return nil }
        return PaperAuthor(name: name, affiliationMarkers: markers.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }, noteMarkers: notes.isEmpty ? nil : notes.map(String.init), isCorresponding: nil, email: nil)
    }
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

func isRosterEnd(_ text: String) -> Bool {
    matches(abstractLabel, text) || matches(keywordsLabel, text)
        || text.lowercased().hasPrefix("editor:") || PaperSectionKind.fromHeading(text) != nil
}

private func rosterAuthor(_ line: TextLine, alignedWith anchor: CGRect) -> PaperAuthor? {
    guard abs(line.bounds.minX - anchor.minX) < 8, abs(line.bounds.maxX - anchor.maxX) < 8,
          line.text.contains("@"), let author = authorNames(line.text).first,
          author.email != nil else { return nil }
    return author
}
