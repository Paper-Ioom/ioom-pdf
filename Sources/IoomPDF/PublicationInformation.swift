import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum PublicationInformation {
    private typealias Kind = PaperPublicationFact.Kind

    private static let rules: [(Kind, NSRegularExpression)] = [
        (.journal, InformationText.pattern(#"^(?:Journal|期刊|刊名)\s*[:：]\s*(.+)$"#)),
        (.conference, InformationText.pattern(#"^(?:Conference|会议|会议名称)\s*[:：]\s*(.+)$"#)),
        (.conference, InformationText.pattern(#"^(Proceedings of [^.]+?)(?=(?<=\)),|,\s*(?:pp?\.|pages\b|\d{4}\b)|\.|$)"#)),
        (.publisher, InformationText.pattern(#"^(?:Publisher|出版者|出版社)\s*[:：]\s*(.+)$"#)),
        (.issn, InformationText.pattern(#"(?<!\p{L})(?:[ep]-?)?ISSN(?:\s*[-L])?\s*[:：]?\s*(\d{4}-\d{3}[\dX])\b"#)),
        (.isbn, InformationText.pattern(#"\bISBN(?:-1[03])?\s*[:：]?\s*((?:\d[\d-]{7,18})[\dX])\b"#)),
        (.arxivID, InformationText.pattern(#"\barXiv\s*:\s*(\d{4}\.\d{4,5}(?:v\d+)?)\b"#)),
        (.version, InformationText.pattern(#"^(Preprint|Accepted manuscript|Version of record)\b"#)),
        (.volume, InformationText.pattern(#"\b(?:Vol\.?|Volume)\s*(\d{1,5})\b"#)),
        (.issue, InformationText.pattern(#"\b(?:Issue|No\.)\s*(\d{1,4})\b"#)),
        (.pages, InformationText.pattern(#"\b(?:pp?\.|Pages)\s*(\d+\s*[-–—]\s*\d+|\d+)\b"#)),
        (.articleNumber, InformationText.pattern(#"\b(?:Article(?: number)?|Art\.)\s+([a-z]?\d{2,})\b"#)),
        (.received, InformationText.pattern(#"\bReceived\s*[:：]?\s+([^;；|]+?(?:18|19|20)\d{2}(?:-\d\d-\d\d)?)\b"#)),
        (.revised, InformationText.pattern(#"\bRevised\s*[:：]?\s+([^;；|]+?(?:18|19|20)\d{2}(?:-\d\d-\d\d)?)\b"#)),
        (.accepted, InformationText.pattern(#"\bAccepted\s*[:：]?\s+([^;；|]+?(?:18|19|20)\d{2}(?:-\d\d-\d\d)?)\b"#)),
        (.publishedOnline, InformationText.pattern(#"\bPublished online\s*[:：]?\s+([^;；|]+?(?:18|19|20)\d{2}(?:-\d\d-\d\d)?)\b"#)),
        (.published, InformationText.pattern(#"^Published\s*[:：]\s*([^;；|]+?(?:18|19|20)\d{2}(?:-\d\d-\d\d)?)\b"#))
    ]
    private static let compactCitation = InformationText.pattern(
        #"(?:^|[.)]\s+)([\p{Lu}\p{Han}][\p{L}\p{M}\p{N} &’'-]{2,90})\s+(\d{1,4})\s*\((\d{1,4})\)\s*:\s*([a-z]?\d+(?:\s*[-–—]\s*\d+)?)\b"#
    )
    private static let firstPageCue = InformationText.pattern(
        #"^(?:Journal|Conference|Publisher|ISSN|ISBN|Proceedings of|Published in|Received|Accepted|arXiv|Preprint|Version of record|期刊|刊名|会议名称|出版社)\b|^(?:期刊|刊名|会议|出版社)\s*[:：]"#
    )
    private static let publicationLine = InformationText.pattern(
        #"^Published in\s+(.+?)(?=,?\s+(?:Vol\.|Volume|18\d{2}\b|19\d{2}\b|20\d{2}\b)|$)"#
    )
    // PMLR imprints delimit the meeting, city and country with commas and
    // terminate the location with either a comma or a period before the volume.
    private static let proceedingsName = InformationText.pattern(
        #"^(Proceedings of .+?\b(?:Conference|Symposium|Workshop|Meeting)\b.+?)(?:,\s*[^,.;]{1,60},\s*[^,.;]{1,60})?[,．.]\s*PMLR\s+\d+\b"#
    )
    private static let proceedingsVolume = InformationText.pattern(#"\bPMLR\s+(\d+)(?:\s*[:,])\s*(?:(\d+[-–]\d+),?\s*)?((?:19|20)\d{2})?"#)
    private static let citationCue = InformationText.pattern(
        #"^(?:Citation|To cite this article|引用格式|本文引用|推荐引用)\s*[:：]"#
    )
    private static let citationContinuation = InformationText.pattern(
        #"^(?:19|20)\d{2}\s*[,，;；]\s*\d{1,4}(?:\(\d+\))?\s*[:：]\s*[a-z]?\d"#
    )
    private static let doiCue = InformationText.pattern(#"\bDOI\s*[:：]|https?://(?:dx\.)?doi\.org/"#)
    private static let venueCue = InformationText.pattern(#"\b(?:conference|proceedings|symposium|workshop)\b|会议|研讨会"#)

    private static let conferenceImprint = InformationText.pattern(
        #"^(\d{1,3}\s*(?:st|nd|rd|th)\s+(?:Annual\s+|International\s+)*(?:Conference|Symposium|Workshop|Meeting)\s+(?:on|of|for)\s+[^()]{5,130})\s*\([^()]{0,40}?\b((?:19|20)\d{2})\)\s*[,.;]?"#
    )
    private static let namedConference = InformationText.pattern(
        #"\b((?:The\s+)?\d{1,3}\s*(?:st|nd|rd|th)\s+(?:(?-i:[A-Z]{2,12})\s+)?(?:Annual\s+|International\s+)*(?:Conference|Symposium|Workshop|Meeting)\s+(?:on|of|for)\s+[^(),.;]{4,150}\s*\([^()]{1,35}?\b((?:19|20)\d{2})\))"#
    )
    private static let volumeYearPages = InformationText.pattern(
        #"^([\p{L}\p{M}][\p{L}\p{M} &’'-]{3,100})\s+(\d{1,4})\s*\(((?:18|19|20)\d{2})\)\s*(\d+\s*[-–—−]\s*\d+)\b"#
    )
    private static let commaSeparatedImprint = InformationText.pattern(
        #"^([\p{L}\p{M}][\p{L}\p{M}. &’'()\-]{2,100}),\s*(?:Vol\.?\s*)?(\d{1,4}),\s*(?:No\.?\s*(\d{1,4}),\s*)?(\d+\s*[-–—−]\s*\d+),\s*((?:18|19|20)\d{2})\.?$"#
    )
    private static let journalName = InformationText.pattern(
        #"^(?:[\p{L}\p{M}’'-]+\s+){0,2}(?:Journal of|Transactions on|Bulletin of)\s+[\p{L}\p{M} &’'-]{3,100}$"#
    )
    private static let volumeAndIssue = InformationText.pattern(#"\bVol(?:\.|ume)\s*\d+\s*,\s*(?:No\.|Issue)\s*\d+\b"#)
    private static let bilingualVolumeIssue = InformationText.pattern(
        #"^第\s*(\d+)\s*卷\s*第\s*(\d+)\s*期\s*([\p{Han}\s]{2,35})\s+Vol\.?\s*\1,\s*No\.?\s*\2\s*$"#
    )
    private static let translatedMasthead = InformationText.pattern(
        #"^[\p{Han}\s]{2,35}\s+((?:[\p{L}\p{M}’'-]+\s+){0,2}Journal of [\p{L}\p{M} &’'-]{3,95})$"#
    )
    private static let onlineCover = InformationText.pattern(
        #"^(?:在线阅读\s*(?:View online)?|View online)\s*[:：]\s*https?://(?:dx\.)?doi\.org/10\."#
    )
    private static let recommendedArticles = InformationText.pattern(
        #"^(?:您可能感兴趣的其他文章|相关文章|推荐文章|Articles you may be interested in|Related articles)"#
    )
    private static let coverTitleLine = InformationText.pattern(
        #"^([\p{Han}][\p{Han}\s]{7,90}?)(?:\s*\d{1,2}\)|[”’])?\s*$"#
    )
    private static let unfinishedProceedings = InformationText.pattern(#"^Proceedings of .+\s+(?:of|for|on|the|and|in)$"#)
    private static let chineseImprint = InformationText.pattern(
        #"^([\p{Han}\s]{2,35}(?:\s*:\s*[\p{Han}\s]{2,25})?)\s*((?:19|20)\d{2})\s*年\s*第?\s*(\d{1,4})\s*卷\s*第?\s*(\d{1,4})\s*期\s*:\s*(\d+\s*[-–—−]\s*\d+|[a-z]?\d+)\s*$"#
    )
    private static let bilingualImprint = InformationText.pattern(
        #"^([\p{Han}\s]{3,35})\s+DOI\s*:\s*10\.\d{4,9}/\S+\s+(?:[\p{L}\p{M} &’'-]+?)\s+(\d{1,4})\s*\((\d{1,4})\)\s*:\s*(\d+\s*[-–—−]\s*\d+),\s*((?:19|20)\d{2})\s*$"#
    )
    private static let translatedImprint = InformationText.pattern(
        #"^([\p{Han}\s]{3,35})\s+(\d{1,4})\s*\((\d{1,4})\)\s*:\s*(\d+\s*[-–—−]\s*\d+)\s*,\s*((?:19|20)\d{2})\s+(?:Journal|Transactions|Bulletin|Review)\s+(?:of|on|in)\s+[\p{L}\p{M} &’'-]{3,100}$"#
    )
    private static let archiveImprint = InformationText.pattern(
        #"^([\p{L}\p{M}][\p{L}\p{M} &’'-]{4,100}),\s*(?:tome|vol(?:ume)?\.?)\s*(\d{1,4})(?:,\s*(?:n[°ºo]\.?|no\.)\s*(\d{1,4}))?\s*\(((?:18|19|20)\d{2})\),\s*pp?\.\s*(\d+\s*[-–—−]\s*\d+|\d+)\.?$"#
    )
    private static let footerCitation = InformationText.pattern(
        #"(?:^|[.)]\s+)([\p{L}\p{M}][\p{L}\p{M} &’'-]{2,70})\s+((?:18|19|20)\d{2})\s*;\s*(\d{1,4})(?:\s*\((\d{1,4})\))?\s*:\s*([a-z]?\d+(?:\s*[-–—−]\s*\d+)?)\.?(?=\s+(?:DOI\s*:|https?://(?:dx\.)?doi\.org/))"#
    )
    private static let footerArticleNumber = InformationText.pattern(
        #"(?:^|[.)]\s+)((?:Journal|Transactions|Proceedings|Bulletin) of [\p{L}\p{M} &’'-]{3,70}),\s*(\d{1,4})\s*\((\d{1,4})\),\s*([a-z]?\d+)[.,]?(?=\s+(?:DOI\s*:|https?://(?:dx\.)?doi\.org/))"#
    )
    private static let citationYear = InformationText.pattern(#"\(((?:18|19|20)\d{2})\)\."#)

    static func isOnlineCover(_ text: String) -> Bool {
        !InformationText.matches(onlineCover, in: text).isEmpty
    }

    static func isRecommendation(_ text: String) -> Bool {
        !InformationText.matches(recommendedArticles, in: text).isEmpty
    }

    static func isArchiveImprint(_ text: String) -> Bool {
        !InformationText.matches(archiveImprint, in: text.precomposedStringWithCompatibilityMapping).isEmpty
    }

    static func parse(front: PaperFrontMatter?, metadata: PaperPDFMetadata?, sidebar: [PaperText],
                      margins: [PaperMargin], sections: [PaperSection], articleIndices: [Int], firstPageSize: CGSize?)
        -> [PaperPublicationFact] {
        var result: [PaperPublicationFact] = []
        var indices: [String: Int] = [:]
        var dois: [String: DOIClaim] = [:]
        var conflictingCoverDOIs = false
        func addDOI(_ text: String, evidence: PaperEvidence, as kind: DOISource) {
            for value in InformationText.normalizedDOIs(text) {
                dois[value, default: DOIClaim()].sources.insert(kind)
                dois[value, default: DOIClaim()].evidence.appendOccurrence(evidence)
            }
        }
        func add(_ kind: Kind, _ value: String, _ evidence: PaperEvidence) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            let key = kind.rawValue + "/" + InformationText.identity(value)
            if let index = indices[key] {
                result[index].evidence.appendOccurrence(evidence)
            } else {
                indices[key] = result.count
                result.append(PaperPublicationFact(kind: kind, value: value, evidence: [evidence]))
            }
        }
        func readImprint(_ source: PaperText, pattern: NSRegularExpression, fields: [(Int, Kind)],
                         locator: Int? = nil) {
            let text = source.text.precomposedStringWithCompatibilityMapping
            guard let match = InformationText.matches(pattern, in: text).first else { return }
            let evidence = PaperEvidence(source)
            for (group, kind) in fields {
                if let value = InformationText.capture(match, group, in: text) {
                    let normalized = kind == .journal
                        ? value.replacingOccurrences(of: #"\s*:\s*"#, with: "：", options: .regularExpression)
                        : value
                    add(kind, normalized, evidence)
                }
            }
            if let locator, let value = InformationText.capture(match, locator, in: text) {
                add(value.first?.isLetter == true ? .articleNumber : .pages, value, evidence)
            }
        }
        func readConference(_ source: PaperText) {
            let text = source.text.precomposedStringWithCompatibilityMapping
            if !InformationText.matches(conferenceImprint, in: text).isEmpty {
                readImprint(source, pattern: conferenceImprint, fields: [(1, .conference), (2, .year)])
            } else if let match = InformationText.matches(namedConference, in: text).first,
                      match.range.location == 0 || text.hasPrefix("©") {
                readImprint(source, pattern: namedConference, fields: [(1, .conference), (2, .year)])
            }
        }
        func readMasthead(_ source: PaperText) {
            readImprint(source, pattern: volumeYearPages, fields: [(1, .journal), (2, .volume), (3, .year), (4, .pages)])
            readImprint(source, pattern: commaSeparatedImprint,
                        fields: [(1, .journal), (2, .volume), (3, .issue), (4, .pages), (5, .year)])
            let text = source.text.precomposedStringWithCompatibilityMapping
            if let name = InformationText.captures(bilingualVolumeIssue, in: text, group: 3).first {
                add(.journal, name.filter { !$0.isWhitespace }, PaperEvidence(source))
                readImprint(source, pattern: bilingualVolumeIssue, fields: [(1, .volume), (2, .issue)])
            }
        }
        func readFooter(_ source: PaperText) {
            readConference(source)
            let text = source.text.precomposedStringWithCompatibilityMapping
            guard !InformationText.normalizedDOIs(text).isEmpty else { return }
            readImprint(source, pattern: footerCitation,
                        fields: [(1, .journal), (2, .year), (3, .volume), (4, .issue)], locator: 5)
            if !InformationText.matches(footerArticleNumber, in: text).isEmpty {
                readImprint(source, pattern: footerArticleNumber,
                            fields: [(1, .journal), (2, .volume), (3, .issue), (4, .articleNumber)])
                if let year = InformationText.captures(citationYear, in: text, group: 1).first {
                    add(.year, year, PaperEvidence(source))
                }
            }
        }
        func read(_ source: PaperText, isCitation: Bool = false) {
            let raw = source.text
            let evidence = PaperEvidence(source)
            let meeting = InformationText.captures(proceedingsName, in: raw, group: 1).first
            if let meeting {
                let name = meeting.replacingOccurrences(of: #"(\d)\s+(st|nd|rd|th)\b"#, with: "$1$2",
                                                       options: .regularExpression)
                add(.conference, name, evidence)
            }
            for (kind, pattern) in rules where kind != .conference || meeting == nil {
                for value in InformationText.captures(pattern, in: raw, group: 1) { add(kind, value, evidence) }
            }
            if let venue = InformationText.captures(publicationLine, in: raw, group: 1).first,
               !InformationText.matches(venueCue, in: venue).isEmpty {
                add(.conference, venue, evidence)
            } else if let venue = InformationText.captures(publicationLine, in: raw, group: 1).first,
                      venue.range(of: #"\bjournal\b|期刊|学报"#, options: [.regularExpression, .caseInsensitive]) != nil {
                add(.journal, venue, evidence)
            }
            if isCitation, let match = InformationText.matches(compactCitation, in: raw).first {
                for (group, kind) in [(1, Kind.journal), (2, .volume), (3, .issue)] {
                    if let value = InformationText.capture(match, group, in: raw) { add(kind, value, evidence) }
                }
                if let locator = InformationText.capture(match, 4, in: raw) {
                    add(locator.first?.isLetter == true ? .articleNumber : .pages, locator, evidence)
                }
            }
            if let match = InformationText.matches(proceedingsVolume, in: raw).first {
                for (group, kind) in [(1, Kind.volume), (2, .pages), (3, .year)] {
                    if let value = InformationText.capture(match, group, in: raw) { add(kind, value, evidence) }
                }
            }
            if isCitation { addDOI(raw, evidence: evidence, as: .citation) }
            if isCitation || raw.lowercased().hasPrefix("proceedings of ")
                || !InformationText.matches(publicationLine, in: raw).isEmpty {
                let years = InformationText.captures(InformationText.year, in: raw)
                if Set(years).count == 1, let year = years.first { add(.year, year, evidence) }
            }
        }

        if let doi = front?.doi { addDOI(doi.text, evidence: PaperEvidence(doi), as: .frontMatter) }
        if let publication = front?.publication {
            read(publication)
            readFooter(publication)
        }
        for value in sidebar where value.regions.first?.pageIndex == 0 {
            let key = value.text.lowercased()
            if key.hasPrefix("citation:") || key.hasPrefix("citation：") {
                read(value, isCitation: true)
            } else if key.hasPrefix("published:") || key.hasPrefix("published：") {
                read(value)
            }
        }
        if let height = firstPageSize?.height {
            let headerLimit = min(height * 0.13, front?.title?.regions.first?.bounds.minY ?? height * 0.08)
            let articleSections = sections.enumerated().filter { articleIndices[$0.offset] == 0 }.map(\.element)
            let frontBlocks = articleSections.filter { $0.kind != .references }.flatMap { section in
                (section.blocks ?? []).filter { $0.region.pageIndex == 0 && $0.block.kind == .paragraph }
            }
            let hasCover = frontBlocks.contains { block in
                isOnlineCover(block.block.text ?? "")
            }
            let recommendationsY = hasCover ? frontBlocks.filter {
                isRecommendation($0.block.text ?? "")
            }.map { $0.region.bounds.minY }.min() : nil
            if let recommendationsY {
                let own = frontBlocks.filter { $0.region.bounds.midY < recommendationsY }
                let ids = Set(own.flatMap { InformationText.normalizedDOIs($0.block.text ?? "") })
                conflictingCoverDOIs = ids.count > 1
                let nextPage: [PaperArticleBlock] = articleSections.flatMap { section -> [PaperArticleBlock] in
                    guard section.kind != .references else { return [] }
                    return (section.blocks ?? []).filter { $0.region.pageIndex == 1 && $0.region.bounds.midY < height * 0.30 }
                }
                // OCR may merge indexing badges and a masthead into the same block.
                // Only take a standalone journal line corroborated above the article on page two.
                for block in own where block.region.bounds.minY < height * 0.10 {
                    for line in block.block.sourceLines ?? [] {
                        guard !InformationText.matches(journalName, in: line.text).isEmpty,
                              let repeated = nextPage.first(where: {
                                  $0.region.bounds.midY < height * 0.13 && $0.block.text?.contains(line.text) == true
                              }) else { continue }
                        let region = PaperRegion(pageIndex: 0, bounds: line.bounds)
                        let proof = PaperText(text: line.text, regions: [region] + repeated.regions)
                        add(.journal, line.text, PaperEvidence(proof))
                    }
                }
                // The second-page title can be a heading, outside the paragraph stream.
                var candidates = nextPage.compactMap { block in
                    block.block.text.map { PaperText(text: $0, regions: block.regions) }
                }
                for section in articleSections where section.kind != .references {
                    if let heading = section.heading, let first = heading.regions.first,
                       first.pageIndex == 1, first.bounds.midY < height * 0.30 {
                        candidates.append(heading)
                    }
                }
                if ids.count == 1, let cover = coverDOI(in: own, nextPage: candidates, frontTitle: front?.title) {
                    addDOI(cover.text, evidence: PaperEvidence(cover), as: .citation)
                }
            }
            let firstVolume = frontBlocks.first { block in
                block.region.bounds.minY < height * 0.20
                    && !InformationText.matches(volumeAndIssue, in: block.block.text ?? "").isEmpty
            }
            if let subject = metadata?.subject?.trimmingCharacters(in: .whitespacesAndNewlines),
               !InformationText.matches(journalName, in: subject).isEmpty, let firstVolume {
                add(.journal, subject, PaperEvidence(source: .pdfInfo, text: subject))
                add(.journal, subject, PaperEvidence(PaperText(text: firstVolume.block.text ?? "", regions: firstVolume.regions)))
            }
            for section in articleSections {
                let firstPage = (section.blocks ?? []).filter { $0.region.pageIndex == 0 && $0.block.kind == .paragraph }
                if section.kind == .references {
                    // In a short paper the page footer may fall in the references section.
                    // Require this article's title or DOI in the footer before reading its citation.
                    for block in firstPage where block.region.bounds.minY > height * 0.88 {
                        guard let text = block.block.text else { continue }
                        let title = InformationText.identity(front?.title?.text ?? "")
                        let matchesTitle = title.count >= 12 && InformationText.identity(text).contains(title)
                        let doi = front?.doi.flatMap { InformationText.normalizedDOI($0.text) }
                        if matchesTitle || doi.map({ InformationText.normalizedDOIs(text).contains($0) }) == true {
                            readFooter(PaperText(text: text, regions: block.regions))
                        }
                    }
                    continue
                }
                if hasCover {
                    for block in section.blocks ?? [] where block.region.pageIndex == 1 && block.region.bounds.midY < height * 0.13 {
                        guard let text = block.block.text else { continue }
                        readMasthead(PaperText(text: text, regions: block.regions))
                    }
                }
                var previousWasCitation = false
                for (offset, block) in firstPage.enumerated() {
                    guard let text = block.block.text else { continue }
                    let value = PaperText(text: text, regions: block.regions)
                    // Recommendations on a publisher cover describe other articles.
                    if let recommendationsY, block.region.bounds.midY >= recommendationsY { continue }
                    if hasCover && block.region.bounds.minY < height * 0.10 {
                        readImprint(value, pattern: translatedMasthead, fields: [(1, .journal)])
                    }
                    if block.region.bounds.midY < headerLimit {
                        readMasthead(value)
                        if let other = firstVolume, abs(other.region.bounds.midY - block.region.bounds.midY) < 5,
                           !InformationText.matches(journalName, in: text).isEmpty {
                            add(.journal, text, PaperEvidence(PaperText(text: text + " " + (other.block.text ?? ""),
                                                                    regions: value.regions + other.regions)))
                        }
                        readImprint(value, pattern: chineseImprint,
                                    fields: [(1, .journal), (2, .year), (3, .volume), (4, .issue)], locator: 5)
                        readImprint(value, pattern: bilingualImprint,
                                    fields: [(1, .journal), (2, .volume), (3, .issue), (4, .pages), (5, .year)])
                        readImprint(value, pattern: translatedImprint,
                                    fields: [(1, .journal), (2, .volume), (3, .issue), (4, .pages), (5, .year)])
                    } else if block.region.bounds.minY > height * 0.88 {
                        readFooter(value)
                    }
                    if section.kind == nil, block.region.bounds.midY < height * 0.60 {
                        readImprint(value, pattern: archiveImprint,
                                    fields: [(1, .journal), (2, .volume), (3, .issue), (4, .year), (5, .pages)])
                    }
                    let isCitation = !InformationText.matches(citationCue, in: text).isEmpty
                    if isCitation || (previousWasCitation && !InformationText.matches(citationContinuation, in: text).isEmpty) {
                        read(value, isCitation: true)
                    } else if block.region.bounds.midY < headerLimit && text.count < 210
                        && InformationText.matches(onlineCover, in: text).isEmpty
                        && !InformationText.matches(doiCue, in: text).isEmpty {
                        addDOI(text, evidence: PaperEvidence(value), as: .header)
                    } else if section.kind == nil && !InformationText.matches(firstPageCue, in: text).isEmpty {
                        if block.region.bounds.midY < headerLimit,
                           !InformationText.matches(unfinishedProceedings, in: text).isEmpty {
                            if let next = firstPage.dropFirst(offset + 1).first,
                               let continuation = joinedHeader(block, next, below: headerLimit) { read(continuation) }
                        } else {
                            read(value)
                        }
                    }
                    previousWasCitation = isCitation
                }
            }
        }

        // A running line is stronger evidence when its DOI recurs across pages. A DOI printed
        // inside an abstract or near a figure does not get this document-level corroboration.
        let identifiers = margins.filter { ($0.kind == .header || $0.kind == .footer)
            && !InformationText.normalizedDOIs($0.text).isEmpty }
        var pagesPerDOI: [String: Set<Int>] = [:]
        for margin in identifiers {
            for doi in InformationText.normalizedDOIs(margin.text) {
                pagesPerDOI[doi, default: []].insert(margin.region.pageIndex)
            }
        }
        for margin in identifiers {
            let evidence = PaperEvidence(PaperText(text: margin.text, regions: [margin.region]))
            for doi in InformationText.normalizedDOIs(margin.text) {
                let pages = pagesPerDOI[doi] ?? []
                if pages.contains(0), pages.count >= 2 {
                    addDOI(doi, evidence: evidence, as: .runningMatter)
                } else if margin.region.pageIndex == 0 && !InformationText.matches(doiCue, in: margin.text).isEmpty {
                    addDOI(doi, evidence: evidence, as: .header)
                }
            }
        }
        for margin in margins where margin.kind == .header && margin.region.pageIndex == 0 {
            let value = PaperText(text: margin.text, regions: [margin.region])
            readMasthead(value)
            readConference(value)
            if !InformationText.matches(firstPageCue, in: margin.text).isEmpty { read(value) }
        }
        for margin in margins where margin.kind == .footer && margin.region.pageIndex == 0 {
            readFooter(PaperText(text: margin.text, regions: [margin.region]))
        }
        if let metadata {
            let fields = metadata.xmp.map { PublicationXMP.extract($0) } ?? []
            for (kind, value) in fields {
                let evidence = PaperEvidence(source: .xmp, text: value)
                if kind == .doi {
                    addDOI(value, evidence: evidence, as: .embedded)
                } else {
                    add(kind, value, evidence)
                }
            }
            if let raw = metadata.doi, let doi = InformationText.normalizedDOI(raw),
               !fields.contains(where: { $0.0 == .doi && $0.1 == doi }) {
                addDOI(doi, evidence: PaperEvidence(source: .pdfInfo, text: raw), as: .embedded)
            }
        }

        if !conflictingCoverDOIs, let highest = dois.values.map(\.priority).max() {
            let selected = dois.filter { $0.value.priority == highest }
            if selected.count == 1, let (doi, claim) = selected.first {
                for evidence in claim.evidence { add(.doi, doi, evidence) }
            }
        }
        return result
    }

    private static func coverDOI(in blocks: [PaperArticleBlock], nextPage: [PaperText], frontTitle: PaperText?) -> PaperText? {
        let links = blocks.filter { isOnlineCover($0.block.text ?? "") }
        guard links.count == 1, let link = links.first, let text = link.block.text,
              let url = InformationText.captures(InformationText.url, in: text).first, text.hasSuffix(url),
              let components = URLComponents(string: url), components.query == nil, components.fragment == nil,
              let doi = InformationText.normalizedDOI(url), components.path.lowercased() == "/" + doi else { return nil }
        let byline = blocks.filter({ $0.region.bounds.maxY <= link.region.bounds.minY })
                .max(by: { $0.region.bounds.maxY < $1.region.bounds.maxY })
        // A recognized cover title has already been lifted out of the paragraph stream.
        let compact = byline?.block.text?.filter { !$0.isWhitespace } ?? ""
        for block in nextPage {
            guard let name = InformationText.captures(coverTitleLine, in: block.text, group: 1).first else { continue }
            let expected = name.filter { !$0.isWhitespace }
            if let frontTitle, frontTitle.text.filter({ !$0.isWhitespace }) == expected,
               frontTitle.regions.contains(where: { $0.pageIndex == 0 && $0.bounds.maxY <= link.region.bounds.minY }) {
                return PaperText(text: text, regions: link.regions + frontTitle.regions + block.regions)
            }
            if let byline, compact.hasPrefix(expected) {
                return PaperText(text: text, regions: link.regions + byline.regions + block.regions)
            }
        }
        return nil
    }

    private static func joinedHeader(_ first: PaperArticleBlock, _ second: PaperArticleBlock,
                                     below limit: CGFloat) -> PaperText? {
        let bounds = first.region.bounds
        let next = second.region.bounds
        let gap = next.minY - bounds.maxY
        guard let start = first.block.text, let end = second.block.text, next.midY < limit,
              next.minX < bounds.maxX, next.maxX > bounds.minX, gap >= -2, gap <= bounds.height * 1.5 else { return nil }
        return PaperText(text: start + " " + end, regions: first.regions + second.regions)
    }

    private enum DOISource: Int {
        case embedded = 1, frontMatter, header, citation, runningMatter
    }

    private struct DOIClaim {
        var sources: Set<DOISource> = []
        var evidence: [PaperEvidence] = []

        var priority: Int {
            (sources.map(\.rawValue).max() ?? 0) * 10 + sources.count
        }
    }
}

private final class PublicationXMP: NSObject, XMLParserDelegate {
    private static let recognized: [String: PaperPublicationFact.Kind] = [
        "publicationname": .journal, "issn": .issn, "eissn": .issn, "isbn": .isbn,
        "doi": .doi, "volume": .volume, "number": .issue, "pagerange": .pages,
        "publicationdate": .published, "articleversion": .version
    ]
    private var fields: [(PaperPublicationFact.Kind, String)] = []
    private var active: (name: String, value: String)?

    static func extract(_ xmp: String) -> [(PaperPublicationFact.Kind, String)] {
        let parser = XMLParser(data: Data(xmp.utf8))
        let reader = Self()
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return [] }
        return reader.fields
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        for name in attributeDict.keys.sorted() {
            if let value = attributeDict[name] { add(name, value) }
        }
        if active == nil, kind(for: elementName) != nil { active = (elementName, "") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        active?.value.append(string)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if let field = active, field.name == elementName {
            add(field.name, field.value)
            active = nil
        }
    }

    private func kind(for name: String) -> PaperPublicationFact.Kind? {
        let parts = name.lowercased().split(separator: ":")
        guard parts.count == 2, ["prism", "crossref"].contains(parts[0]) else { return nil }
        return Self.recognized[String(parts[1])]
    }

    private func add(_ name: String, _ value: String) {
        guard let kind = kind(for: name) else { return }
        let normalized = kind == .doi ? InformationText.normalizedDOI(value) : value.trimmingCharacters(in: .whitespaces)
        if let normalized, !normalized.isEmpty { fields.append((kind, normalized)) }
    }
}
