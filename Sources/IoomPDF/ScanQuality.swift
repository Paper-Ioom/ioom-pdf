import CoreGraphics
import Foundation

/// Inspect a sparse sample of the grayscale OCR raster. All adjustments are
/// confined to an OCR copy. Page crops and other consumers keep the source.
enum ScanQuality {
    struct Input {
        let image: CGImage
        let tables: [ScannedTable]
        let toPage: CGAffineTransform
        var blank = false
    }

    static func prepare(_ image: CGImage, size: CGSize, detectTables: Bool) -> Input {
        func result(_ copy: CGImage, _ transform: CGAffineTransform = .identity) -> Input {
            let tables = detectTables ? ScannedTable.detect(in: copy, size: size) : []
            return Input(image: copy, tables: tables, toPage: transform)
        }
        let w = image.width, h = image.height, pitch = image.bytesPerRow
        guard image.bitsPerPixel == 8, pitch >= w, w >= 400, h >= 400,
              w <= 8192, h <= 8192, w * h <= 12_020_000,
              size.width > 0, size.height > 0,
              let data = image.dataProvider?.data, CFDataGetLength(data) / h >= pitch,
              let bytes = CFDataGetBytePtr(data) else { return result(image) }
        defer { withExtendedLifetime(data) {} }
        guard let tone = Tone(bytes, w, h, pitch) else {
            // Only perform the exact check when sparse sampling found
            // insufficient contrast. Never skip a page based on sampling.
            if isUniform(bytes, width: w, height: h, pitch: pitch) {
                return Input(image: image, tables: [], toPage: .identity, blank: true)
            }
            return result(image)
        }
        if detectTables, let slope = skew(bytes, w, h, pitch, threshold: tone.threshold),
           let corrected = adjust(image, size: size, tone: tone, angle: atan(slope)) {
            // Several parallel lines can also belong to an illustration.
            // Require a closed grid after correction before using the rotation.
            let candidate = result(corrected.image, corrected.toPage)
            if candidate.tables.contains(where: {
                $0.grid.verticalRules != nil && $0.headerGroup == nil && $0.grid.rows.count >= 4
            }) { return candidate }
        }
        if tone.adjust, let enhanced = adjust(image, size: size, tone: tone, angle: 0) {
            return result(enhanced.image)
        }
        return result(image)
    }

    /// Compare only visible grayscale pixels; row padding may differ.
    /// A single faint mark anywhere must preserve the full recognition path.
    static func isUniform(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, pitch: Int) -> Bool {
        guard width > 0, height > 0, pitch >= width,
              (1..<width).allSatisfy({ pixels[$0] == pixels[0] }) else { return false }
        for y in 1..<height where memcmp(pixels, pixels.advanced(by: y * pitch), width) != 0 { return false }
        return true
    }

    private struct Tone {
        let threshold: UInt8
        let black: Int
        let white: Int
        var adjust: Bool { black != 0 || white != 255 }

        init?(_ pixels: UnsafePointer<UInt8>, _ width: Int, _ height: Int, _ pitch: Int) {
            var histogram = [Int](repeating: 0, count: 256)
            var count = 0
            let dx = max(2, width / 256), dy = max(2, height / 256)
            for y in stride(from: 0, to: height, by: dy) {
                let row = pixels.advanced(by: y * pitch)
                for x in stride(from: 0, to: width, by: dx) {
                    histogram[Int(row[x])] += 1
                    count += 1
                }
            }
            func percentile(_ portion: Int) -> Int {
                var remaining = count * portion / 1000
                for i in histogram.indices {
                    remaining -= histogram[i]
                    if remaining < 0 { return i }
                }
                return 255
            }
            let paper = percentile(750), ink = percentile(4), contrast = paper - ink
            guard paper >= 210, paper - percentile(250) <= 10, contrast >= 32 else { return nil }
            threshold = UInt8(paper - contrast * 2 / 5)
            // Compare the local step at ink edges with a four-pixel span.
            // A soft edge ramps up slowly in both directions. Ignore flat areas.
            var edges = 0, soft = 0
            for y in stride(from: 0, to: height, by: dy * 2) {
                let line = pixels.advanced(by: y * pitch)
                for x in stride(from: 2, to: width - 2, by: 2) {
                    let span = abs(Int(line[x - 2]) - Int(line[x + 2]))
                    guard span >= contrast / 2 else { continue }
                    edges += 1
                    if abs(Int(line[x - 1]) - Int(line[x + 1])) * 10 < span * 7 { soft += 1 }
                }
            }
            guard edges >= 48 else { return nil }
            let blurred = soft * 100 >= edges * 85
            guard contrast < 112 || blurred else { black = 0; white = 255; return }
            black = ink + contrast / 8
            white = paper - contrast / 10
        }
    }

    private struct Track {
        let firstX: Int
        let firstY: Int
        var lastX: Int
        var lastY: Int
        var samples = 1

        var slope: CGFloat { CGFloat(lastY - firstY) / CGFloat(lastX - firstX) }
    }

    // Follow short dark runs in 48 evenly spaced columns. Permit one missing
    // intersection at a vertical divider and bound work on dense graphics.
    private static func skew(_ pixels: UnsafePointer<UInt8>, _ width: Int, _ height: Int, _ pitch: Int,
                             threshold: UInt8) -> CGFloat? {
        let step = width / 48
        var tracks: [Track] = [], completed: [Track] = []
        func finish(_ track: Track) {
            if track.samples >= 15, track.samples * step * 5 >= (track.lastX - track.firstX) * 4 {
                completed.append(track)
            }
        }
        for x in stride(from: step / 2, to: width, by: step) {
            var y = 0
            while y < height {
                if pixels[y * pitch + x] >= threshold { y += 1; continue }
                let start = y
                while y < height && pixels[y * pitch + x] < threshold { y += 1 }
                guard y - start <= max(5, height / 180) else { continue }
                let center = (start + y) / 2
                var best: Int?, distance = Int.max
                for i in tracks.indices where tracks[i].lastX < x {
                    let delta = abs(center - tracks[i].lastY)
                    if delta < distance, delta <= (x - tracks[i].lastX) * 6 / 100 + 1 {
                        best = i
                        distance = delta
                    }
                }
                if let best {
                    tracks[best].lastX = x
                    tracks[best].lastY = center
                    tracks[best].samples += 1
                } else {
                    guard tracks.count < 128 else { return nil }
                    tracks.append(Track(firstX: x, firstY: center, lastX: x, lastY: center))
                }
            }
            tracks.removeAll { track in
                guard x - track.lastX >= 2 * step else { return false }
                finish(track)
                return true
            }
        }
        tracks.forEach(finish)
        guard completed.count >= 4 else { return nil }
        let slopes = completed.map(\.slope).sorted()
        let median = slopes[slopes.count / 2]
        guard (0.004...0.053).contains(abs(median)) else { return nil }
        let agreeing = slopes.filter { abs($0 - median) <= 0.002 }
        guard agreeing.count >= 4, agreeing.count * 4 >= slopes.count * 3 else { return nil }
        return agreeing.reduce(0, +) / CGFloat(agreeing.count)
    }

    private static func adjust(_ image: CGImage, size: CGSize, tone: Tone, angle: CGFloat)
        -> (image: CGImage, toPage: CGAffineTransform)? {
        let w = image.width, h = image.height
        guard let buffer = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        var toPage = CGAffineTransform.identity
        if angle != 0 {
            let rotation = CGAffineTransform(rotationAngle: angle)
            let rotated = frame.applying(rotation)
            let scale = min(frame.width / rotated.width, frame.height / rotated.height)
            buffer.setFillColor(gray: 1, alpha: 1)
            buffer.fill(frame)
            buffer.translateBy(x: frame.midX, y: frame.midY)
            buffer.rotate(by: angle)
            buffer.scaleBy(x: scale, y: scale)
            buffer.translateBy(x: -frame.midX, y: -frame.midY)
            buffer.interpolationQuality = .high
            // Quartz's y-axis points up. The inverse in top-down coordinates
            // uses the same signed angle and the reciprocal fit scale.
            let pixels = CGAffineTransform(scaleX: frame.width / size.width, y: frame.height / size.height)
            toPage = pixels.concatenating(.init(translationX: -frame.midX, y: -frame.midY))
                .concatenating(rotation).concatenating(.init(scaleX: 1 / scale, y: 1 / scale))
                .concatenating(.init(translationX: frame.midX, y: frame.midY)).concatenating(pixels.inverted())
        }
        buffer.draw(image, in: frame)
        if tone.adjust, let pixels = buffer.data?.assumingMemoryBound(to: UInt8.self) {
            let lut = (0...255).map { UInt8(clamping: ($0 - tone.black) * 255 / (tone.white - tone.black)) }
            for y in 0..<h {
                let row = pixels.advanced(by: y * buffer.bytesPerRow)
                for x in 0..<w { row[x] = lut[Int(row[x])] }
            }
        }
        return buffer.makeImage().map { ($0, toPage) }
    }
}
