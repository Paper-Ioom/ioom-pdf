import CoreGraphics
import Foundation

/// A captioned results table in a single column of a paper. The page-wide
/// alignment pass cannot combine two baselines that also contain adjacent prose.
/// Only subdivide an existing crop, never propose a new table from numbers alone.
enum ScannedMetricTable {
    static func recognize(in frame: CGRect, lines: [TextLine], rules: [CGFloat]) -> PaperTable? {
        guard !rules.isEmpty, frame.width >= 90, frame.height >= 24 else { return nil }
        let local = lines.filter { frame.contains($0.bounds.center) }
        guard (3...1024).contains(local.count),
              local.allSatisfy({ frame.insetBy(dx: -4, dy: -4).contains($0.bounds) }) else { return nil }
        let heights = local.map(\.bounds.height).sorted()
        let h = min(12, max(4, heights[heights.count / 2]))
        let words = ScanBand(local).words.filter { $0.text != "|" && frame.contains($0.bounds.center) }
        let bands = tableBaselines(words, tolerance: min(5.5, 0.9 * h), bounds: \.bounds).map(ScanBand.init)
        guard (3...120).contains(bands.count), bands.allSatisfy({ (1...64).contains($0.words.count) }) else { return nil }
        // Exclude an occasional prose fragment caught above a top rule.
        let top = rules.first.flatMap { rule -> CGFloat? in
            guard let index = bands.firstIndex(where: { $0.center > rule }),
                  index > 0, rule - bands[index - 1].center > 2 * h else { return nil }
            return rule
        } ?? frame.minY
        let bottom = rules.last.flatMap { rule -> CGFloat? in
            guard rule > frame.maxY - 2.5 * h, rule > top + 4 * h,
                  bands.last!.center > rule, bands.last!.bounds.maxX - bands.last!.bounds.minX > 0.8 * frame.width
            else { return nil }
            return rule
        } ?? frame.maxY
        let rows = bands.filter { $0.center > top && $0.center < bottom }
        guard let first = rows.first, let separator = rules.first(where: { $0 > first.center }),
              let firstData = rows.first(where: { row in
                  row.center > separator && row.words.filter { ScanBand.number($0.text) }.count >= 2
              }), let split = rules.last(where: { $0 < firstData.center && $0 - first.center <= 6 * h }) else { return nil }
        let headingLines = rows.prefix { $0.center < split }
        var body = Array(rows.dropFirst(headingLines.count))
        // Baseline jitter can leave a score on a separate line. Only merge
        // adjacent fragments with disjoint columns, never across a rule.
        for index in body.indices.dropFirst().reversed() {
            let upper = body[index - 1], lower = body[index]
            guard lower.center - upper.center < h,
                  !rules.contains(where: { upper.center < $0 && $0 < lower.center }),
                  upper.words.allSatisfy({ a in lower.words.allSatisfy { b in
                      a.bounds.maxX < b.bounds.minX || b.bounds.maxX < a.bounds.minX
                  } }) else { continue }
            body[index - 1] = ScanBand(upper.words + lower.words)
            body.remove(at: index)
        }
        guard (1...3).contains(headingLines.count), body.count >= 2 else { return nil }
        // Subscripts often form a second, very close baseline.
        let header = headingLines.count == 2 && headingLines.last!.center - first.center <= 1.1 * h
            ? [ScanBand(headingLines.flatMap(\.words))] : Array(headingLines)

        // Vote once per row for each numeric center. Ignore missing values and
        // isolated numbers inside method names. Reject irregular or sparse panels.
        let numbers = body.flatMap { row -> [(CGFloat, CGFloat)] in
            let numeric = row.words.filter { ScanBand.number($0.text) }
            let missing = numeric.count >= 2 ? row.words.filter { ["-", "−", "–"].contains($0.text) } : []
            return (numeric + missing).map { ($0.bounds.midX, row.center) }
        }.sorted { $0.0 < $1.0 }
        var clusters: [[(CGFloat, CGFloat)]] = []
        for mark in numbers {
            if let last = clusters.last, mark.0 - last[0].0 < h {
                clusters[clusters.count - 1].append(mark)
            } else { clusters.append([mark]) }
        }
        // A mostly empty column may have only one numeric observation. A
        // distinct heading and another aligned row can corroborate it, but
        // only inside a gap bounded by two independently supported columns.
        let votes = max(2, (body.count + 5) / 6)
        let supported = clusters.filter { Set($0.map { $0.1 }).count >= votes }
            .map { $0[$0.count / 2].0 }
        guard supported.count >= 2 else { return nil }
        var centers = supported
        if clusters.count <= 64, header.count == 1, let labels = header.first?.words, body.count >= 3 {
            for cluster in clusters where cluster.count == 1 {
                let (x, y) = cluster[0]
                guard let right = supported.firstIndex(where: { $0 > x }), right > 0,
                      x - supported[right - 1] > 1.6 * h, supported[right] - x > 1.6 * h,
                      labels.contains(where: { abs($0.bounds.midX - x) < h }),
                      body.contains(where: { row in
                          row.center != y && row.words.contains { abs($0.bounds.midX - x) < h }
                      }) else { continue }
                centers.append(x)
            }
            centers.sort()
        }
        // Years in citations can align in a long stub, well away from the scores.
        let gap = centers.indices.dropFirst().last { centers[$0] - centers[$0 - 1] >= 9 * h }
        let anchors = Array(centers.dropFirst(gap ?? 0))
        guard (2...20).contains(anchors.count), frame.maxX - anchors.last! < max(5 * h, min(frame.width * 0.15, 9 * h)),
              zip(anchors, anchors.dropFirst()).allSatisfy({ $1 - $0 > h * 1.6 && $1 - $0 < 9 * h })
        else { return nil }
        let slots = zip(anchors, anchors.dropFirst()).map { ($0 + $1) / 2 }
        let stub = anchors[0] - frame.minX > 5 * h
        var xs = [frame.minX]
        if stub {
            let left = anchors[0] - min((anchors[1] - anchors[0]) / 2, 2.5 * h)
            // A second text column must have a separate header and a
            // whitespace gutter on every record, e.g. method and backbone.
            let labels = header.flatMap(\.words).filter { $0.bounds.midX < left }
            if labels.count == 1, let label = labels.first, label.bounds.minX - frame.minX > 8 * h {
                let starts = body.compactMap { row in
                    row.words.last(where: { $0.bounds.midX < left && $0.bounds.contains(CGPoint(x: label.bounds.midX, y: row.center)) })
                }
                if starts.count == body.count, let x = starts.map(\.bounds.minX).min(), x - frame.minX > 6 * h,
                   let end = body.flatMap(\.words).filter({ $0.bounds.midX < x }).map(\.bounds.maxX).max(),
                   x - end >= 3 { xs.append((end + x) / 2) }
            }
            xs.append(left)
        }
        let offset = xs.count - 1
        xs += slots + [frame.maxX]
        let n = xs.count - 1
        func column(_ word: TextLine) -> Int {
            xs.dropLast().lastIndex(where: { $0 <= word.bounds.midX }) ?? 0
        }
        func cell(_ words: [TextLine], _ span: Int = 1) -> PaperTable.Cell {
            let text = words.map(\.text).joined(separator: " ")
            let runs: [PaperTable.TextRun] = text.isEmpty ? [] : [.init(text: text, isBold: false, isUnderlined: false)]
            return .init(runs: runs, columnSpan: span,
                         bounds: words.isEmpty ? nil : words.reduce(CGRect.null) { $0.union($1.bounds) })
        }
        var result: [PaperTable.Row] = []
        var complete = 0
        for row in body {
            let words = row.words
            let byColumn = Dictionary(grouping: words, by: column)
            let matches = anchors.indices.filter { i in
                let tokens = byColumn[i + offset] ?? []
                return tokens.count == 1 && abs(tokens[0].bounds.midX - anchors[i]) < h
            }
            let centeredLabel = abs(row.bounds.midX - frame.midX) < h * 2
                && words.prefix(2).allSatisfy { $0.text.first?.isLetter == true }
                && !words.contains(where: { Double($0.text) != nil })
            if matches.isEmpty || centeredLabel, words.contains(where: { $0.text.contains(where: \.isLetter) }),
               rules.contains(where: { row.center > $0 && row.center - $0 < 2 * h }) {
                result.append(.init(cells: [cell(words, n)], role: .group, bounds: row.bounds))
                continue
            }
            guard !matches.isEmpty, matches.count * 2 >= anchors.count,
                  anchors.indices.allSatisfy({ (byColumn[$0 + offset]?.count ?? 0) <= 1 }) else { return nil }
            if matches.count == anchors.count { complete += 1 }
            let cells = (0..<n).map { cell(byColumn[$0] ?? []) }
            result.append(.init(cells: cells, role: .data, bounds: row.bounds))
        }
        guard complete >= 2, complete * 4 >= body.count else { return nil }

        var headings: [PaperTable.Row] = []
        var covered = Set<Int>()
        for row in header {
            let byColumn = Dictionary(grouping: row.words, by: column)
            var cells = (0..<offset).map { cell(byColumn[$0] ?? []) }
            let words = row.words.filter { column($0) >= offset }
            var labels: [[TextLine]] = []
            for word in words {
                if let last = labels.last?.last, word.bounds.minX - last.bounds.maxX < 0.9 * h {
                    labels[labels.count - 1].append(word)
                } else { labels.append([word]) }
            }
            if header.count > 1, row.center < header.last!.center, labels.count < anchors.count, !labels.isEmpty {
                // An upper label must be centered on the columns it spans.
                var start = 0
                for label in labels {
                    let center = label.reduce(CGRect.null) { $0.union($1.bounds) }.midX
                    // A short label can leave a blank column between
                    // groups. Accept the gap only if a contiguous span fails.
                    func bestEnd(from left: Int) -> Int? {
                        guard left < anchors.count else { return nil }
                        func distance(_ right: Int) -> CGFloat {
                            abs((anchors[left] + anchors[right]) / 2 - center)
                        }
                        guard let end = (left..<anchors.count).min(by: { distance($0) < distance($1) }),
                              distance(end) <= h else { return nil }
                        return end
                    }
                    if bestEnd(from: start) == nil, start + 1 < anchors.count,
                       anchors[start] < label.first!.bounds.minX - h {
                        cells.append(cell([]))
                        start += 1
                    }
                    guard let end = bestEnd(from: start) else { return nil }
                    cells.append(cell(label, end - start + 1))
                    if end == start { covered.insert(start) }
                    start = end + 1
                }
                guard start == anchors.count else { return nil }
            } else {
                for i in anchors.indices {
                    let group = byColumn[i + offset] ?? []
                    if !group.isEmpty { covered.insert(i) }
                    cells.append(cell(group))
                }
            }
            headings.append(.init(cells: cells, role: .header, bounds: row.bounds))
        }
        guard covered.count == anchors.count else { return nil }
        return PaperTable(columnCount: n, rows: headings + result)
    }
}
