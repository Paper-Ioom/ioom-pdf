# Ioom PDF

Ioom PDF is a local Swift engine for parsing scholarly PDFs on macOS. It targets journal articles, conference papers, and preprints in common single- and multi-column layouts. Reading apps, reference managers, and indexing tools can consume the results through a Swift API or as structured JSON.

The parser reconstructs reading order, recognizes article metadata and document structure, and keeps page coordinates so an application can highlight or crop content in the source PDF.

## Quick start

Requires macOS 13 or later and a Swift 5.9 or newer toolchain. From the repository root, build and run the CLI.

~~~sh
swift build -c release
.build/release/ioom-pdf paper.pdf
~~~

The default command writes `paper.json` next to `paper.pdf`. Use `-o -` to stream JSON to another process. Progress and OCR diagnostics go to standard error.

~~~sh
.build/release/ioom-pdf paper.pdf -o -
~~~

| Option | Effect |
| --- | --- |
| `-o PATH` | Write to the given path. Use `-` for JSON on standard output. |
| `--format json\|markdown` | Select an output format explicitly. A `.md` or `.markdown` path selects Markdown automatically. |
| `--no-ocr` | Skip Vision OCR on pages without usable text. |
| `--ocr-language en-US --ocr-language zh-Hans` | Pass one or more languages to Vision OCR. |
| `--text-only` | Skip visual block detection. |
| `--jobs N` | Limit the number of concurrent page readers. The automatic limit is four. |
| `--latex` | Include local formula recognition results in JSON or render them in Markdown. |
| `--overwrite` | Replace an existing output file. |
| `--version` | Show the CLI version. |

## Architecture

```mermaid
flowchart TB
    accTitle: Ioom PDF system architecture
    accDescr: macOS apps and the CLI share the IoomPDF Swift library. The library returns typed page and article models and exposes source region rendering. The CLI writes JSON or a Markdown preview.

    swift_app["Swift application"] --> document
    cli["ioom-pdf CLI"] --> document

    subgraph library["IoomPDF Swift library"]
        document["PaperDocument<br/>PDFKit and Vision"] --> page_model["Page parsing<br/>PaperPage"]
        page_model --> article_model["Article assembly<br/>PaperArticle"]
        document --> region_rendering["Source region rendering<br/>Core Graphics"]
    end

    article_model --> json_output["Structured JSON<br/>File or standard output"]
    article_model --> preview["Markdown preview"]
    region_rendering --> preview
    formula_ocr -.-> json_output
    formula_ocr["Optional local formula recognition"] -.-> preview
```

The `IoomPDF` library exposes `PaperDocument` as its entry point. Swift callers can inspect individual pages, parse a complete article, or render a source region. The CLI builds on the same library and serializes `PaperArticle` to JSON.

## Parsing workflow

```mermaid
flowchart TB
    accTitle: Scholarly PDF parsing workflow
    accDescr: The parser samples recurring page margins, reads each page with PDFKit or Vision OCR, reconstructs its layout, and assembles the article in source page order.

    input_pdf(["Local scholarly PDF"]) --> sample_margins["Sample repeated headers and footers"]
    sample_margins --> native_text["Read page text and positions with PDFKit"]
    native_text --> use_ocr{"OCR enabled and text unusable?"}
    use_ocr -->|No| page_layout["Identify page margins, first-page metadata,<br/>visual blocks, and reading order"]
    use_ocr -->|Yes| vision_ocr["Run local Vision OCR"]
    vision_ocr -->|Text or native fallback| page_layout
    vision_ocr -->|Error with visuals enabled| scan_region["Keep a scannedPage block and record the error"]
    page_layout --> assemble["Assemble pages in order<br/>Reflow text, group sections, and resolve links"]
    scan_region --> assemble
    assemble --> article(["PaperArticle"])
```

For a whole article, independent PDFKit readers can process pages in parallel. Each page is laid out using column gaps and content that spans columns. Assembly restores page order, joins text that continues across columns or pages, and links references when it can identify their targets.

## Swift integration

Add this repository as a Swift package dependency and link your application target to `IoomPDF`. Call `parseArticle()` for the entire document or `parsePage(at:)` for an individual page. Both results conform to `Encodable`.

~~~swift
import Foundation
import IoomPDF

let document = try PaperDocument(url: URL(fileURLWithPath: "/path/to/paper.pdf"))
let article = try document.parseArticle()
let json = try JSONEncoder().encode(article)
~~~

Use a block's `region.pageIndex` and `region.bounds` with `pdfRegion(page:bounds:)` to produce a scalable PDF crop, or with `drawRegion(page:bounds:in:to:)` to draw into a Core Graphics context. Call methods on each `PaperDocument` instance serially. Set `ParseOptions.maxConcurrentPages` to control concurrency within a whole-article parse.

## JSON output

| Field | Contents |
| --- | --- |
| `schemaVersion`, `sourceFileName` | JSON schema version and the source PDF's file name. |
| `pdfMetadata` | PDF version, embedded title, author, subject, keywords, creator, producer, dates, DOI, additional scalar Info attributes, and the XMP packet if available. |
| `frontMatter` | Title, authors, affiliations, DOI, publication information, abstract, keywords, and correspondence details found on the page. |
| `sections` | Reading-ordered sections and blocks, including paragraphs, figures, tables, displayed equations, and pseudocode. A recognized title within a multi-article PDF has `startsArticle` set to `true`. |
| `funding`, `publicationSidebar` | Detected funding statements and award identifiers, along with publication information set apart in a sidebar. |
| `footnotes`, `footnoteLinks`, `margins` | Footnote text and link targets, plus detected headers, footers, and page numbers. |
| `pages` | Page dimensions, per-page OCR status, and reading bands with column gutter positions. |
| `formulas` | Optional LaTeX results with the source locations, UTF-16 text ranges, and original display equation numbers. |
| `pageCount`, `ocrPageCount`, `emptyPageCount`, `ocrErrors` | Page totals and OCR diagnostics. OCR errors are keyed by zero-based page index. |

Optional fields are omitted when the parser cannot identify them. `pdfMetadata` dates are ISO 8601 timestamps in UTC. XMP text is included for streams up to 1 MiB. Page, section, block, footnote, and algorithm line indexes start at zero. Coordinates are in PDF points from the top-left of the upright, visible page. A rectangle is encoded as `[[x, y], [width, height]]`. Text reference ranges are encoded as `[location, length]` in UTF-16 code units.

Block data can include figure captions, editable table cells, pseudocode line numbers and indentation, and equation regions with detected equation numbers. Use the original PDF and the exported regions to draw figures or inspect an equation crop. With `--latex`, `formulas.display` points to equation blocks by section and block index. `formulas.inline` points to its owning abstract, paragraph, caption, algorithm line, or footnote. Its `start`, `length`, and `detached` ranges refer to the owning text. Papers with missing glyph mappings, scanned tables, or complex layouts that span pages may need manual review.

## Markdown preview

Use Markdown to inspect the parsing result. The exporter writes visual assets to a sibling directory such as `paper-assets/`. It uses SVG for figures where possible and falls back to PNG for unsupported drawing operations.

~~~sh
.build/release/ioom-pdf paper.pdf -o paper.md
.build/release/ioom-pdf paper.pdf --format markdown --layout-pdf layout.pdf
~~~

Use `--figure-format pdf` for scalable PDF crops or `--figure-format png` for PNG previews. Use `--dpi 300` to change the raster crop resolution from the default of 216 DPI. The optional layout PDF shows columns, block types, and reading order over the original pages.

### Optional LaTeX recognition

Install the local formula recognizer to add inline and display LaTeX to JSON and Markdown. Setup requires Python 3.11 or later and downloads model weights. Formula recognition runs locally. Swift callers can pass a `FormulaOCR` instance to `parseArticle(formulaOCR:)`.

~~~sh
python3 tools/install_formula_ocr.py
.build/release/ioom-pdf paper.pdf --latex -o paper.json
.build/release/ioom-pdf paper.pdf --latex -o paper-latex.md
~~~

The exporter preserves detected equation numbers and keeps a source crop when a display equation cannot be reconstructed. Rendering the resulting formulas requires a Markdown viewer with math support. The image recognition model comes from [RapidLaTeXOCR](https://github.com/RapidAI/RapidLaTeXOCR).

## Tests and license

Run `swift test` to verify article structure, reading order, source regions, and export behavior. The source code is released under the [MIT License](LICENSE).
