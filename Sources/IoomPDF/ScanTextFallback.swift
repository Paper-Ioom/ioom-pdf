import CoreGraphics
import Darwin
import Foundation

/// A local CPU recognizer for image-only pages when the process cannot use Vision.
/// Library clients supply the executable. Never search the document directory.
enum ScanTextFallback {
    struct LanguagePlan: Equatable {
        let models: String
        let recoverPrintedHan: Bool
        var missingModels: [String] = []
        var modelDirectory: URL?

        /// Accept only known tags, never pass arbitrary request text to -l.
        /// TESSDATA_PREFIX overrides the installation's shared model directory.
        static func select(_ tags: [String], executable: URL?,
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Self? {
            var required: [String] = []
            for raw in tags {
                let tag = raw.lowercased().replacingOccurrences(of: "_", with: "-")
                let model: String
                switch tag {
                case "zh", "zh-hans", "zh-cn", "zh-sg", "zh-hans-cn", "zh-hans-sg": model = "chi_sim"
                case "zh-hant", "zh-tw", "zh-hk", "zh-mo", "zh-hant-tw", "zh-hant-hk", "zh-hant-mo": model = "chi_tra"
                case "en": model = "eng"
                default:
                    guard tag.hasPrefix("en-") else { return nil }
                    model = "eng"
                }
                if !required.contains(model) { required.append(model) }
            }
            let chinese = required.filter { $0 != "eng" }
            guard !chinese.isEmpty else { return Self(models: "eng", recoverPrintedHan: tags.isEmpty) }
            guard let executable else {
                return Self(models: "eng", recoverPrintedHan: true, missingModels: required)
            }
            let directories: [URL]
            if let path = environment["TESSDATA_PREFIX"] {
                directories = [URL(fileURLWithPath: path, isDirectory: true)]
            } else {
                directories = [executable, executable.resolvingSymlinksInPath()].map {
                    $0.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("share/tessdata")
                }
            }
            // A single invocation cannot combine models from different
            // directories. Prefer Chinese coverage, then additional languages.
            var chosen: URL?
            var models: [String] = []
            for directory in directories {
                let available = required.filter { name in
                    FileManager.default.isReadableFile(atPath: directory.appendingPathComponent(name + ".traineddata").path)
                }
                let han = available.filter { $0 != "eng" }.count
                let prior = models.filter { $0 != "eng" }.count
                if han > prior || (han == prior && available.count > models.count) {
                    chosen = directory
                    models = available
                }
            }
            let missing = required.filter { !models.contains($0) }
            guard models.contains(where: { $0 != "eng" }) else {
                return Self(models: "eng", recoverPrintedHan: true, missingModels: missing)
            }
            return Self(models: models.joined(separator: "+"), recoverPrintedHan: false, missingModels: missing,
                        modelDirectory: chosen)
        }
    }

    static func recognize(_ image: CGImage, size: CGSize, executable: URL,
                          tables: [ScannedTable] = [], sourceDPI: () -> CGFloat = { 0 },
                          session: TesseractSession? = nil, language: LanguagePlan? = nil) throws -> [TextLine] {
        let dense = tables.count == 1 && prefersDenseRead(image, size: size, grid: tables[0].grid, sourceDPI: sourceDPI)
        var result = try read(image, size: size, executable: executable, tables: tables, dense: dense, session: session, language: language)
        let tags = result.filter { $0.text.hasPrefix("(") && PageLayout.equationNumber($0.text) != nil }
        let hasDuplicates = Set(tags.map(\.text)).count < tags.count
        // An isolated "(11)" can be reported as one word, or split
        // into several fragments. Re-read the original image at a larger
        // scale only for short boxes matching an established label column.
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        let retryLimit = 6
        var attempts = 0
        func readLabel(_ bounds: CGRect, expected: String?) -> TextLine? {
            let frame = bounds.applying(scale)
            let area = CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(),
                              width: frame.width.rounded(), height: frame.height.rounded())
                .insetBy(dx: -(3 * scale.a).rounded(), dy: -(3 * scale.d).rounded())
            guard let piece = image.cropping(to: area),
                  let buffer = CGContext(data: nil, width: piece.width * 2, height: piece.height * 2,
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            buffer.interpolationQuality = .high
            buffer.draw(piece, in: CGRect(x: 0, y: 0, width: buffer.width, height: buffer.height))
            attempts += 1
            guard let enlarged = buffer.makeImage(),
                  let words = try? read(enlarged, size: bounds.insetBy(dx: -3, dy: -3).size,
                                        executable: executable, isolated: true, session: session, language: language) else { return nil }
            let text = words.map(\.text).joined()
            guard text.hasPrefix("("), let value = PageLayout.equationNumber(text),
                  expected == nil || value == expected,
                  text == "(\(value))" else { return nil }
            return TextLine(text: text, bounds: bounds)
        }
        for line in result where line.text.count <= 5 && attempts < retryLimit {
            let h = line.bounds.height
            var bounds = line.bounds
            if line.text == "(", let close = result.first(where: {
                $0.text == ")" && abs($0.bounds.midY - line.bounds.midY) < h * 0.25
                    && $0.bounds.minX > line.bounds.maxX && $0.bounds.maxX - line.bounds.minX < h * 2.5
            }) {
                bounds = bounds.union(close.bounds)
            }
            guard (6...24).contains(h), (1...2.5).contains(bounds.width / h) else { continue }
            let expected: String?
            if tags.contains(where: { $0.bounds.intersects(bounds) }) {
                // A syntactically valid tag may still duplicate its neighbor.
                // The sequence only nominates a crop. OCR must confirm the digit.
                guard hasDuplicates, let missing = duplicateLabelCandidate(line, among: tags) else { continue }
                expected = missing
            } else {
                let aligned = tags.lazy.filter { abs($0.bounds.maxX - bounds.maxX) < 2 && abs($0.bounds.height - h) < 2 }
                    .prefix(2).count == 2
                // On a page with a single equation even one damaged digit
                // leaves no recognized tags. Use the text margin to nominate
                // a crop, never to infer the printed number.
                guard aligned || ((line.text.hasPrefix("(") || line.text.hasSuffix(")"))
                    && PageLayout.isIsolatedScanLabel(bounds, in: result, size: size)) else { continue }
                expected = nil
            }
            guard let recovered = readLabel(bounds, expected: expected) else { continue }
            result.removeAll { bounds.contains($0.bounds.center) }
            result.append(recovered)
        }
        // A completely omitted number has no OCR box to enlarge. Give these
        // lower-priority proposals only the remaining per-page retry budget.
        for bounds in omittedLabelBounds(among: result, size: size, image: image, limit: retryLimit - attempts) {
            if let recovered = readLabel(bounds, expected: nil) { result.append(recovered) }
        }
        // Sparse segmentation can discard isolated digits. Use one dense
        // read per affected grid, not one subprocess per missing cell.
        let page = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for table in tables.prefix(2) {
            let frame = table.bounds.applying(scale).integral.intersection(page)
            guard !frame.isEmpty, frame.width * frame.height <= 6_000_000 else { continue }
            let unread = table.unreadCells(in: image, size: size, lines: result)
            guard !unread.isEmpty else { continue }
            // The final cell reader already decodes isolated arrow glyphs
            // from the raster. Do not run a whole text pass for these.
            let content = ScannedCellContent(image: image, size: size)
            var missing = unread.filter { content?.text([], in: $0) == nil }
            guard !missing.isEmpty else { continue }
            let crop = retryRegion(missing, scale: scale, frame: frame)
            if let batch = packedCells(image, missing: missing, scale: scale, frame: frame,
                                       allowLocalRetry: crop != nil) {
                let pixels = CGSize(width: batch.image.width, height: batch.image.height)
                let points = pixels.applying(scale.inverted())
                let words = try? read(batch.image, size: points, executable: executable,
                                      tablePixels: CGRect(origin: .zero, size: pixels), session: session, language: language)
                let restored = restoreCells(words ?? [], ink: batch.ink, size: points)
                result += restored
                // Existing small contact sheets stay single-pass. When a
                // larger sheet replaced a dense re-read, retain the original
                // spacing around unresolved slots in a single local strip.
                guard crop != nil, pixels.width * pixels.height > frame.width * frame.height / 10 else { continue }
                missing.removeAll { cell in restored.contains { cell.contains($0.bounds.center) } }
                guard !missing.isEmpty else { continue }
            }
            guard let extra = try? read(image, size: size, executable: executable,
                                        tables: [table], tablePixels: crop ?? frame, session: session, language: language) else { continue }
            result += extra.filter { line in
                line.text.contains(where: { $0.isLetter || $0.isNumber })
                    && missing.contains { $0.insetBy(dx: -1, dy: -1).contains(line.bounds) }
            }
        }
        return result
    }

    /// Missing boxes come from unreadCells, which verifies both absence
    /// of a first-pass word and visible ink. Keep nearby context for
    /// segmentation. Dispersed boxes and small tables keep the dense pass.
    static func retryRegion(_ missing: [CGRect], scale: CGAffineTransform, frame: CGRect) -> CGRect? {
        guard (1...48).contains(missing.count), frame.width * frame.height >= 300_000,
              scale.a > 0, scale.d > 0 else { return nil }
        let box = missing.reduce(CGRect.null) { $0.union($1) }.applying(scale).integral
        guard box.isFiniteRegion, frame.contains(box) else { return nil }
        let crop = box.insetBy(dx: -10, dy: -10).intersection(frame)
        return crop.width * crop.height <= frame.width * frame.height / 8 ? crop : nil
    }

    /// Sparse page segmentation drops isolated glyphs in widely spaced
    /// columns. Inspect a few records on the cleaned raster before paying
    /// for OCR. Sparse worksheets and multi-table layouts keep sparse mode.
    static func prefersDenseRead(_ image: CGImage, size: CGSize, grid: TableGrid,
                                 sourceDPI: () -> CGFloat = { 0 }) -> Bool {
        let columns = grid.columns.count - 1
        guard (3...12).contains(columns), grid.rows.count >= 6, grid.verticalRules != nil,
              grid.bounds.width >= size.width * 0.65, image.bitsPerPixel == 8,
              image.bytesPerRow >= image.width, size.width > 0, size.height > 0,
              CGRect(origin: .zero, size: size).contains(grid.bounds),
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * image.height else { return false }
        defer { withExtendedLifetime(data) {} }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        var short = Array(repeating: 0, count: columns)
        for row in 1..<min(6, grid.rows.count - 1) {
            let top = Int((grid.rows[row] + 1.5) * sy), bottom = Int((grid.rows[row + 1] - 1.5) * sy)
            guard top < bottom else { return false }
            var small: [Int] = [], filled = 0
            for col in 0..<columns {
                let x0 = Int((grid.columns[col] + 1.5) * sx), x1 = Int((grid.columns[col + 1] - 1.5) * sx)
                guard x0 < x1 else { return false }
                var left = x1, right = x0, first = bottom, last = top
                pixels: for y in stride(from: top, to: bottom, by: 2) {
                    let line = bytes.advanced(by: y * image.bytesPerRow)
                    for x in x0..<x1 where line[x] < 155 {
                        left = min(left, x)
                        right = max(right, x + 1)
                        first = min(first, y)
                        last = y + 1
                        if CGFloat(right - left) > 12 * sx || CGFloat(last - first) > 14 * sy { break pixels }
                    }
                }
                if right > left {
                    filled += 1
                    let height = CGFloat(last - first) / sy
                    if (3...14).contains(height), CGFloat(right - left) <= min(12, 1.4 * height) * sx {
                        small.append(col)
                    }
                }
            }
            if filled * 2 > columns {
                for col in small { short[col] += 1 }
            }
        }
        guard short.filter({ $0 >= 3 }).count >= 2 else { return false }
        // In tall, mixed prose rows, upsampled glyphs can turn into
        // punctuation when read as a single text block. Consult the PDF
        // image density only for this ambiguous subset of pages.
        if grid.bounds.height > 60 * CGFloat(grid.rows.count - 1) {
            let dpi = sourceDPI()
            if dpi > 0 && dpi < 180 { return false }
        }
        return true
    }

    /// Sparse OCR can drop an entire index column while also splitting marked
    /// numbers. Retry one captioned block only if several records have this damage.
    static func damagedRecordRegion(_ lines: [TextLine], size: CGSize, excluding: [ScannedTable]) -> CGRect? {
        guard (5...2048).contains(lines.count), lines.contains(where: { $0.text.contains("?") }),
              lines.contains(where: { PageLayout.captionKind($0.text) == .table }) else { return nil }
        let rows = tableBaselines(lines, tolerance: 3.5, bounds: \.bounds).map(ScanBand.init)
        var i = 0
        while i < rows.count {
            let first = i
            var damaged = 0
            while i < rows.count {
                let row = rows[i]
                if i > first, row.center - rows[i - 1].center >= row.height * 3.8 { break }
                let uncertain = row.words.contains { word in
                    word.text.count <= 10 && word.text.contains("?") && word.text.contains(where: \.isNumber)
                }
                guard row.numeric || (uncertain && row.words.filter({ ScanBand.number($0.text) }).count >= 2)
                else { break }
                if uncertain { damaged += 1 }
                i += 1
            }
            if i == first { i += 1; continue }
            guard first >= 2, damaged >= 2, (3...32).contains(i - first) else { continue }
            let header = rows[first - 1], h = header.height
            guard header.words.count >= 3, rows[first].center - header.center < 3 * h,
                  rows[max(0, first - 4)..<(first - 1)].contains(where: {
                      header.center - $0.center < 8 * h && PageLayout.captionKind($0.words.map(\.text).joined(separator: " ")) == .table
                  }) else { continue }
            let region = rows[first..<i].reduce(header.bounds) { $0.union($1.bounds) }
                .insetBy(dx: -4 * h, dy: -h * 0.8).intersection(CGRect(origin: .zero, size: size))
            guard region.isFiniteRegion, !excluding.contains(where: { $0.bounds.intersects(region) }) else { continue }
            return region
        }
        return nil
    }

    static func recoverRecords(_ lines: [TextLine], image: CGImage, size: CGSize, excluding: [ScannedTable],
                               executable: URL, session: TesseractSession?) -> ScannedTable? {
        guard let region = damagedRecordRegion(lines, size: size, excluding: excluding) else { return nil }
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = region.applying(scale).integral.intersection(whole)
        guard crop.width * crop.height <= min(1_000_000, whole.width * whole.height / 4),
              let extra = try? read(image, size: size, executable: executable, tablePixels: crop, session: session)
        else { return nil }
        let tables = ScannedTable.aligned(in: image, size: size, lines: extra, excluding: excluding)
        guard tables.count == 1, let table = tables.first, table.bounds.height >= region.height * 0.8,
              table.bounds.width >= region.width * 0.6 else { return nil }
        return table
    }

    /// A missing first column often consists entirely of isolated digits.
    /// Only re-read visible ink. Never extrapolate a sequence of row numbers.
    /// At most one compact sheet per page, with no dense full-table retry.
    static func recoverColumn(in tables: inout [ScannedTable], image: CGImage, size: CGSize, executable: URL,
                              session: TesseractSession? = nil) {
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        for i in tables.indices {
            guard let table = tables[i].inferred else { continue }
            let missing = table.rows.compactMap { row -> CGRect? in
                guard row.role == .data, let first = row.cells.first, first.runs.isEmpty else { return nil }
                return first.bounds
            }
            guard (3...48).contains(missing.count),
                  let batch = packedCells(image, missing: missing, scale: scale,
                                          frame: CGRect(x: 0, y: 0, width: image.width, height: image.height)) else { continue }
            let sheet = scaledSheet(batch.image, heights: batch.ink.map { $0.height * scale.d })
            let pixels = CGSize(width: sheet.width, height: sheet.height)
            let points = CGSize(width: batch.image.width, height: batch.image.height).applying(scale.inverted())
            guard let words = try? read(sheet, size: points, executable: executable,
                                        tablePixels: CGRect(origin: .zero, size: pixels), session: session) else { return }
            let found = restoreCells(words, ink: batch.ink, size: points)
            guard found.count * 2 >= missing.count else { return }
            let rows = table.rows.map { row -> PaperTable.Row in
                guard row.role == .data, let first = row.cells.first, first.runs.isEmpty, let box = first.bounds,
                      let word = found.first(where: { box.contains($0.bounds) }) else { return row }
                let run = PaperTable.TextRun(text: word.text, isBold: false, isUnderlined: false)
                var cells = row.cells
                cells[0] = .init(runs: [run], columnSpan: 1, bounds: box)
                return .init(cells: cells, role: row.role, bounds: row.bounds)
            }
            tables[i].inferred = PaperTable(columnCount: table.columnCount, rows: rows)
            return
        }
    }

    /// Enlarge only small glyphs. Already legible crops retain the native
    /// sampling grid, which preserves decimal points and fine serifs.
    static func scaledSheet(_ image: CGImage, heights: [CGFloat]) -> CGImage {
        guard !heights.isEmpty else { return image }
        let middle = heights.sorted()[heights.count / 2]
        guard middle > 0, middle < 15 else { return image }
        let factor = min(2, 18 / middle)
        let w = Int((CGFloat(image.width) * factor).rounded()), h = Int((CGFloat(image.height) * factor).rounded())
        guard w * h <= 1_000_000,
              let buffer = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return image }
        buffer.interpolationQuality = .high
        buffer.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buffer.makeImage() ?? image
    }

    // Re-reading a long text table for a few isolated marks is expensive.
    // Pack only single-glyph crops, with enough whitespace for segmentation.
    // Dense numeric tables keep their surrounding text as recognition context.
    private static let slots = 6
    static func packedCells(_ image: CGImage, missing: [CGRect], scale: CGAffineTransform,
                            frame: CGRect, allowLocalRetry: Bool = false) -> (image: CGImage, ink: [CGRect])? {
        guard (2...96).contains(missing.count), image.bitsPerPixel == 8, image.bytesPerRow >= image.width,
              scale.a >= 0.5, scale.d >= 0.5, scale.a <= 12, scale.d <= 12 else { return nil }
        let dx = Int((40 * scale.a).rounded()), dy = Int((22 * scale.d).rounded())
        let width = slots * dx, height = ((missing.count + slots - 1) / slots) * dy
        // Combined area of the larger sheet and optional retry strip is
        // bounded by 1/5 + 1/8 of the original dense crop.
        guard CGFloat(width * height) <= frame.width * frame.height / (allowLocalRetry ? 5 : 10),
              let data = image.dataProvider?.data, let pixels = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let buffer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let raw = buffer.data else { return nil }
        defer { withExtendedLifetime(data) {} }
        raw.initializeMemory(as: UInt8.self, repeating: 255, count: buffer.bytesPerRow * height)
        var ink: [CGRect] = []
        for (i, cell) in missing.enumerated() {
            let rect = cell.insetBy(dx: 1.5, dy: 1.5).applying(scale)
            let x0 = max(0, Int(rect.minX)), x1 = min(image.width, Int(rect.maxX))
            let y0 = max(0, Int(rect.minY)), y1 = min(image.height, Int(rect.maxY))
            guard x0 < x1, y0 < y1 else { return nil }
            var left = x1, right = x0, top = y1, bottom = y0
            for y in y0..<y1 {
                let line = pixels.advanced(by: y * image.bytesPerRow)
                for x in x0..<x1 where line[x] < 155 {
                    left = min(x, left)
                    right = max(x + 1, right)
                    top = min(y, top)
                    bottom = y + 1
                }
            }
            let w = right - left, h = bottom - top
            guard w > 0, w <= dx, h > 0, w * 2 <= h * 3, h * 3 <= dy * 2 else { return nil }
            ink.append(CGRect(x: left, y: top, width: w, height: h).applying(scale.inverted()))
            let x = i % slots * dx + (dx - w) / 2, y = i / slots * dy + (dy - h) / 2
            for j in 0..<h {
                let line = pixels.advanced(by: (top + j) * image.bytesPerRow + left)
                raw.advanced(by: (y + j) * buffer.bytesPerRow + x).copyMemory(from: line, byteCount: w)
            }
        }
        return buffer.makeImage().map { ($0, ink) }
    }

    static func restoreCells(_ words: [TextLine], ink: [CGRect], size: CGSize) -> [TextLine] {
        guard !ink.isEmpty else { return [] }
        let dx = size.width / CGFloat(slots)
        let dy = size.height / CGFloat((ink.count + slots - 1) / slots)
        return ink.enumerated().compactMap { i, cell in
            let slot = CGRect(x: CGFloat(i % slots) * dx, y: CGFloat(i / slots) * dy, width: dx, height: dy)
            let found = words.filter { slot.intersects($0.bounds) }
            guard found.count == 1, let word = found.first, slot.contains(word.bounds),
                  let glyph = word.text.first, glyph.isLetter || glyph.isNumber,
                  word.text.count == 1 || (word.text.count == 2 && word.text.allSatisfy(\.isNumber)
                      && cell.width >= cell.height * 0.8) else { return nil }
            return TextLine(text: word.text, bounds: cell)
        }
    }

    /// Search only beside a tall, fragmented relation. Nearby full prose
    /// lines locate its column edge, and a blank strip isolates the last
    /// cluster of ink. Neither geometry nor sequence supplies the digits.
    static func omittedLabelBounds(among lines: [TextLine], size: CGSize, image: CGImage, limit: Int) -> [CGRect] {
        guard limit > 0, size.width > 0, size.height > 0, image.bitsPerPixel == 8 else { return [] }
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        lazy var pixels = image.dataProvider?.data
        var labels: [CGRect] = []
        let candidates = lines.lazy.filter { (16...60).contains($0.bounds.height) && $0.text.contains("=") }
        for line in candidates.prefix(limit) {
            let box = line.bounds
            let h = box.height
            guard CGRect(origin: .zero, size: size).contains(box), lines.contains(where: { other in
                let r = other.bounds
                let distance = max(box.minX - r.maxX, r.minX - box.maxX)
                return distance > 0 && distance < 2 * h && box.minY < r.midY
                    && r.midY < box.maxY && other.text.contains("=")
            }) else { continue }
            let margins = lines.compactMap { row -> CGFloat? in
                let r = row.bounds
                guard r.width >= size.width * 0.2, r.minX < box.midX, r.maxX > box.maxX + h,
                      abs(r.midY - box.midY) < 4 * h, r.height < h * 0.6 else { return nil }
                return r.maxX
            }.sorted()
            guard margins.count >= 3 else { continue }
            let edge = margins[margins.count / 2]
            let strip = CGRect(x: edge - h * 0.6, y: box.minY, width: h * 0.75, height: h)
            guard !lines.contains(where: { $0.bounds.intersects(strip) }),
                  let data = pixels, let bytes = CFDataGetBytePtr(data),
                  CFDataGetLength(data) >= image.bytesPerRow * image.height else { continue }
            let x0 = max(0, Int((edge - h * 1.25) * sx)), x1 = min(image.width, Int(strip.maxX * sx))
            let y0 = max(0, Int(box.minY * sy)), y1 = min(image.height, Int(box.maxY * sy))
            guard x0 < x1, y0 < y1 else { continue }
            var left = x1, right = x0, top = y1, bottom = y0
            let gap = max(2, Int(h * sx * 0.18))
            for x in (x0..<x1).reversed() {
                for y in y0..<y1 where bytes[y * image.bytesPerRow + x] < 155 {
                    left = x
                    right = max(right, x + 1)
                    top = min(top, y)
                    bottom = max(bottom, y + 1)
                }
                if right > left, left - x >= gap { break }
            }
            guard right > left, left - x0 >= gap, right < x1, top > y0, bottom < y1 else { continue }
            let label = CGRect(x: CGFloat(left) / sx, y: CGFloat(top) / sy,
                               width: CGFloat(right - left) / sx, height: CGFloat(bottom - top) / sy)
            guard (6...24).contains(label.height), (1...2.5).contains(label.width / label.height),
                  abs(label.midY - box.midY) < h * 0.2, abs(label.maxX - edge) < 3,
                  !lines.contains(where: { $0.bounds.intersects(label) }), !labels.contains(where: { $0.intersects(label) }),
                  PageLayout.isIsolatedScanLabel(label, in: lines, size: size) else { continue }
            labels.append(label)
        }
        return labels
    }

    /// Require a single missing integer between adjacent labels in the same column.
    /// Sub-equations, deliberate restarts and labels at a page edge are ambiguous.
    static func duplicateLabelCandidate(_ line: TextLine, among tags: [TextLine]) -> String? {
        let box = line.bounds
        let column = tags.filter { abs($0.bounds.maxX - box.maxX) < 2 && abs($0.bounds.height - box.height) < 2 }
        guard let above = column.filter({ $0.bounds.maxY < box.minY }).max(by: { $0.bounds.midY < $1.bounds.midY }),
              let below = column.filter({ $0.bounds.minY > box.maxY }).min(by: { $0.bounds.midY < $1.bounds.midY }),
              line.text == above.text || line.text == below.text,
              let label = PageLayout.equationNumber(above.text), let previous = Int(label),
              above.text == "(\(previous))", below.text == "(\(previous + 2))",
              !column.contains(where: { $0.text == "(\(previous + 1))" }) else { return nil }
        return String(previous + 1)
    }

    /// A crop keeps its parent stride. Borrow the provider's data only while
    /// copying to Tesseract or a PGM, never while the recognizer runs.
    struct Raster {
        let image: CGImage
        let rect: CGRect
        var width: Int { Int(rect.width) }
        var height: Int { Int(rect.height) }
        var stride: Int { image.bytesPerRow }

        init?(_ image: CGImage, crop: CGRect? = nil) {
            let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let rect = crop ?? whole
            guard image.bitsPerPixel == 8, image.bitsPerComponent == 8,
                  image.bytesPerRow >= image.width, image.width > 0, image.height > 0,
                  rect.isFiniteRegion, whole.contains(rect), rect.integral == rect else { return nil }
            self.image = image
            self.rect = rect
        }

        func withBytes(_ body: (UnsafePointer<UInt8>) throws -> Void) rethrows -> Bool {
            try autoreleasepool {
                guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
                      CFDataGetLength(data) / stride >= image.height else { return false }
                try withExtendedLifetime(data) {
                    try body(bytes.advanced(by: Int(rect.minY) * stride + Int(rect.minX)))
                }
                return true
            }
        }

        /// Stream padded rows to the CLI without retaining a second page-sized buffer.
        func writePGM(to url: URL) throws -> Bool {
            try withBytes { bytes in
                try Data().write(to: url)
                let file = try FileHandle(forWritingTo: url)
                try file.write(contentsOf: Data("P5\n\(width) \(height)\n255\n".utf8))
                if width == stride {
                    // A contiguous plane requires no row repacking.
                    try file.write(contentsOf: UnsafeRawBufferPointer(start: bytes, count: width * height))
                } else {
                    // Each entry excludes its row padding. Gathering the rows
                    // in the kernel avoids packing another copy in a Data.
                    var rows: [iovec] = []
                    rows.reserveCapacity(min(256, height))
                    for y in 0..<height {
                        let start = UnsafeMutableRawPointer(mutating: bytes.advanced(by: y * stride))
                        rows.append(iovec(iov_base: start, iov_len: width))
                        guard rows.count == 256 || y + 1 == height else { continue }
                        let written = Darwin.writev(file.fileDescriptor, rows, Int32(rows.count))
                        // A short write may stop midway through a row. Resume
                        // at exactly that byte, or fall back from a failed call.
                        if written < rows.count * width {
                            let pending = max(0, written)
                            for i in (pending / width)..<rows.count {
                                let offset = i == pending / width ? pending % width : 0
                                let tail = UnsafeRawBufferPointer(start: rows[i].iov_base.advanced(by: offset),
                                                                  count: width - offset)
                                try file.write(contentsOf: tail)
                            }
                        }
                        rows.removeAll(keepingCapacity: true)
                    }
                }
                try file.close()
            }
        }
    }

    static func read(_ image: CGImage, size: CGSize, executable: URL, isolated: Bool = false,
                     tables: [ScannedTable] = [], tablePixels: CGRect? = nil, dense: Bool = false,
                     session: TesseractSession? = nil, language: LanguagePlan? = nil) throws -> [TextLine] {
        guard executable.isFileURL, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              let raster = Raster(image, crop: tablePixels),
              let resolution = Int32(exactly: (72 * CGFloat(image.width) / size.width).rounded()), resolution > 0
        else { return [] }
        let models = language?.models ?? "eng"
        let width = raster.width, height = raster.height
        // Crops are secondary requests. Eliminate uniform ones before
        // paying for subprocess/model startup, including empty retry slots.
        if tablePixels != nil || isolated {
            var blank = false
            _ = raster.withBytes { pixels in
                blank = ScanQuality.isUniform(pixels, width: width, height: height, pitch: raster.stride)
            }
            if blank { return [] }
        }
        let region = raster.rect.applying(CGAffineTransform(scaleX: size.width / CGFloat(image.width),
                                                            y: size.height / CGFloat(image.height)))
        let mode = isolated ? 7 : (tablePixels == nil && !dense ? 11 : 6)
        let dpi = Int(resolution)
        let pixelSize = CGSize(width: width, height: height)
        func parse(_ tsv: String) -> [TextLine] {
            lines(tsv: tsv, pixels: pixelSize, size: tablePixels == nil ? size : region.size,
                  tables: tables, origin: region.origin, joinHan: models != "eng")
        }
        // The leased Homebrew engine is initialized with eng. Keep Chinese
        // requests isolated so an English lease cannot silently satisfy one.
        if models == "eng", let tsv = session?.recognize(executable: executable, raster: raster, dpi: dpi, mode: mode) {
            return parse(tsv)
        }
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("ioom-scan-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let input = scratch.appendingPathComponent("page.pgm")
        guard try raster.writePGM(to: input) else { return [] }
        let task = Process()
        task.executableURL = executable
        // Sparse text mode preserves isolated margin labels that automatic
        // paragraph segmentation tends to discard as noise.
        var arguments = [input.path, "stdout", "--dpi", String(dpi),
                         "-l", models, "--psm", String(mode)]
        if isolated { arguments += ["-c", "tessedit_char_whitelist=0123456789()"] }
        // A standalone training-data folder need not include configs/tsv.
        if let directory = language?.modelDirectory { arguments += ["--tessdata-dir", directory.path] }
        task.arguments = arguments + ["-c", "tessedit_create_tsv=1"]
        task.environment = ProcessInfo.processInfo.environment.merging(["OMP_THREAD_LIMIT": "1"]) { _, new in new }
        task.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        let result = try task.runOCRWorker { pipe.fileHandleForReading.readDataToEndOfFile() }
        guard task.terminationStatus == 0 else { return [] }
        return parse(String(decoding: result, as: UTF8.self))
    }

    static func lines(tsv: String, pixels: CGSize, size: CGSize, tables: [ScannedTable] = [],
                      origin: CGPoint = .zero, joinHan: Bool = false) -> [TextLine] {
        guard pixels.width > 0, pixels.height > 0 else { return [] }
        let sx = size.width / pixels.width, sy = size.height / pixels.height
        var result: [TextLine] = []
        var previous: Substring?
        var words: [Substring] = []
        var boxes: [CGRect] = []
        var bounds = CGRect.null
        func flush() {
            // Tesseract emits one word box per Han character. Join adjacent
            // ideographs without inserting whitespace or losing column gaps.
            if joinHan, words.count > 1 {
                var combined: [Substring] = [], merged: [CGRect] = []
                for (word, box) in zip(words, boxes) {
                    if let last = combined.last, let prev = merged.last,
                       last.unicodeScalars.last?.properties.isIdeographic == true,
                       word.unicodeScalars.first?.properties.isIdeographic == true,
                       box.minX - prev.maxX < max(box.height, prev.height) * 0.65 {
                        combined[combined.count - 1].append(contentsOf: word)
                        merged[merged.count - 1] = prev.union(box)
                    } else {
                        combined.append(word)
                        merged.append(box)
                    }
                }
                words = combined
                boxes = merged
            }
            if var line = TextLine(text: words.joined(separator: " "), bounds: bounds) {
                if words.count > 1 { line.wordBoxes = boxes }
                result.append(line)
            }
            boxes = []
            words.removeAll(keepingCapacity: true)
            bounds = .null
        }
        // Scan the tab and newline scalars once, reusing field storage.
        // Keep indices into the source for both the line key and OCR text.
        // CRLF produces an empty record, which the level check skips.
        let scalars = tsv.unicodeScalars
        var fields: [Substring] = []
        fields.reserveCapacity(11)
        var start = scalars.startIndex
        func accept(_ end: String.Index) {
            guard fields.count == 11, fields[0] == "5" else { return }
            let word = tsv[start..<end]
            guard !word.allSatisfy(\.isWhitespace),
                  let x = Int(fields[6]), let y = Int(fields[7]), let w = Int(fields[8]), let h = Int(fields[9]),
                  x >= 0, y >= 0, w > 0, h > 0, CGFloat(x) + CGFloat(w) <= pixels.width,
                  CGFloat(y) + CGFloat(h) <= pixels.height else { return }
            let box = CGRect(x: origin.x + CGFloat(x) * sx, y: origin.y + CGFloat(y) * sy,
                             width: CGFloat(w) * sx, height: CGFloat(h) * sy)
            let key = tsv[fields[2].startIndex..<fields[4].endIndex]
            let gap = box.minX - bounds.maxX
            let detachedNumber = gap > 0.8 * box.height && word.hasPrefix("(")
                && PageLayout.equationNumber(String(word)) != nil
            if previous != key || gap > 2 * max(box.height, bounds.height) || detachedNumber
                || tables.contains(where: { $0.separates(bounds.center, box.center) }) { flush() }
            previous = key
            bounds = bounds.union(box)
            words.append(word)
            boxes.append(box)
        }
        var isWord = scalars.first == "5"
        for i in scalars.indices {
            switch scalars[i].value {
            case 9 where isWord && fields.count < 11:
                fields.append(tsv[start..<i])
                start = scalars.index(after: i)
            case 10...13, 0x85, 0x2028, 0x2029:
                if isWord { accept(i) }
                fields.removeAll(keepingCapacity: true)
                start = scalars.index(after: i)
                isWord = start < scalars.endIndex && scalars[start] == "5"
            default: break
            }
        }
        if isWord { accept(scalars.endIndex) }
        flush()
        return result
    }
}
