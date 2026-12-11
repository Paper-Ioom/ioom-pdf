import CoreGraphics
import Foundation

struct PublicationSidebar {
    let body: [TextLine]
    let blocks: [PaperBlock]

    private static let label = try! NSRegularExpression(
        pattern: #"^(Open Access)$|^(Citation|Editor|Published|Copyright|Funding|Competing Interests|Data Availability)\s*[:：]"#,
        options: [.caseInsensitive]
    )

    static func extract(from lines: [TextLine], size: CGSize,
                        characters: (CGRect) -> [SpatialCharacter]) -> PublicationSidebar? {
        let labels = lines.filter {
            $0.bounds.minX < size.width * 0.2 && heading(in: $0.text) != nil
        }
        guard let left = labels.map(\.bounds.minX).min(), let top = labels.map(\.bounds.minY).min(),
              let lastLabel = labels.map(\.bounds.maxY).max() else { return nil }
        let narrowLabels = labels.filter { $0.bounds.width < size.width * 0.31 }
        let fullSidebar = Set(narrowLabels.compactMap { heading(in: $0.text) }).count >= 3
        let continuation = top < size.height * 0.25 && labels.allSatisfy { line in
            guard let seed = heading(in: line.text) else { return false }
            return seed.hasPrefix("competing interests") || seed.hasPrefix("data availability") || seed.hasPrefix("funding")
        }
        guard fullSidebar || continuation else { return nil }

        let sampleBottom = max(lastLabel, top + size.height * 0.17)
        let mainStarts = lines.filter {
            $0.bounds.minX > left + size.width * 0.16 && $0.bounds.width > size.width * 0.40
                && $0.bounds.midY >= top && $0.bounds.midY <= sampleBottom
        }.map(\.bounds.minX).sorted()
        guard mainStarts.count >= 5 else { return nil }
        let mainLeft = mainStarts[mainStarts.count / 5]
        guard mainLeft - left > size.width * 0.19 else { return nil }
        let sideBottom = fullSidebar ? size.height * 0.93 : min(size.height * 0.60, lastLabel + size.height * 0.11)
        let narrow = lines.filter {
            $0.bounds.minY >= top - 2 && $0.bounds.maxY <= sideBottom
                && $0.bounds.minX < left + 29 && $0.bounds.maxX < mainLeft - 4
        }
        if fullSidebar && narrow.count < 5 { return nil }
        let edge = narrow.map(\.bounds.maxX).max() ?? left
        let end = max(lastLabel, narrow.map(\.bounds.maxY).max() ?? 0)
        let gutter = edge - left >= size.width * 0.13 ? (edge + mainLeft) / 2 : mainLeft - 7

        var body: [TextLine] = []
        var sidebar: [TextLine] = []
        for line in lines {
            let box = line.bounds
            guard box.midY >= top && box.midY <= end, box.minX < left + 29 else {
                body.append(line)
                continue
            }
            if box.maxX <= gutter {
                sidebar.append(line)
            } else {
                // PDFKit sometimes returns a single line spanning both lanes.
                let glyphs = characters(box)
                let aside = lineFrom(glyphs.filter { $0.bounds.midX < gutter })
                let main = lineFrom(glyphs.filter { $0.bounds.midX >= gutter })
                guard let aside, let main else { return nil }
                sidebar.append(aside)
                body.append(main)
            }
        }

        let ordered = sidebar.sorted { $0.bounds.midY < $1.bounds.midY }
        let reflow = WordReflow(ordered.map(\.text))
        var groups: [[TextLine]] = []
        for line in ordered {
            if groups.isEmpty || heading(in: line.text) != nil {
                groups.append([line])
            } else {
                groups[groups.count - 1].append(line)
            }
        }
        let blocks = groups.map { rows in
            PaperBlock(.sidebar, bounds: rows.reduce(CGRect.null) { $0.union($1.bounds) }, text: reflow.join(rows))
        }
        return PublicationSidebar(body: body, blocks: blocks)
    }

    private static func heading(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = label.firstMatch(in: text, range: range),
              let prefix = Range(match.range, in: text) else { return nil }
        return text[prefix].lowercased()
    }

    private static func lineFrom(_ glyphs: [SpatialCharacter]) -> TextLine? {
        let bounds = glyphs.reduce(CGRect.null) { $0.union($1.bounds) }
        return TextLine(text: spatialText(glyphs), bounds: bounds)
    }
}
