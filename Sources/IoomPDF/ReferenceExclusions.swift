import Foundation

/// Blocks excluded only from bibliography occurrences. Their article text and ordering stay intact.
struct ReferenceExclusions {
    private static let affiliation = InformationText.pattern(#"^(?:Author\s+)?Affiliations?\s*:$"#)
    private static let contact = InformationText.pattern(
        #"\bE-?mail\s*:\s*[\p{L}\d._%+’-]+@[\p{L}\d.-]+\.[\p{L}]{2,}\b"#
    )
    private static let publishingLine = InformationText.pattern(
        #"^(?:Journal\s+of\b|Volume\s+\d|Published\s+by\b|Copyright\b|Submitted\s*:|Accepted\s*:|https?://)"#
    )
    private static let supplement = InformationText.pattern(
        #"^(?:Supplementary|Supplemental|Supporting)\s+(?:Materials?|Information)\s*:\s*(.+)$"#
    )

    private struct Folio: Hashable {
        let article: Int
        let text: String
        let offset: Int
        let trailing: Bool
    }
    private var ignored: [Int: Set<Int>] = [:]

    init(sections: [PaperSection], articleIndices: [Int], pageSizes: [CGSize], articleTitle: String?) {
        // A folio from only one bibliography page can still be corroborated by multiple body pages.
        var folios: [Folio: [PaperRegion]] = [:]
        var mastheads: [Int: [String: [PaperRegion]]] = [:]
        for (i, section) in sections.enumerated() where section.kind != .references {
            for block in section.blocks ?? [] {
                if let key = Self.mastheadKey(block, pageSizes: pageSizes) {
                    mastheads[articleIndices[i], default: [:]][key, default: []].append(block.region)
                }
                if let key = Self.folio(block, article: articleIndices[i], sizes: pageSizes) {
                    folios[key, default: []].append(block.region)
                }
            }
        }
        for (i, section) in sections.enumerated() where section.kind == .references {
            let blocks = section.blocks ?? []
            for (j, block) in blocks.enumerated() {
                if Self.startsContactTail(j, in: blocks) {
                    ignored[i, default: []].formUnion(j..<blocks.count)
                    break
                }
                if let key = Self.mastheadKey(block, pageSizes: pageSizes),
                   mastheads[articleIndices[i]]?[key]?.contains(where: {
                       $0.pageIndex != block.region.pageIndex && abs($0.bounds.minX - block.region.bounds.minX) < 4
                           && abs($0.bounds.minY - block.region.bounds.minY) < 4
                   }) == true {
                    ignored[i, default: []].insert(j)
                } else if articleIndices[i] == 0, Self.isSupplementHeader(block, title: articleTitle, sizes: pageSizes) {
                    ignored[i, default: []].insert(j)
                } else if let key = Self.folio(block, article: articleIndices[i], sizes: pageSizes),
                          let candidates = folios[key] {
                    let pages = Set(candidates.lazy.filter {
                        $0.pageIndex != block.region.pageIndex && abs($0.bounds.minX - block.region.bounds.minX) <= 4
                            && abs($0.bounds.minY - block.region.bounds.minY) <= 4
                    }.map(\.pageIndex))
                    if pages.count >= 2 { ignored[i, default: []].insert(j) }
                }
            }
        }
    }

    func contains(section: Int, block: Int) -> Bool {
        ignored[section]?.contains(block) == true
    }

    private static func mastheadKey(_ item: PaperArticleBlock, pageSizes: [CGSize]) -> String? {
        let region = item.region
        guard item.block.kind == .paragraph, pageSizes.indices.contains(region.pageIndex),
              region.bounds.maxY < pageSizes[region.pageIndex].height * 0.10,
              let text = item.block.text, text.count >= 18 else { return nil }
        var words = text.lowercased().split(separator: " ")[...]
        // OCR may vary a short logo printed above the same masthead.
        if words.count >= 5, let first = words.first, first.count <= 5 { words = words.dropFirst() }
        return words.joined(separator: " ")
    }

    private static func folio(_ block: PaperArticleBlock, article: Int, sizes: [CGSize]) -> Folio? {
        let region = block.region
        guard block.block.kind == .paragraph, sizes.indices.contains(region.pageIndex),
              region.bounds.maxY <= sizes[region.pageIndex].height * 0.13,
              let text = block.block.text, (8...120).contains(text.count) else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 3 else { return nil }
        for trailing in [true, false] {
            let token = trailing ? words.last : words.first
            guard let token, token.count <= 5, token.allSatisfy(\.isNumber), let number = Int(token) else { continue }
            let name = (trailing ? words.dropLast() : words.dropFirst()).joined(separator: " ")
            guard name.count >= 8 else { continue }
            return Folio(article: article, text: InformationText.identity(name), offset: number - region.pageIndex, trailing: trailing)
        }
        return nil
    }

    private static func isSupplementHeader(_ block: PaperArticleBlock, title: String?, sizes: [CGSize]) -> Bool {
        let r = block.region
        guard block.block.kind == .paragraph, r.pageIndex > 0, sizes.indices.contains(r.pageIndex),
              let title, title.count >= 12, let text = block.block.text, text.count <= 220 else { return false }
        let size = sizes[r.pageIndex]
        guard r.bounds.maxY < size.height * 0.10, abs(r.bounds.midX - size.width * 0.5) < size.width * 0.08,
              let subject = InformationText.captures(supplement, in: text, group: 1).first else { return false }
        return InformationText.identity(subject) == InformationText.identity(title)
    }

    private static func startsContactTail(_ index: Int, in blocks: [PaperArticleBlock]) -> Bool {
        let label = blocks[index]
        guard index > 0, blocks.count - index <= 7, label.block.kind == .paragraph, let text = label.block.text,
              !InformationText.matches(affiliation, in: text.trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty
        else { return false }
        let prev = blocks[index - 1].region
        let r = label.region
        guard prev.pageIndex == r.pageIndex, r.bounds.minY - prev.bounds.maxY >= r.bounds.height else { return false }
        let tail = blocks[(index + 1)...]
        guard tail.allSatisfy({ $0.region.pageIndex == r.pageIndex && $0.block.kind == .paragraph }),
              let address = tail.prefix(2).firstIndex(where: {
                  !InformationText.matches(contact, in: $0.block.text ?? "").isEmpty
              }) else { return false }
        return blocks[(address + 1)...].allSatisfy {
            !InformationText.matches(publishingLine, in: $0.block.text ?? "").isEmpty
        }
    }
}
