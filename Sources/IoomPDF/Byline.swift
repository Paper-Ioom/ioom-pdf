import Foundation
import CoreGraphics

/// Keep the original rows as evidence even when a name spans multiple lines.
struct Byline {
    var authors: [PaperAuthor] = []
    var rows: [TextLine] = []

    private static let overprint = InformationText.pattern(#"(\p{Han})\1"#)
    private static let brokenAddress = InformationText.pattern(#"(?<=\d)\s+\S+\s+\S+@\S+$"#)
    private static let affiliationNumbers = InformationText.pattern(
        #"([*∗†‡]?)\s*([1-9]\d{0,2}(?:\s*,\s*[1-9]\d{0,2})*)\s*(?:,\s*)?([*∗†‡✉]*)"#
    )
    private static let person = try! NSRegularExpression(
        pattern: #"^\p{Lu}[\p{L}\p{M}.’'\-]*(?:\s+(?:\p{Lu}[\p{L}\p{M}.’'\-]*|de|del|da|van|von|der|den|du|la|le|al|di|e)){1,7}$"#
    )
    static let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",，&"))

    /// Simulated bold can leave multiple copies within one CJK cell. Use
    /// the physical width of each run to retain real repeated characters.
    static func repairBylineGlyphs(_ lines: inout [TextLine], size: CGSize,
                                    characters: (CGRect) -> [SpatialCharacter]) {
        var accents = IndexSet()
        let hasContributorList = lines.contains { $0.text.lowercased().hasSuffix("contributors") }
        for i in lines.indices {
            let row = lines[i]
            if hasContributorList, row.text.count == 1, "ˇ¨´˜ˆ¸".contains(row.text),
               let target = lines.indices.first(where: { $0 != i && lines[$0].text.contains(",") && lines[$0].bounds.contains(row.bounds.center) }),
               let repaired = attachAccent(row, to: lines[target], characters: characters) {
                lines[target] = repaired
                accents.insert(i)
                continue
            }
            guard row.bounds.minY < size.height * 0.35,
                  InformationText.matches(overprint, in: row.text).count >= 2,
                  row.text.unicodeScalars.allSatisfy({ $0.isHanIdeograph || " ，、".unicodeScalars.contains($0) })
            else { continue }
            let glyphs = characters(row.bounds)
            guard glyphs.map(\.text).joined() == row.text.filter({ !$0.isWhitespace }) else { continue }
            let widths = glyphs.filter { $0.bounds.width > 1 }.map(\.bounds.width).sorted()
            guard !widths.isEmpty, widths[widths.count / 2] < row.bounds.height * 0.65 else { continue }
            let cell = widths[widths.count / 2] * 2
            var text = ""
            var rest = glyphs[...]
            while let first = rest.first {
                let run = rest.prefix { $0.text == first.text }
                let width = run.reduce(CGRect.null) { $0.union($1.bounds) }.width
                let count = max(1, min(run.count, Int((width / cell).rounded())))
                text += String(repeating: first.text, count: first.text == "，" ? 1 : count)
                rest = rest.dropFirst(run.count)
            }
            if let line = TextLine(text: text, bounds: row.bounds) { lines[i] = line }
        }
        for i in accents.reversed() { lines.remove(at: i) }
    }

    // A TeX accent can be emitted separately above the base letter. Confirm
    // the character stream and its position before combining them.
    private static func attachAccent(_ accent: TextLine, to row: TextLine,
                                     characters: (CGRect) -> [SpatialCharacter]) -> TextLine? {
        let glyphs = characters(row.bounds).filter {
            !($0.text == accent.text && accent.bounds.contains($0.bounds.center))
        }
        guard glyphs.map(\.text).joined() == row.text.filter({ !$0.isWhitespace }),
              let base = glyphs.firstIndex(where: { $0.bounds.contains(accent.bounds.center) && $0.text.first?.isLetter == true })
        else { return nil }
        let indices = row.text.indices.filter { !row.text[$0].isWhitespace }
        guard indices.indices.contains(base) else { return nil }
        var text = row.text
        text.insert(contentsOf: accent.text, at: indices[base])
        return TextLine(text: text, bounds: row.bounds, endsInSoftHyphen: row.endsInSoftHyphen)
    }

    static func named(_ name: String) -> Bool {
        !InformationText.matches(person, in: name).isEmpty && !isAuthorAffiliation(name)
    }

    static func emailAuthor(_ line: TextLine) -> PaperAuthor? {
        let text = line.text
        guard text.contains("@") else { return nil }
        if let author = authorNames(text).first, author.email != nil { return author }
        // A missing glyph can split the local part. Keep the numbered name
        // without trying to invent the missing email character.
        guard let match = InformationText.matches(brokenAddress, in: text).first,
              let range = Range(match.range, in: text) else { return nil }
        let names = authorNames(String(text[..<range.lowerBound]))
        return names.count == 1 && names[0].affiliationMarkers != nil ? names[0] : nil
    }

    static func joined(_ rows: [TextLine]) -> String {
        var result = ""
        for row in rows {
            if result.hasSuffix("-"), row.text.first?.isLowercase == true { result.removeLast() }
            else if !result.isEmpty && !result.hasSuffix("-") { result += " " }
            result += row.text
        }
        return normalizedAccents(result)
    }

    static func normalizedAccents(_ text: String) -> String {
        // TeX spacing accents precede the affected letter in the text stream.
        var result = ""
        var accent: Character?
        let marks: [Character: Character] = ["´": "\u{301}", "¨": "\u{308}", "\u{60}": "\u{300}",
                                             "˜": "\u{303}", "ˇ": "\u{30c}", "¸": "\u{327}", "ˆ": "\u{302}"]
        for c in text {
            if let mark = accent {
                result.append(c == "ı" ? "i" : c)
                result.append(mark)
                accent = nil
            } else if let mark = marks[c] {
                accent = mark
            } else { result.append(c) }
        }
        return result.precomposedStringWithCanonicalMapping
    }

    /// Consume whole names between affiliation markers, including optional
    /// equal-contribution symbols on either side of the superscript.
    static func numbered(_ text: String) -> [PaperAuthor] {
        var authors: [PaperAuthor] = []
        var start = text.startIndex
        for match in InformationText.matches(affiliationNumbers, in: text) {
            guard let range = Range(match.range, in: text),
                  let number = InformationText.capture(match, 2, in: text) else { return [] }
            var name = String(text[start..<range.lowerBound]).trimmingCharacters(in: separators)
            if name.lowercased().hasPrefix("and ") { name = String(name.dropFirst(4)) }
            guard named(name) else { return [] }
            let markers = number.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let notes = [1, 3].compactMap { InformationText.capture(match, $0, in: text) }.joined()
            authors.append(PaperAuthor(name: name, affiliationMarkers: markers,
                                       noteMarkers: notes.isEmpty ? nil : notes.map(String.init),
                                       isCorresponding: notes.contains("✉") ? true : nil, email: nil))
            start = range.upperBound
        }
        return text[start...].trimmingCharacters(in: separators).isEmpty ? authors : []
    }
}

extension PageLayout {
    /// Recover a heading from its position above a verified byline. It need
    /// not have a larger type size than the body.
    func titleAbove(_ first: TextLine) -> [Int]? {
        var result: [Int] = []
        var next = first
        for i in lines.indices.reversed() where lines[i].bounds.midY < first.bounds.minY {
            let line = lines[i]
            if line.bounds.height > size.height * 0.1 { continue }
            let gap = next.bounds.minY - line.bounds.maxY
            guard result.count < 5, line.text.count >= 4, !line.text.contains("@"),
                  line.bounds.height >= bodyHeight * 0.97, line.bounds.minY < size.height * 0.36,
                  abs(line.bounds.midX - size.width / 2) < size.width * 0.11,
                  gap > -line.bounds.height * 0.25, gap < bodyHeight * (result.isEmpty ? 5 : 2),
                  result.isEmpty || abs(line.bounds.height - next.bounds.height) < bodyHeight * 0.6,
                  !isAuthorAffiliation(line.text), !isRosterEnd(line.text) else { break }
            result.append(i)
            next = line
        }
        return result.isEmpty ? nil : Array(result.reversed())
    }

    func independentByline(before abstract: Int?, characters: (CGRect) -> [SpatialCharacter]) -> Byline? {
        let head = lines.prefix(abstract ?? lines.count).filter { $0.bounds.minY < size.height * 0.42 }
        guard !head.isEmpty else { return nil }
        if let names = bilingualRows(in: head) { return names }
        if let names = contactColumns(in: head, characters: characters) { return names }
        if let names = numberedRows(in: head) { return names }
        guard let anchor = head.first(where: { Byline.emailAuthor($0) != nil }),
              anchor.bounds.minY < size.height * 0.34 else { return institutionalRows(in: head) }
        var result = Byline()
        for row in lines where row.bounds.midY >= anchor.bounds.midY {
            if isRosterEnd(row.text) || row.bounds.minY - (result.rows.last ?? anchor).bounds.maxY > bodyHeight * 8 { break }
            guard abs(row.bounds.minX - anchor.bounds.minX) < 9, let person = Byline.emailAuthor(row) else { continue }
            result.rows.append(row)
            result.authors.append(person)
        }
        guard result.authors.count >= 3, result.authors.compactMap(\.email).count >= 2 else { return nil }
        return result
    }

    // A repeated name / institution pattern is sufficient even on papers
    // without a title in the text layer or a single email address.
    private func institutionalRows(in head: [TextLine]) -> Byline? {
        var names = Byline()
        for (i, line) in lines.enumerated() where i + 1 < lines.count {
            if isRosterEnd(line.text) || (names.rows.isEmpty && i >= head.count) { break }
            let institution = lines[i + 1]
            guard isAuthorAffiliation(institution.text), !isAuthorAffiliation(line.text),
                  abs(line.bounds.minX - institution.bounds.minX) < 10,
                  institution.bounds.minY - line.bounds.maxY < bodyHeight * 1.3,
                  line.bounds.height <= bodyHeight * 1.3 else { continue }
            let people = authorNames(line.text)
            guard people.count == 1, let person = people.first else { continue }
            if let previous = names.rows.last,
               abs(previous.bounds.minX - line.bounds.minX) > 10 ||
               line.bounds.minY - previous.bounds.maxY > bodyHeight * 6 { break }
            names.rows.append(line)
            names.authors.append(person)
        }
        return names.rows.count >= 2 ? names : nil
    }

    private func bilingualRows(in head: [TextLine]) -> Byline? {
        for (i, row) in head.enumerated() where row.text.contains("，") || row.text.contains(",") {
            guard row.text.unicodeScalars.contains(where: \.isHanIdeograph), !row.text.contains("@") else { continue }
            let normalized = row.text.replacingOccurrences(of: #",\s*(?=[*∗†‡])"#, with: "", options: .regularExpression)
            let chinese = authorNames(normalized)
            if chinese.count >= 2, chinese.allSatisfy({ $0.name.unicodeScalars.allSatisfy(\.isHanIdeograph) }),
               head.dropFirst(i + 1).prefix(3).contains(where: { isAuthorAffiliation($0.text) }) {
                return Byline(authors: chinese, rows: [row])
            }
            var result = Byline()
            for line in head.dropFirst(i) {
                let parts = line.text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let pairs = parts.compactMap { part -> PaperAuthor? in
                    guard let han = part.unicodeScalars.firstIndex(where: \.isHanIdeograph),
                          Byline.named(String(part[..<han]).trimmingCharacters(in: .whitespaces)) else { return nil }
                    return authorNames(String(part[han...])).first
                }
                guard pairs.count >= 2, parts.count == pairs.count else { break }
                result.rows.append(line)
                result.authors += pairs
            }
            if !result.authors.isEmpty { return result }
        }
        return nil
    }

    private func contactColumns(in head: [TextLine], characters: (CGRect) -> [SpatialCharacter]) -> Byline? {
        let mailbox = head.filter { $0.text.contains("}@") && $0.text.contains("{") }
        let count = mailbox.reduce(0) { $0 + $1.text.split(separator: ",").count }
        var result = Byline()
        for (index, row) in head.enumerated() where row.bounds.height < bodyHeight * 1.3 {
            if let first = mailbox.first, row.bounds.maxY >= first.bounds.minY { break }
            guard !isAuthorAffiliation(row.text), !row.text.contains(","), row.text.split(separator: " ").count >= 4 else { continue }
            // Without a shared address, require immediate institutional evidence
            // and verify the name in every cell, not just the total count.
            if mailbox.isEmpty {
                guard index + 1 < head.count, isAuthorAffiliation(head[index + 1].text),
                      (0...bodyHeight * 1.4).contains(head[index + 1].bounds.minY - row.bounds.maxY)
                else { continue }
            }
            let glyphs = characters(row.bounds).sorted { $0.bounds.minX < $1.bounds.minX }
            var cells: [[SpatialCharacter]] = []
            for glyph in glyphs {
                if let prior = cells.last?.last, glyph.bounds.minX - prior.bounds.maxX <= row.bounds.height * 0.75 {
                    cells[cells.count - 1].append(glyph)
                } else { cells.append([glyph]) }
            }
            let people = cells.map { authorNames(spatialText($0)) }
            guard cells.count >= 2, people.allSatisfy({ $0.count == 1 }) else { continue }
            result.rows.append(row)
            result.authors += people.flatMap { $0 }
        }
        guard !result.rows.isEmpty, mailbox.isEmpty || result.authors.count == count else { return nil }
        return result
    }

    private func numberedRows(in head: [TextLine]) -> Byline? {
        guard var start = head.first(where: {
            $0.text.filter(\.isNumber).count >= 3 && ($0.text.contains(",") || $0.text.contains("*")) && !isAuthorAffiliation($0.text)
                && $0.text.first?.isUppercase == true && !$0.text.contains("://") && !$0.text.contains("@")
        }) else { return nil }
        var rows: [TextLine] = []
        // A sidebar DOI can be merged into the first line of names. Recover
        // the original right-column fragment, leaving the DOI in place.
        if let previous = sourceLines.first(where: {
            let gap = start.bounds.minY - $0.bounds.maxY
            return (-3...bodyHeight).contains(gap) && abs($0.bounds.minX - start.bounds.minX) < 5
                && $0.text.contains(",") && Byline.numbered($0.text).count >= 2
        }) { start = previous }
        for line in [start] + lines.filter({ $0.bounds.midY > start.bounds.midY }) {
            if abs(line.bounds.minX - start.bounds.minX) > 24 { continue }
            if line.bounds.minY - (rows.last ?? start).bounds.maxY > bodyHeight || isAuthorAffiliation(line.text)
                || line.text.contains("@") || isRosterEnd(line.text) { break }
            guard line.text.contains(where: \.isNumber) else { break }
            rows.append(line)
        }
        let names = Byline.numbered(Byline.joined(rows))
        return names.count >= 4 ? Byline(authors: names, rows: rows) : nil
    }
}
