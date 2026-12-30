import CoreGraphics
import Foundation

/// Last resort for an already captioned, borderless region. A vertical
/// gutter must remain clear across every line, including the heading.
enum ScannedColumnTracks {
    static func recognize(in frame: CGRect, lines: [TextLine]) -> (frame: CGRect, table: PaperTable)? {
        guard frame.isFiniteRegion, frame.width >= 40, (22...600).contains(frame.height) else { return nil }
        let local = Array(lines.lazy.filter { frame.contains($0.bounds.center) }.prefix(1025))
        let padded = frame.insetBy(dx: -2, dy: -2)
        guard (3...1024).contains(local.count),
              local.reduce(0, { $0 + ($1.wordBoxes?.count ?? 1) }) <= 2048,
              local.allSatisfy({ padded.contains($0.bounds) && $0.text.utf8.count <= 512 }) else { return nil }
        let scan = ScanBand(local)
        let h = scan.height
        guard (4...16).contains(h), (9...2048).contains(scan.words.count),
              frame.width - scan.bounds.width <= 3 * h, frame.height - scan.bounds.height <= 3 * h,
              scan.words.allSatisfy({ padded.contains($0.bounds) && $0.text.count <= 48 &&
                  !$0.text.contains("..") && !$0.text.contains { "\\{}[]|=<>#^_$;:÷×±∑∫".contains($0) }
              }) else { return nil }
        var tracks: [CGRect] = []
        for word in scan.words {
            if let prior = tracks.last, word.bounds.minX - prior.maxX < h {
                tracks[tracks.count - 1] = prior.union(word.bounds)
            } else {
                guard tracks.count < 16 else { return nil }
                tracks.append(word.bounds)
            }
        }
        let n = tracks.count
        guard n >= 2 else { return nil }
        let bands = tableBaselines(scan.words, tolerance: 0.6 * h, bounds: \.bounds).map(ScanBand.init)
        guard (3...128).contains(bands.count),
              bands.allSatisfy({ (2...64).contains($0.words.count) && $0.bounds.height <= 1.8 * h }) else { return nil }
        let gaps = zip(bands, bands.dropFirst()).map { $1.center - $0.center }
        let pitch = gaps.sorted()[gaps.count / 2]
        guard pitch >= h, pitch <= 3 * h, (h...3.5 * h).contains(gaps[0]),
              gaps.dropFirst().allSatisfy({ abs($0 - pitch) <= 0.45 * h }) else { return nil }
        let matrix = bands[0].words.allSatisfy { number($0.text) }
        var rows: [PaperTable.Row] = []
        var damaged = 0
        for (i, band) in bands.enumerated() {
            var rest = band.words[...]
            var cells: [PaperTable.Cell] = []
            for track in tracks {
                let part = rest.prefix { $0.bounds.midX <= track.maxX }
                rest = rest.dropFirst(part.count)
                if part.isEmpty {
                    guard !matrix && i > 0 else { return nil }
                    cells.append(.init(runs: [], columnSpan: 1, bounds: nil))
                    continue
                }
                let box = part.reduce(CGRect.null) { $0.union($1.bounds) }
                let text = part.map(\.text).joined(separator: " ")
                if matrix {
                    if part.count != 1 || !number(text) {
                        // A tiny digit may be segmented vertically. Keep both
                        // readings verbatim, never fill in a numeric sequence.
                        guard damaged == 0, part.count == 2, box.width <= h, box.height <= 1.5 * h,
                              let a = part.first, let b = part.last,
                              abs(a.bounds.midX - b.bounds.midX) < 0.25 * h,
                              abs(a.bounds.midY - b.bounds.midY) >= 0.3 * h,
                              part.allSatisfy({ $0.text.count <= 2 && $0.text.allSatisfy(\.isLetter) })
                        else { return nil }
                        damaged += 1
                    }
                } else {
                    guard zip(part, part.dropFirst()).allSatisfy({
                        (-1...1.4 * h).contains($1.bounds.minX - $0.bounds.maxX)
                    }) else { return nil }
                }
                let run = PaperTable.TextRun(text: text, isBold: false, isUnderlined: false)
                cells.append(.init(runs: [run], columnSpan: 1, bounds: box))
            }
            guard rest.isEmpty else { return nil }
            rows.append(.init(cells: cells, role: !matrix && i == 0 ? .header : .data, bounds: band.bounds))
        }

        let body = rows.dropFirst(matrix ? 0 : 1)
        for j in tracks.indices {
            let boxes = body.compactMap { $0.cells[j].bounds }
            guard boxes.count >= 3, [\CGRect.minX, \.midX, \.maxX].contains(where: { edge in
                let positions = boxes.map { $0[keyPath: edge] }
                return positions.max()! - positions.min()! <= 0.5 * h
            }) else { return nil }
        }
        if matrix {
            let steps = zip(tracks, tracks.dropFirst()).map { $1.midX - $0.midX }
            guard n >= 3, let lo = steps.min(), let hi = steps.max(), lo >= 2 * h, hi - lo < h,
                  damaged == 0 || rows.count * n >= 12 else { return nil }
        } else {
            guard validPartitions(rows, gap: gaps[0], pitch: pitch, height: h) else { return nil }
        }
        return (frame, PaperTable(columnCount: n, rows: rows))
    }

    /// Side-by-side lists can end at different rows. Require matching
    /// titles, identical field types and a complete prefix in each list.
    private static func validPartitions(_ rows: [PaperTable.Row], gap: CGFloat,
                                        pitch: CGFloat, height h: CGFloat) -> Bool {
        let titles = rows[0].cells.map { $0.text.lowercased() }
        guard titles.allSatisfy({ label($0) }) else { return false }
        let n = titles.count
        let width = (2..<n).first { k in
            n.isMultiple(of: k) && titles.indices.allSatisfy { titles[$0] == titles[$0 % k] }
        } ?? n
        guard Set(titles.prefix(width)).count == width else { return false }
        let numeric = number(rows[1].cells[1].text)
        if numeric {
            guard width < n else { return false }
        } else {
            // A plain two-column glossary needs a distinct heading gap.
            guard width == 2, width < n || (rows.count >= 6 && gap >= 1.25 * pitch) else { return false }
        }
        for start in stride(from: 0, to: n, by: width) {
            var ended = false, keys = Set<String>(), descriptions = 0, quantities = 0
            for row in rows.dropFirst() {
                let group = row.cells[start..<(start + width)]
                if group.allSatisfy({ $0.bounds == nil }) {
                    guard start > 0 else { return false }
                    ended = true
                    continue
                }
                let key = row.cells[start].text
                guard !ended, label(key), key.count <= 40, keys.insert(key.lowercased()).inserted else { return false }
                if numeric {
                    guard group.dropFirst().allSatisfy({ number($0.text) }) else { return false }
                    let value = row.cells[start + 1].text
                    if value.contains(",") || value.contains(".") || value.count > 4 { quantities += 1 }
                } else {
                    let text = row.cells[start + 1].text
                    guard key.count <= 12, !key.contains(" "), key.allSatisfy({ $0.isLetter || $0.isNumber }),
                          label(text), !text.hasSuffix("."), text.count <= 96 else { return false }
                    if text.contains(" ") { descriptions += 1 }
                }
            }
            // Repeated short integer suffixes can be a two-up contents page.
            if numeric && width == 2 && quantities < 2 { return false }
            if !numeric && width == n {
                guard descriptions * 2 >= keys.count, let heading = rows[0].cells[start + 1].bounds,
                      let first = rows[1].cells[start + 1].bounds, heading.minX - first.minX >= h else { return false }
            }
        }
        return true
    }

    private static func label(_ text: String) -> Bool {
        text.contains(where: \.isLetter) &&
            text.allSatisfy { $0.isLetter || $0.isNumber || " -'’.()".contains($0) }
    }

    private static func number(_ text: String) -> Bool {
        guard (1...24).contains(text.utf8.count), text.first?.isNumber == true,
              text.last?.isNumber == true else { return false }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.count == 1 || parts[1].allSatisfy(\.isNumber) else { return false }
        let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        return (groups.count == 1 || groups[0].count <= 3) &&
            groups[0].allSatisfy(\.isNumber) && groups.dropFirst().allSatisfy { $0.count == 3 && $0.allSatisfy(\.isNumber) }
    }
}
