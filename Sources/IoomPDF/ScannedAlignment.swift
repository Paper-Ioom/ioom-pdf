import CoreGraphics
import Foundation

extension ScannedTable {
    /// Work on the first OCR pass. Word boxes are needed here even when the
    /// layout pass correctly treated a wide table row as one text line.
    static func aligned(in image: CGImage, size: CGSize, lines: [TextLine], excluding: [ScannedTable]) -> [ScannedTable] {
        guard (3...4096).contains(lines.count), size.width > 0, size.height > 0 else { return [] }
        let visible = excluding.isEmpty ? lines : lines.filter { line in !excluding.contains { $0.bounds.contains(line.bounds.center) } }
        guard visible.lazy.filter({ $0.text.utf8.contains(where: { (48...57).contains($0) }) }).prefix(2).count >= 2
        else { return [] }
        let heights = visible.map(\.bounds.height).sorted()
        let tolerance = min(4.5, max(2, heights[heights.count / 2] * 0.49))
        let raw = tableBaselines(visible, tolerance: tolerance, bounds: \.bounds)
        // Avoid materializing every word on ordinary prose and math pages.
        let candidates = raw.indices.filter { i in
            var digits = 0
            for line in raw[i] {
                digits += line.text.utf8.lazy.filter { (48...57).contains($0) }.prefix(3).count
                if digits >= 3 { return true }
            }
            return false
        }
        guard zip(candidates, candidates.dropFirst()).contains(where: { $1 == $0 + 1 }) else { return [] }
        let bands = raw.map(ScanBand.init)
        let content = ScannedCellContent(image: image, size: size)
        var tables: [ScannedTable] = []
        var i = 1
        while i + 1 < bands.count {
            guard bands[i].numeric, bands[i + 1].numeric else { i += 1; continue }
            let start = i, h = bands[i].height
            i += 1
            while i < bands.count, bands[i].numeric, bands[i].center - bands[i - 1].center < 3.8 * h { i += 1 }
            guard (2...160).contains(i - start) else { continue }
            let step = (bands[i - 1].center - bands[start].center) / CGFloat(i - start - 1)
            guard step >= h, step < 3.8 * h,
                  !ScannedTableRegion.continuesContents(bands, start: start) else { continue }
            var end = i
            // Sparse final rows in a triangular table or a final row of symbols.
            while end < bands.count, end - start < 160,
                  abs(bands[end].center - bands[end - 1].center - step) < step * 0.25,
                  (2...64).contains(bands[end].words.count)
                    || (bands[end].words.count == 1 && bands[end].words[0].text.hasSuffix("%")),
                  bands[end].words.allSatisfy({ word in
                      bands[start].words.contains { abs($0.bounds.midX - word.bounds.midX) <= 3 * h }
                  }),
                  bands[end].plausibleTail || (end == i && pairedTail(bands[end], header: bands[start - 1],
                                                                        first: bands[start], height: h)) {
                end += 1
            }
            for stop in end == i ? [i] : [end, i] {
                guard let table = infer(bands, body: start..<stop, size: size, image: image, content: content),
                      !excluding.contains(where: { $0.bounds.intersects(table.bounds) }),
                      !tables.contains(where: { $0.bounds.intersects(table.bounds) }) else { continue }
                tables.append(table)
                i = stop
                break
            }
        }
        return tables
    }

    /// Side-by-side lists can end on different baselines. Keep the
    /// shorter final record only under two identical column headings.
    private static func pairedTail(_ tail: ScanBand, header: ScanBand, first: ScanBand, height h: CGFloat) -> Bool {
        let n = tail.words.count
        guard n >= 3, header.words.count == 2 * n, first.words.count == 2 * n,
              header.words.prefix(n).map(\.text) == header.words.suffix(n).map(\.text),
              tail.words[0].text.contains(where: \.isLetter),
              tail.words.dropFirst().allSatisfy({ ScanBand.number($0.text) }) else { return false }
        return zip(first.words, tail.words).allSatisfy {
            abs($0.bounds.minX - $1.bounds.minX) < h || abs($0.bounds.maxX - $1.bounds.maxX) < h
        }
    }

    private static func infer(_ bands: [ScanBand], body: Range<Int>, size: CGSize, image: CGImage,
                              content: ScannedCellContent?) -> ScannedTable? {
        let data = bands[body], first = bands[body.lowerBound], h = first.height
        // Intersect whitespace across the records. Ragged right edges and
        // decimal alignment both work without assuming equal column widths.
        var groups: [CGRect] = []
        for word in data.flatMap(\.words).sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
            if let last = groups.last, word.bounds.minX - last.maxX < h * 1.05 {
                groups[groups.count - 1] = last.union(word.bounds)
            } else {
                groups.append(word.bounds)
            }
        }
        guard (3...32).contains(groups.count) else { return nil }
        let previous = bands[body.lowerBound - 1]
        guard first.center - previous.center < h * 4.2, !previous.words.isEmpty,
              previous.words.count <= 96, !previous.words.first!.text.lowercased().hasPrefix("table") else { return nil }
        var headers = headerBands(bands.prefix(body.lowerBound), groups: groups, height: h, image: image, size: size)
        // The final line of a tall right-hand label can fall slightly below
        // an otherwise numeric leaf row. Reunite only overlapping, disjoint
        // bands and require the light group rule below before accepting it.
        let detached = headers.count == 1 && previous.words.count < 3 && body.lowerBound >= 2
        if detached {
            let leaf = bands[body.lowerBound - 2]
            guard leaf.numeric, leaf.bounds.maxY >= previous.bounds.minY,
                  leaf.bounds.maxX < previous.bounds.minX, previous.center - leaf.center <= h,
                  previous.bounds.midX >= groups.last!.minX - h else { return nil }
            headers = [ScanBand(leaf.words + previous.words)]
        }
        let label = headers.last!
        guard label.words.count >= 3, label.words.contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
        var boxes = label.words.map(\.bounds)
        // Left-aligned, multi-line unit headers may extend across a body
        // gutter. Respect all levels if the top left label starts on the
        // first column and the leaf label there is missing.
        let leftAligned = headers.count > 1 && abs(headers[0].bounds.minX - groups[0].minX) < h
        if leftAligned {
            boxes = headers.flatMap(\.words).map(\.bounds).sorted { $0.minX < $1.minX }
        }
        if boxes[0].maxX < groups[0].minX - 6 * h, boxes[1].minX - boxes[0].maxX > 4 * h {
            groups.insert(boxes[0], at: 0)
        }
        let n = groups.count
        guard n <= 32, label.bounds.minX >= groups[0].minX - h * 12,
              label.bounds.maxX <= groups.last!.maxX + h * 12 else { return nil }
        let heading = headers.reduce(CGRect.null) { $0.union($1.bounds) }
        var xs = [max(0, min(heading.minX, groups[0].minX) - h * 0.6)]
        for (left, right) in zip(groups, groups.dropFirst()) {
            let target = (left.maxX + right.minX) / 2
            // Favor the widest header word boundary inside the body gutter.
            var x = target, best = -CGFloat.infinity
            if left.maxX < boxes[0].minX && boxes[0].minX <= right.minX {
                x = (left.maxX + boxes[0].minX) / 2
            }
            for (a, b) in zip(boxes, boxes.dropFirst()) {
                let lo = max(a.maxX, left.maxX), hi = min(b.minX, right.minX)
                guard hi >= lo else { continue }
                let anchor = leftAligned && abs(b.minX - right.minX) < h * 0.5
                let score = hi - lo - abs((lo + hi) / 2 - target) * 0.18 + (anchor ? right.minX - left.maxX : 0)
                if score > best, !boxes.contains(where: { $0.minX + 1 < (lo + hi) / 2 && (lo + hi) / 2 < $0.maxX - 1 }) {
                    best = score
                    x = (lo + hi) / 2
                }
            }
            xs.append(x)
        }
        xs.append(min(size.width, max(heading.maxX, groups.last!.maxX) + h * 0.6))
        func split(_ band: ScanBand) -> [[TextLine]] {
            var columns = [[TextLine]](repeating: [], count: n)
            for word in band.words {
                let x = word.bounds.midX
                let index = xs.dropLast().lastIndex(where: { $0 <= x }) ?? 0
                columns[index].append(word)
            }
            return columns
        }
        let records = data.map(split)
        let header = split(label)
        guard records.filter({ $0.filter { !$0.isEmpty }.count >= max(3, n - 1) }).count >= 2 else { return nil }
        var aligned = 0
        for j in 0..<n {
            let rects = records.compactMap { row -> CGRect? in
                guard row[j].contains(where: { ScanBand.number($0.text) }) else { return nil }
                return row[j].reduce(CGRect.null) { $0.union($1.bounds) }
            }
            guard rects.count >= 2 else { continue }
            if [\CGRect.minX, \CGRect.midX, \CGRect.maxX].contains(where: { edge in
                let positions = rects.map { $0[keyPath: edge] }.sorted()
                let center = positions[positions.count / 2]
                return positions.filter { abs($0 - center) <= h * 0.55 }.count * 4 >= positions.count * 3
            }) { aligned += 1 }
        }
        guard aligned >= 3, records.count >= 3 || aligned >= 4 else { return nil }
        var reversedRule: CGFloat?
        if headers.count == 1, header[0].isEmpty, n >= 4,
           let group = reverseHeader(bands.prefix(body.lowerBound), leaf: label, columns: xs, height: h, image: image, size: size) {
            xs[0] = min(xs[0], max(0, group.title.bounds.minX - h * 0.6))
            xs[n] = max(xs[n], min(size.width, group.title.bounds.maxX + h * 0.6))
            headers.insert(group.title, at: 0)
            reversedRule = group.rule
        }
        guard !detached || reversedRule != nil else { return nil }
        // Both outer leaf slots can be empty only if the upper tier
        // supplied the two row-spanning labels and a separating rule.
        let required = reversedRule == nil ? max(3, n - 1) : n - 2
        guard header.filter({ !$0.isEmpty }).count >= required else { return nil }
        let all = headers + data
        var ys = [max(0, all[0].bounds.minY - h * 0.65)]
        ys += zip(all, all.dropFirst()).map { ($0.bounds.maxY + $1.bounds.minY) / 2 }
        ys.append(min(size.height, all.last!.bounds.maxY + h * 0.65))
        if let reversedRule { ys[1] = reversedRule }
        guard zip(ys, ys.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        let grid = TableGrid(columns: xs, rows: ys, verticalRules: nil)
        guard all.allSatisfy({ $0.bounds.minX >= xs[0] && $0.bounds.maxX <= xs[n] }) else { return nil }
        var grouped: [Range<Int>] = []
        if reversedRule != nil {
            grouped = [1..<(n - 1)]
        } else if header[0].isEmpty && headers.count >= 2 {
            grouped = headerRanges(headers, groups: groups, image: image, size: size)
        }
        let indicators = ScannedCellContent.indicators
        let indicatorColumns = (0..<n).map { j in
            records.allSatisfy { $0[j].count == 1 && indicators.contains($0[j][0].text) }
        }
        let decimal = decimalPositions(records, headerCount: headers.count, xs: xs, ys: ys, content: content)
        var rows: [PaperTable.Row] = []
        let single = (0..<n).map { $0..<($0 + 1) }
        for (i, band) in all.enumerated() {
            let row = CGRect(x: xs[0], y: ys[i], width: grid.bounds.width, height: ys[i + 1] - ys[i])
            let isHeader = i < headers.count
            let indicatorRow = !isHeader && band.words.filter { indicators.contains($0.text) }.count >= 3
            var ranges = single
            if !grouped.isEmpty, i < headers.count - 1 {
                ranges = [0..<1] + (i == headers.count - 2 ? grouped : [1..<n])
                if reversedRule != nil { ranges.append((n - 1)..<n) }
            }
            var cells: [PaperTable.Cell] = []
            for range in ranges {
                let j = range.lowerBound
                let side = isHeader && !grouped.isEmpty && (j == 0 || (reversedRule != nil && j == n - 1))
                let left = xs[j], right = xs[range.upperBound]
                let cell = CGRect(x: left, y: row.minY, width: right - left,
                                  height: side && i == 0 ? ys[headers.count] - row.minY : row.height)
                let source = side ? (i == 0 ? headers.flatMap(\.words) : []) : band.words
                let words = source.filter { $0.bounds.midX >= left && $0.bounds.midX < right }
                guard words.allSatisfy({ cell.insetBy(dx: -2, dy: -2).contains($0.bounds) }),
                      range.count == 1 || !words.isEmpty else { return nil }
                var text = words.count <= 1 ? words.first?.text ?? "" :
                    tableBaselines(words, tolerance: h * 0.55, bounds: \.bounds)
                        .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }.map(\.text).joined(separator: " ")
                if !isHeader, let point = decimal[i - headers.count][j], point < text.count {
                    text.insert(".", at: text.index(text.startIndex, offsetBy: point))
                } else if !isHeader && (indicatorColumns[j] || indicatorRow), indicators.contains(text) {
                    text = content?.indicator(text, in: cell) ?? text
                }
                let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
                cells.append(.init(runs: runs, columnSpan: range.count, bounds: cell,
                                   rowSpan: side ? (i == 0 ? headers.count : 0) : nil))
            }
            rows.append(.init(cells: cells, role: isHeader ? .header : .data, bounds: row))
        }
        var candidate = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        candidate.inferred = PaperTable(columnCount: n, rows: rows)
        return candidate
    }

    private static func decimalPositions(_ records: [[[TextLine]]], headerCount: Int, xs: [CGFloat], ys: [CGFloat],
                                         content: ScannedCellContent?) -> [[Int?]] {
        let n = xs.count - 1
        // Require independent support from another printed value in the
        // same column. A column's format alone never supplies punctuation.
        var decimal = [[Int?]](repeating: Array(repeating: nil, count: n), count: records.count)
        for j in 0..<n {
            var evidence: [Int: Int] = [:]
            for (i, record) in records.enumerated() where record[j].count == 1 {
                let value = record[j][0].text
                if let point = value.firstIndex(of: "."), value.filter({ $0 != "." }).allSatisfy(\.isNumber) {
                    evidence[value.distance(from: value.startIndex, to: point), default: 0] += 1
                } else if let content {
                    let r = headerCount + i
                    let cell = CGRect(x: xs[j], y: ys[r], width: xs[j + 1] - xs[j], height: ys[r + 1] - ys[r])
                    if let position = content.decimalPosition(value, in: cell) {
                        decimal[i][j] = position
                        evidence[position, default: 0] += 1
                    }
                }
            }
            for i in records.indices {
                if let position = decimal[i][j], evidence[position, default: 0] < 2 { decimal[i][j] = nil }
            }
        }
        return decimal
    }

    /// A light separator inside a dark header can join a central group
    /// while both outer labels wrap across the two header levels.
    private static func reverseHeader(_ preceding: ArraySlice<ScanBand>, leaf: ScanBand, columns: [CGFloat],
                                      height h: CGFloat,
                                      image: CGImage, size: CGSize) -> (title: ScanBand, rule: CGFloat)? {
        let n = columns.count - 1
        guard preceding.count >= 2,
              image.bitsPerPixel == 8, image.bytesPerRow >= image.width,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * image.height else { return nil }
        defer { withExtendedLifetime(data) {} }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        let start = max(0, Int((leaf.center - 5 * h) * sy))
        let end = min(image.height - 1, Int(leaf.center * sy))
        let x0 = Int((columns[0] + columns[1]) * 0.5 * sx)
        let x1 = Int((columns[n - 1] + columns[n]) * 0.5 * sx)
        guard x0 >= 0, x1 < image.width, x1 - x0 >= 60, end > start else { return nil }
        // Start inside the leaf band and stop at the first light background.
        // The continuous rule must terminate near both outer body gutters.
        var top = end, rule: Int?
        for y in (start...end).reversed() {
            let line = bytes.advanced(by: y * image.bytesPerRow)
            if line[(x0 + x1) / 2] > 160 {
                var left = (x0 + x1) / 2, right = left
                while left > x0 && line[left - 1] > 160 { left -= 1 }
                while right < x1 && line[right + 1] > 160 { right += 1 }
                if left == x0 && right == x1 { break }
                if abs(CGFloat(left) / sx - columns[1]) <= h,
                   abs(CGFloat(right) / sx - columns[n - 1]) <= h { rule = y }
            }
            top = y
        }
        guard let rule, CGFloat(rule - top) > h * sy, CGFloat(end - rule) > h * sy / 2 else { return nil }
        let y = CGFloat(rule) / sy
        let words = preceding.suffix(6).filter {
            $0.center > CGFloat(top) / sy && $0.center < leaf.bounds.minY
        }.flatMap(\.words)
        let inner = words.filter { columns[1] <= $0.bounds.midX && $0.bounds.midX < columns[n - 1] }
        guard !inner.isEmpty, inner.allSatisfy({ $0.bounds.maxY <= y + 1 }),
              words.contains(where: { $0.bounds.midX < columns[1] }),
              words.contains(where: { $0.bounds.midX >= columns[n - 1] }) else { return nil }
        return (ScanBand(words), y)
    }

    /// Only inspect the narrow strip above a confirmed numeric block. A
    /// matching top rule bounds the search for additional header levels.
    private static func headerBands(_ preceding: ArraySlice<ScanBand>, groups: [CGRect], height h: CGFloat,
                                    image: CGImage, size: CGSize) -> [ScanBand] {
        let last = preceding.last!
        let tail = preceding.suffix(7).filter { $0.center >= last.center - 7 * h }
        guard tail.count > 1, let first = groups.first, let end = groups.last else { return [last] }
        let frame = CGRect(x: first.minX, y: max(0, last.bounds.minY - 9 * h),
                           width: end.maxX - first.minX, height: min(last.bounds.minY, 9 * h))
        let rules = horizontalRuns(in: frame, image: image, size: size)
        guard let top = rules.last(where: { $0.width >= 0.96 * frame.width }),
              top.minY < tail[tail.count - 2].bounds.minY else { return [last] }
        var tiers: [ScanBand] = []
        for band in tail where band.center > top.midY {
            guard band.bounds.minX >= first.minX - 3 * h, band.bounds.maxX <= end.maxX + 10 * h,
                  !band.words.isEmpty, band.words.count <= 96 else { return [last] }
            if let prior = tiers.last, band.center - prior.center < 1.4 * h {
                tiers[tiers.count - 1] = ScanBand(prior.words + band.words)
            } else { tiers.append(band) }
        }
        return (1...3).contains(tiers.count) ? tiers : [last]
    }

    /// Distinct partial rules over adjacent leaf columns identify siblings.
    /// The leading column is shared only when the leaf header is empty there.
    private static func headerRanges(_ headers: [ScanBand], groups: [CGRect],
                                     image: CGImage, size: CGSize) -> [Range<Int>] {
        let upper = headers[headers.count - 2], lower = headers.last!
        let left = groups.first!.minX, right = groups.last!.maxX
        let frame = CGRect(x: left, y: upper.center, width: right - left, height: lower.center - upper.center)
        var ranges: [Range<Int>] = []
        var next = 1
        for rule in horizontalRuns(in: frame, image: image, size: size) {
            let indices = groups.indices.filter { rule.minX <= groups[$0].midX && groups[$0].midX <= rule.maxX }
            guard indices.count >= 2, let first = indices.first, first == next, let last = indices.last else { continue }
            ranges.append(first..<(last + 1))
            next = last + 1
        }
        return ranges.count >= 2 && next == groups.count ? ranges : []
    }

    private static func horizontalRuns(in frame: CGRect, image: CGImage, size: CGSize) -> [CGRect] {
        guard frame.isFiniteRegion, image.bitsPerPixel == 8, image.bytesPerRow >= image.width,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * image.height else { return [] }
        defer { withExtendedLifetime(data) {} }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        let a = max(0, Int(frame.minX * sx)), b = min(image.width, Int(frame.maxX * sx))
        let top = max(0, Int(frame.minY * sy)), end = min(image.height, Int(frame.maxY * sy))
        guard a < b, top < end else { return [] }
        var result: [CGRect] = []
        for y in top..<end {
            let line = bytes.advanced(by: y * image.bytesPerRow)
            var x = a
            while x < b {
                if line[x] >= 190 { x += 1; continue }
                let start = x
                while x < b && line[x] < 190 { x += 1 }
                if x - start > (b - a) / 8 {
                    result.append(CGRect(x: CGFloat(start) / sx, y: CGFloat(y) / sy,
                                         width: CGFloat(x - start) / sx, height: 1 / sy))
                }
            }
        }
        return result
    }

}

struct ScanBand {
    let words: [TextLine]
    let bounds: CGRect
    let height: CGFloat
    var numeric: Bool {
        words.count >= 3 && words.count <= 96 && words.lazy.filter { Self.number($0.text) }.prefix(3).count == 3
    }
    var center: CGFloat { bounds.midY }

    var plausibleTail: Bool {
        // One damaged rate must not cut off a triangular series of values.
        if words.filter({ $0.text.hasSuffix("%") && Self.number($0.text) }).count >= 2 {
            return words.allSatisfy { $0.text.count <= 8 }
        }
        return words.allSatisfy { $0.text.count <= 3 || Self.number($0.text) }
            || words.filter { $0.text.count <= 2 }.count >= 4
    }

    static func number(_ text: String) -> Bool {
        guard let first = text.utf8.first, text.utf8.count <= 48 else { return false }
        // Ordinary Latin words need no Unicode numeric scan. Keep the
        // existing path for signs, currency, punctuation and non-ASCII.
        if (65...90).contains(first) || (97...122).contains(first) { return false }
        var digits = 0
        for c in text {
            if c.isNumber { digits += 1; continue }
            if "+-−–.,()<>≤≥%$€£±*".contains(c) { continue }
            if digits > 0 && ("eE".contains(c) || "KMG".contains(c) && text.last == c) { continue }
            return false
        }
        if digits == 1, text.count == 3, text.last == "%", let sign = text.first, "+-−±".contains(sign) {
            return true
        }
        return digits > 0 && digits * 2 >= text.count
    }

    init(_ lines: [TextLine]) {
        words = lines.flatMap { line -> [TextLine] in
            guard let boxes = line.wordBoxes else { return [line] }
            let tokens = line.text.split(whereSeparator: \.isWhitespace)
            guard tokens.count == boxes.count else { return [line] }
            return zip(tokens, boxes).compactMap { TextLine(text: String($0), bounds: $1) }
        }.sorted { $0.bounds.minX < $1.bounds.minX }
        bounds = lines.reduce(CGRect.null) { $0.union($1.bounds) }
        let heights = words.map(\.bounds.height).sorted()
        height = max(3, heights.isEmpty ? bounds.height : heights[heights.count / 2])
    }
}
