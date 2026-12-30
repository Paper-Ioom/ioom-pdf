import CryptoKit
import Foundation

public enum FigureFormat: String {
    case auto, pdf, png
}

public struct MarkdownOptions {
    public var parse: ParseOptions
    public var imageDPI: Double
    public var overwrite: Bool
    public var formulaOCR: FormulaOCR?
    public var figureFormat: FigureFormat
    public var backlinks: Bool = false
    /// Optional copy of the original pages with block and reading-order labels.
    public var layoutPDF: URL?

    public init(parse: ParseOptions = .init(), imageDPI: Double = 216, overwrite: Bool = false,
                formulaOCR: FormulaOCR? = nil, figureFormat: FigureFormat = .auto, layoutPDF: URL? = nil) {
        self.parse = parse
        self.imageDPI = imageDPI
        self.overwrite = overwrite
        self.formulaOCR = formulaOCR
        self.figureFormat = figureFormat
        self.layoutPDF = layoutPDF
    }
}

public struct MarkdownExportResult {
    public let pages: Int
    public let ocrPages: Int
    public let emptyPages: Int
    public let images: Int
    /// Figure crops that needed a Quartz bitmap preview in automatic mode.
    public let figureImageFallbacks: Int
    public let displayFormulas: Int
    public let inlineFormulas: Int
    public let formulaImageFallbacks: Int
    /// OCR errors keyed by zero-based page index.
    public let ocrErrors: [Int: String]
}

extension PaperDocument {
    /// Writes Markdown and a sibling directory for referenced SVG, PNG and PDF assets.
    @discardableResult
    public func exportMarkdown(to output: URL, options: MarkdownOptions = .init()) throws -> MarkdownExportResult {
        guard output.isFileURL, (72...600).contains(options.imageDPI) else { throw PaperError.invalidRegion }
        let files = FileManager.default
        let output = output.standardizedFileURL
        guard output.resolvingSymlinksInPath() != url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw PaperError.outputMatchesInput
        }
        if !options.overwrite, files.fileExists(atPath: output.path) { throw PaperError.outputExists }
        let layoutPDF = options.layoutPDF?.standardizedFileURL
        if let layoutPDF {
            guard layoutPDF.isFileURL else { throw PaperError.invalidRegion }
            let resolved = layoutPDF.resolvingSymlinksInPath()
            guard resolved != url.standardizedFileURL.resolvingSymlinksInPath() else { throw PaperError.outputMatchesInput }
            guard resolved != output.resolvingSymlinksInPath() else { throw PaperError.overlayMatchesMarkdown }
            if !options.overwrite, files.fileExists(atPath: layoutPDF.path) { throw PaperError.outputExists }
        }

        let parent = output.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let assets = parent.appendingPathComponent(output.deletingPathExtension().lastPathComponent + "-assets",
                                                   isDirectory: true)
        let temporary = parent.appendingPathComponent(".ioom-\(UUID().uuidString).tmp")
        let assetStaging = temporary.appendingPathExtension("assets")
        try Data().write(to: temporary, options: .withoutOverwriting)
        defer { try? files.removeItem(at: temporary) }
        let file = try FileHandle(forWritingTo: temporary)
        defer { try? file.close() }

        let article = try parseArticle(options: options.parse)
        var images = 0
        var figureImageFallbacks = 0
        var displayFormulas = 0
        var formulaImageFallbacks = 0
        var createdAssets = false
        var stagedAssets = false
        var sourceDigest: Data?
        defer { if stagedAssets { try? files.removeItem(at: assetStaging) } }
        func write(_ markdown: String) throws {
            try file.write(contentsOf: Data((markdown + "\n\n").utf8))
        }
        func createAssetsDirectory() throws {
            if !createdAssets {
                try files.createDirectory(at: assets, withIntermediateDirectories: true)
                createdAssets = true
            }
        }
        func assetPath(_ block: PaperBlock, page: Int, stage: Bool = false) throws -> String {
            func exists(_ target: URL) -> Bool {
                files.fileExists(atPath: target.path) || (stage && stagedAssets
                    && files.fileExists(atPath: assetStaging.appendingPathComponent(target.lastPathComponent).path))
            }
            func save(_ data: Data, to target: URL) throws {
                if stage {
                    if !stagedAssets {
                        try files.createDirectory(at: assetStaging, withIntermediateDirectories: false)
                        stagedAssets = true
                    }
                    try data.write(to: assetStaging.appendingPathComponent(target.lastPathComponent), options: .atomic)
                } else {
                    try createAssetsDirectory()
                    try data.write(to: target, options: .atomic)
                }
            }
            let pagePDF = block.kind == .scannedPage && options.figureFormat == .pdf
            let format = block.kind == .figure || pagePDF ? options.figureFormat : .png
            let prefix = "p\(page + 1)-\(block.kind.rawValue)-"
            let target: URL
            if format == .png {
                var dpi = options.imageDPI
                if block.kind == .scannedPage, options.figureFormat == .auto {
                    let native = PDFImagePlacements.scanDPI(on: try geometry(at: page))
                    dpi = max(dpi, Double(native))
                }
                let raster = try pngData(renderRegion(page: page, bounds: block.bounds, dpi: dpi))
                let digest = Self.shortDigest(SHA256.hash(data: raster))
                target = assets.appendingPathComponent(prefix + digest + ".png")
                if !exists(target) { try save(raster, to: target) }
            } else {
                let documentHash = sourceDigest ?? Data(SHA256.hash(data: data))
                sourceDigest = documentHash
                let bounds = block.bounds
                let coordinates = [bounds.minX, bounds.minY, bounds.width, bounds.height].map {
                    String(Double($0).bitPattern, radix: 16)
                }
                var hash = SHA256()
                hash.update(data: documentHash)
                let version = format == .pdf ? "pdf-region-v1" : "svg-figure-v1"
                hash.update(data: Data((version + "/" + coordinates.joined(separator: "/")).utf8))
                let stem = prefix + Self.shortDigest(hash.finalize())
                if format == .pdf {
                    target = assets.appendingPathComponent(stem + ".pdf")
                    if !exists(target) {
                        try save(pdfRegion(page: page, bounds: bounds), to: target)
                    }
                } else {
                    let svg = assets.appendingPathComponent(stem + ".svg")
                    let dpi = String(options.imageDPI.bitPattern, radix: 16)
                    // Only the PNG fallback changed sampling policy. Reuse previously exported SVGs.
                    let png = assets.appendingPathComponent(stem + "-r2-\(dpi).png")
                    if exists(svg) {
                        target = svg
                    } else if exists(png) {
                        target = png
                        figureImageFallbacks += 1
                    } else {
                        let preview = try svgFigure(page: page, bounds: bounds)
                        if let data = preview.data {
                            try save(data, to: svg)
                            target = svg
                        } else {
                            let image = try renderRegion(page: page, bounds: bounds,
                                                         dpi: max(options.imageDPI, preview.rasterDPI))
                            try save(pngData(image), to: png)
                            target = png
                            figureImageFallbacks += 1
                        }
                    }
                }
            }
            let path = "\(assets.lastPathComponent)/\(target.lastPathComponent)"
            images += 1
            return path.addingPercentEncoding(withAllowedCharacters: Self.pathCharacters) ?? path
        }
        var preparedAssets: [String: String] = [:]
        let math = try options.formulaOCR?.recognize(document: url, article: article) {
            // Figure and source crops can be rendered while the independent worker recognizes formulas.
            for (sectionIndex, section) in (article.sections ?? []).enumerated() {
                for (blockIndex, item) in (section.blocks ?? []).enumerated() {
                    let block = item.block
                    switch block.kind {
                    case .table where block.table == nil && block.tableRows != nil:
                        continue
                    case .figure, .table, .algorithm:
                        preparedAssets["\(sectionIndex):\(blockIndex)"] = try autoreleasepool {
                            try assetPath(block, page: item.region.pageIndex, stage: true)
                        }
                    default:
                        continue
                    }
                }
            }
        }
        if stagedAssets {
            try createAssetsDirectory()
            for item in try files.contentsOfDirectory(at: assetStaging, includingPropertiesForKeys: nil) {
                let target = assets.appendingPathComponent(item.lastPathComponent)
                if rename(item.path, target.path) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        if let front = article.frontMatter {
            try Self.frontBlocks(front, abstractFormulas: math?.inline["abstract"] ?? []).forEach(write)
        }
        let sidebar = Self.sidebarForMarkdown(article)
        if !sidebar.isEmpty {
            try write("**Publication sidebar**")
            for item in sidebar { try write("> " + Self.paragraph(item.text)) }
        }
        var anchors: [String: [String]] = [:]
        var links: [String: [(index: Int, link: PaperCitation)]] = [:]
        var returns: [String: [Int]] = [:]
        for target in article.referenceGraph?.targets ?? [] {
            anchors["\(target.sectionIndex):\(target.blockIndex)", default: []].append(target.id)
        }
        for (index, link) in (article.referenceGraph?.mentions ?? []).enumerated() {
            let key = "\(link.sectionIndex):\(link.blockIndex)"
            guard options.backlinks || link.targets.count == 1 else { continue }
            // Preserve the equation when a bracketed index looks like a citation.
            if (math?.inline[key] ?? []).contains(where: { formula in
                guard formula.start >= 0, formula.length > 0,
                      formula.start <= Int.max - formula.length else { return false }
                let range = NSRange(location: formula.start, length: formula.length)
                return NSIntersectionRange(range, link.range).length > 0
            }) { continue }
            links[key, default: []].append((options.backlinks ? index : -1, link))
            if options.backlinks {
                for id in link.targets { returns[id, default: []].append(index) }
            }
        }
        for (sectionIndex, section) in (article.sections ?? []).enumerated() {
            if let heading = section.heading {
                try write(String(repeating: "#", count: section.level ?? 2) + " " + Self.escape(heading.text))
            }
            let fundingRegions = section.kind == .acknowledgements
                ? (article.funding ?? []).flatMap(\.statement.regions) : []
            let fundingOnly = !fundingRegions.isEmpty
                && section.blocks?.allSatisfy { fundingRegions.contains($0.region) } == true
            var insideFunding = false
            for (blockIndex, item) in (section.blocks ?? []).enumerated() {
                try autoreleasepool {
                    let index = item.region.pageIndex
                    let block = item.block
                    let key = "\(sectionIndex):\(blockIndex)"
                    let inline = math?.inline[key] ?? []
                    for anchor in anchors[key] ?? [] {
                        let back = (returns[anchor] ?? []).enumerated().map { number, index in
                            "[↩\(number + 1)](#mention-\(index))"
                        }
                        let prefix = "<a id=\"\(anchor)\"></a>"
                        try write(back.isEmpty ? prefix : prefix + " " + back.joined(separator: " "))
                    }
                    if !fundingRegions.isEmpty {
                        let matchesFunding = fundingRegions.contains(item.region)
                        if matchesFunding && !insideFunding { try write(fundingOnly ? "### Funding" : "**Funding**") }
                        insideFunding = matchesFunding
                    }
                    let markdown: String
                    switch block.kind {
                    case .heading:
                        markdown = String(repeating: "#", count: block.headingLevel ?? 2)
                            + " " + Self.escape(block.text ?? "")
                    case .paragraph, .footnote:
                        let notes = (item.references ?? []).filter { $0.note != nil }
                        markdown = Self.paragraph(block.text ?? "", references: notes, formulas: inline,
                                                  mentions: links[key] ?? [])
                    case .byline:
                        markdown = "**" + Self.paragraph(block.text ?? "", references: item.references ?? []) + "**"
                    case .affiliation:
                        markdown = Self.paragraph(block.text ?? "")
                    case .sidebar:
                        markdown = "> " + Self.paragraph(block.text ?? "")
                    case .scannedPage:
                        let path = try assetPath(block, page: index)
                        let label = "Scanned page \(index + 1)"
                        let warning = article.ocrErrors[index] == nil ? "" : "> OCR failed for page \(index + 1).\n\n"
                        let link = options.figureFormat == .pdf ? "[\(label) (PDF)](\(path))" : "![\(label)](\(path))"
                        markdown = Self.sourceLocation(block, page: index + 1) + "\n\n" + warning + link
                    case .table where block.tablePanels?.isEmpty == false:
                        let path = try preparedAssets[key] ?? assetPath(block, page: index)
                        let title = block.text.map { "\n\n" + Self.paragraph($0, formulas: inline) } ?? ""
                        let body = (block.tablePanels ?? []).map { panel in
                            Self.structuredTable(panel.table, caption: panel.caption, formulas: []) { _, _ in [] }
                        }.joined(separator: "\n\n")
                        markdown = Self.sourceLocation(block, page: index + 1) + title + "\n\n" + body
                            + "\n\n[Source crop](\(path))"
                    case .table where block.table != nil:
                        let path = try preparedAssets[key] ?? assetPath(block, page: index)
                        let body = Self.structuredTable(block.table!, caption: block.text, formulas: inline) { row, cell in
                            let id = FormulaOCRRequest.cellID(blockID: key, row: row, cell: cell)
                            return math?.inline[id] ?? []
                        }
                        markdown = Self.sourceLocation(block, page: index + 1) + "\n\n" + body
                            + "\n\n[Source crop](\(path))"
                    case .table where block.tableRows != nil:
                        markdown = Self.table(block.tableRows!, caption: block.text, formulas: inline)
                    case .algorithm where block.algorithmLines != nil:
                        let path = try preparedAssets[key] ?? assetPath(block, page: index)
                        let steps = block.algorithmLines ?? []
                        let body = steps.enumerated().map { row, step in
                            Self.algorithmLine(step, formulas: math?.inline["\(key):step:\(row)"] ?? [])
                        }.joined(separator: "  \n")
                        let caption = block.text.map { Self.paragraph($0, formulas: inline) + "\n\n" } ?? ""
                        markdown = Self.sourceLocation(block, page: index + 1) + "\n\n" + caption + body
                            + "\n\n[Source crop](\(path))"
                    case .figure, .table, .equation, .algorithm:
                        if block.kind == .equation, let equations = math?.display[key],
                           let rendered = Self.displayMath(equations, expected: block.equationNumbers ?? []) {
                            try write(Self.sourceLocation(block, page: index + 1))
                            try write(rendered)
                            displayFormulas += equations.count
                            return
                        }
                        if block.kind == .equation, math != nil { formulaImageFallbacks += 1 }
                        let path = try preparedAssets[key] ?? assetPath(block, page: index)
                        if block.kind == .figure && options.figureFormat == .pdf {
                            let caption = block.text.map {
                                "\n\n" + Self.paragraph($0, formulas: inline, mentions: links[key] ?? [])
                            } ?? ""
                            markdown = Self.sourceLocation(block, page: index + 1)
                                + "\n\n[Open figure PDF](\(path))" + caption
                        } else {
                            markdown = Self.imageLink(block, page: index + 1, path: path, formulas: inline,
                                                      mentions: links[key] ?? [])
                        }
                    }
                    try write(markdown)
                    if let note = block.note { try write(Self.paragraph(note)) }
                }
            }
        }
        if let notes = article.footnotes {
            try write("## Footnotes")
            let links = Dictionary(uniqueKeysWithValues: (article.footnoteLinks ?? []).map { ($0.index, $0) })
            for (index, note) in notes.enumerated() {
                let body = Self.paragraph(note.text, formulas: math?.inline["note:\(index)"] ?? [])
                if let link = links[index] {
                    let returns = link.backlinks.map { "[↩](#\($0))" }.joined(separator: " ")
                    try write("<a id=\"\(link.identifier)\"></a>\n\n" + body + (returns.isEmpty ? "" : " " + returns))
                } else {
                    try write(body)
                }
            }
        }
        try file.close()
        func publish(_ staged: URL, to destination: URL) throws {
            if options.overwrite {
                if rename(staged.path, destination.path) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                // A link publishes atomically and fails if another export got here first.
                do { try files.linkItem(at: staged, to: destination) }
                catch where files.fileExists(atPath: destination.path) { throw PaperError.outputExists }
            }
        }
        if let layoutPDF {
            let parent = layoutPDF.deletingLastPathComponent()
            try files.createDirectory(at: parent, withIntermediateDirectories: true)
            let staged = parent.appendingPathComponent(".ioom-layout-\(UUID().uuidString).tmp")
            defer { try? files.removeItem(at: staged) }
            try drawLayoutOverlay(for: article, formulas: math, to: staged)
            try publish(staged, to: layoutPDF)
        }
        try publish(temporary, to: output)
        return MarkdownExportResult(pages: article.pageCount, ocrPages: article.ocrPageCount,
                                    emptyPages: article.emptyPageCount, images: images,
                                    figureImageFallbacks: figureImageFallbacks, displayFormulas: displayFormulas,
                                    inlineFormulas: math?.inline.values.reduce(0) { $0 + $1.count } ?? 0,
                                    formulaImageFallbacks: formulaImageFallbacks, ocrErrors: article.ocrErrors)
    }

    private static let pathCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._/"))

    private static func shortDigest(_ fingerprint: SHA256.Digest) -> String {
        fingerprint.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func sidebarForMarkdown(_ article: PaperArticle) -> [PaperText] {
        let sidebar = article.publicationSidebar ?? []
        guard !sidebar.isEmpty else { return [] }
        let disclosures = (article.information?.disclosures ?? []).filter { $0.evidence.count > 1 }
        let body = (article.sections ?? []).flatMap { $0.blocks ?? [] }
        return sidebar.filter { item in
            !disclosures.contains { disclosure in
                disclosure.evidence.contains { $0.regions == item.regions && $0.text == item.text }
                    && disclosure.evidence.contains { evidence in
                        evidence.regions != item.regions && body.contains {
                            $0.regions == evidence.regions && $0.block.text == evidence.text
                        }
                    }
            }
        }
    }

    private static func frontBlocks(_ front: PaperFrontMatter, abstractFormulas: [FormulaOCRResult.Inline]) -> [String] {
        var blocks: [String] = []
        if let title = front.title { blocks.append("# " + escape(title.text)) }
        if let authors = front.authors, !authors.isEmpty {
            let names = authors.map { author in
                let markers = (author.affiliationMarkers ?? []) + (author.noteMarkers ?? [])
                let suffix = markers.isEmpty ? "" : "<sup>" + escape(markers.joined(separator: ", ")) + "</sup>"
                return escape(author.name) + suffix
            }.joined(separator: ", ")
            blocks.append("**Authors** " + names)
        } else if let byline = front.byline {
            blocks.append("**Authors** " + escape(byline.text))
        }
        if let affiliations = front.affiliations {
            blocks.append("**Affiliations**\n\n" + affiliations.map { item in
                "- " + (item.marker.map { "**\($0).** " } ?? "") + escape(item.name.text)
            }.joined(separator: "\n"))
        }
        if let notes = front.authorNotes { blocks.append("**Author notes** " + escape(notes.text)) }
        if let contact = front.correspondence { blocks.append("**Correspondence** " + escape(contact.text)) }
        if let publication = front.publication { blocks.append("**Publication** " + escape(publication.text)) }
        if let doi = front.doi { blocks.append("**DOI** " + escape(doi.text)) }
        if let abstract = front.abstract {
            blocks.append("## " + (front.abstractHeading ?? "Abstract"))
            blocks.append(paragraph(abstract.text, formulas: abstractFormulas))
        }
        if let keywords = front.keywords { blocks.append(paragraph(keywords.text)) }
        return blocks
    }

    private static func sourceLocation(_ block: PaperBlock, page: Int) -> String {
        let bounds = block.bounds
        let rect = [bounds.minX, bounds.minY, bounds.width, bounds.height].map {
            String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double($0))
        }.joined(separator: ",")
        return "<!-- ioom-pdf page=\(page) rect=\(rect) -->"
    }

    static func displayMath(_ equations: [FormulaOCRResult.Display], expected: [PaperEquationNumber]) -> String? {
        guard !equations.isEmpty, equations.compactMap(\.number) == expected.map(\.value) else { return nil }
        var blocks: [String] = []
        for equation in equations {
            guard let latex = safeMath(equation.latex), !latex.contains("\\tag") else { return nil }
            let tag = equation.number.map { "\\tag{\($0)}" } ?? ""
            blocks.append("$$\n" + latex + (tag.isEmpty ? "" : "\n" + tag) + "\n$$")
        }
        return blocks.joined(separator: "\n\n")
    }

    private static func safeMath(_ input: String) -> String? {
        let latex = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !latex.isEmpty, !latex.contains("$"), !latex.contains("<!--"),
              latex.range(of: #"\\(?:html(?:Id|Class|Data|Style)|href|url|includegraphics|input|write|require)\b"#,
                          options: .regularExpression) == nil else { return nil }
        return latex
    }

    private static func imageLink(_ block: PaperBlock, page: Int, path: String,
                                  formulas: [FormulaOCRResult.Inline],
                                  mentions: [(index: Int, link: PaperCitation)]) -> String {
        let label = block.text ?? block.kind.rawValue.capitalized
        let image = "![\(escape(label))](\(path))"
        let caption = block.text.map { "\n\n" + paragraph($0, formulas: formulas, mentions: mentions) } ?? ""
        return sourceLocation(block, page: page) + "\n\n" + image + caption
    }

    private static func algorithmLine(_ step: PaperAlgorithmLine, formulas: [FormulaOCRResult.Inline]) -> String {
        let label = step.label.map { "`\($0)` " } ?? ""
        let indentation = String(repeating: "&nbsp;", count: min(step.indentation, 24) * 4)
        return label + indentation + paragraph(step.text, formulas: formulas)
    }

    static func structuredTable(_ structure: PaperTable, caption: String?,
                                        formulas: [FormulaOCRResult.Inline],
                                        cellFormulas: (Int, Int) -> [FormulaOCRResult.Inline]) -> String {
        let headers = structure.rows.prefix { $0.role == .header }
        let prefix = caption.map { paragraph($0, formulas: formulas) + "\n\n" } ?? ""
        if headers.count == 1 && !structure.rows.contains(where: { row in
            row.cells.contains { $0.columnSpan > 1 || ($0.rowSpan ?? 1) != 1 }
        }) {
            let lines = structure.rows.enumerated().map { index, row in
                let cells = row.cells.enumerated().map { column, cell in
                    styledCell(cell, html: false, formulas: cellFormulas(index, column))
                }
                return "| " + cells.joined(separator: " | ") + " |"
            }
            let separator = "|" + String(repeating: " --- |", count: structure.columnCount)
            return prefix + ([lines[0], separator] + lines.dropFirst()).joined(separator: "\n")
        }
        func htmlRow(_ index: Int) -> String {
            let row = structure.rows[index]
            let tag = row.role == .data ? "td" : "th"
            let cells = row.cells.enumerated().compactMap { column, cell -> String? in
                let height = cell.rowSpan ?? 1
                guard height != 0 else { return nil }
                let vertical = height > 1 ? " rowspan=\"\(height)\"" : ""
                let span = cell.columnSpan > 1 ? " colspan=\"\(cell.columnSpan)\"" : ""
                let text = styledCell(cell, html: true, formulas: cellFormulas(index, column))
                return "<\(tag)\(span)\(vertical)>\(text)</\(tag)>"
            }.joined()
            return "<tr>\(cells)</tr>"
        }
        let header = headers.indices.map(htmlRow).joined(separator: "\n")
        let body = structure.rows.indices.dropFirst(headers.count).map(htmlRow).joined(separator: "\n")
        return prefix + "<table>\n<thead>\n" + header + "\n</thead>\n<tbody>\n" + body + "\n</tbody>\n</table>"
    }

    static func styledCell(_ cell: PaperTable.Cell, html: Bool, formulas: [PaperInlineFormula]) -> String {
        func encode(_ value: String, math: Bool) -> String {
            if html {
                return value.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            }
            return (math ? value : escape(value)).replacingOccurrences(of: "|", with: "\\|")
        }
        func style(_ text: String, _ run: PaperTable.TextRun) -> String {
            let bold = run.isBold ? "<strong>" + text + "</strong>" : text
            return run.isUnderlined ? "<u>" + bold + "</u>" : bold
        }
        guard !formulas.isEmpty else {
            return cell.runs.map { style(encode($0.text, math: false), $0) }.joined()
        }
        // A formula may cross style boundaries. Emit it once and keep the
        // original styling on either side, even with non-BMP characters.
        let text = cell.text
        let edits = inlineEdits(text, references: [], formulas: formulas)
        var offset = 0
        var output = ""
        for run in cell.runs {
            let end = offset + run.text.utf16.count
            var cursor = offset
            for edit in edits where edit.range.location < end && NSMaxRange(edit.range) > offset {
                if cursor < edit.range.location {
                    let part = NSRange(location: cursor - offset, length: edit.range.location - cursor)
                    output += style(encode((run.text as NSString).substring(with: part), math: false), run)
                }
                if edit.range.location >= offset && !edit.markdown.isEmpty {
                    output += style(encode(edit.markdown, math: true), run)
                }
                cursor = min(end, NSMaxRange(edit.range))
            }
            if cursor < end {
                output += style(encode((run.text as NSString).substring(from: cursor - offset), math: false), run)
            }
            offset = end
        }
        return output
    }

    private static func table(_ rows: [[String]], caption: String?, formulas: [FormulaOCRResult.Inline]) -> String {
        guard let header = rows.first else { return "" }
        var lines: [String] = []
        if let caption { lines.append(paragraph(caption, formulas: formulas) + "\n") }
        lines.append(tableRow(header))
        lines.append("|" + String(repeating: " --- |", count: header.count))
        lines += rows.dropFirst().map(tableRow)
        return lines.joined(separator: "\n")
    }

    private static func tableRow(_ values: [String]) -> String {
        "| " + values.map { escape($0).replacingOccurrences(of: "|", with: "\\|") }
            .joined(separator: " | ") + " |"
    }

    static func paragraph(_ text: String, references: [PaperReference] = [],
                          formulas: [FormulaOCRResult.Inline] = [],
                          mentions: [(index: Int, link: PaperCitation)] = []) -> String {
        let insertions = inlineEdits(text, references: references, formulas: formulas, mentions: mentions)
        var escaped = ""
        var start = text.startIndex
        for item in insertions {
            guard let range = Range(item.range, in: text), start <= range.lowerBound else { continue }
            escaped += escape(String(text[start..<range.lowerBound]))
            escaped += item.markdown
            start = range.upperBound
        }
        escaped += escape(String(text[start...]))
        if escaped.hasPrefix("• ") { return "- " + escaped.dropFirst(2) }
        return escaped.replacingOccurrences(of: #"^(\d{1,9})([.)])(?=\s)"#, with: "$1\\\\$2",
                                            options: .regularExpression)
    }

    private static func inlineEdits(_ text: String, references: [PaperReference], formulas: [PaperInlineFormula],
                                    mentions: [(index: Int, link: PaperCitation)] = [])
        -> [(range: NSRange, markdown: String)] {
        var insertions: [(range: NSRange, markdown: String)] = references.compactMap { reference in
            guard let range = Range(reference.range, in: text) else { return nil }
            if let note = reference.note {
                return (reference.range, "<sup><a id=\"\(note.identifier)\" href=\"#\(reference.target)\">\(note.marker)</a></sup>")
            }
            return (reference.range, "[\(escape(String(text[range])))](#\(reference.target))")
        }
        for (index, link) in mentions {
            guard let range = Range(link.range, in: text), let first = link.targets.first else { continue }
            let prefix = index < 0 ? "" : "<a id=\"mention-\(index)\"></a>"
            let label = escape(String(text[range]))
            let extra = link.targets.dropFirst().enumerated().map { n, id in " [↗\(n + 2)](#\(id))" }.joined()
            insertions.append((link.range, prefix + "[\(label)](#\(first))" + extra))
        }
        let textLength = text.utf16.count
        func editRange(_ start: Int, _ length: Int) -> NSRange? {
            guard start >= 0, length > 0, start <= textLength, length <= textLength - start else { return nil }
            return NSRange(location: start, length: length)
        }
        let reserved = insertions.map(\.range) + formulas.compactMap { editRange($0.start, $0.length) }
        let noteRanges = references.compactMap { $0.note == nil ? nil : $0.range }
        for formula in formulas {
            guard let range = editRange(formula.start, formula.length),
                  !noteRanges.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                  let latex = safeMath(formula.latex), !latex.contains(where: \.isNewline) else { continue }
            let prefix = formula.prefixSpace == true ? " " : ""
            let suffix = formula.suffixSpace == true ? " " : ""
            insertions.append((range, prefix + "$" + latex + "$" + suffix))
            for fragment in formula.detached ?? [] {
                guard let omitted = editRange(fragment.start, fragment.length),
                      !reserved.contains(where: { NSIntersectionRange(omitted, $0).length > 0 }) else { continue }
                if omitted.location != 0 && NSMaxRange(omitted) != textLength {
                    guard let inner = Range(omitted, in: text),
                          let accent = text[inner].first,
                          "¯ˆ˜˙̈⃗".unicodeScalars.contains(where: { String($0) == String(accent) }),
                          text[inner].dropFirst().allSatisfy(\.isWhitespace) else { continue }
                }
                insertions.append((omitted, ""))
            }
        }
        var end = 0
        return insertions.sorted { $0.range.location < $1.range.location }.filter { item in
            guard item.range.location >= end, Range(item.range, in: text) != nil else { return false }
            end = NSMaxRange(item.range)
            return true
        }
    }

    private static func escape(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\\", "*", "_", "[", "]", "`", "$", "~", "#": escaped.append("\\"); escaped.append(character)
            default: escaped.append(character)
            }
        }
        if escaped.hasPrefix("---") || escaped.hasPrefix("- ") || escaped.hasPrefix("+ ") {
            escaped.insert("\\", at: escaped.startIndex)
        }
        return escaped
    }
}
