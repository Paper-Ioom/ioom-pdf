import CoreGraphics

func pdfName(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> String {
    var name: UnsafePointer<CChar>?
    guard let dictionary, CGPDFDictionaryGetName(dictionary, key, &name), let name else { return "" }
    return String(cString: name)
}

func pdfDictionary(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
    var value: CGPDFDictionaryRef?
    CGPDFDictionaryGetDictionary(dictionary, key, &value)
    return value
}

func pdfStream(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFStreamRef? {
    var value: CGPDFStreamRef?
    CGPDFDictionaryGetStream(dictionary, key, &value)
    return value
}

func pdfArray(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
    var value: CGPDFArrayRef?
    CGPDFDictionaryGetArray(dictionary, key, &value)
    return value
}

func pdfNumbers(_ array: CGPDFArrayRef, limit: Int = 64) -> [CGFloat]? {
    let count = CGPDFArrayGetCount(array)
    guard count <= limit else { return nil }
    var result: [CGFloat] = []
    result.reserveCapacity(count)
    for index in 0..<count {
        var number: CGPDFReal = 0
        guard CGPDFArrayGetNumber(array, index, &number), number.isFinite else { return nil }
        result.append(number)
    }
    return result
}

func pdfNumber(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGFloat? {
    var value: CGPDFReal = 0
    return CGPDFDictionaryGetNumber(dictionary, key, &value) && value.isFinite ? value : nil
}

func pdfHas(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
    var value: CGPDFObjectRef?
    return CGPDFDictionaryGetObject(dictionary, key, &value)
}

enum PDFRasterResources {
    static func needsTiledRendering(_ page: CGPDFPage) -> Bool {
        var node = page.dictionary
        var ancestors: Set<CGPDFDictionaryRef> = []
        var pending: [CGPDFDictionaryRef] = []
        while let current = node, ancestors.insert(current).inserted {
            if let resources = pdfDictionary(current, "Resources") {
                pending.append(resources)
                break
            }
            node = pdfDictionary(current, "Parent")
        }

        // A page of several large images can keep their decoded surfaces resident.
        // Estimate the decode load from headers alone, at four bytes per pixel.
        var remainingPixels: CGFloat = 16 * 1024 * 1024
        var imageCount = 0
        var seen: Set<CGPDFStreamRef> = []
        while let resources = pending.popLast() {
            guard let objects = pdfDictionary(resources, "XObject") else { continue }
            CGPDFDictionaryApplyBlock(objects, { _, object, _ in
                var value: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &value), let stream = value,
                      seen.insert(stream).inserted, let dictionary = CGPDFStreamGetDictionary(stream)
                else { return true }
                switch pdfName(dictionary, "Subtype") {
                case "Form":
                    if let nested = pdfDictionary(dictionary, "Resources") { pending.append(nested) }
                case "Image":
                    if let width = pdfNumber(dictionary, "Width"), let height = pdfNumber(dictionary, "Height"),
                       width > 0, height > 0 {
                        remainingPixels -= width * height
                        imageCount += 1
                    }
                default: break
                }
                return imageCount < 2 || remainingPixels > 0
            }, nil)
            if imageCount >= 2, remainingPixels <= 0 { return true }
        }
        return false
    }
}

func pdfPopArray(_ scanner: CGPDFScannerRef) -> CGPDFArrayRef? {
    var value: CGPDFArrayRef?
    CGPDFScannerPopArray(scanner, &value)
    return value
}

func pdfPopName(_ scanner: CGPDFScannerRef) -> UnsafePointer<CChar>? {
    var value: UnsafePointer<CChar>?
    CGPDFScannerPopName(scanner, &value)
    return value
}

func pdfPopNumber(_ scanner: CGPDFScannerRef) -> CGFloat? {
    var value: CGPDFReal = 0
    return CGPDFScannerPopNumber(scanner, &value) && value.isFinite ? value : nil
}

func pdfPopMatrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform? {
    guard let ty = pdfPopNumber(scanner), let tx = pdfPopNumber(scanner), let d = pdfPopNumber(scanner),
          let c = pdfPopNumber(scanner), let b = pdfPopNumber(scanner), let a = pdfPopNumber(scanner)
    else { return nil }
    return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
}

func pdfResource(_ scanner: CGPDFScannerRef, _ category: String, _ name: UnsafePointer<CChar>) -> CGPDFObjectRef? {
    CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), category, name)
}

enum PDFColorSpace {
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
    static let cmyk = CGColorSpaceCreateDeviceCMYK()

    static func device(_ name: String) -> CGColorSpace? {
        switch name {
        case "DeviceRGB", "RGB": return rgb
        case "DeviceGray", "G": return gray
        case "DeviceCMYK", "CMYK": return cmyk
        default: return nil
        }
    }

    static func array(_ array: CGPDFArrayRef) -> CGColorSpace? {
        var family: UnsafePointer<CChar>?
        guard CGPDFArrayGetName(array, 0, &family), let family else { return nil }
        switch String(cString: family) {
        case "ICCBased":
            var profile: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            guard CGPDFArrayGetStream(array, 1, &profile), let profile,
                  let data = CGPDFStreamCopyData(profile, &format), format == .raw
            else { return nil }
            return CGColorSpace(iccData: data)
        case "Indexed", "I":
            var base: UnsafePointer<CChar>?
            var maxIndex: CGPDFInteger = 0
            guard CGPDFArrayGetName(array, 1, &base), let base,
                  let space = device(String(cString: base)),
                  CGPDFArrayGetInteger(array, 2, &maxIndex), (0...255).contains(maxIndex)
            else { return nil }
            let length = space.numberOfComponents * (maxIndex + 1)
            var strings: CGPDFStringRef?
            if CGPDFArrayGetString(array, 3, &strings), let strings, CGPDFStringGetLength(strings) >= length,
               let table = CGPDFStringGetBytePtr(strings) {
                return CGColorSpace(indexedBaseSpace: space, last: maxIndex, colorTable: table)
            }
            var table: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            guard CGPDFArrayGetStream(array, 3, &table), let table, let bytes = CGPDFStreamCopyData(table, &format),
                  format == .raw, CFDataGetLength(bytes) >= length, let pointer = CFDataGetBytePtr(bytes)
            else { return nil }
            return CGColorSpace(indexedBaseSpace: space, last: maxIndex, colorTable: pointer)
        default:
            return nil
        }
    }
}
