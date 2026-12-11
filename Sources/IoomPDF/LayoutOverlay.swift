import CoreGraphics
import CoreText
import Foundation

private struct LayoutMark {
    let number: Int?
    let label: String
    let color: CGColor
    let bounds: CGRect
    let caption: CGRect?
    let note: CGRect?
}

private let proseColor = CGColor(red: 0.12, green: 0.35, blue: 0.70, alpha: 1)
private let metadataColor = CGColor(red: 0.39, green: 0.22, blue: 0.64, alpha: 1)
private let objectColor = CGColor(red: 0.00, green: 0.41, blue: 0.34, alpha: 1)
private let equationColor = CGColor(red: 0.64, green: 0.32, blue: 0.06, alpha: 1)
private let bandColor = CGColor(red: 0.33, green: 0.40, blue: 0.48, alpha: 1)
private let marginColor = CGColor(red: 0.52, green: 0.24, blue: 0.21, alpha: 1)

extension PaperDocument {
    func drawLayoutOverlay(for article: PaperArticle, formulas: FormulaOCRResult?, to output: URL) throws {
        guard let consumer = CGDataConsumer(url: output as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw PaperError.encodingFailed }
        defer { context.closePDF() }
        let marks = layoutMarks(for: article, formulas: formulas)
        for index in 0..<pageCount {
            try autoreleasepool {
                let geometry = try geometry(at: index)
                var bounds = geometry.bounds
                let box = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
                context.beginPDFPage([kCGPDFContextMediaBox as String: box] as CFDictionary)
                defer { context.endPDFPage() }
                try geometry.draw(region: bounds, in: bounds, to: context)
                var overlay = LayoutDrawing(context: context, page: bounds, marks: marks[index])
                for (offset, band) in article.pages[index].readingBands.enumerated() {
                    overlay.band(band, number: offset + 1)
                }
                for mark in marks[index] { overlay.outline(mark) }
                for mark in marks[index] { overlay.labels(mark) }
            }
        }
    }
}

private func layoutMarks(for article: PaperArticle, formulas: FormulaOCRResult?) -> [[LayoutMark]] {
    var marks: [[LayoutMark]] = Array(repeating: [], count: article.pageCount)
    var number = 0
    func add(_ region: PaperRegion, _ label: String, _ color: CGColor,
             caption: CGRect? = nil, note: CGRect? = nil, readingOrder: Bool = true, continuation: Int? = nil) {
        if readingOrder, continuation == nil { number += 1 }
        marks[region.pageIndex].append(LayoutMark(number: readingOrder ? continuation ?? number : nil,
                                                  label: label, color: color,
                                                  bounds: region.bounds, caption: caption, note: note))
    }
    func addText(_ text: PaperText?, _ label: String, _ color: CGColor = metadataColor) {
        guard let text, let first = text.regions.first else { return }
        let rect = text.regions.filter { $0.pageIndex == first.pageIndex }
            .reduce(CGRect.null) { $0.union($1.bounds) }
        add(PaperRegion(pageIndex: first.pageIndex, bounds: rect), label, color)
    }

    for margin in article.margins ?? [] {
        let label: String
        switch margin.kind {
        case .header: label = "HEADER"
        case .footer: label = "FOOTER"
        case .boilerplate: label = "BOILERPLATE"
        case .pageNumber: label = "PAGE NUMBER"
        }
        add(margin.region, label, marginColor, readingOrder: false)
    }

    if let front = article.frontMatter {
        addText(front.title, "TITLE")
        addText(front.byline, "AUTHORS")
        var affiliationSources: [[PaperRegion]] = []
        for affiliation in front.affiliations ?? [] where !affiliationSources.contains(affiliation.name.regions) {
            addText(affiliation.name, "AFFILIATION")
            affiliationSources.append(affiliation.name.regions)
        }
        addText(front.authorNotes, "AUTHOR NOTE")
        addText(front.correspondence, "CONTACT")
        addText(front.publication, "PUBLICATION")
        addText(front.doi, "DOI")
        addText(front.abstract, "ABSTRACT")
        addText(front.keywords, "KEYWORDS")
    }
    let funding = (article.funding ?? []).flatMap(\.statement.regions)
    for item in article.publicationSidebar ?? [] {
        let label = item.regions.first.map { funding.contains($0) } == true ? "FUNDING" : "SIDEBAR"
        addText(item, label)
    }
    let primary = (article.sections ?? []).flatMap { ($0.blocks ?? []).map(\.region) }
    for (sectionIndex, section) in (article.sections ?? []).enumerated() {
        addText(section.heading, "HEADING", proseColor)
        for (blockIndex, item) in (section.blocks ?? []).enumerated() {
            let block = item.block
            let id = item.identifier?.split(separator: "-", maxSplits: 1).last.map { " \($0)" } ?? ""
            let label: String
            let color: CGColor
            switch block.kind {
            case .paragraph where funding.contains(item.region): (label, color) = ("FUNDING", metadataColor)
            case .paragraph: (label, color) = (section.kind == .references ? "REFERENCE" : "TEXT", proseColor)
            case .heading: (label, color) = ("HEADING", proseColor)
            case .figure: (label, color) = ("FIGURE" + id, objectColor)
            case .table: (label, color) = ("TABLE" + id, objectColor)
            case .algorithm: (label, color) = ("ALGORITHM" + id, objectColor)
            case .equation:
                let recognized = formulas?.display["\(sectionIndex):\(blockIndex)"]?.compactMap(\.number) ?? []
                let numbers = recognized.isEmpty ? (block.equationNumbers ?? []).map(\.value) : recognized
                label = "EQUATION" + numbers.map { " (\($0))" }.joined()
                color = equationColor
            case .byline: (label, color) = ("AUTHORS", metadataColor)
            case .affiliation: (label, color) = ("AFFILIATION", metadataColor)
            case .sidebar: (label, color) = (funding.contains(item.region) ? "FUNDING" : "SIDEBAR", metadataColor)
            case .footnote: (label, color) = ("FOOTNOTE", metadataColor)
            case .scannedPage: (label, color) = ("SCAN PREVIEW", metadataColor)
            }
            let linked = (item.references ?? []).compactMap { $0.note?.marker }
            let annotated = linked.isEmpty ? label : label + " / FN " + linked.joined(separator: ", ")
            add(item.region, annotated, color, caption: block.captionBounds, note: block.noteBounds)
            for region in item.regions.dropFirst() where !primary.contains(region) {
                add(region, "CONTINUED", color, continuation: number)
            }
        }
    }
    let noteLinks = Dictionary(uniqueKeysWithValues: (article.footnoteLinks ?? []).map { ($0.index, $0) })
    for (index, note) in (article.footnotes ?? []).enumerated() {
        let label = noteLinks[index].map { "FOOTNOTE \($0.marker)" } ?? "FOOTNOTE"
        addText(note, label)
    }
    return marks
}

private struct LayoutDrawing {
    let context: CGContext
    let page: CGRect
    private let content: [CGRect]
    private var occupied: [CGRect] = []

    init(context: CGContext, page: CGRect, marks: [LayoutMark]) {
        self.context = context
        self.page = page
        self.content = marks.flatMap { [$0.bounds, $0.caption, $0.note].compactMap { $0 } }.map {
            CGRect(x: $0.minX, y: page.maxY - $0.maxY, width: $0.width, height: $0.height)
        }
    }

    mutating func band(_ band: PageReadingBand, number: Int) {
        let rect = quartz(band.bounds)
        context.saveGState()
        context.setLineWidth(0.65)
        context.setLineDash(phase: 0, lengths: [3, 3])
        context.setStrokeColor(bandColor.copy(alpha: 0.58) ?? bandColor)
        if band.bounds.minY > 0.5 {
            line(from: CGPoint(x: 6, y: rect.maxY), to: CGPoint(x: page.maxX - 6, y: rect.maxY))
        }
        if let gutter = band.gutter {
            line(from: CGPoint(x: gutter, y: rect.minY + 1), to: CGPoint(x: gutter, y: rect.maxY - 1))
        }
        context.restoreGState()
        let anchor = CGRect(x: 3, y: max(2, rect.maxY - 16), width: 1, height: 11)
        tag("BAND \(number) / \(band.gutter == nil ? "1 COL" : "2 COL")", near: anchor, color: bandColor)
    }

    func outline(_ mark: LayoutMark) {
        let bounds = quartz(mark.bounds).intersection(page)
        stroke(bounds, color: mark.color, dashed: mark.number == nil)
        for accessory in [mark.caption, mark.note].compactMap({ $0 }) {
            let child = quartz(accessory).intersection(page)
            stroke(child, color: mark.color, dashed: true)
            if child.isFiniteRegion, bounds.isFiniteRegion, !child.intersects(bounds) {
                let x = max(bounds.minX, min(bounds.maxX, child.midX))
                context.setStrokeColor(mark.color)
                context.setLineWidth(0.65)
                let y = child.midY > bounds.midY ? bounds.maxY : bounds.minY
                let edge = child.midY > bounds.midY ? child.minY : child.maxY
                line(from: CGPoint(x: x, y: y), to: CGPoint(x: child.midX, y: edge))
            }
        }
    }

    mutating func labels(_ mark: LayoutMark) {
        let abbreviated: String?
        switch mark.label {
        case "SIDEBAR": abbreviated = "SIDE"
        case "FUNDING": abbreviated = "FUND"
        case "AFFILIATION": abbreviated = "AFFIL"
        case "REFERENCE": abbreviated = "REF"
        default: abbreviated = nil
        }
        let prefix = mark.number.map { "\($0) " } ?? ""
        tag(prefix + mark.label, near: quartz(mark.bounds), color: mark.color,
            compact: abbreviated.map { prefix + $0 })
        if let number = mark.number {
            if let caption = mark.caption { tag("CAP > \(number)", near: quartz(caption), color: mark.color) }
            if let note = mark.note { tag("NOTE > \(number)", near: quartz(note), color: mark.color) }
        }
    }

    private func quartz(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: page.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func stroke(_ rect: CGRect, color: CGColor, dashed: Bool) {
        guard rect.isFiniteRegion else { return }
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(0.85)
        if dashed { context.setLineDash(phase: 0, lengths: [3, 2]) }
        context.stroke(rect)
        context.restoreGState()
    }

    private func line(from start: CGPoint, to end: CGPoint) {
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
    }

    private mutating func tag(_ text: String, near box: CGRect, color: CGColor, compact: String? = nil) {
        guard box.isFiniteRegion else { return }
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 7.4, nil)
        func glyphs(for value: String) -> CTLine {
            let string = NSAttributedString(string: value, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ])
            return CTLineCreateWithAttributedString(string as CFAttributedString)
        }
        let height: CGFloat = 11
        let safe = page.insetBy(dx: 2, dy: 2)
        func placements(for line: CTLine) -> [CGRect] {
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up) + 6
            let options = [CGPoint(x: box.minX - width - 2, y: box.maxY - height),
                           CGPoint(x: box.maxX + 2, y: box.maxY - height),
                           CGPoint(x: box.minX, y: box.maxY + 1),
                           CGPoint(x: box.maxX - width, y: box.maxY + 1),
                           CGPoint(x: box.minX, y: box.minY - height - 1),
                           CGPoint(x: box.maxX - width, y: box.minY - height - 1),
                           CGPoint(x: box.minX, y: box.maxY - height)]
            return options.map { CGRect(origin: $0, size: CGSize(width: width, height: height)) }
        }
        func collision(_ frame: CGRect) -> CGFloat {
            let areas = content.lazy.map { $0.intersection(frame) }.filter(\.isFiniteRegion)
            return areas.reduce(0) { $0 + $1.width * $1.height }
        }
        let full = glyphs(for: text)
        var candidates = placements(for: full).map { (frame: $0, line: full) }
        if let compact {
            let short = glyphs(for: compact)
            candidates.append(contentsOf: placements(for: short).map { (frame: $0, line: short) })
        }
        let available = candidates.filter { placement in
            safe.contains(placement.frame) && !occupied.contains { $0.intersects(placement.frame) }
        }
        let fallback = CGRect(x: safe.minX, y: max(safe.minY, min(box.maxY, safe.maxY - height)),
                              width: placements(for: full)[0].width, height: height)
        let placed = available.first { collision($0.frame) == 0 }
            ?? available.min { collision($0.frame) < collision($1.frame) }
            ?? (frame: fallback, line: full)
        let frame = placed.frame
        occupied.append(frame.insetBy(dx: -0.5, dy: -0.5))
        context.saveGState()
        context.setFillColor(color)
        context.fill(frame)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: frame.minX + 3, y: frame.minY + 2.7)
        CTLineDraw(placed.line, context)
        context.restoreGState()
    }
}
