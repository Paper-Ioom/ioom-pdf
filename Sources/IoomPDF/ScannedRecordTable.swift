import CoreGraphics
import Foundation

/// Final pass on a captioned crop. Infer columns from persistent white
/// space and compare physical rows, measured rectangles and wrapped rows.
/// No OCR is launched here and no missing text is synthesized.
enum ScannedRecordTable {
    private struct Layout {
        let frame: CGRect
        let bands: [ScanBand]
        let height: CGFloat
        let cuts: [Int]
        let enclosed: Bool
        let headerEnd: Int
    }

    private struct Candidate {
        let rows: [PaperTable.Row]
        let columns: Int
        let score: CGFloat
        var signature: [Int] { [columns] + rows.map { Int($0.bounds.minY.rounded()) } }
    }

    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect],
                          grid: TableGrid? = nil, content: ScannedCellContent? = nil) -> (frame: CGRect, table: PaperTable)? {
        guard frame.isFiniteRegion, (48...900).contains(frame.width), (18...850).contains(frame.height),
              segments.count <= 2048 else { return nil }
        let local = Array(lines.lazy.filter { frame.contains($0.bounds.center) }.prefix(1025))
        guard (2...1024).contains(local.count),
              local.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 2048 else { return nil }
        let scan = ScanBand(local)
        let h = scan.height
        guard (4...16).contains(h), (6...2048).contains(scan.words.count) else { return nil }
        // A shaded body produces hundreds of short, overlapping runs.
        // Only discard those fragments if the ink covers most scanlines
        // and a distinct top, heading and bottom rule still enclose it.
        let dense = segments.count > 512
        if dense {
            let rows = Set(segments.map { $0.midY.rounded() })
            guard CGFloat(rows.count) >= frame.height * 0.4, segments.count > rows.count * 2,
                  segments.lazy.filter({ $0.width > 0.88 * frame.width }).prefix(13).count <= 12
            else { return nil }
        }
        let strokes = segments.filter { $0.width >= 0.78 * frame.width }.sorted { $0.minY < $1.minY }
        var rules: [CGRect] = []
        for line in strokes {
            if let last = rules.last, line.minY - last.maxY < 2.5 {
                rules[rules.count - 1] = last.union(line)
            } else {
                rules.append(line)
            }
        }
        guard rules.count <= 130 else { return nil }
        if grid == nil, rules.reduce(0, { $0 + $1.height }) >= 0.75 * frame.height,
           let compact = onFill(scan, frame: frame) { return compact }
        var crop = frame
        // A reference in the previous paragraph can be joined to the top
        // edge. Require an independently closed rectangle before trimming.
        if rules.count >= 3, let top = rules.first, let bottom = rules.last,
           top.minY - frame.minY > h, top.minY - frame.minY <= 3.5 * h,
           abs(top.minX - bottom.minX) < 3, abs(top.maxX - bottom.maxX) < 3,
           frame.maxY - bottom.maxY < 5 {
            crop = top.union(bottom).insetBy(dx: -2, dy: -2).intersection(frame)
        }
        let padded = crop.insetBy(dx: -2, dy: -2)

        if let grid {
            if crop.insetBy(dx: -3, dy: -3).contains(grid.bounds),
               let table = ScannedLogicalRows.closedGrid(grid, scan: scan, rules: rules) {
                return (grid.bounds, table)
            }
            guard (3...25).contains(grid.columns.count), (3...161).contains(grid.rows.count),
                  crop.insetBy(dx: -3, dy: -3).contains(grid.bounds),
                  grid.bounds.insetBy(dx: -6, dy: -6).contains(crop),
                  scan.words.contains(where: { $0.text == "|" && $0.bounds.width <= 1.5 })
            else { return nil }
        }
        let words = scan.words.filter { word in
            if word.bounds.midY < crop.minY { return false }
            if let grid, word.text == "|", word.bounds.width <= 1.5,
               grid.columns.contains(where: { abs($0 - word.bounds.midX) < 3 }) { return false }
            return true
        }
        guard grid == nil || scan.words.count >= words.count + 2, words.count >= 6,
              words.allSatisfy({ padded.contains($0.bounds) && $0.text.utf8.count <= 192 })
        else { return nil }
        let bands = tableBaselines(words, tolerance: 0.72 * h, bounds: \.bounds).map(ScanBand.init)
        guard (2...160).contains(bands.count), bands.allSatisfy({ $0.words.count <= 96 }),
              let first = bands.first, let last = bands.last,
              first.bounds.minY - crop.minY < 2 * h, crop.maxY - last.bounds.maxY < 2.5 * h else { return nil }
        if grid == nil, rules.isEmpty, segments.allSatisfy({ $0.width < 0.15 * frame.width }),
           let table = ScannedCaptionBands.dictionary(bands, h: h) { return (crop, table) }
        let enclosed = rules.count >= 3 && rules[0].minY - crop.minY <= 4 && crop.maxY - rules.last!.maxY <= 4
        // A shaded header projects as a thick rule. Its lower edge,
        // not the middle of the ink, separates it from the first record.
        let inner = rules.map { rule -> CGFloat in
            if rule.height >= 0.8 * h, rule.minY <= first.center, rule.maxY >= first.center,
               rule.maxY < bands[1].center { return rule.maxY }
            return rule.midY
        }.filter { first.center < $0 && $0 < last.center }
        if grid == nil, !dense, let content,
           let symbols = ScannedLogicalRows.symbols(bands, frame: crop, height: h, content: content, enclosed: enclosed) {
            return (crop, symbols)
        }
        // Group titles and partially ruled spans require a different model.
        if dense {
            guard enclosed, inner.count == 1 else { return nil }
        } else {
            let partial = segments.filter { segment in
                segment.width > frame.width * 0.3 && segment.width < frame.width * 0.78 &&
                    !rules.contains(where: { rule in rule.insetBy(dx: -2, dy: -2).contains(segment.center) })
            }
            if !partial.isEmpty {
                guard grid == nil, enclosed,
                      let tiered = ScannedLogicalRows.underlinedParent(bands, height: h, rules: rules, partial: partial)
                else { return nil }
                return (crop, tiered)
            }
        }
        var cuts: [Int] = []
        var index = 0
        for y in inner {
            while index < bands.count && bands[index].center < y { index += 1 }
            if cuts.last != index { cuts.append(index) }
        }
        if grid == nil, enclosed, cuts.count == 1,
           let tiered = ScannedLogicalRows.tiered(bands, header: cuts[0], height: h) {
            return (crop, tiered)
        }
        var header = 0
        if let count = cuts.first {
            if count <= 2, bands.count - count >= 2, bands.prefix(count).contains(where: {
                $0.words.contains { $0.text.contains(where: \.isLetter) }
            }) { header = count }
        }
        let layout = Layout(frame: crop, bands: bands, height: h, cuts: cuts, enclosed: enclosed,
                            headerEnd: header)
        var winners: [Candidate] = []
        // Some headers use a literal bar for each separator, closing
        // otherwise persistent gutters. Only remove paired bars that sit
        // in *different* gaps confirmed independently by every body row.
        if grid == nil, header == 1, let candidate = separatedHeader(layout) { winners.append(candidate) }
        // One projection, a bounded set of alternatives. Include narrow
        // gutters beside units, but also try joining ordinary word spaces.
        var right = words[0].bounds.maxX
        var gaps: [(width: CGFloat, x: CGFloat)] = []
        for word in words.dropFirst() {
            let gap = word.bounds.minX - right
            if gap >= 0.7 * h { gaps.append((gap, right + gap / 2)) }
            right = max(right, word.bounds.maxX)
        }
        let factors: [CGFloat] = [0.7, 1.05, 1.45, 2.05]
        var plans = factors.map { factor in gaps.compactMap { $0.width >= h * factor ? $0.x : nil } }
        // A wide gap between two words in a description can be larger
        // than a real gutter. Also try cuts independently backed by labels.
        if header == 1, gaps.count <= 48 {
            let spaces = zip(first.words, first.words.dropFirst()).filter {
                $1.bounds.minX - $0.bounds.maxX >= 1.5 * h
            }
            let guided = spaces.compactMap { left, right in
                gaps.last { left.bounds.maxX < $0.x && $0.x < right.bounds.minX }?.x
            }
            if guided.count == spaces.count { plans.append(guided) }
        }
        for (i, cuts) in plans.enumerated() {
            guard (1...23).contains(cuts.count), !plans.prefix(i).contains(cuts) else { continue }
            if let grid {
                // Only remove OCR replicas of actual grid strokes. Never
                // collapse a measured divider or override a spanning cell.
                guard bands.count + 1 == grid.rows.count,
                      grid.columns.dropFirst().dropLast().allSatisfy({ x in
                          cuts.contains { abs($0 - x) < 3 }
                      }), bands.indices.allSatisfy({ r in
                          grid.rows[r] < bands[r].center && bands[r].center < grid.rows[r + 1] &&
                          (1..<(grid.columns.count - 1)).allSatisfy { grid.dividesRow(at: $0, row: r) }
                      }) else { continue }
            }
            let cells = bands.map { band -> [[TextLine]] in
                var slots = Array(repeating: [TextLine](), count: cuts.count + 1)
                var c = 0
                for word in band.words {
                    while c < cuts.count && word.bounds.midX > cuts[c] { c += 1 }
                    slots[c].append(word)
                }
                return slots
            }
            if grid == nil, let grouped = sectioned(cells, layout) { winners.append(grouped) }
            // A rule may enclose two complete records. Compare both
            // interpretations only when repeated keys support the split.
            let intervals = zip([0] + layout.cuts, layout.cuts + [bands.count])
            let physical = enclosed && layout.cuts.count >= 2 && intervals.allSatisfy { lo, hi in
                (1...2).contains((lo..<hi).filter { !cells[$0][0].isEmpty }.count)
            }
            let records = cells.dropFirst(header)
            let paired = physical && header > 0 && records.count >= layout.cuts.count + 2 &&
                records.allSatisfy { row in
                    row[0].count == 1 && row.dropFirst().contains { $0.count == 1 && ScanBand.number($0[0].text) }
                }
            if physical, let ruled = evaluate(cells, layout, physical: true),
               grid == nil || ruled.rows.count == bands.count {
                winners.append(ruled)
            }
            if !physical || paired, let keyed = evaluate(cells, layout, physical: false),
               grid == nil || keyed.rows.count == bands.count {
                winners.append(keyed)
            }
        }
        if grid == nil, winners.isEmpty, !dense {
            if let pairs = ScannedLogicalRows.repeatedLabels(bands, height: h, rules: inner) {
                return (crop, pairs)
            }
            if inner.isEmpty, let titled = ScannedLogicalRows.spacedHeader(bands, height: h) {
                return (crop, titled)
            }
        }
        guard let best = winners.max(by: { $0.score < $1.score }),
              !winners.contains(where: { $0.signature != best.signature && $0.score >= best.score - 0.08 })
        else { return nil }
        return (crop, PaperTable(columnCount: best.columns, rows: best.rows))
    }

    private static func separatedHeader(_ layout: Layout) -> Candidate? {
        let h = layout.height
        let header = layout.bands[0].words
        let bars = header.filter { $0.text == "|" && $0.bounds.width < 0.3 * h }
        guard (2...16).contains(bars.count), layout.bands.count >= 4 else { return nil }
        let xs = bars.map(\.bounds.midX)
        var cells: [[[TextLine]]] = []
        for (r, band) in layout.bands.enumerated() {
            var row = Array(repeating: [TextLine](), count: xs.count + 1)
            var c = 0
            for word in band.words {
                if r == 0, word.text == "|", word.bounds.width < 0.3 * h { continue }
                while c < xs.count && word.bounds.midX > xs[c] { c += 1 }
                if c > 0, word.bounds.minX - xs[c - 1] < 0.35 * h { return nil }
                if c < xs.count, xs[c] - word.bounds.maxX < 0.35 * h { return nil }
                row[c].append(word)
            }
            guard row.allSatisfy({ !$0.isEmpty }) else { return nil }
            cells.append(row)
        }
        return evaluate(cells, layout, physical: false)
    }

    /// A dark slide background can yield one solid region. Only shrink
    /// it when every line belongs to a tight label/value pair and the
    /// numeric column has a repeated right edge.
    private static func onFill(_ scan: ScanBand, frame: CGRect) -> (CGRect, PaperTable)? {
        let h = scan.height
        guard scan.bounds.width < frame.width * 0.7, scan.bounds.height < frame.height * 0.8,
              abs(scan.bounds.midX - frame.midX) < 2 * h else { return nil }
        let bands = tableBaselines(scan.words, tolerance: h * 0.6, bounds: \.bounds).map(ScanBand.init)
        guard (4...32).contains(bands.count), bands[0].words.count == 2,
              bands[0].words.allSatisfy({ $0.text.contains(where: \.isLetter) }),
              let edge = bands[1].words.last?.bounds.maxX else { return nil }
        var cells: [[[TextLine]]] = []
        var left = CGFloat.zero, right = frame.maxX
        for (i, band) in bands.enumerated() {
            guard (2...6).contains(band.words.count), let last = band.words.last,
                  band.words[0].text.contains(where: \.isLetter),
                  i == 0 || (ScanBand.number(last.text) && abs(edge - last.bounds.maxX) < 0.5 * h &&
                             band.center - bands[i - 1].center < 3 * h) else { return nil }
            let label = Array(band.words.dropLast())
            left = max(left, label.last!.bounds.maxX)
            right = min(right, last.bounds.minX)
            cells.append([label, [last]])
        }
        let box = scan.bounds.insetBy(dx: -1, dy: -h).intersection(frame)
        let layout = Layout(frame: box, bands: bands, height: h, cuts: [1], enclosed: false, headerEnd: 1)
        guard right - left >= h, let candidate = evaluate(cells, layout, physical: false) else { return nil }
        return (box, PaperTable(columnCount: 2, rows: candidate.rows))
    }

    private static func evaluate(_ cells: [[[TextLine]]], _ layout: Layout, physical: Bool) -> Candidate? {
        let n = cells[0].count, h = layout.height, bands = layout.bands
        let cuts = layout.cuts
        // Leading sparse entries sometimes precede the column labels.
        // Require their keys to line up with the body, and an isolated
        // row of labels between two measured rules.
        let insetHeader = layout.headerEnd == 2 && layout.enclosed && cuts.dropFirst().first == 3 &&
            n >= 4 && cells.count >= 8 && cells[0].contains(where: { $0.isEmpty }) &&
            cells[2].allSatisfy { !$0.isEmpty } && [0, 1, 3].allSatisfy { !cells[$0][0].isEmpty } &&
            [0, 1].allSatisfy { abs(cells[$0][0][0].bounds.minX - cells[3][0][0].bounds.minX) < h }
        let header = insetHeader ? 0 : layout.headerEnd
        let hasLines = !cuts.isEmpty
        let widePair = !hasLines && cells.count == 2
        let definitions = !hasLines && n == 2 && !widePair
        if definitions {
            // Require literal keys and a recurring hanging indent. A
            // running paragraph with an indented first line is insufficient.
            let entries = cells.filter { !$0[0].isEmpty }
            let longList = entries.count >= 4 && cells.count >= entries.count * 2 &&
                entries.allSatisfy { $0[0].count <= 3 && $0[1].count >= 3 }
            guard !cells[0][0].isEmpty, entries.count >= 2, entries.count < cells.count,
                  let x = cells[0][1].first?.bounds.minX,
                  cells.allSatisfy({ row in
                      guard let first = row[1].first, abs(first.bounds.minX - x) < 0.55 * h,
                            row[1].contains(where: { $0.text.contains(where: \.isLetter) }) else { return false }
                      guard let key = row[0].last else { return true }
                      if longList { return x - key.bounds.maxX > 1.3 * h }
                      return x - key.bounds.maxX > 2 * h && row[0].contains {
                          $0.text.contains { $0.isSymbol || $0.isPunctuation }
                      }
                  }) else { return nil }
        } else if widePair {
            // Short wide tables have no repeated body to establish alignment.
            // Require a distinct label and directly aligned value at each
            // position, tolerating at most one missing OCR word.
            guard n >= 3, cells[0].allSatisfy({ $0.count == 1 && $0[0].text.contains(where: \.isLetter) }),
                  cells[1].filter({ !$0.isEmpty }).count >= max(3, n - 1),
                  (h...3 * h).contains(bands[1].center - bands[0].center) else { return nil }
            var offsets: [CGFloat] = []
            for j in 0..<n where !cells[1][j].isEmpty {
                let value = cells[1][j][0]
                guard cells[1][j].count == 1, ScanBand.number(value.text) else { return nil }
                offsets.append(value.bounds.minX - cells[0][j][0].bounds.minX)
            }
            guard offsets.max()! - offsets.min()! <= 0.6 * h else { return nil }
        } else if !hasLines {
            guard n >= 3, bands.count >= 4, cells.allSatisfy({ $0.allSatisfy { $0.count <= 1 } }),
                  cells.dropLast().allSatisfy({ $0.allSatisfy { !$0.isEmpty } }),
                  cells.last!.prefix(n - 1).allSatisfy({ !$0.isEmpty }),
                  bands.allSatisfy({ $0.words.contains { $0.text.contains(where: \.isLetter) } })
            else { return nil }
        } else if !layout.enclosed && header == 0 {
            return nil
        }

        var starts: [Int] = [0]
        if physical {
            starts += cuts
        } else {
            for r in 1..<bands.count where r >= header {
                let gap = bands[r].center - bands[r - 1].center
                let limit: CGFloat = r == header ? 5.5 : 3.6
                guard (0.72 * h...limit * h).contains(gap) else { return nil }
                if r > header, gap < 2.2 * h, !cuts.contains(r),
                   let previous = cells[r - 1][0].last, let key = cells[r][0].first {
                    let hanging = cells[r - 1].dropFirst().allSatisfy { $0.isEmpty } &&
                        key.bounds.minX > cells[r - 1][0][0].bounds.minX + 0.4 * h &&
                        cells[r].dropFirst().contains { !$0.isEmpty }
                    let split = previous.text.hasSuffix("-") && cells[r][0].count == 1 &&
                        key.text.allSatisfy(\.isLowercase)
                    if hanging || split { continue }
                }
                if !cells[r][0].isEmpty || (header == 0 && !definitions) {
                    starts.append(r)
                } else {
                    guard !cuts.contains(r), let start = starts.last, start >= header, r - start <= 12,
                          gap <= 2.7 * h, cells[r].dropFirst().contains(where: { !$0.isEmpty }) else { return nil }
                    // Do not attach an independent sequence of numbers to a
                    // preceding record merely because its key is missing.
                    let words = bands[r].words
                    guard words.contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
                }
            }
        }
        guard widePair || definitions || starts.count >= 3, cuts.allSatisfy({ starts.contains($0) }) else { return nil }
        let titled = header > 0 || widePair
        let count = starts.count - (titled || insetHeader ? 1 : 0)
        let groups = zip(starts, starts.dropFirst() + [bands.count]).map { $0..<$1 }
        var rows: [PaperTable.Row] = []
        var support = Array(repeating: [CGRect](), count: n)
        var filled = 0
        for (i, range) in groups.enumerated() {
            let isHeader = (i == 0 && titled) || (range.lowerBound == 2 && insetHeader)
            var record: [PaperTable.Cell] = []
            var bounds = CGRect.null
            var populated = 0
            for c in 0..<n {
                let parts = range.flatMap { cells[$0][c] }
                if parts.isEmpty {
                    guard !isHeader else { return nil }
                    record.append(.init(runs: [], columnSpan: 1, bounds: nil))
                    continue
                }
                let box = parts.reduce(CGRect.null) { $0.union($1.bounds) }
                // A large horizontal break inside a field suggests that a
                // competing projection has collapsed two separate columns.
                for r in range {
                    let part = cells[r][c]
                    let limit: CGFloat = range.count > 1 && c > 0 && !isHeader ? 3.2 : 2.1
                    guard !zip(part, part.dropFirst()).contains(where: {
                        $1.bounds.minX - $0.bounds.maxX > limit * h
                    }) else { return nil }
                }
                // Layered OCR fragments in an illustration can occupy
                // several apparent baselines within the same cell.
                if physical, range.count >= 3 {
                    var overlaps = 0
                    for r in range {
                        let line = cells[r][c]
                        for (a, b) in zip(line, line.dropFirst()) {
                            let common = a.bounds.intersection(b.bounds)
                            let smaller = min(a.bounds.width * a.bounds.height, b.bounds.width * b.bounds.height)
                            if common.width * common.height > 0.3 * smaller { overlaps += 1 }
                        }
                    }
                    guard overlaps < 2 else { return nil }
                }
                let value = parts.map(\.text).joined(separator: " ")
                record.append(.init(runs: [.init(text: value, isBold: false, isUnderlined: false)],
                                    columnSpan: 1, bounds: box))
                bounds = bounds.union(box)
                populated += 1
                if !isHeader { support[c].append(box); filled += 1 }
            }
            guard populated >= 2 || (layout.enclosed && header == 0 && n == 2 && !record[1].runs.isEmpty)
            else { return nil }
            rows.append(.init(cells: record, role: isHeader ? .header : .data, bounds: bounds))
        }
        if widePair { return Candidate(rows: rows, columns: n, score: CGFloat(n)) }
        if physical, titled {
            rows = ScannedLogicalRows.split(rows, groups: groups, slots: cells, bands: bands, height: h)
        }
        let density = CGFloat(filled) / CGFloat(n * count)
        guard density >= 0.62 else { return nil }
        var alignment: CGFloat = 0
        for c in 0..<n {
            let boxes = support[c]
            if !boxes.isEmpty, layout.enclosed, titled, count >= 5, n >= 3,
               (boxes.count == 1 || (boxes.count * 3 < count && n >= 4)),
               let title = rows[0].cells[c].bounds, boxes.allSatisfy({ abs(title.midX - $0.midX) < h }) {
                // A label and a single centered value give partial support
                // to sparse columns such as the arity of an operator.
                alignment += 0.5
                continue
            }
            guard boxes.count >= 2, boxes.count * 3 >= count else { return nil }
            let fraction = [\CGRect.minX, \.midX, \.maxX].map { key -> CGFloat in
                let points = boxes.map { $0[keyPath: key] }.sorted()
                let center = points[points.count / 2]
                let wrappedKey = c == 0 && header > 0 && count < bands.count - header
                let short = physical && titled && count == 2 && rows[0].cells[c].bounds.map { title in
                    points.contains { abs($0 - title[keyPath: key]) <= 0.5 * h }
                } == true
                let tolerance: CGFloat = short ? 1.35 : (wrappedKey ? 0.8 : 0.58)
                let good = points.filter { abs($0 - center) <= tolerance * h }.count
                return CGFloat(good) / CGFloat(points.count)
            }.max()!
            guard fraction >= (hasLines ? 0.75 : 0.95) else { return nil }
            alignment += fraction
        }
        // Reward recurring aligned tracks and populated cells. Very narrow
        // gaps unsupported by the heading or rows fail the checks above.
        let fullRecords = !physical && layout.enclosed && count > cuts.count &&
            groups.dropFirst().allSatisfy { $0.count == 1 }
        let score = alignment + density + (physical ? 0.25 : (fullRecords ? 0.5 : 0))
        return Candidate(rows: rows, columns: n, score: score)
    }

    /// Some reference tables repeat the same column labels under several
    /// centered section titles. A rule may delimit a group of entries,
    /// not an individual row. Require both kinds of evidence.
    private static func sectioned(_ cells: [[[TextLine]]], _ layout: Layout) -> Candidate? {
        guard cells[0].count == 2, layout.enclosed, layout.cuts.count >= 5 else { return nil }
        let bands = layout.bands
        let cuts = layout.cuts
        var rows: [PaperTable.Row] = []
        var labels: [String]?
        var sections = 0
        func field(_ words: [TextLine], span: Int = 1) -> PaperTable.Cell {
            .init(runs: [.init(text: words.map(\.text).joined(separator: " "), isBold: false, isUnderlined: false)],
                  columnSpan: span, bounds: words.reduce(CGRect.null) { $0.union($1.bounds) })
        }
        for (lo, hi) in zip([0] + cuts, cuts + [bands.count]) {
            guard hi > lo else { return nil }
            let first = bands[lo]
            let title = hi == lo + 1 && cells[lo].contains(where: { $0.isEmpty }) &&
                abs(first.bounds.midX - layout.frame.midX) < layout.height &&
                first.words.contains { $0.text.contains(where: \.isLetter) }
            if title {
                guard rows.isEmpty || rows.last?.role == .data else { return nil }
                rows.append(.init(cells: [field(first.words, span: 2)], role: .group, bounds: first.bounds))
                sections += 1
                continue
            }
            guard sections > 0 else { return nil }
            let header = rows.last?.role == .group
            let keys = (lo..<hi).filter { !cells[$0][0].isEmpty }
            guard let key = keys.first, !header || hi == lo + 1 else { return nil }
            // A vertically centred key may sit between two description
            // baselines. Associate each line with its nearest unique key.
            var descriptions = Array(repeating: [TextLine](), count: keys.count)
            var i = 0
            for r in lo..<hi where !cells[r][1].isEmpty {
                while i + 1 < keys.count && 2 * bands[r].center > bands[keys[i]].center + bands[keys[i + 1]].center {
                    i += 1
                }
                guard abs(bands[r].center - bands[keys[i]].center) <= 2 * layout.height else { return nil }
                descriptions[i] += cells[r][1]
            }
            guard abs(bands[key].center - first.center) < 2 * layout.height else { return nil }
            for (k, description) in zip(keys, descriptions) {
                guard !description.isEmpty else { return nil }
                let pair = [field(cells[k][0]), field(description)]
                if header {
                    let text = pair.map(\.text)
                    guard labels == nil || labels == text else { return nil }
                    labels = text
                }
                rows.append(.init(cells: pair, role: header ? .header : .data,
                                  bounds: pair[0].bounds!.union(pair[1].bounds!)))
            }
        }
        guard sections >= 2, rows.last?.role == .data else { return nil }
        return Candidate(rows: rows, columns: 2, score: 3.5)
    }
}
