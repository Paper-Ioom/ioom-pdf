import Foundation

struct WordReflow {
    private static let dictionary = try? Data(contentsOf: URL(fileURLWithPath: "/usr/share/dict/words"),
                                              options: .mappedIfSafe)
    private let observed: Set<String>

    init(_ texts: [String]) {
        var words: Set<String> = []
        for text in texts { Self.collectWords(in: text, into: &words) }
        observed = words
    }

    /// Match [A-Za-z]+(?:-[A-Za-z]+)* without allocating an array of
    /// regex matches for each line. A hyphen must join two letter runs.
    private static func collectWords(in text: String, into words: inout Set<String>) {
        let bytes = text.utf8
        var i = bytes.startIndex
        while i < bytes.endIndex {
            guard isLetter(bytes[i]) else { bytes.formIndex(after: &i); continue }
            let start = i
            repeat {
                bytes.formIndex(after: &i)
                if i < bytes.endIndex, bytes[i] == 45 {
                    let next = bytes.index(after: i)
                    if next < bytes.endIndex && isLetter(bytes[next]) { i = next }
                }
            } while i < bytes.endIndex && isLetter(bytes[i])
            // As with Range(NSRange, in:), never split a composed character.
            guard bytes.distance(from: start, to: i) >= 4,
                  start.samePosition(in: text) != nil, i.samePosition(in: text) != nil else { continue }
            words.insert(text[start..<i].lowercased())
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    func join(_ lines: [TextLine]) -> String {
        guard let first = lines.first else { return "" }
        var joined = first.text
        var previous = first
        for line in lines.dropFirst() {
            let crossesLine = line.bounds.midY - previous.bounds.midY > 2
            if crossesLine, let repaired = repair(joined, next: line.text, soft: previous.endsInSoftHyphen) {
                joined = repaired.previous + repaired.next
            } else if crossesLine, let left = previous.text.last, let right = line.text.first,
                      left.unicodeScalars.first?.isHanIdeograph == true,
                      right.unicodeScalars.first?.isHanIdeograph == true {
                joined += line.text
            } else {
                joined += " " + line.text
            }
            previous = line
        }
        return joined
    }

    /// Returns the previous text (including the completed leading word and punctuation)
    /// and what remains of the following line. The remainder retains its leading whitespace.
    func repair(_ previous: String, next: String, soft: Bool = false,
                requireEvidence: Bool = false) -> (previous: String, next: String)? {
        guard soft || previous.last == "-" || previous.last == "‐" else { return nil }
        let base = soft ? previous[...] : previous.dropLast()
        let left = base.reversed().prefix { Self.isLatinLetter($0) || $0 == "-" || $0 == "‐" }
        let right = next.prefix(while: Self.isLatinLetter)
        guard left.count >= 2, right.count >= (soft ? 1 : 2), left.first.map(Self.isLatinLetter) == true else {
            return nil
        }

        let leftWord = String(left.reversed()).lowercased()
        let rightWord = right.lowercased()
        let whole = leftWord + rightWord
        let knownCompound = observed.contains(leftWord + "-" + rightWord)
        let deliberateCompound = leftWord.contains("-") || leftWord.contains("‐") || knownCompound
        // Keep compounds with productive prefixes when both spellings are plausible.
        let hasPrefix = ["anti", "co", "de", "non", "post", "pre", "re", "self", "semi", "sub"].contains(leftWord)
        let protectedPrefix = hasPrefix && (observed.contains(rightWord) || Self.recognizesEnglishWord(rightWord))
        let unmarked = right.first?.isLowercase == true && !deliberateCompound
            && (observed.contains(whole) || (!protectedPrefix && Self.recognizesEnglishWord(whole)))
        if requireEvidence, !soft, !unmarked, !knownCompound { return nil }
        let prefix = soft || unmarked ? String(base) : previous
        let punctuation = next.dropFirst(right.count).prefix { ".,;:!?)]}’”".contains($0) }
        return (prefix + right + punctuation, String(next.dropFirst(right.count + punctuation.count)))
    }

    private static func isLatinLetter(_ char: Character) -> Bool {
        guard let value = char.asciiValue else { return false }
        return isLetter(value)
    }

    private static func recognizesEnglishWord(_ word: String) -> Bool {
        if dictionaryContains(word) { return true }
        guard word.count >= 6 else { return false }
        let endings = ["ing", "ed", "es", "s"]
        for ending in endings where word.hasSuffix(ending) {
            let stem = word.dropLast(ending.count)
            if stem.count < 3 { continue }
            if dictionaryContains(String(stem)) { return true }
            if (ending == "ed" || ending == "ing"), dictionaryContains(stem + "e") { return true }
        }
        return false
    }

    private static func dictionaryContains(_ word: String) -> Bool {
        guard let dictionary else { return false }
        let key = Array(word.utf8)
        return dictionary.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var start = 0
            var end = bytes.count
            while start < end {
                var left = start + (end - start) / 2
                while left > start && bytes[left - 1] != 10 { left -= 1 }
                var right = left
                while right < end && bytes[right] != 10 { right += 1 }
                let length = right - left
                var comparison = length - key.count
                for index in 0..<min(length, key.count) {
                    let character = bytes[left + index]
                    let lower = (65...90).contains(character) ? character + 32 : character
                    if lower != key[index] {
                        comparison = Int(lower) - Int(key[index])
                        break
                    }
                }
                if comparison == 0 { return true }
                if comparison < 0 {
                    start = right + 1
                } else {
                    end = left
                }
            }
            return false
        }
    }
}

extension Unicode.Scalar {
    var isHanIdeograph: Bool {
        switch value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x323AF:
            return true
        default:
            return false
        }
    }
}
