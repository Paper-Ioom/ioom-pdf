import Foundation
import IoomPDF

/// Rebuild an independent example package from its original PDF. The source package is read-only.
/// Compile with the PaperIoom models, PDF service and Ioom storage files, then run from the engine root.
@main struct Reparse {
    enum Failure: Error {
        case arguments, unresolved(UUID), inconsistentOutput
    }

    static func main() async {
        do { try await rebuild() }
        catch {
            FileHandle.standardError.write(Data("Reparse failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func rebuild() async throws {
        guard CommandLine.arguments.count == 3 else { throw Failure.arguments }
        let files = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let parent = output.deletingLastPathComponent().resolvingSymlinksInPath()
        guard !parent.pathComponents.starts(with: input.resolvingSymlinksInPath().pathComponents) else {
            throw IoomError.unsafePath
        }
        guard !files.fileExists(atPath: output.path) else { throw IoomError.destinationExists }
        let copy = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ioom")
        guard try input.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw IoomError.unsafePath
        }
        defer { try? files.removeItem(at: copy) }
        try files.copyItem(at: input, to: copy)
        let original = try IoomPackage.readContents(copy)
        let stage = output.deletingLastPathComponent().appendingPathComponent(".reparse-" + UUID().uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        let pdf = stage.appendingPathComponent("source.pdf")
        try files.copyItem(at: IoomPackage.safeFile("source.pdf", in: copy), to: pdf)
        guard try IoomPackage.hash(pdf) == original.manifest.checksums["source.pdf"] else {
            throw IoomError.damaged("source.pdf")
        }
        let root = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
        let worker = FormulaOCR(executable: root.appendingPathComponent(".build/math-ocr/venv/bin/python"),
            arguments: ["tools/formula_ocr.py", "--models", ".build/math-ocr/models"])
        let article = try PaperDocument(url: pdf).parseArticle(formulaOCR: worker)
        let snapshot = stage.appendingPathComponent("engine.json")
        try IoomPackage.encoder().encode(article).write(to: snapshot)
        var document = try await IoomArticleImporter.parse(source: snapshot, destination: stage) { _ in }
        try applyMath(article, to: &document)

        // Keep the selectable algorithm transcript alongside the original crop.
        // A paragraph in the previous export may now be a numbered step.
        let textOnly = try IoomArticleAdapter(article: article, hasPDF: false).makeDocument()
        let transcripts = Dictionary(uniqueKeysWithValues: textOnly.blocks.map { ($0.id, $0.text) })
        for i in document.blocks.indices where document.blocks[i].kind == .caption {
            if let text = transcripts[document.blocks[i].id], text.contains("\n") {
                document.blocks[i].text = text
            }
        }
        var notes = original.annotations
        notes.revision = UUID()
        notes.modifiedAt = Date()
        var moved = 0
        for i in notes.notes.indices {
            guard let anchor = notes.notes[i].anchor else { continue }
            guard let updated = locate(anchor, in: document.blocks) else {
                throw Failure.unresolved(notes.notes[i].id)
            }
            if anchor.blockID != updated.blockID || anchor.startUTF16 != updated.startUTF16 { moved += 1 }
            notes.notes[i].anchor = updated
        }
        try IoomPackage.finish(stage, document: document, annotations: notes)
        let saved = try IoomPackage.readContents(stage)
        let texts = Dictionary(uniqueKeysWithValues: saved.document.blocks.map { ($0.id, $0.text) })
        guard saved.annotations.notes.map(\.id) == original.annotations.notes.map(\.id) else {
            throw Failure.inconsistentOutput
        }
        for note in saved.annotations.notes {
            guard let a = note.anchor else { continue }
            guard let text = texts[a.blockID], let start = a.startUTF16, let length = a.lengthUTF16,
                  let range = Range(NSRange(location: start, length: length), in: text),
                  text[range] == a.exact else { throw Failure.unresolved(note.id) }
        }
        try files.moveItem(at: stage, to: output)
        print("Verified", notes.notes.count, "annotations,", moved, "relocated,", document.media.count, "media.")
    }

    // Never use an old positional ID to break a tie. Ambiguous or cross-block
    // quotes stop the export so the user can still read the original package.
    static func locate(_ old: IoomTextAnchor, in blocks: [PDFTextBlock]) -> IoomTextAnchor? {
        guard old.endBlockID == nil, old.endUTF16 == nil, !old.exact.isEmpty else { return nil }
        var matches: [IoomTextAnchor] = []
        for block in blocks {
            if let page = old.source?.pageIndex, page != block.source.pageIndex,
               !(block.continuations ?? []).contains(where: { $0.pageIndex == page }) { continue }
            let text = block.text
            var cursor = text.startIndex
            while let match = text.range(of: old.exact, options: .literal, range: cursor..<text.endIndex) {
                let range = NSRange(match, in: text)
                matches.append(IoomTextAnchor(blockID: block.id, exact: old.exact,
                    startUTF16: range.location, lengthUTF16: range.length,
                    prefix: String(text[..<match.lowerBound].suffix(32)),
                    suffix: String(text[match.upperBound...].prefix(32)), source: block.source))
                cursor = text.index(after: match.lowerBound)
            }
        }
        if matches.count == 1 { return matches.first }
        let contextual = matches.filter { $0.prefix == old.prefix && $0.suffix == old.suffix }
        return contextual.count == 1 ? contextual.first : nil
    }

    static func applyMath(_ article: PaperArticle, to document: inout ParsedDocument) throws {
        let groups = Dictionary(grouping: article.formulas?.tableCells ?? []) {
            "s\($0.sectionIndex)-b\($0.blockIndex)"
        }
        for i in document.media.indices {
            guard var table = document.media[i].table, let id = document.media[i].anchorBlockID,
                  let items = groups[id] else { continue }
            let rows = Dictionary(grouping: table.cells.indices, by: { table.cells[$0].row })
            for item in items {
                guard let indices = rows[item.rowIndex], indices.indices.contains(item.cellIndex) else {
                    throw Failure.inconsistentOutput
                }
                let index = indices[item.cellIndex]
                let raw = table.cells[index].text
                var result = ""
                var cursor = raw.startIndex
                for f in item.formulas {
                    guard f.start >= 0, f.length > 0, f.start <= raw.utf16.count,
                          f.length <= raw.utf16.count - f.start,
                          f.detached?.isEmpty != false, !f.latex.contains("$"),
                          let r = Range(NSRange(location: f.start, length: f.length), in: raw),
                          cursor <= r.lowerBound else { throw Failure.inconsistentOutput }
                    result += raw[cursor..<r.lowerBound]
                    if f.prefixSpace == true { result += " " }
                    result += "$" + f.latex + "$"
                    if f.suffixSpace == true { result += " " }
                    cursor = r.upperBound
                }
                table.cells[index].text = result + raw[cursor...]
            }
            document.media[i].table = table
        }
    }
}
