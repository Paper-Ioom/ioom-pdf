import Foundation
import CoreGraphics

extension BylineLayout {
    private static let symbols = "∗*†‡§#⇤♡△♢◦αβγδεζηθικλμµνξοπρστυφχψω"
    private static let definition = try! NSRegularExpression(
        pattern: #"(?:^|[\s,])([1-9]\d{0,2}|[\#(symbols)])\s*(?=\p{Lu})"#)
    private static let names = try! NSRegularExpression(
        pattern: #"\s*,\s*(?=(?:and )?\p{Lu})|(?<=[\#(symbols)])\s+(?=\p{Lu})"#)
    private static let tag = try! NSRegularExpression(pattern: #"\d+|[\#(symbols)]"#)
    private static let suffix = try! NSRegularExpression(pattern: #"[,\s\d\#(symbols)]+$"#)

    /// Resolve the printed legend first. A dagger is an institution only
    /// when the legend defines it. Leave unmarked contributors unresolved.
    static func labeled(_ rows: [TextLine], page: Int, cover: String?,
                        characters: (CGRect) -> [SpatialCharacter]) -> Self? {
        guard cover != nil || rows.prefix(3).contains(where: { line in
            line.text.contains { symbols.contains($0) }
        }) else { return nil }
        guard let start = rows.indices.dropFirst().first(where: { i in
            let value = rows[i].text
            guard let initial = value.first, !value.contains("@") else { return false }
            if symbols.contains(initial) || initial.isNumber {
                return definition.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))?.range.location == 0
            }
            return cover != nil && (isAuthorAffiliation(value) ||
                (value.prefix(while: { !$0.isWhitespace }).allSatisfy(\.isUppercase) &&
                    value.contains(where: { symbols.contains($0) })))
        }) else { return nil }
        let source = rows[..<start].filter { !$0.text.contains("@") }
        guard !source.isEmpty else { return nil }
        var result = Self(page: page)
        var definitions: [String: Int] = [:]
        var fallback: Int?
        for row in rows[start...] {
            let value = row.text
            if value.contains("@") || isRosterEnd(value) { break }
            let markers = InformationText.matches(definition, in: value)
            if markers.isEmpty {
                // Some legends put symbols after names and institutions.
                guard let end = value.trimmingCharacters(in: Byline.separators).last,
                      symbols.contains(end) else { break }
                var text = ""
                for c in value {
                    if symbols.contains(c) {
                        let address = text.trimmingCharacters(in: Byline.separators)
                        guard !address.isEmpty, definitions[String(c)] == nil else { return nil }
                        definitions[String(c)] = result.append(address, rows: [row], marker: String(c))
                        text = ""
                    } else { text.append(c) }
                }
            } else {
                var remainder = value.endIndex
                var entries: [(String, String)] = []
                for mark in markers.reversed() {
                    guard let range = Range(mark.range, in: value),
                          let token = InformationText.capture(mark, 1, in: value) else { return nil }
                    let address = value[range.upperBound..<remainder].trimmingCharacters(in: Byline.separators)
                    guard !address.isEmpty, !address.localizedCaseInsensitiveContains("contribut") else { return nil }
                    entries.append((token.precomposedStringWithCompatibilityMapping, address))
                    remainder = range.lowerBound
                }
                if remainder > value.startIndex {
                    let shared = String(value[..<remainder])
                    guard cover?.contains(shared) == true, fallback == nil else { return nil }
                    fallback = result.append(shared, rows: [row])
                }
                for (marker, address) in entries.reversed() {
                    guard definitions[marker] == nil else { return nil }
                    definitions[marker] = result.append(address, rows: [row], marker: marker)
                }
            }
            result.addressRows.append(row)
        }
        guard result.addresses.count >= 2,
              cover != nil || definitions.keys.contains(where: { $0.first?.isNumber == false })
                || source.contains(where: { $0.text.contains("⇤") }),
              result.addresses.contains(where: { isAuthorAffiliation($0.name.text) }) ||
                cover.map({ raw in result.addresses.allSatisfy { raw.contains($0.name.text) } }) == true else { return nil }
        var referenced = Set<String>()
        let candidates = cover?.components(separatedBy: CharacterSet(charactersIn: ",;")).flatMap {
            $0.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }
        } ?? []
        for row in source {
            var text = row.text.trimmingCharacters(in: Byline.separators)
            if fallback != nil && !text.contains(",") {
                // A proceedings cover sometimes supplies the missing column
                // breaks. Validate every segment against the printed row.
                for name in candidates where Byline.named(name) && text.contains(" " + name) {
                    text = text.replacingOccurrences(of: " " + name, with: ", " + name)
                }
            }
            let pieces = names.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                         withTemplate: ";").split(separator: ";")
            for piece in pieces {
                var name = String(piece).trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("and ") { name.removeFirst(4) }
                var tokens: [String] = []
                if let match = suffix.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                   let range = Range(match.range, in: name) {
                    let tail = String(name[range])
                    tokens = InformationText.captures(tag, in: tail).map(\.precomposedStringWithCompatibilityMapping)
                    name.removeSubrange(range)
                }
                if let cover, !cover.contains(name) { return nil }
                if name.split(separator: " ").count >= 4, !text.contains(","), cover == nil {
                    if let extra = separateCells(name, in: row, characters: characters) {
                        result.byline.authors.append(PaperAuthor(name: extra.0, affiliationMarkers: nil,
                                                                noteMarkers: nil, isCorresponding: nil, email: nil))
                        name = extra.1
                    }
                }
                guard Byline.named(name) || (cover?.contains(name) == true && name.contains(" (") && name.contains(") "))
                else { return nil }
                var codes: [String] = []
                var notes: [String] = []
                for t in tokens {
                    if definitions[t] != nil { codes.append(t) }
                    else if t.first?.isNumber == true {
                        let digits = t.map(String.init)
                        guard digits.allSatisfy({ definitions[$0] != nil }) else { return nil }
                        codes += digits
                    } else { notes.append(t) }
                }
                var seen: Set<String> = []
                codes = codes.filter { seen.insert($0).inserted }
                referenced.formUnion(codes)
                let indices = codes.isEmpty ? [fallback].compactMap { $0 } : codes.compactMap { definitions[$0] }
                result.byline.authors.append(PaperAuthor(name: name, affiliationMarkers: codes.isEmpty ? nil : codes,
                    affiliationIndices: indices.isEmpty ? nil : indices, noteMarkers: notes.isEmpty ? nil : notes,
                    isCorresponding: nil, email: nil))
            }
        }
        guard result.byline.authors.count >= 2, referenced == Set(definitions.keys) else { return nil }
        result.byline.rows = source
        return result
    }

    private static func separateCells(_ name: String, in row: TextLine,
                                      characters: (CGRect) -> [SpatialCharacter]) -> (String, String)? {
        let glyphs = characters(row.bounds).sorted { $0.bounds.minX < $1.bounds.minX }
        for (a, b) in zip(glyphs, glyphs.dropFirst()) where b.bounds.minX - a.bounds.maxX > row.bounds.height * 0.42 {
            let left = spatialText(glyphs.prefix { $0.bounds.minX < b.bounds.minX }.map { $0 })
            guard name.hasPrefix(left + " "), Byline.named(left) else { continue }
            let right = String(name.dropFirst(left.count + 1))
            if Byline.named(right) { return (left, right) }
        }
        return nil
    }
}
