import CoreGraphics
import Foundation

/// A PDF selection can include text on both sides of a gutter. Recover
/// the split only when both halves account for the complete printed row.
enum AddressColumns {
    static func separate(_ rows: inout [TextLine], width: CGFloat,
                         characters: (CGRect) -> [SpatialCharacter]) {
        let mid = width / 2
        let candidates = rows.indices.filter {
            rows[$0].bounds.width > width * 0.72 && rows[$0].bounds.height < 24 &&
                isAuthorAffiliation(rows[$0].text) &&
                rows[$0].text.range(of: #"\p{L}\d{1,3} +\p{Lu}"#, options: .regularExpression) != nil
        }
        guard !candidates.isEmpty, rows.lazy.filter({ $0.bounds.maxX < mid }).prefix(6).count == 6,
              rows.lazy.filter({ $0.bounds.minX > mid }).prefix(6).count == 6,
              rows.lazy.filter({ $0.text.first?.isNumber == true && isAuthorAffiliation($0.text) }).prefix(4).count == 4
        else { return }

        for i in candidates.reversed() {
            let line = rows[i]
            let glyphs = characters(line.bounds)
            let left = glyphs.filter { $0.bounds.midX < mid }
            let right = glyphs.filter { $0.bounds.midX >= mid }
            let a = left.reduce(CGRect.null) { $0.union($1.bounds) }
            let b = right.reduce(CGRect.null) { $0.union($1.bounds) }
            guard !left.isEmpty, !right.isEmpty else { continue }
            let prefix = left.map(\.text).joined()
            let suffix = right.map(\.text).joined()
            guard line.text.filter({ !$0.isWhitespace }) == prefix + suffix else { continue }
            var boundary = line.text.startIndex
            for _ in prefix {
                if boundary < line.text.endIndex && line.text[boundary].isWhitespace {
                    boundary = line.text.index(after: boundary)
                }
                guard boundary < line.text.endIndex else { break }
                boundary = line.text.index(after: boundary)
            }
            guard boundary < line.text.endIndex, line.text[boundary].isWhitespace,
                  let first = TextLine(text: String(line.text[..<boundary]), bounds: a),
                  let second = TextLine(text: String(line.text[boundary...]), bounds: b) else { continue }
            rows.replaceSubrange(i...i, with: [first, second])
        }
    }
}
