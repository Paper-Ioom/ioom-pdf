import CoreGraphics
import Foundation

/// One page-local view. Defer access to the provider until a cell needs a pixel check.
final class ScannedCellContent {
    private let image: CGImage
    private let scale: CGAffineTransform
    private lazy var data = image.dataProvider?.data

    init?(image: CGImage?, size: CGSize) {
        guard let image, image.bitsPerPixel == 8, image.bitsPerComponent == 8,
              image.bytesPerRow >= image.width, size.width > 0, size.height > 0 else { return nil }
        scale = CGAffineTransform(scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        guard (1...12).contains(scale.a), (1...12).contains(scale.d) else { return nil }
        self.image = image
    }

    static let indicators: Set<String> = ["o", "O", "oO", "Oo", "fe)", "10)", "x", "X", "✗"]

    func indicator(_ token: String, in cell: CGRect) -> String? {
        guard Self.indicators.contains(token), cell.width > 3, cell.height > 3,
              var p = pixels(cell.insetBy(dx: 0.5, dy: 0)) else { return nil }
        // A data row can touch a table rule. Trim only continuous edge rules,
        // since a fixed inset can clip the top of a small ring.
        let threshold: UInt8 = 196
        let edge = p.y.count / 4
        func rule(_ y: Int) -> Bool { p.x.allSatisfy { p[$0, y] < threshold } }
        let top = p.y.prefix(edge).last(where: rule).map { $0 + 1 } ?? p.y.lowerBound
        let bottom = p.y.suffix(edge).first(where: rule) ?? p.y.upperBound
        p.y = top..<bottom
        guard let marks = glyphs(p, threshold: threshold), marks.count == 1, let g = marks.first,
              g.h >= 9, g.w >= 7, g.w * 3 >= 2 * g.h, g.w * 9 <= 10 * g.h else { return nil }
        let middle = (g.h / 3)..<(2 * g.h / 3)
        func ink(_ i: Int, _ j: Int) -> Bool { p[g.x + i, g.y + j] < threshold }
        if token != "x", token != "X", token != "✗" {
            // Two sides, a clear centre and both curved caps.
            guard middle.allSatisfy({ j in
                g.rows[j].count * 4 >= 3 * g.w && (g.w / 3..<2 * g.w / 3).allSatisfy { !ink($0, j) }
            }), [0, g.h - 1].allSatisfy({ j in
                g.rows[j].count * 4 <= 3 * g.w && (ink(g.w / 2, j) || ink(g.w / 2, j == 0 ? 1 : j - 1))
            }) else { return nil }
            return "O"
        }
        // The handwritten cross has two separated arms on each side of
        // its junction and a longer downstroke to the left, unlike x.
        func split(_ j: Int) -> Bool {
            let span = g.rows[j]
            return span.count * 2 >= g.w && span.contains { !ink($0, j) }
        }
        guard (0..<middle.lowerBound).contains(where: split),
              (middle.upperBound..<g.h).contains(where: split),
              middle.contains(where: { j in
                  let span = g.rows[j]
                  return span.contains(g.w / 2) && span.count * 2 <= g.w && span.allSatisfy { ink($0, j) }
              }), g.rows.suffix(max(2, g.h / 10)).allSatisfy({ $0.upperBound * 2 <= g.w }) else { return nil }
        return "✗"
    }

    func text(_ lines: [TextLine], in cell: CGRect) -> String? {
        guard cell.width > 4, cell.height > 4 else { return nil }
        let inside = cell.insetBy(dx: 1.5, dy: 1.5)
        if lines.isEmpty {
            guard cell.width <= 40, let marks = glyphs(in: inside), marks.count == 1,
                  marks[0].isArrow else { return nil }
            return "→"
        }
        let retained = withoutIllustrationNoise(lines, in: inside)
        return retained.map { line in
            let text = line.text
            let rect = lines.count == 1 ? inside : inside.intersection(line.bounds.insetBy(dx: -1, dy: -1))
            if text == "€" || text == "S" || text == "Cc",
               let marks = glyphs(in: rect), marks.count == 1, marks[0].isOpenC {
                return "C"
            }
            if let number = Self.amount(text), let marks = glyphs(in: rect),
               marks.count >= 3, let last = marks.last, marks[marks.count - 2].isMicro(before: last) {
                return number + " μL"
            }
            // Vision can read just the arrowhead, or just the shaft. Require
            // both strokes at the same position as the ambiguous OCR token.
            if let dash = text.firstIndex(where: { $0 == "—" || $0 == ">" }),
               let marks = glyphs(in: rect) {
                let arrows = marks.filter(\.isArrow)
                let offset = CGFloat(text.distance(from: text.startIndex, to: dash)) / CGFloat(text.count)
                if arrows.count == 1, (marks.count == 1 && text.count == 1 ||
                    abs(arrows[0].midX / scale.a - line.bounds.minX - offset * line.bounds.width) < line.bounds.height) {
                    return text.replacingCharacters(in: dash...dash, with: "→")
                }
            }
            return text
        }.joined(separator: " ")
    }

    private static func amount(_ text: String) -> String? {
        guard text.last == "L" || text.last == "l", let unit = text.dropLast().last,
              "uwpµμ".contains(unit) else { return nil }
        let number = text.dropLast(2).trimmingCharacters(in: .whitespaces)
        guard !number.isEmpty, number.allSatisfy(\.isNumber) else { return nil }
        return number
    }

    // A photo under a caption can yield a tail of tiny OCR fragments. Require
    // sustained midtone ink across multiple text heights, unlike printed labels.
    private func withoutIllustrationNoise(_ lines: [TextLine], in cell: CGRect) -> ArraySlice<TextLine> {
        guard lines.count >= 5, cell.height >= 48,
              let end = lines.lastIndex(where: { line in
                  line.text.count > 8 || line.text.split(whereSeparator: \.isWhitespace).contains { $0.count > 4 }
              }),
              end >= 1, lines.count - end >= 4 else { return lines[...] }
        let tail = lines[(end + 1)...]
        guard !tail.contains(where: { $0.text.allSatisfy(\.isNumber) }),
              tail.contains(where: { $0.text.contains { $0.isPunctuation || $0.isSymbol } }) else { return lines[...] }
        let region = tail.reduce(CGRect.null) { $0.union($1.bounds) }.intersection(cell)
        guard region.minY > lines[end].bounds.maxY,
              region.height > 2 * lines[end].bounds.height, let area = pixels(region) else { return lines[...] }
        var shaded = 0, black = 0, rows = 0
        for y in area.y {
            var count = 0
            for x in area.x {
                let tone = area[x, y]
                if tone < 64 { black += 1 }
                else if tone < 216 { shaded += 1; count += 1 }
            }
            if count >= 3 { rows += 1 }
        }
        guard shaded > 4 * black, shaded * 2 < area.x.count * area.y.count,
              rows * 10 > area.y.count * 9 else { return lines[...] }
        return lines[...end]
    }

    struct Pixels {
        let data: CFData
        let bytes: UnsafePointer<UInt8>
        let pitch: Int
        let x: Range<Int>
        var y: Range<Int>

        subscript(_ x: Int, _ y: Int) -> UInt8 { bytes[y * pitch + x] }
    }

    private func pixels(_ rect: CGRect) -> Pixels? {
        let box = rect.applying(scale).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard box.width > 0, box.height > 0, box.width * box.height <= 200_000,
              let data, CFDataGetLength(data) / image.bytesPerRow >= image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        return Pixels(data: data, bytes: bytes, pitch: image.bytesPerRow,
                      x: Int(box.minX)..<Int(box.maxX), y: Int(box.minY)..<Int(box.maxY))
    }

    func hanSymbols(in rect: CGRect, budget: inout Int) -> [PrintedHan.Symbol]? {
        guard budget > 0, let p = pixels(rect), p.x.count * p.y.count <= budget else { return nil }
        budget -= p.x.count * p.y.count
        return withExtendedLifetime(p.data) {
            PrintedHan.segment(bytes: p.bytes, stride: p.pitch, x: p.x, y: p.y)
        }
    }

    func isolatedMark(in rect: CGRect) -> CGRect? {
        guard let marks = glyphs(in: rect), (1...4).contains(marks.count) else { return nil }
        let area = marks.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: $1.w, height: $1.h)) }
        guard area.width >= 2, area.height >= 2, area.width * area.height >= 12 else { return nil }
        return area.applying(scale.inverted())
    }

    func glyphs(in rect: CGRect) -> [Glyph]? {
        guard let p = pixels(rect) else { return nil }
        return glyphs(p, threshold: 155)
    }

    private func glyphs(_ p: Pixels, threshold: UInt8) -> [Glyph]? {
        var result: [Glyph] = [], start = p.x.lowerBound
        for x in p.x.lowerBound...p.x.upperBound {
            if x < p.x.upperBound, p.y.contains(where: { p[x, $0] < threshold }) { continue }
            if x > start {
                guard result.count < 80 else { return nil }
                let columns = start..<x
                let spans = p.y.map { y -> Range<Int> in
                    guard let left = columns.first(where: { p[$0, y] < threshold }),
                          let right = columns.last(where: { p[$0, y] < threshold }) else { return 0..<0 }
                    return (left - start)..<(right - start + 1)
                }
                if let top = spans.firstIndex(where: { !$0.isEmpty }),
                   let bottom = spans.lastIndex(where: { !$0.isEmpty }) {
                    result.append(Glyph(pixels: p, x: start, y: p.y.lowerBound + top,
                                        w: x - start, rows: Array(spans[top...bottom])))
                }
            }
            start = x + 1
        }
        return result
    }

    struct Glyph {
        let pixels: Pixels
        let x, y, w: Int
        let rows: [Range<Int>]
        var h: Int { rows.count }
        var midX: CGFloat { CGFloat(x) + CGFloat(w) / 2 }

        var isArrow: Bool {
            guard h >= 8, w >= 3 * h / 2, w <= 3 * h,
                  (h / 3..<2 * h / 3).contains(where: { i in
                      rows[i].count * 10 >= 9 * w && rows[i].allSatisfy { pixels[x + $0, y + i] < 155 }
                  }) else { return false }
            for i in [0, h - 1] {
                let step = i == 0 ? 1 : -1
                guard rows[i].upperBound * 10 < 9 * w, rows[i + step * (h / 4)].upperBound > rows[i].upperBound,
                      (0..<h / 3).allSatisfy({ j in
                          let r = rows[i + step * j]
                          return r.lowerBound >= w / 2 && r.count <= w / 3
                      }) else { return false }
            }
            return true
        }

        var isOpenC: Bool {
            guard h >= 10, w * 3 >= h * 2, w <= h else { return false }
            return rows.prefix(h / 4).contains { $0.upperBound == w } &&
                rows.suffix(h / 4).contains { $0.upperBound == w } &&
                rows[(h / 3)...(2 * h / 3)].allSatisfy { !$0.isEmpty && $0.upperBound * 2 < w }
        }

        // Require a capital L foot, an open bowl above its baseline and a
        // descender on the left. A closed p or a plain u must not pass.
        func isMicro(before l: Glyph) -> Bool {
            guard l.h >= 10, l.w * 3 >= l.h, l.w < l.h, w * 2 >= l.h, w <= l.h,
                  l.x - (x + w) <= l.h / 3, y - l.y >= l.h / 8,
                  abs(h - l.h) <= l.h / 4 else { return false }
            let baseline = l.y + l.h - y
            return baseline >= h / 2 && baseline < h - h / 8 &&
                l.rows.prefix(l.h * 3 / 4).allSatisfy { !$0.isEmpty && $0.upperBound * 2 <= l.w + 1 } &&
                l.rows.suffix(l.h / 5).contains { $0.count == l.w } &&
                (0..<h / 3).allSatisfy { rows[$0].count * 4 >= 3 * w && pixels[x + w / 2, y + $0] >= 155 } &&
                (baseline - h / 4..<baseline).contains { pixels[x + w / 2, y + $0] < 155 } &&
                rows[(baseline + 1)...].allSatisfy { !$0.isEmpty && $0.upperBound * 2 <= w }
        }
    }
}

extension ScannedCellContent {
    /// Locate a lost decimal point only if the other components match the
    /// exact digit count. Touching digits, commas and detached specks abstain.
    func decimalPosition(_ token: String, in cell: CGRect) -> Int? {
        guard (2...9).contains(token.utf8.count), token.utf8.allSatisfy({ (48...57).contains($0) }),
              cell.width > 5, cell.height > 5,
              let marks = glyphs(in: cell.insetBy(dx: 1, dy: 1)), marks.count == token.count + 1,
              let index = marks.indices.min(by: { marks[$0].h < marks[$1].h }),
              index < token.count else { return nil }
        let dot = marks[index], digits = marks.enumerated().filter { $0.offset != index }.map(\.element)
        let height = digits.map(\.h).max()!, baseline = digits.map { $0.y + $0.h }.max()!
        guard height >= 10, dot.w >= 2, dot.h >= 2, abs(dot.w - dot.h) <= 1,
              max(dot.w, dot.h) * 3 <= height, abs(dot.y + dot.h - baseline) <= 1,
              digits.allSatisfy({ $0.h * 4 >= height * 3 && abs($0.y + $0.h - baseline) <= 2 }),
              marks[index + 1].x - dot.x - dot.w <= height / 3 else { return nil }
        if index > 0, dot.x - marks[index - 1].x - marks[index - 1].w > height / 3 { return nil }
        return index
    }
}

extension ScannedCellContent {
    // Compare printed digits at the same size. Keep only a 128-bit ink mask,
    // never a crop, pointer or additional reference to the page.
    struct Digit: Hashable {
        let width, height: Int
        let top, bottom: UInt64
    }

    struct PrintedNumber {
        let digits: [Digit]
        let decimalX: CGFloat?
        let decimals: Int
        let minus: Bool
    }

    private func fingerprint(_ g: Glyph) -> Digit {
        func mask(_ start: Int) -> UInt64 {
            var bits: UInt64 = 0
            for j in start..<(start + 8) {
                let y = g.y + (2 * j + 1) * g.h / 32
                for i in 0..<8 {
                    bits <<= 1
                    if g.pixels[g.x + (2 * i + 1) * g.w / 16, y] < 155 { bits |= 1 }
                }
            }
            return bits
        }
        return Digit(width: g.w, height: g.h, top: mask(0), bottom: mask(8))
    }

    /// A single centered digit omitted from an otherwise empty OCR slot.
    /// Reject anything cut by the window or touching an adjacent row.
    func isolatedDigit(at center: CGPoint, height: CGFloat) -> (Digit, CGRect)? {
        let window = CGRect(x: center.x - height * 0.8, y: center.y - height * 0.7,
                            width: height * 1.6, height: height * 1.4)
        guard let marks = glyphs(in: window), marks.count == 1, let g = marks.first,
              (10...64).contains(g.h), g.w >= 3, g.w <= g.h,
              g.x > g.pixels.x.lowerBound, g.x + g.w < g.pixels.x.upperBound,
              g.y > g.pixels.y.lowerBound, g.y + g.h < g.pixels.y.upperBound,
              g.rows.allSatisfy({ !$0.isEmpty }) else { return nil }
        let box = CGRect(x: g.x, y: g.y, width: g.w, height: g.h).applying(scale.inverted())
        guard abs(box.midX - center.x) <= height * 0.2, abs(box.midY - center.y) <= height * 0.2,
              abs(box.height - height) <= height * 0.2 else { return nil }
        return (fingerprint(g), box)
    }

    func printedNumber(in box: CGRect, tight: Bool, percent: Bool) -> PrintedNumber? {
        // Caption-based tables use word bounds. Grids include the ruling lines.
        let rect = tight ? box.insetBy(dx: -1 / scale.a, dy: -1 / scale.d) : box.insetBy(dx: 1.25, dy: 1.25)
        guard rect.width > 0, rect.height > 0, rect.width * scale.a * rect.height * scale.d <= 40_000,
              var marks = glyphs(in: rect), (1...15).contains(marks.count) else { return nil }
        let suffix = percent ? marks.removeLast() : nil
        guard let tallest = marks.max(by: { $0.h < $1.h }), (10...64).contains(tallest.h) else { return nil }
        let h = tallest.h, baseline = tallest.y + h
        if let suffix {
            guard abs(suffix.h - h) <= h / 5, suffix.w * 4 >= 3 * h, suffix.w * 2 <= 3 * h else { return nil }
        }
        let minus = marks[0].h * 4 <= h && marks[0].w >= 2 * marks[0].h
        if minus {
            let dash = marks.removeFirst()
            guard let next = marks.first, dash.w * 4 >= h, dash.w * 4 <= 3 * h,
                  next.x - dash.x - dash.w <= h / 3,
                  (h / 3...2 * h / 3).contains(baseline - dash.y - dash.h / 2),
                  dash.rows.allSatisfy({ $0.count >= dash.w - 1 }) else { return nil }
        }

        var digits: [Digit] = []
        var point: Int?
        for (i, g) in marks.enumerated() {
            guard i == 0 || g.x - marks[i - 1].x - marks[i - 1].w <= h / 2 else { return nil }
            if g.h * 3 <= h {
                guard point == nil, i + 1 < marks.count, g.h >= 2, g.w >= 2, g.w * 3 <= h,
                      abs(g.w - g.h) <= 1, abs(g.y + g.h - baseline) <= 1,
                      marks[i + 1].x - g.x - g.w <= h / 3,
                      i == 0 || g.x - marks[i - 1].x - marks[i - 1].w <= h / 3 else { return nil }
                point = digits.count
                continue
            }
            guard g.w >= 3, g.w <= h, g.h >= h - 2, abs(g.y + g.h - baseline) <= 2,
                  g.rows.allSatisfy({ !$0.isEmpty }) else { return nil }
            digits.append(fingerprint(g))
        }
        return PrintedNumber(digits: digits, decimalX: point.map { marks[$0].midX / scale.a },
                             decimals: digits.count - (point ?? digits.count), minus: minus)
    }
}

extension ScannedCellContent {
    // A vertical separator must run through the heading and the records.
    // Test a few scanlines first, so that blank columns cost almost nothing.
    func panelDividers(in rect: CGRect) -> [CGFloat] {
        guard let p = pixels(rect), p.y.count > 12 else { return [] }
        var dividers: [CGFloat] = []
        for x in p.x {
            guard (1...4).allSatisfy({ p[x, p.y.lowerBound + p.y.count * $0 / 5] < 210 }) else { continue }
            var missing = 0
            for y in p.y where p[x, y] >= 210 {
                missing += 1
                if missing * 10 > p.y.count { break }
            }
            if missing * 10 <= p.y.count {
                let point = CGFloat(x) / scale.a
                if let last = dividers.last, point - last < 1.5 { continue }
                dividers.append(point)
            }
        }
        return dividers
    }
}

extension ScannedCellContent {
    /// A one-character matrix may leave no OCR words. Use the crossing
    /// of a header rule and a full-height divider to delimit a small search.
    /// Reject plots, partial dividers and uneven or unrecognizable bodies.
    func compactMatrix(below caption: CGRect, rule: CGRect, height h: CGFloat,
                       lines: [TextLine]) -> ScannedCaptionBands.Result? {
        let window = CGRect(x: rule.minX, y: caption.maxY, width: rule.width,
                            height: rule.maxY - caption.maxY + 16 * h)
        guard let p = pixels(window), p.x.count >= 40 else { return nil }
        let y = Int(rule.midY * scale.d)
        let step = Int(h * scale.d)
        guard step >= 7, y - step >= p.y.lowerBound, y + 3 * step < p.y.upperBound else { return nil }
        let bars = p.x.filter { x in (y - step...y + 3 * step).allSatisfy { p[x, $0] < 195 } }
        guard let first = bars.first, let last = bars.last, last - first <= step / 5,
              first - p.x.lowerBound > step, p.x.upperBound - last > step else { return nil }
        var top = y, bottom = y
        while top > p.y.lowerBound && p[first, top - 1] < 195 { top -= 1 }
        while bottom < p.y.upperBound && p[first, bottom] < 195 { bottom += 1 }
        guard top > p.y.lowerBound, bottom < p.y.upperBound, y - top < 2 * step else { return nil }
        let frame = CGRect(x: p.x.lowerBound, y: top, width: p.x.count, height: bottom - top)
            .applying(scale.inverted())
        guard !lines.contains(where: { frame.contains($0.bounds.center) }) else { return nil }
        let columns = p.x.filter { $0 < first - 1 || $0 > last + 1 }
        var spans = [Range<Int>]()
        for row in top..<bottom where abs(row - y) > max(2, step / 7) {
            guard columns.contains(where: { p[$0, row] < 155 }) else { continue }
            if let previous = spans.last, previous.upperBound == row {
                spans[spans.count - 1] = previous.lowerBound..<(row + 1)
            } else {
                spans.append(row..<(row + 1))
            }
        }
        guard (4...14).contains(spans.count), spans[0].upperBound < y, spans[1].lowerBound > y,
              spans.allSatisfy({ $0.count >= step / 3 && $0.count <= step * 5 / 4 }) else { return nil }
        let pitch = spans[2].lowerBound - spans[1].lowerBound
        var matrix = [[Glyph]]()
        for (i, span) in spans.enumerated() {
            if i > 1 && abs(span.lowerBound - spans[i - 1].lowerBound - pitch) > step / 4 { return nil }
            var slice = p
            slice.y = span
            guard let glyphs = glyphs(slice, threshold: 155) else { return nil }
            let marks = glyphs.filter { $0.x + $0.w < first || $0.x > last }
            guard (3...8).contains(marks.count), marks[0].x < first, marks.last!.x > last,
                  marks.allSatisfy({ $0.w >= 2 && $0.w <= step && $0.h >= step / 3 }),
                  zip(marks, marks.dropFirst()).allSatisfy({ $1.x - $0.x - $0.w > step / 2 }) else { return nil }
            if let reference = matrix.first {
                guard marks.count == reference.count, zip(marks, reference).allSatisfy({
                    abs($0.midX - $1.midX) <= CGFloat(step) / 4
                }) else { return nil }
            }
            matrix.append(marks)
        }
        // Borrow a glyph label only from independently read examples on
        // this page. No assumptions about the values or their ordering.
        var samples = [Digit: [Character: Set<Int>]]()
        guard lines.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 2048 else { return nil }
        let words = ScanBand(lines).words
        for (i, word) in words.prefix(512).enumerated() {
            guard word.text.utf8.count <= 12, word.bounds.width <= 10 * h, word.bounds.height <= 2 * h,
                  word.text.utf8.allSatisfy({ $0 < 128 }),
                  let glyphs = glyphs(in: word.bounds.insetBy(dx: -0.5, dy: -0.5)),
                  glyphs.count == word.text.count else { continue }
            for (letter, glyph) in zip(word.text, glyphs) where letter.isLetter || letter.isNumber {
                samples[fingerprint(glyph), default: [:]][letter, default: []].insert(i)
            }
        }
        var rows = [PaperTable.Row]()
        var decoded = 0
        for (r, row) in matrix.enumerated() {
            var cells = [PaperTable.Cell]()
            for glyph in row {
                let mask = fingerprint(glyph)
                var support = [Character: Set<Int>]()
                for (other, labels) in samples {
                    guard abs(mask.height - other.height) <= 1, abs(mask.width - other.width) <= 1,
                          (mask.top ^ other.top).nonzeroBitCount + (mask.bottom ^ other.bottom).nonzeroBitCount <= 7
                    else { continue }
                    for (letter, locations) in labels { support[letter, default: []].formUnion(locations) }
                }
                let box = CGRect(x: glyph.x, y: glyph.y, width: glyph.w, height: glyph.h).applying(scale.inverted())
                var runs = [PaperTable.TextRun]()
                // An isolated OCR outlier may disagree with several
                // observations. Never resolve a tie or competing digits.
                let reliable = support.filter { $0.value.count >= 2 }
                if reliable.count == 1, let match = reliable.first,
                   support.count == 1 || (r > 0 && match.key.isNumber && match.value.count >= 4 &&
                       support.count == 2 && support.keys.filter(\.isNumber).count == 1) {
                    runs.append(.init(text: String(match.key), isBold: false, isUnderlined: false))
                    if r > 0 { decoded += 1 }
                }
                cells.append(.init(runs: runs, columnSpan: 1, bounds: box))
            }
            let box = cells.compactMap(\.bounds).reduce(CGRect.null) { $0.union($1) }
            rows.append(.init(cells: cells, role: r == 0 ? .header : .data, bounds: box))
        }
        let count = matrix[0].count
        guard decoded * 2 >= count * (matrix.count - 1) else { return nil }
        return (frame, .init(columnCount: count, rows: rows))
    }
}
