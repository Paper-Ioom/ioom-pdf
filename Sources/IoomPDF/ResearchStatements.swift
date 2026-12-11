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
    private static let sentences = InformationText.pattern(#"(?<=[!?。！？])\s*|(?<=\.)\s+(?=[A-Z])"#)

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
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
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
                        let key = "\(article)/\(InformationText.identity(funder))/\(identifier)"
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
            if let match = InformationText.matches(label, in: raw).first,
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
            for item in section.blocks ?? [] where item.block.kind == .paragraph {
                if let raw = item.block.text {
                    read(PaperText(text: raw, regions: item.regions), section: section.kind, article: article)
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
        return (disclosures, resources, grants)
    }

    private static func awards(in text: String) -> [PaperAward] {
        var result: [PaperAward] = []
        var start = text.startIndex
        let cuts = InformationText.matches(sentences, in: text).compactMap { Range($0.range, in: text)?.lowerBound }
        for end in cuts + [text.endIndex] {
            let clause = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            start = end
            guard !clause.isEmpty else { continue }
            let named = InformationText.matches(numberedGrant, in: clause).compactMap { match -> PaperAward? in
                guard let name = InformationText.capture(match, 1, in: clause),
                      let identifier = InformationText.capture(match, 2, in: clause) else { return nil }
                let funder = name.replacingOccurrences(of: #"\s+grant(?:\s+NIH)?$"#, with: "",
                                                       options: [.caseInsensitive, .regularExpression])
                return PaperAward(source: funder, identifiers: [identifier], program: nil)
            }
            let recognized = Set(named.flatMap { $0.identifiers ?? [] })
            result += named
            for award in fundingAwards(clause) {
                let extra = (award.identifiers ?? []).filter { !recognized.contains($0) }
                if !extra.isEmpty, let funder = award.source {
                    result.append(PaperAward(source: funder, identifiers: extra, program: award.program))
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
