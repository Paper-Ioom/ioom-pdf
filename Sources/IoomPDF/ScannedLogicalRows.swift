import CoreGraphics
import Foundation

/// Compare the baselines in all columns before splitting a physical band.
/// Only use the words from the first pass. In particular, never infer a
/// value by copying a label into the records below it.
enum ScannedLogicalRows {
    typealias Slots = [[TextLine]]

    private static func box(_ words: [TextLine]) -> CGRect {
        words.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    private static func cell(_ words: [TextLine], width: Int = 1, height: Int? = nil) -> PaperTable.Cell {
        let runs: [PaperTable.TextRun] = words.isEmpty ? [] :
            [.init(text: words.map(\.text).joined(separator: " "), isBold: false, isUnderlined: false)]
        return .init(runs: runs, columnSpan: width, bounds: words.isEmpty ? nil : box(words), rowSpan: height)
    }

    private static func aligned(_ fields: [CGRect], h: CGFloat) -> Bool {
        guard fields.count >= 2 else { return false }
        return [\CGRect.minX, \.midX, \.maxX].contains { key in
            let positions = fields.map { $0[keyPath: key] }
            return positions.max()! - positions.min()! <= h
        }
    }

    /// Require independent child columns and a complete neighboring
    /// record, so two wrapped prose fields alone cannot create a span.
    static func split(_ rows: [PaperTable.Row], groups: [Range<Int>], slots: [Slots],
                      bands: [ScanBand], height h: CGFloat) -> [PaperTable.Row] {
        guard rows.count == groups.count, let n = rows.first?.cells.count, n >= 3,
              groups.contains(where: { $0.count >= 3 }) else { return rows }
        var result: [PaperTable.Row] = []
        for (i, range) in groups.enumerated() {
            let row = rows[i]
            guard row.role == .data, (3...16).contains(range.count),
                  let witness = [i - 1, i + 1].first(where: {
                      rows.indices.contains($0) && rows[$0].role == .data && groups[$0].count == 1 &&
                          rows[$0].cells.allSatisfy { $0.bounds != nil }
                  }),
                  let children = splitBand(range, slots: slots, bands: bands,
                                           witness: rows[witness], height: h) else {
                result.append(row)
                continue
            }
            result += children
        }
        return result
    }

    private static func splitBand(_ range: Range<Int>, slots: [Slots], bands: [ScanBand],
                                  witness: PaperTable.Row, height h: CGFloat) -> [PaperTable.Row]? {
        let first = range.lowerBound, last = range.upperBound - 1
        let pitch = (bands[last].center - bands[first].center) / CGFloat(range.count - 1)
        guard (h...3 * h).contains(pitch), range.dropFirst().allSatisfy({
            abs(bands[$0].center - bands[$0 - 1].center - pitch) < pitch * 0.25
        }) else { return nil }
        let middle = (bands[first].center + bands[last].center) / 2
        var shared: [Int: PaperTable.Cell] = [:]
        var short = 0
        for c in witness.cells.indices {
            let fields = range.map { slots[$0][c] }.filter { !$0.isEmpty }
            guard let neighbor = witness.cells[c].bounds,
                  aligned(fields.map(box) + [neighbor], h: h) else { return nil }
            if fields.count == 1 {
                guard abs(box(fields[0]).midY - middle) < 0.45 * pitch else { return nil }
                shared[c] = cell(fields[0], height: range.count)
            } else {
                guard fields.count == range.count else { return nil }
                if fields.allSatisfy({ $0.count == 1 }) { short += 1 }
            }
        }
        guard !shared.isEmpty, short >= 2 else { return nil }
        let extent = bands[range].reduce(CGRect.null) { $0.union($1.bounds) }
        return range.map { r in
            var rect = CGRect.null
            let fields = witness.cells.indices.map { c -> PaperTable.Cell in
                if let anchor = shared[c] { return r == first ? anchor : cell([], height: 0) }
                let value = cell(slots[r][c])
                rect = rect.union(value.bounds!)
                return value
            }
            return .init(cells: fields, role: .data, bounds: CGRect(x: extent.minX,
                y: rect.minY, width: extent.width, height: rect.height))
        }
    }

    /// A box may have just an outer border and one header rule. Refine
    /// only if the two physical cells contain matching lists throughout.
    static func pairedList(_ table: PaperTable, grid: TableGrid, lines: [TextLine]) -> PaperTable? {
        guard table.columnCount == 2, table.rows.count == 2, grid.columns.count == 3, grid.rows.count == 3,
              grid.rows[2] - grid.rows[1] >= 5 * (grid.rows[1] - grid.rows[0]),
              table.rows.allSatisfy({ $0.cells.count == 2 && $0.cells.allSatisfy {
                  $0.rowSpan == nil && !$0.runs.isEmpty
              } }) else { return nil }
        let body = CGRect(x: grid.columns[0], y: grid.rows[1], width: grid.bounds.width,
                          height: grid.rows[2] - grid.rows[1])
        let local = Array(lines.lazy.filter { body.contains($0.bounds.center) }.prefix(513))
        guard (6...512).contains(local.count) else { return nil }
        let scan = ScanBand(local), cut = grid.columns[1]
        let h = scan.height
        guard (4...16).contains(h), scan.words.count <= 1536 else { return nil }
        let bands = tableBaselines(scan.words, tolerance: 0.7 * h, bounds: \.bounds).map(ScanBand.init)
        guard (6...128).contains(bands.count), let first = bands.first, let last = bands.last,
              first.bounds.minY - body.minY < 2 * h, body.maxY - last.bounds.maxY < 2 * h else { return nil }
        let pitch = (last.center - first.center) / CGFloat(bands.count - 1)
        guard (h...2.8 * h).contains(pitch) else { return nil }
        var rows = [table.rows[0]]
        var keys: [CGRect] = [], values: [CGRect] = []
        for (i, band) in bands.enumerated() {
            let split = band.words.prefix { $0.bounds.midX < cut }.count
            let left = Array(band.words.prefix(split)), right = Array(band.words.dropFirst(split))
            guard !left.isEmpty, !right.isEmpty, left.count <= 16, right.count <= 36,
                  abs(band.center - first.center - CGFloat(i) * pitch) < pitch * 0.34,
                  box(left).maxX <= cut - h, box(right).minX >= cut,
                  band.words.allSatisfy({ body.insetBy(dx: -2, dy: -2).contains($0.bounds) }) else { return nil }
            keys.append(box(left))
            values.append(box(right))
            rows.append(.init(cells: [cell(left), cell(right)], role: .data, bounds: band.bounds))
        }
        guard aligned(keys, h: h), aligned(values, h: h),
              keys.filter({ $0.width < 0.65 * (cut - body.minX) }).count * 4 >= keys.count * 3,
              Set(rows.dropFirst().map { $0.cells[0].text }).count * 4 >= keys.count * 3 else { return nil }
        return .init(columnCount: 2, rows: rows)
    }

    /// In a symbol legend a physical row can contain a graphic and its
    /// description. Require the same two stub labels throughout, a tall
    /// mark over every value and a shared gap above the text baseline.
    static func stackedLegend(_ rows: [PaperTable.Row], bands: [[TextLine]], grid: TableGrid) -> PaperTable? {
        let n = grid.columns.count - 1
        guard (3...32).contains(rows.count), rows.count == bands.count, (3...16).contains(n),
              let header = rows.first, let stub = header.cells.first,
              stub.columnSpan == 1, stub.runs.isEmpty,
              header.cells.dropFirst().contains(where: { $0.columnSpan > 1 }),
              header.cells.dropFirst().allSatisfy({ !$0.runs.isEmpty }),
              rows.allSatisfy({ $0.cells.allSatisfy { $0.rowSpan == nil } }) else { return nil }
        let cuts = Array(grid.columns.dropFirst().dropLast())
        var result = [PaperTable.Row(cells: header.cells, role: .header, bounds: header.bounds)]
        var labels: [String]?
        for i in rows.indices.dropFirst() {
            guard rows[i].cells.count == n, bands[i].count == 2 * n else { return nil }
            let pairs = partition(bands[i], dividers: cuts).map { $0.sorted { $0.bounds.midY < $1.bounds.midY } }
            guard pairs.allSatisfy({ $0.count == 2 }) else { return nil }
            let keys = pairs[0].map(\.text)
            guard keys[0] != keys[1], keys.allSatisfy({ $0.contains(where: \.isLetter) }),
                  labels == nil || labels == keys else { return nil }
            labels = keys
            let upper = pairs.map { $0[0] }, lower = pairs.map { $0[1] }
            let high = box(upper), low = box(lower)
            guard high.maxY + 1 < low.minY, low.height <= 2 * lower[0].bounds.height,
                  pairs.indices.allSatisfy({ j in
                      let top = upper[j].bounds, bottom = lower[j].bounds
                      return (j == 0 || top.height >= 1.6 * bottom.height)
                          && abs(bottom.midY - lower[0].bounds.midY) <= bottom.height * 0.4
                          && rows[i].cells[j].text == upper[j].text + " " + lower[j].text
                  }) else { return nil }
            result.append(.init(cells: upper.map { cell([$0]) }, role: .data, bounds: high))
            result.append(.init(cells: lower.map { cell([$0]) }, role: .data, bounds: low))
        }
        return .init(columnCount: n, rows: result)
    }

    /// In long numeric lists a label can be printed only on the first of
    /// several equally spaced lines. Require the same grouping throughout,
    /// with the same right- or center-aligned values on every baseline.
    static func repeatedLabels(_ bands: [ScanBand], height h: CGFloat, rules: [CGFloat]) -> PaperTable? {
        guard bands.count >= 8, let first = bands.first, (4...24).contains(first.words.count),
              let period = bands.dropFirst().firstIndex(where: { $0.words.count == first.words.count }),
              (2...4).contains(period), bands.count.isMultiple(of: period), bands.count / period >= 4
        else { return nil }
        let n = first.words.count
        var tracks = Array(repeating: [CGRect](), count: n)
        var rows: [PaperTable.Row] = []
        for (i, band) in bands.enumerated() {
            let anchor = i.isMultiple(of: period)
            guard band.words.count == (anchor ? n : n - 1) else { return nil }
            let nums = band.words.suffix(n - 1)
            guard nums.filter({ ScanBand.number($0.text) }).count * 4 >= nums.count * 3 else { return nil }
            if i > 0 {
                let distance = band.center - bands[i - 1].center
                guard (h...3 * h).contains(distance),
                      anchor || !rules.contains(where: { bands[i - 1].center < $0 && $0 < band.center })
                else { return nil }
            }
            let key = Array(band.words.prefix(anchor ? 1 : 0))
            if let label = key.first {
                guard label.text.contains(where: \.isLetter) else { return nil }
                tracks[0].append(label.bounds)
            }
            var cells = [cell(key, height: anchor ? period : 0)]
            for (j, word) in nums.enumerated() {
                tracks[j + 1].append(word.bounds)
                cells.append(cell([word]))
            }
            rows.append(.init(cells: cells, role: .data, bounds: band.bounds))
        }
        guard Set(rows.compactMap { $0.cells[0].runs.first?.text }).count >= 3,
              tracks.allSatisfy({ aligned($0, h: h * 0.7) }),
              zip(tracks, tracks.dropFirst()).allSatisfy({ left, right in
                  right.map(\.minX).min()! - left.map(\.maxX).max()! > 0.6 * h
              }) else { return nil }
        return .init(columnCount: n, rows: rows)
    }

    /// A partial rule beneath a centered parent determines which of the
    /// lower headings belong to that group. The first heading baseline can
    /// also contain independent titles to the left of the group.
    static func underlinedParent(_ bands: [ScanBand], height h: CGFloat, rules: [CGRect],
                                 partial: [CGRect]) -> PaperTable? {
        guard bands.count >= 7, rules.count >= 3, let line = partial.first, line.height <= 2,
              partial.allSatisfy({ abs($0.midY - line.midY) <= 2 &&
                  abs($0.minX - line.minX) <= 2 && abs($0.maxX - line.maxX) <= 2 }),
              line.midY > bands[0].center, line.midY < bands[1].center,
              abs(line.maxX - rules[0].maxX) <= 2 * h,
              line.minX - rules[0].minX > 3 * h,
              line.minX <= bands[0].bounds.minX, line.maxX >= bands[0].bounds.maxX,
              abs(line.midX - bands[0].bounds.midX) <= max(3 * h, line.width * 0.1),
              let body = bands.firstIndex(where: { $0.center > rules[1].midY }),
              (2...4).contains(body), bands.count >= body + 4 else { return nil }
        let dividers = gutters(bands.dropFirst(), height: h)
        let start = dividers.prefix { $0 < line.minX }.count, n = dividers.count + 1
        guard (3...16).contains(n), start >= 1, start + 2 <= n else { return nil }
        let labels = partition(bands[1..<body].flatMap(\.words), dividers: dividers)
        guard labels.allSatisfy({ !$0.isEmpty }),
              box(labels[start - 1]).maxX < line.minX, box(labels[start]).minX >= line.minX - 2,
              box(labels[start]).minX - line.minX < h * 2 else { return nil }
        let first = labels.prefix(start).map { cell($0, height: 2) } + [cell(bands[0].words, width: n - start)]
        let second = Array(repeating: cell([], height: 0), count: start) + labels.dropFirst(start).map { cell($0) }
        var rows: [PaperTable.Row] = [
            .init(cells: first, role: .header, bounds: bands[0].bounds),
            .init(cells: second, role: .header, bounds: box(bands[1..<body].flatMap(\.words)))
        ]
        var i = body
        while i < bands.count {
            let key = bands[i].bounds.minX
            guard abs(key - box(labels[0]).minX) <= h else { return nil }
            var end = i + 1
            while end < bands.count, bands[end].bounds.minX > dividers[0] {
                guard end - i < 4, bands[end].center - bands[end - 1].center < 3 * h,
                      !rules.contains(where: { bands[end - 1].center < $0.midY && $0.midY < bands[end].center })
                else { return nil }
                end += 1
            }
            let words = bands[i..<end].flatMap(\.words)
            let slots = partition(words, dividers: dividers)
            guard slots.filter({ !$0.isEmpty }).count >= max(3, (n + 1) / 2),
                  slots.prefix(start).allSatisfy({ !$0.isEmpty }) else { return nil }
            rows.append(.init(cells: slots.map { cell($0) }, role: .data, bounds: box(words)))
            i = end
        }
        guard rows.count >= 6 else { return nil }
        return .init(columnCount: n, rows: rows)
    }

    private static func gutters(_ bands: ArraySlice<ScanBand>, height h: CGFloat) -> [CGFloat] {
        let words = bands.flatMap(\.words).sorted { $0.bounds.minX < $1.bounds.minX }
        guard let first = words.first else { return [] }
        var end = first.bounds.maxX
        var dividers: [CGFloat] = []
        for word in words.dropFirst() {
            if word.bounds.minX - end > 1.25 * h { dividers.append((word.bounds.minX + end) / 2) }
            end = max(end, word.bounds.maxX)
        }
        return dividers
    }

    private static func partition(_ line: [TextLine], dividers: [CGFloat]) -> Slots {
        var slots = Slots(repeating: [], count: dividers.count + 1)
        for word in line {
            let c = dividers.prefix { $0 < word.bounds.midX }.count
            slots[c].append(word)
        }
        return slots
    }

    /// A title row separated from aligned records by a larger leading
    /// gap may lack both the top border and the rule under the headings.
    static func spacedHeader(_ bands: [ScanBand], height h: CGFloat) -> PaperTable? {
        guard (3...96).contains(bands.count), bands[0].words.count >= 3 else { return nil }
        let pitch = (bands.last!.center - bands[1].center) / CGFloat(bands.count - 2)
        guard (h...2.5 * h).contains(pitch),
              bands[1].center - bands[0].center >= pitch * (bands.count == 3 ? 1.5 : 1.22),
              bands[1].center - bands[0].center <= pitch * 2.5,
              zip(bands.dropFirst(), bands.dropFirst(2)).allSatisfy({ abs($1.center - $0.center - pitch) < 0.22 * pitch })
        else { return nil }
        let dividers = gutters(bands[...], height: h)
        guard (2...11).contains(dividers.count) else { return nil }
        let values = bands.map { partition($0.words, dividers: dividers) }
        guard values.allSatisfy({ $0.allSatisfy({ !$0.isEmpty }) }),
              values[0].allSatisfy({ $0.contains { $0.text.contains(where: \.isLetter) } }),
              values[0].indices.allSatisfy({ i in aligned(values.map { box($0[i]) }, h: h * 0.6) })
        else { return nil }
        let rows = values.enumerated().map { i, slots in
            PaperTable.Row(cells: slots.map { cell($0) }, role: i == 0 ? .header : .data, bounds: bands[i].bounds)
        }
        return .init(columnCount: dividers.count + 1, rows: rows)
    }

    /// OCR may join adjacent cells into one line. Repartition only when
    /// every column is physically separated in every row, the observed
    /// baselines agree with those rows, and no word straddles a divider.
    static func closedGrid(_ grid: TableGrid, scan: ScanBand, rules: [CGRect]) -> PaperTable? {
        let n = grid.columns.count - 1, count = grid.rows.count - 1
        guard let rails = grid.verticalRules, (3...24).contains(n), (4...160).contains(count),
              rules.count == grid.rows.count,
              zip(rules, grid.rows).allSatisfy({ rule, y in
                  abs(rule.midY - y) <= 2 && abs(rule.minX - grid.bounds.minX) <= 3 &&
                      abs(rule.maxX - grid.bounds.maxX) <= 3
              }),
              grid.columns.allSatisfy({ x in rails.contains { rule in
                  abs(rule.position - x) <= 1.5 && rule.span.lowerBound <= grid.bounds.minY + 2 &&
                      rule.span.upperBound >= grid.bounds.maxY - 2
              } }) else { return nil }
        let words = scan.words.filter { word in
            // OCR can read a measured rail as a word. Apply the same
            // check as the record parser before assembling closed cells.
            if word.text == "|", word.bounds.width <= 1.5,
               grid.columns.contains(where: { abs($0 - word.bounds.midX) < 3 }) { return false }
            return grid.bounds.contains(word.bounds.center)
        }
        let bands = tableBaselines(words, tolerance: scan.height * 0.7, bounds: \.bounds).map(ScanBand.init)
        guard bands.count == count, words.allSatisfy({ $0.text.utf8.count <= 192 }) else { return nil }
        let cuts = Array(grid.columns.dropFirst().dropLast())
        var rows: [PaperTable.Row] = []
        var filled = 0
        for (i, band) in bands.enumerated() {
            let slots = partition(band.words, dividers: cuts)
            let occupied = slots.filter { !$0.isEmpty }.count
            guard occupied * 4 >= n * 3 else { return nil }
            filled += occupied
            for (j, words) in slots.enumerated() where !words.isEmpty {
                let bounds = box(words)
                guard bounds.minX >= grid.columns[j], bounds.maxX <= grid.columns[j + 1],
                      bounds.minY >= grid.rows[i] - scan.height * 0.4,
                      bounds.maxY <= grid.rows[i + 1] + scan.height * 0.4
                else { return nil }
            }
            rows.append(.init(cells: slots.map { cell($0) }, role: .data, bounds: band.bounds))
        }
        guard filled * 10 >= n * count * 9 else { return nil }
        return .init(columnCount: n, rows: rows)
    }

    /// Infer the tracks from the body and leaf headings, excluding the
    /// parent title. A spanning title often fills the entire body gutter.
    static func tiered(_ bands: [ScanBand], header: Int, height h: CGFloat) -> PaperTable? {
        guard (2...4).contains(header), bands.count >= header + 4,
              bands.allSatisfy({ !$0.words.isEmpty }) else { return nil }
        let body = bands.dropFirst(header)
        let leaf = bands[1..<header].flatMap(\.words)
        guard let leafLeft = leaf.map(\.bounds.minX).min(),
              leafLeft - bands[0].bounds.minX > 3 * h else { return nil }
        let dividers = gutters(bands.dropFirst(), height: h)
        guard (2...11).contains(dividers.count) else { return nil }
        let n = dividers.count + 1
        let start = dividers.prefix { $0 < leafLeft }.count
        guard start > 0, start < n - 1 else { return nil }
        let primary = partition(bands[0].words, dividers: dividers)
        let labels = partition(leaf, dividers: dividers)
        let title = bands[0].words.filter { $0.bounds.minX > dividers[start - 1] }
        guard !title.isEmpty, primary.prefix(start).allSatisfy({ !$0.isEmpty }),
              primary.prefix(start).flatMap({ $0 }).count + title.count == bands[0].words.count,
              primary.prefix(start).flatMap({ $0 }).allSatisfy({ $0.bounds.maxX < dividers[start - 1] }),
              labels.dropFirst(start).allSatisfy({ !$0.isEmpty }) else { return nil }
        let fields = body.map { partition($0.words, dividers: dividers) }
        guard fields.allSatisfy({ !$0[0].isEmpty && $0.filter { !$0.isEmpty }.count >= 2 }),
              fields.filter({ $0.allSatisfy { !$0.isEmpty } }).count >= 2 else { return nil }
        for c in 0..<n {
            let boxes = fields.compactMap { $0[c].isEmpty ? nil : box($0[c]) }
            guard aligned(boxes, h: h) else { return nil }
        }
        guard let groups = parentHeadings(title, start: start, dividers: dividers, height: h) else { return nil }
        let first = primary.prefix(start).map { cell($0, height: 2) } + groups
        let second = Array(repeating: cell([], height: 0), count: start) + labels.dropFirst(start).map { cell($0) }
        var rows: [PaperTable.Row] = [.init(cells: first, role: .header, bounds: bands[0].bounds),
                                      .init(cells: second, role: .header, bounds: box(leaf))]
        for (band, slots) in zip(body, fields) {
            rows.append(.init(cells: slots.map { cell($0) }, role: .data, bounds: band.bounds))
        }
        return .init(columnCount: n, rows: rows)
    }

    /// A wide space between titles is a boundary only if it contains a
    /// unique body gutter. Each parent must straddle its own child gutters.
    private static func parentHeadings(_ words: [TextLine], start: Int, dividers: [CGFloat],
                                       height h: CGFloat) -> [PaperTable.Cell]? {
        var result: [PaperTable.Cell] = []
        var column = start, first = 0
        for end in 1...words.count {
            let next: Int
            if end == words.count {
                next = dividers.count + 1
            } else {
                let left = words[end - 1].bounds.maxX, right = words[end].bounds.minX
                if right - left < 1.5 * h { continue }
                let gaps = dividers.indices.filter { left < dividers[$0] && dividers[$0] < right }
                guard gaps.count == 1, let gap = gaps.first else { return nil }
                next = gap + 1
            }
            let group = Array(words[first..<end])
            guard next >= column + 2, box(group).minX < dividers[column],
                  box(group).maxX > dividers[next - 2] else { return nil }
            result.append(cell(group, width: next - column))
            first = end
            column = next
        }
        return result
    }

    /// Confirm a track missing from OCR against actual ink. Retain the
    /// pixel bounds for inspection, with no invented glyph in the runs.
    static func symbols(_ bands: [ScanBand], frame: CGRect, height h: CGFloat,
                        content: ScannedCellContent, enclosed: Bool) -> PaperTable? {
        guard (6...64).contains(bands.count) else { return nil }
        let header = bands[0].words
        let n = header.count
        guard n == 2 || (n == 3 && enclosed),
              header.allSatisfy({ $0.text.contains(where: \.isLetter) }),
              zip(header, header.dropFirst()).allSatisfy({ $1.bounds.minX - $0.bounds.maxX > h }) else { return nil }
        let c = n == 3 ? 0 : 1
        let title = header[c].bounds
        let edge = (header[0].bounds.maxX + header[1].bounds.minX) / 2
        let body = bands.dropFirst()
        let center = title.midX
        guard title.width <= 10 * h, body.allSatisfy({ row in
            n == 3 ? row.bounds.minX > edge : row.bounds.maxX < edge
        }) else { return nil }
        let groups = body.map { row -> Slots in
            if n == 2 { return [row.words, []] }
            let cut = header[2].bounds.minX - 0.6 * h
            return [[], row.words.filter { $0.bounds.midX < cut }, row.words.filter { $0.bounds.midX >= cut }]
        }
        let keys = groups.compactMap { $0[n - 2].isEmpty ? nil : box($0[n - 2]) }
        guard keys.count >= 4, aligned(keys, h: h),
              n == 2 || groups.allSatisfy({ !$0[2].isEmpty && abs($0[2][0].bounds.minX - header[2].bounds.minX) < h })
        else { return nil }
        var starts = [0]
        for i in 1..<groups.count where !groups[i][n - 2].isEmpty { starts.append(i) }
        var rows: [PaperTable.Row] = [.init(cells: header.map { cell([$0]) }, role: .header, bounds: bands[0].bounds)]
        let bodyBands = Array(body)
        for (lo, hi) in zip(starts, starts.dropFirst() + [groups.count]) {
            let y = bodyBands[lo].center
            let probe = CGRect(x: title.minX, y: y - 0.62 * h, width: title.width, height: 1.24 * h)
            guard frame.contains(probe), let mark = content.isolatedMark(in: probe),
                  abs(mark.midX - center) < h, mark.width <= 2 * h, hi - lo <= 6 else { return nil }
            for i in lo + 1..<hi {
                let continuation = probe.offsetBy(dx: 0, dy: bodyBands[i].center - y)
                guard content.glyphs(in: continuation)?.isEmpty == true else { return nil }
            }
            var cells = (0..<n).map { col in cell((lo..<hi).flatMap { groups[$0][col] }) }
            cells[c] = .init(runs: [], columnSpan: 1, bounds: mark)
            let bounds = bodyBands[lo..<hi].reduce(mark) { $0.union($1.bounds) }
            rows.append(.init(cells: cells, role: .data, bounds: bounds))
        }
        return .init(columnCount: n, rows: rows)
    }
}
