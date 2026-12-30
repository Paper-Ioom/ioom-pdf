import CoreGraphics

extension ScannedTable {
    /// A short rule joined to the middle of a longer one by vertical
    /// dividers is a possible split header. Avoid a vertical page scan
    /// for two or three unrelated horizontal strokes.
    static func mayHaveSplitHeader(_ rules: [PDFGridRules.Line]) -> Bool {
        rules.contains { part in
            rules.contains { full in
                (8...90).contains(full.position - part.position)
                    && part.span.lowerBound >= full.span.lowerBound - 2
                    && part.span.upperBound <= full.span.upperBound + 2
                    && full.span.upperBound - full.span.lowerBound > part.span.upperBound - part.span.lowerBound + 12
            }
        }
    }

    /// A partially ruled table can have neither outer borders nor row
    /// rules in the body. Accept it only with both a two-level header and
    /// aligned verticals extending into repeated rows of ink.
    static func splitHeaderGrid(_ candidate: TableGrid, pixels: UnsafePointer<UInt8>, image: CGImage,
                                sx: CGFloat, sy: CGFloat) -> (grid: TableGrid, group: Range<Int>)? {
        let xs = candidate.columns, ys = candidate.rows
        guard xs.count >= 5, ys.count >= 3, let vertical = candidate.verticalRules,
              (2...3).contains(candidate.horizontalRules.count),
              zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 >= 10 }) else { return nil }
        let rules = candidate.horizontalRules.sorted { $0.position < $1.position }
        let part = rules[0], head = rules[1]
        guard abs(part.position - ys[1]) < 1.5, abs(head.position - ys[2]) < 1.5,
              (8...90).contains(part.position - ys[0]), (8...90).contains(head.position - part.position),
              rules.dropFirst().allSatisfy({ abs($0.span.lowerBound - xs[0]) < 2
                  && abs($0.span.upperBound - xs.last!) < 2 }),
              let start = xs.firstIndex(where: { abs($0 - part.span.lowerBound) < 2 }),
              let end = xs.firstIndex(where: { abs($0 - part.span.upperBound) < 2 }),
              end >= start + 2, end - start < xs.count - 1 else { return nil }
        let group = start..<end
        var bottom: CGFloat?
        var subdivided = false
        for i in 1..<(xs.count - 1) {
            let upper = candidate.dividesRow(at: i, row: 0)
            guard let line = vertical.filter({ abs($0.position - xs[i]) < 1.5
                && abs($0.span.lowerBound - (upper ? ys[0] : part.position)) < 2
            }).max(by: { $0.span.upperBound < $1.span.upperBound }),
                  abs(line.span.upperBound - (bottom ?? line.span.upperBound)) <= 2 else { return nil }
            if !upper {
                guard start < i, i < end else { return nil }
                subdivided = true
            }
            bottom = line.span.upperBound
        }
        guard subdivided, let bottom else { return nil }
        let limit = rules.count == 3 ? rules[2].position : bottom
        guard limit <= bottom + 1, limit - head.position > 30,
              let edges = recordEdges(xs: xs, top: head.position, bottom: limit, pixels: pixels, image: image,
                                      sx: sx, sy: sy) else { return nil }
        var rows = [ys[0], part.position, head.position] + edges + [limit]
        if bottom - limit >= 7 { rows.append(bottom) }
        let grid = TableGrid(columns: xs, rows: rows, verticalRules: vertical, horizontalRules: rules)
        return (grid, group)
    }

    /// A new record must contain ink in a majority of columns. A wrapped
    /// label alone cannot start a row. Place the boundary in the widest
    /// whitespace between two records, accounting for wrapped labels.
    private static func recordEdges(xs: [CGFloat], top: CGFloat, bottom: CGFloat,
                                    pixels: UnsafePointer<UInt8>, image: CGImage,
                                    sx: CGFloat, sy: CGFloat) -> [CGFloat]? {
        let y0 = Int(ceil((top + 1.5) * sy)), y1 = Int((bottom - 1.5) * sy)
        let columns = zip(xs, xs.dropFirst()).map { Int(ceil(($0 + 1.5) * sx))..<Int(($1 - 1.5) * sx) }
        guard y1 > y0, y1 <= image.height, y0 >= 0, columns.first!.lowerBound >= 0,
              columns.last!.upperBound <= image.width,
              (y1 - y0) * (columns.last!.upperBound - columns.first!.lowerBound) <= 6_000_000 else { return nil }
        var votes = [Int](repeating: 0, count: y1 - y0)
        let required = columns.count / 2 + 1
        var anchors: [Range<Int>] = []
        let gap = max(1, Int(1.5 * sy))
        for i in votes.indices {
            let line = pixels.advanced(by: (i + y0) * image.bytesPerRow)
            for column in columns {
                var x = column.lowerBound
                while x < column.upperBound && line[x] >= 155 { x += 1 }
                if x < column.upperBound { votes[i] += 1 }
                if votes[i] == required { break }
            }
            guard votes[i] >= required else { continue }
            if let last = anchors.last, i - last.upperBound <= gap {
                anchors[anchors.count - 1] = last.lowerBound..<(i + 1)
            } else {
                anchors.append(i..<(i + 1))
            }
        }
        anchors.removeAll { CGFloat($0.count) < sy * 2.5 }
        guard (3...156).contains(anchors.count) else { return nil }
        var edges: [CGFloat] = []
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            let step = CGFloat(b.lowerBound - a.lowerBound) / sy
            guard (7...80).contains(step) else { return nil }
            var length = 0, best = 0, end = 0
            for i in a.upperBound..<b.lowerBound {
                length = votes[i] == 0 ? length + 1 : 0
                if length >= best { best = length; end = i + 1 }
            }
            guard CGFloat(best) >= sy * 1.5 else { return nil }
            edges.append((CGFloat(y0 + end) - CGFloat(best) / 2) / sy)
        }
        return edges
    }

    func headerSpan(row: Int, column: Int) -> Int? {
        guard row <= 1, let headerGroup, !headerGroup.contains(column) else { return nil }
        return row == 0 ? 2 : 0
    }
}
