import Darwin
import Foundation
import IoomPDF

private let version = "v4.0"

private let usage = """
Usage: ioom-pdf <paper.pdf> [-o <path>] [options]

  -o, --output PATH       Output file (default: next to the PDF), or - for JSON on stdout
  --format FORMAT         json (default) or markdown (inferred from .md or .markdown)
  --no-ocr                Skip page and chart OCR, including the local fallback
  --isolate-ocr           Run each Tesseract fallback in a separate process
  --pdfkit-text           Use PDFKit for all text layers
  --ocr-language TAG      Add an OCR language tag, e.g. en-US or zh-Hans
  --ocr-dpi N             Page OCR resolution, 144–600 (default: 216, subject to pixel limits)
  --jobs N                Limit concurrent page parsing (default: automatic)
  --text-only             Skip detection and rendering of visual blocks
  --latex                 Recognize formulas with the installed local OCR module
  --math-ocr-root PATH    Project directory containing tools/ and .build/math-ocr/
  --overwrite             Replace an existing output file
  --version               Show the CLI version
  -h, --help              Show this help

Markdown preview options:
  --backlinks             Link grouped references and add return links to each source mention
  --dpi N                 PNG resolution, 72–600 (default: 216)
  --figure-format FORMAT  Figure assets as auto (default), pdf or png
  --layout-pdf PATH       Copy original pages with block, caption and reading-order annotations
"""

private enum OutputFormat: String {
    case json, markdown

    var fileExtension: String { self == .json ? "json" : "md" }
}

private struct ArgumentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func run(arguments: [String]) throws {
    if arguments == ["--version"] {
        print("ioom-pdf \(version)")
        return
    }
    if arguments.contains("-h") || arguments.contains("--help") {
        print(usage)
        return
    }

    var input: URL?
    var outputPath: String?
    var explicitFormat: OutputFormat?
    var markdownOption: String?
    var options = MarkdownOptions()
    options.parse.reuseTesseract = true
    var useLatex = false
    var mathRoot: URL?
    var arguments = arguments.makeIterator()
    var readOptions = true
    while let argument = arguments.next() {
        if readOptions && argument == "--" {
            readOptions = false
            continue
        }
        if !readOptions || !argument.hasPrefix("-") {
            guard input == nil else { throw ArgumentError(message: "Only one input PDF is supported.") }
            input = URL(fileURLWithPath: argument)
            continue
        }
        if ["--dpi", "--figure-format", "--layout-pdf", "--backlinks"].contains(argument) {
            markdownOption = argument
        }
        switch argument {
        case "-o", "--output":
            guard let value = arguments.next(), !value.isEmpty else {
                throw ArgumentError(message: "\(argument) requires a path.")
            }
            outputPath = value
        case "--format":
            guard let value = arguments.next(), let format = OutputFormat(rawValue: value) else {
                throw ArgumentError(message: "--format must be json or markdown.")
            }
            explicitFormat = format
        case "--dpi":
            guard let value = arguments.next(), let dpi = Double(value), (72...600).contains(dpi) else {
                throw ArgumentError(message: "--dpi requires a number from 72 to 600.")
            }
            options.imageDPI = dpi
        case "--figure-format":
            guard let value = arguments.next(), let format = FigureFormat(rawValue: value) else {
                throw ArgumentError(message: "--figure-format requires auto, pdf or png.")
            }
            options.figureFormat = format
        case "--ocr-dpi":
            guard let value = arguments.next(), let dpi = Double(value), (144...600).contains(dpi) else {
                throw ArgumentError(message: "--ocr-dpi requires a number from 144 to 600.")
            }
            options.parse.ocrDPI = dpi
        case "--ocr-language":
            guard let value = arguments.next(), !value.hasPrefix("-"), !value.isEmpty else {
                throw ArgumentError(message: "--ocr-language requires a language tag.")
            }
            options.parse.recognitionLanguages.append(value)
        case "--jobs":
            guard let value = arguments.next(), let count = Int(value), count > 0 else {
                throw ArgumentError(message: "--jobs requires a positive integer.")
            }
            options.parse.maxConcurrentPages = count
        case "--isolate-ocr": options.parse.reuseTesseract = false
        case "--no-ocr": options.parse.useOCR = false
        case "--pdfkit-text": options.parse.useDirectText = false
        case "--latex": useLatex = true
        case "--backlinks": options.backlinks = true
        case "--math-ocr-root":
            guard let value = arguments.next(), !value.isEmpty else {
                throw ArgumentError(message: "--math-ocr-root requires a directory.")
            }
            mathRoot = URL(fileURLWithPath: value, isDirectory: true)
        case "--layout-pdf":
            guard let value = arguments.next(), !value.isEmpty, !value.hasPrefix("-") else {
                throw ArgumentError(message: "--layout-pdf requires a path.")
            }
            options.layoutPDF = URL(fileURLWithPath: value)
        case "--text-only": options.parse.detectVisuals = false
        case "--overwrite": options.overwrite = true
        default: throw ArgumentError(message: "Unknown option: \(argument)")
        }
    }
    guard let input else { throw ArgumentError(message: "Specify an input PDF.") }
    let toStandardOutput = outputPath == "-"
    let output = toStandardOutput ? nil : outputPath.map { URL(fileURLWithPath: $0) }
    let inferredFormat: OutputFormat
    if let output {
        inferredFormat = ["md", "markdown"].contains(output.pathExtension.lowercased()) ? .markdown : .json
    } else {
        inferredFormat = !toStandardOutput && markdownOption != nil ? .markdown : .json
    }
    let format = explicitFormat ?? inferredFormat
    if format == .json, let markdownOption {
        throw ArgumentError(message: "\(markdownOption) requires Markdown output.")
    }
    if format == .markdown && toStandardOutput {
        throw ArgumentError(message: "Markdown needs an output file for its preview assets.")
    }
    if useLatex {
        guard options.parse.detectVisuals else {
            throw ArgumentError(message: "--latex requires visual detection. Remove --text-only.")
        }
        options.formulaOCR = try localFormulaOCR(root: mathRoot)
    }
    if options.parse.useOCR {
        let installed = ["/opt/homebrew/bin/tesseract", "/usr/local/bin/tesseract"]
        options.parse.tesseractFallback = installed.first(where: FileManager.default.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }
    let destination = output ?? input.deletingPathExtension().appendingPathExtension(format.fileExtension)
    let clock = ContinuousClock()
    let start = clock.now
    let document = try PaperDocument(url: input)
    if format == .json {
        let article = try writeJSON(document, to: toStandardOutput ? nil : destination,
                                    options: options.parse, formulaOCR: options.formulaOCR, overwrite: options.overwrite)
        if !toStandardOutput { print(destination.standardizedFileURL.path) }
        if !article.ocrErrors.isEmpty { writeError("") }
        writeError("\(article.pageCount) pages, \(article.ocrPageCount) OCR, \(clock.now - start)")
        if let formulas = article.formulas {
            let display = formulas.display.reduce(0) { $0 + $1.formulas.count }
            let inline = formulas.inline.reduce(0) { $0 + $1.formulas.count }
                + (formulas.tableCells ?? []).reduce(0) { $0 + $1.formulas.count }
            let fallback = formulas.display.filter { $0.formulas.isEmpty }.count
            writeError("\(display) display formulas, \(inline) inline formulas, \(fallback) equation source fallbacks")
        }
        reportDiagnostics(ocrErrors: article.ocrErrors, emptyPages: article.emptyPageCount)
        return
    }
    let result = try document.exportMarkdown(to: destination, options: options)
    let duration = clock.now - start
    print(destination.standardizedFileURL.path)
    // On failure underlying Apple frameworks may write to stderr without a newline.
    if !result.ocrErrors.isEmpty { writeError("") }
    writeError("\(result.pages) pages, \(result.ocrPages) OCR, \(result.images) images, \(duration)")
    if result.figureImageFallbacks > 0 { writeError("\(result.figureImageFallbacks) figures used PNG previews") }
    if useLatex {
        writeError("\(result.displayFormulas) display formulas, \(result.inlineFormulas) inline formulas, "
                   + "\(result.formulaImageFallbacks) equation image fallbacks")
    }
    reportDiagnostics(ocrErrors: result.ocrErrors, emptyPages: result.emptyPages)
}

private func writeJSON(_ document: PaperDocument, to output: URL?, options: ParseOptions,
                       formulaOCR: FormulaOCR?, overwrite: Bool) throws -> PaperArticle {
    let files = FileManager.default
    let output = output?.standardizedFileURL
    if let output {
        guard output.resolvingSymlinksInPath() != document.url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw PaperError.outputMatchesInput
        }
        if !overwrite, files.fileExists(atPath: output.path) { throw PaperError.outputExists }
    }

    let article = try document.parseArticle(options: options, formulaOCR: formulaOCR)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var json = try encoder.encode(article)
    json.append(10)
    guard let output else {
        try FileHandle.standardOutput.write(contentsOf: json)
        return article
    }

    let parent = output.deletingLastPathComponent()
    try files.createDirectory(at: parent, withIntermediateDirectories: true)
    if overwrite {
        try json.write(to: output, options: .atomic)
    } else {
        let staged = parent.appendingPathComponent(".ioom-\(UUID().uuidString).tmp")
        defer { try? files.removeItem(at: staged) }
        try json.write(to: staged, options: .withoutOverwriting)
        // Publish the complete document only if the destination is still free.
        do { try files.linkItem(at: staged, to: output) }
        catch where files.fileExists(atPath: output.path) { throw PaperError.outputExists }
    }
    return article
}

private func reportDiagnostics(ocrErrors: [Int: String], emptyPages: Int) {
    if let first = ocrErrors.keys.min(), let error = ocrErrors[first] {
        let pages = ocrErrors.keys.sorted().map { String($0 + 1) }.joined(separator: ", ")
        writeError("OCR incomplete on pages \(pages). Their text may be incomplete. \(error)")
    }
    if emptyPages > 0 { writeError("\(emptyPages) pages yielded no content.") }
}

private func localFormulaOCR(root override: URL?) throws -> FormulaOCR {
    let files = FileManager.default
    var candidates: [URL] = []
    if let override {
        candidates.append(override)
    } else {
        candidates.append(URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true))
        var parent = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath()
            .deletingLastPathComponent()
        for _ in 0..<8 {
            candidates.append(parent)
            let next = parent.deletingLastPathComponent()
            if next == parent { break }
            parent = next
        }
    }
    for root in candidates {
        let worker = root.appendingPathComponent("tools/formula_ocr.py")
        let storage = root.appendingPathComponent(".build/math-ocr", isDirectory: true)
        let python = storage.appendingPathComponent("venv/bin/python")
        let models = storage.appendingPathComponent("models", isDirectory: true)
        if files.isReadableFile(atPath: worker.path), files.isExecutableFile(atPath: python.path),
           ["encoder.onnx", "decoder.onnx", "image_resizer.onnx", "tokenizer.json"].allSatisfy({
               files.isReadableFile(atPath: models.appendingPathComponent($0).path)
           }) {
            return FormulaOCR(executable: python, arguments: [worker.path, "--models", models.path])
        }
    }
    throw ArgumentError(message: "Install the local formula OCR module with python3 tools/install_formula_ocr.py.")
}

private func writeError(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
}

do {
    try run(arguments: Array(CommandLine.arguments.dropFirst()))
} catch {
    writeError("ioom-pdf: \(error.localizedDescription)")
    if error is ArgumentError { writeError(usage) }
    exit(error is ArgumentError ? 2 : 1)
}
