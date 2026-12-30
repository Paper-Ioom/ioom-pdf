import CoreGraphics
import Foundation

/// Captioned tables with a shaded heading, separate underlines under
/// each label, or a second tier above a group of columns.
enum ScannedHeaderTable {
    private struct Layout {
        let box: CGRect
        let separator: CGFloat
        var underlines: [CGRect] = []
        var group: CGRect?
        var stub: CGRect?
        var dividers: [CGRect] = []
        var plain = false
        var open = false
    }

    private static func layout(_ frame: CGRect, segments: [CGRect], rules: [CGFloat]) -> Layout? {
        guard frame.width >= 60, frame.height >= 32, (1...512).contains(segments.count),
              let top = segments.first, top.width >= 0.6 * frame.width else { return nil }
        // A single separator is evidence for a header only if it runs
        // edge to edge with room on each side for the actual labels.
        if top.minY - frame.minY > 5 {
            guard top.minY < frame.midY, segments.count <= 3,
                  top.minX - frame.minX <= 4, frame.maxX - top.maxX <= 4,
                  segments.allSatisfy({ abs($0.minX - top.minX) <= 2 && abs($0.maxX - top.maxX) <= 2 &&
                      $0.maxY - top.minY <= 3 }) else { return nil }
            let divider = top.union(segments.last ?? top)
            return Layout(box: frame, separator: divider.midY, plain: true, open: true)
        }
        var full: [CGRect] = [], partial: [CGRect] = []
        for line in segments {
            guard line.height <= 3 else { return nil }
            if abs(line.minX - top.minX) > 3 || abs(line.maxX - top.maxX) > 3 {
                if line.width >= max(28, 0.1 * top.width) { partial.append(line) }
            } else if let last = full.last, line.minY - last.maxY <= 2.6,
                      last.union(line).height <= 5 {
                full[full.count - 1] = last.union(line)
            } else {
                full.append(line)
            }
        }
        guard (2...65).contains(full.count) else { return nil }
        let box = full[0].union(full[full.count - 1])
        // A filled heading produces many consecutive occupied scanlines.
        // The first thin rule below the body may precede a boxed legend.
        let fill = rules.prefix { $0 - top.minY <= 32 }
        if fill.count >= 6, let end = fill.last, (5...28).contains(end - top.minY),
           zip(fill, fill.dropFirst()).allSatisfy({ $1 - $0 < 1.8 }), partial.allSatisfy({ $0.width < 0.2 * top.width }),
           full[1].minY - end >= 18, full[1].maxY - top.minY >= 0.60 * frame.height {
            return Layout(box: top.union(full[1]), separator: end)
        }
        // In a shaded table the first closing double line can precede
        // another border below the legend. Check interior thickness only
        // after identifying which rule ends the data.
        guard full.dropFirst().dropLast().allSatisfy({ $0.height <= 3 }) else { return nil }
        partial.removeAll { $0.minY > box.maxY }
        // Paired strokes and notes can take up a large fraction of a short
        // table. A long tail still needs positive evidence of a legend below.
        let longTail = box.height < 0.65 * frame.height || box.maxY < frame.maxY - 28
        if longTail {
            guard full.count == 3, box.height >= 0.58 * frame.height,
                  frame.maxY - box.maxY <= 72, partial.isEmpty else { return nil }
        }
        // Short runs from the stems of adjacent letters are common
        // in the low-resolution projection, especially in bold text.
        if full.count >= 3, partial.allSatisfy({ $0.width < 0.16 * box.width }) {
            return Layout(box: box, separator: full[1].midY, dividers: Array(full.dropFirst(2).dropLast()),
                          plain: true)
        }
        if full.count == 2, partial.count == 1, let label = partial.first,
           label.width >= 0.40 * box.width, abs(label.maxX - box.maxX) < 3, label.minX - box.minX > 18 {
            return Layout(box: box, separator: label.midY, stub: label)
        }
        if full.count == 2, (2...16).contains(partial.count),
           let first = partial.first, let last = partial.last,
           abs(first.minX - box.minX) <= 3, abs(last.maxX - box.maxX) <= 3,
           partial.allSatisfy({ abs($0.midY - first.midY) <= 1.5 }),
           zip(partial, partial.dropFirst()).allSatisfy({ (1...18).contains($1.minX - $0.maxX) }) {
            return Layout(box: box, separator: first.midY, underlines: partial)
        }
        if full.count == 3, partial.count == 1, let line = partial.first,
           line.minY - top.maxY >= 6, full[1].minY - line.maxY >= 6 {
            return Layout(box: box, separator: full[1].midY, group: line)
        }
        return nil
    }

    static func recognize(in frame: CGRect, lines: [TextLine], segments: [CGRect],
                          rules: [CGFloat]) -> (frame: CGRect, table: PaperTable)? {
        guard let layout = layout(frame, segments: segments, rules: rules) else { return nil }
        let local = lines.filter { layout.box.contains($0.bounds.center) }
        guard !lines.contains(where: {
            frame.contains($0.bounds.center) && (layout.box.minY...layout.box.maxY).contains($0.bounds.midY)
                && !layout.box.contains($0.bounds.center)
        }) else { return nil }
        guard (4...1024).contains(local.count) else { return nil }
        let scan = ScanBand(local)
        let h = min(14, max(4, scan.height))
        let closed = layout.plain && !layout.open && layout.dividers.isEmpty
        guard ((closed ? 4 : 8)...2048).contains(scan.words.count),
              scan.words.allSatisfy({ layout.box.insetBy(dx: -2, dy: -2).contains($0.bounds) }) else { return nil }
        var groupY = layout.group?.midY ?? layout.box.minY
        guard scan.words.allSatisfy({
            $0.bounds.midY > layout.box.minY && abs($0.bounds.midY - groupY) > 0.5 &&
                abs($0.bounds.midY - layout.separator) > 0.5
        }) else { return nil }
        var leaf = scan.words.filter { $0.bounds.midY > groupY && $0.bounds.midY < layout.separator }
        var tier: [TextLine] = []
        // A superscript can double a single label's box height. Use the
        // spread of centers to distinguish it from a second header tier.
        if layout.plain, let firstY = leaf.map(\.bounds.midY).min(),
           leaf.contains(where: { $0.bounds.midY - firstY > 0.85 * h }) {
            let levels = tableBaselines(leaf, tolerance: 0.6 * h, bounds: \.bounds)
            guard levels.count == 2, levels[0].count >= 2, levels[1].count >= 4,
                  ScanBand(levels[0]).bounds.maxY < ScanBand(levels[1]).bounds.minY else { return nil }
            tier = ScanBand(levels[0]).words
            groupY = ScanBand(tier).bounds.maxY
            leaf = levels[1]
        }
        guard leaf.count >= 2,
              ScanBand(leaf).bounds.height < (layout.plain ? 2.1 : 1.8) * h else { return nil }

        // Project the leaf labels together with the body. Neither a
        // spanning title nor the footer can close a valid gutter.
        let gutter = (layout.plain ? 1.08 : 0.9) * h
        var spans: [CGRect] = []
        for word in scan.words where word.bounds.midY > groupY {
            if let last = spans.last, word.bounds.minX - last.maxX < gutter {
                spans[spans.count - 1] = last.union(word.bounds)
            } else {
                guard spans.count < 24 else { return nil }
                spans.append(word.bounds)
            }
        }
        let sideMargin = closed && spans.count >= 5 ? 3 * h : 2 * h
        guard spans.count >= 2, let left = spans.first, let right = spans.last,
              left.minX - layout.box.minX <= sideMargin else { return nil }
        if let stub = layout.stub {
            guard spans.count >= 3, left.maxX < stub.minX, spans[1].minX >= stub.minX - 2,
                  leaf.allSatisfy({ $0.bounds.minX >= stub.minX - 2 }) else { return nil }
        }
        if layout.underlines.isEmpty {
            guard layout.box.maxX - right.maxX <= sideMargin else { return nil }
        } else {
            guard spans.count == layout.underlines.count, zip(spans, layout.underlines).allSatisfy({
                $0.minX >= $1.minX - 2 && $0.maxX <= $1.maxX + 2
            }) else { return nil }
        }

        let data = scan.words.filter { $0.bounds.midY >= layout.separator }
        let labels = data.prefix { $0.bounds.midX <= left.maxX }
        let anchors = tableBaselines(Array(labels), tolerance: 0.6 * h, bounds: \.bounds).map(ScanBand.init)
        let hasMarginNote = layout.box.minX - frame.minX > 16 && frame.maxY - layout.box.maxY > 10
        // Two-column tables with only one or two records lack enough
        // observations for a statistical alignment check. Require three
        // measured rules and two aligned, populated columns in every band.
        let short = closed && spans.count == 2 && anchors.count <= 2 && tier.isEmpty
        let minimum = short ? 1 : layout.plain && (spans.count >= 3 || hasMarginNote) ? 2 : 3
        guard (minimum...128).contains(anchors.count),
              zip(anchors, anchors.dropFirst()).allSatisfy({ (h...3.4 * h).contains($1.center - $0.center) })
        else { return nil }

        // Interior rules are section breaks only when they pass
        // through whitespace between consecutive records.
        for rule in layout.dividers {
            guard zip(anchors, anchors.dropFirst()).contains(where: {
                $0.bounds.maxY <= rule.midY && rule.midY <= $1.bounds.minY
            }), !data.contains(where: { $0.bounds.minY < rule.midY && rule.midY < $0.bounds.maxY })
            else { return nil }
        }

        // Assign by the first column's baselines so a superscript or
        // denominator does not start a new row. Reject text between rows.
        var bands = [[TextLine]](repeating: [], count: anchors.count)
        var index = 0
        var filledToEdge = false
        for word in data.sorted(by: { $0.bounds.midY < $1.bounds.midY }) {
            let y = word.bounds.midY
            // A wrapped definition continues in the second column
            // after the previous line filled the measured column width.
            if layout.underlines.count == 2, index + 1 < anchors.count, word.bounds.minX >= right.minX,
               y - anchors[index].center > h, anchors[index + 1].center - y > h,
               filledToEdge {
                bands[index].append(word)
                continue
            }
            while index + 1 < anchors.count, y > (anchors[index].center + anchors[index + 1].center) / 2 {
                index += 1
                filledToEdge = false
            }
            if layout.box.maxX - word.bounds.maxX <= 3 * h { filledToEdge = true }
            guard abs(y - anchors[index].center) < 0.8 * h else { return nil }
            bands[index].append(word)
        }
        if layout.open {
            guard tier.isEmpty, spans.count >= 4, anchors.count >= 2,
                  anchors.allSatisfy({ $0.words.contains { $0.text.contains(where: \.isLetter) } }),
                  bands.allSatisfy({ record in
                      record.filter { ScanBand.number($0.text) }.count >= spans.count - 2
                  }), leaf.allSatisfy({ $0.text.contains(where: \.isLetter) }) else { return nil }
        }
        var rows: [PaperTable.Row] = []
        if !tier.isEmpty {
            guard let heading = groupedHeading(tier, spans: spans, height: h) else { return nil }
            rows.append(heading)
        }
        if let line = layout.group {
            let title = scan.words.filter { $0.bounds.midY < line.midY }
            let columns = spans.indices.filter { (line.minX...line.maxX).contains(spans[$0].midX) }
            guard columns.count >= 2, columns.count < spans.count, let start = columns.first,
                  let end = columns.last, !title.isEmpty, ScanBand(title).bounds.height <= 1.8 * h,
                  spans[start].minX >= line.minX - 2, spans[end].maxX <= line.maxX + 2,
                  title.allSatisfy({ $0.bounds.minX >= line.minX - 2 && $0.bounds.maxX <= line.maxX + 2 })
            else { return nil }
            var cells = Array(repeating: PaperTable.Cell(runs: [], columnSpan: 1, bounds: nil), count: start)
            cells.append(cell(title[...], span: columns.count))
            cells += Array(repeating: .init(runs: [], columnSpan: 1, bounds: nil), count: spans.count - end - 1)
            rows.append(.init(cells: cells, role: .header, bounds: ScanBand(title).bounds))
        }
        // Two parallel panels can both omit the heading of their stub.
        // Require the same column geometry in each half and verify that
        // only the very end of the second panel may be unfilled.
        let half = spans.count / 2
        let paired = layout.plain && spans.count >= 6 && spans.count.isMultiple(of: 2)
            && anchors.count >= 4 && spans.indices.filter({ col in
                !leaf.contains { spans[col].minX <= $0.bounds.midX && $0.bounds.midX <= spans[col].maxX }
            }) == [0, half] && (1..<half).allSatisfy { col in
                let offset = spans[half + col].midX - spans[col].midX
                return abs(offset - (spans[half].midX - left.midX)) <= h
            }
        for (i, words) in ([leaf] + bands).enumerated() {
            let band = ScanBand(words)
            var rest = band.words[...]
            var cells: [PaperTable.Cell] = []
            for span in spans {
                let part = rest.prefix { $0.bounds.midX <= span.maxX }
                if part.isEmpty {
                    let stub = i == 0 && (layout.stub != nil || layout.open) && cells.isEmpty
                    let pairGap = paired && (i == 0 || (i == anchors.count && cells.count >= half))
                    let sparseTail = !layout.open && spans.count >= 3 && anchors.count >= 4 && span == right && !paired
                    guard stub || pairGap || (i > 0 && (!layout.plain || sparseTail || !tier.isEmpty)) else { return nil }
                }
                cells.append(cell(part))
                rest = rest.dropFirst(part.count)
            }
            if paired, i == anchors.count {
                let missing = cells.suffix(half).filter { $0.runs.isEmpty }.count
                guard missing == 0 || missing == half else { return nil }
            }
            let required = layout.group != nil || layout.underlines.count == 2 ? 1 : 2
            guard rest.isEmpty, cells.filter({ !$0.runs.isEmpty }).count >= required
            else { return nil }
            rows.append(.init(cells: cells, role: i == 0 ? .header : .data, bounds: band.bounds))
        }
        // A complete compact grid can mix decimal, centered and right
        // alignment. Wide, unbroken gutters provide independent evidence.
        let separated = layout.plain && spans.count >= 4 && anchors.count >= 3 &&
            zip(spans, spans.dropFirst()).allSatisfy { $1.minX - $0.maxX >= 2 * h } &&
            rows.suffix(anchors.count).allSatisfy { $0.cells.allSatisfy { $0.bounds != nil } }
        for column in spans.indices {
            let boxes = rows.suffix(short ? rows.count : anchors.count).compactMap { $0.cells[column].bounds }
            if short {
                guard boxes.count == rows.count, rows.allSatisfy({ row in
                    row.cells[column].text.count <= 40 && row.cells[column].text.contains(where: { $0.isLetter || $0.isNumber })
                }), anchors[0].bounds.minY >= layout.separator, ScanBand(leaf).bounds.maxY <= layout.separator,
                spans[1].minX - left.maxX >= 1.3 * h else { return nil }
            }
            if layout.plain, anchors.count < 8, tier.isEmpty, boxes.count * 4 < 3 * anchors.count { return nil }
            guard boxes.count >= 2, 3 * boxes.count >= anchors.count else { return nil }
            if separated && column > 0 { continue }
            guard [\CGRect.minX, \.midX, \.maxX].contains(where: { key in
                      let positions = boxes.map { $0[keyPath: key] }
                      guard let lo = positions.min(), let hi = positions.max() else { return false }
                      if hi - lo <= 0.65 * h { return true }
                      return positions.count >= 8 && hi - lo <= h &&
                          positions.filter { $0 - lo < 0.4 * h }.count * 3 >= positions.count * 2
                  }) else { return nil }
        }
        // Another aligned record below a separator is not a legend.
        // Preserve the crop if the bottom of the body is ambiguous.
        if frame.maxY - layout.box.maxY > h {
            let below = lines.filter { frame.contains($0.bounds.center) && $0.bounds.midY > layout.box.maxY }
            guard below.count <= 32 else { return nil }
            let tail = ScanBand(below)
            guard tail.words.count <= 128 else { return nil }
            if layout.plain, frame.maxY - layout.box.maxY > 12 {
                let notes = tableBaselines(tail.words, tolerance: 0.65 * h, bounds: \.bounds).map(ScanBand.init)
                // Superscript markers occasionally OCR as a separate digit.
                // Never remove a continuation row with aligned fields.
                if !notes.isEmpty, notes.count <= 8, notes.allSatisfy({ note in
                    guard let marker = note.words.first, let first = marker.text.first,
                          marker.bounds.minX < spans[1].minX, note.words.count >= 2,
                          marker.text.count == 1 || !first.isLetter && !first.isNumber,
                          note.words.contains(where: { $0.text.filter(\.isLetter).count >= 3 }),
                          zip(note.words, note.words.dropFirst()).allSatisfy({ $1.bounds.minX - $0.bounds.maxX < h })
                    else { return false }
                    return true
                }) {
                    return (frame, PaperTable(columnCount: spans.count, rows: rows))
                }
                guard let start = below.map(\.bounds.minX).min(), start < layout.box.minX - h,
                      let y = below.map(\.bounds.minY).min(), y - layout.box.maxY > h / 2 else { return nil }
            }
            guard tail.words.allSatisfy({ word in
                !ScanBand.number(word.text) || !spans.contains(where: {
                    abs($0.midX - word.bounds.midX) < h || abs($0.minX - word.bounds.minX) < h / 2
                })
            }) else { return nil }
        }
        // Keep any legend in the original crop, outside the structured cells.
        return (frame, PaperTable(columnCount: spans.count, rows: rows))
    }

    /// For an unruled upper tier require multiple headings with a unique
    /// centered interval of leaf columns each. No overlapping spans or
    /// holes between groups, and no guesses from the label vocabulary.
    private static func groupedHeading(_ words: [TextLine], spans: [CGRect], height: CGFloat) -> PaperTable.Row? {
        guard spans.count >= 4, words.count <= 48 else { return nil }
        var labels: [[TextLine]] = []
        for word in words {
            if let prior = labels.last?.last, word.bounds.minX - prior.bounds.maxX < height {
                labels[labels.count - 1].append(word)
            } else { labels.append([word]) }
        }
        guard labels.count >= 2, 2 * labels.count <= spans.count else { return nil }
        var cells: [PaperTable.Cell] = []
        var next = 0
        for (i, label) in labels.enumerated() {
            let limit = spans.count - 2 * (labels.count - 1 - i)
            let box = ScanBand(label).bounds
            var match: Range<Int>?
            for start in next..<(limit - 1) where next == 0 || start == next {
                for end in (start + 1)..<limit {
                    let center = (spans[start].midX + spans[end].midX) / 2
                    guard abs(center - box.midX) <= 1.2 * height, box.minX >= spans[start].minX,
                          box.maxX <= spans[end].maxX else { continue }
                    guard match == nil else { return nil }
                    match = start..<(end + 1)
                }
            }
            guard let range = match else { return nil }
            for _ in next..<range.lowerBound { cells.append(cell([])) }
            cells.append(cell(label[...], span: range.count))
            next = range.upperBound
        }
        guard next == spans.count else { return nil }
        return PaperTable.Row(cells: cells, role: .header, bounds: ScanBand(words).bounds)
    }

    private static func cell(_ words: ArraySlice<TextLine>, span: Int = 1) -> PaperTable.Cell {
        guard !words.isEmpty else { return .init(runs: [], columnSpan: span, bounds: nil) }
        if words.count == 1, let word = words.first {
            let run = PaperTable.TextRun(text: word.text, isBold: false, isUnderlined: false)
            return .init(runs: [run], columnSpan: span, bounds: word.bounds)
        }
        // Superscript note markers can shift the OCR baseline without
        // changing reading order. Keep the x order of disjoint fragments.
        let ordered: [TextLine]
        if zip(words, words.dropFirst()).allSatisfy({ $0.bounds.maxX <= $1.bounds.minX &&
            $0.bounds.minY < $1.bounds.maxY && $1.bounds.minY < $0.bounds.maxY }) {
            ordered = Array(words)
        } else {
            ordered = tableBaselines(Array(words), tolerance: 3.5, bounds: \.bounds)
                .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
        }
        let text = ordered.map(\.text).joined(separator: " ")
        let run = PaperTable.TextRun(text: text, isBold: false, isUnderlined: false)
        return .init(runs: [run], columnSpan: span, bounds: words.reduce(.null) { $0.union($1.bounds) })
    }
}
