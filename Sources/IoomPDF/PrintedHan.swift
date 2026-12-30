import Accelerate
import CoreText
import Foundation
import NaturalLanguage

/// Local fallback for short printed Han labels when only English OCR is available.
/// The atlas contains font outlines from this Mac, never page or reference text.
struct PrintedHan {
    private static let side = 12
    private static let length = side * side

    struct Symbol {
        let values: [Float]
        let complex: Bool
    }

    struct Match {
        let char: Character
        let alternatives: [Character]
        let score, margin: Float
    }

    static func segment(bytes: UnsafePointer<UInt8>, stride: Int, x areaX: Range<Int>, y areaY: Range<Int>) -> [Symbol] {
        guard areaX.count >= 18, areaY.count >= 18 else { return [] }
        // A cell boundary may include half a rule plus its antialiasing.
        let dx = min(5, areaX.count / 10), dy = min(5, areaY.count / 10)
        let x = (areaX.lowerBound + dx)..<(areaX.upperBound - dx)
        let y = (areaY.lowerBound + dy)..<(areaY.upperBound - dy)
        var columns = [Int](repeating: 0, count: x.count)
        var rows = [Int](repeating: 0, count: y.count)
        for v in y {
            let row = bytes.advanced(by: v * stride + x.lowerBound)
            for u in columns.indices where row[u] < 176 {
                columns[u] += 1
                rows[v - y.lowerBound] += 1
            }
        }
        guard let l = columns.firstIndex(where: { $0 > 0 }), let r = columns.lastIndex(where: { $0 > 0 }),
              let top = rows.firstIndex(where: { $0 > 0 }), let bottom = rows.lastIndex(where: { $0 > 0 })
        else { return [] }
        // A character may have several detached radicals. Select valleys
        // near the estimated pitch rather than splitting at every gap.
        let h = bottom - top + 1, w = r - l + 1
        // Wrapped labels have two or more comparable bands with whitespace
        // between them. Reproject each band independently (centering varies).
        if h >= 30 {
            var bands: [Range<Int>] = []
            var start = top, last = top
            for i in top...bottom where rows[i] > 0 {
                if i - last > max(5, h / 10) {
                    bands.append(start..<(last + 1))
                    start = i
                }
                last = i
            }
            bands.append(start..<(last + 1))
            if (2...4).contains(bands.count), let minH = bands.map(\.count).min(), minH >= 13,
               bands.allSatisfy({ $0.count * 4 <= minH * 5 }) {
                var result: [Symbol] = []
                for band in bands {
                    let ys = (band.lowerBound + y.lowerBound)..<(band.upperBound + y.lowerBound)
                    let projection = x.map { u in ys.reduce(0) { $0 + (bytes[$1 * stride + u] < 176 ? 1 : 0) } }
                    guard let left = projection.firstIndex(where: { $0 > 0 }),
                          let right = projection.lastIndex(where: { $0 > 0 }) else { return [] }
                    let group = line(bytes, stride, x.lowerBound, ys, projection, left, right)
                    guard !group.isEmpty, result.count + group.count <= 28 else { return [] }
                    result += group
                }
                return result
            }
        }
        if h > w * 3 / 2 {
            // A vertical label retains upright glyphs, only the cutting
            // axis changes. Verify the shape of every resulting interval.
            guard let cuts = cuts(rows, top, bottom, pitch: w) else { return [] }
            var result: [Symbol] = []
            for (a, b) in zip(cuts, cuts.dropFirst()) {
                let ys = (a + y.lowerBound)..<(b + y.lowerBound)
                guard let item = symbol(bytes, stride, x.lowerBound + l, w, ys) else { return [] }
                result.append(item)
            }
            return result
        }
        let ys = (y.lowerBound + top)..<(y.lowerBound + bottom + 1)
        return line(bytes, stride, x.lowerBound, ys, columns, l, r)
    }

    private static func cuts(_ projection: [Int], _ l: Int, _ r: Int, pitch h: Int) -> [Int]? {
        let w = r - l + 1
        guard (13...150).contains(h), w * 4 >= h * 3 else { return nil }
        let count = max(1, Int((Double(w) / (Double(h) * 1.05)).rounded()))
        guard count <= 28, w * 5 >= 4 * h * count, w * 5 <= 7 * h * count else { return nil }
        let pitch = Double(w) / Double(count)
        var cuts = [l]
        for i in 1..<count {
            let mid = l + Int((Double(i) * pitch).rounded())
            let radius = max(2, h / 6)
            guard let best = (max(l, mid - radius)...min(r, mid + radius)).min(by: {
                projection[$0] * h + abs($0 - mid) < projection[$1] * h + abs($1 - mid)
            }), projection[best] <= h / 10 else { return nil }
            cuts.append(best)
        }
        cuts.append(r + 1)
        return cuts
    }

    private static func line(_ bytes: UnsafePointer<UInt8>, _ stride: Int, _ x: Int, _ ys: Range<Int>,
                             _ projection: [Int], _ l: Int, _ r: Int) -> [Symbol] {
        guard let cuts = cuts(projection, l, r, pitch: ys.count) else { return [] }
        var symbols: [Symbol] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            guard let item = symbol(bytes, stride, x + a, b - a, ys) else { return [] }
            symbols.append(item)
        }
        return symbols
    }

    private static func symbol(_ bytes: UnsafePointer<UInt8>, _ stride: Int, _ x: Int, _ w: Int,
                               _ ys: Range<Int>) -> Symbol? {
        guard let values = feature(bytes, stride, x, ys.lowerBound, w, ys.count) else { return nil }
        for u in x..<(x + w) {
            var runs = 0, dark = false
            for v in ys {
                let ink = bytes[v * stride + u] < 176
                if ink && !dark { runs += 1 }
                dark = ink
            }
            if runs >= 5 { return Symbol(values: values, complex: true) }
        }
        return Symbol(values: values, complex: false)
    }

    /// Project the ink to a small grid with subpixel weights. Mean removal
    /// and unit length make correlation insensitive to contrast and weight.
    private static func feature(_ bytes: UnsafePointer<UInt8>, _ stride: Int, _ x: Int, _ y: Int,
                                _ width: Int, _ height: Int) -> [Float]? {
        var left = width, right = -1, top = height, bottom = -1
        for v in 0..<height {
            let row = bytes.advanced(by: (y + v) * stride + x)
            for u in 0..<width where row[u] < 176 {
                left = min(left, u)
                right = max(right, u)
                top = min(top, v)
                bottom = v
            }
        }
        guard right > left, bottom > top else { return nil }
        let sx = Float(side - 1) / Float(right - left + 1)
        let sy = Float(side - 1) / Float(bottom - top + 1)
        var f = [Float](repeating: 0, count: length)
        for v in top...bottom {
            let row = bytes.advanced(by: (y + v) * stride + x)
            let py = (Float(v - top) + 0.5) * sy
            let dy = py - Float(Int(py))
            for u in left...right where row[u] < 240 {
                let px = (Float(u - left) + 0.5) * sx
                let dx = px - Float(Int(px))
                let i = Int(py) * side + Int(px)
                let ink = Float(255 - row[u])
                let a = ink * (1 - dy), b = ink * dy
                f[i] += a * (1 - dx)
                f[i + 1] += a * dx
                f[i + side] += b * (1 - dx)
                f[i + side + 1] += b * dx
            }
        }
        let mean = f.reduce(0, +) / Float(length)
        var sum: Float = 0
        for i in f.indices {
            f[i] -= mean
            sum += f[i] * f[i]
        }
        guard sum > 0 else { return nil }
        let inverse = 1 / sum.squareRoot()
        for i in f.indices { f[i] *= inverse }
        return f
    }

    private struct Atlas {
        var characters: [Character] = []
        var features: [Float] = []
    }

    private static func render(_ chars: [UniChar], fontName: String) -> Atlas {
        var result = Atlas()
        let size = 32, step = 40, across = 64
        let font = CTFontCreateWithName(fontName as CFString, CGFloat(size), nil)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard !chars.isEmpty else { return result }
        CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count)
        let width = across * step, height = 8 * step
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let ptr = context.data?.assumingMemoryBound(to: UInt8.self) else { return result }
        let batch = across * 8
        let points = (0..<batch).map { CGPoint(x: $0 % across * step + 4, y: height - ($0 / across * step + 32)) }
        result.features.reserveCapacity(chars.count * length)
        for base in stride(from: 0, to: chars.count, by: batch) {
            let n = min(batch, chars.count - base)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(gray: 0, alpha: 1)
            glyphs.withUnsafeBufferPointer {
                CTFontDrawGlyphs(font, $0.baseAddress!.advanced(by: base), points, n, context)
            }
            for j in 0..<n where glyphs[base + j] != 0 {
                if let f = feature(ptr, width, j % across * step, j / across * step, step, step),
                   let scalar = UnicodeScalar(chars[base + j]) {
                    result.characters.append(Character(scalar))
                    result.features.append(contentsOf: f)
                }
            }
        }
        return result
    }

    // GB 2312 level one, augmented by traditional variants. Conversion
    // expands the search alphabet only. Output always follows the pixels.
    private static let atlas: Atlas = {
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        var chars: [UniChar] = []
        for hi in 0xb0...0xd7 {
            let buffer = (0xa1...0xfe).flatMap { [UInt8(hi), UInt8($0)] }
            if let string = String(bytes: buffer, encoding: encoding) {
                chars.append(contentsOf: string.utf16.filter { (0x4e00...0x9fff).contains($0) })
            }
        }

        var all = Set(chars)
        let string = String(decoding: chars, as: UTF16.self)
        if let traditional = string.applyingTransform(StringTransform("Hans-Hant"), reverse: false) {
            for unit in traditional.utf16 where (0x4e00...0x9fff).contains(unit) && all.insert(unit).inserted {
                chars.append(unit)
            }
        }
        return render(chars, fontName: "PingFangSC-Regular")
    }()

    private func identify(_ symbols: [Symbol]) -> [Match] {
        guard !symbols.isEmpty else { return [] }
        // Keep the reusable index small. Rasterize the second typeface
        // only for the nearest candidates, shared across all cells on a page.
        let atlas = Self.atlas
        let count = atlas.characters.count
        guard count > 1 else { return [] }
        var shortlists: [[(Character, Float)]] = []
        for base in stride(from: 0, to: symbols.count, by: 32) {
            let end = min(base + 32, symbols.count)
            let input = symbols[base..<end].flatMap(\.values)
            var scores = [Float](repeating: 0, count: count * (end - base))
            var transposed = [Float](repeating: 0, count: input.count)
            vDSP_mtrans(input, 1, &transposed, 1, vDSP_Length(Self.length), vDSP_Length(end - base))
            vDSP_mmul(atlas.features, 1, transposed, 1, &scores, 1, vDSP_Length(count), vDSP_Length(end - base), vDSP_Length(Self.length))
            for i in 0..<(end - base) {
                var best: [(Character, Float)] = []
                for j in 0..<count {
                    let score = scores[j * (end - base) + i]
                    if best.count == 8 && score < best[7].1 { continue }
                    if best.count == 8 { best.removeLast() }
                    let pos = best.firstIndex { $0.1 < score } ?? best.count
                    best.insert((atlas.characters[j], score), at: pos)
                }
                shortlists.append(best)
            }
        }
        let needed = Set(shortlists.flatMap { $0.map { $0.0.utf16.first! } })
        let alt = Self.render(needed.sorted(), fontName: "STSongti-SC-Regular")
        let positions = Dictionary(uniqueKeysWithValues: alt.characters.enumerated().map { ($1, $0 * Self.length) })
        var matches: [Match] = []
        for (symbol, best) in zip(symbols, shortlists) {
            var ranked: [(Character, Float)] = []
            for (c, score) in best {
                var other = score
                if let offset = positions[c] {
                    alt.features.withUnsafeBufferPointer {
                        vDSP_dotpr(symbol.values, 1, $0.baseAddress!.advanced(by: offset), 1, &other, vDSP_Length(Self.length))
                    }
                }
                let value = max(score, other) * 0.73 + min(score, other) * 0.27
                ranked.append((c, value))
            }
            ranked.sort { $0.1 > $1.1 }
            let (first, score) = ranked[0]
            let alternatives = ranked.dropFirst().prefix(3).filter { $0.1 >= score - 0.065 }.map { $0.0 }
            matches.append(Match(char: first, alternatives: alternatives, score: score, margin: score - ranked[1].1))
        }
        return matches
    }

    /// Break close visual ties only. A word boundary cannot introduce a
    /// character outside the optical shortlist or change the string length.
    private func resolve(_ matches: ArraySlice<Match>, tokenizer: NLTokenizer) -> String {
        var chars = matches.map(\.char)
        guard chars.count >= 2 else { return String(chars) }
        func fragments(_ word: [Character]) -> Int {
            let text = String(word)
            tokenizer.string = text
            return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
        }
        var best = fragments(chars)
        for (i, match) in matches.enumerated() where best > 1 {
            for alternative in match.alternatives {
                let old = chars[i]
                chars[i] = alternative
                let value = fragments(chars)
                if value < best {
                    best = value
                    break
                }
                chars[i] = old
            }
        }
        return String(chars)
    }

    /// Work on final table geometry so new text cannot move the boundaries
    /// that nominated it. Bound both projected pixels and candidates per page.
    func recover(_ visuals: inout [PaperBlock], content: ScannedCellContent) {
        var requests: [(Slot, CGRect)] = []
        for (i, block) in visuals.enumerated() {
            guard block.kind == .table, let table = block.table else { continue }
            for (j, row) in table.rows.enumerated() {
                for (k, cell) in row.cells.enumerated() {
                    guard cell.rowSpan != 0, let bounds = cell.bounds else { continue }
                    let text = cell.text
                    guard text.unicodeScalars.allSatisfy({ $0.isASCII }),
                          !text.contains(where: \.isNumber),
                          text.isEmpty || text.contains(where: \.isLetter) else { continue }
                    requests.append((Slot(table: i, row: j, cell: k), bounds))
                }
            }
        }
        let changes = decode(requests, content: content)
        for i in Set(changes.keys.map(\.table)) {
            guard let table = visuals[i].table else { continue }
            let rows = table.rows.enumerated().map { j, row in
                let cells = row.cells.enumerated().map { k, cell -> PaperTable.Cell in
                    guard let text = changes[Slot(table: i, row: j, cell: k)] else { return cell }
                    let run = PaperTable.TextRun(text: text, isBold: cell.runs.first?.isBold ?? false,
                                                isUnderlined: cell.runs.first?.isUnderlined ?? false)
                    return PaperTable.Cell(runs: [run], columnSpan: cell.columnSpan, bounds: cell.bounds,
                                           rowSpan: cell.rowSpan)
                }
                return PaperTable.Row(cells: cells, role: row.role, bounds: row.bounds)
            }
            visuals[i].replaceTable(PaperTable(columnCount: table.columnCount, rows: rows))
        }
    }

    private struct Slot: Hashable {
        let table, row, cell: Int
    }

    /// If no OCR word survived, use only cells whose ruling was measured
    /// independently of the text. Keep the normal table acceptance checks.
    func ruledLines(_ tables: [ScannedTable], image: CGImage, size: CGSize) -> [TextLine] {
        guard !tables.isEmpty, let content = ScannedCellContent(image: image, size: size) else { return [] }
        var requests: [(Slot, CGRect)] = []
        for (i, table) in tables.prefix(4).enumerated() where table.grid.verticalRules != nil {
            let cells = table.unreadCells(in: image, size: size, lines: [])
            for (j, bounds) in cells.enumerated() { requests.append((Slot(table: i, row: 0, cell: j), bounds)) }
        }
        let changes = decode(requests, content: content)
        let lines = requests.compactMap { slot, box in
            changes[slot].flatMap { TextLine(text: $0, bounds: box.insetBy(dx: 1.5, dy: 1.5)) }
        }
        guard !lines.isEmpty else { return [] }
        let supported = tables.prefix(4).filter { $0.recognize(lines) != nil }
        return lines.filter { line in supported.contains { $0.bounds.contains(line.bounds.center) } }
    }

    private func decode(_ requests: [(Slot, CGRect)], content: ScannedCellContent) -> [Slot: String] {
        var labels: [(Slot, Range<Int>)] = []
        var symbols: [Symbol] = []
        var remaining = 2_500_000
        var complex: [Int: Int] = [:]
        for (slot, bounds) in requests {
            guard symbols.count < 384, remaining > 0 else { break }
            guard let glyphs = content.hanSymbols(in: bounds, budget: &remaining), !glyphs.isEmpty,
                  glyphs.count <= 384 - symbols.count else { continue }
            let start = symbols.count
            symbols += glyphs
            labels.append((slot, start..<symbols.count))
            complex[slot.table, default: 0] += glyphs.filter(\.complex).count
        }
        // Latin prose and numbers seldom have five separated strokes on
        // a vertical scanline. Avoid even initializing the font index there.
        guard complex.values.contains(where: { $0 >= 2 }) else { return [:] }
        let matches = identify(symbols)
        guard matches.count == symbols.count else { return [:] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        var changes: [Slot: String] = [:]
        var support = [Int: Int]()
        for (slot, range) in labels where complex[slot.table, default: 0] >= 2 {
            let word = matches[range]
            let size = Float(range.count)
            guard word.allSatisfy({ $0.score >= 0.71 }),
                  word.reduce(0, { $0 + $1.score }) >= 0.79 * size,
                  word.reduce(0, { $0 + $1.margin }) >= 0.035 * size else { continue }
            if range.count == 1 {
                guard let single = word.first, single.score >= 0.81, single.margin >= 0.045 else { continue }
            }
            changes[slot] = resolve(word, tokenizer: tokenizer)
            support[slot.table, default: 0] += range.count
        }
        return changes.filter { support[$0.key.table, default: 0] >= 3 }
    }
}
