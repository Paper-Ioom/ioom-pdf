import CoreGraphics
import Foundation
import PDFKit

struct SpatialCharacter {
    let text: String
    let bounds: CGRect
    let followsSpace: Bool
    let offset: Int
}

func spatialCharacters(on page: PDFPage, geometry: PageGeometry) -> [SpatialCharacter] {
    guard let source = page.string as NSString? else { return [] }
    var result: [SpatialCharacter] = []
    var offset = 0
    let end = min(page.numberOfCharacters, source.length)
    while offset < end {
        let cluster = source.rangeOfComposedCharacterSequence(at: offset)
        let text = source.substring(with: cluster)
        defer { offset = NSMaxRange(cluster) }
        guard !text.allSatisfy(\.isWhitespace) else { continue }
        guard let selected = page.selection(for: cluster) else { continue }
        let bounds = geometry.upright(selected.bounds(for: page))
        guard bounds.isFiniteRegion, geometry.bounds.contains(bounds.center) else { continue }
        let followsSpace = offset > 0 && UnicodeScalar(source.character(at: offset - 1))
            .map(CharacterSet.whitespaces.contains) == true
        result.append(SpatialCharacter(text: text, bounds: bounds, followsSpace: followsSpace, offset: offset))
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
