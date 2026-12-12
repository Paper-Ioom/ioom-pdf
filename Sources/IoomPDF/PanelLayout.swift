import CoreGraphics
import Foundation

extension PageLayout {
    /// Folded brochures can have a different top margin on each panel.
    /// Require separate stacks of display text and uninterrupted gutters.
    func panelBand(in text: [TextLine]) -> PageReadingBand? {
        guard size.width > size.height, text.count >= 9 else { return nil }
        let display = text.filter {
            $0.bounds.minY < size.height * 0.24 && $0.bounds.height > bodyHeight * 1.65
                && $0.text.first?.isUppercase == true && !$0.text.contains(where: \.isLowercase)
        }
        guard display.count >= 6 else { return nil }
        for count in 3...4 {
            let width = size.width / CGFloat(count)
            let band = PageReadingBand(bounds: CGRect(origin: .zero, size: size),
                                       gutters: (1..<count).map { CGFloat($0) * width })
            guard text.allSatisfy({ band.column(for: $0.bounds) != nil }) else { continue }
            if (0..<count).allSatisfy({ index in
                let center = (CGFloat(index) + 0.5) * width
                return display.lazy.filter { abs($0.bounds.midX - center) < width * 0.085 }.prefix(2).count == 2
            }) { return band }
        }
        return nil
    }

    func panelLayout(band: PageReadingBand, characters: ((CGRect) -> [SpatialCharacter])?) -> ColumnLayout {
        var flow = ColumnLayout(lines: [], bands: [band])
        var probes = 0
        let width = size.width / CGFloat(band.columnCount)
        for index in 0..<band.columnCount {
            let center = width * (CGFloat(index) + 0.5)
            var consumed = 0
            var title = CGRect.null
            var previous: TextLine?
            func finishTitle() {
                if !title.isNull { flow.headers.append(ColumnHeader(bounds: title, introBottom: title.maxY)) }
                title = .null
            }
            // Work from the merged lines so that a change of typeface in the
            // middle of a word does not produce two separate display rows.
            let merged = lines.filter { band.column(for: $0.bounds) == index }
            for line in merged {
                let box = line.bounds
                guard box.minY < size.height * 0.4, abs(box.midX - center) < width * 0.09,
                      box.height > bodyHeight * 1.3, !line.text.contains(where: \.isLowercase),
                      line.text.contains(where: \.isUppercase) || line.text == "&" else { break }
                if let previous {
                    let gap = box.minY - previous.bounds.maxY
                    if gap > bodyHeight || gap > 3 && box.height < previous.bounds.height * 0.8 {
                        finishTitle()
                    }
                }
                title = title.union(box)
                previous = line
                let words = line.text.split(separator: " ")
                if let characters, probes < 6, words.count >= 3, words.contains(where: { $0.count == 1 }) {
                    probes += 1
                    flow.lines.append(recoverTracking(line, glyphs: characters(box.insetBy(dx: -0.5, dy: -0.5))))
                } else {
                    flow.lines.append(line)
                }
                consumed += 1
            }
            finishTitle()
            let rest = merged.dropFirst(consumed)
            flow.lines += rest
            // Several outdented labels introducing indented lists in the same
            // panel are subheads even when the list markers are vector paths.
            let labels = zip(rest, rest.dropFirst()).compactMap { line, next -> CGRect? in
                guard line.text.hasSuffix(":"), line.text.count <= 48,
                      next.bounds.minX - line.bounds.minX > bodyHeight,
                      next.bounds.minY - line.bounds.maxY < bodyHeight else { return nil }
                return line.bounds
            }
            if labels.count >= 2 {
                flow.headers += labels.map { ColumnHeader(bounds: $0, introBottom: $0.maxY) }
            }
        }
        return flow
    }

    /// Only change spaces when the PDF glyphs reproduce the entire heading.
    private func recoverTracking(_ line: TextLine, glyphs: [SpatialCharacter]) -> TextLine {
        guard glyphs.count >= 5, glyphs.map(\.text).joined() == line.text.filter({ !$0.isWhitespace }) else { return line }
        let gaps = zip(glyphs, glyphs.dropFirst()).map { $1.bounds.minX - $0.bounds.maxX }
        let tracking = max(0, gaps.sorted()[gaps.count / 2])
        let threshold = tracking + line.bounds.height * 0.18
        guard gaps.contains(where: { $0 > threshold }), !gaps.contains(where: { $0 < -line.bounds.height * 0.25 })
        else { return line }
        var value = glyphs[0].text
        for (gap, glyph) in zip(gaps, glyphs.dropFirst()) {
            if gap > threshold { value += " " }
            value += glyph.text
        }
        return TextLine(text: value, bounds: line.bounds) ?? line
    }

    /// A narrow outside rail may have too few long lines for the normal
    /// two-column detector. Require a persistent blank strip next to prose.
    func sidebarBand(in text: [TextLine]) -> PageReadingBand? {
        guard size.height > size.width, text.count >= 16 else { return nil }
        let right = text.filter { $0.bounds.minX > size.width * 0.70 && $0.bounds.width < size.width * 0.22 }
        guard right.count >= 6, let x = right.map(\.bounds.minX).min(),
              right.filter({ abs($0.bounds.minX - x) < 4 }).count >= 6,
              let top = right.map(\.bounds.minY).min(), let bottom = right.map(\.bounds.maxY).max(),
              bottom - top > size.height * 0.3 else { return nil }
        let body = text.filter { $0.bounds.midY >= top && $0.bounds.minX < x }
        guard body.lazy.filter({ $0.bounds.width > size.width * 0.4 }).prefix(6).count == 6,
              let edge = body.map(\.bounds.maxX).max(), x - edge > size.width * 0.05 else { return nil }
        return PageReadingBand(bounds: CGRect(x: 0, y: top, width: size.width, height: size.height - top),
                               gutter: (x + edge) * 0.5)
    }
}
