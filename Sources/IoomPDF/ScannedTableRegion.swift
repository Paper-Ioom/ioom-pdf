import CoreGraphics
import Foundation

/// Geometry shared by caption assignment and OCR table assembly.
enum ScannedTableRegion {
    /// Infer a compact numeric block when the page-level ink bands
    /// missed a small table or preferred a larger neighboring example.
    static func compact(near caption: CGRect, lines: [TextLine], below: Bool,
                        page: CGRect) -> CGRect? {
        let height = max(5, min(16, caption.height))
        let edge = below ? caption.maxY : caption.minY
        let limit = min(180, 18 * height)
        let width = min(page.width, max(160, caption.width * 2))
        let window = CGRect(x: caption.midX - width / 2, y: below ? edge : edge - limit,
                            width: width, height: limit).intersection(page)
        let nearby = lines.filter { window.contains($0.bounds.center) }
        guard (3...192).contains(nearby.count),
              nearby.lazy.filter({ $0.text.contains(where: \.isNumber) }).prefix(3).count == 3 else { return nil }
        let scan = ScanBand(nearby)
        guard (9...320).contains(scan.words.count) else { return nil }
        let h = min(14, max(4, scan.height))
        var bands = tableBaselines(scan.words, tolerance: 0.6 * h, bounds: \.bounds).map(ScanBand.init)
        if !below { bands.reverse() }
        var frame = CGRect.null
        var count = 0
        for band in bands {
            let distance = below ? band.bounds.minY - (frame.isNull ? edge : frame.maxY)
                                 : (frame.isNull ? edge : frame.minY) - band.bounds.maxY
            if distance > (count == 0 ? 3.4 : 1.65) * h { break }
            guard (3...24).contains(band.words.count),
                  band.words.filter({ ScanBand.number($0.text) }).count * 2 >= band.words.count,
                  band.words.allSatisfy({ $0.text.utf8.count <= 14 }) else { return nil }
            frame = frame.union(band.bounds)
            count += 1
        }
        guard count >= 3, frame.width >= 5 * h,
              abs(frame.midX - caption.midX) <= max(2 * h, 0.20 * frame.width),
              !lines.contains(where: { line in
                  (frame.minY...frame.maxY).contains(line.bounds.midY)
                      && line.bounds.intersects(window) && !frame.contains(line.bounds.center)
              }) else { return nil }
        return frame.insetBy(dx: -2, dy: -2).intersection(window)
    }

    /// A wrapped caption can be mistaken for the outermost heading by
    /// numeric alignment. Trim only header rows wholly explained by the
    /// caption, with another header and data left inside the table.
    static func excludeCaption(_ caption: CGRect, text: String, frame: CGRect, table: PaperTable) -> (CGRect, PaperTable)? {
        guard caption.intersects(frame), table.rows.count >= 4 else { return nil }
        let removed = table.rows.prefix { row in
            row.role == .header && caption.minY <= row.bounds.midY && row.bounds.midY <= caption.maxY &&
                row.cells.allSatisfy { $0.rowSpan == nil }
        }
        let remaining = table.rows.dropFirst(removed.count)
        guard !removed.isEmpty, remaining.count >= 3, let first = remaining.first,
              first.bounds.minY >= caption.maxY - 2,
              remaining.contains(where: { $0.role == .data }) else { return nil }
        let heading = removed.flatMap(\.cells).map(\.text).joined(separator: " ").filter { !$0.isWhitespace }
        guard !heading.isEmpty, text.filter({ !$0.isWhitespace }).hasSuffix(heading) else { return nil }
        var rows = Array(remaining)
        if first.role != .header {
            // Once a caption has used the header slot the next line may
            // be tagged as data. Require a distinct label-to-number transition.
            guard first.role == .data,
                  first.cells.filter({ $0.text.contains(where: \.isLetter) }).count * 2 > table.columnCount,
                  rows.dropFirst().prefix(2).allSatisfy({ row in
                      row.cells.filter { ScanBand.number($0.text) }.count * 2 > table.columnCount
                  }) else { return nil }
            rows[0] = PaperTable.Row(cells: first.cells, role: .header, bounds: first.bounds)
        }
        let top = max(first.bounds.minY, caption.maxY)
        guard top < frame.maxY else { return nil }
        let rect = CGRect(x: frame.minX, y: top, width: frame.width, height: frame.maxY - top)
        return (rect, PaperTable(columnCount: table.columnCount, rows: rows))
    }

    /// A contents page sometimes has a line-number gutter that suddenly
    /// turns two numeric fields into three. Look for the same section
    /// sequence *before* the putative table, not just decimals in a column.
    static func continuesContents(_ bands: [ScanBand], start: Int) -> Bool {
        guard start >= 3, start + 1 < bands.count else { return false }
        var previous: (chapter: Int, item: Int, page: Int, left: CGFloat, right: CGFloat)?
        for band in bands[(start - 3)...(start + 1)] {
            let words = band.words
            guard (3...40).contains(words.count), let last = words.last, let page = Int(last.text),
                  (1...9999).contains(page) else { return false }
            let index = Int(words[0].text) == nil ? 0 : 1
            let label = words[index]
            let parts = label.text.split(separator: ".")
            guard parts.count == 2, let chapter = Int(parts[0]), let item = Int(parts[1]),
                  label.bounds.maxX < last.bounds.minX - 8 * band.height,
                  words[(index + 1)..<(words.count - 1)].contains(where: { $0.text.contains(where: \.isLetter) })
            else { return false }
            if let prior = previous {
                guard chapter == prior.chapter, item > 0, prior.item == item - 1,
                      page >= prior.page, abs(label.bounds.minX - prior.left) <= 3,
                      abs(last.bounds.maxX - prior.right) <= 3 else { return false }
            }
            previous = (chapter, item, page, label.bounds.minX, last.bounds.maxX)
        }
        return true
    }
}
