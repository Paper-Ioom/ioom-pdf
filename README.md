<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ioom-pdf-logo-dark.png">
    <img src="docs/images/ioom-pdf-logo.png" width="144" height="144" alt="Ioom PDF logo, a black bear holding three sheets of paper">
  </picture>
</p>

<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ioom-pdf-wordmark-dark.png">
    <img src="docs/images/ioom-pdf-wordmark.png" width="190" height="45" alt="Ioom PDF">
  </picture>
</h1>

<p align="center">
  <strong>A lightweight, on-device PDF engine for scholarly papers on macOS.</strong><br>
  Parse digital and scanned papers into structured JSON or Markdown.
</p>

- **Native Swift core.** PDFKit reads text and geometry. Vision runs OCR locally when a page has no usable text layer.
- **Paper structure.** Recover titles, authors, affiliations, abstracts, funding, sections, figures, tables, equations, pseudocode, and linked footnotes where the source supports them.
- **Source fidelity.** Export editable table cells and preserve detected spans, bold, and underlines. Show figure previews as SVG where supported, or request exact PDF crops.
- **Optional LaTeX.** Recognize inline and displayed math locally, with original display numbers and source positions.

## Layout examples

<table>
<tr>
<th>Two columns and equations</th>
<th>Front matter and funding</th>
<th>Image-only page with OCR</th>
</tr>
<tr>
<td><a href="docs/images/layout-fedbat.webp"><img width="300" src="docs/images/layout-fedbat.webp" alt="FedBAT page 3 with two reading columns, numbered prose blocks, and orange equation boxes"></a></td>
<td><a href="docs/images/layout-publication.webp"><img width="300" src="docs/images/layout-publication.webp" alt="Kass et al. page 1 with purple boxes for title, authors, affiliation, and funding sidebar"></a></td>
<td><a href="docs/images/layout-scan.webp"><img width="300" src="docs/images/layout-scan.webp" alt="Image-only page 2 of Grimm et al. with OCR paragraphs marked by blue boxes"></a></td>
</tr>
</table>

The CLI draws these overlays on the PDF. Numbers show reading order, colors identify block types, and dashed guides show column divisions. Open a panel to inspect the labels at full size. [Image credits](docs/benchmark.md#layout-examples)

## Quick start

Requires macOS 13 or later and Swift 5.9 or later.

```sh
git clone https://github.com/theorionaltas/ioom-pdf.git
cd ioom-pdf
swift build -c release
.build/release/ioom-pdf paper.pdf
```

The default command writes `paper.json` next to the PDF. Use `-o -` to stream JSON to stdout. Progress and OCR diagnostics go to stderr.

```sh
# Export Markdown with visual assets and a PDF showing the detected layout.
.build/release/ioom-pdf paper.pdf -o paper.md --layout-pdf layout.pdf

# Use source PDF crops for figures.
.build/release/ioom-pdf paper.pdf -o paper.md --figure-format pdf

# Install the optional local LaTeX worker and include its results.
python3 tools/install_formula_ocr.py
.build/release/ioom-pdf paper.pdf --latex -o paper-latex.json
```

Markdown assets are saved next to the file in a directory such as `paper-assets/`. The default figure path keeps supported vectors in SVG and source image resolution where it can reuse embedded images. Complex drawing operations can fall back to a PNG preview. LaTeX setup requires Python 3.11 or later and downloads model weights. Recognition runs locally after setup.

| Option | Effect |
| --- | --- |
| `--format json\|markdown` | Pick an output format. A `.md` or `.markdown` path selects Markdown automatically. |
| `--jobs N` | Cap concurrent page readers. Automatic parallelism scales up to four readers. |
| `--no-ocr` / `--ocr-language TAG` | Disable Vision OCR or add a recognition language such as `en-US` or `zh-Hans`. |
| `--text-only` | Skip visual block detection. |
| `--figure-format auto\|pdf\|png` | Select Markdown figure assets. |
| `--overwrite` | Replace an existing output file. |

See `ioom-pdf --help` for all options.

## Architecture

![Ioom PDF architecture with Swift and CLI entry points, a native document engine, and JSON and Markdown output](docs/images/architecture.png)

The CLI and macOS apps use the same Swift library. `PaperDocument` exposes per-page blocks, the assembled article, and drawing methods for the corresponding source regions. A caller can keep the parsed model and render a figure or highlight a paragraph on demand.

## Parsing workflow

![Parsing flow from PDF metadata and native text or Vision OCR to classified blocks, reading order, article assembly, and export](docs/images/parsing-workflow.png)

The engine samples recurring page margins before reading pages. It classifies blocks within vertical reading bands, attaches captions to visual regions, then assembles the pages in source order. Assembly rejoins split paragraphs and resolves footnote and object references when their targets can be identified.

## Comparison on Apple Silicon

Measured on an Apple M2 Pro with 16 GB of RAM. Each tool exported local JSON from the same 22-page FedBAT paper and the same two image-only PLOS pages. Time is the median of three separate process runs after one warm-up. RSS is the highest peak observed across the three runs. The comparison excludes LaTeX recognition and image previews.

| Parser | FedBAT time | FedBAT peak RSS | Scan time | Scan peak RSS |
| --- | ---: | ---: | ---: | ---: |
| **Ioom PDF v0.1** | 0.77 s | 155.9 MiB | **0.86 s** | **125.9 MiB** |
| [LiteParse](https://github.com/run-llama/liteparse) 2.23.3 | **0.39 s** | **100.7 MiB** | 1.18 s | 183.8 MiB |
| [PyMuPDF4LLM](https://pymupdf.readthedocs.io/en/latest/pymupdf4llm/index.html) 2.2 | 9.95 s | 778.8 MiB | 3.46 s | 458.2 MiB |
| [Docling](https://github.com/docling-project/docling) 2.158.0 | 19.85 s | 3,072.5 MiB | 10.30 s | 1,380.6 MiB |

| Parser | Reading order pairs | FedBAT Table 1 cells | Scan character error ↓ |
| --- | ---: | ---: | ---: |
| **Ioom PDF v0.1** | 45/45 | 12/12 | 0.05% |
| LiteParse | 34/45 | — | 0.00% |
| PyMuPDF4LLM | 45/45 | 12/12 | 0.00% |
| Docling | 45/45 | 12/12 | 0.05% |

The checks cover ten reading anchors on one two-column page, twelve numeric cells in two rows, and 1,987 normalized characters from three scan paragraphs. The tested LiteParse CLI JSON omitted typed table cells, so the table score is unavailable for that output. These are sample-level results. The tools export different JSON detail, and the scan was created by rasterizing a clean PDF. [Setup, raw timings, and scoring method](docs/benchmark.md)

## Swift integration

Add the repository as a Swift package in Xcode and link your app to the `IoomPDF` product. Use the `main` branch as the dependency rule.

```swift
import Foundation
import IoomPDF

let document = try PaperDocument(url: URL(fileURLWithPath: "/path/to/paper.pdf"))
let article = try document.parseArticle()
let json = try JSONEncoder().encode(article)
```

Call `parsePage(at:)` for a single page. Use a block's `region.pageIndex` and `region.bounds` with `pdfRegion(page:bounds:)` for a PDF crop or `drawRegion(page:bounds:in:to:)` for a Core Graphics context. Call methods on each `PaperDocument` instance serially. `ParseOptions.maxConcurrentPages` controls concurrency inside a whole-article parse.

## JSON structure

| Field | Contents |
| --- | --- |
| `pdfMetadata`, `frontMatter` | Embedded PDF metadata and detected article metadata such as author names, affiliations, DOI, abstract, and keywords. |
| `information` | Publication facts, bibliography entries and citations, disclosures, research resources, and grants with source evidence. |
| `sections` | Ordered headings and blocks with source regions. Visual blocks can include captions, table cells, or structured algorithm lines. |
| `funding`, `publicationSidebar` | Funding statements, award identifiers, and publication sidebar text. |
| `footnotes`, `footnoteLinks`, `margins` | Footnote definitions and backlinks, headers, footers, and page numbers. |
| `pages`, `ocrErrors` | Page dimensions, OCR status, reading bands, gutter positions, and per-page OCR errors. |
| `formulas` | Optional LaTeX with display equation numbers, source positions, and inline UTF-16 ranges. |

`frontMatter.byline.regions` records the printed byline across pages in reading order. For a collaboration, `frontMatter.authors` can include a team name followed by individuals in order of first appearance. Where the paper groups contributors by role, each person's optional `contributionGroups` lists the printed headings. Consult these groups to distinguish paper authors from project contributors. Markdown displays one combined list.

Each author's optional `affiliationIndices` contains zero-based positions in `frontMatter.affiliations`. For example, `[0, 2]` links the person to the first and third entries. `affiliationMarkers` preserves printed labels, including labels whose addresses are missing or ambiguous. The two arrays can differ in length. A group of names above a shared address may have indices without printed labels. A missing index leaves the relationship unresolved. Each address's `name.regions` records the source lines, which may span pages or repeat for different groups.

The parser checks author and address rows before paragraph reflow. Numbered tables can continue across pages, including below body text when consecutive labels confirm the continuation. For unnumbered signatures, aligned columns, recurring address groups, and a single shared institution can establish links. A symbol counts as an affiliation only if a printed legend supports it. Repeated links to one address appear once in `affiliationIndices`. For group bylines, a matching team heading and a dense numbered roster can establish a deferred list of authors.

The information pass runs locally. It groups compatible DOI and grant records and retains each printed occurrence. Conflicting DOI entries remain separate. Bibliography entries keep their original labels and source regions. Publication facts can come from a visible region, PDF Info, or embedded XMP. Differing values remain visible as separate facts.

Optional fields appear when the engine has evidence for them. Page and block indices are zero-based. Bounds use PDF points from the top-left corner of the upright visible page. A rectangle is encoded as `[[x, y], [width, height]]`.

## Tests and license

Run `swift test` to check layout, reading order, source regions, and export behavior. The engine is available under the [MIT License](LICENSE). The optional equation image model comes from [RapidLaTeXOCR](https://github.com/RapidAI/RapidLaTeXOCR).
