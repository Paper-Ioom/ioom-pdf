import CoreGraphics
import Foundation

/// Tables drawn with printable '+', '-' and '|' characters often have
/// unequal rule lengths because the document uses proportional type.
enum ScannedTextGrid {
    static func detect(in image: CGImage, size: CGSize, lines: [TextLine],
                       excluding: [ScannedTable], fallback: URL? = nil, session: TesseractSession? = nil) -> ScannedTable? {
        guard (5...2048).contains(lines.count),
              lines.lazy.filter({ $0.text.utf8.contains(43) }).prefix(2).count == 2,
              lines.lazy.filter({ $0.text.utf8.contains(124) }).prefix(2).count == 2,
              image.bitsPerPixel == 8, image.bitsPerComponent == 8, image.bytesPerRow >= image.width else { return nil }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        guard (1...8).contains(sx), (1...8).contains(sy) else { return nil }
        let plus = lines.filter { $0.text.utf8.contains(43) }
        guard plus.count <= 128 else { return nil }
        guard plus.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 512 else { return nil }
        let markers = ScanBand(plus).words.filter { $0.text.first == "+" }
        let anchors = tableBaselines(markers, tolerance: 3, bounds: \.bounds).map(ScanBand.init)
            .filter { $0.words.count >= 2 && $0.words[1].bounds.minX - $0.words[0].bounds.minX >= 15 }
        guard let top = anchors.first, let bottom = anchors.last, bottom.center - top.center > 48,
              CGRect(origin: .zero, size: size).contains(top.bounds.union(bottom.bounds)),
              bottom.center - top.center < 800,
              abs(top.words[0].bounds.minX - bottom.words[0].bounds.minX) < 4,
              abs(top.words[1].bounds.minX - bottom.words[1].bounds.minX) < 4,
              let data = image.dataProvider?.data, CFDataGetLength(data) / image.bytesPerRow >= image.height,
              let ptr = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let left = top.words[0].bounds.minX, join = top.words[1].bounds.minX
        let floorY = max(0, Int((top.center - 6) * sy))
        let ceilY = min(image.height, Int((bottom.center + 6) * sy))
        let start = max(0, Int((left - 1) * sx))
        let limit = min(image.width, start + Int(550 * sx))
        guard floorY < ceilY, limit - start >= Int(60 * sx) else { return nil }
        // Trace the dash pattern from the left corners. A header can have
        // a double line and OCR can omit its '+' signs entirely.
        var rules: [CGRect] = []
        for y in floorY..<ceilY {
            let row = ptr.advanced(by: y * image.bytesPerRow)
            var x = start, last = start, ink = 0, dashes = 0
            let gap = Int(sx * 4.5)
            while x < limit && x - last <= gap {
                if row[x] >= 175 { x += 1; continue }
                let a = x
                while x < limit && row[x] < 175 { x += 1 }
                let width = x - a
                if width > Int(14 * sx) { dashes = 0; break }
                if width >= Int(1.5 * sx) { dashes += 1 }
                ink += width
                last = x
            }
            guard dashes >= 10, last - start >= Int(60 * sx), ink * 2 > last - start else { continue }
            let segment = CGRect(x: left, y: CGFloat(y) / sy, width: CGFloat(last) / sx - left, height: 1 / sy)
            if let old = rules.last, segment.minY - old.maxY < 3 {
                rules[rules.count - 1] = old.union(segment)
            } else { rules.append(segment) }
        }
        guard (3...64).contains(rules.count), let first = rules.first, let last = rules.last,
              abs(first.midY - top.center) < 5, abs(last.midY - bottom.center) < 5,
              first.maxX - join > 20, rules.allSatisfy({ $0.height <= 5 && abs($0.maxX - first.maxX) < 8 }),
              zip(rules, rules.dropFirst()).allSatisfy({ $1.midY - $0.midY >= 14 }) else { return nil }
        let frame = rules.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -1, dy: -3)
            .intersection(CGRect(origin: .zero, size: size))
        guard frame.isFiniteRegion, !excluding.contains(where: { $0.bounds.intersects(frame) }) else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard local.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 2048 else { return nil }
        let words = ScanBand(local).words
        let bands = tableBaselines(words, tolerance: 4, bounds: \.bounds).map(ScanBand.init)
        // Bars are separate glyphs on each baseline. Search locally because
        // font advances can move the same column by several points.
        func rail(_ band: ScanBand, from: CGFloat, to: CGFloat) -> CGFloat? {
            guard (0...size.height).contains(band.center), from.isFinite, to.isFinite else { return nil }
            let y = Int(band.center * sy)
            let r = max(2, Int(4.25 * sy)), d = max(1, Int(sx * 0.85))
            guard y >= r, y + r < image.height else { return nil }
            let a = max(d, Int(from * sx)), b = min(image.width - d, Int(to * sx))
            guard a < b else { return nil }
            var best: Int?, score = 0
            for x in a..<b {
                var hits = 0
                for j in (y - r)..<(y + r) {
                    let p = ptr.advanced(by: j * image.bytesPerRow + x)
                    if p[0] < 180 && p[-d] > 190 && p[d] > 190 { hits += 1 }
                }
                if hits * 4 >= 6 * r && hits > score { score = hits; best = x }
            }
            return best.map { CGFloat($0) / sx }
        }
        // A bar can fuse both fields into one unsegmentable token. Allow
        // one small crop per page, separating the observed ink at the bar.
        var retried = false
        func reread(_ box: CGRect, cut: CGFloat) -> [[String]]? {
            guard let fallback, !retried, frame.contains(box), box.width < 90, box.height < 24 else { return nil }
            let y = max(0, Int((box.minY - 1.5) * sy))
            let h = min(image.height - y, Int((box.height + 3) * sy))
            let a = max(0, Int(box.minX * sx)), b = min(image.width, Int(ceil(box.maxX * sx)))
            let divider = Int((cut * sx).rounded())
            let skip = max(1, Int(sx * 0.45))
            let pad = Int(6 * sx)
            let w = b - a + 4 * pad
            guard h > 0, a < divider - skip, b > divider + skip + 1,
                  let ctx = CGContext(data: nil, width: w, height: h + 2 * pad, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                  let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            pixels.initialize(repeating: 255, count: ctx.bytesPerRow * ctx.height)
            for i in 0..<h {
                let row = ptr.advanced(by: (y + i) * image.bytesPerRow)
                let out = pixels.advanced(by: (i + pad) * ctx.bytesPerRow)
                for x in a..<(divider - skip) { out[x - a + pad] = row[x] }
                for x in (divider + skip + 1)..<b { out[x - a + 3 * pad] = row[x] }
            }
            retried = true
            let points = CGSize(width: CGFloat(w) / sx, height: CGFloat(ctx.height) / sy)
            guard let image = ctx.makeImage(), let read = try? ScanTextFallback.read(
                image, size: points, executable: fallback, dense: true, session: session) else { return nil }
            let words = ScanBand(read).words
            guard words.count == 2, words[0].bounds.maxX < CGFloat(divider - a + 2 * pad) / sx,
                  words[1].bounds.minX > CGFloat(divider - a + 2 * pad) / sx else { return nil }
            return [[words[0].text], [words[1].text]]
        }
        var rows: [PaperTable.Row] = []
        var ys = [frame.minY]
        for index in 1..<rules.count {
            let range = (rules[index - 1].midY + 6)...(rules[index].midY - 6)
            let body = bands.filter { range.contains($0.center) }
            guard !body.isEmpty, body.count <= 64 else { return nil }
            var current = [[String](), [String]()]
            var area = CGRect.null
            func append(_ end: CGFloat) {
                let edges = [frame.minX, join, frame.maxX]
                let cells = current.enumerated().map { i, field -> PaperTable.Cell in
                    let text = field.joined(separator: " ")
                    let runs: [PaperTable.TextRun] = text.isEmpty ? [] :
                        [.init(text: text, isBold: false, isUnderlined: false)]
                    let rect = CGRect(x: edges[i], y: ys.last!, width: edges[i + 1] - edges[i], height: end - ys.last!)
                    return .init(runs: runs, columnSpan: 1, bounds: rect)
                }
                rows.append(.init(cells: cells, role: index == 1 ? .header : .data, bounds: area))
                ys.append(end)
                area = .null
                current = [[], []]
            }
            for band in body {
                guard let startX = rail(band, from: left - 1, to: left + 5),
                      let cut = rail(band, from: join - 6, to: join + 3) else { return nil }
                var pair = [[String](), [String]()]
                var key = false
                for word in band.words {
                    var text = word.text
                    let box = word.bounds
                    if abs(box.minX - startX) < 2 && text.first == "|" { text.removeFirst() }
                    if box.maxX < startX + 2 { continue }
                    if text == "|", box.minX > max(cut + 6, frame.maxX - 30),
                       rail(band, from: box.minX - 1, to: box.maxX + 1) != nil { continue }
                    if text.isEmpty { continue }
                    let isLeft = box.minX < cut - 2
                    if isLeft { key = true }
                    if isLeft && box.maxX > cut + 2 {
                        // Never guess a split in a fused word without a printed separator.
                        if let separator = text.firstIndex(of: "|") {
                            pair[0].append(String(text[..<separator]))
                            pair[1].append(String(text[text.index(after: separator)...]))
                        } else if let separator = text.firstIndex(of: "\\"),
                                  separator > text.startIndex, text[..<separator].allSatisfy(\.isNumber) {
                            pair[0].append(String(text[..<separator]))
                            pair[1].append(String(text[text.index(after: separator)...]))
                        } else {
                            guard let restored = reread(box, cut: cut) else { return nil }
                            pair[0] += restored[0]
                            pair[1] += restored[1]
                        }
                        continue
                    }
                    if !isLeft, abs(box.minX - cut) < 1.5,
                       text.first == "|" || (text.first == "[" && !text.contains("]") && !key && !area.isNull) {
                        text.removeFirst()
                    }
                    if isLeft && abs(box.maxX - cut) < 2 && text.last == "|" { text.removeLast() }
                    if !text.isEmpty { pair[isLeft ? 0 : 1].append(text) }
                }
                if key && !area.isNull {
                    guard rules.count == 3, index == 2 else { return nil }
                    append((area.maxY + band.bounds.minY) / 2)
                }
                if area.isNull && !key { return nil }
                area = area.union(band.bounds)
                current[0] += pair[0]
                current[1] += pair[1]
            }
            append(index == rules.count - 1 ? frame.maxY : rules[index].midY)
        }
        guard rows.count >= 4, zip(ys, ys.dropFirst()).allSatisfy({ $0 < $1 }),
              rows[0].cells.allSatisfy({ !$0.text.isEmpty }),
              rows.filter({ $0.cells.allSatisfy { !$0.text.isEmpty } }).count * 4 >= rows.count * 3 else { return nil }
        let grid = TableGrid(columns: [frame.minX, join, frame.maxX], rows: ys, verticalRules: nil)
        var table = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        table.inferred = .init(columnCount: 2, rows: rows)
        return table
    }
}
