import CoreGraphics
import Foundation
import zlib

/// Reuses nearest-neighbor RGB samples on the 72 dpi analysis grid.
/// The sampled image is drawn by Quartz in the original image's graphics state.
enum PDFRGBRasterCache {
    static let pageByteLimit = 1 << 20

    struct Source {
        private static let imageKeys: Set<String> = [
            "Type", "Subtype", "Width", "Height", "BitsPerComponent", "ColorSpace",
            "Filter", "Length", "SMask", "Interpolate",
        ]

        let object: Range<Int>
        let stream: Range<Int>
        let width: Int
        let height: Int

        static func locate(in data: Data, at maskEntry: Range<Int>, image: CGPDFDictionaryRef) -> Source? {
            var plain = true
            CGPDFDictionaryApplyBlock(image, { key, _, _ in
                plain = imageKeys.contains(String(cString: key))
                return plain
            }, nil)
            var interpolate = false
            let hasInterpolation = CGPDFDictionaryGetBoolean(image, "Interpolate", &interpolate)
            guard plain, !pdfHas(image, "Interpolate") || (hasInterpolation && !interpolate),
                  let width = pdfNumber(image, "Width"), let height = pdfNumber(image, "Height"),
                  let length = pdfNumber(image, "Length"), width > 0, height > 0,
                  width == width.rounded(), height == height.rounded(),
                  width <= 16_384, height <= 16_384, width * height <= 16_000_000,
                  length > 0, length <= 16_000_000, length == length.rounded()
            else { return nil }
            let head = max(data.startIndex, maskEntry.lowerBound - 1024)
            let tail = min(data.endIndex, maskEntry.upperBound + 1024)
            guard let open = data.range(of: Data("<<".utf8), options: .backwards, in: head..<maskEntry.lowerBound),
                  let close = data.range(of: Data(">>".utf8), in: maskEntry.upperBound..<tail),
                  data.range(of: Data(">>".utf8), in: open.upperBound..<maskEntry.lowerBound) == nil,
                  data.range(of: Data("<<".utf8), in: maskEntry.upperBound..<close.lowerBound) == nil,
                  let start = token("stream", in: data, after: close.upperBound),
                  let body = lineEnd(in: data, at: start.upperBound),
                  Int(length) <= data.endIndex - body,
                  let end = token("endstream", in: data, after: body + Int(length)),
                  token("endobj", in: data, after: end.upperBound) != nil else { return nil }
            return Source(object: open.lowerBound..<end.upperBound, stream: body..<(body + Int(length)),
                          width: Int(width), height: Int(height))
        }
    }

    struct Entry {
        let bytes: Data
        let sampledBytes: Int
    }

    static func cache(_ source: Source, from data: Data, at transform: CGAffineTransform, limit: Int) -> Entry? {
        guard transform.b == 0, transform.c == 0, transform.a > 0, transform.d > 0 else { return nil }
        let placed = CGRect(x: transform.tx, y: transform.ty, width: transform.a, height: transform.d)
        guard placed.isFiniteRegion, placed.width >= 2, placed.height >= 2 else { return nil }
        let tile = placed.integral
        guard tile.isFiniteRegion, tile.width <= 820, tile.height <= 820,
              tile.width < CGFloat(source.width), tile.height < CGFloat(source.height) else { return nil }
        let width = Int(tile.width), height = Int(tile.height)
        let bytes = width * height * 3
        guard bytes <= limit,
              let columns = indices(start: placed.minX, end: placed.maxX, source: source.width),
              let rows = indices(start: -placed.maxY, end: -placed.minY, source: source.height),
              let sampled = decode(data[source.stream], source: source, columns: columns, rows: rows),
              let compressed = deflate(sampled) else { return nil }

        let scaleX = tile.width / placed.width, scaleY = tile.height / placed.height
        let offsetX = (tile.minX - placed.minX) / placed.width
        let offsetY = (tile.minY - placed.minY) / placed.height
        let matrix = [scaleX, 0, 0, scaleY, offsetX, offsetY].map { String(format: "%.14f", Double($0)) }.joined(separator: " ")
        let image = "q\n\(matrix) cm\nBI /W \(width) /H \(height) /CS /RGB /BPC 8 /F [/AHx /Fl] ID\n"
        let imageEnd = ">\nEI\nQ\n"
        let length = image.utf8.count + compressed.count * 2 + imageEnd.utf8.count
        // Leave room for the fractional edges expanded to whole device pixels.
        let form = "<< /Type /XObject /Subtype /Form /FormType 1 /BBox [-1 -1 2 2] /Resources << >> "
            + "/Length \(length) >>\nstream\n"
        let formEnd = "endstream"
        let total = form.utf8.count + length + formEnd.utf8.count
        guard total <= source.object.count, total <= limit else { return nil }
        var replacement = Data()
        replacement.reserveCapacity(total)
        replacement.append(contentsOf: form.utf8)
        replacement.append(contentsOf: image.utf8)
        appendHexadecimal(compressed, to: &replacement)
        replacement.append(contentsOf: imageEnd.utf8)
        replacement.append(contentsOf: formEnd.utf8)
        return Entry(bytes: replacement, sampledBytes: bytes)
    }

    private static func indices(start: CGFloat, end: CGFloat, source: Int) -> [Int]? {
        let first = floor(start)
        let count = Int(ceil(end) - first)
        let extent = end - start
        var samples: [Int] = []
        samples.reserveCapacity(count)
        for pixel in 0..<count {
            // Quartz extends a fractional edge to the device grid with the
            // first or last source sample, independent of the edge's coverage.
            if pixel == 0, start != first {
                samples.append(0)
                continue
            }
            if pixel == count - 1, end != ceil(end) {
                samples.append(source - 1)
                continue
            }
            let sample = (first - start + CGFloat(pixel) + 0.5) / extent * CGFloat(source)
            // At a sampling tie, keep the original image and let Quartz choose.
            if sample > 0, sample < CGFloat(source), abs(sample - sample.rounded()) < 0.000_000_1 { return nil }
            samples.append(Int(floor(sample)))
        }
        return samples
    }

    private static func decode(_ input: Data, source: Source, columns: [Int], rows: [Int]) -> Data? {
        let rowBytes = source.width * 3
        let rowsPerBlock = max(1, (64 * 1024) / rowBytes)
        let offsets = columns.map { $0 * 3 }
        var stripe = Data(count: rowBytes * rowsPerBlock)
        var output = Data(count: columns.count * rows.count * 3)
        var decoder = z_stream()
        guard inflateInit_(&decoder, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&decoder) }

        let complete = input.withUnsafeBytes { inputRaw in
            output.withUnsafeMutableBytes { outputRaw in
                decoder.next_in = UnsafeMutablePointer(mutating: inputRaw.bindMemory(to: UInt8.self).baseAddress!)
                decoder.avail_in = UInt32(input.count)
                let target = outputRaw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                var row = 0
                var status: Int32 = Z_OK
                for start in stride(from: 0, to: source.height, by: rowsPerBlock) {
                    let end = min(start + rowsPerBlock, source.height)
                    let completed = stripe.withUnsafeMutableBytes { block -> Bool in
                        let base = block.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        decoder.next_out = base
                        decoder.avail_out = UInt32((end-start)*rowBytes)
                        repeat {
                            status = inflate(&decoder, Z_NO_FLUSH)
                        } while status == Z_OK && decoder.avail_out != 0
                        guard decoder.avail_out == 0, status == Z_OK || status == Z_STREAM_END else { return false }
                        while row < rows.count, rows[row] < end {
                            let line = base.advanced(by: (rows[row]-start)*rowBytes)
                            for (column, offset) in offsets.enumerated() {
                                let pixel = target.advanced(by: (row * columns.count + column) * 3)
                                pixel.update(from: line.advanced(by: offset), count: 3)
                            }
                            row += 1
                        }
                        return true
                    }
                    if !completed { return false }
                }
                if status == Z_OK {
                    var endByte: UInt8 = 0
                    status = withUnsafeMutablePointer(to: &endByte) { tail in
                        decoder.next_out = tail
                        decoder.avail_out = 1
                        return inflate(&decoder, Z_FINISH)
                    }
                }
                return status == Z_STREAM_END && decoder.total_out == rowBytes * source.height &&
                    decoder.avail_in == 0 && row == rows.count
            }
        }
        return complete ? output : nil
    }

    private static func deflate(_ data: Data) -> Data? {
        var length = compressBound(uLong(data.count))
        var output = Data(count: Int(length))
        let status = data.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                compress2(destination.bindMemory(to: UInt8.self).baseAddress, &length,
                          source.bindMemory(to: UInt8.self).baseAddress, uLong(data.count), Z_BEST_SPEED)
            }
        }
        guard status == Z_OK else { return nil }
        output.count = Int(length)
        return output
    }

    private static func appendHexadecimal(_ data: Data, to output: inout Data) {
        let digits = Array("0123456789ABCDEF".utf8)
        let start = output.count
        output.count += data.count * 2
        output.withUnsafeMutableBytes { raw in
            let chars = raw.bindMemory(to: UInt8.self)
            for (index, byte) in data.enumerated() {
                chars[start + index * 2] = digits[Int(byte >> 4)]
                chars[start + index * 2 + 1] = digits[Int(byte & 15)]
            }
        }
    }

    private static func token(_ text: String, in data: Data, after start: Int) -> Range<Int>? {
        var offset = start
        let limit = min(data.endIndex, start + 128)
        while offset < limit, [9, 10, 12, 13, 32].contains(data[offset]) { offset += 1 }
        return data.range(of: Data(text.utf8), options: .anchored, in: offset..<data.endIndex)
    }

    private static func lineEnd(in data: Data, at start: Int) -> Int? {
        guard start < data.endIndex else { return nil }
        if data[start] == 10 { return start + 1 }
        if data[start] == 13, start + 1 < data.endIndex, data[start+1] == 10 { return start + 2 }
        return nil
    }
}
