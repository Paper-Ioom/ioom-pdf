import CoreGraphics
import Foundation

/// Last resort for a detached caption. The position of the caption alone
/// never establishes a crop. Require corresponding edges and a complete
/// partition of the words on the other side of the whitespace.
enum ScannedCaptionBands {
    typealias Result = (frame: CGRect, table: PaperTable)

    static func recover(near caption: CGRect, page: CGRect, lines: [TextLine], height h: CGFloat,
                        content: ScannedCellContent, segments: (CGRect) -> [CGRect]) -> Result? {
        guard (4...20).contains(h), page.isFiniteRegion, page.width <= 1200,
              lines.count <= 2048, caption.height <= 4 * h else { return nil }
        let window = CGRect(x: page.minX, y: caption.minY - 12 * h, width: page.width,
                            height: 40 * h + caption.height).intersection(page)
        let strokes = segments(window)
        guard !strokes.isEmpty, strokes.count <= 1024 else { return nil }
        // Collapse double rules and filled headers before testing spacing.
        var rules = [CGRect]()
        for stroke in strokes where stroke.width >= 5 * h {
            if let last = rules.last, stroke.minY - last.maxY < 0.35 * h,
               abs(stroke.minX - last.minX) < 3, abs(stroke.maxX - last.maxX) < 3 {
                rules[rules.count - 1] = last.union(stroke)
            } else {
                rules.append(stroke)
            }
        }
        guard rules.count <= 96 else { return nil }
        for rule in rules.reversed() where rule.maxY < caption.minY && rule.height >= h {
            let distance = caption.minY - rule.maxY
            guard distance <= 10 * h, rule.width >= 10 * h,
                  min(abs(rule.midX - page.midX), abs(rule.midX - caption.midX)) < h,
                  max(caption.minX - rule.maxX, rule.minX - caption.maxX) <= page.width / 5 else { continue }
            let area = CGRect(x: rule.minX, y: rule.minY, width: rule.width, height: caption.minY - rule.minY)
            let bands = baselines(in: area, lines: lines, h: h)
            guard (3...8).contains(bands.count), let last = bands.last, rule.contains(bands[0].bounds),
                  caption.minY - last.bounds.maxY < 3 * h, bands[0].words.count >= 3,
                  zip(bands, bands.dropFirst()).allSatisfy({ abs($1.center - $0.center - rule.height) < 0.4 * h })
            else { continue }
            guard let table = alignedBody(bands, h: h, content: content) else { continue }
            // Include even a short last baseline. A positive vertical
            // inset can collapse the last row to an empty rectangle.
            let areaWithRows = table.rows.reduce(rule) { $0.union($1.bounds) }
            let bottom = min(caption.minY - 1, last.center + rule.height / 2)
            let frame = areaWithRows.union(CGRect(x: rule.minX, y: rule.minY,
                width: rule.width, height: bottom - rule.minY)).intersection(page)
            if frame.contains(areaWithRows) { return (frame, table) }
        }
        guard let top = rules.first(where: {
            $0.minY > caption.maxY && $0.minY - caption.maxY < 6 * h && abs($0.midX - caption.midX) < h
        }) else { return nil }
        let peers = rules.filter {
            $0.minY >= top.minY && abs($0.minX - top.minX) < 3 && abs($0.maxX - top.maxX) < 3
        }
        if peers.count == 1 || peers[1].minY - top.maxY > 8 * h, top.width <= 13 * h, top.height < 0.3 * h,
           top.minY - caption.maxY <= 3 * h {
            return content.compactMatrix(below: caption, rule: top, height: h, lines: lines)
        }
        guard peers.count >= 3, let bottom = peers.last, top.width >= 12 * h,
              zip(peers, peers.dropFirst()).allSatisfy({ $1.minY - $0.maxY > h && $1.minY - $0.maxY < 14 * h })
        else { return nil }
        let area = CGRect(x: top.minX, y: caption.maxY, width: top.width, height: bottom.maxY - caption.maxY)
        let bands = baselines(in: area, lines: lines, h: h)
        guard let header = bands.first, header.words.count >= 2, bands.count >= 4,
              header.words.allSatisfy({ $0.text.contains(where: \.isLetter) }) else { return nil }
        if header.center < top.minY {
            // The first rule is an underline. The last record can end
            // several wrapped baselines after its identifying field.
            guard peers.count >= 4, top.minY - header.center <= h, bands[1].center > top.maxY else { return nil }
            let frame = top.union(bottom).union(header.bounds).insetBy(dx: -1, dy: -1).intersection(page)
            var end = 0
            let ends = peers.map { rule in
                while end < bands.count && bands[end].center < rule.minY { end += 1 }
                return end
            }
            if let table = wrappedRows(bands, ends: ends, h: h) { return (frame, table) }
        } else if peers.count == 3, header.center < peers[1].minY, bands[1].center > peers[1].maxY,
                  let table = alignedBody(bands, h: h, content: content) {
            return (top.union(bottom), table)
        }
        return nil
    }

    private static func baselines(in box: CGRect, lines: [TextLine], h: CGFloat) -> [ScanBand] {
        let local = lines.filter { box.contains($0.bounds.center) }
        guard local.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 768 else { return [] }
        let words = ScanBand(local).words
        guard words.allSatisfy({ box.insetBy(dx: -2, dy: -2).contains($0.bounds) }) else { return [] }
        return tableBaselines(words, tolerance: 0.65 * h, bounds: \.bounds).map(ScanBand.init)
    }

    /// In an unruled dictionary the key column restarts at each new
    /// record. Require a single key per start and a fixed description
    /// margin, including on every wrapped continuation.
    static func dictionary(_ bands: [ScanBand], h: CGFloat) -> PaperTable? {
        guard (6...80).contains(bands.count), bands[0].words.count == 2 else { return nil }
        let left = bands[0].words[0].bounds
        let right = bands[0].words[1].bounds
        guard right.minX - left.maxX >= 3 * h, bands[0].words.allSatisfy({ $0.text.allSatisfy(\.isLetter) })
        else { return nil }
        var starts = [Int]()
        for (i, band) in bands.enumerated() {
            guard let first = band.words.first else { return nil }
            if abs(first.bounds.minX - left.minX) < 0.6 * h {
                guard band.words.count >= 2, first.bounds.maxX <= right.minX - 0.5 * h,
                      abs(band.words[1].bounds.minX - right.minX) < 0.6 * h else { return nil }
                starts.append(i)
            } else if abs(first.bounds.minX - right.minX) >= 0.6 * h { return nil }
        }
        guard starts.count >= 5, starts[1] == 1, starts.count + 2 <= bands.count else { return nil }
        return wrappedRows(bands, ends: Array(starts.dropFirst()) + [bands.count], h: h)
    }

    /// Two independently wrapped text fields. Each rule has to delimit a
    /// record, with both starting positions supported on its first line.
    private static func wrappedRows(_ bands: [ScanBand], ends: [Int], h: CGFloat) -> PaperTable? {
        let header = bands[0].words
        guard header.count == 2, header[1].bounds.minX - header[0].bounds.maxX >= 2 * h else { return nil }
        let cut = header[1].bounds.minX - 0.5 * h
        var rows = [PaperTable.Row]()
        var start = 0
        for end in ends {
            guard (1...10).contains(end - start) else { return nil }
            let group = bands[start..<end]
            var cells = [PaperTable.Cell]()
            for col in 0...1 {
                let words = group.flatMap { $0.words }.filter { ($0.bounds.midX < cut) == (col == 0) }
                guard let first = words.first, abs(first.bounds.minX - header[col].bounds.minX) < 0.6 * h,
                      abs(first.bounds.midY - bands[start].center) < h * 0.6,
                      words.allSatisfy({ col == 0 ? $0.bounds.maxX <= cut : $0.bounds.minX >= cut })
                else { return nil }
                let box = words.reduce(CGRect.null) { $0.union($1.bounds) }
                let text = words.map(\.text).joined(separator: " ")
                cells.append(.init(runs: [.init(text: text, isBold: false, isUnderlined: false)],
                                   columnSpan: 1, bounds: box))
            }
            let box = group.reduce(CGRect.null) { $0.union($1.bounds) }
            rows.append(.init(cells: cells, role: start == 0 ? .header : .data, bounds: box))
            start = end
        }
        guard start == bands.count else { return nil }
        return .init(columnCount: 2, rows: rows)
    }

    /// Interior symbol columns can disappear entirely from OCR. Require
    /// an isolated mark at the heading's center on *every* data line.
    private static func alignedBody(_ bands: [ScanBand], h: CGFloat, content: ScannedCellContent) -> PaperTable? {
        let words = bands[0].words
        let cuts = zip(words, words.dropFirst()).compactMap { a, b in
            b.bounds.minX - a.bounds.maxX > 1.5 * h ? (b.bounds.minX + a.bounds.maxX) / 2 : nil
        }
        guard (2...8).contains(cuts.count) else { return nil }
        var rows = [PaperTable.Row]()
        var headings = [CGRect]()
        var absent: [Int]?
        for (index, band) in bands.enumerated() {
            var fields = Array(repeating: [TextLine](), count: cuts.count + 1)
            for word in band.words {
                let col = cuts.firstIndex(where: { $0 > word.bounds.midX }) ?? cuts.count
                guard col == 0 || word.bounds.minX > cuts[col - 1],
                      col == cuts.count || word.bounds.maxX < cuts[col] else { return nil }
                fields[col].append(word)
            }
            let missing = fields.indices.filter { fields[$0].isEmpty }
            if index > 0 {
                guard missing == (absent ?? missing), missing.count <= 1,
                      !missing.contains(0), !missing.contains(cuts.count) else { return nil }
                absent = missing
            }
            var cells = [PaperTable.Cell]()
            for (c, field) in fields.enumerated() {
                let bounds = field.reduce(CGRect.null) { $0.union($1.bounds) }
                if index == 0 {
                    headings.append(bounds)
                } else if field.isEmpty {
                    let anchor = headings[c]
                    let probe = CGRect(x: anchor.minX, y: band.center - h, width: anchor.width, height: 2 * h)
                    guard anchor.width < 9 * h, let mark = content.isolatedMark(in: probe),
                          mark.width < 2 * h, abs(mark.midX - anchor.midX) < h else { return nil }
                    cells.append(.init(runs: [], columnSpan: 1, bounds: mark))
                    continue
                } else if min(abs(bounds.minX - headings[c].minX), abs(bounds.midX - headings[c].midX)) > h {
                    return nil
                }
                let text = field.map(\.text).joined(separator: " ")
                cells.append(.init(runs: [.init(text: text, isBold: false, isUnderlined: false)],
                                   columnSpan: 1, bounds: bounds))
            }
            let box = cells.compactMap(\.bounds).reduce(CGRect.null) { $0.union($1) }
            rows.append(.init(cells: cells, role: index == 0 ? .header : .data, bounds: box))
        }
        return PaperTable(columnCount: headings.count, rows: rows)
    }
}
