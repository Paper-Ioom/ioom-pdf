import CoreGraphics
import Foundation
import ImageIO

/// The image payload in an SVG preview. PDF positioning and clipping stay in the SVG.
struct PDFPreviewImage {
    let mediaType: String
    let data: Data

    static func read(_ stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef) -> Self? {
        guard let raster = Raster(dictionary), !pdfHas(dictionary, "Mask") else { return nil }
        var stencil = false
        CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &stencil)
        guard !stencil, let space = PDFColorSpace.device(pdfName(dictionary, "ColorSpace"))
            ?? pdfArray(dictionary, "ColorSpace").flatMap(PDFColorSpace.array) else { return nil }
        let channels = space.numberOfComponents
        let stride = (raster.width * channels * raster.bits + 7) / 8
        let size = stride * raster.height
        let alpha = pdfStream(dictionary, "SMask")
        var format = CGPDFDataFormat.raw
        guard let bytes = PDFImageBuffer.copy(stream, format: &format, estimatedSize: size) else { return nil }

        if format != .raw {
            guard alpha == nil, raster.decode == nil,
                  let source = CGImageSourceCreateWithData(bytes, nil),
                  let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?,
                  header[kCGImagePropertyPixelWidth] as? Int == raster.width,
                  header[kCGImagePropertyPixelHeight] as? Int == raster.height
            else { return nil }
            if format == .jpegEncoded, ["DeviceRGB", "DeviceGray"].contains(pdfName(dictionary, "ColorSpace")),
               (header[kCGImagePropertyOrientation] as? Int ?? 1) == 1 {
                return Self(mediaType: "image/jpeg", data: bytes as Data)
            }
            // ImageIO ignores EXIF orientation when decoding CGImage, like PDF image XObjects.
            return CGImageSourceCreateImageAtIndex(source, 0, nil).flatMap(png)
        }

        guard CFDataGetLength(bytes) == size else { return nil }
        var pixels = bytes
        var rowBytes = stride
        var info: CGBitmapInfo = raster.bits == 16 ? .byteOrder16Big : []
        if let alpha {
            let maskSize = raster.width * raster.height
            guard raster.bits == 8, raster.decode == nil, [.rgb, .monochrome].contains(space.model),
                  let mask = CGPDFStreamGetDictionary(alpha), let maskRaster = Raster(mask),
                  maskRaster.bits == 8, maskRaster.decode == nil, !pdfHas(mask, "Matte"),
                  maskRaster.width == raster.width, maskRaster.height == raster.height,
                  let opacity = PDFImageBuffer.copy(alpha, format: &format, estimatedSize: maskSize),
                  format == .raw, CFDataGetLength(opacity) == maskSize
            else { return nil }
            let maskBytes = opacity as Data
            if maskBytes.contains(where: { $0 != 255 }) {
                pixels = withAlpha(bytes as Data, mask: maskBytes, channels: channels) as CFData
                rowBytes = raster.width * (channels + 1)
                info = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
            }
        }
        guard let provider = CGDataProvider(data: pixels) else { return nil }
        let components = info.rawValue == CGImageAlphaInfo.last.rawValue ? channels + 1 : channels
        let build: (UnsafePointer<CGFloat>?) -> CGImage? = {
            CGImage(width: raster.width, height: raster.height, bitsPerComponent: raster.bits,
                    bitsPerPixel: components * raster.bits, bytesPerRow: rowBytes, space: space,
                    bitmapInfo: info, provider: provider, decode: $0, shouldInterpolate: true,
                    intent: .defaultIntent)
        }
        let image: CGImage?
        if let decode = raster.decode {
            guard decode.count == 2 * channels else { return nil }
            image = decode.withUnsafeBufferPointer { build($0.baseAddress) }
        } else {
            image = build(nil)
        }
        return image.flatMap(png)
    }

    private static func png(_ image: CGImage) -> Self? {
        // Avoid evaluating multiple row predictors for every source pixel.
        let properties = [kCGImagePropertyPNGDictionary as String:
            [kCGImagePropertyPNGCompressionFilter as String: IMAGEIO_PNG_FILTER_NONE]]
        guard let data = try? pngData(image, properties: properties as CFDictionary) else { return nil }
        return Self(mediaType: "image/png", data: data)
    }

    private static func withAlpha(_ pixels: Data, mask: Data, channels: Int) -> Data {
        var result = Data(count: mask.count * (channels + 1))
        result.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
            pixels.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                mask.withUnsafeBytes { (opacity: UnsafeRawBufferPointer) in
                    for i in 0..<mask.count {
                        let offset = i * (channels + 1)
                        for channel in 0..<channels { target[offset + channel] = source[i * channels + channel] }
                        target[offset + channels] = opacity[i]
                    }
                }
            }
        }
        return result
    }

    private struct Raster {
        let width: Int
        let height: Int
        let bits: Int
        let decode: [CGFloat]?

        init?(_ dictionary: CGPDFDictionaryRef) {
            var width: CGPDFInteger = 0, height: CGPDFInteger = 0, bits: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), (1...32768).contains(width),
                  CGPDFDictionaryGetInteger(dictionary, "Height", &height), (1...32768).contains(height),
                  width * height <= 100_000_000,
                  CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits), [1, 2, 4, 8, 16].contains(bits)
            else { return nil }
            self.width = width
            self.height = height
            self.bits = bits
            decode = pdfArray(dictionary, "Decode").flatMap { pdfNumbers($0) }
            if pdfHas(dictionary, "Decode"), decode == nil { return nil }
        }
    }
}
