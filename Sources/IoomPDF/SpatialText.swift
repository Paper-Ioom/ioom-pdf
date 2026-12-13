import CoreGraphics
import Foundation
import PDFKit

struct SpatialCharacter {
    let text: String
    let bounds: CGRect
    let followsSpace: Bool
    let offset: Int
}

func spatialCharacters(on page: PDFPage, geometry: PageGeometry, in region: CGRect? = nil) -> [SpatialCharacter] {
    guard let source = page.string as NSString? else { return [] }
    let end = min(page.numberOfCharacters, source.length)
    let visible = region ?? geometry.bounds
    let ranges: [NSRange]
    if let region {
        guard let selection = page.selection(for: geometry.pdfRect(region)) else { return [] }
        ranges = (0..<selection.numberOfTextRanges(on: page)).map { selection.range(at: $0, on: page) }
            .sorted { $0.location < $1.location }
    } else {
        ranges = [NSRange(location: 0, length: end)]
    }
    var result: [SpatialCharacter] = []
    var offset = 0
    for range in ranges where range.location < end {
        offset = max(offset, range.location)
        let limit = min(NSMaxRange(range), end)
        while offset < limit {
            let cluster = source.rangeOfComposedCharacterSequence(at: offset)
            let text = source.substring(with: cluster)
            defer { offset = NSMaxRange(cluster) }
            guard !text.allSatisfy(\.isWhitespace), let selected = page.selection(for: cluster) else { continue }
            let bounds = geometry.upright(selected.bounds(for: page))
            guard bounds.isFiniteRegion, visible.contains(bounds.center) else { continue }
            let start = cluster.location
            let followsSpace = start > 0 && UnicodeScalar(source.character(at: start - 1))
                .map(CharacterSet.whitespaces.contains) == true
            result.append(SpatialCharacter(text: text, bounds: bounds, followsSpace: followsSpace, offset: start))
        }
    }
    return result
}

func spatialText(_ characters: [SpatialCharacter]) -> String {
    spatialChunks(characters).map(\.text).joined()
}

func spatialChunks(_ characters: [SpatialCharacter]) -> [(text: String, glyph: SpatialCharacter)] {
    var previous: SpatialCharacter?
    return characters.map { character in
        var prefix = ""
        if let previous {
            let wrap = character.bounds.minX < previous.bounds.minX - 10
                && character.bounds.midY - previous.bounds.midY > 7
            let gap = character.bounds.minX - previous.bounds.maxX
            if wrap || character.followsSpace || gap > max(1.4, character.bounds.height * 0.32) {
                prefix = " "
            }
        }
        previous = character
        return (prefix + character.text, character)
    }
}
