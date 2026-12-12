import CoreGraphics
import Foundation

/// The first lines in adjacent columns can act as labels even when the
/// introductory text below them has the larger type.
struct ColumnHeader {
    let bounds: CGRect
    let introBottom: CGFloat
}

struct ColumnLayout {
    var lines: [TextLine]
    var bands: [PageReadingBand]
    var headers: [ColumnHeader] = []
}

extension PageLayout {
    /// Refine only the vertical spans supported by several aligned text columns.
    /// A full-width title, figure or change of layout ends the current span.
    func parallelColumns(in text: [TextLine], bands: [PageReadingBand], objects: [CGRect],
                         characters: ((CGRect) -> [SpatialCharacter])?) -> ColumnLayout {
        var flow = ColumnLayout(lines: text, bands: bands)
        if objects.isEmpty, let band = panelBand(in: lines) {
            return panelLayout(band: band, characters: characters)
        }
        if objects.isEmpty, bands.count == 1, bands[0].gutter == nil, let sidebar = sidebarBand(in: text) {
            flow.bands = replacingBands(bands, with: sidebar)
            return flow
        }
        guard text.count >= 2, size.width > size.height || text.lazy.filter({
            $0.bounds.width > size.width * 0.12 && $0.bounds.width < size.width * 0.32
        }).prefix(9).count == 9 else { return flow }

        let rows = tableBaselines(text, tolerance: min(6, bodyHeight * 0.46), bounds: \.bounds)
        guard rows.count >= 2 else { return flow }
        // Bound access to PDFKit, including on pages with many sparse rows.
        let probeLimit = 6
        var probes = 0
        var replacements: [Int: [TextLine]] = [:]
        var start = 0
        var consumed = 0
        while start + 1 < rows.count {
            let index = start
            start += 1
            let seed = rows[index]
            guard seed.count <= 4 else { continue }
            var labels: [TextLine] = []
            for line in seed {
                let box = line.bounds
                // PDFKit can return several columns as a single unusually sparse line.
                if box.width > size.width * 0.4, box.width > box.height * CGFloat(line.text.count) * 0.76,
                   let characters, probes < probeLimit {
                    probes += 1
                    labels += splitColumnLine(line, characters: characters)
                } else {
                    labels.append(line)
                }
            }
            // Ordinary two-column articles already have a gutter. Only
            // reconsider pairs of prominent, wide labels on landscape pages.
            // Long chart titles may be the only lines included in the page's
            // prose sample. Use the local change in size below the pair.
            let paired = labels.count == 2 && size.width > size.height && index + 2 < rows.count
                && labels.allSatisfy { $0.bounds.width > size.width * 0.23 }
                && rows[index + 1].count == 2
                && rows[index + 2].allSatisfy { $0.bounds.height < labels[0].bounds.height * 0.8 }
            guard paired || (3...4).contains(labels.count) else { continue }
            labels.sort { $0.bounds.minX < $1.bounds.minX }
            let starts = labels.map(\.bounds.minX)
            let inset = max(5, bodyHeight * 0.5)
            guard starts[0] < size.width * 0.3, starts.last! - starts[0] >= size.width * 0.45,
                  zip(labels, labels.dropFirst()).allSatisfy({ left, right in
                      right.bounds.minX - left.bounds.minX >= size.width * 0.14
                          && right.bounds.minX - left.bounds.maxX >= inset
                  }), labels.allSatisfy({
                      abs($0.bounds.height - labels[0].bounds.height) < labels[0].bounds.height * 0.18
                          && $0.text.contains(where: \.isLetter) && !$0.startsBullet
                  }) else { continue }

            var columns = labels.map { [$0] }
            var top = labels.map(\.bounds.minY).min()!
            var bottom = labels.map(\.bounds.maxY).max()!
            var edits: [Int: [TextLine]] = [:]
            if seed.count != labels.count { edits[index] = labels }
            var end = index + 1
            while end < rows.count {
                let row = rows[end]
                let y = row.map(\.bounds.minY).min()!
                if y - bottom > max(30, bodyHeight * 3)
                    || objects.contains(where: { $0.minY < y && $0.maxY > bottom }) { break }
                var pieces: [TextLine] = []
                for line in row {
                    let box = line.bounds
                    if starts.dropFirst().contains(where: { box.minX < $0 - inset && box.maxX > $0 + inset }),
                       let characters, probes < probeLimit {
                        probes += 1
                        pieces += splitColumnLine(line, characters: characters)
                    } else {
                        pieces.append(line)
                    }
                }
                var assignments: [Int] = []
                for piece in pieces {
                    let box = piece.bounds
                    guard let lane = starts.lastIndex(where: { $0 <= box.minX + inset }),
                          lane + 1 == starts.count || box.maxX <= starts[lane + 1] - inset else { break }
                    assignments.append(lane)
                }
                guard assignments.count == pieces.count else { break }
                if end == index + 1 {
                    // Independent starts must repeat. A multi-cell table row
                    // or a few distant words alone are insufficient evidence.
                    guard assignments.count == starts.count, Set(assignments).count == starts.count,
                          zip(pieces, assignments).allSatisfy({ abs($0.bounds.minX - starts[$1]) <= inset })
                    else { break }
                }
                for (piece, lane) in zip(pieces, assignments) {
                    columns[lane].append(piece)
                    bottom = max(bottom, piece.bounds.maxY)
                }
                if pieces.count != row.count { edits[end] = pieces }
                end += 1
            }
            guard end >= index + 2 else { continue }
            var headers = paired ? chartHeaders(in: columns) : columnHeaders(in: columns)
            guard !headers.isEmpty || (!paired && columns.allSatisfy(hasContinuousProse)) else {
                // Skip uniform grid rows, but reconsider a change in type.
                // A large label can sit above the actual column title.
                while start < end, rows[start].allSatisfy({
                    abs($0.bounds.height - labels[0].bounds.height) < labels[0].bounds.height * 0.08
                }) { start += 1 }
                continue
            }
            if !paired, !headers.isEmpty, index > consumed, let characters, probes < probeLimit {
                // A large label and its superscript can occupy separate PDF
                // lines just above a row of smaller column titles.
                var first = index
                while first > max(consumed, index - 3),
                      rows[first - 1].allSatisfy({ top - $0.bounds.maxY < labels[0].bounds.height * 1.6 }) {
                    first -= 1
                }
                let prior = rows[first..<index].flatMap { $0 }
                if prior.count <= starts.count * 3,
                   prior.contains(where: { $0.bounds.height > labels[0].bounds.height * 1.25 }) {
                    probes += 1
                    let titles = upperLabels(prior, above: labels, characters: characters)
                    if titles.count == starts.count {
                        for i in titles.indices {
                            columns[i].insert(titles[i], at: 0)
                            let box = titles[i].bounds
                            headers.append(ColumnHeader(bounds: box, introBottom: box.maxY))
                            top = min(top, box.minY)
                        }
                        for row in first..<index { edits[row] = [] }
                        edits[first] = titles
                    }
                }
            }
            let gutters = columns.dropLast().enumerated().compactMap { i, column -> CGFloat? in
                let left = column.map(\.bounds.maxX).max()!
                let right = columns[i + 1].map(\.bounds.minX).min()!
                return right - left >= inset ? (left + right) / 2 : nil
            }
            guard gutters.count == columns.count - 1 else { continue }
            let range = CGRect(x: 0, y: top - 0.5, width: size.width, height: bottom - top + 1)
                .intersection(CGRect(origin: .zero, size: size))
            guard !range.isEmpty, !objects.contains(where: { $0.intersects(range) }) else { continue }
            let band = PageReadingBand(bounds: range, gutters: gutters)
            flow.bands = replacingBands(flow.bands, with: band)
            flow.headers += headers
            replacements.merge(edits) { first, _ in first }
            start = end
            consumed = end
        }
        if !replacements.isEmpty {
            flow.lines = rows.indices.flatMap { replacements[$0] ?? rows[$0] }
        }
        return flow
    }

    /// Wrapped chart titles have matching margins and type above a field
    /// of much smaller ticks and values. Keep those values with their chart.
    private func chartHeaders(in columns: [[TextLine]]) -> [ColumnHeader] {
        var headers: [ColumnHeader] = []
        for column in columns {
            let a = column[0].bounds, b = column[1].bounds
            let plot = column.dropFirst(2)
            guard abs(a.height - b.height) < a.height * 0.15,
                  (0...a.height * 0.8).contains(b.minY - a.maxY),
                  column[1].text.contains(where: \.isLetter), column[1].text.last != ".",
                  Self.captionKind(column[0].text) == nil,
                  plot.allSatisfy({ $0.bounds.height < a.height * 0.8 }),
                  plot.lazy.filter({ $0.text.first?.isNumber == true }).prefix(5).count == 5,
                  let bottom = plot.map(\.bounds.maxY).max() else { return [] }
            headers.append(ColumnHeader(bounds: a.union(b), introBottom: bottom))
        }
        return headers
    }

    private func hasContinuousProse(_ column: [TextLine]) -> Bool {
        guard column.count >= 4 else { return false }
        let lane = Lane(minX: column[0].bounds.minX, maxX: column.map(\.bounds.maxX).max()!)
        guard lane.width > size.width * 0.13 else { return false }
        var run = 0
        var previous = -CGFloat.infinity
        for line in column {
            let box = line.bounds
            if box.minY - previous > box.height * 0.65 { run = 0 }
            run = !line.startsBullet && looksLikeProse(line, lane: lane) ? run + 1 : 0
            if run >= 4 { return true }
            previous = box.maxY
        }
        return false
    }

    private func columnHeaders(in columns: [[TextLine]]) -> [ColumnHeader] {
        var headers: [ColumnHeader] = []
        var larger: Bool?
        for column in columns {
            let title = column[0], a = title.bounds
            var box = a
            var count = 1
            for line in column.dropFirst().prefix(2) {
                let next = line.bounds
                guard abs(next.height - a.height) < a.height * 0.08,
                      abs(next.minX - a.minX) < 6, next.minY - box.maxY < a.height * 0.38,
                      next.minY >= box.maxY - 2, !line.startsBullet else { break }
                count += 1
                box = box.union(next)
            }
            guard count < column.count else { return [] }
            let lead = column[count], b = lead.bounds
            guard title.text.count < 64, column[count - 1].text.last != ".", Self.captionKind(title.text) == nil,
                  !lead.startsBullet, lead.text.first?.isNumber != true, lead.text.contains(where: \.isLetter),
                  lead.text.split(separator: " ").count >= 2 || lead.text.unicodeScalars.contains(where: \.isHanIdeograph),
                  b.minY - box.maxY >= a.height * (a.height > b.height ? 0.09 : 0.42),
                  abs(b.height - a.height) > a.height * 0.14,
                  larger == nil || larger == (a.height > b.height) else { return [] }
            larger = a.height > b.height
            var end = b.maxY
            for line in column.dropFirst(count + 1) {
                guard line.bounds.minY - end <= b.height * 0.5, !line.startsBullet,
                      abs(line.bounds.height - b.height) < b.height * 0.15 else { break }
                end = line.bounds.maxY
            }
            headers.append(ColumnHeader(bounds: box, introBottom: end))
        }
        return headers
    }

    private func upperLabels(_ lines: [TextLine], above labels: [TextLine],
                             characters: (CGRect) -> [SpatialCharacter]) -> [TextLine] {
        let region = lines.reduce(CGRect.null) { $0.union($1.bounds) }
        guard region.height < labels[0].bounds.height * 2.5,
              lines.reduce(0, { $0 + $1.text.count }) <= 120 else { return [] }
        var groups = Array(repeating: [SpatialCharacter](), count: labels.count)
        for glyph in characters(region.insetBy(dx: -0.5, dy: -0.5)) {
            guard let lane = labels.lastIndex(where: { $0.bounds.minX <= glyph.bounds.minX + 4 }) else { return [] }
            groups[lane].append(glyph)
        }
        var titles: [TextLine] = []
        for (group, label) in zip(groups, labels) {
            let box = group.reduce(CGRect.null) { $0.union($1.bounds) }
            guard abs(box.minX - label.bounds.minX) < 5, box.height > label.bounds.height * 1.25,
                  abs(box.maxY - label.bounds.minY) < label.bounds.height else { return [] }
            let ordered = group.sorted { $0.bounds.minX < $1.bounds.minX }
            var runs: [[SpatialCharacter]] = []
            for glyph in ordered {
                if let previous = runs.last?.last, previous.offset + previous.text.utf16.count == glyph.offset {
                    runs[runs.count - 1].append(glyph)
                } else {
                    runs.append([glyph])
                }
            }
            let text = runs.map(spatialText).joined(separator: " ")
            guard let title = TextLine(text: text, bounds: box) else { return [] }
            titles.append(title)
        }
        func words(_ items: [TextLine]) -> [Substring] { items.flatMap { $0.text.split(separator: " ") }.sorted() }
        return words(lines) == words(titles) ? titles : []
    }

    private func splitColumnLine(_ line: TextLine, characters: (CGRect) -> [SpatialCharacter]) -> [TextLine] {
        guard line.text.count <= 140 else { return [line] }
        let glyphs = characters(line.bounds.insetBy(dx: -0.5, dy: -0.5))
        var parts: [TextLine] = []
        var start = 0
        for i in glyphs.indices {
            let last = i + 1 == glyphs.count
            if !last, glyphs[i + 1].bounds.minX - glyphs[i].bounds.maxX < max(14, line.bounds.height * 1.4) { continue }
            let group = Array(glyphs[start...i])
            let bounds = group.reduce(CGRect.null) { $0.union($1.bounds) }
            guard let part = TextLine(text: spatialText(group), bounds: bounds,
                                      endsInSoftHyphen: last && line.endsInSoftHyphen) else { return [line] }
            parts.append(part)
            start = i + 1
        }
        // Never discard, duplicate or reorder text if the regional selection
        // also picked up characters from neighboring lines.
        return parts.count > 1 && parts.map(\.text).joined(separator: " ") == line.text ? parts : [line]
    }

    private func replacingBands(_ bands: [PageReadingBand], with replacement: PageReadingBand) -> [PageReadingBand] {
        var result: [PageReadingBand] = []
        let range = replacement.bounds
        for band in bands {
            let box = band.bounds
            guard box.maxY > range.minY, box.minY < range.maxY else { result.append(band); continue }
            if box.minY < range.minY {
                result.append(PageReadingBand(bounds: box.divided(atDistance: range.minY - box.minY, from: .minYEdge).slice,
                                              gutters: band.dividers))
            }
            if box.minY <= range.minY { result.append(replacement) }
            if box.maxY > range.maxY {
                result.append(PageReadingBand(bounds: box.divided(atDistance: range.maxY - box.minY, from: .minYEdge).remainder,
                                              gutters: band.dividers))
            }
        }
        return result
    }
}
