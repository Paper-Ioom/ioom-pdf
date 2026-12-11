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
    }

    static func recognize(_ geometry: PageGeometry, languages: [String]) throws -> Page {
        let image = try geometry.render(region: geometry.bounds, dpi: 216, grayscale: true)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if !languages.isEmpty { request.recognitionLanguages = languages }
        preferCPU(for: request)

        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        } catch {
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
