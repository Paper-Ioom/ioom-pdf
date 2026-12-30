import CoreGraphics
import Foundation

extension FormRaster {
    /// A caption may be unreadable in the installed OCR language. Recover
    /// booktabs-style tables from the existing horizontal rule samples.
    /// Preserve precedence for captioned tables and closed forms.
    func openTables(_ edges: [CGRect], lines: [TextLine], excluding: [ScannedTable],
                    expandable: [ScannedTable] = []) -> [ScannedTable] {
        guard (2...64).contains(edges.count) else { return [] }
        var pending = edges
        var output = [ScannedTable]()
        var budget = 2_500_000
        lazy var hasCaption = lines.contains { PageLayout.captionKind($0.text) == .table }
        while pending.count >= 2, let first = pending.first {
            func aligned(_ edge: CGRect) -> Bool {
                abs(edge.minX - first.minX) <= 5 && abs(edge.maxX - first.maxX) <= 5
            }
            let narrow = first.width < 100
            let group = pending.filter { edge in
                aligned(edge) || (narrow && abs(edge.maxX - first.maxX) <= 4 &&
                                  (0...24).contains(first.minX - edge.minX))
            }
            pending.removeAll(where: aligned)
            // A second panel can reuse the same margins. Separate it
            // only across a whitespace gap wider than both headers.
            let blocks: [[CGRect]]
            // A short heading followed only by deep sections has no
            // repeated heading. Check for multiple lines per section below.
            let sectioned = !narrow && (4...12).contains(group.count) &&
                zip(group.dropFirst(), group.dropFirst(2)).allSatisfy {
                    $1.midY - $0.midY > 1.5 * (group[1].midY - group[0].midY)
                }
            if narrow {
                blocks = narrowPanels(group)
            } else if group.count == 6, group[3].minY - group[2].maxY > max(
                group[sectioned ? 2 : 1].midY - group[0].midY,
                group[sectioned ? 5 : 4].midY - group[3].midY
            ) {
                // Even a deep second header can start a separate table.
                // When both patterns fit, require a gap larger than either table.
                blocks = [Array(group.prefix(3)), Array(group.suffix(3))]
            } else if (4...5).contains(group.count),
                      group[3].minY - group[2].maxY > max(60, group[2].maxY - group[0].minY) {
                // Distant page furniture can have exactly the table's margins.
                blocks = sectioned ? [group, Array(group.prefix(3))] : [Array(group.prefix(3))]
            } else if (4...5).contains(group.count),
                      group[group.count - 3].minY - group[group.count - 4].maxY >
                      max(60, group.last!.maxY - group[group.count - 3].minY) {
                blocks = sectioned ? [group, Array(group.suffix(3))] : [Array(group.suffix(3))]
            } else if sectioned || group.count == 2 || group.count == 3 || group.count == 5 {
                blocks = [group]
            } else { continue }
            for block in blocks {
                let frame = block.reduce(CGRect.null) { $0.union($1) }
                guard frame.height >= 36, frame.height <= 540,
                      !excluding.contains(where: { $0.bounds.intersects(frame) }),
                      !output.contains(where: { $0.bounds.intersects(frame) }),
                      !hasCaption
                else { continue }
                let intervals = zip(block, block.dropFirst()).map { $1.midY - $0.midY }
                if block.count == 2 {
                    guard frame.width >= 180, (44...190).contains(frame.height) else { continue }
                } else {
                    guard intervals.allSatisfy({ $0 >= 10 }), intervals[0] <= 48,
                          sectioned || intervals.count == 2 ||
                          (abs(intervals[0] - intervals[2]) <= 4 && intervals[1] > intervals[0])
                    else { continue }
                }
                let interior = edges.filter {
                    !aligned($0) && frame.contains($0.center) && $0.width > 0.3 * frame.width &&
                    (!narrow || abs($0.midY - frame.maxY) > 2)
                }
                if let bar = interior.first {
                    guard interior.count == 1, block.count == 3, frame.contains(bar),
                          bar.midY - block[0].midY >= 10, block[1].midY - bar.midY >= 10 else { continue }
                }
                let overlap = expandable.filter { $0.bounds.intersects(frame) }
                if let part = overlap.first {
                    guard overlap.count == 1, block.count == 3, part.inferred != nil, part.headerGroup == nil,
                          part.grid.verticalRules == nil, part.grid.rows.count >= 4, frame.contains(part.bounds),
                          part.bounds.width >= frame.width * 0.5, part.bounds.height <= frame.height * 0.8
                    else { continue }
                }
                guard let table = openTable(block, frame: frame, lines: lines, bar: interior.first,
                                            sectioned: sectioned && block.count > 3, budget: &budget)
                else { continue }
                if let part = overlap.first {
                    let old = part.grid, new = table.grid
                    guard new.columns.count == old.columns.count, new.rows.count >= old.rows.count + 2,
                          (1..<(old.columns.count - 1)).allSatisfy({ abs(old.columns[$0] - new.columns[$0]) <= 8 }),
                          old.rows.dropFirst().dropLast().allSatisfy({ y in new.rows.contains { abs(y - $0) <= 3 } })
                    else { continue }
                }
                output.append(table)
            }
        }
        return output
    }

    /// Repeated narrow panels can share their right edge with a sample
    /// from the adjacent paragraph. Use the top stroke to clip that tail.
    private func narrowPanels(_ group: [CGRect]) -> [[CGRect]] {
        guard group.count >= 5, let anchor = group.first else { return [] }
        var panels = [[CGRect]]()
        for rule in group {
            let clipped = CGRect(x: anchor.minX, y: rule.minY, width: anchor.width, height: rule.height)
            if let last = panels.last?.last, clipped.midY - last.midY <= anchor.width * 0.8 {
                panels[panels.count - 1].append(clipped)
            } else { panels.append([clipped]) }
        }
        guard panels.count >= 2, let model = panels.first(where: { $0.count == 3 }) else { return [] }
        let height = model[2].midY - model[0].midY, heading = model[1].midY - model[0].midY
        let confirmed = panels.compactMap { panel -> [CGRect]? in
            guard (2...3).contains(panel.count), let first = panel.first, let last = panel.last,
                  abs(last.midY - first.midY - height) <= 5 else { return nil }
            if panel.count == 3 { return abs(panel[1].midY - first.midY - heading) <= 4 ? panel : nil }
            // Never infer the absent separator from a neighboring panel
            // alone. Check for actual dashes at the predicted position.
            let left = max(0, Int(first.minX * sx)), right = min(width, Int(first.maxX * sx))
            let start = max(0, Int((first.midY + heading - 4) * sy))
            let end = min(self.height, Int((first.midY + heading + 4) * sy))
            guard start < end, right > left else { return nil }
            for y in start..<end {
                let row = bytes.advanced(by: y * pitch)
                var runs = 0, hits = 0, gap = 0
                for x in left..<right {
                    if row[x] < 180 {
                        if gap > 0 { runs += 1 }
                        hits += 1
                        gap = 0
                    } else {
                        gap += 1
                        if gap > Int(7 * sx) { break }
                    }
                }
                if gap <= Int(7 * sx), runs >= 5, hits * 3 >= right - left {
                    let middle = CGRect(x: first.minX, y: CGFloat(y) / sy, width: first.width, height: 1 / sy)
                    return [first, middle, last]
                }
            }
            return nil
        }
        return confirmed.count >= 2 ? confirmed : []
    }

    private func openTable(_ rules: [CGRect], frame: CGRect, lines: [TextLine], bar: CGRect?,
                           sectioned: Bool, budget: inout Int) -> ScannedTable? {
        let left = max(0, Int(frame.minX * sx)), right = min(width, Int(ceil(frame.maxX * sx)))
        let top = max(0, Int(frame.minY * sy)), bottom = min(height, Int(ceil(frame.maxY * sy)))
        guard right > left, bottom > top, (right - left) * (bottom - top) <= budget else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard local.count >= 2, local.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 1024 else { return nil }
        let words = ScanBand(local).words
        guard words.count >= 4 else { return nil }
        let pair = rules.count == 2 ? recordPair(words, in: frame) : nil
        guard rules.count > 2 || pair != nil else { return nil }
        budget -= (right - left) * (bottom - top)
        // Remove the measured strokes from the projection. A vertical
        // rail contributes to every scanline, so subtract it before
        // deciding which horizontal strips actually contain text.
        var columns = Array(repeating: 0, count: right - left)
        var rows = Array(repeating: 0, count: bottom - top)
        let pad = max(1, Int(1.5 * sy))
        let centers = rules.map { Int(($0.midY * sy).rounded()) }
        let columnStart = bar.map { Int(($0.midY * sy).rounded()) + pad + 1 } ?? top
        guard columnStart < bottom else { return nil }
        var count = 0
        for y in columnStart..<bottom where !centers.contains(where: { abs(y - $0) <= pad }) {
            let row = bytes.advanced(by: pitch * y + left)
            var hits = 0
            for i in columns.indices where row[i] < 170 {
                columns[i] += 1
                hits += 1
            }
            count += 1
            rows[y - top] = hits
        }
        guard count > 0 else { return nil }
        let rails = columns.indices.filter { columns[$0] * 100 >= count * 85 }
        guard CGFloat(rails.count) <= 4 * sx else { return nil }
        // Also suppress the antialiased pixels adjacent to a rule.
        for i in rails {
            for j in max(0, i - 1)...min(columns.count - 1, i + 1) { columns[j] = 0 }
        }
        func clusters(_ projection: [Int], threshold: Int, gap: Int) -> [Range<Int>] {
            var runs = [Range<Int>]()
            for i in projection.indices where projection[i] >= threshold {
                if let last = runs.last, i - last.upperBound <= gap {
                    runs[runs.count - 1] = last.lowerBound..<(i + 1)
                } else {
                    runs.append(i..<(i + 1))
                }
            }
            return runs
        }
        var fields = pair == nil ? clusters(columns, threshold: 1, gap: Int(6 * sx)) : []
        let narrow = frame.width < 100
        // Thin, detached fragments of a glyph are not separate rows.
        var strips = clusters(rows, threshold: rails.count + max(2, Int(sx)), gap: Int((narrow ? 3 : 1.35) * sy))
            .filter { fields.count < 3 || CGFloat($0.count) >= sy }
        if let pair {
            let cut = Int((pair.x * sx).rounded()) - left
            let inset = max(1, Int(sx))
            guard rails.isEmpty, strips.count == pair.rows, cut > inset, cut + inset < columns.count,
                  columns[(cut - inset)..<(cut + inset)].allSatisfy({ $0 == 0 }) else { return nil }
            fields = [0..<cut, cut..<columns.count]
        } else if (3...17).contains(fields.count), rules.count == 3 {
            // A short suffix in the heading alone can look like a narrow
            // column. Keep symbol columns with even one mark in the body.
            let body = min(bottom - pad - 1, centers[1] + pad + 1)
            for c in fields.indices.reversed() where c > 0 && fields[c].count <= Int(6 * sx) {
                let prev = fields[c - 1], field = fields[c]
                guard field.lowerBound - prev.upperBound <= Int(8 * sx),
                      c + 1 == fields.count || fields[c + 1].lowerBound - field.upperBound > Int(8 * sx),
                      !(body..<(bottom - pad - 1)).contains(where: { y in
                          let row = bytes.advanced(by: pitch * y + left)
                          return field.contains { row[$0] < 170 }
                      }) else { continue }
                fields[c - 1] = prev.lowerBound..<field.upperBound
                fields.remove(at: c)
            }
        }
        let notes = sectioned && rails.isEmpty && fields.count >= 3
        if notes {
            // A notes column can wrap between every pair of records.
            // Project only the common data columns and demand matching
            // ink in every one of them before ignoring any trailing ink.
            guard fields.count <= 12,
                  let end = fields.dropLast().last?.upperBound, end * 2 >= columns.count,
                  end * rows.count <= budget else { return nil }
            budget -= end * rows.count
            var body = rows
            for y in rows.indices where rows[y] > 0 {
                let row = bytes.advanced(by: pitch * (top + y) + left)
                var n = 0
                for i in 0..<end where row[i] < 170 { n += 1 }
                body[y] = n
            }
            strips = clusters(body, threshold: max(2, Int(sx)), gap: Int(1.35 * sy))
        }
        guard (2...16).contains(fields.count), (2...96).contains(strips.count),
              fields.allSatisfy({ CGFloat($0.count) >= 3 * sx }),
              strips.allSatisfy({ CGFloat($0.count) >= 2 * sy }) else { return nil }
        let x = [frame.minX] + zip(fields, fields.dropFirst()).map {
            (CGFloat(left) + CGFloat($0.upperBound + $1.lowerBound) / 2) / sx
        } + [frame.maxX]
        let baselines = strips.map { (CGFloat(top) + CGFloat($0.lowerBound + $0.upperBound) / 2) / sy }
        var y = [bar?.midY ?? frame.minY]
        var headers = Set<Int>()
        for k in 1..<rules.count {
            var positions = baselines.filter { $0 > rules[k - 1].midY && $0 < rules[k].midY }
            guard !positions.isEmpty else { return nil }
            if sectioned && k > 1 && positions.count < 2 { return nil }
            if (k == 1 || !sectioned && k % 2 == 1) && pair == nil {
                guard positions.count <= 2 else { return nil }
                // Two matching bands, each with the same pair of lines,
                // are parallel records. A wrapped heading lacks this repeat.
                if bar == nil, rules.count == 3, fields.count >= 3, positions.count == 2, baselines.count == 4,
                   abs(rules[1].midY * 2 - rules[0].midY - rules[2].midY) <= 3,
                   abs((baselines[3] - baselines[2]) - (baselines[1] - baselines[0])) <= 2 {
                    y.append((positions[0] + positions[1]) / 2)
                } else {
                    headers.insert(y.count - 1)
                }
            } else {
                let gaps = zip(positions, positions.dropFirst()).map { $1 - $0 }
                if k == 2, rules.count == 3, fields.count == 2, !rails.isEmpty, positions.count >= 5,
                   let shortest = gaps.min(), let longest = gaps.max(), shortest >= 7, longest <= 1.5 * shortest {
                    // A short continuation may be the only ink on a line.
                    // Require an empty key, a full preceding description,
                    // and the same left edge on both description lines.
                    let bands = strips.filter { top + $0.lowerBound > centers[1] }
                    if bands.count == positions.count {
                        func extent(_ row: Range<Int>, _ field: Range<Int>) -> Range<Int>? {
                            var a = field.upperBound, b = field.lowerBound
                            for v in row {
                                let pixels = bytes.advanced(by: pitch * (top + v) + left)
                                for u in field where pixels[u] < 170 && columns[u] > 0 {
                                    a = min(a, u)
                                    b = max(b, u + 1)
                                }
                            }
                            return a < b ? a..<b : nil
                        }
                        let blanks = bands.indices.filter { extent(bands[$0], fields[0]) == nil }
                        if let i = blanks.first, blanks.count == 1, i > 0, i + 1 < bands.count,
                           let previous = extent(bands[i - 1], fields[1]), let next = extent(bands[i], fields[1]),
                           previous.count * 5 >= fields[1].count * 4, next.count * 2 < previous.count,
                           CGFloat(abs(previous.lowerBound - next.lowerBound)) <= 2 * sx {
                            y += (1..<positions.count).compactMap { j in
                                j == i ? nil : (positions[j - 1] + positions[j]) / 2
                            }
                            y.append(frame.maxY)
                            continue
                        }
                    }
                }
                if let small = gaps.min(), let large = gaps.max(), small < 7 || large > 1.5 * small {
                    guard rules.count == 3,
                          let recovered = variableRows(words, columns: x, below: rules[1].midY, bottom: frame.maxY),
                          abs(recovered.count - positions.count) <= max(1, positions.count / 6) else { return nil }
                    positions = recovered
                }
                y += zip(positions, positions.dropFirst()).map { ($0 + $1) / 2 }
            }
            y.append(k == rules.count - 1 ? frame.maxY : rules[k].midY)
        }
        let nr = y.count - 1, nc = x.count - 1
        guard nr >= 3 || nc >= 3, nr * nc <= 512 else { return nil }
        var slots = Array(repeating: [TextLine](), count: nr * nc)
        var parent = [TextLine]()
        for word in words {
            if narrow && abs(word.bounds.midY - rules[1].midY) <= 3 { continue }
            if let bar, word.bounds.midY < bar.midY {
                parent.append(word)
                continue
            }
            guard let col = x.firstIndex(where: { $0 > word.bounds.midX }), col > 0,
                  let row = y.firstIndex(where: { $0 > word.bounds.midY }), row > 0 else { return nil }
            // Do not assign a fused word across an independently verified
            // gutter. The original table image is retained for inspection.
            guard word.bounds.minX >= x[col - 1] - 5, word.bounds.maxX <= x[col] + 5 else { continue }
            if word.text.allSatisfy({ $0 == "|" }),
               rails.contains(where: { abs(CGFloat(left + $0) / sx - word.bounds.midX) <= 2 }) { continue }
            slots[(row - 1) * nc + col - 1].append(word)
        }
        // A symbol may leave no OCR text. Confirm such a slot only from
        // ink inside the column, away from both horizontal and vertical rules.
        func hasInk(_ r: Int, _ c: Int) -> Bool {
            let start = max(top, Int(y[r] * sy) + pad + 1)
            let end = min(bottom, Int(y[r + 1] * sy) - pad)
            guard start < end else { return false }
            var hits = 0
            for j in start..<end {
                let row = bytes.advanced(by: pitch * j + left)
                for i in fields[c] where columns[i] > 0 && row[i] < 170 {
                    hits += 1
                    if hits >= max(4, Int(sx * sy)) { return true }
                }
            }
            return false
        }
        var support = Array(repeating: 0, count: nc)
        var texts = 0, complete = 0, singletons = 0
        var records = [PaperTable.Row]()
        for r in 0..<nr {
            var cells = [PaperTable.Cell]()
            var populated = 0
            for c in 0..<nc {
                let field = slots[r * nc + c]
                let box = CGRect(x: x[c], y: y[r], width: x[c + 1] - x[c], height: y[r + 1] - y[r])
                if !field.isEmpty { texts += 1 }
                if !field.isEmpty || hasInk(r, c) {
                    support[c] += 1
                    populated += 1
                }
                let parts = tableBaselines(field, tolerance: 4, bounds: \.bounds)
                let text = parts.flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }.map(\.text).joined(separator: " ")
                let runs: [PaperTable.TextRun] = text.isEmpty ? [] :
                    [.init(text: text, isBold: false, isUnderlined: false)]
                cells.append(.init(runs: runs, columnSpan: 1, bounds: box))
            }
            if populated == nc { complete += 1 }
            guard populated >= 2 || (populated == 1 && (nr >= 5 || pair != nil) && (r > 0 || nc == 2))
            else { return nil }
            if populated == 1 { singletons += 1 }
            records.append(.init(cells: cells, role: headers.contains(r) ? .header : .data,
                                 bounds: CGRect(x: frame.minX, y: y[r], width: frame.width, height: y[r + 1] - y[r])))
        }
        if narrow {
            guard nr >= 3, nc >= 3, complete == nr, texts >= nc else { return nil }
        } else if texts * 2 < nr * nc { return nil }
        if notes {
            guard nr >= 7, headers == [0], support.dropLast().allSatisfy({ $0 == nr }), complete >= 2 else { return nil }
        }
        let dense = (complete * 2 >= nr || (singletons == 1 && nc >= 3 && complete * 2 == nr - 1))
            && support.allSatisfy { $0 >= 2 && $0 * 2 >= nr }
        if nc > 2 && singletons > 0 {
            guard dense, singletons == 1, support.contains(nr) else { return nil }
        }
        // Sparse comparison tables have two stable tracks throughout,
        // plus optional columns with a heading and at least two values.
        if !dense {
            guard headers.count == 1, nr >= 5, complete >= 2, support.filter({ $0 >= nr - 1 }).count >= 2,
                  support.indices.allSatisfy({ support[$0] >= 3 && (support[$0] * 2 >= nr || !slots[$0].isEmpty) })
            else { return nil }
        }
        if let bar {
            // The partial rule covers the children, not necessarily the
            // entire trailing margin. Require a centered parent above it.
            let children = fields.indices.filter {
                let center = (CGFloat(left) + CGFloat(fields[$0].lowerBound + fields[$0].upperBound) / 2) / sx
                return center >= bar.minX && center <= bar.maxX
            }
            let title = parent.reduce(CGRect.null) { $0.union($1.bounds) }
            guard children.count >= 2, children.count < nc, let start = children.first, let end = children.last,
                  bar.minX >= x[start] - 4, bar.maxX <= x[end + 1] + 4,
                  abs(title.midX - bar.midX) <= 5, title.width <= bar.width + 4, headers.contains(0)
            else { return nil }
            let text = parent.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " ")
            var cells = [PaperTable.Cell]()
            for c in 0..<nc where c <= start || c > end {
                let span = c == start ? children.count : 1
                let rect = CGRect(x: x[c], y: frame.minY, width: x[c + span] - x[c], height: bar.midY - frame.minY)
                let runs: [PaperTable.TextRun] = c == start ? [.init(text: text, isBold: false, isUnderlined: false)] : []
                cells.append(.init(runs: runs, columnSpan: span, bounds: rect))
            }
            let bounds = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: bar.midY - frame.minY)
            records.insert(.init(cells: cells, role: .header, bounds: bounds), at: 0)
            y.insert(frame.minY, at: 0)
        } else if headers.count == 1, nr >= 4, nc >= 3 {
            for c in 0..<nc where slots[c].count >= 3 {
                if let result = groupedMarks(c, x: x, y: y, slots: slots, records: records) { return result }
            }
        }
        let grid = TableGrid(columns: x, rows: y, verticalRules: nil)
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        table.inferred = .init(columnCount: nc, rows: records)
        return table
    }

    /// Without a header rule, demand a unique second start repeated on
    /// every line and one continuous gutter. Allow a final continuation.
    private func recordPair(_ words: [TextLine], in frame: CGRect) -> (x: CGFloat, rows: Int)? {
        guard (7...192).contains(words.count) else { return nil }
        let rows = tableBaselines(words, tolerance: 5, bounds: \.bounds)
        guard (4...16).contains(rows.count), let first = rows.first else { return nil }
        let starts = rows.compactMap { $0.map(\.bounds.minX).min() }
        guard let left = starts.min(), left - frame.minX <= 14,
              starts.dropLast().allSatisfy({ abs($0 - left) <= 2 }) else { return nil }
        var split: CGFloat?
        for label in first {
            let x = label.bounds.minX
            guard (0.25...0.75).contains((x - frame.minX) / frame.width),
                  rows.allSatisfy({ row in row.contains { abs($0.bounds.minX - x) <= 2 } }) else { continue }
            let ends = words.lazy.filter { $0.bounds.minX < x - 2 }.map(\.bounds.maxX)
            guard let end = ends.max(), x - end >= 3 else { continue }
            guard split == nil else { return nil }
            split = (x + end) / 2
        }
        return split.map { ($0, rows.count) }
    }

    /// Large glyphs can bridge the whitespace between successive rows.
    /// Recover the leading from a single text track only if other columns
    /// corroborate the baselines and local changes in pitch are gradual.
    private func variableRows(_ words: [TextLine], columns: [CGFloat],
                              below top: CGFloat, bottom: CGFloat) -> [CGFloat]? {
        guard columns.count >= 4 else { return nil }
        var tracks = Array(repeating: [CGFloat](), count: columns.count - 1)
        for word in words where word.bounds.midY > top {
            guard let c = columns.firstIndex(where: { $0 > word.bounds.midX }), c > 0 else { continue }
            tracks[c - 1].append(word.bounds.midY)
        }
        for i in tracks.indices {
            var ys = [CGFloat]()
            for point in tracks[i].sorted() {
                if let prev = ys.last, point - prev < 5 { continue }
                ys.append(point)
            }
            tracks[i] = ys
        }
        for ys in tracks.sorted(by: { $0.count > $1.count }) where (5...95).contains(ys.count) {
            let gaps = zip(ys, ys.dropFirst()).map { $1 - $0 }
            guard let minGap = gaps.min(), minGap >= 7, let maxGap = gaps.max(), maxGap <= minGap * 3,
                  ys[0] - top <= gaps[0] * 1.25, let last = ys.last, last < bottom, bottom - last <= gaps.last! * 1.25,
                  zip(gaps, gaps.dropFirst()).allSatisfy({ max($0, $1) <= min($0, $1) * 1.6 })
            else { continue }
            let supported = ys.filter { y in
                tracks.lazy.filter { $0.contains { abs($0 - y) <= 4 } }.prefix(2).count == 2
            }
            if supported.count * 4 >= ys.count * 3 { return ys }
        }
        return nil
    }
}

extension FormRaster {
    /// A spanning label can obscure all gutters beneath it. Only split
    /// when each leaf label has its own repeated, centered ink marks.
    private func groupedMarks(_ c: Int, x: [CGFloat], y: [CGFloat], slots: [[TextLine]],
                              records: [PaperTable.Row]) -> ScannedTable? {
        let n = x.count - 1
        let title = slots[c], middle = (y[0] + y[1]) / 2
        let parent = title.filter { $0.bounds.midY < middle }
        let leaves = title.filter { $0.bounds.midY >= middle }
        guard (2...8).contains(leaves.count), !parent.isEmpty,
              let last = parent.map(\.bounds.midY).max(), let first = leaves.map(\.bounds.midY).min(),
              first - last >= (y[1] - y[0]) * 0.22,
              zip(leaves, leaves.dropFirst()).allSatisfy({ $1.bounds.minX - $0.bounds.maxX >= 4 })
        else { return nil }
        let parentBox = parent.reduce(CGRect.null) { $0.union($1.bounds) }
        let childBox = leaves.reduce(CGRect.null) { $0.union($1.bounds) }
        guard abs(parentBox.midX - childBox.midX) < 5, parentBox.width >= childBox.width * 0.7 else { return nil }
        let cuts = zip(leaves, leaves.dropFirst()).map { ($0.bounds.midX + $1.bounds.midX) / 2 }
        let edges = [x[c]] + cuts + [x[c + 1]]
        let separator = (last + first) / 2
        var rows = [PaperTable.Row]()
        var upper = records[0].cells
        var lower = [PaperTable.Cell]()
        for i in 0..<n {
            let rect = CGRect(x: x[i], y: separator, width: x[i + 1] - x[i], height: y[1] - separator)
            if i != c {
                upper[i].rowSpan = 2
                lower.append(.init(runs: [], columnSpan: 1, bounds: nil, rowSpan: 0))
                continue
            }
            let label = parent.map(\.text).joined(separator: " ")
            upper[i] = .init(runs: [.init(text: label, isBold: false, isUnderlined: false)],
                             columnSpan: leaves.count, bounds: parentBox)
            for (j, leaf) in leaves.enumerated() {
                let field = CGRect(x: edges[j], y: rect.minY, width: edges[j + 1] - edges[j], height: rect.height)
                lower.append(.init(runs: [.init(text: leaf.text, isBold: false, isUnderlined: false)],
                                   columnSpan: 1, bounds: field))
            }
        }
        let full = records[0].bounds
        rows.append(.init(cells: upper, role: .header, bounds: CGRect(x: full.minX, y: full.minY,
                                                                    width: full.width, height: separator - full.minY)))
        rows.append(.init(cells: lower, role: .header, bounds: CGRect(x: full.minX, y: separator,
                                                                    width: full.width, height: full.maxY - separator)))
        var hits = Array(repeating: 0, count: leaves.count)
        for r in 1..<records.count {
            var cells = records[r].cells
            var children = [PaperTable.Cell]()
            let a = max(0, Int((y[r] + 1.5) * sy)), b = min(height, Int((y[r + 1] - 1.5) * sy))
            guard b > a else { return nil }
            for (j, leaf) in leaves.enumerated() {
                let left = max(0, Int(edges[j] * sx)), right = min(width, Int(edges[j + 1] * sx))
                guard right > left else { return nil }
                var lo = right, hi = left - 1
                for v in a..<b {
                    let line = bytes.advanced(by: v * pitch)
                    for u in left..<right where line[u] < 170 {
                        lo = min(lo, u)
                        hi = max(hi, u)
                    }
                }
                let field = CGRect(x: edges[j], y: y[r], width: edges[j + 1] - edges[j], height: y[r + 1] - y[r])
                let words = slots[r * n + c].filter { field.contains($0.bounds.center) }
                if hi >= lo {
                    guard CGFloat(hi - lo + 1) <= 6 * sx,
                          abs(CGFloat(lo + hi + 1) / (2 * sx) - leaf.bounds.midX) <= 3 else { return nil }
                    hits[j] += 1
                } else if !words.isEmpty { return nil }
                let runs = words.map { PaperTable.TextRun(text: $0.text, isBold: false, isUnderlined: false) }
                children.append(.init(runs: runs, columnSpan: 1, bounds: field))
            }
            cells.replaceSubrange(c...c, with: children)
            rows.append(.init(cells: cells, role: .data, bounds: records[r].bounds))
        }
        guard hits.allSatisfy({ $0 >= 2 }) else { return nil }
        var xs = x, ys = y
        xs.insert(contentsOf: cuts, at: c + 1)
        ys.insert(separator, at: 1)
        let grid = TableGrid(columns: xs, rows: ys, verticalRules: nil)
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        table.inferred = .init(columnCount: xs.count - 1, rows: rows)
        return table
    }
}
