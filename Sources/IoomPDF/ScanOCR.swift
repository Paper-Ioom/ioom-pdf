import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import Vision

enum ScanOCR {
    struct Observation {
        let line: TextLine
        let candidate: VNRecognizedText
    }

    struct Page {
        let image: CGImage
        let rows: [Observation]
        var layoutLines: [TextLine]? = nil
        var tables: [ScannedTable] = []
        var recoverPrintedHan = false
        var partialError: String?
        var lines: [TextLine] { layoutLines ?? rows.map(\.line) }
    }

    /// One drawing reader per serial page worker. Drawing scanned images on
    /// the long-lived PDFKit document keeps earlier pages' streams alive.
    /// Reuse only the input bytes. Amortize index reads on long documents
    /// by opening at most 64 drawing documents per worker.
    final class RenderSource {
        private let data: Data
        private let batchSize: Int
        private lazy var provider = CGDataProvider(data: data as CFData)
        private var document: CGPDFDocument?
        private var remaining = 0

        init(data: Data, pageCount: Int) {
            self.data = data
            batchSize = 1 + (max(1, pageCount) - 1) / 64
        }

        func render(_ geometry: PageGeometry, dpi: Double) throws -> CGImage {
            try autoreleasepool {
                if remaining == 0 {
                    document = provider.flatMap { CGPDFDocument($0) }
                    remaining = batchSize
                }
                defer {
                    remaining -= 1
                    if remaining == 0 { document = nil }
                }
                let number = geometry.page.pageNumber
                guard let document, document.isUnlocked, number > 0, number <= document.numberOfPages,
                      let page = document.page(at: number),
                      let copy = try? PageGeometry(reference: page, index: number - 1),
                      copy.size == geometry.size, copy.pdfToQuartz == geometry.pdfToQuartz else {
                    return try geometry.render(region: geometry.bounds, dpi: dpi, grayscale: true)
                }
                return try copy.render(region: copy.bounds, dpi: dpi, grayscale: true)
            }
        }
    }

    static func recognize(_ geometry: PageGeometry, languages: [String], fallback: URL? = nil,
                          dpi: Double = 216, detectTables: Bool = true, session: TesseractSession? = nil,
                          renderSource: RenderSource? = nil) throws -> Page {
        let image = try renderSource?.render(geometry, dpi: dpi)
            ?? geometry.render(region: geometry.bounds, dpi: dpi, grayscale: true)
        // Only rotated grids need both the corrected page and its rule-free
        // OCR copy. Release any intermediate tone correction before recognition.
        let (tables, input, transform, corrected, blank) = autoreleasepool {
            let prepared = ScanQuality.prepare(image, size: geometry.size, detectTables: detectTables)
            let input = ScannedTable.forRecognition(prepared.image, tables: prepared.tables)
            return (prepared.tables, input, prepared.toPage, prepared.toPage.isIdentity ? nil : prepared.image, prepared.blank)
        }
        // A constant original raster is a valid separator page. Returning
        // no text keeps its preview without reporting an OCR engine error.
        if blank { return Page(image: image, rows: []) }
        func finish(_ rows: [Observation], lines: [TextLine], englishFallback: Bool = false) -> Page {
            var scannedTables = tables
            var layoutLines = lines
            if detectTables {
                let size = geometry.size
                let candidates = alignmentLines(lines, rows: rows, size: size)
                layoutLines = candidates
                let executable = englishFallback ? fallback : nil
                var aligned = ScannedTable.aligned(in: input, size: size, lines: candidates, excluding: tables)
                if let executable, !aligned.isEmpty {
                    ScanTextFallback.recoverColumn(in: &aligned, image: input, size: size, executable: executable,
                                                   session: session)
                }
                scannedTables += aligned
                scannedTables += ScannedTable.captionTables(in: input, size: size, lines: candidates,
                                                             excluding: scannedTables, fallback: executable, session: session)
                if let executable, let table = ScanTextFallback.recoverRecords(candidates, image: input, size: size,
                    excluding: scannedTables, executable: executable, session: session) {
                    scannedTables.append(table)
                }
                // Prefer a complete form to a small ruled section within it.
                ScannedTable.integrateForms(in: input, size: size, lines: candidates, into: &scannedTables,
                                            fallback: executable, session: session)
                scannedTables += ScannedTable.worksheets(in: input, size: size, lines: candidates, excluding: scannedTables)
                if let grid = ScannedTextGrid.detect(in: input, size: size, lines: candidates,
                                                     excluding: scannedTables, fallback: executable, session: session) {
                    scannedTables.append(grid)
                } else if let numbered = ScannedTextGrid.numbered(in: input, size: size, lines: candidates,
                                                                    excluding: scannedTables, fallback: executable,
                                                                    session: session) {
                    scannedTables.append(numbered)
                }
            }
            guard let corrected else {
                return Page(image: image, rows: rows, layoutLines: layoutLines, tables: scannedTables)
            }
            let mapped = lines.compactMap { line in
                TextLine(text: line.text, bounds: line.bounds.applying(transform).intersection(geometry.bounds))
            }
            // Vision word boxes refer to the rotated raster. Keeping those candidates
            // would let footnote extraction crop unrelated pixels from the source.
            let content = ScannedCellContent(image: corrected, size: geometry.size)
            let mappedTables = scannedTables.map { $0.mappedToPage(transform, lines: lines, content: content) }
            return Page(image: image, rows: [], layoutLines: mapped, tables: mappedTables)
        }
        let observations: [VNRecognizedTextObservation]
        do {
            // Keep Vision's failed request and temporary buffers out of the
            // fallback recognizer's peak working set.
            observations = try autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                if !languages.isEmpty { request.recognitionLanguages = languages }
                preferCPU(for: request)
                try VNImageRequestHandler(cgImage: input, orientation: .up).perform([request])
                return request.results ?? []
            }
        } catch {
            let plan = ScanTextFallback.LanguagePlan.select(languages, executable: fallback)
            let missing = plan?.missingModels ?? []
            var warning: String?
            if !missing.isEmpty {
                let detail = plan?.recoverPrintedHan == true
                    ? "Only English OCR and limited printed Chinese table recognition were available."
                    : "Used the available languages only."
                warning = "Vision unavailable. Missing Tesseract data (\(missing.joined(separator: ", "))). " + detail
            }
            if let fallback, let plan, missing.isEmpty || detectTables || !plan.recoverPrintedHan,
               let lines = try? ScanTextFallback.recognize(input, size: geometry.size, executable: fallback, tables: tables,
                                                           sourceDPI: { PDFImagePlacements.scanDPI(on: geometry) },
                                                           session: session, language: plan),
               !lines.isEmpty {
                var page = finish([], lines: lines, englishFallback: plan.models == "eng")
                page.recoverPrintedHan = plan.recoverPrintedHan
                page.partialError = warning
                return page
            }
            if detectTables, plan?.recoverPrintedHan == true {
                let words = PrintedHan().ruledLines(tables, image: input, size: geometry.size)
                if !words.isEmpty {
                    var page = finish([], lines: words)
                    page.partialError = "Full-page OCR unavailable. Only printed Chinese grid cells were recognized."
                    return page
                }
            }
            throw ScanRecognitionError(underlying: error as NSError, surfaceStatus: surfaceAllocationStatus(),
                                       missing: missing)
        }

        let rows = observations.compactMap { observation -> Observation? in
            guard let candidate = observation.topCandidates(1).first,
                  let line = TextLine(text: candidate.string, bounds: points(observation.boundingBox, size: geometry.size))
            else { return nil }
            return Observation(line: line, candidate: candidate)
        }
        guard !tables.isEmpty else { return finish(rows, lines: rows.map(\.line)) }
        // Vision can report one observation across several cells. Keep
        // the original candidates for footnotes, and only split layout
        // lines when all word positions are available.
        let lines = rows.flatMap { row -> [TextLine] in
            let box = row.line.bounds
            let left = CGPoint(x: box.minX + 0.5, y: box.midY)
            let right = CGPoint(x: box.maxX - 0.5, y: box.midY)
            guard tables.contains(where: { $0.separates(left, right) }) else { return [row.line] }
            let words = row.candidate.string.split(whereSeparator: \.isWhitespace)
            guard words.count > 1 else { return [row.line] }
            let fragments = words.compactMap { word -> TextLine? in
                guard let rect = try? row.candidate.boundingBox(for: word.startIndex..<word.endIndex) else { return nil }
                return TextLine(text: String(word), bounds: points(rect.boundingBox, size: geometry.size))
            }
            return fragments.count == words.count ? fragments : [row.line]
        }
        return finish(rows, lines: lines)
    }

    /// Vision can put an entire borderless row in one observation. Query word
    /// geometry only after two numeric rows have nominated a possible table.
    private static func alignmentLines(_ lines: [TextLine], rows: [Observation], size: CGSize) -> [TextLine] {
        guard !rows.isEmpty, rows.count == lines.count else { return lines }
        let numeric = rows.indices.filter { i in
            let text = rows[i].line.text
            guard text.lazy.filter(\.isNumber).prefix(3).count == 3 else { return false }
            return text.split(whereSeparator: \.isWhitespace).lazy.filter {
                $0.contains(where: \.isNumber)
            }.prefix(3).count == 3
        }
        guard numeric.count >= 2 else { return lines }
        var selected = Set(numeric)
        for i in numeric {
            // Include nearby header rows, but do not ask Vision for every word
            // in the surrounding prose.
            for j in max(0, i - 2)..<i {
                let header = rows[j].line.bounds, row = rows[i].line.bounds
                if header.midY < row.midY, row.minY - header.maxY <= 3 * row.height,
                   header.maxX > row.minX, row.maxX > header.minX { selected.insert(j) }
            }
        }
        var result = lines
        var budget = 1024
        for i in selected.sorted() {
            let candidate = rows[i].candidate
            let words = candidate.string.split(whereSeparator: \.isWhitespace)
            guard words.count >= 2, words.count <= budget,
                  words == lines[i].text.split(whereSeparator: \.isWhitespace) else { continue }
            budget -= words.count
            let boxes = words.compactMap { word -> CGRect? in
                guard let rect = try? candidate.boundingBox(for: word.startIndex..<word.endIndex) else { return nil }
                let box = points(rect.boundingBox, size: size)
                return box.isFiniteRegion ? box : nil
            }
            if boxes.count == words.count { result[i].wordBoxes = boxes }
        }
        return result
    }

    static func points(_ box: CGRect, size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
    }

    /// Repeated survey charts sometimes contain their own title and count
    /// as pixels, with no separate caption in the text layer.
    static func chartTitles(in images: [CGRect], lines: [TextLine], geometry: PageGeometry,
                            languages: [String]) throws -> [PaperBlock] {
        guard (2...4).contains(images.count), let first = images.first,
              images.allSatisfy({ abs($0.minX - first.minX) < 5 && abs($0.width - first.width) < 5
                  && abs($0.height - first.height) < first.height * 0.05 }),
              !lines.contains(where: { PageLayout.captionKind($0.text) != nil }) else { return [] }
        let ordered = images.sorted { $0.minY < $1.minY }
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ a, b in
            a.maxY < b.minY && lines.contains { $0.bounds.minY >= a.maxY && $0.bounds.maxY <= b.minY
                && $0.bounds.width >= first.width * 0.55 }
        }), !lines.contains(where: { line in images.contains(where: { $0.contains(line.bounds.center) }) })
        else { return [] }
        var titles: [PaperBlock] = []
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        if !languages.isEmpty { request.recognitionLanguages = languages }
        preferCPU(for: request)
        for image in ordered {
            let strip = CGRect(x: image.minX, y: image.minY, width: image.width * 0.53, height: image.height * 0.29)
            let rows = try autoreleasepool { () throws -> [TextLine] in
                let preview = try geometry.render(region: strip, dpi: min(360, 1200 * 72 / strip.width), grayscale: true)
                try VNImageRequestHandler(cgImage: preview, orientation: .up).perform([request])
                return (request.results ?? []).compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.45 else { return nil }
                    let box = points(observation.boundingBox, size: strip.size)
                    return TextLine(text: candidate.string, bounds: box.offsetBy(dx: strip.minX, dy: strip.minY))
                }.sorted { $0.bounds.minY < $1.bounds.minY }
            }
            guard let title = chartTitle(rows) else { return [] }
            titles.append(title)
        }
        return titles
    }

    static func chartTitle(_ rows: [TextLine]) -> PaperBlock? {
        guard rows.count == 2 else { return nil }
        let name = rows[0], count = rows[1]
        guard name.text.first?.isUppercase == true, !name.text.hasSuffix("."), name.text.count < 64,
              count.text.range(of: #"^\d[\d,.\s]*\s+\p{L}{2,}$"#, options: .regularExpression) != nil,
              abs(name.bounds.minX - count.bounds.minX) < 4,
              (0...name.bounds.height * 1.5).contains(count.bounds.minY - name.bounds.maxY),
              count.bounds.height < name.bounds.height * 1.15 else { return nil }
        return PaperBlock(.heading, bounds: name.bounds.union(count.bounds),
                          text: name.text + " " + count.text, headingLevel: 2)
    }

    static func preferCPU(for request: VNRecognizeTextRequest) {
        // Accurate recognition on the CPU avoids first-use accelerator startup for scans.
        if #available(macOS 14, *) {
            guard let stages = try? request.supportedComputeStageDevices else { return }
            for (stage, devices) in stages {
                if let cpu = devices.first(where: { device in
                    if case .cpu = device { return true }
                    return false
                }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        } else {
            request.usesCPUOnly = true
        }
    }

    private static func surfaceAllocationStatus() -> CVReturn {
        // Check this only after a Vision error. The caller's process can be permitted to
        // render a CGImage but unable to allocate the surface-backed buffers Vision needs.
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        return CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                   attributes, &buffer)
    }
}

private struct ScanRecognitionError: LocalizedError {
    let underlying: NSError
    let surfaceStatus: CVReturn
    let missing: [String]

    var errorDescription: String? {
        let models = missing.isEmpty ? "" : "Missing Tesseract data (\(missing.joined(separator: ", "))). "
        let failure = models + "Vision text recognition failed (\(underlying.domain), code \(underlying.code))."
        if surfaceStatus != kCVReturnSuccess {
            return failure + " CoreVideo could not allocate an IOSurface-backed pixel buffer in this process (\(surfaceStatus))."
        }
        return failure + " " + underlying.localizedDescription
    }
}
