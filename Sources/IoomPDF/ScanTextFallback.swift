import CoreGraphics
import Foundation

/// A local CPU recognizer for image-only pages when the process cannot use Vision.
/// Library clients supply the executable. Never search the document directory.
enum ScanTextFallback {
    static func recognize(_ image: CGImage, size: CGSize, executable: URL) throws -> [TextLine] {
        var result = try read(image, size: size, executable: executable)
        let tags = result.filter { $0.text.hasPrefix("(") && PageLayout.equationNumber($0.text) != nil }
        let hasDuplicates = Set(tags.map(\.text)).count < tags.count
        // An isolated "(11)" can be reported as one word, or split
        // into several fragments. Re-read the original image at a larger
        // scale only for short boxes matching an established label column.
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        var attempts = 0
        for line in result where line.text.count <= 5 && attempts < 6 {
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
            let frame = bounds.applying(scale)
            let area = CGRect(x: frame.minX.rounded() - 9, y: frame.minY.rounded() - 9,
                              width: frame.width.rounded() + 18, height: frame.height.rounded() + 18)
            guard let piece = image.cropping(to: area),
                  let buffer = CGContext(data: nil, width: piece.width * 2, height: piece.height * 2,
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
            buffer.interpolationQuality = .high
            buffer.draw(piece, in: CGRect(x: 0, y: 0, width: buffer.width, height: buffer.height))
            attempts += 1
            guard let enlarged = buffer.makeImage(),
                  let words = try? read(enlarged, size: bounds.insetBy(dx: -3, dy: -3).size,
                                        executable: executable, isolated: true) else { continue }
            let text = words.map(\.text).joined()
            guard text.hasPrefix("("), let value = PageLayout.equationNumber(text),
                  expected == nil || value == expected,
                  text == "(\(value))", let recovered = TextLine(text: text, bounds: bounds) else { continue }
            result.removeAll { bounds.contains($0.bounds.center) }
            result.append(recovered)
        }
        return result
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

    private static func read(_ image: CGImage, size: CGSize, executable: URL, isolated: Bool = false) throws -> [TextLine] {
        guard executable.isFileURL, image.bitsPerPixel == 8, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data), CFDataGetLength(data) >= image.bytesPerRow * image.height
        else { return [] }
        guard size.width > 0, size.height > 0 else { return [] }
        let width = image.width, height = image.height
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("ioom-scan-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let input = scratch.appendingPathComponent("page.pgm")
        var pixels = Data("P5\n\(width) \(height)\n255\n".utf8)
        pixels.reserveCapacity(pixels.count + width * height)
        if image.bytesPerRow == width {
            pixels.append(bytes, count: width * height)
        } else {
            for y in 0..<height {
                pixels.append(bytes.advanced(by: y * image.bytesPerRow), count: width)
            }
        }
        try pixels.write(to: input)
        let task = Process()
        task.executableURL = executable
        // Sparse text mode preserves isolated margin labels that automatic
        // paragraph segmentation tends to discard as noise.
        var arguments = [input.path, "stdout", "--dpi", String(Int((72 * CGFloat(width) / size.width).rounded())),
                         "-l", "eng", "--psm", isolated ? "7" : "11"]
        if isolated { arguments += ["-c", "tessedit_char_whitelist=0123456789()"] }
        task.arguments = arguments + ["tsv"]
        task.environment = ProcessInfo.processInfo.environment.merging(["OMP_THREAD_LIMIT": "1"]) { _, new in new }
        task.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return [] }
        let pixelSize = CGSize(width: width, height: height)
        return lines(tsv: String(decoding: result, as: UTF8.self), pixels: pixelSize, size: size)
    }

    static func lines(tsv: String, pixels: CGSize, size: CGSize) -> [TextLine] {
        guard pixels.width > 0, pixels.height > 0 else { return [] }
        let sx = size.width / pixels.width, sy = size.height / pixels.height
        var result: [TextLine] = []
        var previous: ArraySlice<Substring>?
        var words: [Substring] = []
        var bounds = CGRect.null
        func flush() {
            if let line = TextLine(text: words.joined(separator: " "), bounds: bounds) { result.append(line) }
            words.removeAll(keepingCapacity: true)
            bounds = .null
        }
        for row in tsv.split(whereSeparator: \.isNewline) {
            let fields = row.split(separator: "\t", maxSplits: 11, omittingEmptySubsequences: false)
            guard fields.count == 12, fields[0] == "5", !fields[11].allSatisfy(\.isWhitespace),
                  let x = Int(fields[6]), let y = Int(fields[7]), let w = Int(fields[8]), let h = Int(fields[9]),
                  x >= 0, y >= 0, w > 0, h > 0, CGFloat(x) + CGFloat(w) <= pixels.width,
                  CGFloat(y) + CGFloat(h) <= pixels.height else { continue }
            let box = CGRect(x: CGFloat(x) * sx, y: CGFloat(y) * sy, width: CGFloat(w) * sx, height: CGFloat(h) * sy)
            let key = fields[2...4]
            let gap = box.minX - bounds.maxX
            let detachedNumber = gap > 0.8 * box.height && fields[11].hasPrefix("(")
                && PageLayout.equationNumber(String(fields[11])) != nil
            if previous != key || gap > 2 * max(box.height, bounds.height) || detachedNumber { flush() }
            previous = key
            bounds = bounds.union(box)
            words.append(fields[11])
        }
        flush()
        return result
    }
}
