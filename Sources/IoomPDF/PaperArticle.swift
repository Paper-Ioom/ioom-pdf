import CoreGraphics
import Foundation

public struct PaperRegion: Equatable, Codable {
    /// Zero-based PDF page index.
    public let pageIndex: Int
    /// Coordinates in points from the top left of the upright, visible page.
    public let bounds: CGRect
}

public struct PaperText: Codable {
    public let text: String
    public let regions: [PaperRegion]
}

public struct PaperAuthor: Codable {
    public let name: String
    public internal(set) var affiliationMarkers: [String]?
    /// Zero-based references to frontMatter.affiliations, including unnumbered groups.
    public internal(set) var affiliationIndices: [Int]? = nil
    public internal(set) var noteMarkers: [String]?
    public let isCorresponding: Bool?
    public let email: String?
    /// Printed contribution headings, in first appearance order, for grouped team bylines.
    public internal(set) var contributionGroups: [String]? = nil
    public internal(set) var orcid: String? = nil
}

public struct PaperAffiliation: Codable {
    public let marker: String?
    public let name: PaperText
}

public struct PaperFrontMatter: Codable {
    public let title: PaperText?
    public internal(set) var doi: PaperText?
    public let byline: PaperText?
    public internal(set) var authors: [PaperAuthor]?
    public internal(set) var affiliations: [PaperAffiliation]?
    public let authorNotes: PaperText?
    public let correspondence: PaperText?
    public let publication: PaperText?
    public let abstract: PaperText?
    public let keywords: PaperText?
    public let abstractHeading: String?
}

public enum PaperSectionKind: String, Codable {
    case introduction, background, methods, results, discussion, limitations, conclusion
    case acknowledgements, funding, contributions, competingInterests, ethics, impactStatement
    case availability, dataAvailability, codeAvailability, materialsAvailability
    case consent, registration, aiUse, references, appendix, supplementaryMaterial
}

public struct PaperSection: Codable {
    /// Unlabelled text and unrecognized headings can still be displayed in reading order.
    public let kind: PaperSectionKind?
    public let heading: PaperText?
    public let level: Int?
    /// Marks a new article title in a PDF containing several article excerpts.
    public let startsArticle: Bool?
    public let blocks: [PaperArticleBlock]?
}

public struct PaperArticleBlock: Codable {
    public let block: PaperBlock
    public let region: PaperRegion
    /// The first region locates the block. A following region can supply a word continued across a column or page.
    public let regions: [PaperRegion]
    /// An anchor is present when a visible label unambiguously identifies this object.
    public let identifier: String?
    public let references: [PaperReference]?
}

public struct PaperReference: Codable {
    public let target: String
    /// A UTF-16 range within the containing block's text.
    public let range: NSRange
    public let note: PaperFootnoteReference?

    init(target: String, range: NSRange, note: PaperFootnoteReference? = nil) {
        self.target = target
        self.range = range
        self.note = note
    }
}

public struct PaperFootnoteReference: Codable {
    public let marker: String
    public let identifier: String
}

public struct PaperFootnoteLink: Codable {
    /// The index into the article's footnotes array.
    public let index: Int
    public let identifier: String
    public let marker: String
    public let backlinks: [String]
}

public struct PaperFunding: Codable {
    public let statement: PaperText
    public let awards: [PaperAward]?
}

public struct PaperAward: Codable {
    public let source: String?
    public let identifiers: [String]?
    public let program: String?
}

public struct PaperPageInfo: Codable {
    public let index: Int
    public let size: CGSize
    public let usedOCR: Bool
    public let ocrError: String?
    public let readingBands: [PageReadingBand]

    init(_ page: PaperPage) {
        index = page.index
        size = page.size
        usedOCR = page.usedOCR
        ocrError = page.ocrError
        readingBands = page.readingBands
    }
}

public struct PaperArticle: Codable {
    public static let currentSchemaVersion = 1
    public let schemaVersion = currentSchemaVersion
    public let sourceFileName: String
    public let pdfMetadata: PaperPDFMetadata?
    public let frontMatter: PaperFrontMatter?
    public let sections: [PaperSection]?
    public let funding: [PaperFunding]?
    public let publicationSidebar: [PaperText]?
    public let footnotes: [PaperText]?
    public let footnoteLinks: [PaperFootnoteLink]?
    public let margins: [PaperMargin]?
    public let information: PaperInformation?
    public let pages: [PaperPageInfo]
    public let pageCount: Int
    public let ocrPageCount: Int
    public let emptyPageCount: Int
    /// OCR errors keyed by zero-based page index.
    public let ocrErrors: [Int: String]
    public fileprivate(set) var referenceGraph: PaperReferenceGraph? = nil
    public fileprivate(set) var formulas: PaperFormulas? = nil
}

extension PaperArticle {
    /// Decode the CLI's article JSON without opening the PDF or running extraction.
    /// Check the version before reading any version-specific fields. A synthesized
    /// decoder would silently skip the constant schemaVersion property.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values,
                debugDescription: "Unsupported Ioom PDF article schema version \(version).")
        }
        let pages = try values.decode([PaperPageInfo].self, forKey: .pages)
        let pageCount = try values.decode(Int.self, forKey: .pageCount)
        guard pageCount > 0, pageCount == pages.count else {
            throw DecodingError.dataCorruptedError(forKey: .pageCount, in: values,
                debugDescription: "The article must contain one page record per page.")
        }
        for (index, page) in pages.enumerated() {
            guard page.index == index, page.size.width.isFinite, page.size.height.isFinite,
                  page.size.width > 0, page.size.height > 0 else {
                throw DecodingError.dataCorruptedError(forKey: .pages, in: values,
                    debugDescription: "Invalid index or size for page \(index).")
            }
        }
        self.init(
            sourceFileName: try values.decode(String.self, forKey: .sourceFileName),
            pdfMetadata: try values.decodeIfPresent(PaperPDFMetadata.self, forKey: .pdfMetadata),
            frontMatter: try values.decodeIfPresent(PaperFrontMatter.self, forKey: .frontMatter),
            sections: try values.decodeIfPresent([PaperSection].self, forKey: .sections),
            funding: try values.decodeIfPresent([PaperFunding].self, forKey: .funding),
            publicationSidebar: try values.decodeIfPresent([PaperText].self, forKey: .publicationSidebar),
            footnotes: try values.decodeIfPresent([PaperText].self, forKey: .footnotes),
            footnoteLinks: try values.decodeIfPresent([PaperFootnoteLink].self, forKey: .footnoteLinks),
            margins: try values.decodeIfPresent([PaperMargin].self, forKey: .margins),
            information: try values.decodeIfPresent(PaperInformation.self, forKey: .information),
            pages: pages, pageCount: pageCount,
            ocrPageCount: try values.decode(Int.self, forKey: .ocrPageCount),
            emptyPageCount: try values.decode(Int.self, forKey: .emptyPageCount),
            ocrErrors: try values.decode([Int: String].self, forKey: .ocrErrors),
            referenceGraph: try values.decodeIfPresent(PaperReferenceGraph.self, forKey: .referenceGraph),
            formulas: try values.decodeIfPresent(PaperFormulas.self, forKey: .formulas)
        )
    }
}

extension PaperDocument {
    /// Assembles article structure from text boxes. Visual assets can be rendered afterward.
    public func parseArticle(options: ParseOptions = .init(), formulaOCR: FormulaOCR? = nil) throws -> PaperArticle {
        let metadata = pdfMetadata
        let parsed = try readArticlePages(options: options, metadata: metadata)
        var pages = parsed.map(\.page)
        let rows = parsed.map(\.lines)
        var front = parsed.first?.frontMatter?.resolvingRoster(in: &pages, lines: rows)
        if front == nil { front = BylineLayout.afterCover(rows, pages: &pages) }
        front?.separateRunOnNames(in: rows)
        front?.resolveAffiliations(lines: rows, pages: &pages)
        var article = assembleArticle(pages, front: front,
                                      sourceFileName: url.lastPathComponent, pdfMetadata: metadata)
        if let formulaOCR {
            let request = FormulaOCRRequest(document: url, article: article)
            let recognized = try formulaOCR.recognize(request: request)
            article.formulas = PaperFormulas(request: request, result: recognized)
        }
        return article
    }
}

private let objectLabel = try! NSRegularExpression(
    pattern: #"\b(Fig(?:ure)?\.?|Table|Algorithm)\s+([A-Z]?\d+(?:\.\d+)*[a-z]?|[IVXLCDM]+)(?![\p{L}\d])|(图|表|算法)\s*(\d+(?:\.\d+)*[a-z]?)(?![a-z\d])"#,
    options: .caseInsensitive
)
private let fundingSignal = try! NSRegularExpression(
    pattern: #"\b(?:(?:support(?:ed)?|fund(?:ed|ing)|financ(?:ed|ing))\s+(?:(?:in\s+part|partially|financially)\s+)?(?:by|from)|(?:under|through)\s+(?:the\s+)?(?:grant|award|contract)s?\b)"#,
    options: .caseInsensitive
)
private let fundingLead = try! NSRegularExpression(
    pattern: #"^.*?\b(?:support(?:ed)?|fund(?:ed|ing)|financ(?:ed|ing))\s+(?:(?:in\s+part|partially|financially)\s+)?(?:by|from)\s+"#,
    options: .caseInsensitive
)
private let awardPattern = try! NSRegularExpression(
    pattern: #"\b(?:under\s+)?(?:grant|award|contract)s?(?:\s+(?:numbers?|nos?\.?))?\s*[:#]?\s+([A-Z0-9/-]*\d[A-Z0-9/-]*(?:\s*(?:,|\band\b)\s*[A-Z0-9/-]*\d[A-Z0-9/-]*)*)"#,
    options: .caseInsensitive
)
private let awardID = try! NSRegularExpression(pattern: #"\b[A-Z0-9/-]*\d[A-Z0-9/-]*\b"#, options: .caseInsensitive)

extension PaperSectionKind {
    private static let sectionNumber = try! NSRegularExpression(pattern: #"^(?:\d+(?:\.\d+)*\.?)\s+"#)
    private static let appendixHeading = try! NSRegularExpression(pattern: #"^appendix\b"#)
    private static let letteredTitle = try! NSRegularExpression(pattern: #"^[A-Z](?:\.\d+)*\.\s+\p{Lu}\p{L}{2,}\b[^,]*$"#)
    private static let citation = try! NSRegularExpression(
        pattern: #"^[A-Z]\.\s+\p{Lu}[\p{L}’'-]+(?:\s+and\s+(?:\p{Lu}\.\s*)+\p{Lu}[\p{L}’'-]+)?\.\s+\p{Lu}"#
    )
    private static let delimiters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":.。"))

    static func fromHeading(_ text: String) -> PaperSectionKind? {
        let normalized = text.precomposedStringWithCompatibilityMapping
        let start = normalized.startIndex
        let prefix = normalized.first?.isNumber == true
            ? sectionNumber.firstMatch(in: normalized, range: NSRange(start..., in: normalized)) : nil
        let body = prefix.flatMap { Range($0.range, in: normalized)?.upperBound } ?? start
        let bare = normalized[body...].lowercased().trimmingCharacters(in: delimiters)
        switch bare.filter({ !$0.isWhitespace }) {
        case "参考文献", "參考文獻", "引用文献", "引用文獻", "主要参考文献": return .references
        case "结论", "結論": return .conclusion
        default: break
        }
        if bare.hasPrefix("appendix"), appendixHeading.firstMatch(in: bare, range: NSRange(bare.startIndex..., in: bare)) != nil {
            return .appendix
        }
        // A surname followed by a title can look like a lettered appendix.
        if text.dropFirst().first == ".",
           letteredTitle.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil,
           citation.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil {
            return .appendix
        }
        switch bare {
        case "introduction", "引言", "绪论": return .introduction
        case "background", "related work", "preliminaries", "literature review", "相关工作", "背景": return .background
        case "method", "methods", "methodology", "materials and methods", "experimental setup", "方法", "材料与方法": return .methods
        case "results", "experiments", "experimental results", "evaluation", "结果", "实验": return .results
        case "discussion", "results and discussion", "讨论": return .discussion
        case "limitations", "limitations and future work", "局限性": return .limitations
        case "conclusion", "conclusions", "conclusions and future work", "结论": return .conclusion
        case "acknowledgments", "acknowledgements", "acknowledgment", "acknowledgement", "致谢": return .acknowledgements
        case "funding", "funding statement", "funding information", "financial support", "基金", "资助", "基金项目", "资助项目": return .funding
        case "author contributions", "author contribution", "contributions", "作者贡献": return .contributions
        case "competing interests", "conflict of interest", "conflicts of interest", "declaration of competing interest",
             "declaration of competing interests", "利益冲突": return .competingInterests
        case "ethics", "ethics statement", "ethics approval", "ethical considerations", "伦理声明": return .ethics
        case "impact statement", "broader impact", "broader impacts", "社会影响": return .impactStatement
        case "availability", "data and code availability", "code and data availability", "availability of data and materials":
            return .availability
        case "data availability", "data availability statement", "数据可用性": return .dataAvailability
        case "code availability", "code availability statement", "代码可用性": return .codeAvailability
        case "materials availability", "materials availability statement", "材料可用性": return .materialsAvailability
        case "consent", "informed consent", "consent to participate", "consent for publication", "知情同意": return .consent
        case "registration", "trial registration", "study registration", "preregistration", "pre-registration", "试验注册", "预注册":
            return .registration
        case "ai use disclosure", "use of generative ai", "generative ai statement", "ai use statement", "人工智能使用声明":
            return .aiUse
        case "references", "bibliography", "bibliographie", "références", "références bibliographiques", "literature cited", "works cited", "参考文献", "引用文献": return .references
        case "supplement", "supplementary material", "supplementary materials", "supporting information", "extra information", "补充材料":
            return .supplementaryMaterial
        case "附录": return .appendix
        default: return nil
        }
    }
}

private func assembleArticle(_ pages: [PaperPage], front: PaperFrontMatter?, sourceFileName: String,
                             pdfMetadata: PaperPDFMetadata?) -> PaperArticle {
    var sections: [PaperSection] = []
    var funding: [PaperFunding] = []
    var sidebar: [PaperText] = []
    var notes = ArticleFootnotes(pages: pages)
    var heading: PaperText?
    var level: Int?
    var startsArticle: Bool?
    var sectionKind: PaperSectionKind?
    var blocks: [PaperArticleBlock] = []

    func flush() {
        guard heading != nil || !blocks.isEmpty else { return }
        sections.append(PaperSection(kind: sectionKind, heading: heading, level: level, startsArticle: startsArticle,
                                     blocks: blocks.isEmpty ? nil : blocks))
        blocks.removeAll(keepingCapacity: true)
    }

    for (block, regions) in reflowAcrossBoundaries(pages, title: front?.title?.text) {
        let region = regions[0]
        let text = block.text.map { PaperText(text: $0, regions: regions) }
        if block.kind == .heading, let text {
            flush()
            heading = text
            level = block.headingLevel
            startsArticle = block.startsArticle ? true : nil
            sectionKind = PaperSectionKind.fromHeading(text.text)
            continue
        }
        if block.kind == .footnote { continue }
        let id = visualID(block)
        var references: [PaperReference] = []
        if let text, (block.kind == .paragraph && sectionKind != .references) || block.kind == .byline {
            references += notes.references(in: text, byline: block.kind == .byline)
        }
        if let text, (block.kind == .paragraph && sectionKind != .references) || block.kind == .sidebar,
           isFunding(text.text, in: sectionKind) {
            let awards = fundingAwards(text.text)
            funding.append(PaperFunding(statement: text, awards: awards.isEmpty ? nil : awards))
        }
        if block.kind == .sidebar, let text {
            sidebar.append(text)
            continue
        }
        blocks.append(PaperArticleBlock(block: block, region: region, regions: regions, identifier: id,
                                        references: references.isEmpty ? nil : references))
    }
    flush()
    let errors = pages.compactMap { page in page.ocrError.map { (page.index, $0) } }
    let margins = pages.flatMap { $0.margins ?? [] }
    let links = notes.links
    let information = PaperInformation(front: front, metadata: pdfMetadata, sections: sections, sidebar: sidebar,
                                       footnotes: notes.texts, margins: margins, funding: funding,
                                       pageSizes: pages.map(\.size))
    var front = front
    front?.doi = information?.publication?.first(where: { $0.kind == .doi }).map { fact in
        let regions = fact.evidence.flatMap(\.regions)
        return PaperText(text: fact.value, regions: regions)
    }
    let graph = PaperReferenceGraph.resolve(&sections, information: information)
    return PaperArticle(sourceFileName: sourceFileName, pdfMetadata: pdfMetadata,
                        frontMatter: front, sections: sections.isEmpty ? nil : sections,
                        funding: funding.isEmpty ? nil : funding, publicationSidebar: sidebar.isEmpty ? nil : sidebar,
                        footnotes: notes.texts.isEmpty ? nil : notes.texts,
                        footnoteLinks: links.isEmpty ? nil : links, margins: margins.isEmpty ? nil : margins,
                        information: information, pages: pages.map(PaperPageInfo.init), pageCount: pages.count,
                        ocrPageCount: pages.filter(\.usedOCR).count,
                        emptyPageCount: pages.filter { $0.blocks.isEmpty && ($0.index != 0 || front == nil) }.count,
                        ocrErrors: Dictionary(uniqueKeysWithValues: errors), referenceGraph: graph)
}

private func isReferenceContinuation(_ text: String, box: CGRect, height: CGFloat) -> Bool {
    if box.height > height * 0.25 || text.hasPrefix("Article number, page ") { return true }
    if box.maxY < height * 0.13, text.last?.isNumber == true || text.contains(" 期 ") ||
        text.filter({ !$0.isWhitespace }).hasSuffix("学报") { return true }
    return text.contains(",") && InformationText.year.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
}

private func reflowAcrossBoundaries(_ pages: [PaperPage], title: String?)
    -> [(block: PaperBlock, regions: [PaperRegion])] {
    var flow = pages.flatMap { page in
        page.blocks.map { block in (block: block, regions: [PaperRegion(pageIndex: page.index, bounds: block.bounds)]) }
    }
    let hasHyphens = flow.contains { item in
        item.block.kind == .paragraph && (item.block.endsInSoftHyphen
            || item.block.text?.hasSuffix("-") == true || item.block.text?.hasSuffix("‐") == true)
    }
    var words = hasHyphens ? flow.compactMap { $0.block.text } : []
    if hasHyphens, let title { words.append(title) }
    let reflow = hasHyphens ? WordReflow(words) : nil
    let heights = pages.map(\.size.height)

    var precedingIndex: Int?
    var followsBody = false
    var section: PaperSectionKind?
    for index in flow.indices {
        let block = flow[index].block
        if block.kind == .heading, let text = block.text {
            let proposed = PaperSectionKind.fromHeading(text)
            let height = heights[flow[index].regions[0].pageIndex]
            // Running heads and individual entries can have the same font
            // as subheadings. Don't let them terminate a bibliography.
            if proposed == nil, !block.startsArticle,
               (section == .references && isReferenceContinuation(text, box: block.bounds, height: height))
                || (section == .acknowledgements && isFunding(text, in: section)) {
                flow[index].block = PaperBlock(.paragraph, bounds: block.bounds, text: text,
                                               sourceLines: block.sourceLines)
            } else {
                precedingIndex = nil
                section = proposed
            }
        }
        let kind = flow[index].block.kind
        if section == .references { continue }
        guard kind == .paragraph, let current = flow[index].block.text else {
            if kind != .footnote { followsBody = false }
            continue
        }
        let wasFollowingBody = followsBody
        followsBody = true
        let priorIndex = precedingIndex
        precedingIndex = index
        guard let before = priorIndex, let prior = flow[before].block.text else { continue }
        let previous = flow[before].regions.last!
        let next = flow[index].regions[0]
        let nextPage = next.pageIndex == previous.pageIndex + 1
        let nextColumn = next.pageIndex == previous.pageIndex
            && next.bounds.minX - previous.bounds.minX > 100
            && next.bounds.minY + 20 < previous.bounds.minY
        guard nextPage || nextColumn else { continue }
        let hasContinuation = nextPage && wasFollowingBody
            && continuesParagraph(prior, current, previous: previous.bounds, next: next.bounds,
                                  previousHeight: heights[previous.pageIndex], nextHeight: heights[next.pageIndex])
        let soft = flow[before].block.endsInSoftHyphen
        let repaired = reflow?.repair(prior, next: current, soft: soft, requireEvidence: true)
        if hasContinuation, repaired != nil || (!soft && !prior.hasSuffix("-") && !prior.hasSuffix("‐")) {
            let joined = repaired.map { parts in
                let remainder = parts.next.trimmingCharacters(in: .whitespacesAndNewlines)
                return remainder.isEmpty ? parts.previous : parts.previous + " " + remainder
            } ?? prior + " " + current
            flow[before].block = PaperBlock(.paragraph, bounds: flow[before].block.bounds, text: joined,
                                            endsInSoftHyphen: flow[index].block.endsInSoftHyphen)
            flow[before].regions.append(next)
            flow[index].block = PaperBlock(.paragraph, bounds: next.bounds, text: "")
            precedingIndex = before
            continue
        }
        guard let repaired else { continue }
        flow[before].block = PaperBlock(.paragraph, bounds: flow[before].block.bounds, text: repaired.previous)
        flow[before].regions.append(next)
        let remainder = repaired.next.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextLineContinues = flow[index].block.endsInSoftHyphen
        flow[index].block = PaperBlock(.paragraph, bounds: next.bounds, text: remainder,
                                       endsInSoftHyphen: nextLineContinues)
    }
    return flow.filter { $0.block.kind != .paragraph || $0.block.text?.isEmpty == false }
}

private func continuesParagraph(_ previousText: String, _ nextText: String, previous: CGRect, next: CGRect,
                                previousHeight: CGFloat, nextHeight: CGFloat) -> Bool {
    guard previous.maxY >= previousHeight * 0.72, next.minY <= nextHeight * 0.30,
          previous.width > 0, (0.72...1.28).contains(next.width / previous.width),
          nextText.first?.isLowercase == true,
          let ending = previousText.last(where: { !"\"'”’)]}⁰¹²³⁴⁵⁶⁷⁸⁹".contains($0) }),
          !".!?。！？:".contains(ending) else { return false }
    return true
}

private func visualID(_ block: PaperBlock) -> String? {
    guard [.figure, .table, .algorithm].contains(block.kind), let text = block.text,
          let match = objectLabel.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          match.range.location == 0 else { return nil }
    return visualID(match, in: text)
}

private func visualID(_ match: NSTextCheckingResult, in text: String) -> String? {
    let chinese = match.range(at: 1).location == NSNotFound
    guard let label = Range(match.range(at: chinese ? 3 : 1), in: text),
          let number = Range(match.range(at: chinese ? 4 : 2), in: text) else { return nil }
    let kind: String
    switch text[label].lowercased() {
    case "表", "table": kind = "table"
    case "算法", "algorithm": kind = "algorithm"
    default: kind = "figure"
    }
    return kind + "-" + text[number].lowercased()
}

private func isFunding(_ text: String, in section: PaperSectionKind?) -> Bool {
    if section == .funding { return true }
    if text.range(of: #"^(?:(?:[*∗†‡§]\s*)?(?:Funding|基金项目|资助项目)\s*[:：]|This (?:work|research|study) (?:was|is|has been) (?:partially )?(?:supported|funded)\b)"#,
                  options: [.regularExpression, .caseInsensitive]) != nil { return true }
    guard section == .acknowledgements else { return false }
    let range = NSRange(text.startIndex..., in: text)
    return fundingSignal.firstMatch(in: text, range: range) != nil || text.contains("基金")
}

func fundingAwards(_ statement: String) -> [PaperAward] {
    let range = NSRange(statement.startIndex..., in: statement)
    let lead = fundingLead.firstMatch(in: statement, range: range)
    let body = statement as NSString
    let clean = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;.:"))
    func sourceName(_ start: Int, _ end: Int) -> String? {
        guard start < end else { return nil }
        let value = body.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: clean)
            .replacingOccurrences(of: #"^(?:and\s+|the\s+)"#, with: "", options: [.regularExpression, .caseInsensitive])
        return value.isEmpty ? nil : value
    }

    var start = lead.map { NSMaxRange($0.range) } ?? 0
    var awards: [PaperAward] = []
    for match in awardPattern.matches(in: statement, range: range) where match.range.location >= start {
        let identifiers = awardID.matches(in: statement, range: match.range(at: 1))
            .map { body.substring(with: $0.range) }
        awards.append(PaperAward(source: sourceName(start, match.range.location),
                                 identifiers: identifiers.isEmpty ? nil : identifiers, program: nil))
        start = NSMaxRange(match.range)
    }
    if let remainder = sourceName(start, body.length), lead != nil || !awards.isEmpty,
       remainder.count <= 180, !remainder.contains(". ") {
        let parts = remainder.components(separatedBy: " through ")
        if parts.count == 2 {
            awards.append(PaperAward(source: parts[0], identifiers: nil, program: parts[1]))
        } else if awards.isEmpty {
            awards.append(PaperAward(source: remainder, identifiers: nil, program: nil))
        }
    }
    return awards
}
