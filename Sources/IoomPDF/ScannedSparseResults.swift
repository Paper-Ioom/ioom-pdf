import CoreGraphics
import Foundation

/// Ablation tables often state every value once, then show only what changed.
/// Use that complete record as the column map. A label centered between two
/// rules belongs to the whole section, even if it lies between baselines.
enum ScannedSparseResults {
    static func recognize(in frame: CGRect, lines: [TextLine], rules rawRules: [CGFloat]) -> PaperTable? {
        guard (5...256).contains(rawRules.count), frame.height > 0, frame.width > 0 else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard (4...1024).contains(local.count) else { return nil }
        let band = ScanBand(local)
        let h = band.height
        // A thick rule can produce several adjacent detections.
        var rules: [CGFloat] = []
        for y in rawRules {
            if let last = rules.last, y >= last, y - last < 0.5 * h { continue }
            rules.append(y)
        }
        guard (5...128).contains(rules.count), band.words.count <= 2048, rules[0] >= frame.minY, rules.last! <= frame.maxY,
              zip(rules, rules.dropFirst()).allSatisfy({ $1 - $0 >= h }) else { return nil }

        // ScanBand supplies x order inside each section. Keep all words, or
        // defer to the image fallback if the crop is ambiguous.
        var sections = Array(repeating: [TextLine](), count: rules.count - 1)
        for word in band.words where word.text != "|" {
            guard frame.contains(word.bounds.center),
                  let end = rules.firstIndex(where: { $0 > word.bounds.midY }), end > 0 else { return nil }
            sections[end - 1].append(word)
        }
        let reference = sections[1]
        guard (6...32).contains(reference.count), !ScanBand.number(reference[0].text),
              reference.dropFirst().allSatisfy({ ScanBand.number($0.text) }),
              tableBaselines(reference, tolerance: 0.7 * h, bounds: \.bounds).count == 1 else { return nil }
        let anchors = reference.map(\.bounds.midX)
        guard zip(anchors, anchors.dropFirst()).allSatisfy({ $1 - $0 > 2 * h }) else { return nil }
        let cuts = zip(anchors, anchors.dropFirst()).map { ($0 + $1) / 2 }
        func column(_ word: TextLine) -> Int {
            cuts.firstIndex(where: { $0 > word.bounds.midX }) ?? anchors.count - 1
        }
        let headings = Dictionary(grouping: sections[0], by: column)
        var header: [PaperTable.Cell] = []
        for i in anchors.indices {
            let lines = tableBaselines(headings[i] ?? [], tolerance: h * 0.6, bounds: \.bounds)
            guard lines.count <= 3, i == 0 || !lines.isEmpty else { return nil }
            let words = lines.flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
            let label = cell(words)
            if let box = label.bounds, abs(box.midX - anchors[i]) > h { return nil }
            header.append(label)
        }

        func bounds(_ words: [TextLine]) -> CGRect {
            words.reduce(CGRect.null) { $0.union($1.bounds) }
        }
        var rows = [
            PaperTable.Row(cells: header, role: .header, bounds: bounds(sections[0])),
            PaperTable.Row(cells: reference.map { cell([$0]) }, role: .data, bounds: bounds(reference))
        ]
        var groups = 0, sparse = 0, damaged = 0
        var shared = Set(anchors.indices.dropFirst())
        for index in sections.indices.dropFirst(2) {
            let section = sections[index]
            let labels = section.prefix { column($0) == 0 }
            guard labels.count == 1, let label = labels.first, !ScanBand.number(label.text),
                  abs(label.bounds.midX - anchors[0]) <= h,
                  abs(label.bounds.midY - (rules[index] + rules[index + 1]) / 2) <= h else { return nil }
            let records = tableBaselines(Array(section.dropFirst()), tolerance: 0.7 * h, bounds: \.bounds)
            guard !records.isEmpty, rows.count + records.count <= 160 else { return nil }
            if records.count > 1 { groups += 1 }
            for (offset, record) in records.enumerated() {
                let words = record.sorted { $0.bounds.minX < $1.bounds.minX }
                let prefix = words.prefix { !ScanBand.number($0.text) }
                let phrase = prefix.count >= 2 ? prefix : words.prefix(0)
                let numbers = words.dropFirst(phrase.count)
                guard numbers.count >= 2, let first = numbers.first else { return nil }
                var values: [Int: TextLine] = [:]
                var uncertain = false
                for word in numbers {
                    let i = column(word)
                    guard values[i] == nil, abs(word.bounds.midX - anchors[i]) < h else { return nil }
                    // Preserve an isolated OCR error verbatim if its position
                    // and the remaining values still identify the record.
                    if !ScanBand.number(word.text) {
                        guard !uncertain, word.text.utf8.count <= 5 else { return nil }
                        uncertain = true
                        damaged += 1
                    }
                    values[i] = word
                }
                shared.formIntersection(values.keys)
                guard shared.count >= 2 else { return nil }
                if values.count * 3 <= (anchors.count - 1) * 2 { sparse += 1 }

                var cells = [offset == 0 ? cell([label], rows: records.count) : cell([], rows: 0)]
                var start = 1
                if !phrase.isEmpty {
                    // A text alternative can replace the parameter block.
                    // Require it to be centered up to the first reported score.
                    start = column(first)
                    let box = bounds(Array(phrase))
                    guard records.count == 1, phrase.count >= 2, start >= 3,
                          phrase.allSatisfy({ $0.text.contains(where: \.isLetter) }),
                          box.maxX <= cuts[start - 1], abs(box.midX - (cuts[0] + cuts[start - 1]) / 2) < h
                    else { return nil }
                    cells.append(cell(Array(phrase), columns: start - 1))
                }
                for i in start..<anchors.count { cells.append(cell(values[i].map { [$0] } ?? [])) }
                let row = bounds(record)
                rows.append(.init(cells: cells, role: .data,
                                  bounds: CGRect(x: label.bounds.minX, y: row.minY,
                                                 width: row.maxX - label.bounds.minX, height: row.height)))
            }
        }
        guard groups >= 2, sparse * 2 >= rows.count - 2, damaged * 4 <= rows.count - 2 else { return nil }
        return PaperTable(columnCount: anchors.count, rows: rows)
    }

    private static func cell(_ words: [TextLine], columns: Int = 1, rows: Int = 1) -> PaperTable.Cell {
        let text = words.map(\.text).joined(separator: " ")
        let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
        return .init(runs: runs, columnSpan: columns,
                     bounds: words.isEmpty ? nil : words.reduce(CGRect.null) { $0.union($1.bounds) },
                     rowSpan: rows == 1 ? nil : rows)
    }
}
