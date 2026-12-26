import CoreGraphics
import Foundation

/// File metadata stored in the PDF itself.
public struct PaperPDFMetadata: Codable {
    public enum Attribute: Codable {
        case text(String)
        case integer(Int)
        case number(Double)
        case boolean(Bool)

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let text = try? value.decode(String.self) { self = .text(text) }
            else if let flag = try? value.decode(Bool.self) { self = .boolean(flag) }
            else if let integer = try? value.decode(Int.self) { self = .integer(integer) }
            else { self = .number(try value.decode(Double.self)) }
        }

        public func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .text(let text): try value.encode(text)
            case .integer(let integer): try value.encode(integer)
            case .number(let number): try value.encode(number)
            case .boolean(let boolean): try value.encode(boolean)
            }
        }
    }

    public let version: String
    public let title: String?
    public let author: String?
    public let subject: String?
    public let keywords: String?
    public let creator: String?
    public let producer: String?
    public let doi: String?
    /// An ISO 8601 timestamp in UTC.
    public let creationDate: String?
    /// An ISO 8601 timestamp in UTC.
    public let modificationDate: String?
    public let trapped: String?
    /// Additional scalar keys in the PDF's Info dictionary, with their original names.
    public let additionalAttributes: [String: Attribute]?
    /// The document's XMP text, when available within the metadata size limit.
    public let xmp: String?

    init(_ document: CGPDFDocument) {
        var major: Int32 = 0
        var minor: Int32 = 0
        document.getVersion(majorVersion: &major, minorVersion: &minor)
        version = "\(major).\(minor)"

        var attributes: [String: Attribute] = [:]
        let info = document.info
        if let info {
            CGPDFDictionaryApplyBlock(info, { key, object, _ in
                guard let name = String(validatingUTF8: key), let value = Self.attribute(object) else { return true }
                attributes[name] = value
                return true
            }, nil)
        }
        func text(_ key: String) -> String? {
            guard case .text(let value) = attributes[key] else { return nil }
            attributes.removeValue(forKey: key)
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
        func date(_ key: String) -> Date? {
            var value: CGPDFStringRef?
            guard let info, CGPDFDictionaryGetString(info, key, &value), let value,
                  let date = CGPDFStringCopyDate(value) else { return nil }
            attributes.removeValue(forKey: key)
            return date as Date
        }
        title = text("Title")
        author = text("Author")
        subject = text("Subject")
        keywords = text("Keywords")
        creator = text("Creator")
        producer = text("Producer")
        trapped = text("Trapped")
        let created = date("CreationDate")
        let modified = date("ModDate")
        if created != nil || modified != nil {
            let formatter = ISO8601DateFormatter()
            creationDate = created.map(formatter.string(from:))
            modificationDate = modified.map(formatter.string(from:))
        } else {
            creationDate = nil
            modificationDate = nil
        }
        additionalAttributes = attributes.isEmpty ? nil : attributes
        let packet = Self.xmp(in: document)
        xmp = packet
        doi = Self.doi(in: attributes, xmp: packet)
    }

    private static func attribute(_ object: CGPDFObjectRef) -> Attribute? {
        switch CGPDFObjectGetType(object) {
        case .string:
            var value: CGPDFStringRef?
            guard CGPDFObjectGetValue(object, .string, &value), let value,
                  let text = CGPDFStringCopyTextString(value) else { return nil }
            return .text(text as String)
        case .name:
            var value: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .name, &value), let value,
                  let text = String(validatingUTF8: value) else { return nil }
            return .text(text)
        case .integer:
            var value: CGPDFInteger = 0
            return CGPDFObjectGetValue(object, .integer, &value) ? .integer(value) : nil
        case .real:
            var value: CGPDFReal = 0
            guard CGPDFObjectGetValue(object, .real, &value), value.isFinite else { return nil }
            return .number(Double(value))
        case .boolean:
            var value: CGPDFBoolean = 0
            return CGPDFObjectGetValue(object, .boolean, &value) ? .boolean(value != 0) : nil
        default: return nil
        }
    }

    private static func xmp(in document: CGPDFDocument) -> String? {
        let byteLimit = 1_048_576
        var stream: CGPDFStreamRef?
        var length: CGPDFInteger = 0
        var format: CGPDFDataFormat = .raw
        guard let catalog = document.catalog, CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream), CGPDFDictionaryGetInteger(dictionary, "Length", &length),
              (1...byteLimit).contains(length), let data = CGPDFStreamCopyData(stream, &format),
              format == .raw, CFDataGetLength(data) <= byteLimit else { return nil }
        let payload = data as Data
        if payload.starts(with: [0xFF, 0xFE]) || payload.starts(with: [0xFE, 0xFF]) {
            return String(data: payload, encoding: .utf16)
        }
        return String(data: payload, encoding: .utf8)
    }

    private static let doiValue = try! NSRegularExpression(
        pattern: #"^(?:doi\s*:\s*|https?://(?:dx\.)?doi\.org/)?(10\.\d{4,9}/[^\s]+)$"#,
        options: .caseInsensitive
    )

    private static func doi(in attributes: [String: Attribute], xmp: String?) -> String? {
        var values = attributes.compactMap { key, value -> String? in
            guard key.caseInsensitiveCompare("doi") == .orderedSame, case .text(let text) = value else { return nil }
            return text
        }
        if let xmp, xmp.contains("10."),
           let xml = try? XMLDocument(xmlString: xmp, options: [.nodeLoadExternalEntitiesNever]) {
            let descriptions = "//*[local-name()='RDF']/*[local-name()='Description']"
            let key = "*[local-name()='doi' or local-name()='DOI' or local-name()='identifier']"
            let xpath = "\(descriptions)/\(key) | \(descriptions)/@\(key)"
            values += (try? xml.nodes(forXPath: xpath))?.compactMap(\.stringValue) ?? []
        }
        let found = values.compactMap { value -> String? in
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(value.startIndex..., in: value)
            guard let match = doiValue.firstMatch(in: value, range: range),
                  let token = Range(match.range(at: 1), in: value) else { return nil }
            return String(value[token])
        }
        return Set(found.map { $0.lowercased() }).count == 1 ? found.first : nil
    }
}
