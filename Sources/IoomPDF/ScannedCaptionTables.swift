import CoreGraphics
import Foundation

extension ScannedTable {
    /// A table caption can anchor a partial grid when the page has too few
    /// rulings for closed-cell detection. Inspect only rules at its left edge.
    static func captionTables(in image: CGImage, size: CGSize, lines: [TextLine], excluding: [ScannedTable],
                              fallback: URL? = nil, session: TesseractSession? = nil) -> [ScannedTable] {
        guard lines.count >= 4 else { return [] }
        let captions = lines.lazy.filter { line in
            // A tiny speck at the left margin can attach to a caption label.
            if let c = line.text.first, "‘'“\"".contains(c) {
                return PageLayout.captionKind(String(line.text.dropFirst())) == .table
            }
            return PageLayout.captionKind(line.text) == .table
        }.prefix(6)
        guard !captions.isEmpty, image.bitsPerComponent == 8, image.bitsPerPixel == 8, image.bytesPerRow >= image.width,
              size.width > 0, size.height > 0, let data = image.dataProvider?.data,
              CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let bytes = CFDataGetBytePtr(data) else { return [] }
        defer { withExtendedLifetime(data) {} }
        let scan = CaptionScan(image: image, bytes: bytes, sx: CGFloat(image.width) / size.width,
                               sy: CGFloat(image.height) / size.height)
        guard (0.5...12).contains(scan.sx), (0.5...12).contains(scan.sy) else { return [] }
        var found: [ScannedTable] = []
        let page = CGRect(origin: .zero, size: size)
        for caption in captions where page.contains(caption.bounds) {
            let rules = scan.horizontalRules(near: caption.bounds)
            for i in rules.indices {
                let rule = rules[i]
                guard rule.height <= 3,
                      let region = scan.region(at: i, rules: rules, caption: caption.bounds),
                      !excluding.contains(where: { $0.bounds.intersects(region.bounds) }),
                      !found.contains(where: { $0.bounds.intersects(region.bounds) }),
                      var table = region.table(lines) else { continue }
                if let fallback, found.isEmpty, let inferred = table.inferred {
                    table.inferred = scan.refine(inferred, size: size, executable: fallback, session: session)
                }
                found.append(table)
                break
            }
        }
        if let fallback, !found.isEmpty {
            ScanTextFallback.recoverColumn(in: &found, image: image, size: size, executable: fallback, session: session)
        }
        return found
    }
}

private struct CaptionScan {
    let image: CGImage
    let bytes: UnsafePointer<UInt8>
    let sx, sy: CGFloat

    func horizontalRules(near caption: CGRect) -> [CGRect] {
        let x = Int((caption.minX + 6) * sx)
        guard x >= 0, x < image.width else { return [] }
        let start = max(0, Int((caption.minY - 340) * sy))
        let end = min(image.height, Int((caption.maxY + 340) * sy))
        guard start < end else { return [] }
        var rules: [CGRect] = []
        for y in start..<end {
            let row = bytes.advanced(by: y * image.bytesPerRow)
            guard row[x] < 195 else { continue }
            var left = x, right = x + 1
            while left > 0 && row[left - 1] < 195 { left -= 1 }
            guard abs(CGFloat(left) / sx - caption.minX) < 5 else { continue }
            while right < image.width && row[right] < 195 { right += 1 }
            guard CGFloat(right - left) >= 80 * sx else { continue }
            let run = CGRect(x: CGFloat(left) / sx, y: CGFloat(y) / sy,
                             width: CGFloat(right - left) / sx, height: 1 / sy)
            if let last = rules.last, run.minY - last.maxY < 0.2, abs(last.maxX - run.maxX) < 2 {
                rules[rules.count - 1] = last.union(run)
            } else {
                guard rules.count < 32 else { return [] }
                rules.append(run)
            }
        }
        return rules
    }

    func region(at i: Int, rules: [CGRect], caption: CGRect) -> CaptionRegion? {
        let rule = rules[i]
        func near(_ rect: CGRect) -> Bool {
            let gap = max(rect.minY - caption.maxY, caption.minY - rect.maxY)
            return gap >= 0 && gap <= max(36, min(52, caption.height * 5))
        }
        // Dark header with white lettering: the two uninterrupted edges
        // enclose the lettering. Match both to a separate bottom rule.
        if i >= 2 {
            let upper = rules[i - 2], lower = rules[i - 1]
            let header = upper.union(lower)
            if upper.height >= 2, lower.height >= 2, (9...32).contains(header.height),
               rule.minY - header.maxY >= 28,
               abs(upper.maxX - rule.maxX) <= 2, abs(lower.maxX - rule.maxX) <= 2,
               near(header.union(rule)), darkBackground(header) {
                return CaptionRegion(bounds: header.union(rule), dividers: [], split: header.maxY, tail: nil)
            }
        }
        // An interior rule must extend through the body. Its endpoints
        // supply the missing outer frame, even with just one horizontal.
        let y = Int(rule.midY * sy)
        let lo = max(0, Int((rule.minX + 12) * sx))
        let hi = min(image.width, Int((rule.maxX - 12) * sx))
        guard lo < hi, y < image.height, y >= 0 else { return nil }
        var columns: [CGRect] = []
        for x in lo..<hi where bytes[y * image.bytesPerRow + x] < 205 {
            var top = y, bottom = y + 1
            while bottom < image.height && bytes[bottom * image.bytesPerRow + x] < 205 { bottom += 1 }
            guard CGFloat(bottom - y) >= 32 * sy else { continue }
            while top > 0 && bytes[(top - 1) * image.bytesPerRow + x] < 205 { top -= 1 }
            let run = CGRect(x: CGFloat(x) / sx, y: CGFloat(top) / sy,
                             width: 1 / sx, height: CGFloat(bottom - top) / sy)
            if let prior = columns.last, run.minX - prior.maxX < 0.2 {
                // Reject wide shaded areas before walking every column.
                guard run.maxX - prior.minX <= 3 else { return nil }
                columns[columns.count - 1] = prior.union(run)
            } else {
                guard columns.count < 2 else { return nil }
                columns.append(run)
            }
        }
        guard let first = columns.first, columns.allSatisfy({
            $0.width <= 3 && abs($0.minY - first.minY) < 2 && abs($0.maxY - first.maxY) < 2
        }) else { return nil }
        let frame = rule.union(first)
        guard near(frame), rule.midY - frame.minY < 40 else { return nil }
        let tail = rules.dropFirst(i + 1).last {
            abs($0.maxX - frame.maxX) <= 2 && (8...30).contains(frame.maxY - $0.midY)
        }
        return CaptionRegion(bounds: frame, dividers: columns.map(\.midX),
                             split: rule.midY - frame.minY > 6 ? rule.midY : nil, tail: tail?.midY)
    }

    private func darkBackground(_ rect: CGRect) -> Bool {
        let left = max(0, Int(rect.minX * sx)), right = min(image.width, Int(rect.maxX * sx))
        let top = max(0, Int(rect.minY * sy)), bottom = min(image.height, Int(rect.maxY * sy))
        var dark = 0, count = 0
        for y in stride(from: top, to: bottom, by: 2) {
            let row = bytes.advanced(by: y * image.bytesPerRow)
            for x in stride(from: left, to: right, by: 2) {
                if row[x] < 160 { dark += 1 }
                count += 1
            }
        }
        return dark * 4 >= count * 3 && count - dark >= 4
    }

    /// Retry only a strongly evidenced anomaly, never the whole table.
    /// The original OCR survives unless the crop confirms a replacement.
    func refine(_ table: PaperTable, size: CGSize, executable: URL, session: TesseractSession?) -> PaperTable {
        var rows = table.rows
        func replace(_ i: Int, _ j: Int, with text: String) {
            let row = rows[i], cell = row.cells[j]
            let run = PaperTable.TextRun(text: text, isBold: false, isUnderlined: false)
            var cells = row.cells
            cells[j] = .init(runs: [run], columnSpan: cell.columnSpan, bounds: cell.bounds)
            rows[i] = .init(cells: cells, role: row.role, bounds: row.bounds)
        }
        if rows[0].cells.count == 1, rows[0].cells[0].runs.isEmpty,
           let text = readHeader(rows[0].bounds, executable: executable, session: session) {
            replace(0, 0, with: text)
        }
        let body = rows.indices.dropFirst()
        for j in 0..<table.columnCount {
            let values = body.map { rows[$0].cells[j].text }
            let numeric = values.count >= 6 && values.filter(ScanBand.number).count == values.count - 1
            var retry = body.filter {
                let text = rows[$0].cells[j].text
                if numeric { return !ScanBand.number(text) && !text.isEmpty && text.count <= 8 }
                return text.hasPrefix("_") || text.hasSuffix(",")
            }
            if j == 0, rows[0].cells.count == table.columnCount, values.allSatisfy(\.isEmpty),
               (1...3).contains(rows[0].cells[0].text.count), rows[0].cells[0].text.last?.isLetter == true {
                retry = [0]
            }
            guard (1...3).contains(retry.count) else { continue }
            let area = retry.compactMap { rows[$0].cells[j].bounds }.reduce(CGRect.null) { $0.union($1) }
            guard area.width > 4, area.height > 4 else { continue }
            let crop = area.insetBy(dx: 1.5, dy: 1.5).applying(CGAffineTransform(scaleX: sx, y: sy)).integral
            guard crop.width * crop.height <= 100_000,
                  let lines = try? ScanTextFallback.read(image, size: size, executable: executable,
                                                         tablePixels: crop, session: session) else { break }
            for i in retry {
                let cell = rows[i].cells[j]
                let words = lines.filter { cell.bounds?.contains($0.bounds.center) == true }
                guard words.count == 1, let text = words.first?.text else { continue }
                if numeric {
                    guard text.allSatisfy(\.isNumber) else { continue }
                } else {
                    guard text == cell.text.trimmingCharacters(in: CharacterSet(charactersIn: "_,")) ||
                          (i == 0 && text == cell.text + ".") else { continue }
                }
                replace(i, j, with: text)
            }
            break
        }
        return PaperTable(columnCount: table.columnCount, rows: rows)
    }

    private func readHeader(_ rect: CGRect, executable: URL, session: TesseractSession?) -> String? {
        let crop = rect.insetBy(dx: 1, dy: 1).applying(CGAffineTransform(scaleX: sx, y: sy)).integral
        let width = Int(crop.width), height = Int(crop.height)
        guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(crop),
              width * height <= 250_000, let buffer = CGContext(data: nil, width: width, height: height,
              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let raw = buffer.data else { return nil }
        for y in 0..<height {
            let input = bytes.advanced(by: (Int(crop.minY) + y) * image.bytesPerRow + Int(crop.minX))
            let output = raw.advanced(by: y * buffer.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width { output[x] = UInt8(clamping: (255 - Int(input[x])) * 2) }
        }
        guard let inverted = buffer.makeImage(),
              let words = try? ScanTextFallback.read(inverted, size: rect.size, executable: executable,
                  tablePixels: CGRect(origin: .zero, size: crop.size), session: session),
              !words.isEmpty else { return nil }
        return words.map(\.text).joined(separator: " ")
    }
}

private struct CaptionRegion {
    let bounds: CGRect
    let dividers: [CGFloat]
    let split: CGFloat?
    let tail: CGFloat?

    func table(_ lines: [TextLine]) -> ScannedTable? {
        let selected = lines.filter { bounds.contains($0.bounds.center) }
        guard (3...1024).contains(selected.count) else { return nil }
        let bands = tableBaselines(selected, tolerance: 3.5, bounds: \.bounds).map(ScanBand.init)
        let reverseHeader = dividers.isEmpty
        let body = bands.filter { $0.center >= (split ?? bands[0].bounds.maxY) }
        guard (3...64).contains(body.count) else { return nil }
        var xs = [bounds.minX] + dividers
        if dividers.count < 2 {
            // A real gutter must remain clear even on the longest record.
            let start = xs.last!
            let words = (reverseHeader ? body : bands).flatMap(\.words).filter { $0.bounds.midX > start }
            let boxes = words.map(\.bounds).sorted { $0.minX < $1.minX }
            var edge = start, gap: CGFloat = 0, cut: CGFloat = 0
            for box in boxes {
                if edge > start, box.minX - edge > gap {
                    gap = box.minX - edge
                    cut = (box.minX + edge) / 2
                }
                edge = max(edge, box.maxX)
            }
            guard gap >= 5, cut - start >= 16, bounds.maxX - cut >= 16 else { return nil }
            xs.append(cut)
        }
        xs.append(bounds.maxX)
        let right = xs[xs.count - 2]
        let anchors = body.compactMap { band -> CGRect? in
            let words = band.words.filter { $0.bounds.midX > right }
            return words.isEmpty ? nil : words.reduce(CGRect.null) { $0.union($1.bounds) }
        }
        guard anchors.count >= 3,
              [\CGRect.minX, \CGRect.midX, \CGRect.maxX].contains(where: { edge in
                  let positions = anchors.map { $0[keyPath: edge] }.sorted()
                  let middle = positions[positions.count / 2]
                  return positions.filter { abs($0 - middle) < 4 }.count * 4 >= positions.count * 3
              }) else { return nil }
        var ys = [bounds.minY, split ?? (bands[0].bounds.maxY + anchors[0].minY) / 2]
        for (previous, next) in zip(anchors, anchors.dropFirst()) {
            let above = body.last { $0.center < next.midY - 3.5 }?.bounds.maxY ?? previous.maxY
            ys.append((above + next.minY) / 2)
        }
        if let tail, abs(ys.last! - tail) <= 4 { ys[ys.count - 1] = tail }
        ys.append(bounds.maxY)
        guard zip(ys, ys.dropFirst()).allSatisfy({ (6...60).contains($1 - $0) }) else { return nil }
        let partial = PDFGridRules.Line(position: right, span: ys[1]...bounds.maxY)
        let grid = TableGrid(columns: xs, rows: ys, verticalRules: reverseHeader ? [partial] : nil)
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        guard let inferred = table.recognize(bands.flatMap(\.words)) else { return nil }
        var rows = inferred.rows
        let records = rows.dropFirst()
        guard records.allSatisfy({
            $0.cells.count == inferred.columnCount && $0.cells.suffix(2).allSatisfy { !$0.runs.isEmpty }
        }) else { return nil }
        if reverseHeader {
            guard anchors.count == body.count else { return nil }
        } else {
            guard rows[0].cells.suffix(2).allSatisfy({ !$0.runs.isEmpty }),
                  records.filter({ ScanBand.number($0.cells.last!.text) }).count * 4 >= records.count * 3 else { return nil }
        }
        rows[0] = .init(cells: rows[0].cells, role: .header, bounds: rows[0].bounds)
        if let tail, let last = rows.last, last.bounds.minY == tail, last.cells[0].runs.isEmpty {
            rows[rows.count - 1] = .init(cells: last.cells, role: .group, bounds: last.bounds)
        }
        table.inferred = .init(columnCount: xs.count - 1, rows: rows)
        return table
    }
}
