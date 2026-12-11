import CoreGraphics
import CoreText
import Foundation
import Vision

enum ScanFootnotes {
    struct Result {
        let body: [TextLine]
        let notes: [PaperBlock]
    }

    private struct Anchor {
        let row: Int
        let lead: FootnoteMark.Lead
        let crop: MarkerCrop
    }

    private struct Group {
        let firstBodyRow: Int
        let anchors: [Anchor]
        let end: Int
        let lane: [Int]
    }

    private struct Inline {
        let row: Int
        let range: NSRange
        let crop: MarkerCrop
        let literal: String?
    }

    private struct ShortLine {
        let afterRow: Int
        let bounds: CGRect
        let image: CGImage
        let raised: MarkerCrop?
    }

    private static let unreadRaisedMark = #"\s*[•®](?=[)\].,]|$)"#

    static func extract(from lines: [TextLine], before articleStarts: [CGFloat], layout: PageLayout,
                        scan: ScanOCR.Page) -> Result {
        let unchanged = Result(body: lines, notes: [])
        let hasMarkedRows = lines.contains {
            $0.bounds.minY > layout.size.height * 0.16 && FootnoteMark.leading($0.text) != nil
        }
        guard hasMarkedRows, let pixels = ScanPixels(scan.image, size: layout.size) else { return unchanged }
        let sections = [CGFloat(0)] + articleStarts.sorted() + [layout.size.height]
        var groups: [Group] = []
        for (top, bottom) in zip(sections, sections.dropFirst()) {
            let scoped = lines.indices.filter { lines[$0].bounds.minY >= top && lines[$0].bounds.minY < bottom }
            let lanes = Dictionary(grouping: scoped) { layout.column(for: lines[$0].bounds) ?? -1 }
            for lane in lanes.values {
                if let group = findGroup(lane, lines: lines, nextArticle: bottom < layout.size.height,
                                         layout: layout, scan: scan, pixels: pixels) {
                    groups.append(group)
                }
            }
        }
        guard !groups.isEmpty else { return unchanged }
        groups.sort { $0.anchors[0].row < $1.anchors[0].row }
        let inline = groups.map { group in
            let prefix = group.lane[group.firstBodyRow..<group.anchors[0].row]
            return findInline(in: prefix.map { $0 }, lines: lines, scan: scan, pixels: pixels)
        }
        let shortLines = groups.map { shortContinuations(in: $0, lines: lines, layout: layout, pixels: pixels) }
        let patches = groups.indices.flatMap { index in
            (groups[index].anchors.map(\.crop) + inline[index].map(\.crop)).map { MarkerReader.Input(image: $0.image) }
                + shortLines[index].map { MarkerReader.Input(image: $0.image, isText: true) }
        }
        let optical = MarkerReader.recognize(patches)
        var offset = 0
        var notes: [PaperBlock] = []
        var claimed: Set<Int> = []
        var replacements: [Int: [(NSRange, String)]] = [:]
        for (groupIndex, group) in groups.enumerated() {
            let candidates = inline[groupIndex]
            let fragments = shortLines[groupIndex]
            let anchorEnd = offset + group.anchors.count
            let inlineEnd = anchorEnd + candidates.count
            let groupEnd = inlineEnd + fragments.count
            let readings = Array(optical[offset..<anchorEnd])
            let marks = markers(for: group.anchors, readings: readings)
            let known = Set(marks.compactMap { $0 })
            for (candidate, reading) in zip(candidates, optical[anchorEnd..<inlineEnd]) {
                let mark = [candidate.literal, reading].compactMap({ $0 }).first(where: known.contains)
                    ?? (reading == nil && candidate.literal == nil
                        ? closestMark(to: candidate.crop, anchors: group.anchors, marks: marks) : nil)
                if let mark {
                    replacements[candidate.row, default: []].append((candidate.range, FootnoteMark.raised(mark)))
                }
            }
            var extraRows: [Int: TextLine] = [:]
            let fragmentReadings = Array(optical[inlineEnd..<groupEnd])
            let raisedSnippets = zip(fragments, fragmentReadings).compactMap { fragment, reading -> (Int, CGImage)? in
                guard let raised = fragment.raised, let reading,
                      reading.range(of: unreadRaisedMark, options: .regularExpression) != nil else { return nil }
                return (fragment.afterRow, raised.image)
            }
            let retried = MarkerReader.recognize(raisedSnippets.map { MarkerReader.Input(image: $0.1) }, level: .accurate)
            let raisedReadings = Dictionary(uniqueKeysWithValues: zip(raisedSnippets.map(\.0), retried).compactMap {
                row, digit in digit.flatMap { Int($0) != nil && known.contains($0) ? (row, $0) : nil }
            })
            for (fragment, reading) in zip(fragments, fragmentReadings) {
                guard var reading else { continue }
                if let digit = raisedReadings[fragment.afterRow] {
                    reading = reading.replacingOccurrences(of: unreadRaisedMark,
                                                           with: FootnoteMark.raised(digit), options: .regularExpression)
                }
                extraRows[fragment.afterRow] = TextLine(text: reading, bounds: fragment.bounds)
            }
            offset = groupEnd
            for (index, anchor) in group.anchors.enumerated() {
                let end = index + 1 == group.anchors.count ? group.end : group.anchors[index + 1].row
                let indices = group.lane[anchor.row..<end]
                let raw = lines[group.lane[anchor.row]]
                let marker = marks[index]
                let lead = (marker ?? anchor.lead.token) + " " + anchor.lead.body
                let first = TextLine(text: lead, bounds: raw.bounds, endsInSoftHyphen: raw.endsInSoftHyphen) ?? raw
                var rows: [TextLine] = []
                for (position, row) in indices.enumerated() {
                    rows.append(position == 0 ? first : lines[row])
                    if let extra = extraRows[row] { rows.append(extra) }
                }
                let bounds = rows.reduce(CGRect.null) { $0.union($1.bounds) }
                notes.append(PaperBlock(.footnote, bounds: bounds, text: layout.joinProse(rows), footnoteMarker: marker))
                claimed.formUnion(indices)
            }
        }
        let body = lines.enumerated().compactMap { index, line -> TextLine? in
            guard !claimed.contains(index) else { return nil }
            guard let edits = replacements[index] else { return line }
            let value = NSMutableString(string: line.text)
            for (range, mark) in edits.sorted(by: { $0.0.location > $1.0.location }) {
                value.replaceCharacters(in: range, with: mark)
            }
            return TextLine(text: String(value), bounds: line.bounds, endsInSoftHyphen: line.endsInSoftHyphen)
        }
        return Result(body: body, notes: notes.sorted { $0.bounds.midY < $1.bounds.midY })
    }

    private static func shortContinuations(in group: Group, lines: [TextLine], layout: PageLayout,
                                           pixels: ScanPixels) -> [ShortLine] {
        let rows = group.lane[group.anchors[0].row..<group.end]
        var additions: [ShortLine] = []
        for (upper, lower) in zip(rows, rows.dropFirst()) {
            let line = lines[upper]
            guard let tail = line.text.last, !".!?。！？:".contains(tail) else { continue }
            let after = lines[lower].bounds
            let gap = after.minY - line.bounds.maxY
            guard (layout.bodyHeight * 0.55...layout.bodyHeight * 1.25).contains(gap) else { continue }
            let left = min(line.bounds.minX, after.minX)
            let area = CGRect(x: left - 2, y: line.bounds.maxY - 0.65, width: 65, height: gap + 0.1)
            if let (image, bounds, raised) = pixels.shortText(in: area) {
                additions.append(ShortLine(afterRow: upper, bounds: bounds, image: image, raised: raised))
                if additions.count == 6 { break }
            }
        }
        return additions
    }

    private static func findGroup(_ lane: [Int], lines: [TextLine], nextArticle: Bool,
                                  layout: PageLayout, scan: ScanOCR.Page, pixels: ScanPixels) -> Group? {
        guard let last = lane.last, lines[last].bounds.minY > layout.size.height * (nextArticle ? 0.16 : 0.77)
        else { return nil }
        let laneID = layout.column(for: lines[last].bounds)
        let left = laneID.map { layout.columns[$0].minX } ?? layout.fullWidth.minX
        let bodyHeight = layout.bodyHeight
        var anchors: [Anchor] = []
        var end = lane.count
        var lowerBound = 0
        for position in lane.indices.reversed() {
            let line = lines[lane[position]]
            if position + 1 < lane.count {
                let below = lines[lane[position + 1]]
                if below.bounds.minY - line.bounds.maxY > bodyHeight * 1.45 {
                    if !anchors.isEmpty { lowerBound = position + 1; break }
                    end = position + 1
                }
            }
            let indent = line.bounds.minX - left
            let bottomNote = !nextArticle && line.bounds.height <= bodyHeight * 0.91
            guard line.bounds.minY > layout.size.height * (nextArticle ? 0.16 : 0.76),
                  indent < bodyHeight * 1.85, indent >= (bottomNote ? -2 : 4),
                  let lead = FootnoteMark.leading(line.text),
                  let source = scan.rows.first(where: { $0.line.text.hasPrefix(lead.token)
                      && abs($0.line.bounds.minX - line.bounds.minX) < 3
                      && abs($0.line.bounds.midY - line.bounds.midY) < 4 }),
                  let markEnd = source.candidate.string.index(source.candidate.string.startIndex,
                                                             offsetBy: lead.token.count, limitedBy: source.candidate.string.endIndex),
                  let tokenBox = try? source.candidate.boundingBox(for: source.candidate.string.startIndex..<markEnd),
                  let crop = pixels.marker(ScanOCR.points(tokenBox.boundingBox, size: layout.size), attached: false)
            else { continue }
            anchors.append(Anchor(row: position, lead: lead, crop: crop))
            if anchors.count == 40 { break }
        }
        anchors.reverse()
        guard let first = anchors.first, let last = anchors.last, end - last.row <= 6 else { return nil }
        let explicitSymbol = first.lead.marker.map { Int($0) == nil } == true
        let gap = first.row > 0 ? lines[lane[first.row]].bounds.minY - lines[lane[first.row - 1]].bounds.maxY : 0
        if nextArticle {
            guard anchors.count >= 2, explicitSymbol || anchors.count >= 3, gap >= 1.5 else { return nil }
        } else {
            guard (anchors.count >= 2 && gap >= 1.5) || explicitSymbol else { return nil }
        }
        return Group(firstBodyRow: min(lowerBound, first.row), anchors: anchors, end: end, lane: lane)
    }

    private static let inlineSuffix = try! NSRegularExpression(pattern: #"(?:\p{L}(['’])|[\"”)](\d{1,2}))$"#)
    private static let quoteTokens: Set<String> = ["'", "’", "\"", "”", "“"]

    private static func findInline(in rows: [Int], lines: [TextLine], scan: ScanOCR.Page,
                                   pixels: ScanPixels) -> [Inline] {
        guard let first = rows.first, let last = rows.last else { return [] }
        let eligible = scan.rows.filter {
            $0.line.bounds.midY >= lines[first].bounds.minY && $0.line.bounds.midY <= lines[last].bounds.maxY
        }
        var result: [Inline] = []
        for source in eligible {
            guard let index = rows.first(where: { abs(lines[$0].bounds.midY - source.line.bounds.midY) <= 4
                && lines[$0].text.contains(source.line.text) }),
                  let textRange = lines[index].text.range(of: source.line.text) else { continue }
            let value = source.candidate.string
            let prefix = NSRange(textRange, in: lines[index].text).location
            let normalized = source.line.text
            // Range calculations below refer to the OCR string, which uses the same spacing on these lines.
            guard value == normalized else { continue }
            let words = value.split(whereSeparator: \.isWhitespace)
            for (i, word) in words.enumerated() {
                let token = String(word)
                let suffix = inlineSuffix.firstMatch(in: token, range: NSRange(token.startIndex..., in: token))
                let attached = suffix != nil
                let previous = i > 0 ? words[i - 1].last : nil
                let standalone = quoteTokens.contains(token) && previous.map { ".,;:!?".contains($0) } == true
                guard attached || standalone, let box = try? source.candidate.boundingBox(for: word.startIndex..<word.endIndex),
                      let crop = pixels.marker(ScanOCR.points(box.boundingBox, size: pixels.size), attached: attached)
                else { continue }
                let part = suffix.map { $0.range(at: $0.range(at: 2).location == NSNotFound ? 1 : 2) }
                    ?? NSRange(location: 0, length: token.utf16.count)
                let base = NSRange(word.startIndex..<word.endIndex, in: value).location + prefix
                let range = NSRange(location: base + part.location - (standalone ? 1 : 0),
                                    length: part.length + (standalone ? 1 : 0))
                let literal = Range(part, in: token).flatMap { FootnoteMark.canonical(String(token[$0])) }
                result.append(Inline(row: index, range: range, crop: crop, literal: literal))
                if result.count == 24 { return result }
            }
        }
        return result
    }

    private static func markers(for anchors: [Anchor], readings: [String?]) -> [String?] {
        var marks = zip(anchors, readings).map { anchor, reading in
            let raw = anchor.lead.marker
            return raw.map { Int($0) == nil } == true ? raw : reading ?? raw
        }
        let first = marks.first.flatMap { $0 }.map { Int($0) == nil ? 1 : 0 } ?? 0
        guard marks.count - first >= 3 else { return marks }
        let indices = first..<marks.count
        var support: [Int: Int] = [:]
        for index in indices {
            if let number = marks[index].flatMap(Int.init), number > index - first {
                support[number - (index - first), default: 0] += 1
            }
        }
        guard let (start, count) = support.max(by: { $0.value < $1.value }), count >= 2,
              count * 2 >= indices.count, support.filter({ $0.value == count }).count == 1,
              indices.allSatisfy({ index in
                  let digits = String(start + index - first).count
                  return digits == 1 ? anchors[index].crop.aspect < 1.05 : anchors[index].crop.aspect > 0.85
              }) else { return marks }
        // Use the contiguous printed sequence only when multiple readings and the width of each mark agree.
        for index in indices { marks[index] = String(start + index - first) }
        return marks
    }

    private static func closestMark(to crop: MarkerCrop, anchors: [Anchor], marks: [String?]) -> String? {
        let matches = zip(anchors, marks).compactMap { (anchor, label) -> (marker: String, score: Double)? in
            guard let label, Int(label) != nil, abs(crop.aspect - anchor.crop.aspect) < 0.27 else { return nil }
            return (label, anchor.crop.distance(to: crop))
        }.sorted { $0.score < $1.score }
        guard let best = matches.first, best.score < 0.35,
              matches.count == 1 || matches[1].score - best.score >= 0.045 else { return nil }
        return best.marker
    }
}

private struct MarkerCrop {
    let image: CGImage
    let gray: [UInt8]

    var aspect: Double { Double(image.width) / Double(image.height) }

    func distance(to other: Self) -> Double {
        let mismatch = zip(gray, other.gray).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        // The light centers distinguish filled-in shapes that have similar outside edges.
        let center = abs(average(in: 2..<8) - other.average(in: 2..<8))
            + abs(average(in: 8..<13) - other.average(in: 8..<13))
        return Double(mismatch) / Double(gray.count * 255) + center * 0.65 + abs(log(aspect / other.aspect)) * 0.12
    }

    private func average(in rows: Range<Int>) -> Double {
        var total = 0
        for row in rows {
            for column in 3..<9 { total += Int(gray[row * 12 + column]) }
        }
        return Double(total) / Double(rows.count * 6 * 255)
    }
}

struct ScanPixels {
    let size: CGSize
    private let image: CGImage
    private let data: CFData
    private let scaleX: CGFloat
    private let scaleY: CGFloat

    init?(_ image: CGImage, size: CGSize) {
        guard image.bitsPerPixel == 8, let data = image.dataProvider?.data else { return nil }
        self.image = image
        self.data = data
        self.size = size
        scaleX = CGFloat(image.width) / size.width
        scaleY = CGFloat(image.height) / size.height
    }

    fileprivate func marker(_ token: CGRect, attached: Bool) -> MarkerCrop? {
        guard token.isFiniteRegion, let bytes = CFDataGetBytePtr(data) else { return nil }
        let startX = attached ? max(token.minX, token.maxX - 7) : token.minX - 0.6
        let range = CGRect(x: startX * scaleX, y: (token.minY - 1) * scaleY,
                           width: (token.maxX - startX + 0.65) * scaleX, height: (token.height + 1) * scaleY)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard range.isFiniteRegion else { return nil }
        let stride = image.bytesPerRow
        let raised = inkComponents(in: range, bytes: bytes, stride: stride).filter { box in
            box.width >= max(2, scaleX * 0.7) && box.height >= scaleY * 2.4
                && box.height <= scaleY * min(7, token.height * 0.70)
                && box.minY / scaleY - token.minY < 4.2
                && box.maxY / scaleY < token.maxY - 0.9
        }
        let bounds: CGRect
        if attached {
            guard let last = raised.max(by: { $0.maxX < $1.maxX }), token.maxX - last.maxX / scaleX < 3.3
            else { return nil }
            bounds = last
        } else {
            bounds = raised.reduce(CGRect.null) { $0.union($1) }
        }
        guard bounds.isFiniteRegion, bounds.width / scaleX <= 10.5 else { return nil }
        return markerCrop(bounds, bytes: bytes)
    }

    fileprivate func shortText(in region: CGRect) -> (CGImage, CGRect, MarkerCrop?)? {
        let area = pixelRect(region)
        guard area.isFiniteRegion, let bytes = CFDataGetBytePtr(data) else { return nil }
        let strokes = inkComponents(in: area, bytes: bytes, stride: image.bytesPerRow)
        let ink = strokes.reduce(CGRect.null) { $0.union($1) }
        guard strokes.count >= 3, ink.width >= scaleX * 7, ink.width <= scaleX * 45,
              ink.height >= scaleY * 3, abs(ink.midY - area.midY) < area.height * 0.30,
              let snippet = image.cropping(to: ink) else { return nil }
        let raised = strokes.filter { stroke in
            stroke.height >= 2.4 * scaleY && stroke.height <= 5 * scaleY
                && ink.maxY - stroke.maxY >= scaleY * 1.8
        }
        let marker = raised.count == 1 ? markerCrop(raised[0], bytes: bytes) : nil
        return (snippet, CGRect(x: ink.minX / scaleX, y: ink.minY / scaleY,
                                width: ink.width / scaleX, height: ink.height / scaleY), marker)
    }

    private func markerCrop(_ bounds: CGRect, bytes: UnsafePointer<UInt8>) -> MarkerCrop? {
        guard let crop = image.cropping(to: bounds) else { return nil }
        let stride = image.bytesPerRow
        var gray: [UInt8] = []
        gray.reserveCapacity(192)
        for row in 0..<16 {
            let y = Int(bounds.minY + (CGFloat(row) + 0.5) * bounds.height / 16)
            for column in 0..<12 {
                let x = Int(bounds.minX + (CGFloat(column) + 0.5) * bounds.width / 12)
                gray.append(bytes[y * stride + x])
            }
        }
        return MarkerCrop(image: crop, gray: gray)
    }

    func isRaised(_ marker: CGRect, above baseline: CGRect) -> Bool {
        guard let digit = inkBounds(marker), let letters = inkBounds(baseline) else { return false }
        return digit.maxY < letters.maxY - scaleY * 1.3 && digit.height <= letters.height * 1.12
    }

    private func inkBounds(_ region: CGRect) -> CGRect? {
        let area = pixelRect(region)
        guard area.isFiniteRegion, let bytes = CFDataGetBytePtr(data) else { return nil }
        let bounds = inkComponents(in: area, bytes: bytes, stride: image.bytesPerRow)
            .reduce(CGRect.null) { $0.union($1) }
        return bounds.isFiniteRegion ? bounds : nil
    }

    private func pixelRect(_ region: CGRect) -> CGRect {
        CGRect(x: region.minX * scaleX, y: region.minY * scaleY,
               width: region.width * scaleX, height: region.height * scaleY).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    private func inkComponents(in area: CGRect, bytes: UnsafePointer<UInt8>, stride: Int) -> [CGRect] {
        let width = Int(area.width), height = Int(area.height)
        let left = Int(area.minX), top = Int(area.minY)
        var seen = [Bool](repeating: false, count: width * height)
        var components: [CGRect] = []
        func isInk(_ position: Int) -> Bool {
            bytes[(top + position / width) * stride + left + position % width] < 145
        }
        for pixel in seen.indices where !seen[pixel] && isInk(pixel) {
            var todo = [pixel]
            var extent = CGRect.null
            var count = 0
            seen[pixel] = true
            while let next = todo.popLast() {
                let x = next % width, y = next / width
                extent = extent.union(CGRect(x: left + x, y: top + y, width: 1, height: 1))
                count += 1
                for row in max(0, y - 1)...min(height - 1, y + 1) {
                    for column in max(0, x - 1)...min(width - 1, x + 1) {
                        let adjacent = row * width + column
                        if !seen[adjacent] && isInk(adjacent) {
                            seen[adjacent] = true
                            todo.append(adjacent)
                        }
                    }
                }
            }
            if count >= 3 { components.append(extent) }
        }
        return components
    }
}

private enum MarkerReader {
    struct Input {
        let image: CGImage
        var isText = false

        var width: CGFloat { min(155, 29 * CGFloat(image.width) / CGFloat(image.height)) }
    }

    static func recognize(_ patches: [Input], level: VNRequestTextRecognitionLevel = .fast) -> [String?] {
        var result = [String?](repeating: nil, count: patches.count)
        guard !result.isEmpty else { return result }
        // Context gives Vision normal-sized text around each isolated raised mark.
        // Read several marks per request and cap the size of each temporary bitmap.
        for start in Swift.stride(from: 0, to: patches.count, by: 32) {
            let end = min(start + 32, patches.count)
            let rows = patches[start..<end]
            let step = 57
            let height = rows.count * step + 12
            let width = max(320, Int(ceil(rows.map(\.width).max() ?? 0)) + 225)
            guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { continue }
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: height))
            let font = CTFontCreateWithName("TimesNewRomanPSMT" as CFString, 38, nil)
            let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            let prefix = CTLineCreateWithAttributedString(NSAttributedString(string: "Note", attributes: attributes))
            let suffix = CTLineCreateWithAttributedString(NSAttributedString(string: "follows.", attributes: attributes))
            canvas.interpolationQuality = .high
            for (row, patch) in rows.enumerated() {
                let baseline = CGFloat(height - 49 - row * step)
                let width = patch.width
                let height = width * CGFloat(patch.image.height) / CGFloat(patch.image.width)
                canvas.textPosition = CGPoint(x: 11, y: baseline)
                CTLineDraw(prefix, canvas)
                canvas.draw(patch.image, in: CGRect(x: 100, y: baseline, width: width, height: height))
                canvas.textPosition = CGPoint(x: 110 + width, y: baseline)
                CTLineDraw(suffix, canvas)
            }
            guard let image = canvas.makeImage() else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            ScanOCR.preferCPU(for: request)
            guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil else { continue }
            for observation in request.results ?? [] {
                let y = (1 - observation.boundingBox.midY) * CGFloat(height)
                let row = Int((y - 35) / CGFloat(step) + 0.5)
                guard rows.indices.contains(start + row),
                      let value = observation.topCandidates(1).first?.string,
                      let begin = value.range(of: "Note", options: .caseInsensitive),
                      let finish = value.range(of: "fol", options: .caseInsensitive, range: begin.upperBound..<value.endIndex)
                else { continue }
                if patches[start + row].isText {
                    let value = value[begin.upperBound..<finish.lowerBound].trimmingCharacters(in: .whitespaces)
                    if value.count <= 44, value.contains(where: { $0.isLetter || $0.isNumber }) {
                        result[start + row] = value
                    }
                    continue
                }
                let raw = value[begin.upperBound..<finish.lowerBound].filter { !$0.isWhitespace }
                let normalized = raw.map { character -> Character in
                    if "Il|".contains(character) { return "1" }
                    if "Ss".contains(character) { return "5" }
                    return character
                }
                result[start + row] = FootnoteMark.canonical(String(normalized))
            }
        }
        return result
    }
}
