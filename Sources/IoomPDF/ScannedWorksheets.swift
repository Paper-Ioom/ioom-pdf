import CoreGraphics
import Foundation

extension ScannedTable {
    /// A short or largely empty form lacks the numeric records needed by
    /// aligned(). Require printed rules or a previously recognized header.
    static func worksheets(in image: CGImage, size: CGSize, lines: [TextLine], excluding: [ScannedTable]) -> [ScannedTable] {
        guard (2...2048).contains(lines.count), size.width >= 90, size.height > 0 else { return [] }
        let page = CGRect(origin: .zero, size: size)
        let visible = lines.filter { line in
            page.contains(line.bounds.center) && !excluding.contains { $0.bounds.contains(line.bounds.center) }
        }
        guard visible.count >= 2 else { return [] }
        let rows = tableBaselines(visible, tolerance: 3.5, bounds: \.bounds)
        var found = Worksheet.repeated(rows, size: size, excluding: excluding)
        let captions = visible.filter { PageLayout.captionKind($0.text) == .table }
        // Ordinary prose has neither a table caption nor several short
        // fields sharing a baseline. Avoid even copying its image data.
        let split = rows.contains { row in
            row.count >= 2 && row.lazy.filter { $0.bounds.width < size.width / 4 }.prefix(2).count == 2
        }
        guard rows.count >= 2, visible.count >= 4, !captions.isEmpty || split,
              image.bitsPerPixel == 8, image.bitsPerComponent == 8, image.bytesPerRow >= image.width,
              let data = image.dataProvider?.data, CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let bytes = CFDataGetBytePtr(data) else { return found }
        defer { withExtendedLifetime(data) {} }
        let scan = Worksheet(bytes: bytes, stride: image.bytesPerRow, width: image.width, height: image.height,
                             sx: CGFloat(image.width) / size.width, sy: CGFloat(image.height) / size.height)
        guard (0.5...12).contains(scan.sx), (0.5...12).contains(scan.sy) else { return found }
        let rules = scan.rules(visible)
        var candidates = 0
        for i in rules.indices {
            var top = rules[i]
            // On a worksheet the first (empty) corner can have a lighter
            // top border. Its width is fixed by the header separator.
            if i + 2 < rules.count {
                let separator = rules[i + 1]
                if abs(separator.maxX - top.maxX) < 3, separator.minX + 20 < top.minX,
                   separator.midY - top.midY < 60, abs(rules[i + 2].minX - separator.minX) < 3 {
                    top = CGRect(x: separator.minX, y: top.minY, width: separator.width, height: top.height)
                }
            }
            var edges = [top.midY]
            for rule in rules.dropFirst(i + 1) {
                if rule.midY - top.midY > 400 || edges.count > 32 { break }
                guard abs(rule.minX - top.minX) < 3, rule.midY - edges.last! > 5 else { continue }
                edges.append(rule.midY)
                guard abs(rule.maxX - top.maxX) < 3 else { continue }
                let frame = CGRect(x: top.minX, y: top.midY, width: top.width, height: rule.midY - top.midY)
                guard !excluding.contains(where: { $0.bounds.intersects(frame) }),
                      !found.contains(where: { $0.bounds.intersects(frame) }) else { break }
                if edges.count == 2 && captions.isEmpty { continue }
                // Do not turn heavily ruled pages into a quadratic number of
                // OCR regroupings. Ordinary full grids were handled earlier.
                guard candidates < 32 else { return found }
                candidates += 1
                let inside = visible.filter { frame.contains($0.bounds.center) }
                guard !inside.isEmpty else { continue }
                guard inside.allSatisfy({ $0.bounds.minX >= frame.minX - 2 && $0.bounds.maxX <= frame.maxX + 2 })
                else { break }
                let bands = tableBaselines(inside, tolerance: 3.5, bounds: \.bounds).map(ScanBand.init)
                let captioned = captions.contains { line in
                    abs(line.bounds.minX - frame.minX) < 18 &&
                        ((0...42).contains(frame.minY - line.bounds.maxY) || (0...24).contains(line.bounds.minY - frame.maxY))
                }
                if let table = scan.parse(frame, edges: edges, bands: bands, captioned: captioned) {
                    found.append(table)
                    break
                }
            }
        }
        return found
    }
}

private struct Worksheet {
    let bytes: UnsafePointer<UInt8>
    let stride, width, height: Int
    let sx, sy: CGFloat

    // Probe just above and below OCR lines. Most probes end on the first
    // white pixel. Only a sustained run warrants looking for its endpoints.
    func rules(_ lines: [TextLine]) -> [CGRect] {
        var results = [CGRect]()
        let offset = Int(36 * sx)
        let depth = Int(13 * sy), pad = Int(2.5 * sy)
        for line in lines {
            let x = Int(max(0, line.bounds.minX) * sx) + offset
            guard x + offset < width else { continue }
            let top = Int(max(0, line.bounds.minY) * sy)
            let bottom = Int(min(CGFloat(height), line.bounds.maxY * sy))
            for range in [max(0, top - depth)..<top, bottom..<min(height, bottom + depth)] {
                for y in range {
                    let row = bytes + stride * y
                    guard row[x] < 235, row[x - offset / 2] < 235, row[x + offset] < 235 else { continue }
                    // Filled backgrounds can be darker than faint rules.
                    // A thin rule also contrasts with both adjacent strips.
                    guard y >= pad, y + pad < height else { continue }
                    func thin(_ i: Int) -> Bool {
                        min(row[i - stride * pad], row[i + stride * pad]) >= row[i] + 4
                    }
                    guard thin(x) || thin(x - offset / 2) || thin(x + offset) else { continue }
                    var lo = x, hi = x
                    while lo > 0 && row[lo - 1] < 235 { lo -= 1 }
                    while hi < width && row[hi] < 235 { hi += 1 }
                    guard hi - lo >= Int(90 * sx) else { continue }
                    let rule = CGRect(x: CGFloat(lo) / sx, y: CGFloat(y) / sy, width: CGFloat(hi - lo) / sx, height: 1 / sy)
                    if !results.contains(where: { abs($0.midY - rule.midY) < 2 && abs($0.minX - rule.minX) < 3 }) {
                        guard results.count < 64 else { return [] }
                        results.append(rule)
                    }
                    break
                }
            }
        }
        return results.sorted { $0.midY < $1.midY }
    }

    /// Some pale grids have partial horizontal rules under blank answer
    /// fields. Look for continuous vertical dividers through the body.
    func dividers(_ frame: CGRect, below header: CGFloat) -> [CGFloat]? {
        let probes = (1...16).map { i in
            min(height - 1, Int((header + CGFloat(i) * (frame.maxY - header) / 17) * sy)) * stride
        }
        var result: [CGFloat] = []
        let end = Int((frame.maxX - 10) * sx)
        var x = Int((frame.minX + 10) * sx)
        while x < end {
            guard probes.allSatisfy({ bytes[$0 + x] < 235 }) else { x += 1; continue }
            let first = x
            repeat { x += 1 } while x < end && probes.allSatisfy({ bytes[$0 + x] < 235 })
            guard CGFloat(x - first) <= 3 * sx, result.count < 16 else { return nil }
            // A divider continuing past either edge belongs to a larger grid.
            let middle = (first + x) / 2
            for y in [Int(frame.minY * sy) - Int(4 * sy), Int(frame.maxY * sy) + Int(4 * sy)] {
                if y > 0 && y + 1 < height && bytes[stride * y + middle] < 235 &&
                    bytes[stride * (y + 1) + middle] < 235 { return nil }
            }
            result.append(CGFloat(x + first) / (2 * sx))
        }
        return result
    }

    func parse(_ frame: CGRect, edges: [CGFloat], bands: [ScanBand], captioned: Bool) -> ScannedTable? {
        guard (2...64).contains(bands.count), bands.allSatisfy({ !$0.words.isEmpty }),
              bands[0].bounds.minY - frame.minY < 14,
              frame.maxY - bands.last!.bounds.maxY < 16 else { return nil }
        let header = bands[0], records = bands.dropFirst(), x = frame.minX, right = frame.maxX
        if edges.count >= 3 && header.center < edges[1] {
            guard let inner = dividers(frame, below: edges[1]) else { return nil }
            if !inner.isEmpty {
                let table = Self.make([x] + inner + [right], edges, bands)
                guard let rows = table.inferred?.rectangularRows, rows.allSatisfy({ $0.contains { !$0.isEmpty } }),
                      rows[0].filter({ !$0.isEmpty }).count >= 2 else { return nil }
                if rows.count == 2 {
                    guard rows[1].allSatisfy({ !$0.isEmpty }) else { return nil }
                    // Without internal horizontal rulings, only split when
                    // every column repeats a short, aligned field on every
                    // baseline. Leave wrapped cells together otherwise.
                    let xs = [x] + inner + [right]
                    guard (2...16).contains(records.count), let first = records.first,
                          rows[0].allSatisfy({ !$0.isEmpty }),
                          records.allSatisfy({ $0.bounds.minY > edges[1] && $0.words.count == xs.count - 1 }),
                          zip(records, records.dropFirst()).allSatisfy({
                              $1.bounds.minY > $0.bounds.maxY && $1.center - $0.center < 3 * $0.height
                          }) else { return table }
                    if inner.count == 1 {
                        guard records.count >= 3, records.allSatisfy({ row in
                            let label = row.words[0], value = row.words[1]
                            return label.bounds.maxX < inner[0] && value.bounds.minX > inner[0] &&
                                label.text.contains(where: \.isLetter) && ScanBand.number(value.text) &&
                                abs(label.bounds.minX - first.words[0].bounds.minX) < 3 &&
                                abs(value.bounds.maxX - first.words[1].bounds.maxX) < 3
                        }) else { return table }
                    } else {
                        guard captioned, records.allSatisfy({ row in
                            row.words.enumerated().allSatisfy { j, word in
                                word.text.count <= 3 && word.text.allSatisfy { $0.isLetter || $0.isNumber } &&
                                word.bounds.minX > xs[j] && word.bounds.maxX < xs[j + 1] &&
                                abs(word.bounds.midX - (xs[j] + xs[j + 1]) / 2) < row.height
                            }
                        }) else { return table }
                    }
                    let cuts = zip(records, records.dropFirst()).map { ($0.bounds.maxY + $1.bounds.minY) / 2 }
                    return Self.make(xs, [edges[0], edges[1]] + cuts + [edges[2]], bands)
                } else {
                    guard rows[0][0].isEmpty, rows.dropFirst().allSatisfy({ !$0[0].isEmpty && $0.dropFirst().allSatisfy(\.isEmpty) })
                    else { return nil }
                }
                return table
            }
            guard edges.count == 3, bands[1].center > edges[1] else { return nil }
            // One record under a header. Match each numeric field to a
            // label, with whitespace on both sides of every divider.
            let data = bands[1].words, labels = header.words
            if bands.count == 2, (3...24).contains(labels.count), labels.count == data.count,
               data.filter({ ScanBand.number($0.text) }).count * 2 >= data.count {
                var xs = [x]
                for j in labels.indices {
                    let label = labels[j].bounds, value = data[j].bounds
                    guard abs(label.midX - value.midX) <= max(3, header.height), labels[j].text.contains(where: \.isLetter)
                    else { return nil }
                    if j == 0 { continue }
                    let lo = max(labels[j - 1].bounds.maxX, data[j - 1].bounds.maxX)
                    let hi = min(label.minX, value.minX)
                    guard hi > lo else { return nil }
                    xs.append((lo + hi) / 2)
                }
                return Self.make(xs + [right], edges, bands)
            }
            // A single-column table of identifiers, set between three rules.
            guard captioned, records.count >= 4, records.allSatisfy({
                abs($0.bounds.minX - header.bounds.minX) < 3 && $0.words.count <= 2 &&
                $0.words.contains { word in word.text.contains { $0.isNumber || $0 == "_" } }
            }) else { return nil }
            let mid = zip(records, records.dropFirst()).map { ($0.center + $1.center) / 2 }
            return Self.make([x, right], [frame.minY, edges[1]] + mid + [frame.maxY], bands)
        }
        // Two rules and a caption bound a form with regularly spaced
        // labels. Keep the answer column empty if no entries were printed.
        guard captioned, edges.count == 2, records.count >= 4,
              let gap = zip(header.words, header.words.dropFirst()).max(by: {
                  $0.1.bounds.minX - $0.0.bounds.maxX < $1.1.bounds.minX - $1.0.bounds.maxX
              }), gap.1.bounds.minX - gap.0.bounds.maxX >= header.height * 0.75 else { return nil }
        let anchor = gap.1.bounds.minX
        let step = (bands.last!.center - header.center) / CGFloat(records.count)
        let pairs = zip(bands, records)
        guard pairs.allSatisfy({ abs($1.center - $0.center - step) < step * 0.25 }) else { return nil }
        var left = gap.0.bounds.maxX, filled = 0
        for (i, band) in records.enumerated() {
            let cells = band.words
            guard (1...2).contains(cells.count) else { return nil }
            if abs(cells[0].bounds.minX - anchor) < 3 && i == 0 { continue }
            guard abs(cells[0].bounds.minX - header.bounds.minX) < 3 else { return nil }
            left = max(left, cells[0].bounds.maxX)
            if cells.count == 2 {
                guard abs(cells[1].bounds.minX - anchor) <= 3, ScanBand.number(cells[1].text) else { return nil }
                filled += 1
            }
        }
        guard left < anchor, filled == 0 || filled >= records.count - 1 else { return nil }
        return Self.make([x, (left + anchor) / 2, right], [frame.minY] + pairs.map { ($0.center + $1.center) / 2 } + [frame.maxY], bands)
    }

    /// A continued table may repeat the header with a different column
    /// pitch. Transfer only its label grouping, never the old coordinates.
    static func repeated(_ rows: [[TextLine]], size: CGSize, excluding: [ScannedTable]) -> [ScannedTable] {
        var results = [ScannedTable]()
        var headers: [(bottom: CGFloat, groups: [[Substring]])] = []
        for previous in excluding {
            guard let cells = previous.inferred?.rows.first?.cells, (3...16).contains(cells.count),
                  cells.allSatisfy({ !$0.text.isEmpty && $0.columnSpan == 1 }) else { continue }
            headers.append((previous.bounds.maxY, cells.map { $0.text.split(whereSeparator: \.isWhitespace) }))
        }
        // An incomplete first table can still supply isolated label boxes
        // even if damage to its numeric records defeated normal alignment.
        for (a, b) in zip(rows, rows.dropFirst()) where (3...16).contains(a.count) && b.count >= 2 && headers.count < 16 {
            guard a.allSatisfy({ $0.text.contains(where: \.isLetter) && !$0.text.contains(where: \.isNumber) }),
                  b.filter({ $0.text.contains(where: \.isNumber) }).count >= a.count - 1 else { continue }
            let sorted = a.sorted { $0.bounds.minX < $1.bounds.minX }
            guard zip(sorted, sorted.dropFirst()).allSatisfy({ $1.bounds.minX - $0.bounds.maxX >= $0.bounds.height }) else { continue }
            headers.append((a[0].bounds.maxY, sorted.map { $0.text.split(whereSeparator: \.isWhitespace) }))
        }
        for (bottom, names) in headers {
            let labels = names.flatMap { $0 }
            guard names.allSatisfy({ !$0.isEmpty }), labels.count <= 64 else { continue }
            for (a, b) in zip(rows, rows.dropFirst()) {
                guard a[0].bounds.minY > bottom,
                      a.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) == labels.count else { continue }
                let header = ScanBand(a), body = ScanBand(b)
                let h = header.height
                guard header.words.map({ $0.text[...] }) == labels, body.center - header.center < 3 * h,
                      body.words.filter({ ScanBand.number($0.text) }).count >= names.count - 1 else { continue }
                var xs = [max(0, header.bounds.minX - h / 2)]
                var j = 0
                for name in names {
                    let start = header.words[j].bounds.minX
                    guard body.words.contains(where: { abs($0.bounds.minX - start) < h / 2 }) else { break }
                    j += name.count
                    if j < labels.count {
                        xs.append((header.words[j - 1].bounds.maxX + header.words[j].bounds.minX) / 2)
                    }
                }
                guard j == labels.count, body.bounds.maxX <= header.bounds.maxX + h,
                      body.bounds.minX >= header.bounds.minX - h else { continue }
                xs.append(min(size.width, header.bounds.maxX + h / 2))
                let ys = [max(0, header.bounds.minY - h / 2), (header.center + body.center) / 2,
                          min(size.height, body.bounds.maxY + h / 2)]
                let result = make(xs, ys, [header, body])
                guard !excluding.contains(where: { $0.bounds.intersects(result.bounds) }),
                      !results.contains(where: { $0.bounds.intersects(result.bounds) }) else { continue }
                results.append(result)
            }
        }
        return results
    }

    static func make(_ xs: [CGFloat], _ ys: [CGFloat], _ bands: [ScanBand]) -> ScannedTable {
        let grid = TableGrid(columns: xs, rows: ys, verticalRules: nil)
        var words = Array(repeating: Array(repeating: [String](), count: xs.count - 1), count: ys.count - 1)
        for band in bands {
            guard let r = ys.dropLast().lastIndex(where: { $0 <= band.center }) else { continue }
            for word in band.words {
                guard let c = xs.dropLast().lastIndex(where: { $0 <= word.bounds.midX }) else { continue }
                words[r][c].append(word.text)
            }
        }
        var rows: [PaperTable.Row] = []
        for i in words.indices {
            var cells: [PaperTable.Cell] = []
            for j in words[i].indices {
                let bounds = CGRect(x: xs[j], y: ys[i], width: xs[j + 1] - xs[j], height: ys[i + 1] - ys[i])
                let text = words[i][j].joined(separator: " ")
                let runs = text.isEmpty ? [] : [PaperTable.TextRun(text: text, isBold: false, isUnderlined: false)]
                cells.append(.init(runs: runs, columnSpan: 1, bounds: bounds))
            }
            let row = CGRect(x: xs[0], y: ys[i], width: grid.bounds.width, height: ys[i + 1] - ys[i])
            rows.append(.init(cells: cells, role: i == 0 ? .header : .data, bounds: row))
        }
        var result = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        result.inferred = PaperTable(columnCount: xs.count - 1, rows: rows)
        return result
    }
}
