import CoreGraphics
import Foundation

extension ScannedTable {
    /// Keep already accepted detections until the wider candidate passes
    /// all structure and overlap checks, including its shared dividers.
    static func integrateForms(in image: CGImage, size: CGSize, lines: [TextLine], into tables: inout [ScannedTable],
                               fallback: URL? = nil, session: TesseractSession? = nil) {
        let additions = forms(in: image, size: size, lines: lines, excluding: tables,
                              fallback: fallback, session: session, allowExpansion: true)
        guard !additions.isEmpty else { return }
        tables.removeAll { table in additions.contains { $0.bounds.intersects(table.bounds) } }
        tables += additions
    }

    /// Thin light rules and rules over a tinted background can disappear in a
    /// binary mask. Use local contrast on the existing OCR raster instead.
    static func forms(in image: CGImage, size: CGSize, lines: [TextLine], excluding: [ScannedTable],
                      fallback: URL? = nil, session: TesseractSession? = nil,
                      allowExpansion: Bool = false) -> [ScannedTable] {
        guard (4...4096).contains(lines.count), image.bitsPerPixel == 8, image.bitsPerComponent == 8,
              image.bytesPerRow >= image.width, size.width > 0, size.height > 0 else { return [] }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        guard (1...12).contains(sx), (1...12).contains(sy),
              let data = image.dataProvider?.data, CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let bytes = CFDataGetBytePtr(data) else { return [] }
        defer { withExtendedLifetime(data) {} }
        let raster = FormRaster(bytes: bytes, pitch: image.bytesPerRow, width: image.width, height: image.height,
                                sx: sx, sy: sy)
        var rules = raster.horizontalRules()
        let edges = rules
        var tables: [ScannedTable] = []
        // A partial row separator still reaches the same right edge.
        while let first = rules.first, rules.count >= 3 {
            let aligned = rules.filter { abs($0.maxX - first.maxX) <= 12 }
            rules.removeAll { abs($0.maxX - first.maxX) <= 12 }
            for group in raster.groups(aligned) {
                guard group.count >= 3, let start = group.first, let end = group.last, end.midY - start.midY >= 40,
                      zip(group, group.dropFirst()).allSatisfy({ $1.midY - $0.midY >= 9 }) else { continue }
                let frame = group.reduce(CGRect.null) { $0.union($1) }
                func occupied(_ rect: CGRect) -> Bool {
                    excluding.contains { $0.bounds.intersects(rect) } || tables.contains { $0.bounds.intersects(rect) }
                }
                guard !occupied(frame), let table = raster.form(group, in: frame, lines: lines),
                      !occupied(table.bounds) else { continue }
                tables.append(table)
            }
        }
        if let fallback, !tables.isEmpty {
            raster.readShadedLabels(in: &tables, executable: fallback, session: session)
        }
        // A solid gray heading can be the only rule on an otherwise
        // borderless, banded table. Check the existing probes after grids.
        for edge in edges.prefix(32) where edge.width >= 120 {
            guard !excluding.contains(where: { $0.bounds.intersects(edge) }),
                  !tables.contains(where: { $0.bounds.intersects(edge) }),
                  let table = raster.bandedTable(below: edge, lines: lines),
                  !excluding.contains(where: { $0.bounds.intersects(table.bounds) }),
                  !tables.contains(where: { $0.bounds.intersects(table.bounds) }) else { continue }
            tables.append(table)
        }
        // Only geometrically compatible rules trigger a local projection.
        if edges.count >= 2 {
            let fixed = allowExpansion ? tables : excluding + tables
            tables += raster.openTables(edges, lines: lines, excluding: fixed, expandable: allowExpansion ? excluding : [])
        }
        return tables
    }
}

struct FormRaster {
    let bytes: UnsafePointer<UInt8>
    let pitch, width, height: Int
    let sx, sy: CGFloat

    /// Confirm consecutive flat fills along both margins, then require
    /// matching text rows and persistent whitespace between every field.
    func bandedTable(below edge: CGRect, lines: [TextLine]) -> ScannedTable? {
        let a = Int(edge.minX * sx), b = Int(edge.maxX * sx)
        let top = Int((edge.minY * sy).rounded()), step = max(1, Int(sy))
        guard a >= 0, b < width, a < b, top >= step, top + 30 * step < height else { return nil }
        func tone(_ y: Int, _ x: Int) -> Int { Int(bytes[y * pitch + x]) }
        var shade = tone(top + step, a)
        guard (100...215).contains(shade), abs(tone(top + step, b) - shade) <= 3,
              tone(top - step, a) >= 248, tone(top - step, b) >= 248 else { return nil }
        var ys = [top]
        for y in stride(from: top + step, to: min(height, top + 320 * step), by: step) {
            let level = tone(y, a)
            guard abs(level - tone(y, b)) <= 4 else { return nil }
            if abs(level - shade) < 8 { continue }
            guard y - ys.last! >= 9 * step, ys.count < 25 else { return nil }
            ys.append(y)
            shade = level
            if level >= 248 { break }
        }
        guard ys.count >= 4, shade >= 248 else { return nil }
        let rows = ys.map { CGFloat($0) / sy }
        let rules = rows.map { CGRect(x: edge.minX, y: $0, width: edge.width, height: 1 / sy) }
        let frame = rules[0].union(rules.last!)
        guard let parsed = ScannedRecordTable.recognize(in: frame, lines: lines, segments: rules)?.table,
              parsed.rows.count + 1 == rows.count, (3...12).contains(parsed.columnCount) else { return nil }
        var fields = Array(repeating: CGRect.null, count: parsed.columnCount)
        for (i, row) in parsed.rows.enumerated() {
            guard row.cells.count == fields.count else { return nil }
            let line = ys[i] + 2 * step, level = tone(line, a)
            guard (1...15).filter({ abs(tone(line, a + (b - a) * $0 / 16) - level) <= 4 }).count >= 12
            else { return nil }
            for (j, cell) in row.cells.enumerated() {
                guard let box = cell.bounds, box.midY > rows[i], box.midY < rows[i + 1] else { return nil }
                fields[j] = fields[j].union(box)
            }
        }
        var columns = [edge.minX]
        for (left, right) in zip(fields, fields.dropFirst()) {
            guard right.minX - left.maxX > 6 else { return nil }
            columns.append((left.maxX + right.minX) / 2)
        }
        columns.append(edge.maxX)
        let grid = TableGrid(columns: columns, rows: rows, verticalRules: nil)
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        table.inferred = parsed
        return table
    }

    /// Sample along a rule every four points. Ignore individual intersections
    /// and reject irregular ink (text baselines) before looking for columns.
    func horizontalRules() -> [CGRect] {
        let step = Int(4 * sx), d = Int(2 * sy)
        guard width >= step * 24, height > d * 2 else { return [] }
        var rules: [CGRect] = []
        for y in d..<(height - d) {
            let line = bytes.advanced(by: pitch * y)
            // An accepted rule spans n >= 18 samples with at least 85% hits.
            // Without five consecutive hits, at most 4 * (misses + 1)
            // could hit, which is below 0.85n. Five hits always contain
            // an aligned triple. Reject impossible rows without reading
            // either neighboring scanline, then measure survivors as usual.
            var x = 2 * step
            while x < width {
                if line[x] <= 250, line[x - step] <= 250, line[x - 2 * step] <= 250 { break }
                x += 3 * step
            }
            if x >= width { continue }
            var start = 0, last = 0, count = 0
            func finish() {
                guard count >= 18, 20 * count * step >= 17 * (last - start + step) else { return }
                let rule = CGRect(x: CGFloat(start) / sx, y: CGFloat(y) / sy,
                                  width: CGFloat(last - start) / sx, height: 1 / sy)
                // Match successive pixels of a thick line by both axes.
                // The last run alone may belong to a neighboring form.
                for i in rules.indices.reversed() {
                    let prev = rules[i]
                    guard rule.minY - prev.maxY <= 2 else { break }
                    let gap = max(rule.minX - prev.maxX, prev.minX - rule.maxX)
                    guard gap < max(rule.width, prev.width) * 0.3 else { continue }
                    if prev.minY == rule.minY {
                        rules[i] = prev.union(rule)
                    } else if rule.width > prev.width {
                        rules[i] = rule
                    }
                    return
                }
                rules.append(rule)
            }
            for x in stride(from: 0, to: width, by: step) {
                let value = Int(line[x])
                guard value <= 250 else { continue }
                let above = Int(line[x - d * pitch]), below = Int(line[x + d * pitch])
                // At low resolution a thin border can disappear completely
                // into the edge of a darker header band.
                guard (above >= value + 5 && below >= value + 5)
                    || (value >= 76 && max(above, below) >= value + 72 && min(above, below) >= value - 3) else { continue }
                if x - last > 3 * step {
                    finish()
                    count = 0
                }
                if count == 0 { start = x }
                count += 1
                last = x
            }
            finish()
            if rules.count > 128 { return [] }
        }
        return rules
    }

    /// Two closed boxes can share both horizontal coordinates and even the
    /// same row pitch. Split only where both outside rails disappear and
    /// reappear, preserving blank rows whose sides are still printed.
    func groups(_ aligned: [CGRect]) -> [[CGRect]] {
        // Joining two fragments can newly overlap a shorter stroke on the
        // preceding scanline. A shared endpoint resolves this ambiguity.
        var rules: [CGRect] = []
        for rule in aligned {
            if let prev = rules.last, abs(rule.midY - prev.midY) <= 2 {
                if rule.width > prev.width { rules[rules.count - 1] = rule }
            } else { rules.append(rule) }
        }
        // Each closed form requires at least five horizontal rules.
        guard rules.count >= 10 else { return [rules] }
        func rail(near edge: CGFloat, from a: CGFloat, to b: CGFloat) -> Bool {
            let d = Int(2 * sx)
            let left = max(d, Int((edge - 7) * sx)), right = min(width - d, Int((edge + 7) * sx))
            for x in left..<right where divides(at: x, from: a, to: b) { return true }
            return false
        }
        var result: [[CGRect]] = []
        var start = 0
        for i in 5...(rules.count - 5) where i - start >= 5 {
            let a = rules[i - 1], b = rules[i]
            guard b.minY - a.maxY >= 4, abs(a.minX - b.minX) <= 8,
                  !rail(near: a.maxX, from: a.midY, to: b.midY),
                  !rail(near: a.minX, from: a.midY, to: b.midY),
                  rail(near: a.maxX, from: rules[i - 2].midY, to: a.midY),
                  rail(near: a.minX, from: rules[i - 2].midY, to: a.midY),
                  rail(near: b.maxX, from: b.midY, to: rules[i + 1].midY),
                  rail(near: b.minX, from: b.midY, to: rules[i + 1].midY) else { continue }
            result.append(Array(rules[start..<i]))
            start = i
        }
        result.append(Array(rules[start...]))
        return result
    }

    /// Project only inside a nominated frame. Keep gaps in each vertical
    /// rule so a section label can span both fields of a form.
    func verticals(in frame: CGRect, partial: [CGFloat], allowTint: Bool = false) -> [CGRect] {
        let d = Int(2 * sx), step = Int(4 * sy)
        let left = max(d, Int((frame.minX - 7) * sx)), right = min(width - d, Int((frame.maxX + 7) * sx))
        let top = Int(frame.minY * sy), bottom = min(height, Int(frame.maxY * sy))
        var result: [CGRect] = []
        for x in left..<right {
            let column = bytes.advanced(by: x)
            let position = CGFloat(x) / sx
            let tinted = allowTint && abs(position - frame.maxX) > 12
            var support = 0
            for y in stride(from: top, to: bottom, by: step) {
                if vertical(column, y, d) { support += 1 }
                else if tinted {
                    let a = Int(column[y * pitch - d]), b = Int(column[y * pitch + d])
                    if min(a, b) >= 240 && abs(a - b) >= 8 { support += 1 }
                }
            }
            // A group title can interrupt a divider. Accept a shorter line
            // only when a partial row starts at that divider.
            let coverage = support * step * 10
            guard coverage >= (bottom - top) * 6 ||
                    (coverage >= (bottom - top) * 5 && partial.contains { abs($0 - position) < 6 }) else { continue }
            var end = bottom
            for y in stride(from: bottom, to: height, by: step) {
                if vertical(column, y, d) { end = y }
                else if y - end > step * 3 { break }
            }
            let rule = CGRect(x: CGFloat(x) / sx, y: frame.minY,
                              width: 1 / sx, height: CGFloat(end - top) / sy)
            if let prev = result.last, rule.minX - prev.maxX < 1 {
                result[result.count - 1] = prev.union(rule)
            } else { result.append(rule) }
        }
        return result
    }

    private func vertical(_ column: UnsafePointer<UInt8>, _ y: Int, _ d: Int) -> Bool {
        let row = y * pitch, v = Int(column[row]) + 5
        return Int(column[row - d]) >= v && Int(column[row + d]) >= v
    }

    private func divides(_ divider: CGRect, from: CGFloat, to: CGFloat) -> Bool {
        divides(at: Int(divider.midX * sx), from: from, to: to)
    }

    private func divides(at x: Int, from: CGFloat, to: CGFloat) -> Bool {
        let column = bytes.advanced(by: x)
        var hits = 0
        for i in 1...7 {
            let y = Int((from + (to - from) * CGFloat(i) / 8) * sy)
            if vertical(column, y, Int(2 * sx)) { hits += 1 }
            if hits >= 4 { return true }
        }
        return false
    }

    func form(_ rules: [CGRect], in frame: CGRect, lines: [TextLine]) -> ScannedTable? {
        let partial = rules.map(\.minX).filter { $0 > frame.minX + 18 }
        var columns = verticals(in: frame, partial: partial)
        if columns.isEmpty, rules.count >= 6, partial.count >= 2 {
            columns = verticals(in: frame, partial: partial, allowTint: true)
        }
        let enclosed = columns.count >= 2 && abs(columns[0].midX - frame.minX) < 7
            && abs(columns.last!.midX - frame.maxX) < 7
        var xs = columns.map(\.midX)
        var rows = rules
        if enclosed {
            guard (2...3).contains(xs.count), rows.count >= 5, xs.count > 2 || partial.isEmpty else { return nil }
            // Drop an underline immediately above the outside frame.
            if !divides(columns[0], from: rows[0].midY, to: rows[1].midY) {
                rows.removeFirst()
            }
            guard rows.count >= 5, abs(rows[0].minX - xs[0]) < 8, abs(rows.last!.minX - xs[0]) < 8 else { return nil }
        } else if columns.count == 1 {
            // Some forms have only a side-panel rule. Require both repeated
            // label starts and partial separators ending at a column gutter.
            guard let edges = labelColumns(in: frame, rows: rows, divider: columns[0].midX,
                                           lines: lines) else { return nil }
            xs = edges
            for i in 1..<(rows.count - 1) where rows[i].minX > xs[1] + 8 {
                let end = rows[i].maxX
                rows[i].origin.x = xs[1]
                rows[i].size.width = end - xs[1]
            }
        } else {
            // Open grid. Vertical rules start below the header and continue
            // through a final row without a bottom border.
            guard (2...12).contains(columns.count), columns.allSatisfy({ $0.maxY > frame.maxY + 12 }),
                  xs[0] - frame.minX > 15, frame.maxX - xs.last! > 15 else { return nil }
            xs = [max(0, frame.minX - 2)] + xs + [min(CGFloat(width) / sx, frame.maxX + 2)]
            let header = lines.filter { $0.bounds.midY < frame.minY && $0.bounds.midY > frame.minY - 25 &&
                frame.minX <= $0.bounds.midX && $0.bounds.midX <= frame.maxX }
            guard let start = header.map(\.bounds.minY).min() else { return nil }
            rows.insert(CGRect(x: frame.minX, y: max(0, start - 3), width: frame.width, height: 0), at: 0)
            rows.append(CGRect(x: frame.minX, y: columns.map(\.maxY).max()!, width: frame.width, height: 0))
        }
        let ys = rows.map(\.midY)
        guard zip(ys, ys.dropFirst()).allSatisfy({ $1 - $0 >= 9 }),
              zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 >= 18 }) else { return nil }
        let grid = TableGrid(columns: xs, rows: ys, verticalRules: nil)
        var bands = [[TextLine]](repeating: [], count: ys.count - 1)
        for line in lines where grid.bounds.contains(line.bounds.center) {
            guard let index = ys.lastIndex(where: { $0 <= line.bounds.midY }), index < bands.count else { continue }
            bands[index] += words(line)
        }
        let n = xs.count - 1
        var records: [PaperTable.Row] = []
        var populated = 0, total = 0, occupied = 0
        var through = 0
        for i in 0..<(ys.count - 1) {
            let rect = CGRect(x: xs[0], y: ys[i], width: grid.bounds.width, height: ys[i + 1] - ys[i])
            let merged = enclosed && n == 2 && !divides(columns[1], from: ys[i], to: ys[i + 1])
                && !separateLabels(bands[i], at: xs[1])
            var cells: [PaperTable.Cell] = []
            var filled = 0
            for j in 0..<(merged ? 1 : n) {
                if j == 0 && i < through {
                    guard !merged else { return nil }
                    cells.append(.init(runs: [], columnSpan: 1, bounds: nil, rowSpan: 0))
                    continue
                }
                var end = i + 1
                if j == 0 && n > 1 && !merged {
                    while end < ys.count - 1 && abs(rows[end].minX - xs[1]) <= 8 { end += 1 }
                    through = end
                }
                let span = merged ? n : 1
                let box = CGRect(x: xs[j], y: ys[i], width: xs[j + span] - xs[j], height: ys[end] - ys[i])
                let group = bands[i..<end].joined().filter { box.contains($0.bounds.center) }
                guard group.allSatisfy({ box.insetBy(dx: -3, dy: -3).contains($0.bounds) }) else { return nil }
                let text = tableBaselines(group, tolerance: 3, bounds: \.bounds)
                    .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }.map(\.text).joined(separator: " ")
                if text.contains(where: { $0.isLetter || $0.isNumber }) { filled += 1 }
                let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
                cells.append(.init(runs: runs, columnSpan: span, bounds: box, rowSpan: end > i + 1 ? end - i : nil))
                total += 1
            }
            if filled > 0 { occupied += 1 }
            populated += filled
            records.append(.init(cells: cells, role: i == 0 ? .header : (merged ? .group : .data), bounds: rect))
        }
        guard occupied * 3 >= records.count * 2, populated * 3 >= total * 2 else { return nil }
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        table.inferred = PaperTable(columnCount: n, rows: records)
        return table
    }

    private func words(_ line: TextLine) -> [TextLine] {
        guard let boxes = line.wordBoxes else { return [line] }
        let tokens = line.text.split(whereSeparator: \.isWhitespace)
        guard tokens.count == boxes.count else { return [line] }
        return zip(tokens, boxes).compactMap { TextLine(text: String($0), bounds: $1) }
    }

    private func separateLabels(_ words: [TextLine], at x: CGFloat) -> Bool {
        guard let left = words.filter({ $0.bounds.midX < x }).map(\.bounds.maxX).max(),
              let right = words.filter({ $0.bounds.midX >= x }).map(\.bounds.minX).min() else { return false }
        return left <= x && right >= x && right - left > 10
    }

    private func labelColumns(in frame: CGRect, rows: [CGRect], divider: CGFloat, lines: [TextLine]) -> [CGFloat]? {
        guard rows.count >= 6 else { return nil }
        let labels = lines.filter { frame.contains($0.bounds.center) && $0.bounds.midY < rows[1].midY }
            .flatMap(words).map(\.bounds).sorted { $0.minX < $1.minX }
        guard let first = labels.first, labels.count <= 64 else { return nil }
        var starts = [first.minX]
        for (a, b) in zip(labels, labels.dropFirst()) where b.minX - a.maxX > max(12, 2 * a.height) {
            starts.append(b.minX)
        }
        guard (3...12).contains(starts.count), abs(starts.last! - divider) < 14,
              rows.dropLast().filter({ abs($0.minX - starts[1]) < 8 }).count >= 2 else { return nil }
        let body = lines.filter { frame.contains($0.bounds.center) && $0.bounds.midY >= rows[1].midY }.flatMap(words)
        var edges = [max(0, frame.minX - 2)]
        for start in starts.dropFirst() {
            guard body.lazy.filter({ abs($0.bounds.minX - start) < 2 }).prefix(3).count >= 3 else { return nil }
            edges.append(abs(start - divider) < 14 ? divider : start - 2)
        }
        return edges + [min(CGFloat(width) / sx, frame.maxX + 2)]
    }

    /// Some headings are unreadable on a midtone background. Require
    /// isolated contrasting ink, then pack all eligible labels into one OCR pass.
    private func shadedInk(in cell: CGRect) -> CGRect? {
        let box = cell.insetBy(dx: 2, dy: 2).applying(CGAffineTransform(scaleX: sx, y: sy))
        guard box.width >= 20 * sx, box.height >= 5 * sy, box.height <= 60 * sy,
              box.width * box.height <= 450_000 else { return nil }
        let x0 = max(0, Int(box.minX)), x1 = min(width, Int(box.maxX))
        let y0 = max(0, Int(box.minY)), y1 = min(height, Int(box.maxY))
        guard x0 < x1, y0 < y1, bytes[y0 * pitch + x0] < 175 else { return nil }
        var left = x1, right = x0, top = y1, bottom = y0, marks = 0, dark = 0
        for y in y0..<y1 {
            let line = bytes.advanced(by: y * pitch)
            for x in x0..<x1 {
                if line[x] < 175 { dark += 1 }
                if line[x] < 65 || line[x] > 204 {
                    left = min(left, x)
                    top = min(top, y)
                    right = max(right, x + 1)
                    bottom = y + 1
                    marks += 1
                }
            }
        }
        let w = right - left, h = bottom - top
        guard dark * 5 >= (x1 - x0) * (y1 - y0) * 4, w >= 2 * h, CGFloat(h) >= 4 * sy,
              CGFloat(h) <= 22 * sy, marks * 30 >= w * h, marks * 2 < w * h else { return nil }
        return CGRect(x: left, y: top, width: w, height: h)
    }

    func readShadedLabels(in tables: inout [ScannedTable], executable: URL, session: TesseractSession?) {
        let blanks = tables.compactMap(\.inferred).flatMap(\.rows).flatMap(\.cells)
            .filter { $0.runs.isEmpty }.compactMap(\.bounds)
        let labels = blanks.prefix(8).compactMap { cell in shadedInk(in: cell).map { (cell, $0) } }
        guard let w = labels.map({ Int($0.1.width) }).max(), let h = labels.map({ Int($0.1.height) }).max() else { return }
        let pad = Int(5 * sy), step = h + pad * 2
        guard (w + 2 * pad) * step * labels.count <= 600_000,
              let buffer = CGContext(data: nil, width: w + pad * 2, height: step * labels.count,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: 0), let raw = buffer.data else { return }
        let output = raw.initializeMemory(as: UInt8.self, repeating: 255, count: buffer.bytesPerRow * buffer.height)
        for (i, label) in labels.enumerated() {
            let rect = label.1
            for y in 0..<Int(rect.height) {
                let source = bytes.advanced(by: (Int(rect.minY) + y) * pitch + Int(rect.minX))
                let dest = output.advanced(by: (i * step + pad + y) * buffer.bytesPerRow + pad)
                for x in 0..<Int(rect.width) {
                    dest[x] = source[x] < 65 || source[x] > 204 ? 0 : 255
                }
            }
        }
        let size = CGSize(width: CGFloat(buffer.width) / sx, height: CGFloat(buffer.height) / sy)
        guard let batch = buffer.makeImage(),
              let text = try? ScanTextFallback.read(batch, size: size, executable: executable,
                                                    dense: true, session: session) else { return }
        for index in tables.indices {
            guard let table = tables[index].inferred else { continue }
            let rows = table.rows.map { row in
                let cells = row.cells.map { cell -> PaperTable.Cell in
                    guard cell.runs.isEmpty, let i = labels.firstIndex(where: { $0.0 == cell.bounds }) else { return cell }
                    let words = text.filter { Int($0.bounds.midY * sy) / step == i }
                        .sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " ")
                    guard words.contains(where: \.isLetter) else { return cell }
                    return .init(runs: [.init(text: words, isBold: false, isUnderlined: false)],
                                 columnSpan: cell.columnSpan, bounds: cell.bounds, rowSpan: cell.rowSpan)
                }
                return PaperTable.Row(cells: cells, role: row.role, bounds: row.bounds)
            }
            tables[index].inferred = PaperTable(columnCount: table.columnCount, rows: rows)
        }
    }
}
