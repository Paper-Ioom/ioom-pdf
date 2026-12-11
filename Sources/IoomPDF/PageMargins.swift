import CoreGraphics
import Foundation

enum PageMargins {
    private static let publication = try! NSRegularExpression(
        pattern: #"\b(?:vol\.?\s*\d|proc\.|proceedings|journal|issn\b|https?://|doi\b)"#,
        options: .caseInsensitive
    )

    private static let deliveryNotice = InformationText.pattern(
        #"^(?:Downloaded from\s+https?://\S+\s+on\s+\S|Downloaded by\s+.+?\s+(?:on\s+|from\s+https?://)|Accessed from\s+https?://\S+\s+on\s+\S)"#
    )

    private static let journalFolio = InformationText.pattern(
        #"^\d{1,5}\s+[\p{Han}\s]{3,35}\s+(?:19|20)\d{2}\s*[,，]\s*\d{1,3}\s*[（(]\s*\d{1,3}\s*[）)]$"#
    )

    static func extract(from lines: inout [TextLine], repeated: [TextLine], pageIndex: Int,
                        size: CGSize, scanned: Bool) -> [PaperMargin] {
        var margins: [PaperMargin] = []
        func add(_ line: TextLine, as kind: PaperMargin.Kind) {
            margins.append(PaperMargin(kind: kind, text: line.text,
                                       region: PaperRegion(pageIndex: pageIndex, bounds: line.bounds)))
        }
        for line in repeated {
            add(line, as: line.bounds.midY < size.height / 2 ? .header : .footer)
        }

        var removed: Set<Int> = []
        if scanned {
            for top in [true, false] {
                let edge = lines.indices.filter { index in
                    let y = lines[index].bounds.midY / size.height
                    return top ? y < 0.14 : y > 0.86
                }
                guard let outside = (top ? edge.min(by: earlier) : edge.max(by: earlier)) else { continue }
                let reference = lines[outside].bounds
                let row = edge.filter { abs(lines[$0].bounds.midY - reference.midY) <= 4 }
                let parts = row.sorted { lines[$0].bounds.minX < lines[$1].bounds.minX }
                guard let first = parts.first, let last = parts.last,
                      first != last, lines[last].bounds.maxX - lines[first].bounds.minX > size.width * 0.42,
                      parts.contains(where: { hasPublicationCue(lines[$0].text) }),
                      isFolio(lines[first].text) || isFolio(lines[last].text) else { continue }
                for index in parts {
                    add(lines[index], as: isFolio(lines[index].text) ? .pageNumber : top ? .header : .footer)
                    removed.insert(index)
                }
            }
        }
        var excludedFromNative: Set<Int> = []
        for index in lines.indices where !removed.contains(index) {
            let line = lines[index]
            let y = line.bounds.midY / size.height
            if (y < 0.075 || y > 0.925), !InformationText.matches(deliveryNotice, in: line.text).isEmpty {
                add(line, as: .boilerplate)
                removed.insert(index)
                excludedFromNative.insert(index)
            } else if y < 0.10, !InformationText.matches(journalFolio, in: line.text).isEmpty {
                add(line, as: .header)
                removed.insert(index)
                excludedFromNative.insert(index)
            }
        }
        // A folio can stand on its own at the edge, including in a short extract.
        for index in lines.indices where !removed.contains(index) && PageLayout.isPageNumber(lines[index], height: size.height) {
            let candidate = lines[index]
            guard !lines.indices.contains(where: { other in
                other != index && !removed.contains(other)
                    && abs(lines[other].bounds.midY - candidate.bounds.midY) < 4
            }) else { continue }
            add(candidate, as: .pageNumber)
            removed.insert(index)
        }
        // The native layout has always filtered folios when composing text blocks.
        // Keep its original line input for equation and figure geometry.
        let excluded = scanned ? removed : excludedFromNative
        if !excluded.isEmpty {
            lines = lines.enumerated().compactMap { excluded.contains($0.offset) ? nil : $0.element }
        }
        return margins.sorted {
            if abs($0.region.bounds.midY - $1.region.bounds.midY) < 0.001 {
                return $0.region.bounds.minX < $1.region.bounds.minX
            }
            return $0.region.bounds.midY < $1.region.bounds.midY
        }

        func earlier(_ a: Int, _ b: Int) -> Bool { lines[a].bounds.midY < lines[b].bounds.midY }
    }

    private static func isFolio(_ value: String) -> Bool {
        value.count <= 5 && value.allSatisfy(\.isNumber)
    }

    private static func hasPublicationCue(_ value: String) -> Bool {
        publication.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
}
