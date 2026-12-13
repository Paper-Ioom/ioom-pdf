import CoreGraphics
import Foundation

/// Supplies an analysis-only PDF view with verified opaque image masks omitted.
/// The source bytes and all cross-reference offsets stay intact.
final class PDFOpaqueMaskAnalysis: @unchecked Sendable {
    private let data: Data
    private let patches: [Patch]
    private let rasterSources: [String: PDFRGBRasterCache.Source]
    private let provider: CGDataProvider

    private init(data: Data, patches: [Patch], rasterSources: [String: PDFRGBRasterCache.Source],
                 provider: CGDataProvider) {
        self.data = data
        self.patches = patches
        self.rasterSources = rasterSources
        self.provider = provider
    }

    func open() -> CGPDFDocument? { CGPDFDocument(provider) }

    struct DrawingPage {
        let document: CGPDFDocument
        let page: CGPDFPage
        let canDrawWholePage: Bool
    }

    struct Reader {
        private static let wholePageDecodeLimit = 32 * 1024 * 1024
        fileprivate let analysis: PDFOpaqueMaskAnalysis
        fileprivate let document: CGPDFDocument

        func drawingPage(for geometry: PageGeometry) -> DrawingPage? {
            guard let base = document.page(at: geometry.page.pageNumber) else { return nil }
            let original = DrawingPage(document: document, page: base, canDrawWholePage: false)
            guard !analysis.rasterSources.isEmpty, max(geometry.size.width, geometry.size.height) <= 820,
                  geometry.size.width == geometry.size.width.rounded(),
                  geometry.size.height == geometry.size.height.rounded(),
                  let baseGeometry = try? PageGeometry(reference: base, index: geometry.page.pageNumber - 1),
                  baseGeometry.size == geometry.size, baseGeometry.pdfToQuartz == geometry.pdfToQuartz,
                  Self.hasDirectImageResources(base)
            else { return original }

            let placements = PDFImagePlacements.placements(on: baseGeometry, allowInlineImages: false)
            var tagged: [(String, PDFImagePlacements.Placement)] = []
            for placement in placements {
                CGPDFDictionaryApplyBlock(placement.dictionary, { key, _, _ in
                    let name = String(cString: key)
                    guard analysis.rasterSources[name] != nil else { return true }
                    tagged.append((name, placement))
                    return false
                }, nil)
            }
            var occurrences: [String: Int] = [:]
            for (name, _) in tagged { occurrences[name, default: 0] += 1 }
            var available = PDFRGBRasterCache.pageByteLimit
            var replacements: [Patch] = []
            for (name, placement) in tagged where occurrences[name] == 1 && placement.canReuseSamples {
                guard let source = analysis.rasterSources[name],
                      !replacements.contains(where: { $0.range.overlaps(source.object) }),
                      let cache = PDFRGBRasterCache.cache(source, from: analysis.data,
                                                         at: placement.transform, limit: available)
                else { continue }
                available -= max(cache.sampledBytes, cache.bytes.count)
                replacements.append(Patch(range: source.object, bytes: cache.bytes))
            }
            guard !replacements.isEmpty else { return original }
            let masks = analysis.patches.filter { mask in
                !replacements.contains { $0.range.overlaps(mask.range) }
            }
            let patches = (masks + replacements).sorted { $0.range.lowerBound < $1.range.lowerBound }
            guard let provider = Overlay.provider(source: analysis.data, patches: patches),
                  let cached = CGPDFDocument(provider), let page = cached.page(at: geometry.page.pageNumber) else {
                return original
            }
            let canDrawWholePage = PDFRasterResources.estimate(page).estimatedBytes <= Self.wholePageDecodeLimit
            return DrawingPage(document: cached, page: page, canDrawWholePage: canDrawWholePage)
        }

        private static func hasDirectImageResources(_ page: CGPDFPage) -> Bool {
            guard let resources = pdfPageResources(page), !pdfOverridesImageColorSpace(resources),
                  pdfDictionary(resources, "Pattern").map({ CGPDFDictionaryGetCount($0) == 0 })
                    ?? !pdfHas(resources, "Pattern"),
                  let images = pdfDictionary(resources, "XObject") else { return false }
            var supported = true
            CGPDFDictionaryApplyBlock(images, { _, object, _ in
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                      let info = CGPDFStreamGetDictionary(stream), pdfName(info, "Subtype") == "Image" else {
                    supported = false
                    return false
                }
                return true
            }, nil)
            if supported, let fonts = pdfDictionary(resources, "Font") {
                CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
                    var font: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .dictionary, &font), let font, pdfName(font, "Subtype") == "Type3" {
                        supported = false
                        return false
                    }
                    return true
                }, nil)
            }
            if supported, let states = pdfDictionary(resources, "ExtGState") {
                CGPDFDictionaryApplyBlock(states, { _, object, _ in
                    var state: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .dictionary, &state), let state, pdfHas(state, "SMask") {
                        supported = false
                        return false
                    }
                    return true
                }, nil)
            }
            return supported
        }
    }

    func reader() -> Reader? { open().map { Reader(analysis: self, document: $0) } }

    static func prepare(data: Data, original: CGPDFDocument, pages: [Int]) -> PDFOpaqueMaskAnalysis? {
        guard !pages.isEmpty, let entries = maskEntries(in: data), !entries.isEmpty else { return nil }
        let names = entries.indices.map { String(format: "I%04X", $0) }
        let markers = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset) })
        let probePatches = zip(entries, names).map { entry, name in
            Patch(range: entry.lowerBound..<(entry.lowerBound + 6), bytes: Data(("/" + name).utf8))
        }
        guard let probeProvider = Overlay.provider(source: data, patches: probePatches),
              let probe = CGPDFDocument(probeProvider), probe.numberOfPages == original.numberOfPages
        else { return nil }

        // Raw matches are only candidates. Quartz resolves the marker in the live
        // image dictionary, including PDFs with compressed or incremental xrefs.
        var pending: [(CGPDFDictionaryRef, CGPDFDictionaryRef)] = pages.compactMap { index in
            guard let before = original.page(at: index), let after = probe.page(at: index),
                  let originalResources = pdfPageResources(before), let probeResources = pdfPageResources(after)
            else { return nil }
            return (originalResources, probeResources)
        }
        var seen: Set<CGPDFStreamRef> = []
        var checked: [CGPDFStreamRef: Bool] = [:]
        var remainingPixels = 128 * 1024 * 1024
        var verified: Set<Int> = []
        var rasterSources: [String: PDFRGBRasterCache.Source] = [:]
        while let (originalResources, probeResources) = pending.popLast() {
            guard !pdfOverridesImageColorSpace(originalResources),
                  let originalObjects = pdfDictionary(originalResources, "XObject"),
                  let probeObjects = pdfDictionary(probeResources, "XObject") else { continue }
            CGPDFDictionaryApplyBlock(probeObjects, { key, object, _ in
                var originalStream: CGPDFStreamRef?
                var probeStream: CGPDFStreamRef?
                guard CGPDFDictionaryGetStream(originalObjects, key, &originalStream), let originalStream,
                      CGPDFObjectGetValue(object, .stream, &probeStream), let probeStream,
                      seen.insert(originalStream).inserted,
                      let before = CGPDFStreamGetDictionary(originalStream),
                      let after = CGPDFStreamGetDictionary(probeStream) else { return true }
                let subtype = pdfName(before, "Subtype")
                guard subtype == pdfName(after, "Subtype") else { return true }
                if subtype == "Form" {
                    if let old = pdfDictionary(before, "Resources"), let new = pdfDictionary(after, "Resources") {
                        pending.append((old, new))
                    }
                    return true
                }
                guard subtype == "Image", pdfName(before, "Filter") == "FlateDecode", !pdfHas(after, "SMask"),
                      !pdfHas(before, "Mask"), !pdfHas(before, "ImageMask"), !pdfHas(before, "SMaskInData"),
                      pdfName(before, "ColorSpace") == "DeviceRGB",
                      let mask = pdfStream(before, "SMask"), let info = CGPDFStreamGetDictionary(mask),
                      let count = maskPixelCount(image: before, mask: info) else { return true }
                CGPDFDictionaryApplyBlock(after, { name, object, _ in
                    let label = String(cString: name)
                    var moved: CGPDFStreamRef?
                    guard let index = markers[label], !pdfHas(before, label),
                          CGPDFObjectGetValue(object, .stream, &moved), moved != nil else { return true }
                    let opaque: Bool
                    if let known = checked[mask] {
                        opaque = known
                    } else {
                        guard count <= remainingPixels else { return false }
                        remainingPixels -= count
                        opaque = isOpaque(mask, count: count)
                        checked[mask] = opaque
                    }
                    if opaque {
                        verified.insert(index)
                        rasterSources[label] = PDFRGBRasterCache.Source.locate(in: data, at: entries[index], image: before)
                    }
                    return false
                }, nil)
                return true
            }, nil)
        }
        guard !verified.isEmpty else { return nil }
        let patches = verified.sorted().map { index in
            if rasterSources[names[index]] != nil { return probePatches[index] }
            return Patch(range: entries[index], bytes: Data())
        }
        return Overlay.provider(source: data, patches: patches).map {
            PDFOpaqueMaskAnalysis(data: data, patches: patches, rasterSources: rasterSources, provider: $0)
        }
    }

    private static func maskPixelCount(image: CGPDFDictionaryRef, mask: CGPDFDictionaryRef) -> Int? {
        guard let width = pdfNumber(image, "Width"), let height = pdfNumber(image, "Height"),
              width > 0, height > 0, width == width.rounded(), height == height.rounded(),
              pdfNumber(image, "BitsPerComponent") == 8,
              pdfNumber(mask, "Width") == width, pdfNumber(mask, "Height") == height,
              pdfNumber(mask, "BitsPerComponent") == 8, pdfName(mask, "Subtype") == "Image",
              pdfName(mask, "ColorSpace") == "DeviceGray", pdfName(mask, "Filter") == "FlateDecode",
              !pdfHas(mask, "DecodeParms"), !pdfHas(mask, "Decode"), !pdfHas(mask, "Matte"), !pdfHas(mask, "ImageMask"),
              !pdfHas(mask, "Mask"), !pdfHas(mask, "SMask") else { return nil }
        let count = width * height
        guard (1_000_000...16_000_000).contains(count), let length = pdfNumber(mask, "Length"),
              length > 0, length <= min(32_768, count / 64) else { return nil }
        return Int(count)
    }

    private static func isOpaque(_ stream: CGPDFStreamRef, count: Int) -> Bool {
        autoreleasepool {
            var format = CGPDFDataFormat.raw
            guard let bytes = PDFImageBuffer.copy(stream, format: &format, estimatedSize: count),
                  format == .raw, CFDataGetLength(bytes) == count,
                  let samples = CFDataGetBytePtr(bytes) else { return false }
            let raw = UnsafeRawPointer(samples)
            let words = count / 8
            for offset in 0..<words where raw.loadUnaligned(fromByteOffset: offset * 8, as: UInt64.self) != .max {
                return false
            }
            return (words * 8..<count).allSatisfy { samples[$0] == .max }
        }
    }

    private static func maskEntries(in data: Data) -> [Range<Int>]? {
        let needle = Data("/SMask".utf8)
        var entries: [Range<Int>] = []
        var search = data.startIndex
        func skipSpaces(_ offset: inout Int) {
            while offset < data.endIndex, isSpace(data[offset]) { offset += 1 }
        }
        func skipInteger(_ offset: inout Int) -> Bool {
            let start = offset
            while offset < data.endIndex, (48...57).contains(data[offset]) { offset += 1 }
            return offset > start && offset < data.endIndex && isSpace(data[offset])
        }
        while let key = data.range(of: needle, in: search..<data.endIndex) {
            search = key.upperBound
            var offset = search
            skipSpaces(&offset)
            guard offset > search, skipInteger(&offset) else { continue }
            skipSpaces(&offset)
            guard skipInteger(&offset) else { continue }
            skipSpaces(&offset)
            guard offset < data.endIndex, data[offset] == 82 else { continue }
            offset += 1
            guard offset < data.endIndex,
                  isSpace(data[offset]) || data[offset] == 47 || data[offset] == 62 else { continue }
            guard entries.count < 4096 else { return nil }
            entries.append(key.lowerBound..<offset)
        }
        return entries
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0 || (9...13).contains(byte) || byte == 32
    }

    private struct Patch {
        let range: Range<Int>
        let bytes: Data
    }

    /// Serves a few substitutions in place without copying the rest of the PDF.
    private final class Overlay {
        let source: Data
        let patches: [Patch]

        private init(source: Data, patches: [Patch]) {
            self.source = source
            self.patches = patches
        }

        static func provider(source: Data, patches: [Patch]) -> CGDataProvider? {
            let retained = Unmanaged.passRetained(Overlay(source: source, patches: patches))
            var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
                getBytesAtPosition: { info, destination, position, count in
                    guard let info, let offset = Int(exactly: position) else { return 0 }
                    let overlay = Unmanaged<Overlay>.fromOpaque(info).takeUnretainedValue()
                    return overlay.copy(to: destination, from: offset, count: count)
                },
                releaseInfo: { info in
                    if let info { Unmanaged<Overlay>.fromOpaque(info).release() }
                })
            guard let provider = CGDataProvider(directInfo: retained.toOpaque(), size: Int64(source.count),
                                                callbacks: &callbacks) else {
                retained.release()
                return nil
            }
            return provider
        }

        private func copy(to destination: UnsafeMutableRawPointer, from offset: Int, count: Int) -> Int {
            guard offset >= 0, offset < source.count, count > 0 else { return 0 }
            let length = min(count, source.count - offset)
            let start = source.startIndex + offset
            let end = start + length
            let output = destination.assumingMemoryBound(to: UInt8.self)
            source.copyBytes(to: output, from: start..<end)
            var low = 0
            var high = patches.count
            while low < high {
                let mid = (low + high) / 2
                if patches[mid].range.upperBound <= start { low = mid + 1 } else { high = mid }
            }
            for patch in patches[low...] {
                guard patch.range.lowerBound < end else { break }
                let cut = max(start, patch.range.lowerBound)..<min(end, patch.range.upperBound)
                let local = cut.lowerBound - patch.range.lowerBound
                let target = output.advanced(by: cut.lowerBound - start)
                let count = max(0, min(cut.count, patch.bytes.count - local))
                if count > 0 { patch.bytes.copyBytes(to: target, from: local..<(local + count)) }
                if count < cut.count {
                    UnsafeMutableRawPointer(target.advanced(by: count)).initializeMemory(
                        as: UInt8.self, repeating: 0x20, count: cut.count - count)
                }
            }
            return length
        }
    }
}
