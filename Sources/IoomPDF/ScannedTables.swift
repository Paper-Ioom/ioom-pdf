import CoreGraphics
import Foundation

/// Grid geometry in upright page points. The same dividers drive OCR word
/// grouping and cell assembly. The PDF and its original pixels stay intact.
struct ScannedTable {
    let grid: TableGrid
    private let strokes: [CGRect]
    private let shadedRows: [CGRect]
    private let lightText: [CGRect]

    private var corrected: (toPage: CGAffineTransform, table: PaperTable?)?
    var inferred: PaperTable?
    var headerGroup: Range<Int>?

    init(grid: TableGrid, strokes: [CGRect], shadedRows: [CGRect], lightText: [CGRect]) {
        self.grid = grid
        self.strokes = strokes
        self.shadedRows = shadedRows
        self.lightText = lightText
    }

    var bounds: CGRect { corrected.map { grid.bounds.applying($0.toPage) } ?? grid.bounds }

    func mappedToPage(_ transform: CGAffineTransform, lines: [TextLine], content: ScannedCellContent? = nil) -> Self {
        var result = self
        result.corrected = (transform, recognize(lines, content: content))
        return result
    }

    private struct Stroke {
        let axis: Int
        let start: Int
        let end: Int
        var last: Int
    }

    /// Sample *along* each potential rule, then inspect its actual pixels.
    /// Skip the vertical pass on ordinary text pages. Discard thick fills and
    /// cap the number of strokes before trying pairwise grid intersections.
    private static func strokes(_ bytes: UnsafePointer<UInt8>, length: Int, count: Int, step: Int,
                                pitch: Int, minimum: Int, thickness: Int, cutoff: UInt8 = 175,
                                shading: inout [CGRect], faintRows: inout Int) -> [Stroke] {
        guard length >= minimum else { return [] }
        // Every run of minimum pixels contains a probe at this spacing.
        // The first horizontal pass also counts five weaker probes, so
        // retain its original dense sampling until that count is known.
        let jump = step == 1 && cutoff < 225 ? max(4, minimum / 5) : minimum
        var result: [Stroke] = []
        var previous = -thickness * 3
        for i in 0..<count {
            let line = bytes.advanced(by: i * pitch)
            var offset = jump - 1
            while offset < length {
                let value = line[offset * step]
                if value >= cutoff {
                    // Probe a few spaced pixels while skipping whitespace.
                    // A full second pass is reserved for repeated gray rules.
                    if value < 225, step == 1, i - previous >= thickness * 3,
                       offset + 4 * jump < length, line[offset + jump] < 225,
                       line[offset + 2 * jump] < 225, line[offset + 3 * jump] < 225,
                       line[offset + 4 * jump] < 225 {
                        previous = i
                        faintRows += 1
                    }
                    offset += jump
                    continue
                }
                var a = offset, b = offset + 1
                while a > 0 && line[(a - 1) * step] < cutoff { a -= 1 }
                while b < length && line[b * step] < cutoff { b += 1 }
                offset = b + jump
                guard b - a >= minimum else { continue }
                if let j = result.indices.reversed().prefix(24).first(where: {
                    let prior = result[$0]
                    return i == prior.last + 1 && abs(a - prior.start) <= thickness && abs(b - prior.end) <= thickness
                }) {
                    result[j].last = i
                } else {
                    guard result.count < 256 else { return [] }
                    result.append(Stroke(axis: i, start: a, end: b, last: i))
                }
            }
        }
        var thin: [Stroke] = []
        for run in result {
            if run.last - run.axis < thickness {
                thin.append(run)
                continue
            }
            // A shaded row can join its two darker borders into one
            // apparent thick band. Require distinct dark edges and a
            // lighter interior before admitting either border.
            guard step == 1, run.last - run.axis >= thickness * 2 else { continue }
            func dark(_ y: Int) -> Bool {
                let line = bytes.advanced(by: y * pitch)
                let span = run.end - run.start
                return (1...12).allSatisfy { line[run.start + span * $0 / 13] < 108 }
            }
            // Resampling can leave a gray fringe just outside a darker
            // ruling. Check only the outermost pixel and its neighbor,
            // still requiring two dark borders and a lighter interior.
            func darkEdge(_ outer: Int, step: Int) -> Int? {
                if dark(outer) { return outer }
                return dark(outer + step) ? outer + step : nil
            }
            guard let first = darkEdge(run.axis, step: 1), let last = darkEdge(run.last, step: -1),
                  !dark((run.axis + run.last) / 2) else { continue }
            var top = first, bottom = last
            while top < run.axis + thickness && dark(top + 1) { top += 1 }
            while bottom > run.last - thickness && dark(bottom - 1) { bottom -= 1 }
            guard top - run.axis < thickness, run.last - bottom < thickness else { continue }
            thin.append(Stroke(axis: first, start: run.start, end: run.end, last: top))
            thin.append(Stroke(axis: bottom, start: run.start, end: run.end, last: last))
            shading.append(CGRect(x: run.start, y: top + 1, width: run.end - run.start, height: bottom - top - 1))
        }
        return thin.count <= 256 ? thin : []
    }

    static func detect(in image: CGImage, size: CGSize) -> [ScannedTable] {
        guard image.bitsPerPixel == 8, image.bytesPerRow >= image.width,
              size.width > 0, size.height > 0, let data = image.dataProvider?.data,
              CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let pixels = CFDataGetBytePtr(data) else { return [] }
        defer { withExtendedLifetime(data) {} }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        guard sx >= 0.5, sy >= 0.5, sx <= 12, sy <= 12 else { return [] }
        let tinted = tintedGrids(pixels, image: image, sx: sx, sy: sy)
        var rules = PDFGridRules()
        var masks: [CGRect] = []
        var shading: [CGRect] = []
        var faintRows = 0
        var faint = false
        for horizontal in [true, false] {
            let along = horizontal ? sx : sy
            let across = horizontal ? sy : sx
            func collect(_ cutoff: UInt8) -> [Stroke] {
                strokes(pixels, length: horizontal ? image.width : image.height,
                        count: horizontal ? image.height : image.width,
                        step: horizontal ? 1 : image.bytesPerRow, pitch: horizontal ? image.bytesPerRow : 1,
                        minimum: max(28, Int((horizontal ? 52 : 19) * along)),
                        thickness: max(2, Int(ceil(2.4 * across))), cutoff: cutoff, shading: &shading,
                        faintRows: &faintRows)
            }
            let splitHeader = !horizontal && rules.horizontal.count < 4
            var runs = collect(faint ? 225 : (splitHeader ? 205 : 175))
            if horizontal, runs.count < 2, faintRows >= 5 {
                shading.removeAll(keepingCapacity: true)
                runs = collect(225)
                guard runs.count >= 5 else { return tinted }
                faint = true
            }
            guard runs.count >= (horizontal ? 2 : 3) else { return tinted }
            for run in runs {
                let axis = CGFloat(run.axis + run.last + 1) / (2 * across)
                let span = CGFloat(run.start) / along ... CGFloat(run.end) / along
                let line = PDFGridRules.Line(position: axis, span: span)
                let a = run.start, w = run.end - a, b = run.axis - 1, h = run.last - run.axis + 3
                if horizontal {
                    rules.horizontal.append(line)
                    masks.append(CGRect(x: a, y: b, width: w, height: h))
                } else {
                    rules.vertical.append(line)
                    masks.append(CGRect(x: b, y: a, width: h, height: w))
                }
            }
            if horizontal, runs.count < 4, !mayHaveSplitHeader(rules.horizontal) {
                guard runs.count == 3, runs.allSatisfy({
                    abs($0.start - runs[0].start) <= Int(2 * sx) && abs($0.end - runs[0].end) <= Int(2 * sx)
                }) else { return tinted }
            }
        }
        let toPixels = CGAffineTransform(scaleX: sx, y: sy)
        let ruled = TableGrid.ruled(from: rules).compactMap { candidate -> ScannedTable? in
            // Rule intersections include half the thickness of the outside
            // strokes. Use the center of each boundary on both axes.
            let columns = candidate.columns.map { x in
                candidate.verticalRules?.first { abs($0.position - x) < 1.5 }?.position ?? x
            }
            let split = faint ? nil : splitHeaderGrid(candidate, pixels: pixels, image: image, sx: sx, sy: sy)
            let grid = split?.grid ?? TableGrid(columns: columns, rows: candidate.rows,
                                                verticalRules: candidate.verticalRules)
            let frame = grid.bounds
            guard split != nil || supportedGrid(grid, rules: rules, faint: faint) else { return nil }
            let area = frame.applying(toPixels).insetBy(dx: -2 * sx, dy: -2 * sy)
            let lines = masks.filter { mask in
                guard area.contains(mask) else { return false }
                if mask.width > mask.height {
                    return grid.rows.contains { abs($0 * sy - mask.midY) < 1.5 * sy }
                }
                return grid.columns.contains { abs($0 * sx - mask.midX) < 1.5 * sx }
            }
            var table = ScannedTable(grid: grid, strokes: lines, shadedRows: shading.filter { area.contains($0) },
                                     lightText: [])
            table.headerGroup = split?.group
            return table
        }
        return ruled + tinted.filter { table in !ruled.contains { $0.bounds.intersects(table.bounds) } }
    }

    private static func supportedGrid(_ grid: TableGrid, rules: PDFGridRules, faint: Bool) -> Bool {
        let frame = grid.bounds
        let short = grid.rows.count == 3
        guard grid.columns.count >= (short ? 5 : 3), grid.rows.count >= (faint ? 6 : 3) else { return false }
        // A short or low-contrast grid must have continuous interior rails too.
        let rails = short || faint ? grid.columns : [frame.minX, frame.maxX]
        guard rails.allSatisfy({ x in rules.vertical.contains {
            abs($0.position - x) <= 1.5 && $0.span.lowerBound <= frame.minY + 2
                && $0.span.upperBound >= frame.maxY - 2
        }}) else { return false }
        func fullWidth(_ y: CGFloat) -> Bool {
            rules.horizontal.contains {
                abs($0.position - y) <= 1.5 && abs($0.span.lowerBound - frame.minX) <= 2
                    && abs($0.span.upperBound - frame.maxX) <= 2
            }
        }
        guard grid.rows.dropFirst().allSatisfy(fullWidth) else { return false }
        if fullWidth(frame.minY) { return true }
        // On a continuation page the first horizontal edge can be absent.
        // Accept only measured rail endpoints and a repeating row pitch.
        guard faint, rails.allSatisfy({ x in rules.vertical.contains {
            abs($0.position - x) <= 1.5 && abs($0.span.lowerBound - frame.minY) <= 2
                && $0.span.upperBound >= frame.maxY - 2
        }}) else { return false }
        let pitch = frame.height / CGFloat(grid.rows.count - 1)
        return zip(grid.rows, grid.rows.dropFirst()).allSatisfy { abs($1 - $0 - pitch) <= pitch * 0.15 }
    }

    /// White gutters on tinted cells have no dark ruling. Locate a broad
    /// reverse-contrast header, then require its gaps to extend through
    /// several lighter rows. Only examine dense bands at full resolution.
    private static func tintedGrids(_ bytes: UnsafePointer<UInt8>, image: CGImage,
                                    sx: CGFloat, sy: CGFloat) -> [ScannedTable] {
        let width = image.width, height = image.height, pitch = image.bytesPerRow
        let dx = max(1, Int(5 * sx)), dy = max(1, Int(2 * sy))
        let minCell = max(12, Int(20 * sx)), minRow = max(5, Int(7 * sy))
        guard width >= 5 * minCell, height >= 3 * minRow else { return [] }
        var grids: [ScannedTable] = []
        var y = 0, attempts = 0
        while y < height - 3 * minRow && attempts < 24 {
            let line = bytes.advanced(by: y * pitch)
            var dark = 0
            for x in stride(from: 0, to: width, by: dx) where line[x] < 160 { dark += 1 }
            guard dark * dx >= max(width / 4, 5 * minCell) else { y += dy; continue }
            attempts += 1
            var cells: [Range<Int>] = []
            var x = 0
            while x < width {
                if line[x] >= 160 { x += 1; continue }
                let start = x
                while x < width && line[x] < 160 { x += 1 }
                if x - start >= minCell { cells.append(start..<x) }
            }
            let gaps = zip(cells, cells.dropFirst()).map { $0.upperBound..<$1.lowerBound }
            guard (3...32).contains(cells.count), gaps.allSatisfy({ $0.count <= Int(3 * sx) }),
                  cells.last!.upperBound - cells[0].lowerBound >= 5 * minCell else { y += dy; continue }
            // Probe within the side padding, away from words. A gutter
            // must be white across the table, not just between two glyphs.
            let samples = cells.flatMap { [$0.lowerBound + Int(sx) + 1, $0.upperBound - Int(sx) - 2] }
            func filled(_ row: Int, cutoff: UInt8) -> Bool {
                let p = bytes.advanced(by: row * pitch)
                return samples.allSatisfy { p[$0] < cutoff }
            }
            var top = y
            while top > 0 && filled(top - 1, cutoff: 160) { top -= 1 }
            var end = y
            while end < height && filled(end, cutoff: 160) { end += 1 }
            y = max(y + dy, end)
            guard end - top >= minRow, end - top <= Int(80 * sy) else { continue }
            let headerEnd = end
            // An antialiased edge may be lighter than the rest of the
            // header and still darker than the white horizontal gutter.
            while end < height && end - headerEnd <= dy && filled(end, cutoff: 247) { end += 1 }
            var edges = [top]
            while end < height && edges.count <= 160 {
                var start = end
                while start < height && start - end <= Int(3 * sy) && !filled(start, cutoff: 247) { start += 1 }
                guard start > end, start - end <= Int(3 * sy), start + minRow <= height else { break }
                let check = bytes.advanced(by: (start + minRow / 2) * pitch)
                guard gaps.allSatisfy({ gap in gap.contains { check[$0] >= 245 } }),
                      samples.allSatisfy({ (165..<247).contains(check[$0]) }) else { break }
                var next = start
                while next < height && filled(next, cutoff: 247) { next += 1 }
                guard next - start >= minRow else { break }
                edges.append((start + end) / 2)
                end = next
            }
            guard (3...160).contains(edges.count) else { continue }
            edges.append(end)
            let xs = [cells[0].lowerBound] + gaps.map { ($0.lowerBound + $0.upperBound) / 2 } + [cells.last!.upperBound]
            let grid = TableGrid(columns: xs.map { CGFloat($0) / sx }, rows: edges.map { CGFloat($0) / sy },
                                 verticalRules: nil)
            let header = cells.map { CGRect(x: $0.lowerBound, y: top, width: $0.count, height: headerEnd - top) }
            grids.append(ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: header))
            y = end
        }
        return grids
    }

    /// Remove known rules from a single OCR input, never from saved crops.
    static func forRecognition(_ image: CGImage, tables: [ScannedTable]) -> CGImage {
        guard !tables.isEmpty, image.bitsPerPixel == 8,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(gray: 1, alpha: 1)
        for table in tables {
            context.fill(table.strokes)
            guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { continue }
            for cell in table.lightText where cell.maxX <= CGFloat(image.width) && cell.maxY <= CGFloat(image.height) {
                for y in Int(cell.minY)..<Int(cell.maxY) {
                    let line = pixels.advanced(by: context.bytesPerRow * y)
                    for x in Int(cell.minX)..<Int(cell.maxX) {
                        line[x] = UInt8(clamping: (255 - Int(line[x])) * 2)
                    }
                }
            }
            for row in table.shadedRows where row.maxX <= CGFloat(image.width) && row.maxY <= CGFloat(image.height) {
                for y in Int(row.minY)..<Int(row.maxY) {
                    let line = pixels.advanced(by: context.bytesPerRow * y)
                    for x in Int(row.minX)..<Int(row.maxX) {
                        line[x] = UInt8(clamping: Int(line[x]) * 2)
                    }
                }
            }
        }
        return context.makeImage() ?? image
    }

    func separates(_ left: CGPoint, _ right: CGPoint) -> Bool {
        guard bounds.contains(left), bounds.contains(right),
              let row = grid.rows.lastIndex(where: { $0 <= left.y }), row + 1 < grid.rows.count
        else { return false }
        return grid.columns.indices.contains { i in
            left.x < grid.columns[i] && grid.columns[i] < right.x && grid.dividesRow(at: i, row: row)
        }
    }

    /// Sparse page OCR may skip isolated digits. Nominate only empty cells
    /// with ink away from the four edges. A merged cell is one unit.
    func unreadCells(in image: CGImage, size: CGSize, lines: [TextLine]) -> [CGRect] {
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        guard image.bitsPerPixel == 8, image.bytesPerRow >= image.width else { return [] }
        // OCR retries can append lines out of order. Sorting the centers
        // lets adjacent rows share a single forward cursor.
        let frame = bounds
        let selected = lines.lazy.map { $0.bounds.center }.filter { frame.contains($0) }.sorted { $0.y < $1.y }
        var cursor = 0
        var missing: [CGRect] = []
        var storage: CFData?
        defer { withExtendedLifetime(storage) {} }
        for i in 0..<(grid.rows.count - 1) {
            let top = grid.rows[i], bottom = grid.rows[i + 1]
            let first = cursor
            while cursor < selected.count, selected[cursor].y < bottom { cursor += 1 }
            let row = selected[first..<cursor]
            var start = 0
            for end in 1..<grid.columns.count where end == grid.columns.count - 1 || grid.dividesRow(at: end, row: i) {
                let span = headerSpan(row: i, column: start)
                let cell = CGRect(x: grid.columns[start], y: top, width: grid.columns[end] - grid.columns[start],
                                  height: (span == 2 ? grid.rows[i + 2] : bottom) - top)
                start = end
                guard span != 0, cell.width > 6, cell.height > 6,
                      !(span == 2 ? selected[...] : row).contains(where: { cell.contains($0) }) else { continue }
                let area = cell.insetBy(dx: 1.5, dy: 1.5).applying(scale)
                let x0 = max(0, Int(area.minX)), x1 = min(image.width, Int(area.maxX))
                let y0 = max(0, Int(area.minY)), y1 = min(image.height, Int(area.maxY))
                guard x0 < x1, y0 < y1 else { continue }
                // A fully populated grid needs no provider access.
                if storage == nil {
                    guard let data = image.dataProvider?.data,
                          CFDataGetLength(data) / image.bytesPerRow >= image.height else { return [] }
                    storage = data
                }
                guard let storage, let bytes = CFDataGetBytePtr(storage) else { return [] }
                var inkRows = 0
                for y in y0..<y1 {
                    let pixels = bytes.advanced(by: y * image.bytesPerRow)
                    if (x0..<x1).contains(where: { pixels[$0] < 155 }) { inkRows += 1 }
                    if CGFloat(inkRows) >= 3 * scale.d {
                        missing.append(cell)
                        break
                    }
                }
            }
        }
        return missing
    }

    func recognize(_ lines: [TextLine], content: ScannedCellContent? = nil) -> PaperTable? {
        if let corrected {
            guard let table = corrected.table else { return nil }
            let rows = table.rows.map { row in
                let cells = row.cells.map { cell in
                    PaperTable.Cell(runs: cell.runs, columnSpan: cell.columnSpan,
                                    bounds: cell.bounds?.applying(corrected.toPage), rowSpan: cell.rowSpan)
                }
                return PaperTable.Row(cells: cells, role: row.role, bounds: row.bounds.applying(corrected.toPage))
            }
            return PaperTable(columnCount: table.columnCount, rows: rows)
        }
        if let inferred {
            if let paired = ScannedLogicalRows.pairedList(inferred, grid: grid, lines: lines) { return paired }
            return content?.verifiedNumbers(inferred, tight: false) ?? inferred
        }
        let columns = grid.columns.count - 1
        let selected = lines.filter { bounds.contains($0.bounds.center) }
        let n = grid.rows.count - 1
        guard selected.count >= n, selected.count <= 8192 else { return nil }
        var bands = [[TextLine]](repeating: [], count: n)
        for line in selected {
            guard let row = grid.rows.lastIndex(where: { $0 <= line.bounds.midY }), row < n else { return nil }
            bands[row].append(line)
        }
        var rows: [PaperTable.Row] = []
        var populated = 0, total = 0, multi = 0
        for (i, band) in bands.enumerated() {
            let rect = CGRect(x: bounds.minX, y: grid.rows[i], width: bounds.width, height: grid.rows[i + 1] - grid.rows[i])
            var cells: [PaperTable.Cell] = []
            var start = 0, filled = 0
            for end in 1...columns where end == columns || grid.dividesRow(at: end, row: i) {
                let left = grid.columns[start], right = grid.columns[end]
                let span = headerSpan(row: i, column: start)
                if span == 0 {
                    cells.append(.init(runs: [], columnSpan: end - start, bounds: nil, rowSpan: 0))
                    start = end
                    continue
                }
                let source = span == 2 ? band + bands[i + 1] : band
                let fragments = source.filter { left <= $0.bounds.midX && $0.bounds.midX < right }
                // Do not assign a line spanning two cells to whichever
                // cell happens to contain its midpoint.
                let cell = CGRect(x: left, y: rect.minY, width: right - left,
                                  height: span == 2 ? grid.rows[i + 2] - rect.minY : rect.height)
                var permitted = cell.insetBy(dx: -2, dy: -2)
                // On compact two-row grids the OCR box can protrude past
                // the outer stroke. Never relax a boundary between cells.
                if n == 2, columns >= 4, grid.verticalRules != nil {
                    if i == 0 { permitted.origin.y -= 1 }
                    permitted.size.height += 1
                }
                guard fragments.allSatisfy({ permitted.contains($0.bounds) }) else { return nil }
                let ordered = tableBaselines(fragments, tolerance: min(3, rect.height * 0.15), bounds: \.bounds)
                    .flatMap { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
                let text = content?.text(ordered, in: cell) ?? ordered.map(\.text).joined(separator: " ")
                let runs: [PaperTable.TextRun] = text.isEmpty ? [] :
                    [.init(text: text, isBold: false, isUnderlined: false)]
                if text.contains(where: { $0.isLetter || $0.isNumber }) { filled += 1 }
                cells.append(.init(runs: runs, columnSpan: end - start, bounds: cell, rowSpan: span))
                start = end
            }
            if filled >= 2 { multi += 1 }
            populated += filled
            total += cells.count
            let header = (i == 0 && !lightText.isEmpty) || (i < 2 && headerGroup != nil)
            let role: PaperTable.Row.Role = cells.count == 1 ? .group : (header ? .header : .data)
            rows.append(.init(cells: cells, role: role, bounds: rect))
        }
        guard multi >= 2, populated * 2 >= total, bands.filter({ !$0.isEmpty }).count * 4 >= n * 3 else { return nil }
        if let legend = ScannedLogicalRows.stackedLegend(rows, bands: bands, grid: grid) { return legend }
        let table = PaperTable(columnCount: columns, rows: rows)
        return content?.verifiedNumbers(table, tight: false) ?? table
    }
}
