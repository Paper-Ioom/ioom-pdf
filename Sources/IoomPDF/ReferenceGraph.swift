import Foundation

/// A mention addresses its source paragraph or figure caption in sections, using UTF-16 offsets.
/// Each target indexes all mentions that point to it, including grouped citations.
public struct PaperReferenceGraph: Codable {
    public enum Kind: String, Codable {
        case equation, figure, table, algorithm, bibliography
    }

    public struct Target: Codable {
        public let id: String
        public let kind: Kind
        public let sectionIndex: Int
        public let blockIndex: Int
        /// Index into block.equationNumbers, including when a display has multiple tags.
        public let equationIndex: Int?
        public let regions: [PaperRegion]
        public fileprivate(set) var backlinks: [Int] = []
    }

    public let targets: [Target]
    public let mentions: [PaperCitation]

    public func references(fromSection section: Int, block: Int) -> [PaperCitation] {
        mentions.filter { $0.sectionIndex == section && $0.blockIndex == block }
    }

    public func references(to id: String) -> [PaperCitation] {
        guard let target = targets.first(where: { $0.id == id }) else { return [] }
        return target.backlinks.compactMap { index in
            guard mentions.indices.contains(index), mentions[index].targets.contains(id) else { return nil }
            return mentions[index]
        }
    }
}

extension PaperReferenceGraph {
    private struct Label: Hashable {
        let article: Int
        let key: String
        var id: String { article == 0 ? key : "article-\(article + 1)-\(key)" }
    }

    private static let object = InformationText.pattern(
        #"\b(Figs?\.?|Figures?|Tables?|Algorithms?|Formulas?|Eq(?:uation)?s?\.?)\s*[-‐‑]?\s*(?=[(（\dIVXLCDM]|[A-Z]\.?\d)|(公式|算式|式|图|表|算法)\s*(?=[(（\d])"#
    )
    private static let labelNumber = #"(?:[A-Z]\.?)?\d{1,3}(?:\.\d+)*[a-z]?"#
    private static let value = InformationText.pattern(
        #"(?:[(（]\s*(\#(labelNumber))\s*[)）]|(\#(labelNumber)|[IVXLCDM]+)(?![\p{Latin}\d]))"#
    )
    private static let connector = InformationText.pattern(
        #"\s*(?:[,，、]\s*(?:(?:and|or)\s+)?|(?:and|or|to)\s+|和|与|及|至|[-–—])\s*"#
    )
    private static let implied = InformationText.pattern(
        #"(?:\b(?:in|from|using|by|applying|combining|substituting|plugging|see|satisfies|into|with)\s+|参见|代入|根据|由)([(（]\#(labelNumber)[)）])"#
    )

    private static func objectMentions(_ text: String, scope: Int, section: Int, block: Int,
                                       labels: [Label: Int]) -> [PaperCitation] {
        let body = text as NSString
        var result: [PaperCitation] = []
        func append(_ kind: String, start: Int, numberAt: Int) {
            func anchored(_ expression: NSRegularExpression, at offset: Int) -> NSTextCheckingResult? {
                expression.firstMatch(in: text, options: .anchored,
                                      range: NSRange(location: offset, length: body.length - offset))
            }
            var position = numberAt
            var matchedEnd = numberAt
            var ids: [String] = []
            var previous: Int?
            var through = false
            var parenthesized = false
            parts: for part in 0..<32 {
                guard let match = anchored(value, at: position) else { break }
                let enclosed = match.range(at: 1).location != NSNotFound
                if !ids.isEmpty && parenthesized != enclosed { break }
                let number = body.substring(with: match.range(at: enclosed ? 1 : 2)).lowercased()
                var numbers = [number]
                if through {
                    guard let low = previous, let high = Int(number), high > low, high - low <= 100 else { return }
                    numbers = ((low + 1)...high).map(String.init)
                }
                for number in numbers {
                    let label = Label(article: scope, key: kind + "-" + number)
                    if labels[label] == nil {
                        // Never infer a partial range. A missing list sibling
                        // does not invalidate a fully labelled earlier item.
                        if through { return }
                        break parts
                    }
                    if !ids.contains(label.id) { ids.append(label.id) }
                }
                parenthesized = enclosed
                previous = Int(number)
                position = NSMaxRange(match.range)
                matchedEnd = position
                guard part < 31, let join = anchored(connector, at: position),
                      let next = anchored(value, at: NSMaxRange(join.range)),
                      (next.range(at: 1).location != NSNotFound) == enclosed else { break }
                let separator = body.substring(with: join.range).trimmingCharacters(in: .whitespaces).lowercased()
                through = ["-", "–", "—", "to", "至"].contains(separator)
                position = NSMaxRange(join.range)
            }
            guard !ids.isEmpty else { return }
            result.append(PaperCitation(sectionIndex: section, blockIndex: block,
                range: NSRange(location: start, length: matchedEnd - start), targets: ids))
        }
        for m in InformationText.matches(object, in: text) {
            let word = body.substring(with: m.range).lowercased().trimmingCharacters(in: .whitespaces)
            let kind: String
            if word.hasPrefix("fig") || word == "图" { kind = "figure" }
            else if word.hasPrefix("tab") || word == "表" { kind = "table" }
            else if word.hasPrefix("alg") || word == "算法" { kind = "algorithm" }
            else { kind = "equation" }
            append(kind, start: m.range.location, numberAt: NSMaxRange(m.range))
        }
        for m in InformationText.matches(implied, in: text) {
            let start = m.range(at: 1).location
            if !result.contains(where: { NSLocationInRange(start, $0.range) }) {
                append("equation", start: start, numberAt: start)
            }
        }
        return result
    }

    /// Resolve after reflow, when the article boundaries and paragraph offsets are final.
    static func resolve(_ sections: inout [PaperSection], information: PaperInformation?) -> Self? {
        let scopes = PaperInformation.articleIndices(in: sections)
        var candidates: [(Label, Target)] = []
        for (s, section) in sections.enumerated() where section.kind != .references {
            for (b, item) in (section.blocks ?? []).enumerated() {
                func register(_ key: String, _ kind: Kind, index: Int? = nil) {
                    let label = Label(article: scopes[s], key: key)
                    candidates.append((label, Target(id: label.id, kind: kind, sectionIndex: s,
                        blockIndex: b, equationIndex: index, regions: item.regions)))
                }
                if item.block.kind == .equation {
                    for (index, number) in (item.block.equationNumbers ?? []).enumerated() {
                        register("equation-" + number.value.lowercased(), .equation, index: index)
                    }
                } else if let key = item.identifier, let kind = Kind(rawValue: item.block.kind.rawValue),
                          key.hasPrefix(kind.rawValue + "-") {
                    register(key, kind)
                }
            }
        }
        let grouped = Dictionary(grouping: candidates, by: \.0)
        var labels: [Label: Int] = [:]
        var targets: [Target] = []
        var anchors: [Int: [Int: String]] = [:]
        for (label, target) in candidates where grouped[label]?.count == 1 {
            labels[label] = targets.count
            targets.append(target)
            if anchors[target.sectionIndex]?[target.blockIndex] == nil {
                anchors[target.sectionIndex, default: [:]][target.blockIndex] = target.id
            }
        }
        for entry in information?.bibliography ?? [] {
            guard let first = entry.occurrences.first else { continue }
            targets.append(Target(id: entry.id, kind: .bibliography, sectionIndex: first.sectionIndex,
                                  blockIndex: first.blockIndex, equationIndex: nil, regions: first.text.regions))
        }
        let indices = Dictionary(uniqueKeysWithValues: targets.enumerated().map { ($0.element.id, $0.offset) })
        let citations = Dictionary(grouping: information?.citations ?? [], by: \.sectionIndex)
        var mentions: [PaperCitation] = []
        for (s, section) in sections.enumerated() {
            guard var blocks = section.blocks else { continue }
            let byBlock = Dictionary(grouping: citations[s] ?? [], by: \.blockIndex)
            for (b, item) in blocks.enumerated() {
                var refs = item.references ?? []
                if section.kind != .references, item.block.kind == .paragraph || item.block.kind == .figure,
                   let text = item.block.text {
                    var links = byBlock[b] ?? []
                    // The printed figure number is a label, not a mention of itself.
                    if item.block.kind == .paragraph, !labels.isEmpty {
                        links += objectMentions(text, scope: scopes[s], section: s, block: b, labels: labels)
                    }
                    var end = 0
                    for link in links.sorted(by: { $0.range.location < $1.range.location }) {
                        guard link.range.location >= end, Range(link.range, in: text) != nil,
                              !link.targets.isEmpty, link.targets.allSatisfy({ indices[$0] != nil }),
                              !refs.contains(where: { NSIntersectionRange($0.range, link.range).length > 0 })
                        else { continue }
                        end = NSMaxRange(link.range)
                        for id in link.targets {
                            if let index = indices[id] { targets[index].backlinks.append(mentions.count) }
                        }
                        mentions.append(link)
                        // Legacy consumers register one identifier per block.
                        // The graph retains every individual tag in a shared display.
                        if link.targets.count == 1, let id = link.targets.first, let index = indices[id] {
                            let target = targets[index]
                            if target.kind != .bibliography,
                               let anchor = anchors[target.sectionIndex]?[target.blockIndex] {
                                refs.append(PaperReference(target: anchor, range: link.range))
                            }
                        }
                    }
                }
                let id = anchors[s]?[b]
                if id != item.identifier || refs.count != (item.references?.count ?? 0) {
                    blocks[b] = PaperArticleBlock(block: item.block, region: item.region, regions: item.regions,
                        identifier: id, references: refs.isEmpty ? nil : refs.sorted { $0.range.location < $1.range.location })
                }
            }
            sections[s] = PaperSection(kind: section.kind, heading: section.heading, level: section.level,
                                       startsArticle: section.startsArticle, blocks: blocks)
        }
        return targets.isEmpty ? nil : Self(targets: targets, mentions: mentions)
    }
}
