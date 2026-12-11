import CoreGraphics
import Foundation

public struct PaperEquationNumber: Equatable, Encodable {
    public let value: String
    /// May include the last glyphs of the equation when PDFKit supplies one text run.
    public let bounds: CGRect
}

public struct PaperDisplayFormula: Codable {
    public let latex: String
    public let number: String?
}

public struct PaperInlineFormula: Codable {
    public struct Range: Codable {
        public let start: Int
        public let length: Int
    }

    /// Start and length in UTF-16 code units of the source text.
    public let start: Int
    public let length: Int
    public let latex: String
    public let prefixSpace: Bool?
    public let suffixSpace: Bool?
    /// Source ranges for glyphs already represented in this LaTeX expression.
    public let detached: [Range]?
}

public struct PaperFormulas: Encodable {
    public struct DisplayBlock: Encodable {
        public let sectionIndex: Int
        public let blockIndex: Int
        public let region: PaperRegion
        /// An empty array leaves the original PDF region available as a preview.
        public let formulas: [PaperDisplayFormula]
    }

    public struct InlineGroup: Encodable {
        public let source: InlineSource
        public let regions: [PaperRegion]
        public let formulas: [PaperInlineFormula]
    }

    public struct InlineSource: Encodable {
        public enum Kind: String, Encodable {
            case abstract, paragraph, caption, algorithmLine, footnote
        }

        public let kind: Kind
        public let sectionIndex: Int?
        public let blockIndex: Int?
        public let algorithmLineIndex: Int?
        public let footnoteIndex: Int?

        init(_ kind: Kind, sectionIndex: Int? = nil, blockIndex: Int? = nil,
             algorithmLineIndex: Int? = nil, footnoteIndex: Int? = nil) {
            self.kind = kind
            self.sectionIndex = sectionIndex
            self.blockIndex = blockIndex
            self.algorithmLineIndex = algorithmLineIndex
            self.footnoteIndex = footnoteIndex
        }
    }

    public let display: [DisplayBlock]
    public let inline: [InlineGroup]

    init(request: FormulaOCRRequest, result: FormulaOCRResult) {
        display = request.display.map { item in
            DisplayBlock(sectionIndex: item.sectionIndex, blockIndex: item.blockIndex, region: item.region.source,
                         formulas: result.display[item.id] ?? [])
        }
        inline = request.inline.compactMap { item in
            guard let formulas = result.inline[item.id], !formulas.isEmpty else { return nil }
            return InlineGroup(source: item.source, regions: item.regions.map(\.source), formulas: formulas)
        }
    }
}

/// A local, optional process. It receives the PDF path and recognized regions in
/// a temporary JSON file and writes a JSON result before exiting.
public struct FormulaOCR {
    public let executable: URL
    public let arguments: [String]

    public init(executable: URL, arguments: [String] = []) {
        self.executable = executable
        self.arguments = arguments
    }

    func recognize(document: URL, article: PaperArticle, whileRunning prepare: () throws -> Void) throws -> FormulaOCRResult {
        try recognize(request: FormulaOCRRequest(document: document, article: article), whileRunning: prepare)
    }

    func recognize(request: FormulaOCRRequest, whileRunning prepare: () throws -> Void = {}) throws -> FormulaOCRResult {
        if request.display.isEmpty && request.inline.isEmpty { return FormulaOCRResult(display: [:], inline: [:]) }
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("ioom-math-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let input = scratch.appendingPathComponent("request.json")
        let output = scratch.appendingPathComponent("result.json")
        try JSONEncoder().encode(request).write(to: input)
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments + [input.path, output.path]
        // Read at process startup by Darwin's allocator. Limit freed model buffers in
        // the isolated worker without changing allocation policy in the host app.
        var environment = ProcessInfo.processInfo.environment
        if environment["MallocLargeCache"] == nil { environment["MallocLargeCache"] = "0" }
        child.environment = environment
        child.standardOutput = FileHandle.standardError
        try child.run()
        let preparation = Result { try prepare() }
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw FormulaOCRError.workerFailed(child.terminationStatus) }
        let formulas = try JSONDecoder().decode(FormulaOCRResult.self, from: Data(contentsOf: output))
        try preparation.get()
        return formulas
    }
}

private enum FormulaOCRError: LocalizedError {
    case workerFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .workerFailed(let status): return "The local formula OCR worker exited with status \(status)."
        }
    }
}

struct FormulaOCRRequest: Encodable {
    struct Region: Encodable {
        let page: Int
        let rect: [Double]
        let source: PaperRegion

        private enum CodingKeys: String, CodingKey { case page, rect }

        init(_ region: PaperRegion) {
            page = region.pageIndex
            rect = Self.coordinates(region.bounds)
            source = region
        }

        static func coordinates(_ frame: CGRect) -> [Double] {
            [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
        }
    }

    struct Number: Encodable {
        let value: String
        let rect: [Double]
    }

    struct Display: Encodable {
        let id: String
        let region: Region
        let numbers: [Number]
        let sectionIndex: Int
        let blockIndex: Int

        private enum CodingKeys: String, CodingKey { case id, region, numbers }
    }

    struct Inline: Encodable {
        let id: String
        let text: String
        let regions: [Region]
        let source: PaperFormulas.InlineSource

        private enum CodingKeys: String, CodingKey { case id, text, regions }
    }

    let pdf: String
    var display: [Display] = []
    var inline: [Inline] = []

    init(document: URL, article: PaperArticle) {
        pdf = document.path
        if let abstract = article.frontMatter?.abstract {
            inline.append(Inline(id: "abstract", text: abstract.text, regions: abstract.regions.map(Region.init),
                                 source: .init(.abstract)))
        }
        for (sectionIndex, section) in (article.sections ?? []).enumerated() where section.kind != .references {
            for (blockIndex, item) in (section.blocks ?? []).enumerated() {
                let id = "\(sectionIndex):\(blockIndex)"
                let block = item.block
                if block.kind == .equation {
                    let numbers = (block.equationNumbers ?? []).map {
                        Number(value: $0.value, rect: Region.coordinates($0.bounds))
                    }
                    display.append(Display(id: id, region: Region(item.region), numbers: numbers,
                                           sectionIndex: sectionIndex, blockIndex: blockIndex))
                } else if let text = block.text, block.kind == .paragraph {
                    inline.append(Inline(id: id, text: text, regions: item.regions.map(Region.init),
                                         source: .init(.paragraph, sectionIndex: sectionIndex, blockIndex: blockIndex)))
                } else if let text = block.text, let caption = block.captionBounds {
                    let region = Region(PaperRegion(pageIndex: item.region.pageIndex, bounds: caption))
                    inline.append(Inline(id: id, text: text, regions: [region],
                                         source: .init(.caption, sectionIndex: sectionIndex, blockIndex: blockIndex)))
                }
                for (row, step) in (block.algorithmLines ?? []).enumerated() {
                    let region = Region(PaperRegion(pageIndex: item.region.pageIndex, bounds: step.bounds))
                    inline.append(Inline(id: "\(id):step:\(row)", text: step.text, regions: [region],
                                         source: .init(.algorithmLine, sectionIndex: sectionIndex, blockIndex: blockIndex,
                                                       algorithmLineIndex: row)))
                }
            }
        }
        for (index, note) in (article.footnotes ?? []).enumerated() {
            inline.append(Inline(id: "note:\(index)", text: note.text, regions: note.regions.map(Region.init),
                                 source: .init(.footnote, footnoteIndex: index)))
        }
    }
}

struct FormulaOCRResult: Decodable {
    typealias Display = PaperDisplayFormula
    typealias Inline = PaperInlineFormula

    let display: [String: [Display]]
    let inline: [String: [Inline]]
}
