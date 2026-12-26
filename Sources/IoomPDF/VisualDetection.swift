import CoreGraphics
import Foundation

private let captionPattern = try! NSRegularExpression(
    pattern: #"^(Figure|Fig\.?|Table|Algorithm)\s+([A-Z]?\d+(?:\.\d+)*[a-z]?|[IVXLCDM]+)(?:\s*[:.](?:\s|$)|\s*：|(?<=\d)$)"#,
    options: .caseInsensitive
)
private let chineseCaption = try! NSRegularExpression(pattern: #"^(图|表|算法)\s*\d+(?:\.\d+)*[a-z]?(?=\s|[:：]|$)"#,
                                                     options: .caseInsensitive)
private let unnumberedTableCaption = try! NSRegularExpression(pattern: #"^Table\s*[:：]"#, options: .caseInsensitive)
private let algorithmPattern = try! NSRegularExpression(
    pattern: #"^Algorithm\s+\d+(?:\.\d+)*\s+(?=\p{Lu}|\p{Ll}[-‐]\p{Lu})"#
)
private let noteLabel = try! NSRegularExpression(pattern: #"^(?:Notes?|Source|注|来源)\s*[:：.]\s*\S"#,
                                                options: .caseInsensitive)
private let numberedStep = try! NSRegularExpression(pattern: #"^(\d{1,3}):"#)
private let followingSection = try! NSRegularExpression(pattern: #"^(?:[A-Z]\.|[0-9]+\.)(?:[0-9]+\.)*\s+\p{Lu}"#)
private let panelLabel = try! NSRegularExpression(pattern: #"^[（(]([a-z])[）)]\s*\S"#)
private let fullInkDrawing = NSLock()

private struct Caption {
    let kind: PaperBlock.Kind
    let indices: [Int]
    let bounds: CGRect
    let text: String
    let column: Int?
}

private struct VisualCandidate {
    let bounds: CGRect
    let score: CGFloat
    var useCropOnly = false
}

extension PageLayout {
    func findVisuals(geometry: PageGeometry, scan: CGImage? = nil, cellText: ((CGRect) -> String?)?,
                     characters: ((CGRect) -> [SpatialCharacter])?,
                     tableCharacters: ((CGRect) -> [SpatialCharacter])?, hasContentsTitle: Bool,
                     marks: () -> PDFTableMarks,
                     rasterResources: PDFRasterResources? = nil,
                     analysis: PDFOpaqueMaskAnalysis.Reader? = nil) throws -> [PaperBlock] {
        let matches: [(index: Int, kind: PaperBlock.Kind)] = lines.indices.compactMap { index in
            guard let kind = Self.captionKind(lines[index].text), !continuesProse(at: index) else { return nil }
            return (index: index, kind: kind)
        }
        var visuals: [PaperBlock] = []
        var equationBlocks: [PaperBlock]?
        var vectorRules: PDFGridRules?
        var grids: [TableGrid]?
        func rules() -> PDFGridRules {
            if let vectorRules { return vectorRules }
            let result = PDFGridRules(on: geometry)
            vectorRules = result
            return result
        }
        func ruledGrids() -> [TableGrid] {
            if let grids { return grids }
            let result = TableGrid.ruled(from: rules())
            grids = result
            return result
        }
        let starts = Set(matches.map(\.index))
        let captions = matches.map { caption(at: $0.index, kind: $0.kind, starts: starts) }
        var assigned = Set<Int>()
        if !captions.isEmpty {
            let resources = rasterResources ?? PDFRasterResources.estimate(geometry.page)
            let regional = resources.needsTiledRendering
            let images = regional && captions.contains(where: { $0.kind == .figure })
                ? PDFImagePlacements.largeImages(on: geometry) : []
            var inkGeometry = geometry
            var canDrawWholePage = false
            let drawingPage = analysis?.drawingPage(for: geometry)
            defer { withExtendedLifetime(drawingPage) {} }
            if let drawingPage, let alternate = try? PageGeometry(reference: drawingPage.page,
                                                                 index: geometry.page.pageNumber - 1),
               alternate.size == geometry.size, alternate.pdfToQuartz == geometry.pdfToQuartz {
                inkGeometry = alternate
                canDrawWholePage = drawingPage.canDrawWholePage
            }
            let ink: InkMap
            if regional, canDrawWholePage {
                // Avoid overlapping the native decode buffers of two whole-page draws.
                ink = try fullInkDrawing.withLock {
                    try autoreleasepool { try InkMap(geometry: inkGeometry) }
                }
            } else {
                ink = try InkMap(geometry: inkGeometry, regional: regional, imageBounds: images)
            }
            let captionLines = Set(captions.flatMap(\.indices))
            // A chart can be close enough to a ruled table to share an ink band.
            // Locate tables first so the chart search stops at the table edge.
            var tables: [Int: [VisualCandidate]] = [:]
            for (index, caption) in captions.enumerated() where caption.kind == .table {
                tables[index] = visualCandidates(for: caption, ink: ink, images: images,
                                                 captions: captions, captionLines: captionLines)
            }
            let tableFrames = tables.values.compactMap { $0.count == 1 ? $0.first?.bounds : nil }
            let candidates = captions.enumerated().map { index, caption -> (caption: Caption, regions: [VisualCandidate]) in
                if caption.kind == .algorithm,
                   let boxed = boxedAlgorithm(for: caption, ink: ink, captions: captions, cellText: cellText)
                        ?? algorithmAboveCaption(caption, captions: captions) {
                    return (boxed.caption, [VisualCandidate(bounds: boxed.bounds, score: 0)])
                }
                let regions = tables[index] ??
                    visualCandidates(for: caption, ink: ink, images: images, captions: captions,
                                     captionLines: captionLines, tableFrames: tableFrames)
                if regions.isEmpty, caption.kind == .table,
                   let panels = panelTable(for: caption, ink: ink, captions: captions) {
                    return (caption, [VisualCandidate(bounds: panels, score: 0, useCropOnly: true)])
                }
                return (caption, regions)
            }
            // Assign the captions with fewer plausible matches first. Adjacent captions
            // can otherwise claim the same table when their preferred directions differ.
            for group in candidates.sorted(by: { $0.regions.count < $1.regions.count }) {
                guard let found = group.regions.first(where: { candidate in
                    !visuals.contains { $0.bounds.intersection(candidate.bounds).isFiniteRegion }
                }) else { continue }
                let caption = group.caption
                var bounds = found.bounds
                if caption.kind == .figure, !found.useCropOnly,
                   let trimmed = separateFigureText(in: bounds, caption: caption, ink: ink, marks: marks) {
                    bounds = trimmed.frame
                    if let title = trimmed.title { visuals.append(title) }
                }
                if caption.kind == .table, !found.useCropOnly, let rule = ink.horizontalRules(in: bounds).last,
                   rule - bounds.minY > bodyHeight * 2,
                   sourceLines.contains(where: { line in
                       guard bounds.contains(line.bounds.center), line.bounds.minY > rule + 2 else { return false }
                       let range = NSRange(line.text.startIndex..., in: line.text)
                       if followingSection.firstMatch(in: line.text, range: range) != nil { return true }
                       let han = line.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(12).count
                       return han >= 2 && (headingLevel(for: line, canBeTitle: false) != nil
                           || (han >= 12 && line.bounds.width >= fullWidth.width * 0.72))
                   }) {
                    bounds.size.height = min(bounds.maxY, rule + 2) - bounds.minY
                }
                let note = caption.kind == .table ? tableNote(near: bounds, caption: caption) : nil
                if let note, note.bounds.minY < bounds.maxY {
                    bounds.size.height = note.bounds.minY - bounds.minY - 1
                }
                var table: PaperTable?
                var textRows: [[String]]?
                if caption.kind == .table, !found.useCropOnly {
                    if let characters = tableCharacters ?? characters {
                        let glyphs = characters(bounds)
                        table = recognizeTable(in: bounds, ink: ink, characters: glyphs, marks: marks(),
                                               ruledGrids: ruledGrids)
                        if table == nil, !glyphs.isEmpty,
                           let compact = compactCaptionedTable(in: bounds, glyphs: glyphs, rules: rules(), marks: marks()) {
                            bounds = compact.frame
                            table = compact.table
                        }
                    }
                    textRows = table?.rectangularRows ?? cellText.flatMap { simpleTable(in: bounds, ink: ink, cellText: $0) }
                }
                let steps = caption.kind == .algorithm
                    ? algorithmLines(in: bounds, readingCharacters: characters) : nil
                visuals.append(PaperBlock(caption.kind, bounds: bounds, text: caption.text,
                                          captionBounds: caption.bounds, tableRows: textRows,
                                          note: note?.text, noteBounds: note?.bounds, algorithmLines: steps, table: table))
                if let index = caption.indices.first { assigned.insert(index) }
            }
        }
        if let tableCharacters, sourceLines.count >= 2 {
            var occupied = visuals.flatMap { [$0.bounds, $0.noteBounds].compactMap { $0 } }
                + captions.map(\.bounds)
            func append(_ grid: TableGrid, glyphs: [SpatialCharacter]? = nil) {
                let bounds = grid.bounds
                guard bounds.minY >= topLimit - 2, bounds.maxY <= bottomLimit + 2,
                      !occupied.contains(where: { bounds.intersection($0).isFiniteRegion }),
                      sourceLines.lazy.filter({ bounds.contains($0.bounds.center) }).prefix(2).count == 2,
                      let table = recognizeTable(on: grid, characters: glyphs ?? tableCharacters(bounds), marks: marks)
                else { return }
                let caption = nearbyTableCaption(for: bounds, from: captions, assigned: assigned)
                let note = caption.flatMap { tableNote(near: bounds, caption: $0) }
                visuals.append(PaperBlock(.table, bounds: bounds, text: caption?.text,
                                          captionBounds: caption?.bounds, tableRows: table.rectangularRows,
                                          note: note?.text, noteBounds: note?.bounds, table: table))
                if let index = caption?.indices.first { assigned.insert(index) }
                if let note { occupied.append(note.bounds) }
                occupied.append(bounds)
            }
            for grid in ruledGrids() { append(grid) }
            if !hasContentsTitle {
                // Numbered equations can also align in columns. Reserve their regions
                // before searching for borderless tables among the remaining text.
                let display = equations(outside: visuals, scan: scan, marks: marks)
                occupied += display.map(\.bounds)
                for window in alignedTableWindows(excluding: occupied) {
                    let glyphs = tableCharacters(window).filter { glyph in
                        !occupied.contains { $0.contains(glyph.bounds.center) }
                    }
                    for grid in alignedTableGrids(in: glyphs) { append(grid, glyphs: glyphs) }
                }
                equationBlocks = display
            }
        }
        return visuals + (equationBlocks ?? equations(outside: visuals, scan: scan, marks: marks))
    }

    /// A loose ink band can bridge the whitespace to a title. Only trim its
    /// outer edge, and only if the remaining ink still supports a figure.
    private func separateFigureText(in frame: CGRect, caption: Caption, ink: InkMap,
                                    marks: () -> PDFTableMarks) -> (frame: CGRect, title: PaperBlock?)? {
        guard frame.height > bodyHeight * 6 else { return nil }
        let inside = lines.filter { frame.contains($0.bounds.center) }
        guard !inside.isEmpty else { return nil }
        var region = frame
        var title: PaperBlock?
        if caption.bounds.minY >= frame.maxY {
            let first = inside[0], a = first.bounds
            // A short prose sample may have limited the original search to
            // one side of a centered title. Check the opposite side as well.
            if split == nil, abs(a.midX - size.width / 2) < bodyHeight,
               a.minX < frame.minX || a.maxX > frame.maxX {
                let reflected = frame.offsetBy(dx: 2 * (a.midX - frame.midX), dy: 0)
                // Allow for optical centering and side bearings before
                // recomputing the tight ink bounds.
                region = frame.union(reflected).insetBy(dx: -bodyHeight, dy: 0)
                    .intersection(CGRect(origin: .zero, size: size))
            }
            guard a.minY <= frame.minY + 5, a.height >= bodyHeight * 1.18,
                  a.width > region.width * 0.47, abs(a.midX - region.midX) < bodyHeight,
                  first.text.first?.isUppercase == true, first.text.split(separator: " ").count >= 3,
                  isTitleCandidate(first) else { return nil }
            var rows = [first]
            if inside.count > 1 {
                let b = inside[1].bounds
                if abs(a.midX - b.midX) < bodyHeight, abs(a.height - b.height) < 1.5,
                   (0...bodyHeight * 0.65).contains(b.minY - a.maxY) { rows.append(inside[1]) }
            }
            let box = rows.reduce(CGRect.null) { $0.union($1.bounds) }
            // Glyph descenders and raster rounding can extend a few points
            // past PDFKit's line box. Require a real white gap after that ink.
            let tolerance = max(3, a.height * 0.22)
            guard inside.dropFirst(rows.count).first.map({ $0.bounds.minY - box.maxY > bodyHeight }) ?? true,
                  let start = ink.bands(in: region, joiningGap: 5).first(where: { $0.maxY > box.maxY + tolerance })?.minY,
                  start > box.maxY + 5, start - box.maxY < bodyHeight * 3 else { return nil }
            region = region.divided(atDistance: start - region.minY - 2, from: .minYEdge).remainder
            title = PaperBlock(.heading, bounds: box, text: joinProse(rows), headingLevel: 2)
        } else {
            // A numbered section under a chart can also be preceded by the
            // first paragraph of a new two-column band.
            guard let heading = inside.last(where: { line in
                line.bounds.minY > frame.midY && line.bounds.height >= bodyHeight * 0.9
                    && line.text.first?.isNumber == true && line.text.count >= 14
                    && line.text.range(of: #"^\d+(?:\.\d+)+\.?\s+\p{Lu}"#, options: .regularExpression) != nil
            }), marks().dominantFont(in: heading.bounds)?.bold == true else { return nil }
            var end = heading.bounds.minY
            if let split, caption.column == nil {
                let prose = inside.filter { $0.bounds.minY < end && $0.bounds.minY > frame.midY
                    && $0.bounds.height >= bodyHeight * 0.95 && $0.text.count >= 30 }
                if prose.contains(where: { $0.bounds.maxX < split }), prose.contains(where: { $0.bounds.minX > split }) {
                    end = prose.map(\.bounds.minY).min() ?? end
                }
            }
            region.size.height = end - frame.minY - 1
        }
        let remaining = ink.bands(in: region, joiningGap: 25)
        guard region.height > frame.height * 0.5, remaining.count == 1, let band = remaining.first,
              band.height > region.height * 0.7,
              ink.hasFigureEvidence(in: band, text: inside.filter { band.contains($0.bounds.center) }) else { return nil }
        return (band.insetBy(dx: -2, dy: -2).intersection(region), title)
    }

    private func nearbyTableCaption(for bounds: CGRect, from captions: [Caption], assigned: Set<Int>) -> Caption? {
        let nearby = captions.compactMap { caption -> (Caption, CGFloat)? in
            guard caption.kind == .table, let index = caption.indices.first, !assigned.contains(index) else { return nil }
            let overlap = min(bounds.maxX, caption.bounds.maxX) - max(bounds.minX, caption.bounds.minX)
            let top = min(bounds.maxY, caption.bounds.maxY)
            let bottom = max(bounds.minY, caption.bounds.minY)
            let distance = bottom - top
            guard overlap >= min(bounds.width, caption.bounds.width) * 0.45,
                  distance >= 0, distance <= max(22, bodyHeight * 2.4),
                  !sourceLines.contains(where: { line in
                      line.bounds.midY > top + 1 && line.bounds.midY < bottom - 1
                          && line.bounds.midX > bounds.minX && line.bounds.midX < bounds.maxX
                  }) else { return nil }
            return (caption, distance)
        }
        return nearby.min(by: { $0.1 < $1.1 })?.0
    }

    private func tableNote(near bounds: CGRect, caption: Caption) -> TextLine? {
        guard let index = lines.firstIndex(where: { line in
            let box = line.bounds
            let followsTable = box.minY > bounds.minY + 16 && !box.intersects(caption.bounds)
            let nearBottom = box.minY >= bounds.maxY - bodyHeight * 2.2
                && box.minY < max(bounds.maxY, caption.bounds.maxY) + bodyHeight * 2
            return followsTable && nearBottom
                && (caption.column == nil || column(for: box) == caption.column)
                && abs(box.minX - min(bounds.minX, caption.bounds.minX)) < 21
                && line.bounds.height < bodyHeight * 1.1
                && noteLabel.firstMatch(in: line.text, range: NSRange(line.text.startIndex..., in: line.text)) != nil
        }) else { return nil }
        let first = lines[index]
        var rect = first.bounds
        var rows = [first]
        for line in lines.dropFirst(index + 1) where column(for: line.bounds) == column(for: first.bounds) {
            if rows.count >= 4 || line.bounds.minY - rect.maxY > max(4, first.bounds.height * 0.55)
                || line.bounds.height > first.bounds.height * 1.12
                || abs(line.bounds.minX - first.bounds.minX) > 12
                || rows.last?.text.hasSuffix(".") == true { break }
            rect = rect.union(line.bounds)
            rows.append(line)
        }
        return TextLine(text: joinProse(rows), bounds: rect)
    }

    static func captionKind(_ text: String) -> PaperBlock.Kind? {
        // All Latin caption labels start with Fi, Ta or Al. Most prose and equation
        // fragments can skip the regular expressions entirely.
        let bytes = text.utf8
        guard let first = bytes.first else { return nil }
        if first < 128, let second = bytes.dropFirst().first, second < 128 {
            switch (Unicode.Scalar(first | 32), Unicode.Scalar(second | 32)) {
            case ("f", "i"), ("t", "a"), ("a", "l"): break
            default: return nil
            }
        }
        let range = NSRange(text.startIndex..., in: text)
        if let match = captionPattern.firstMatch(in: text, range: range)
            ?? chineseCaption.firstMatch(in: text, range: range),
           let label = Range(match.range(at: 1), in: text) {
            switch text[label].lowercased() {
            case "table", "表": return .table
            case "algorithm", "算法": return .algorithm
            default: return .figure
            }
        }
        if unnumberedTableCaption.firstMatch(in: text, range: range) != nil { return .table }
        return algorithmPattern.firstMatch(in: text, range: range) == nil ? nil : .algorithm
    }

    private func continuesProse(at index: Int) -> Bool {
        let anchor = lines[index]
        let column = column(for: anchor.bounds)
        let lane = column.map { columns[$0] } ?? fullWidth
        guard looksLikeProse(anchor, lane: lane) else { return false }
        let nearby = lines[..<index].reversed().first { line in
            self.column(for: line.bounds) == column && anchor.bounds.midY - line.bounds.midY > bodyHeight * 0.63
        }
        guard let previous = nearby,
              anchor.bounds.minY - previous.bounds.maxY <= max(4, bodyHeight * 0.45),
              abs(anchor.bounds.minX - previous.bounds.minX) < 12,
              looksLikeProse(previous, lane: lane), Self.captionKind(previous.text) == nil else { return false }
        return previous.text.last.map { !".!?".contains($0) } ?? false
    }

    private func caption(at index: Int, kind: PaperBlock.Kind, starts: Set<Int>) -> Caption {
        let anchor = lines[index]
        let column = column(for: anchor.bounds)
        let lane = column.map { columns[$0] } ?? fullWidth
        var captionIndices = [index]
        var caption = anchor.bounds
        for other in lines.indices.dropFirst(index + 1) {
            let next = lines[other]
            let sameColumn = column == self.column(for: next.bounds)
            let wrapsWideCaption = column == nil && abs(next.bounds.minX - anchor.bounds.minX) < 12
            if (!sameColumn && !wrapsWideCaption)
                || next.bounds.midY < anchor.bounds.midY + bodyHeight * 0.5 { continue }
            let previous = lines[captionIndices.last!]
            let sameRow = abs(next.bounds.midY - previous.bounds.midY) <= 3
                && next.bounds.minX > previous.bounds.minX
                && next.bounds.minX - previous.bounds.maxX < 18
            if sameRow, !starts.contains(other), kind != .algorithm {
                caption = caption.union(next.bounds)
                captionIndices.append(other)
                continue
            }
            let gap = next.bounds.minY - caption.maxY
            if gap > max(4, bodyHeight * 0.5) || starts.contains(other) || captionIndices.count >= 10 {
                break
            }
            let xAligned = abs(next.bounds.minX - anchor.bounds.minX) < 16
            let centeredTable = kind == .table && abs(next.bounds.midX - anchor.bounds.midX) < 9
                && anchor.bounds.minX - lane.minX > lane.width * 0.07
                && next.bounds.height <= anchor.bounds.height * 1.06
            let captionEnds = previous.text.last.map { ".!?".contains($0) } == true
            // Superscripts and radicals can project above a caption's baseline.
            let raisedMath = kind == .table && xAligned && next.bounds.height <= bodyHeight * 1.95
                && next.bounds.maxY - previous.bounds.maxY >= bodyHeight * 0.75
                && next.bounds.maxY - previous.bounds.maxY <= bodyHeight * 1.6
                && next.bounds.width >= lane.width * 0.75
            if (!xAligned && !centeredTable) || (captionEnds && previous.bounds.width < lane.width * 0.74)
                || (!raisedMath && (gap < -bodyHeight * 0.3 || next.bounds.height > bodyHeight * 1.45)) {
                break
            }
            if kind == .algorithm { break }
            caption = caption.union(next.bounds)
            captionIndices.append(other)
        }

        let captionText = joinProse(captionIndices.map { lines[$0] })
        return Caption(kind: kind, indices: captionIndices, bounds: caption, text: captionText, column: column)
    }

    private func visualCandidates(for tag: Caption, ink: InkMap, images: [CGRect], captions: [Caption],
                                  captionLines: Set<Int>, tableFrames: [CGRect] = []) -> [VisualCandidate] {
        let caption = tag.bounds
        let kind = tag.kind
        let spanningRule: CGRect?
        if kind == .table {
            let distance = bodyHeight * 2.5
            let window = CGRect(x: 0, y: max(0, caption.minY - distance), width: size.width,
                                height: caption.height + 2 * distance)
            spanningRule = ink.horizontalSegments(in: window).filter { rule in
                guard rule.midY >= topLimit, rule.midY <= bottomLimit else { return false }
                let overlap = min(caption.maxX, rule.maxX) - max(caption.minX, rule.minX)
                if let split, tag.column != nil {
                    return overlap > caption.width * 0.4 && rule.minX < split - 18 && rule.maxX > split + 18
                }
                return overlap > caption.width * 0.4
                    && (rule.minX < fullWidth.minX - 18 || rule.maxX > fullWidth.maxX + 18)
            }.max { $0.width < $1.width }
        } else {
            spanningRule = nil
        }
        let column = spanningRule == nil ? tag.column : nil
        let lane = column.map { columns[$0] } ?? fullWidth
        let relevant = lines.indices.filter { index in
            let other = self.column(for: lines[index].bounds)
            return !captionLines.contains(index) && (column == nil || other == nil || other == column)
        }
        let leftLimit = column == 1 ? (split ?? 0) + 1 : 0
        let rightLimit = column == 0 ? (split ?? size.width) - 1 : size.width
        var minX = max(leftLimit, min(lane.minX, caption.minX) - 24)
        var maxX = min(rightLimit, max(lane.maxX, caption.maxX) + 24)
        if let spanningRule {
            minX = max(0, min(minX, spanningRule.minX - 3))
            maxX = min(size.width, max(maxX, spanningRule.maxX + 3))
        }
        if kind == .algorithm, split == nil {
            let beside = captions.filter {
                $0.kind == kind && abs($0.bounds.midY - caption.midY) < bodyHeight * 0.55
                    && abs($0.bounds.minX - caption.minX) > lane.width * 0.25
            }
            if let left = beside.map(\.bounds.minX).filter({ $0 < caption.minX }).max() {
                minX = caption.minX - 1
                maxX = min(size.width, max(maxX, caption.minX + (caption.minX - left) + 8))
            }
            if let right = beside.map(\.bounds.minX).filter({ $0 > caption.maxX }).min() { maxX = right - 1 }
        }
        guard maxX - minX > 24 else { return [] }
        let lastStep = kind == .algorithm ? lastAlgorithmStep(after: caption, from: minX, to: maxX) : nil

        var upper = max(topLimit, caption.minY - size.height * 0.91)
        var lower = min(bottomLimit, caption.maxY + size.height * 0.91)
        func limit(to bounds: CGRect) {
            if bounds.maxY <= caption.minY {
                upper = max(upper, bounds.maxY + 1)
            } else if bounds.minY >= caption.maxY {
                lower = min(lower, bounds.minY - 1)
            }
        }
        for other in captions where column == nil || other.column == nil || other.column == column {
            limit(to: other.bounds)
        }
        if kind == .figure {
            for frame in tableFrames where frame.minX < caption.maxX && frame.maxX > caption.minX {
                limit(to: frame)
            }
        }
        let prose = relevant.filter { index in
            let line = lines[index]
            if let lastStep, line.bounds.minY >= caption.maxY - 1 && line.bounds.midY <= lastStep { return false }
            let scope = self.column(for: line.bounds).map { columns[$0] } ?? fullWidth
            if kind == .figure, isHanWrappingTail(at: index, lane: scope) { return true }
            return looksLikeProse(line, lane: scope) && (kind == .figure || line.bounds.width >= scope.width * 0.91
                || line.text.hasSuffix(".") || line.text.hasSuffix(","))
        }
        for index in prose {
            let bounds = lines[index].bounds
            // A full-width figure can contain short captions arranged in columns.
            if column == nil, let otherColumn = self.column(for: bounds) {
                let closeProse = prose.filter { other in
                    let neighbor = lines[other].bounds
                    let distance = abs(neighbor.midY - bounds.midY)
                    return distance > bodyHeight * 0.65 && distance < bodyHeight * 3.1
                        && self.column(for: neighbor) == otherColumn
                }
                if closeProse.count < 2 { continue }
            }
            limit(to: bounds)
        }

        var candidates: [VisualCandidate] = []
        let limits = CGRect(x: minX, y: upper, width: maxX - minX, height: lower - upper)
        guard limits.isFiniteRegion else { return [] }
        for above in [true, false] {
            let edge = above ? caption.minY : caption.maxY
            let start = above ? upper : edge + 1.5
            var end = above ? edge - 1.5 : lower
            guard end - start > 13 else { continue }
            var window = CGRect(x: minX, y: start, width: maxX - minX, height: end - start)
            if kind == .algorithm && !above {
                let rules = ink.horizontalRules(in: window)
                if let first = rules.first, first - edge < bodyHeight * 1.3,
                   let last = rules.first(where: { $0 - first >= bodyHeight * 1.7 }) {
                    end = min(end, last + 2)
                    window.size.height = end - start
                }
            }
            let imageArea = kind == .figure
                ? images.reduce(CGRect.null) { $0.union($1.intersection(window)) } : .null
            let bands = ink.bands(in: window, joiningGap: kind == .figure ? 25 : 13, around: imageArea)
            for band in bands {
                let distance = above ? edge - band.maxY : band.minY - edge
                let maxDistance = kind == .figure ? max(46, bodyHeight * 4) : max(32, bodyHeight * 3.3)
                guard distance <= maxDistance, band.width >= 29, band.height >= 13 else {
                    continue
                }
                let overlap = min(band.maxX, caption.maxX) - max(band.minX, caption.minX)
                let nearby = abs(band.midX - caption.midX) <= max(46, lane.width * 0.24)
                guard overlap >= min(12, caption.width / 4) || nearby else { continue }

                let content = sourceLines.filter { band.insetBy(dx: -2, dy: -2).contains($0.bounds.center) }
                switch kind {
                case .figure:
                    guard band.height > 18, ink.hasFigureEvidence(in: band, text: content) else { continue }
                case .table:
                    let evidence = ink.evidence(in: band, text: content)
                    let cells = content.filter { $0.bounds.width < band.width * 0.63 }
                    guard content.count >= 2,
                          evidence.wideRows >= 1 || (cells.count >= 5 && band.height > 19) else { continue }
                case .algorithm:
                    let evidence = ink.evidence(in: band, text: content)
                    let numbered = content.filter {
                        $0.text.range(of: #"^\d+\s*[:.)]"#, options: .regularExpression) != nil
                    }
                    let ruled = evidence.wideRows >= 2 && !content.isEmpty
                    guard ruled || numbered.count >= 2 else { continue }
                default: continue
                }

                let preferredDirection = above == (kind == .figure)
                let preference: CGFloat = kind == .table ? 3 : 16
                let score = (preferredDirection ? preference : 0) - distance + min(12, band.height / 9)
                let frame = band.insetBy(dx: -2, dy: -2).intersection(limits)
                candidates.append(VisualCandidate(bounds: frame, score: score))
            }
        }
        return candidates.sorted { $0.score > $1.score }
    }

    private func isHanWrappingTail(at index: Int, lane: Lane) -> Bool {
        let tail = lines[index]
        guard abs(tail.bounds.minX - lane.minX) < 10, tail.text.last.map({ ".。!?！？".contains($0) }) == true,
              tail.text.unicodeScalars.lazy.filter(\.isHanIdeograph).prefix(2).count == 2 else { return false }
        return lines[..<index].reversed().prefix {
            tail.bounds.midY - $0.bounds.midY <= bodyHeight * 2
        }.contains { prior in
            tail.bounds.midY - prior.bounds.midY >= bodyHeight * 0.6 && looksLikeProse(prior, lane: lane)
        }
    }

    /// An unruled algorithm can have its caption below the final instruction.
    /// Claim it before display detection groups assignments into equations.
    private func algorithmAboveCaption(_ tag: Caption, captions: [Caption]) -> (caption: Caption, bounds: CGRect)? {
        guard tag.text.prefix(20).contains(":") else { return nil }
        let lane = tag.column.map { columns[$0] } ?? fullWidth
        let start = captions.filter { $0.column == tag.column && $0.bounds.maxY < tag.bounds.minY }
            .map(\.bounds.maxY).max() ?? topLimit
        let preceding = sourceLines.filter {
            $0.bounds.midY > start && $0.bounds.midY < tag.bounds.minY
                && $0.bounds.midX > lane.minX - 4 && $0.bounds.midX < lane.maxX + 4
        }.sorted { $0.bounds.minY < $1.bounds.minY }
        let input = preceding.lastIndex { line in
            guard let colon = line.text.firstIndex(of: ":") else { return false }
            return ["input", "data"].contains(line.text[..<colon].trimmingCharacters(in: .whitespaces).lowercased())
        }
        // A subscript may sort just above the opening "Let" on its own line.
        guard let startLine = input ?? preceding.firstIndex(where: { $0.text.hasPrefix("Let ") }) else { return nil }
        let first = preceding[startLine]
        let code = preceding.drop { $0.bounds.minY < first.bounds.minY - bodyHeight * 0.4 }
        let loops = code.filter { $0.text.hasPrefix("for ") && $0.text.hasSuffix(" do") }
        guard code.count >= 4, !loops.isEmpty,
              input != nil || (code.startIndex == 0 && loops.count >= 2 && code.contains { $0.text.contains("/*") }),
              code.contains(where: { $0.text.contains("←") || $0.text.contains(":=") }) else { return nil }
        var bounds = first.bounds
        for line in code.dropFirst() {
            guard line.bounds.minY - bounds.maxY < bodyHeight * 1.45 else { return nil }
            bounds = bounds.union(line.bounds)
        }
        guard tag.bounds.minY - bounds.maxY < bodyHeight,
              bounds.midX >= lane.minX, bounds.midX <= lane.maxX else { return nil }

        var header = tag
        if !tag.text.hasSuffix("."), let next = lines.indices.first(where: {
            let box = lines[$0].bounds
            return box.minY >= tag.bounds.maxY - 1 && box.minY <= tag.bounds.maxY + bodyHeight * 0.5
                && abs(box.minX - tag.bounds.minX) < 3 && Self.captionKind(lines[$0].text) == nil
        }) {
            let indices = tag.indices + [next]
            header = Caption(kind: .algorithm, indices: indices, bounds: tag.bounds.union(lines[next].bounds),
                             text: joinProse(indices.map { lines[$0] }), column: tag.column)
        }
        bounds = bounds.insetBy(dx: -3, dy: -2)
        bounds.size.height = min(bounds.maxY, tag.bounds.minY) - bounds.minY
        return (header, bounds.intersection(CGRect(origin: .zero, size: size)))
    }

    private func boxedAlgorithm(for tag: Caption, ink: InkMap, captions: [Caption],
                                cellText: ((CGRect) -> String?)?) -> (caption: Caption, bounds: CGRect)? {
        // Some pseudocode templates put a wrapped caption between two of the box's rules.
        let anchor = tag.bounds
        let lane = tag.column.map { columns[$0] } ?? fullWidth
        let window = CGRect(x: max(0, anchor.minX - 8), y: max(topLimit, anchor.minY - bodyHeight),
                            width: min(size.width, max(lane.maxX, anchor.maxX) + 8) - max(0, anchor.minX - 8),
                            height: bodyHeight * 1.12)
        guard let top = ink.horizontalSegments(in: window).filter({
            abs($0.minX - anchor.minX) < 7 && $0.width >= max(50, anchor.width * 0.88)
        }).max(by: { $0.width < $1.width }) else { return nil }
        let nextCaption = captions.filter { $0.bounds.minY >= anchor.maxY && $0.column == tag.column }
            .map(\.bounds.minY).min() ?? bottomLimit
        let limit = min(nextCaption, bottomLimit, top.minY + size.height * 0.72)
        let windowBelow = CGRect(x: top.minX - 2, y: max(top.maxY + 1, anchor.midY), width: top.width + 4,
                                 height: limit - max(top.maxY + 1, anchor.midY))
        guard windowBelow.isFiniteRegion else { return nil }
        let rules = ink.horizontalSegments(in: windowBelow).filter { $0.width >= top.width * 0.91 }
        guard let divider = rules.first, divider.minY >= anchor.maxY - 3,
              divider.minY - anchor.minY < bodyHeight * 9,
              let bottom = rules.first(where: { $0.minY >= divider.maxY + bodyHeight * 1.7 }) else { return nil }
        let bounds = CGRect(x: top.minX, y: divider.minY, width: top.width, height: bottom.maxY - divider.minY)
        let code = sourceLines.filter { bounds.contains($0.bounds.center) }
        guard algorithmCommands(in: code).count >= 2 else { return nil }
        let header = CGRect(x: top.minX - 1, y: top.minY, width: top.width + 2, height: divider.minY - top.minY)
        let rows = lines.filter { header.contains($0.bounds.center) }
        let content = cellText?(header).flatMap { TextLine(text: $0, bounds: header)?.text } ?? joinProse(rows)
        let caption = Caption(kind: tag.kind, indices: tag.indices, bounds: header,
                              text: Self.captionKind(content) == .algorithm ? content : joinProse(rows), column: tag.column)
        return (caption, bounds.insetBy(dx: -1.5, dy: -0.5))
    }

    private func panelTable(for tag: Caption, ink: InkMap, captions: [Caption]) -> CGRect? {
        guard split != nil, tag.column == nil else { return nil }
        let anchor = tag.bounds
        let previous = captions.filter { $0.column == nil && $0.bounds.maxY <= anchor.minY }
            .map(\.bounds.maxY).max() ?? topLimit
        let top = max(previous + 2, anchor.minY - size.height * 0.44)
        let window = CGRect(x: max(0, fullWidth.minX - 8), y: top, width: fullWidth.width + 16,
                            height: anchor.minY - 1.5 - top)
        guard window.isFiniteRegion else { return nil }
        var panels: [String: CGRect] = [:]
        for line in sourceLines where window.contains(line.bounds.center) {
            guard let match = panelLabel.firstMatch(in: line.text, range: NSRange(line.text.startIndex..., in: line.text)),
                  let range = Range(match.range(at: 1), in: line.text) else { continue }
            let label = String(line.text[range])
            guard panels[label] == nil else { return nil }
            panels[label] = line.bounds
        }
        guard let first = panels["a"], let second = panels["b"], panels.count >= 2,
              abs(first.minX - second.minX) > fullWidth.width * 0.14,
              abs(first.minY - second.minY) < bodyHeight * 1.3,
              let lastY = panels.values.map(\.maxY).max(), anchor.minY - lastY < bodyHeight * 5 else { return nil }
        let rules = ink.horizontalSegments(in: window).filter { $0.width > 45 }
        let ruledPanels = panels.values.filter { panel in
            rules.contains { rule in
                rule.maxY <= panel.minY && panel.minY - rule.maxY < bodyHeight * 6
                    && min(panel.maxX, rule.maxX) - max(panel.minX, rule.minX) > 32
            }
        }
        guard ruledPanels.count >= 2, let band = ink.bands(in: window, joiningGap: bodyHeight * 1.8)
            .last(where: { $0.insetBy(dx: -3, dy: -3).contains(first.center) && $0.maxY >= lastY - bodyHeight })
        else { return nil }
        return band.insetBy(dx: -2, dy: -2).intersection(window)
    }

    private func lastAlgorithmStep(after caption: CGRect, from minX: CGFloat, to maxX: CGFloat) -> CGFloat? {
        let steps = sourceLines.filter { line in
            line.bounds.minY > caption.maxY - 1 && line.bounds.minX >= minX
                && line.bounds.minX < maxX && abs(line.bounds.minX - caption.minX) < 18
        }.sorted { $0.bounds.minY < $1.bounds.minY }
        var expected = 1
        var bottom = caption.maxY
        for step in steps {
            if step.bounds.minY - bottom > max(25, bodyHeight * 2.9) { break }
            let text = step.text
            guard let match = numberedStep.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let number = Range(match.range(at: 1), in: text), Int(text[number]) == expected else { continue }
            expected += 1
            bottom = step.bounds.maxY
        }
        return expected > 3 ? bottom : nil
    }

    private func simpleTable(in bounds: CGRect, ink: InkMap, cellText: (CGRect) -> String?) -> [[String]]? {
        let fragments = sourceLines.filter { bounds.contains($0.bounds.center) }
            .sorted { $0.bounds.midY < $1.bounds.midY }
        var rows: [CGRect] = []
        for fragment in fragments {
            let box = fragment.bounds
            if let last = rows.last {
                if box.midY - last.midY <= max(2, bodyHeight * 0.34) {
                    rows[rows.count - 1] = last.union(box)
                    continue
                }
                if last.maxY - box.minY > 1.5 { return nil }
            }
            rows.append(box)
        }
        guard (3...32).contains(rows.count) else { return nil }
        let columns = ink.tableColumns(in: bounds, textRows: rows)
        guard (2...8).contains(columns.count), columns.allSatisfy({ $0.upperBound - $0.lowerBound > 3 }) else {
            return nil
        }
        var values: [[String]] = []
        for row in rows {
            var cells: [String] = []
            for column in columns {
                let area = CGRect(x: column.lowerBound, y: row.minY, width: column.upperBound - column.lowerBound,
                                  height: row.height).insetBy(dx: -1.5, dy: 0)
                guard let value = cellText(area)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty, !value.contains(where: \.isNewline) else { return nil }
                cells.append(value)
            }
            values.append(cells)
        }
        return values
    }

}

final class InkMap {
    private let bitmap: CGContext
    private let pixels: UnsafePointer<UInt8>
    private let xScale: CGFloat
    private let yScale: CGFloat
    private let regionalGeometry: PageGeometry?
    private let imagePixels: [CGRect]
    private var painted: [CGRect] = []

    init(geometry: PageGeometry, regional: Bool = false, imageBounds: [CGRect] = []) throws {
        let dpi = min(72, 72 * 820 / max(geometry.size.width, geometry.size.height))
        regionalGeometry = regional ? geometry : nil
        bitmap = try geometry.bitmap(region: geometry.bounds, dpi: dpi, grayscale: true, drawPage: !regional)
        guard let data = bitmap.data else { throw PaperError.renderingFailed }
        pixels = UnsafePointer(data.assumingMemoryBound(to: UInt8.self))
        xScale = CGFloat(bitmap.width) / geometry.size.width
        yScale = CGFloat(bitmap.height) / geometry.size.height
        let scale = CGAffineTransform(scaleX: xScale, y: yScale)
        imagePixels = imageBounds.map { $0.applying(scale) }
    }

    func bands(in rect: CGRect, joiningGap: CGFloat, around images: CGRect = .null) -> [CGRect] {
        let area = pixelRect(rect)
        if regionalGeometry != nil, images.isFiniteRegion {
            let core = pixelRect(images.insetBy(dx: 16, dy: 16)).intersection(area)
            if core.isFiniteRegion, core.width * core.height >= area.width * area.height / 3 {
                for edge in Self.subtract(core, from: area) { paint(edge) }
                var bands = readBands(in: rect, joiningGap: joiningGap)
                if bridgeGaps(in: core, between: bands, joiningGap: joiningGap) {
                    bands = readBands(in: rect, joiningGap: joiningGap)
                }
                // Unpainted pixels inside an already joined band cannot change its
                // bounds or merge it with another band.
                var unverified = [core]
                for band in bands {
                    let covered = pixelRect(band)
                    unverified = unverified.flatMap { Self.subtract(covered, from: $0) }
                    if unverified.isEmpty { return bands }
                }
                for remaining in unverified { paint(remaining) }
                return readBands(in: rect, joiningGap: joiningGap)
            }
        }
        paint(area)
        return readBands(in: rect, joiningGap: joiningGap)
    }

    private func bridgeGaps(in core: CGRect, between bands: [CGRect], joiningGap: CGFloat) -> Bool {
        let gaps = zip(bands, bands.dropFirst()).flatMap { above, below -> [CGRect] in
            let length = below.minY - above.maxY
            guard length <= joiningGap * 3 else { return [] }
            let pieces = max(2, Int(ceil(length / joiningGap)))
            return (1..<pieces).compactMap {
                let y = floor((above.maxY + length * CGFloat($0) / CGFloat(pieces)) * yScale)
                let strip = CGRect(x: core.minX, y: y - 4, width: core.width, height: 8).intersection(core)
                return strip.isFiniteRegion ? strip : nil
            }
        }
        guard !gaps.isEmpty, gaps.count <= 4 else { return false }
        for gap in gaps { paint(gap) }
        return true
    }

    private func readBands(in rect: CGRect, joiningGap: CGFloat) -> [CGRect] {
        let rows = pixelRange(rect.minY, rect.maxY, scale: yScale, count: bitmap.height)
        let columns = pixelRange(rect.minX, rect.maxX, scale: xScale, count: bitmap.width)
        var result: [CGRect] = []
        var band = CGRect.null
        for y in rows {
            let row = pixels.advanced(by: y * bitmap.bytesPerRow)
            var first: Int?
            var last = 0
            for x in columns where row[x] < 224 {
                if first == nil { first = x }
                last = x
            }
            guard let first else { continue }
            let sample = CGRect(x: CGFloat(first) / xScale, y: CGFloat(y) / yScale,
                                width: CGFloat(last - first + 1) / xScale, height: 1 / yScale)
            if !band.isNull, sample.minY - band.maxY > joiningGap {
                result.append(band)
                band = .null
            }
            band = band.union(sample)
        }
        if !band.isNull { result.append(band) }
        return result
    }

    func horizontalRules(in rect: CGRect) -> [CGFloat] {
        paint(pixelRect(rect))
        let rows = pixelRange(rect.minY, rect.maxY, scale: yScale, count: bitmap.height)
        let columns = pixelRange(rect.minX, rect.maxX, scale: xScale, count: bitmap.width)
        return rows.compactMap { y in
            let row = pixels.advanced(by: y * bitmap.bytesPerRow)
            var dark = 0
            for x in columns where row[x] < 224 { dark += 1 }
            return dark > columns.count * 3 / 4 ? CGFloat(y) / yScale : nil
        }
    }

    func horizontalSegments(in rect: CGRect) -> [CGRect] {
        paint(pixelRect(rect))
        let rows = pixelRange(rect.minY, rect.maxY, scale: yScale, count: bitmap.height)
        let columns = pixelRange(rect.minX, rect.maxX, scale: xScale, count: bitmap.width)
        let minimum = max(10, Int(14 * xScale))
        var result: [CGRect] = []
        for y in rows {
            let pixels = pixels.advanced(by: y * bitmap.bytesPerRow)
            var start = columns.lowerBound
            for x in columns.lowerBound...columns.upperBound {
                if x < columns.upperBound && pixels[x] < 218 { continue }
                if x - start >= minimum {
                    result.append(CGRect(x: CGFloat(start) / xScale, y: CGFloat(y) / yScale,
                                         width: CGFloat(x - start) / xScale, height: 1 / yScale))
                }
                start = x + 1
            }
        }
        return result
    }

    func tableColumns(in rect: CGRect, textRows: [CGRect]) -> [Range<CGFloat>] {
        let columns = pixelRange(rect.minX, rect.maxX, scale: xScale, count: bitmap.width)
        guard !columns.isEmpty else { return [] }
        var occupied = [Bool](repeating: false, count: columns.count)
        for text in textRows {
            let band = pixelRange(text.minY, text.maxY, scale: yScale, count: bitmap.height)
            paint(CGRect(x: columns.lowerBound, y: band.lowerBound, width: columns.count, height: band.count))
            for y in band {
                let row = pixels.advanced(by: y * bitmap.bytesPerRow)
                var ink = 0
                for x in columns where row[x] < 205 { ink += 1 }
                if ink > columns.count * 2 / 3 { continue }
                for x in columns where row[x] < 205 { occupied[x - columns.lowerBound] = true }
            }
        }
        let minGap = max(3, Int((10 * xScale).rounded()))
        var result: [Range<CGFloat>] = []
        var first: Int?
        var previous = 0
        func append(_ start: Int, _ end: Int) {
            let left = CGFloat(start + columns.lowerBound) / xScale
            let right = CGFloat(end + columns.lowerBound + 1) / xScale
            result.append(left..<right)
        }
        for index in occupied.indices where occupied[index] {
            if let start = first, index - previous > minGap {
                append(start, previous)
                first = index
            } else if first == nil {
                first = index
            }
            previous = index
        }
        if let first { append(first, previous) }
        return result
    }

    func evidence(in rect: CGRect, text: [TextLine]) -> (graphicPixels: Int, graphicRows: Int, wideRows: Int) {
        paint(pixelRect(rect))
        return readEvidence(in: rect, text: text)
    }

    func hasFigureEvidence(in rect: CGRect, text: [TextLine]) -> Bool {
        let sample = readEvidence(in: rect, text: text)
        // White pixels in the unpainted area only reduce the amount of ink seen here.
        if sample.graphicPixels >= 65, sample.graphicRows >= 5 { return true }
        guard regionalGeometry != nil else { return false }
        let complete = evidence(in: rect, text: text)
        return complete.graphicPixels >= 65 && complete.graphicRows >= 5
    }

    private func readEvidence(in rect: CGRect, text: [TextLine])
        -> (graphicPixels: Int, graphicRows: Int, wideRows: Int) {
        let rows = pixelRange(rect.minY, rect.maxY, scale: yScale, count: bitmap.height)
        let columns = pixelRange(rect.minX, rect.maxX, scale: xScale, count: bitmap.width)
        let masks = text.map { line in
            let box = line.bounds.insetBy(dx: -1.5, dy: -1.5)
            return (x: pixelRange(box.minX, box.maxX, scale: xScale, count: bitmap.width),
                    y: pixelRange(box.minY, box.maxY, scale: yScale, count: bitmap.height))
        }
        var graphicPixels = 0
        var graphicRows = 0
        var wideRows = 0
        for y in rows {
            let row = pixels.advanced(by: y * bitmap.bytesPerRow)
            let masksOnRow = masks.filter { $0.y.contains(y) }
            var unmasked = 0
            for x in columns where row[x] < 210 && !masksOnRow.contains(where: { $0.x.contains(x) }) {
                unmasked += 1
            }
            graphicPixels += unmasked
            if unmasked >= 2 { graphicRows += 1 }
            if unmasked > columns.count * 2 / 3 { wideRows += 1 }
        }
        return (graphicPixels, graphicRows, wideRows)
    }

    private func pixelRect(_ rect: CGRect) -> CGRect {
        guard rect.isFiniteRegion else { return .null }
        let rows = pixelRange(rect.minY, rect.maxY, scale: yScale, count: bitmap.height)
        let columns = pixelRange(rect.minX, rect.maxX, scale: xScale, count: bitmap.width)
        return CGRect(x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count)
    }

    private func paint(_ region: CGRect) {
        guard let geometry = regionalGeometry, region.isFiniteRegion else { return }
        var missing = [region]
        for prior in painted where region.intersects(prior) {
            missing = missing.flatMap { Self.subtract(prior, from: $0) }
            if missing.isEmpty { return }
        }
        let canvas = CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)
        for area in missing {
            for tile in tiles(in: area) {
                autoreleasepool {
                    bitmap.saveGState()
                    defer { bitmap.restoreGState() }
                    bitmap.clip(to: CGRect(x: tile.minX, y: canvas.height - tile.maxY,
                                           width: tile.width, height: tile.height))
                    geometry.paintPage(in: canvas, to: bitmap)
                }
            }
        }
        painted.append(contentsOf: missing)
    }

    private func tiles(in area: CGRect) -> [CGRect] {
        if area.height <= 24 { return [area] }
        if !imagePixels.isEmpty {
            let images = imagePixels.filter { $0.intersects(area) }.sorted { $0.minY < $1.minY }
            if images.isEmpty, area.height <= 96 { return [area] }
            if area.width <= 64, let first = images.first {
                // Split narrow edge strips between image rows to avoid decoding an
                // image again for each fixed-height tile crossing its edge.
                var cuts = [area.minY]
                var end = first.maxY
                for image in images.dropFirst() {
                    let cut = floor((end + image.minY) / 2)
                    if image.minY > end, cut > area.minY, cut < area.maxY { cuts.append(cut) }
                    end = max(end, image.maxY)
                }
                cuts.append(area.maxY)
                return zip(cuts, cuts.dropFirst()).flatMap { top, bottom in
                    stride(from: Int(top), to: Int(bottom), by: 96).map { y in
                        CGRect(x: area.minX, y: CGFloat(y), width: area.width,
                               height: min(96, bottom - CGFloat(y)))
                    }
                }
            }
        }
        return stride(from: Int(area.minY), to: Int(area.maxY), by: 96).flatMap { y in
            stride(from: Int(area.minX), to: Int(area.maxX), by: 192).map { x in
                CGRect(x: x, y: y, width: min(192, Int(area.maxX) - x), height: min(96, Int(area.maxY) - y))
            }
        }
    }

    private static func subtract(_ cut: CGRect, from area: CGRect) -> [CGRect] {
        let common = area.intersection(cut)
        guard common.isFiniteRegion else { return [area] }
        return [
            CGRect(x: area.minX, y: area.minY, width: area.width, height: common.minY - area.minY),
            CGRect(x: area.minX, y: common.maxY, width: area.width, height: area.maxY - common.maxY),
            CGRect(x: area.minX, y: common.minY, width: common.minX - area.minX, height: common.height),
            CGRect(x: common.maxX, y: common.minY, width: area.maxX - common.maxX, height: common.height),
        ].filter(\.isFiniteRegion)
    }

    private func pixelRange(_ start: CGFloat, _ end: CGFloat, scale: CGFloat, count: Int) -> Range<Int> {
        let lo = min(count, max(0, Int(ceil(start * scale))))
        let hi = min(count, max(lo, Int(floor(end * scale))))
        return lo..<hi
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
