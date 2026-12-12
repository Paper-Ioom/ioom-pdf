import Foundation

public struct PaperEvidence: Encodable {
    public enum Source: String, Encodable {
        case page, pdfInfo, xmp
    }

    public let source: Source
    public let text: String
    public let regions: [PaperRegion]

    init(_ text: PaperText) {
        self.init(source: .page, text: text.text, regions: text.regions)
    }

    init(source: Source, text: String, regions: [PaperRegion] = []) {
        self.source = source
        self.text = text
        self.regions = regions
    }
}

public struct PaperPublicationFact: Encodable {
    public enum Kind: String, Encodable {
        case doi, arxivID, version, journal, conference, publisher, issn, isbn
        case year, volume, issue, pages, articleNumber
        case received, revised, accepted, published, publishedOnline
    }

    public let kind: Kind
    public let value: String
    public internal(set) var evidence: [PaperEvidence]
}

public struct PaperDisclosure: Encodable {
    public enum Kind: String, Encodable {
        case funding, acknowledgements, contributions, competingInterests, ethics, consent, registration
        case dataAvailability, codeAvailability, materialsAvailability, availability
        case impact, aiUse, copyright, license
    }

    public enum Status: String, Encodable {
        case declared, explicitlyNone
    }

    public let articleIndex: Int
    public let kind: Kind
    public let status: Status
    public let text: String
    public internal(set) var evidence: [PaperEvidence]
}

public struct PaperResource: Encodable {
    public enum Kind: String, Encodable {
        case data, code, materials, protocolDocument, registration, supplement, unspecified
    }

    public let articleIndex: Int
    public let kind: Kind
    public let identifier: String
    public internal(set) var evidence: [PaperEvidence]
}

public struct PaperGrant: Encodable {
    public let articleIndex: Int
    public let funder: String
    public let identifier: String
    public internal(set) var evidence: [PaperEvidence]
}

public struct PaperInformation: Encodable {
    public let publication: [PaperPublicationFact]?
    public let bibliography: [PaperBibliographicEntry]?
    public let citations: [PaperCitation]?
    public let disclosures: [PaperDisclosure]?
    public let resources: [PaperResource]?
    public let grants: [PaperGrant]?

    init?(front: PaperFrontMatter?, metadata: PaperPDFMetadata?, sections: [PaperSection],
          sidebar: [PaperText], footnotes: [PaperText], margins: [PaperMargin], funding: [PaperFunding],
          pageSizes: [CGSize]) {
        let articleIndices = Self.articleIndices(in: sections)
        let bibliography = Bibliography.parse(sections, articleIndices: articleIndices, pageSizes: pageSizes,
                                              articleTitle: front?.title?.text)
        let publications = PublicationInformation.parse(front: front, metadata: metadata, sidebar: sidebar,
                                                        margins: margins, sections: sections, articleIndices: articleIndices,
                                                        firstPageSize: pageSizes.first)
        let declarations = ResearchStatements.parse(sections: sections, articleIndices: articleIndices, front: front,
                                                     sidebar: sidebar, footnotes: footnotes, funding: funding,
                                                     bibliography: bibliography.entries)
        guard !bibliography.entries.isEmpty || !publications.isEmpty || !declarations.disclosures.isEmpty
            || !declarations.resources.isEmpty || !declarations.grants.isEmpty else { return nil }
        self.publication = publications.isEmpty ? nil : publications
        self.bibliography = bibliography.entries.isEmpty ? nil : bibliography.entries
        self.citations = bibliography.citations.isEmpty ? nil : bibliography.citations
        self.disclosures = declarations.disclosures.isEmpty ? nil : declarations.disclosures
        self.resources = declarations.resources.isEmpty ? nil : declarations.resources
        self.grants = declarations.grants.isEmpty ? nil : declarations.grants
    }

    private static func articleIndices(in sections: [PaperSection]) -> [Int] {
        var article = 0
        return sections.enumerated().map { index, section in
            if index > 0, section.startsArticle == true { article += 1 }
            return article
        }
    }
}

extension Array where Element == PaperEvidence {
    mutating func appendOccurrence(_ value: PaperEvidence) {
        guard !contains(where: { $0.source == value.source && $0.text == value.text && $0.regions == value.regions })
        else { return }
        append(value)
    }
}

enum InformationText {
    static let doi = pattern(#"\b10\.\d{4,9}/\s*[^\s<>\"“”]+"#)
    private static let wrappedNumericDOITail = pattern(#"^\s+(\d{5,})(?![\d-])"#)
    static let url = pattern(#"https?://[^\s<>\"“”]+"#)
    static let year = pattern(#"\b(?:18|19|20)\d{2}\b"#)

    static func pattern(_ value: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: value, options: .caseInsensitive)
    }

    static func matches(_ pattern: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    static func capture(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        Range(match.range(at: index), in: text).map { String(text[$0]) }
    }

    static func captures(_ pattern: NSRegularExpression, in text: String, group: Int = 0) -> [String] {
        matches(pattern, in: text).compactMap { capture($0, group, in: text) }
    }

    static func identity(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().split(whereSeparator: \.isWhitespace)
            .joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".。"))
    }

    static func trimLink(_ text: String) -> String {
        let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
        var value = text
        while let end = value.last {
            if ".,;:。；，".contains(end) {
                value.removeLast()
            } else if let opening = pairs[end],
                      value.filter({ $0 == end }).count > value.filter({ $0 == opening }).count {
                value.removeLast()
            } else {
                break
            }
        }
        return value
    }

    static func normalizedDOI(_ text: String) -> String? {
        normalizedDOIs(text).first
    }

    static func normalizedDOIs(_ raw: String) -> [String] {
        let text = raw.precomposedStringWithCompatibilityMapping
        return matches(doi, in: text).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            var identifier = String(text[range])
            if identifier.last == ".", let tail = captures(wrappedNumericDOITail,
                                                           in: String(text[range.upperBound...]), group: 1).first {
                identifier += tail
            }
            // OCR and PDF text layers may attach a closing citation bracket and its number.
            if let close = identifier.firstIndex(of: "]"), !identifier[..<close].contains("[") {
                identifier = String(identifier[..<close])
            }
            return trimLink(identifier).filter { !$0.isWhitespace }.lowercased()
        }
    }
}
