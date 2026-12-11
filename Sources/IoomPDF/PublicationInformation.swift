import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum PublicationInformation {
    private typealias Kind = PaperPublicationFact.Kind

    private static let rules: [(Kind, NSRegularExpression)] = [
        (.journal, InformationText.pattern(#"^(?:Journal|期刊|刊名)\s*[:：]\s*(.+)$"#)),
        (.conference, InformationText.pattern(#"^(?:Conference|会议|会议名称)\s*[:：]\s*(.+)$"#)),
        (.conference, InformationText.pattern(#"^(Proceedings of [^.]+?)(?=,\s*(?:pp?\.|\d{4}\b)|\.|$)"#)),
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
    private static let proceedingsVolume = InformationText.pattern(#"\bPMLR\s+(\d+)(?:\s*[:,])\s*(?:(\d+[-–]\d+),?\s*)?((?:19|20)\d{2})?"#)
    private static let venueCue = InformationText.pattern(#"\b(?:conference|proceedings|symposium|workshop)\b|会议|研讨会"#)

    static func parse(front: PaperFrontMatter?, metadata: PaperPDFMetadata?, sidebar: [PaperText],
                      margins: [PaperMargin], sections: [PaperSection], articleIndices: [Int])
        -> [PaperPublicationFact] {
        var result: [PaperPublicationFact] = []
        var indices: [String: Int] = [:]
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
        func read(_ source: PaperText, isCitation: Bool = false) {
            let raw = source.text
            let evidence = PaperEvidence(source)
            for (kind, pattern) in rules {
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
            if isCitation, let doi = InformationText.normalizedDOI(raw) { add(.doi, doi, evidence) }
            if isCitation || !InformationText.matches(publicationLine, in: raw).isEmpty {
                let years = InformationText.captures(InformationText.year, in: raw)
                if Set(years).count == 1, let year = years.first { add(.year, year, evidence) }
            }
        }

        if let doi = front?.doi, let value = InformationText.normalizedDOI(doi.text) { add(.doi, value, PaperEvidence(doi)) }
        if let publication = front?.publication { read(publication) }
        for value in sidebar where value.regions.first?.pageIndex == 0 {
            let key = value.text.lowercased()
            if key.hasPrefix("citation:") || key.hasPrefix("citation：") {
                read(value, isCitation: true)
            } else if key.hasPrefix("published:") || key.hasPrefix("published：") {
                read(value)
            }
        }
        for (index, section) in sections.enumerated() where articleIndices[index] == 0 && section.kind == nil {
            for block in section.blocks ?? [] {
                guard block.region.pageIndex == 0, block.block.kind == .paragraph, let text = block.block.text,
                      !InformationText.matches(firstPageCue, in: text).isEmpty else { continue }
                read(PaperText(text: text, regions: block.regions))
            }
        }
        for margin in margins where margin.kind == .header && margin.region.pageIndex == 0
            && !InformationText.matches(firstPageCue, in: margin.text).isEmpty {
            read(PaperText(text: margin.text, regions: [margin.region]))
        }
        if let metadata {
            let fields = metadata.xmp.map { PublicationXMP.extract($0) } ?? []
            for (kind, value) in fields {
                add(kind, value, PaperEvidence(source: .xmp, text: value))
            }
            // The existing DOI may come from either the Info dictionary or the XMP packet.
            if let raw = metadata.doi, let doi = InformationText.normalizedDOI(raw),
               !fields.contains(where: { $0.0 == .doi && $0.1 == doi }) {
                add(.doi, doi, PaperEvidence(source: .pdfInfo, text: raw))
            }
        }
        return result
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
