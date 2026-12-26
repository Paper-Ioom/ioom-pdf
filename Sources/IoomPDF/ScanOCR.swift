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
        var fallbackLines: [TextLine]? = nil
        var lines: [TextLine] { fallbackLines ?? rows.map(\.line) }
    }

    static func recognize(_ geometry: PageGeometry, languages: [String], fallback: URL? = nil) throws -> Page {
        let image = try geometry.render(region: geometry.bounds, dpi: 216, grayscale: true)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if !languages.isEmpty { request.recognitionLanguages = languages }
        preferCPU(for: request)

        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        } catch {
            if let fallback, languages.allSatisfy({ $0 == "en" || $0.hasPrefix("en-") }),
               let lines = try? ScanTextFallback.recognize(image, size: geometry.size, executable: fallback),
               !lines.isEmpty {
                return Page(image: image, rows: [], fallbackLines: lines)
            }
            throw ScanRecognitionError(underlying: error as NSError, surfaceStatus: surfaceAllocationStatus())
        }

        let rows = (request.results ?? []).compactMap { observation -> Observation? in
            guard let candidate = observation.topCandidates(1).first,
                  let line = TextLine(text: candidate.string, bounds: points(observation.boundingBox, size: geometry.size))
            else { return nil }
            return Observation(line: line, candidate: candidate)
        }
        return Page(image: image, rows: rows)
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

    var errorDescription: String? {
        let failure = "Vision text recognition failed (\(underlying.domain), code \(underlying.code))."
        if surfaceStatus != kCVReturnSuccess {
            return failure + " CoreVideo could not allocate an IOSurface-backed pixel buffer in this process (\(surfaceStatus))."
        }
        return failure + " " + underlying.localizedDescription
    }
}
