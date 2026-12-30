<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ioom-pdf-logo-dark.png">
    <img src="docs/images/ioom-pdf-logo.png" width="144" height="144" alt="Ioom PDF logo, a black bear holding papers beside a small black cube">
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
  Parse digital and scanned papers into structured JSON or Markdown.<br>
  <a href="https://github.com/Paper-Ioom/ioom-pdf/tree/v4.0">v4.0</a> · <a href="#quick-start">Quick start</a> · <a href="#benchmarks">Benchmarks</a> · <a href="#swift-integration">Swift integration</a>
</p>

- **Native Swift core.** On supported pages, Core Graphics reads horizontal text, font metrics and image placements in one pass. This includes mixed fonts, mapped Greek symbols and small page-number overlays. If the encoding or layout is ambiguous, PDFKit reads the whole page. Vision runs locally on scans and can read titles from repeated bitmap charts.
- **Paper structure.** Recover titles, authors, affiliations, abstracts, funding, sections, figures, tables, equations, pseudocode, and linked footnotes where the source supports them.
- **Paper metadata.** Link authors to their printed addresses across columns and pages. Inspect article DOI and venue evidence, grant IDs, references and citation targets in JSON. [See the paper regression tests](#paper-regression).
- **Source fidelity.** Export editable table cells and preserve detected spans, bold, and underlines. Show figure previews as SVG where supported, or request exact PDF crops.
- **New in v4.0.** [Recover sparse tables, grouped headers, appendix equations and pseudocode](docs/english-paper-regression.md). Extract wide figures and follow citations from figure captions.
- **Linked references.** [Follow references in both directions](docs/scholarly-regression.md#read-references-in-a-client), including grouped citations and individual numbers in a multi-equation display. Export Markdown return links with `--backlinks`.
- **Optional LaTeX.** Recognize inline, display and table-cell math locally. Recover [nested fractions, matrices and scripts](docs/scholarly-regression.md#complex-formulas-in-v03-dev) and [multi-line derivations](docs/scholarly-regression.md#expanded-formula-checks-in-v03-dev). Uncertain display formulas retain their source regions.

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

Requires macOS 13 or later and Swift 5.9 or later. Use the CLI and the optional Python worker from the same release.

```sh
git clone --branch v4.0 https://github.com/Paper-Ioom/ioom-pdf.git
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

For image-only pages the CLI tries Vision first, then the local Tesseract executable at `/opt/homebrew/bin/tesseract` or `/usr/local/bin/tesseract`. Use `--no-ocr` to disable recognition. To request full-page Chinese, pass `--ocr-language zh-Hans` or `--ocr-language zh-Hant`. For mixed documents add `--ocr-language en-US`. The Tesseract fallback looks for `chi_sim.traineddata`, `chi_tra.traineddata` and `eng.traineddata` respectively in the installation's shared data folder or the directory specified by `TESSDATA_PREFIX`. It never downloads models.

In default mode the English fallback also checks printed Chinese table cells against local macOS fonts. This narrow recovery can work without Chinese training data. It does not recognize full paragraphs or handwriting. An explicit Chinese request with missing language data reports incomplete OCR in `ocrErrors`, even if some table labels are recovered. An explicit English-only request skips this step.

For English OCR the CLI can reuse the matching Homebrew Tesseract 5 library across regions and pages, including on single-page PDFs. Use `--isolate-ocr` for a fresh process per read. Chinese models, custom executables and `TESSDATA_PREFIX` overrides keep the process path. Swift callers can set `ParseOptions.tesseractFallback` to a trusted executable URL and opt into in-process recognition with `ParseOptions.reuseTesseract = true`.

The scanner uses aligned equation numbers, isolated margin labels and ink geometry to locate displays. Uncertain results retain the source region in JSON and the image in Markdown. See the [scan and layout regression checks](docs/scholarly-regression.md#scanned-and-outlined-equations).

Markdown assets are saved next to the file in a directory such as `paper-assets/`. The default figure path keeps supported vectors in SVG and source image resolution where it can reuse embedded images. For complex drawing operations, automatic PNG previews account for the embedded image density, clipping and transforms. A page dominated by a scan can still be exported when OCR is disabled or returns no text. Use `--figure-format pdf` for a PDF crop or `--figure-format png --dpi 300` for a fixed PNG target. PNG rendering is bounded to about 12 megapixels and 8192 pixels per side. LaTeX setup requires Python 3.11 or later and downloads model weights. Recognition runs locally after setup.

On the development branch, setup also prepares a verified CPU decoder cache (about 49 MiB). Existing installations can run `.build/math-ocr/venv/bin/python tools/prepare_formula_decoder.py` once, offline. The worker keeps using the original model if the cache is missing, stale or incompatible. See the [decoder measurements and scan checks](docs/decoder-optimization.md).

| Option | Effect |
| --- | --- |
| `--format json\|markdown` | Pick an output format. A `.md` or `.markdown` path selects Markdown automatically. |
| `--jobs N` | Set the maximum number of concurrent page readers. Automatic mode uses up to six readers and limits full-page OCR to four pages at a time, or two above 216 dpi. |
| `--pdfkit-text` | Use PDFKit for all text layers. In Swift, set `ParseOptions(useDirectText: false)`. Use this mode to reproduce PDFKit's exact floating-point coordinates. |
| `--no-ocr` / `--ocr-language TAG` | Disable both page and chart OCR or add a recognition language such as `en-US` or `zh-Hans`. |
| `--isolate-ocr` | Keep the optional Tesseract fallback in separate processes. Vision remains the first choice. |
| `--ocr-dpi N` | Request 144–600 dpi for full-page recognition, default 216. In Swift, set `ParseOptions.ocrDPI`. The renderer applies the same pixel bounds as for PNG. |
| `--dpi N` | Set the Markdown PNG target, 72–600 dpi, default 216. Automatic figure and scan previews may use a higher density. |
| `--text-only` | Skip visual block detection. |
| `--figure-format auto\|pdf\|png` | Select Markdown assets for figures and full-page scan previews. |
| `--backlinks` | Include a return link to each mention in Markdown, including grouped citations. |
| `--overwrite` | Replace an existing output file. |

See `ioom-pdf --help` for all options.

## Architecture

![Ioom PDF architecture with Swift and CLI entry points, a native document engine, and JSON and Markdown output](docs/images/architecture.png)

The CLI and macOS apps use the same Swift library. `PaperDocument` exposes per-page blocks, the assembled article, and drawing methods for the corresponding source regions. A caller can keep the parsed model and render a figure or highlight a paragraph on demand.

## Parsing workflow

![Parsing flow from PDF metadata and native text or Vision OCR to classified blocks, reading order, article assembly, and export](docs/images/parsing-workflow.png)

The engine samples page margins for recurring headers and footers, then reuses those lines during layout analysis. Within each vertical band it identifies columns, joins wrapped headings and orders the text. Table detection starts with captions, then checks grid lines and aligned cells for tables without captions. For scanned tables, the engine combines grid lines, shaded headers and repeated numeric alignment. It checks local separators for merged cells, looks for repeated worksheet headings and isolates result tables from neighboring text columns. It corrects slight skew on confirmed grids and keeps the original crop for review. [Table and image verification](docs/visual-optimization.md) · [Complex tables and OCR costs](docs/complex-table-optimization.md) · [Scanned forms, paper results and multi-page benchmarks](docs/scan-table-regression.md) · [Sparse tables, panel grids and numeric accuracy](docs/scan-numeric-optimization.md) · [Scan memory, OCR latency and independent validation](docs/scan-cost-and-holdout.md) · [Scanned table layouts, new documents and resolution sensitivity](docs/scan-table-generalization.md) · [Table localization, held-out layouts and paired checks](docs/scan-table-localization.md) · [Wrapped rows, table boundaries and blind validation](docs/scan-record-inference.md) · [Row spans, targeted OCR and non-TeX validation](docs/scan-logical-rows.md) · [Table boundaries, grouped headers and Chinese holdouts](docs/scan-open-tables.md) · [Printed Chinese table OCR and independent checks](docs/scan-chinese-ocr.md)

Assembly rejoins split paragraphs and resolves footnote and object references when their targets can be identified.

## Benchmarks

The [English paper regression](docs/english-paper-regression.md) covers grouped and sparse tables, appendix equations, pseudocode, figure crops and caption citations. It includes a repeatable checker and lists missed layouts separately.

### Formula regression in v0.3.9

On 52 image-only typeset PDFs, 346 of 348 numbered formula instances matched the reference MathML structure. Two low-resolution examples kept their source previews. On six full pages from three papers, 11 selected numbered formulas and one unnumbered inequality matched at both 216 and 288 dpi. These are development fixtures with repeated expressions. [Methods, limitations and timing](docs/scan-page-validation.md)

The paper, layout and parser comparisons below record the earlier v0.2 benchmarks.

### Paper regression

All **154 inputs across 3,096 pages** exported to JSON and Markdown. The JSON files matched byte for byte with `--jobs 1` and `--jobs 4`. The five rounds include 26 controlled variants. We used these samples to develop the parser, so the results measure regression coverage on familiar layouts.

| Round | Focus | PDFs | Pages | Ordered bylines | Author–affiliation links |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 | Scans, covers and duplicates | 20 | 320 | 14/14 | — |
| 2 | Multilingual metadata and grants | 15 | 163 | 13/13 | — |
| 3 | Long and multi-page bylines | 29 | 470 | 26/26 | — |
| 4 | Affiliation tables and page breaks | 41 | 988 | 41/41 | 3,576/3,578 |
| 5 | Mixed layouts and unmarked affiliations | 49 | 1,155 | 49/49 | 3,446/3,446 |

A byline counts only when the entire normalized list matches in order. A link counts one person paired with one address. Denominators cover labeled items only. A dash means the field was unscored. Round 4 had two address spelling mismatches and 38 of 41 titles matched. In round 5, all 3,043 names and 881 affiliation entries matched, with seven people left unlinked for lack of evidence. [Scoring and limitations](docs/benchmark.md#paper-regression) · [Results per input](docs/benchmarks/v0.2-papers.csv)

### ODL-Bench

Two passes of v0.2 produced byte-identical Markdown for **200 of 200 PDFs**. Overall scores were close to v0.1.9. The pages also informed parser development.

| Parser | Overall | Reading order (NID) | Tables (TEDS) | Headings (MHS) |
| --- | ---: | ---: | ---: | ---: |
| **Ioom PDF v0.2** | 0.8792 | 0.8908 | 0.7799 | 0.8770 |
| Ioom PDF v0.1.9 | 0.8791 | 0.8907 | 0.7799 | 0.8768 |
| OpenDataLoader PDF 2.2.1 | 0.8312 | 0.9023 | 0.4887 | 0.7395 |
| OpenDataLoader PDF 2.2.1 Hybrid | 0.9066 | 0.9337 | 0.9276 | 0.8208 |

Higher scores are better. The same [ODL-Bench evaluator](https://github.com/opendataloader-project/opendataloader-bench/tree/7af1d8f4d0c09f51ea1a5c6ba5f66e993286d109) scored Ioom's local exports and the published OpenDataLoader predictions. Reading order covers 200 pages, tables 42 and headings 107. The overall score averages the applicable metrics on each page, then averages across pages.

On an Apple M2 Pro with 16 GB RAM, the two sequential runs took **78.56 s** and **24.81 s**. Median time per PDF was 127 ms and 109 ms, respectively. One scanned page took 51.02 s on the first pass and 0.63 s on the second. Both timings are included. [Per-page results](docs/benchmarks/v0.2-odl.csv) · [Scoring and test setup](docs/benchmark.md#odl-bench-corpus)

### Paper exports on Apple Silicon

The table shows local JSON exports on the same Mac. Each run starts a fresh process and includes parsing and writing the file. Times are medians after one warm-up. Peak RSS is the highest observed for the CLI process. Separate LaTeX worker and system OCR service memory are excluded.

| Paper | Pages | Runs | Time | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| FedBAT | 22 | 11 | 0.275 s | 102.1 MiB |
| FedBAT with LaTeX | 22 | 5 | 1.151 s | 102.8 MiB |
| Nash, image-only scan | 2 | 11 | 1.038 s | 118.3 MiB |
| PLOS, *Effective Statistical Practice* | 8 | 5 | 0.129 s | 39.7 MiB |
| Mask R-CNN | 9 | 7 | 0.282 s | 74.7 MiB |
| Attention Is All You Need | 11 | 7 | 0.144 s | 51.2 MiB |
| BERT | 16 | 9 | 0.191 s | 67.7 MiB |

Across 12 PDFs (117 pages), automatic and single-reader parsing produced byte-identical JSON. FedBAT's LaTeX export contained 420 inline and 82 display formulas. These counts describe coverage. We did not grade the transcriptions. [Test details and raw runs](docs/benchmark.md#paper-exports)

### LiteParse comparison

In a separate three-run comparison, both tools exported JSON from the same PDFs. The scan here is a two-page PLOS rasterization at 180 DPI. Timings vary between runs and the parsers expose different JSON fields.

| Parser | FedBAT time | Peak RSS | PLOS scan time | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Ioom PDF v0.2 | 0.27 s | 100.2 MiB | 1.04 s | 128.2 MiB |
| [LiteParse](https://github.com/run-llama/liteparse) 2.23.3 | 0.25 s | 100.8 MiB | 1.14 s | 185.2 MiB |

| Parser | Reading order pairs | FedBAT Table 1 cells | Scan character error ↓ |
| --- | ---: | ---: | ---: |
| Ioom PDF v0.2 | 45/45 | 12/12 | 0.05% |
| LiteParse 2.23.3 | 34/45 | — | 0.00% |

These spot checks cover ten reading anchors, twelve numeric cells and 1,987 normalized characters. LiteParse's tested output omitted typed table cells, so that check is unavailable. [Methods, raw runs and earlier PyMuPDF4LLM and Docling comparisons](docs/benchmark.md#local-parser-comparison)

## Swift integration

Add the repository as a Swift package in Xcode and link your app to the `IoomPDF` product. To pin the release in Package.swift, use `.package(url: "https://github.com/Paper-Ioom/ioom-pdf.git", revision: "v4.0")`.

```swift
import Foundation
import IoomPDF

let document = try PaperDocument(url: URL(fileURLWithPath: "/path/to/paper.pdf"))
let article = try document.parseArticle()
let json = try JSONEncoder().encode(article)
```

Call `parsePage(at:)` for a single page. Use a block's `region.pageIndex` and `region.bounds` with `pdfRegion(page:bounds:)` for a PDF crop or `drawRegion(page:bounds:in:to:)` for a Core Graphics context. Call methods on each `PaperDocument` instance serially. `ParseOptions.maxConcurrentPages` controls concurrency inside a whole-article parse.

To open a saved article in a reader, decode the CLI export directly. This does not open the source PDF or run extraction again.

```swift
let data = try Data(contentsOf: URL(fileURLWithPath: "/path/to/paper.json"))
let article = try JSONDecoder().decode(PaperArticle.self, from: data)
let title = article.frontMatter?.title?.text ?? article.pdfMetadata?.title
```

The decoder reads article schema version 1. It checks the version, page count, page order and page sizes. Unknown object keys are ignored on decode. Keep the original bytes if you need to retain future fields. Consumers should check references and UTF-16 ranges against the source string before using them. Treat `sourceFileName` as a display name. The JSON contains source rectangles, so displaying a crop requires a separately supplied PDF.

## JSON structure

| Field | Contents |
| --- | --- |
| `pdfMetadata`, `frontMatter` | Embedded PDF metadata and detected article metadata such as author names, affiliations, DOI, abstract, and keywords. |
| `information` | Publication facts, bibliography entries and citations, disclosures, research resources, and grants with source evidence. |
| `referenceGraph` | Optional [bidirectional references](docs/scholarly-regression.md) from prose to equations, figures, tables, algorithms and bibliography entries, plus citations from figure captions to bibliography entries. |
| `sections` | Ordered headings and blocks with source regions. Visual blocks can include captions, table cells, or structured algorithm lines. |
| `funding`, `publicationSidebar` | Funding statements, award identifiers, and publication sidebar text. |
| `footnotes`, `footnoteLinks`, `margins` | Footnote definitions and backlinks, headers, footers, and page numbers. |
| `pages`, `ocrErrors` | Page dimensions, OCR status, reading bands, gutter positions, and per-page OCR errors. |
| `formulas` | Optional LaTeX with display equation numbers, source positions and UTF-16 ranges for inline and [table cell formulas](docs/kfed-regression.md#schema-1-table-math). |

In a structured table, each cell's `columnSpan` gives its width. The optional `rowSpan` is omitted for ordinary cells. A value of two or more starts a vertical merge. A zero marks an empty continuation below it. Skip continuations when rendering HTML and keep their positions when indexing `tableRows`. The flattened rows remain rectangular.

When a scanned table contains multiple grids under a single caption, check `block.tablePanels` first. Each panel has a `label`, `caption`, `captionBounds`, `bounds` and an independent `table`. The parent retains its caption and full source region. It omits `table` and `tableRows` because the panels can have different column counts. This optional field uses the same schema version and page coordinates as ordinary tables.

For a display equation, use `sections[].blocks[].block.equationBodyBounds` to select the expression when a detached number can be separated. Fall back to `region.bounds` when this optional field is absent. Use the complete region for source previews and backlinks. Both rectangles use the upright page coordinate system. See the [v0.3 formula evaluation and performance notes](docs/equation-optimization.md).

The [scan recognition comparison](docs/formula-ocr-comparison.md) covers the local checks for Latin v versus Greek ν, repeated equation numbers, and multi-font tests. The [full-page scan checks](docs/scan-page-validation.md) include isolated equation numbers, adjacent derivations, math alphabets, and an unnumbered inequality at two resolutions. A display with an empty `formulas` array retains its PDF source for review.

`frontMatter.byline.regions` records the printed byline across pages in reading order. For a collaboration, `frontMatter.authors` can include a team name followed by individuals in order of first appearance. Where the paper groups contributors by role, each person's optional `contributionGroups` lists the printed headings. Consult these groups to distinguish paper authors from project contributors. Markdown displays one combined list.

Each author's optional `affiliationIndices` contains zero-based positions in `frontMatter.affiliations`. For example, `[0, 2]` links the person to the first and third entries. `affiliationMarkers` preserves printed labels, including labels whose addresses are missing or ambiguous. The two arrays can differ in length. A group of names above a shared address may have indices without printed labels. A missing index leaves the relationship unresolved. Each address's `name.regions` records the source lines, which may span pages or repeat for different groups.

The parser checks author and address rows before paragraph reflow. Numbered tables can continue across pages, including below body text when consecutive labels confirm the continuation. For unnumbered signatures, aligned columns, recurring address groups, and a single shared institution can establish links. A symbol counts as an affiliation only if a printed legend supports it. Repeated links to one address appear once in `affiliationIndices`. For group bylines, a matching team heading and a dense numbered roster can establish a deferred list of authors.

The information pass runs locally. It groups compatible DOI and grant records and retains each printed occurrence. Conflicting DOI entries remain separate. Bibliography entries keep their original labels and source regions. Publication facts can come from a visible region, PDF Info, or embedded XMP. Differing values remain visible as separate facts.

Optional fields appear when the engine has evidence for them. Page and block indices are zero-based. Bounds use PDF points from the top-left corner of the upright visible page. A rectangle is encoded as `[[x, y], [width, height]]`.

Each entry in `pages[].readingBands` covers a vertical region of the page. A single-column band omits `gutter`. A two-column band gives the x coordinate of the divider in `gutter`. Bands with three or four columns also include `gutters`, an array of all divider positions from left to right. Its first value matches `gutter`.

## Tests and license

Run `swift test` to check layout, reading order, source regions, and export behavior. The engine is available under the [MIT License](LICENSE). The optional equation image model comes from [RapidLaTeXOCR](https://github.com/RapidAI/RapidLaTeXOCR).
