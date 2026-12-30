import CoreGraphics
import Foundation

/// Recover a table above its caption when the ordinary ink band was
/// clipped by prose, broken by cell padding, or fused with another lane.
enum ScannedRegionRecovery {
    private typealias Row = [TextLine]

    /// A caption can touch the first row of an unruled glossary. Follow
    /// a continuous run of baselines but require the parser to confirm all
    /// the keys and wrapped descriptions before accepting its rectangle.
    static func below(caption: CGRect, page: CGRect, lines: [TextLine], height h: CGFloat) -> CGRect? {
        guard (4...20).contains(h) else { return nil }
        let nearby = Array(lines.lazy.filter { $0.bounds.midY > caption.maxY && page.contains($0.bounds.center) }
            .prefix(513))
        guard (8...512).contains(nearby.count) else { return nil }
        let rows = tableBaselines(nearby, tolerance: 0.6 * h, bounds: \.bounds)
        guard let first = rows.first, first.count >= 2,
              first[0].bounds.minY - caption.maxY < 2 * h else { return nil }
        var box = CGRect.null
        var previous = caption.maxY
        for row in rows {
            if row[0].bounds.midY - previous > 2.7 * h { break }
            for line in row { box = box.union(line.bounds) }
            previous = row[0].bounds.midY
        }
        guard box.height >= 9 * h, box.minY >= caption.maxY,
              abs(box.midX - caption.midX) <= 0.12 * box.width else { return nil }
        return box.insetBy(dx: -1, dy: -1).intersection(page)
    }

    static func above(caption: CGRect, current: CGRect?, page: CGRect, lines: [TextLine],
                      height h: CGFloat, sparseOnly: Bool = false, segments: (CGRect) -> [CGRect]) -> CGRect? {
        guard (4...20).contains(h), caption.width >= 4 * h else { return nil }
        if let current, current.midY < caption.midY, current.height > 5 * h { return nil }
        let y = caption.minY
        let near = Array(lines.lazy.filter {
            $0.bounds.midY < y && $0.bounds.midY > y - 4 * h &&
                $0.bounds.maxX > caption.minX && $0.bounds.minX < caption.maxX
        }.prefix(65))
        guard !near.isEmpty, near.count <= 64 else { return nil }
        if !sparseOnly, near.count >= 5, let compact = shortGrid(near, caption: caption, height: h) {
            let result = compact.insetBy(dx: -1, dy: -1).intersection(page)
            if let current, current.contains(compact.center), current.height <= 1.5 * compact.height { return nil }
            return result
        }

        let top = max(page.minY, y - min(520, 54 * h))
        let local = Array(lines.lazy.filter { $0.bounds.midY < y && $0.bounds.midY >= top }.prefix(513))
        guard (4...512).contains(local.count) else { return nil }
        let rows = tableBaselines(local, tolerance: 0.65 * h, bounds: \.bounds)
            .map { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
        if current == nil, let box = definitions(rows, caption: caption, height: h) {
            return box.insetBy(dx: -2, dy: -2).intersection(page)
        }
        // Only probe the bitmap if the caption's immediate neighborhood
        // contains four recurring, separated pairs. This also excludes most
        // paragraph endings and rows of unrelated formula fragments.
        guard rows.count >= 8 else { return nil }
        let splitRows = rows.filter { $0.count >= 2 && $0[1].bounds.minX - $0[0].bounds.maxX > h }
        guard let anchor = splitRows.last, y - anchor[0].bounds.maxY < 7 * h,
              splitRows.suffix(6).contains(where: { sample in
                  splitRows.lazy.filter { abs($0[1].bounds.minX - sample[1].bounds.minX) < 0.7 * h }
                      .prefix(4).count == 4
              }) else { return nil }
        let window = CGRect(x: page.minX, y: top, width: page.width, height: y - top)
        let strokes = segments(window).filter { $0.width >= max(100, 0.6 * caption.width) }
        guard (2...100).contains(strokes.count), let bottom = strokes.last,
              y - bottom.maxY <= 3.4 * h, abs(bottom.midX - caption.midX) < bottom.width * 0.1 else { return nil }
        let rules = strokes.filter { abs($0.minX - bottom.minX) < 3 && abs($0.maxX - bottom.maxX) < 3 }
        // Sparse trailing fields need not occupy the same column as
        // the main body. A long aligned run bracketed by double rules
        // provides independent evidence of both boundaries.
        if let last = splitRows.last, last[0].bounds.maxY < bottom.minY,
           let penultimate = rules.dropLast().last, bottom.midY - penultimate.midY <= 3.5,
           let sparse = sparseRun(rows: rows, rules: rules, height: h) {
            return sparse.insetBy(dx: -2, dy: -2).intersection(page)
        }
        guard !sparseOnly, let first = rules.first, bottom.minY - first.maxY >= 8 * h else { return nil }
        let paired = rows.filter { row in
            row.count >= 2 && first.maxY <= row[0].bounds.midY && row[0].bounds.midY < bottom.minY &&
                row[0].bounds.minX >= first.minX - 2 && row[0].bounds.minX <= first.minX + 0.27 * first.width &&
                row[1].bounds.minX - row[0].bounds.maxX > h && row[1].bounds.maxX < first.maxX + 2
        }
        guard paired.count >= 4 else { return nil }
        var box = first.union(bottom)
        if rules.contains(where: { $0.minY > first.maxY + h && $0.maxY < bottom.minY - h }) {
            guard zip(rules, rules.dropFirst()).allSatisfy({ $1.minY - $0.maxY < 6 * h }),
                  let seed = paired.last, paired.filter({
                      abs($0[1].bounds.minX - seed[1].bounds.minX) < 0.5 * h
                  }).count >= 4 else { return nil }
        } else {
            // Header and foot rules only. A detached row above the
            // separator must independently confirm three body anchors.
            guard let labels = rows.last(where: { $0[0].bounds.midY < first.minY }),
                  labels.count >= 3, first.minY - labels[0].bounds.midY < 2.5 * h,
                  labels.allSatisfy({ $0.text.contains(where: \.isLetter) }),
                  paired.filter({ row in
                      row.count >= 3 && zip(row.prefix(3), labels).allSatisfy({
                          abs($0.bounds.minX - $1.bounds.minX) < 0.7 * h
                      })
                  }).count >= 4 else { return nil }
            for word in labels { box = box.union(word.bounds) }
        }
        guard let firstPair = paired.first, let lastPair = paired.last,
              firstPair[0].bounds.minY - box.minY < 4 * h,
              box.maxY - lastPair[0].bounds.maxY < 4 * h else { return nil }
        return box.insetBy(dx: -2, dy: -2).intersection(page)
    }

    private static func sparseRun(rows: [Row], rules: [CGRect], height h: CGFloat) -> CGRect? {
        guard let end = rules.last else { return nil }
        var run: [Row] = []
        for row in rows.reversed() where row[0].bounds.midY < end.minY {
            guard row.count >= 2, abs(row[0].bounds.minX - end.minX) < 1.5 * h,
                  row[1].bounds.minX - row[0].bounds.maxX > h,
                  (run.last?[0].bounds.midY ?? end.minY) - row[0].bounds.midY < 2.5 * h else { break }
            run.append(row)
        }
        guard run.count >= 8, let first = run.last, let start = rules.last(where: { $0.maxY < first[0].bounds.midY }),
              first[0].bounds.midY - start.maxY < 2 * h,
              run.filter({ $0.count >= 4 }).count >= 4 else { return nil }
        let doubles = zip(rules, rules.dropFirst()).filter { a, b in
            a.midY < start.midY && start.midY - a.midY <= 6 * h && b.midY - a.midY < 3.5
        }
        guard let top = doubles.first?.0, doubles.count >= 2,
              rows.filter({ $0[0].bounds.midY > top.midY && $0[0].bounds.midY < start.midY })
                .allSatisfy({ $0.count >= 2 }) else { return nil }
        return top.union(end)
    }

    /// Two matching rows in the caption's lane. Do not include neighboring
    /// body text just because it happens to share the same baseline.
    private static func shortGrid(_ nearby: [TextLine], caption: CGRect, height h: CGFloat) -> CGRect? {
        let inside = nearby.filter { $0.bounds.minX >= caption.minX - h && $0.bounds.maxX <= caption.maxX + h }
        let rows = tableBaselines(inside, tolerance: 0.5 * h, bounds: \.bounds)
        guard rows.count == 2 else { return nil }
        let names = rows[0].sorted { $0.bounds.minX < $1.bounds.minX }
        let values = rows[1].sorted { $0.bounds.minX < $1.bounds.minX }
        guard (3...20).contains(names.count), values.count >= max(3, names.count - 1), values.count <= names.count,
              names.allSatisfy({ $0.text.count <= 8 && $0.text.allSatisfy(\.isLetter) }),
              values.allSatisfy({ ScanBand.number($0.text) }),
              zip(names, names.dropFirst()).allSatisfy({ $1.bounds.minX - $0.bounds.maxX >= h })
        else { return nil }
        var index = 0
        for value in values {
            while index < names.count, abs(value.bounds.minX - names[index].bounds.minX) > 0.4 * h { index += 1 }
            guard index < names.count else { return nil }
            index += 1
        }
        let box = inside.reduce(CGRect.null) { $0.union($1.bounds) }
        guard caption.minY - box.maxY >= 3, box.width >= 0.6 * caption.width,
              abs(box.midX - caption.midX) <= max(h, 0.12 * box.width) else { return nil }
        return box
    }

    /// Repeated entries and hanging definitions, including a wrapped
    /// continuation. Only used in the absence of any plausible ink band.
    private static func definitions(_ rows: [Row], caption: CGRect, height h: CGFloat) -> CGRect? {
        var box = CGRect.null
        var left: CGFloat?, right: CGFloat?
        var pairs = 0, wraps = 0
        for row in rows.reversed() {
            let item = row[0].bounds
            guard item.minX >= caption.minX - 2, let last = row.last,
                  last.bounds.maxX <= caption.maxX + 2 else { break }
            if (box.isNull ? caption.minY : box.minY) - item.maxY > 3.5 * h { break }
            if row.count == 1 {
                guard abs((right ?? item.minX) - item.minX) < 0.4 * h else { break }
                right = item.minX
                wraps += 1
            } else if row.count == 2 {
                let value = row[1].bounds
                guard value.minX - item.maxX > 2 * h, abs((left ?? item.minX) - item.minX) < 0.4 * h,
                      abs((right ?? value.minX) - value.minX) < 0.4 * h,
                      row[0].text.contains(where: { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }),
                      row[1].text.contains(where: \.isLetter) else { break }
                left = item.minX
                right = value.minX
                pairs += 1
            } else { break }
            box = row.reduce(box) { $0.union($1.bounds) }
        }
        guard pairs >= 2, wraps >= 1, box.width >= 0.65 * caption.width,
              abs(box.midX - caption.midX) <= 0.1 * caption.width, caption.minY - box.maxY >= 3 else { return nil }
        return box
    }
}
