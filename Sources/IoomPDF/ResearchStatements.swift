import Foundation

enum ResearchStatements {
    private typealias Kind = PaperDisclosure.Kind
    private typealias ResourceKind = PaperResource.Kind
    private static let label = InformationText.pattern(
        #"^(?:[*∗†‡§]\s*)?([^:：]{2,75})\s*[:：]\s*(.*)$"#
    )
    private static let fundingLead = InformationText.pattern(
        #"^(?:(?:This (?:work|research|study) (?:was|is|has been) (?:partly |partially )?(?:supported|funded)\b)|(?:本研究|本工作)?(?:由|获得|获).{0,60}(?:基金|资助))"#
    )
    private static let noFunding = InformationText.pattern(
        #"\b(?:no (?:external |specific |financial )?(?:funding|financial support)|no specific grant|(?:did not receive|received no)\s+(?:any )?(?:specific |external |financial )?(?:funding|grant|financial support)|not funded)\b|无(?:外部|专项|经费)?资助|未获得.{0,10}资助"#
    )
    private static let noCompeting = InformationText.pattern(
        #"\b(?:no (?:competing interests|conflicts? of interest)|nothing to disclose)\b|无(?:任何)?利益冲突"#
    )
    private static let noAI = InformationText.pattern(
        #"\b(?:no (?:generative )?AI(?: tools)? (?:was|were) used|did not use (?:any )?(?:generative )?AI)\b|未使用(?:生成式)?人工智能"#
    )
    private static let copyright = InformationText.pattern(#"^(?:©|Copyright\b|版权所有)"#)
    private static let license = InformationText.pattern(
        #"\b(?:licensed under|creative commons|CC(?:[-\s]BY|0)|creativecommons\.org/licenses)\b|知识共享许可"#
    )
    private static let registrations = InformationText.pattern(
        #"\b(?:NCT\d{8}|ISRCTN\d{8}|ChiCTR[0-9A-Za-z-]{6,}|ACTRN\d{10,})\b"#
    )
    private static let accession = InformationText.pattern(
        #"\b(?:GSE\d{4,}|GDS\d{4,}|PRJ(?:NA|EB|DB)\d{4,}|SRP\d{4,}|PXD\d{4,})\b"#
    )
    private static let resourceCue = InformationText.pattern(
        #"\b(?:dataset|data set|source code|software|code repository|protocol|supplementary materials?)\b|数据集|源代码|补充材料"#
    )
    private static let numberedGrant = InformationText.pattern(
        #"\b(?:supported|funded)\s+(?:in part\s+)?by\s+(?:the\s+)?([^:;]{3,110}?)\s+(?:\([^\s()]+\)\s+)?(?:(?:under\s+)?(?:grants?\s+(?:no\.?\s*)?|award\s+))?((?:[a-z]\d{2}\s+[a-z]{2}\d{5,8}|[a-z]{2,4}\s+\d{6,9}|[a-z]{2,4}\d{4,9}))(?=[:;,. ]|$)"#
    )
    private static let sentences = InformationText.pattern(#"(?<=[!?。！？])\s*|(?<!\bno\.)(?<!\bnos\.)(?<=\.)\s+(?=[A-Z])"#)

    private static let chineseFundingLabel = InformationText.pattern(#"(?:基金项目|资助项目|经费来源)\s*[:：]\s*"#)
    private static let fundingBody = InformationText.pattern(
        #"(?:基金|资助|(?:重大|重点|合作)项目|计划|科技厅|科技局|教育厅|\b(?:foundation|fund|council|institute|agency|academy|cent(?:er|re)|program|grant)s?\b)"#
    )
    private static let approvalLabel = InformationText.pattern(
        #"^(?:批准号|项目编号|基金编号|资助编号|课题编号|编号|(?:[A-Z]{2,5}\s+)?grants?(?:\s+(?:agreements?|nos?\.?|numbers?))?)\s*[:：#]?\s*"#
    )
    private static let listSeparator = InformationText.pattern(#"\s*(?:[,，、]\s*(?:and\s+)?|\s+and\s+)\s*"#)
    private static let parenthetical = InformationText.pattern(#"([^()]+)\(([^()]+)\)"#)
    private static let supportVerb = #"(?:(?:partly|partially)\s+)?(?:supported|funded)\s+(?:in part\s+)?by\s+"#
    private static let englishSupport = InformationText.pattern(
        #"\b(?:This (?:work|research|study|meeting|project) (?:was|is|has been)|The authors (?:were|are|have been))\s+"# + supportVerb
    )
    private static let supportBy = InformationText.pattern(#"\b"# + supportVerb)
    private static let fundingHeading = InformationText.pattern(#"^(?:Acknowledg(?:e)?ments?|Financial support|Funding)\b[.:]?\s*"#)
    private static let chineseSupport = InformationText.pattern(
        #"(?:^|[.;。；]\s*)(?:\d{1,2}\)\s*)?([^.;。；]{2,360}?\)\s*(?:共同\s*)?资助(?:项目)?)(?=[.;。；]|$)"#
    )
    private static let grantsFrom = InformationText.pattern(
        #"\bby\s+(?:the\s+)?([a-z0-9/-]+(?:\s*(?:,\s*(?:and\s+)?|\s+and\s+)[a-z0-9/-]+)*)\s+grants?\s+from\s+(?:the\s+)?([^,;.()]+)"#
    )
    private static let awardSeparators = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ",;、。"))
    private static let sponsorAcronym = InformationText.pattern(#"^(?-i:[A-Z]{2,12})$"#)
    private static let funderLead = InformationText.pattern(#"^(?:(?:and|by|the)\b\s*|which\s+(?:is|was)\s+(?:funded|supported)\s+by\s+|以及由|以及|及|与|和|并由)+"#)
    private static let funderDelimiter = InformationText.pattern(#"[;；。、]|,\s+(?:and|by)\s+|(?<=\d)\s+and\s+"#)
    private static let awardContinuation = InformationText.pattern(#"^\s*\(([a-z0-9/-]+)\)\s*(?=[.,;]|$)"#)
    private static let fullIdentifier = InformationText.pattern(#"^(?:(?-i:[A-Z]{1,5}|[A-Z]\d{1,2})\s+(?=[a-z]*\d))?[a-z0-9]+(?:[-/][a-z0-9]+)*$"#)
    private static let nationalScienceFoundation = InformationText.pattern(
        #"国家自然科学基金|\bNational Natural Science Foundation of China\b"#
    )
    private static let nationalAIProgram = InformationText.pattern(
        #"科技创新\s*2030.{0,45}人工智能.{0,25}重大项目|\b2030 National Key AI Program of China\b"#
    )

    static func parse(sections: [PaperSection], articleIndices: [Int], front: PaperFrontMatter?,
                      sidebar: [PaperText], footnotes: [PaperText], funding: [PaperFunding], bibliography: [PaperBibliographicEntry])
        -> (disclosures: [PaperDisclosure], resources: [PaperResource], grants: [PaperGrant]) {
        var disclosures: [PaperDisclosure] = []
        var disclosureKeys: [String: Int] = [:]
        var resources: [PaperResource] = []
        var resourceKeys: [String: Int] = [:]
        var grants: [PaperGrant] = []
        var grantKeys: [String: Int] = [:]

        func add(_ kind: Kind, text: String, source: PaperText, article: Int) {
            var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == .funding, let match = InformationText.matches(label, in: text).first,
               let prefix = InformationText.capture(match, 1, in: text), PaperSectionKind.fromHeading(prefix) == .funding,
               let remainder = InformationText.capture(match, 2, in: text) {
                text = remainder
            }
            guard !text.isEmpty else { return }
            let status = Self.status(for: kind, text: text)
            let evidence = PaperEvidence(source)
            let key = "\(article)/\(kind.rawValue)/\(InformationText.identity(text))"
            if let index = disclosureKeys[key] {
                disclosures[index].evidence.appendOccurrence(evidence)
            } else {
                disclosureKeys[key] = disclosures.count
                disclosures.append(PaperDisclosure(articleIndex: article, kind: kind, status: status,
                                                   text: text, evidence: [evidence]))
            }
            if kind == .funding, status == .declared {
                for award in Self.awards(in: text) {
                    guard let funder = award.source else { continue }
                    for identifier in award.identifiers ?? [] {
                        let key = "\(article)/\(Self.funderKey(funder))/\(identifier.uppercased())"
                        if let index = grantKeys[key] {
                            grants[index].evidence.appendOccurrence(evidence)
                        } else {
                            grantKeys[key] = grants.count
                            grants.append(PaperGrant(articleIndex: article, funder: funder, identifier: identifier,
                                                     evidence: [evidence]))
                        }
                    }
                }
            }
        }
        func addResource(_ kind: ResourceKind, identifier: String, source: PaperText, article: Int) {
            let key = "\(article)/\(kind.rawValue)/\(identifier)"
            let evidence = PaperEvidence(source)
            if let index = resourceKeys[key] {
                resources[index].evidence.appendOccurrence(evidence)
            } else {
                resourceKeys[key] = resources.count
                resources.append(PaperResource(articleIndex: article, kind: kind, identifier: identifier,
                                               evidence: [evidence]))
            }
        }
        func read(_ value: PaperText, section: PaperSectionKind?, article: Int, publisherText: Bool = false) {
            let raw = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var text = raw
            var kind = disclosureKind(for: section)
            if (kind == nil || kind == .funding || kind == .acknowledgements),
               let statement = fundingStatement(in: raw) {
                if kind == .acknowledgements {
                    add(.funding, text: statement, source: value, article: article)
                } else {
                    kind = .funding
                    text = statement
                }
            } else if let match = InformationText.matches(label, in: raw).first,
               let prefix = InformationText.capture(match, 1, in: raw),
               let labelKind = disclosureKind(for: PaperSectionKind.fromHeading(prefix)),
               let remainder = InformationText.capture(match, 2, in: raw) {
                kind = labelKind
                text = remainder
            } else if !InformationText.matches(noFunding, in: raw).isEmpty && kind == nil {
                kind = .funding
            } else if !InformationText.matches(fundingLead, in: raw).isEmpty && kind == nil {
                kind = .funding
            }
            if let kind { add(kind, text: text, source: value, article: article) }
            if publisherText {
                if !InformationText.matches(copyright, in: raw).isEmpty {
                    add(.copyright, text: raw, source: value, article: article)
                }
                if !InformationText.matches(license, in: raw).isEmpty {
                    add(.license, text: raw, source: value, article: article)
                }
            }

            for id in InformationText.captures(registrations, in: raw) {
                addResource(.registration, identifier: id.uppercased(), source: value, article: article)
            }
            for id in InformationText.captures(accession, in: raw) {
                addResource(.data, identifier: id.uppercased(), source: value, article: article)
            }
            let linkedResource = resourceKind(for: kind, section: section)
            guard linkedResource != nil || !InformationText.matches(resourceCue, in: raw).isEmpty else { return }
            var represented = Set<String>()
            for link in InformationText.captures(InformationText.url, in: raw) {
                let clean = InformationText.trimLink(link)
                let identifier = Self.resourceIdentifier(clean)
                let kind = Self.hostKind(clean) ?? linkedResource ?? .unspecified
                represented.insert(identifier)
                addResource(kind, identifier: identifier, source: value, article: article)
            }
            for token in InformationText.captures(InformationText.doi, in: raw) {
                guard let identifier = InformationText.normalizedDOI(token), !represented.contains(identifier) else {
                    continue
                }
                addResource(linkedResource ?? .unspecified, identifier: identifier, source: value, article: article)
            }
        }

        var articleStarts: [(Int, PaperRegion)] = []
        for (sectionIndex, section) in sections.enumerated() {
            let article = articleIndices[sectionIndex]
            if section.startsArticle == true, let region = section.heading?.regions.first {
                articleStarts.append((article, region))
            }
            guard section.kind != .references else { continue }
            let blocks = section.blocks ?? []
            var skipThrough = -1
            for (index, item) in blocks.enumerated() where index > skipThrough && item.block.kind == .paragraph {
                guard var raw = item.block.text else { continue }
                var regions = item.regions
                if hasOpenAward(in: raw) && raw.unicodeScalars.contains(where: \.isHanIdeograph)
                    && !InformationText.matches(fundingBody, in: raw).isEmpty {
                    var bounds = item.region.bounds
                    for (nextIndex, next) in blocks.enumerated().dropFirst(index + 1).prefix(3) {
                        guard hasOpenAward(in: raw), next.block.kind == .paragraph, let continuation = next.block.text,
                              next.region.pageIndex == item.region.pageIndex,
                              abs(bounds.minX - next.region.bounds.minX) < 16,
                              (-2...max(10, bounds.height)).contains(next.region.bounds.minY - bounds.maxY),
                              continuation.range(of: #"^\s*[A-Z0-9]"#, options: .regularExpression) != nil
                        else { break }
                        raw += raw.hasSuffix("-") ? continuation : " " + continuation
                        regions += next.regions
                        bounds = next.region.bounds
                        skipThrough = nextIndex
                    }
                }
                let value = PaperText(text: raw, regions: regions)
                read(value, section: section.kind, article: article)
                if section.kind == .acknowledgements, index + 1 < blocks.count,
                   let statement = acknowledgedFunding(in: value, next: blocks[index + 1]) {
                    add(.funding, text: statement.text, source: statement, article: article)
                }
            }
        }
        func scope(_ source: PaperText) -> Int {
            guard let region = source.regions.first else { return 0 }
            return articleStarts.last(where: { _, start in
                start.pageIndex < region.pageIndex
                    || (start.pageIndex == region.pageIndex && start.bounds.minY <= region.bounds.minY)
            })?.0 ?? 0
        }
        if let publication = front?.publication { read(publication, section: nil, article: 0, publisherText: true) }
        for value in sidebar { read(value, section: nil, article: scope(value), publisherText: true) }
        for value in footnotes { read(value, section: nil, article: scope(value)) }
        for record in funding {
            let raw = record.statement.text
            var start = raw.startIndex
            let boundaries = InformationText.matches(sentences, in: raw).compactMap { Range($0.range, in: raw) }
            for cut in boundaries.map(\.lowerBound) + [raw.endIndex] {
                let text = String(raw[start..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
                start = cut
                guard !text.isEmpty else { continue }
                if !InformationText.matches(fundingLead, in: text).isEmpty
                    || !InformationText.matches(noFunding, in: text).isEmpty
                    || (text.range(of: #"\b(?:was|were) (?:supported|funded) by\b|资助"#,
                                   options: [.regularExpression, .caseInsensitive]) != nil) {
                    add(.funding, text: text, source: record.statement, article: scope(record.statement))
                }
            }
        }
        for entry in bibliography where entry.doiConflict != true {
            guard let doi = entry.doi else { continue }
            let matches = resources.indices.filter { index in
                resources[index].articleIndex == entry.articleIndex && resources[index].identifier == doi
            }
            for index in matches {
                for occurrence in entry.occurrences {
                    resources[index].evidence.appendOccurrence(PaperEvidence(occurrence.text))
                }
            }
        }
        return (disclosures, resources, corroboratedGrants(grants))
    }

    private static func fundingStatement(in raw: String) -> String? {
        let text = raw.precomposedStringWithCompatibilityMapping
        if let label = InformationText.matches(chineseFundingLabel, in: text).first,
           let range = Range(label.range, in: text) {
            let statement = String(text[range.upperBound...])
            if range.lowerBound == text.startIndex || !parenthesizedAwards(in: statement).isEmpty { return statement }
        }
        // A bilingual footnote can finish the translated paragraph before the English disclosure.
        if let heading = InformationText.matches(fundingHeading, in: text).first,
           let range = Range(heading.range, in: text) {
            let body = String(text[range.upperBound...])
            if !InformationText.matches(supportBy, in: body).isEmpty { return body }
        }
        if let lead = InformationText.matches(englishSupport, in: text).first,
           let range = Range(lead.range, in: text),
           (range.lowerBound == text.startIndex || text[..<range.lowerBound].unicodeScalars.contains(where: \.isHanIdeograph)) {
            return String(text[range.lowerBound...])
        }
        if text.contains("资助"), let clause = InformationText.captures(chineseSupport, in: text, group: 1).first,
           !parenthesizedAwards(in: clause).isEmpty {
            return clause
        }
        return nil
    }

    private static func acknowledgedFunding(in value: PaperText, next: PaperArticleBlock) -> PaperText? {
        guard let lead = InformationText.matches(englishSupport, in: value.text).last,
              let range = Range(lead.range, in: value.text),
              let end = value.regions.last, next.region.pageIndex == end.pageIndex,
              next.block.kind == .paragraph, let continuation = next.block.text,
              let identifier = InformationText.captures(awardContinuation, in: continuation, group: 1).first,
              isGrantIdentifier(identifier) else { return nil }
        let nearby = abs(end.bounds.minX - next.region.bounds.minX) < 16
            && (-2...max(12, end.bounds.height * 0.5)).contains(next.region.bounds.minY - end.bounds.maxY)
        let nextColumn = next.region.bounds.minX > end.bounds.minX + 100
            && next.region.bounds.minY < end.bounds.minY - 20
        let funder = value.text[range.upperBound...]
        guard (nearby || nextColumn), !funder.contains(where: { ".!?)".contains($0) }),
              !InformationText.matches(fundingBody, in: String(funder)).isEmpty else { return nil }
        let remainder = InformationText.matches(sentences, in: continuation).first
            .flatMap { Range($0.range, in: continuation)?.lowerBound } ?? continuation.endIndex
        let statement = String(value.text[range.lowerBound...]) + " " + continuation[..<remainder]
        return PaperText(text: statement, regions: value.regions + next.regions)
    }

    private static func hasOpenAward(in raw: String) -> Bool {
        let text = raw.precomposedStringWithCompatibilityMapping
        guard let opening = text.lastIndex(of: "(") else { return false }
        let content = text[text.index(after: opening)...]
        return !content.contains(")") && (content.isEmpty || content.utf8.contains(where: { (48...57).contains($0) })
            || content.contains("号"))
    }

    private static func funderKey(_ funder: String) -> String {
        if !InformationText.matches(nationalScienceFoundation, in: funder).isEmpty { return "NSFC" }
        if !InformationText.matches(nationalAIProgram, in: funder).isEmpty { return "China National Key AI Program 2030" }
        return InformationText.identity(funder)
    }

    // The project-code suffix is numeric. Use a second printed rendering from the same
    // bilingual disclosure before resolving a single O/0 ambiguity in that suffix.
    private static let aiProgramCode = InformationText.pattern(#"^(20[0-9]{2}ZD)([0-9O]{7})$"#)
    private static func corroboratedGrants(_ grants: [PaperGrant]) -> [PaperGrant] {
        let candidates = grants.indices.filter {
            !InformationText.matches(nationalAIProgram, in: grants[$0].funder).isEmpty
        }
        var alternatives: [Int: [Int]] = [:]
        for index in candidates {
            let grant = grants[index]
            let identifier = grant.identifier.uppercased()
            guard let match = InformationText.matches(aiProgramCode, in: identifier).first,
                  let prefix = InformationText.capture(match, 1, in: identifier),
                  let suffix = InformationText.capture(match, 2, in: identifier),
                  suffix.filter({ $0 == "O" }).count == 1 else { continue }
            let expected = prefix + suffix.replacingOccurrences(of: "O", with: "0")
            let han = grant.funder.unicodeScalars.contains(where: \.isHanIdeograph)
            let pages = Set(grant.evidence.flatMap(\.regions).map(\.pageIndex))
            guard let other = candidates.first(where: { offset in
                let alternate = grants[offset]
                return alternate.articleIndex == grant.articleIndex
                    && alternate.identifier.uppercased() == expected
                    && alternate.funder.unicodeScalars.contains(where: \.isHanIdeograph) != han
                    && alternate.evidence.flatMap(\.regions).contains { pages.contains($0.pageIndex) }
            }) else { continue }
            alternatives[other, default: []].append(index)
        }
        guard !alternatives.isEmpty else { return grants }
        var result = grants
        var merged = Set<Int>()
        for (canonical, matching) in alternatives {
            let sources = (matching + [canonical]).sorted()
            let first = sources[0]
            var evidence: [PaperEvidence] = []
            for index in sources {
                for occurrence in grants[index].evidence { evidence.appendOccurrence(occurrence) }
            }
            result[first] = PaperGrant(articleIndex: grants[canonical].articleIndex, funder: grants[first].funder,
                                       identifier: grants[canonical].identifier, evidence: evidence)
            merged.formUnion(sources.dropFirst())
        }
        return result.enumerated().compactMap { merged.contains($0.offset) ? nil : $0.element }
    }

    private static func parenthesizedAwards(in raw: String) -> [PaperAward] {
        let text = raw.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"(?<=[A-Z0-9])-\s+(?=[A-Z0-9])"#, with: "-", options: .regularExpression)
        let lead = InformationText.matches(supportBy, in: text).first.flatMap { Range($0.range, in: text) }
        let body = lead.map { String(text[$0.upperBound...]) } ?? text
        return InformationText.matches(parenthetical, in: body).compactMap { match in
            guard let prefix = InformationText.capture(match, 1, in: body),
                  let ids = InformationText.capture(match, 2, in: body) else { return nil }
            let delimiters = InformationText.matches(funderDelimiter, in: prefix)
            let nameStart = delimiters.last.flatMap { Range($0.range, in: prefix)?.upperBound } ?? prefix.startIndex
            let funder = String(prefix[nameStart...]).trimmingCharacters(in: awardSeparators)
                .replacingOccurrences(of: funderLead.pattern, with: "", options: [.regularExpression, .caseInsensitive])
            let isNamedBody = !InformationText.matches(fundingBody, in: funder).isEmpty
            let isLabeledAcronym = !InformationText.matches(sponsorAcronym, in: funder).isEmpty
                && !InformationText.matches(approvalLabel, in: ids).isEmpty
            guard (2...120).contains(funder.count), isNamedBody || isLabeledAcronym else { return nil }
            let values = approvalLabel.stringByReplacingMatches(in: ids, range: NSRange(ids.startIndex..., in: ids),
                                                                 withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            let identifiers = awardIdentifiers(in: values)
            return identifiers.isEmpty ? nil : PaperAward(source: funder, identifiers: identifiers, program: nil)
        }
    }

    private static func awardIdentifiers(in list: String) -> [String] {
        let separated = listSeparator.stringByReplacingMatches(in: list, range: NSRange(list.startIndex..., in: list),
                                                               withTemplate: ",")
        return separated.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter(isGrantIdentifier)
    }

    private static func isGrantIdentifier(_ identifier: String) -> Bool {
        (5...35).contains(identifier.count)
            && identifier.utf8.contains(where: { (48...57).contains($0) })
            && !InformationText.matches(fullIdentifier, in: identifier).isEmpty
            && InformationText.matches(registrations, in: identifier).isEmpty
            && InformationText.matches(accession, in: identifier).isEmpty
    }

    private static func awards(in text: String) -> [PaperAward] {
        var result: [PaperAward] = []
        var start = text.startIndex
        let cuts = InformationText.matches(sentences, in: text).compactMap { Range($0.range, in: text)?.lowerBound }
        for end in cuts + [text.endIndex] {
            let clause = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"(?<=[A-Z0-9])-\s+(?=[A-Z0-9])"#, with: "-", options: .regularExpression)
            start = end
            guard !clause.isEmpty else { continue }
            let named = InformationText.matches(numberedGrant, in: clause).compactMap { match -> PaperAward? in
                guard let name = InformationText.capture(match, 1, in: clause),
                      let identifier = InformationText.capture(match, 2, in: clause),
                      isGrantIdentifier(identifier) else { return nil }
                let funder = name.replacingOccurrences(of: #"\s+grant(?:\s+NIH)?$"#, with: "",
                                                       options: [.caseInsensitive, .regularExpression])
                return PaperAward(source: funder, identifiers: [identifier], program: nil)
            }
            let parenthesized = parenthesizedAwards(in: clause)
            let postposed = InformationText.matches(grantsFrom, in: clause).compactMap { match -> PaperAward? in
                guard let list = InformationText.capture(match, 1, in: clause),
                      let funder = InformationText.capture(match, 2, in: clause) else { return nil }
                let identifiers = awardIdentifiers(in: list)
                return identifiers.isEmpty ? nil : PaperAward(source: funder, identifiers: identifiers, program: nil)
            }
            let parsed = named + parenthesized + postposed
            let recognized = Set(parsed.flatMap { $0.identifiers ?? [] })
            result += parsed
            for award in fundingAwards(clause) {
                let extra = (award.identifiers ?? []).filter { isGrantIdentifier($0) && !recognized.contains($0) }
                if !extra.isEmpty, let funder = award.source {
                    let sponsor = funder.replacingOccurrences(of: #"\s+and\s+(?:monitored|administered|managed)\s+by\s+.+$"#,
                                                              with: "", options: [.regularExpression, .caseInsensitive])
                    result.append(PaperAward(source: sponsor, identifiers: extra, program: award.program))
                }
            }
        }
        return result
    }

    private static func disclosureKind(for section: PaperSectionKind?) -> Kind? {
        switch section {
        case .funding: return .funding
        case .acknowledgements: return .acknowledgements
        case .contributions: return .contributions
        case .competingInterests: return .competingInterests
        case .ethics: return .ethics
        case .consent: return .consent
        case .registration: return .registration
        case .dataAvailability: return .dataAvailability
        case .codeAvailability: return .codeAvailability
        case .materialsAvailability: return .materialsAvailability
        case .availability: return .availability
        case .impactStatement: return .impact
        case .aiUse: return .aiUse
        default: return nil
        }
    }

    private static func status(for kind: Kind, text: String) -> PaperDisclosure.Status {
        let pattern: NSRegularExpression
        switch kind {
        case .funding: pattern = noFunding
        case .competingInterests: pattern = noCompeting
        case .aiUse: pattern = noAI
        default: return .declared
        }
        return InformationText.matches(pattern, in: text).isEmpty ? .declared : .explicitlyNone
    }

    private static func resourceKind(for kind: Kind?, section: PaperSectionKind?) -> ResourceKind? {
        switch kind {
        case .dataAvailability: return .data
        case .codeAvailability: return .code
        case .materialsAvailability: return .materials
        case .registration: return .registration
        case .availability: return .unspecified
        default: return section == .supplementaryMaterial ? .supplement : nil
        }
    }

    private static func hostKind(_ link: String) -> ResourceKind? {
        guard let host = URLComponents(string: link)?.host?.lowercased() else { return nil }
        switch host {
        case "github.com", "gitlab.com", "bitbucket.org": return .code
        case "protocols.io", "www.protocols.io": return .protocolDocument
        case "clinicaltrials.gov", "www.isrctn.com": return .registration
        default: return nil
        }
    }

    private static func resourceIdentifier(_ link: String) -> String {
        guard var url = URLComponents(string: link), let host = url.host?.lowercased() else { return link }
        if ["doi.org", "dx.doi.org"].contains(host), let doi = InformationText.normalizedDOI(url.path) { return doi }
        url.host = host
        url.scheme = url.scheme?.lowercased()
        return url.string ?? link
    }
}
