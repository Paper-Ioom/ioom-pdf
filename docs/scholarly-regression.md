# Scholarly formulas and bidirectional references

## Read references in a client

The optional `PaperArticle.referenceGraph` is part of schema 1 and is independent of LaTeX recognition. Old JSON can omit it. A new parse can also omit it when no targets were identified. Keep the original block text for range lookups. Bibliography mentions can originate in a paragraph or a figure caption.

- Each entry in `mentions` identifies `sections[sectionIndex].blocks[blockIndex].block.text`. Its `range` is a pair of UTF-16 offsets `[start, length]`. A single mention can point to several target IDs in reading order.
- Each entry in `targets` has an ID, kind, section and block, PDF regions and an array of zero-based indices into `mentions` called `backlinks`. Use the ID as an opaque key within this article export. For an equation, `equationIndex` indexes the block's `equationNumbers`. Several targets may share one display block. A PDF crop remains addressable when no LaTeX was recovered.
- Use the graph for grouped and multi-tag references. A legacy block has at most one identifier. Footnotes keep their existing links. In Markdown, pass `--backlinks` or set `MarkdownOptions.backlinks = true` to add mention anchors, links to additional targets and return links. The renderer must support HTML anchors.

```swift
if let graph = article.referenceGraph {
    let links = graph.references(fromSection: sectionIndex, block: blockIndex)
    for link in links {
        guard let range = Range(link.range, in: paragraphText) else { continue }
        for id in link.targets {
            guard let target = graph.targets.first(where: { $0.id == id }) else { continue }
            let sources = graph.references(to: id)
            print(paragraphText[range], target.kind, target.regions, sources.count)
        }
    }
}
```

Here `paragraphText` is the original text from the specified section and block. Validate indices before using externally supplied JSON. Source and target positions are specific to an export. Repeated labels within one article and ambiguous author-year matches can remain unlinked. Number ranges require every intermediate target.

## Reproduce the six-paper check

Use the following file names in one local input directory. The PDFs and the generated reports are excluded from the repository. SHA-256 identifies the exact revisions used for the transcriptions.

| File | Paper | SHA-256 |
| --- | --- | --- |
| kfed.pdf | [One-Shot Federated Clustering](kfed-regression.md) | `531cf6bef0543e4613dd295d4391e37f5c4451f57c425907394bbe062961de48` |
| adam.pdf | Adam | `eab9c73ae2ceda884b94830bda99312254bac4806f6c9f045cbab90721ecda31` |
| attention.pdf | Attention Is All You Need | `d87d482d5ae7960e2e43d7dd6d21377e60e73e8fce1bf2a01aff7aca8a08c537` |
| li24ca.pdf | FedBAT | `a6faaa9f7ed5f9fea4f33e304b636fb71fad059e49f5b1b002936659b7dca662` |
| bert.pdf | BERT | `987545ffb087f1ece898142c403a516baeabeb70ce19089397fac6f7db12c3d4` |
| mask-rcnn.pdf | Mask R-CNN | `bce24de6a1084ca80629e940d86a88187537ef18d6fd90df78dffba7b9dc9cc7` |

Run from the repository root on macOS after installing the worker with `python3 tools/install_formula_ocr.py`. Set `input` to the directory containing these six PDFs.

```sh
set -e
swift test
.build/math-ocr/venv/bin/python tools/test_formula_ocr.py
swift build
cli="$(swift build --show-bin-path)/ioom-pdf"
work=$(mktemp -d)
mkdir "$work/jobs4"
for name in adam attention bert kfed li24ca mask-rcnn; do
    pdf="$input/$name.pdf"
    shasum -a 256 "$pdf"
    "$cli" "$pdf" --latex --math-ocr-root "$PWD" --jobs 1 -o "$work/$name.json"
    "$cli" "$pdf" --latex --math-ocr-root "$PWD" --jobs 4 -o "$work/jobs4/$name.json"
    cmp "$work/$name.json" "$work/jobs4/$name.json"
    "$cli" "$pdf" --latex --math-ocr-root "$PWD" --backlinks -o "$work/$name.md"
done
python3 tools/check_scholarly.py "$work" --markdown
```

Use `--math-only` for prior JSON exports that lack the graph. The checker compares ordered TeX tokens for selected displays and looks for selected inline expressions on specific pages. It also runs the original k-FED layout and table checks. Counts exclude its additional inline and table assertions.

| Reviewed expressions | Before | After |
| --- | ---: | ---: |
| Display | 31/44 | 44/44 |
| Inline | 15/24 | 24/24 |

The original six exports contained 474 mentions and 517 links. Of those links, 39 pointed to equations, 40 to figures, 42 to tables, 16 to algorithms and 380 to bibliography entries. The checker validates source ranges, both directions of every link, Markdown anchors and selected target identities. See the [English paper regression](english-paper-regression.md) for results including figure captions.

These papers informed development. The checks cover selected transcriptions and structural integrity. They cannot establish mathematical equivalence, precision or recall on unseen documents.

## Complex formulas in v0.3-dev

The local worker uses PDF glyphs, font-specific symbol slots and line geometry. It separates overlines from fraction rules and groups the limits of a sum with its denominator. It reconstructs split TX and Computer Modern delimiters before interpreting regular parenthesized and bracketed matrices. Ambiguous TX symbol slots and incomplete delimiter runs keep the original display region for fallback. This change keeps schema 1.

The test source in `Tests/Fixtures/ComplexMath.tex` covers eight numbered displays. Compile the same document with Computer Modern and TX to exercise two different encodings. The checker compares the ordered TeX tokens with manually specified expressions, verifies equation numbers and PDF regions and checks links in both directions. It rejects missing formulas, image fallbacks and unexpected extra displays.

The following commands require the local formula worker and a TeX installation with `pdflatex`, `amsmath` and `txfonts`. TeX is only used to generate these test PDFs.

```sh
set -e
swift build
cli="$(swift build --show-bin-path)/ioom-pdf"
work=$(mktemp -d)
for family in cm tx; do
    extra=""
    if [ "$family" = tx ]; then extra='\def\TX{1}'; fi
    pdflatex -no-shell-escape -interaction=nonstopmode -halt-on-error \
        -output-directory="$work" -jobname="$family" "$extra\input{Tests/Fixtures/ComplexMath.tex}"
    "$cli" "$work/$family.pdf" --latex --math-ocr-root "$PWD" -o "$work/$family.json"
    "$cli" "$work/$family.pdf" --latex --math-ocr-root "$PWD" --backlinks -o "$work/$family.md"
done
python3 tools/check_complex_math.py "$work" --markdown
```

An additional test checks all 14 numbered equations in *Multimodal-guided Local Feature Selection for Few-shot Learning* (DOI `10.13328/j.cnki.jos.006771`). Use a local copy of the original PDF with SHA-256 `459781f926272f9a7a1a944a524982d5cdc1efff655778729997b88e89fcd696`. Set `paper` to its path and reuse the directory above.

```sh
"$cli" "$paper" --latex --math-ocr-root "$PWD" -o "$work/software.json"
"$cli" "$paper" --latex --math-ocr-root "$PWD" --backlinks -o "$work/software.md"
python3 tools/check_complex_math.py "$work" --with-paper --markdown
```

| Input | Previous worker, exact matches | Updated worker, exact matches | Source fallbacks before → after |
| --- | ---: | ---: | ---: |
| Computer Modern test | 3/8 | 8/8 | 0 → 0 |
| TX test | 0/8 | 8/8 | 3 → 0 |
| JOS paper | 0/14 | 14/14 | 3 → 0 |

The previous worker was the local build immediately before the complex formula changes. A mismatch includes a lost bold vector, a missing calligraphic letter or an altered nesting level. Eleven JOS equations already had LaTeX. The three missing ones were (5), (8) and (11). For (5) and (11) the exclusions must stay in the summation index inside the denominator. For (8) both norm indices stay inside their fractions and the transpose applies to the entire first parenthesized term.

These are development tests. The two synthetic runs share the same eight expressions. The matrix recognizer requires aligned columns and regular baselines. Scans without glyph geometry still depend on the image recognizer. Only selected inline formulas have been manually checked.

## Expanded formula checks in v0.3-dev

The worker reads page-specific TeX font encodings and measures the vertical text transform when the PDF declares a one-unit font. It recovers limits, primes, slanted fractions in subscripts, cases, products and binomials. For grouped derivations it uses the printed labels to split the rows and keeps unnumbered continuations. The parser also distinguishes a stretched delimiter from the surrounding prose and recognizes pseudocode with a caption below the instructions. The output still uses schema 1.

The baseline here is the development build immediately before this expansion. Each exact match requires the printed number and PDF page, or a page and vertical position for an unnumbered display. The comparison ignores whitespace between TeX tokens. A missing expression or an empty source fallback is a miss. Distinct printed labels such as (6a) and (6b) count separately.

| Input | Before | After |
| --- | ---: | ---: |
| 10pt two-column, Computer Modern | 4/12 | 12/12 |
| Same two-column source, TX | 3/12 | 12/12 |
| 12pt single-column verification | 5/8 | 8/8 |
| Client selection, numbered displays | 1/14 | 14/14 |
| Shuffle model, numbered displays | 3/11 | 11/11 |
| Federated analytics, numbered displays | 3/12 | 12/12 |
| Three additional unnumbered displays | 0/3 | 3/3 |
| Twelve inline expressions in those papers | 6/12 | 12/12 |

The federated analytics paper scored 5/12 on the first run after tuning on the other two papers. The subsequent 12/12 includes fixes prompted by that paper. The single-column verification set scored 8/8 on its first run after the two-column changes. These are regression checks. The two fonts share the same twelve expressions, and the real papers have many additional unscored inline and unnumbered formulas. Scans and unseen fonts may require the image recognizer.

### Reproduce the expanded checks

The following commands run from the repository root with the same local worker and TeX packages as above. They generate the fixture PDFs locally.

```sh
set -e
swift build -c release
cli="$(swift build -c release --show-bin-path)/ioom-pdf"
work=$(mktemp -d)
mkdir -p "$work/jobs4"

export_math() {
    "$cli" "$1" --latex --math-ocr-root "$PWD" --jobs 1 -o "$work/$2.json"
    "$cli" "$1" --latex --math-ocr-root "$PWD" --jobs 4 -o "$work/jobs4/$2.json"
    cmp "$work/$2.json" "$work/jobs4/$2.json"
    "$cli" "$1" --latex --backlinks --math-ocr-root "$PWD" -o "$work/$2.md"
}

for family in ext-cm ext-tx verify; do
    source_tex=ExtendedMath
    extra=""
    if [ "$family" = ext-tx ]; then extra='\def\TX{1}'; fi
    if [ "$family" = verify ]; then source_tex=VerificationMath; fi
    pdflatex -no-shell-escape -interaction=nonstopmode -halt-on-error \
        -output-directory="$work" -jobname="$family" "$extra\input{Tests/Fixtures/$source_tex.tex}"
    export_math "$work/$family.pdf" "$family"
done
python3 tools/check_extended_math.py "$work" --markdown
```

The three optional paper inputs use the following exact revisions. Supply local copies in the directory named by `input`. The repository contains no copies of these PDFs.

| Local file | Paper | SHA-256 |
| --- | --- | --- |
| selection.pdf | Federated Learning With Client Selection and Gradient Compression in Heterogeneous Edge Systems | `cf9639f68556ca5d1e2e45dc1c227f718b05e6f4877ab9f770b8820e3d16dea9` |
| shuffle.pdf | Bayesian Advantage of Re-Identification Attack in the Shuffle Model | `18e2ea08a8026030eb1a52a17f6d57920b39c2ea1bdaa7dab1db23e52db1e7c3` |
| publi.pdf | Optimizing Differential Privacy in Federated Analytics under Known Input Distributions | `5b9bda07512d0568f1f90596a8f419063c123eba953b0a60aa0bcd2b462290ab` |

```sh
for name in selection shuffle publi; do
    export_math "$input/$name.pdf" "$name"
done
python3 tools/check_extended_math.py "$work" --with-papers --markdown
```

For a client-side syntax check, set `renderer` to the path of the local KaTeX bundle used by the reader. The script counts display crops without LaTeX separately. Rendering cannot verify that a symbol, limit or line boundary matches the source.

```sh
node tools/check_math_render.cjs "$renderer" "$work"/*.json
```

### Combined regression run, 2026-12-26

The release build processed ten papers and five generated PDFs, totaling 150 pages. All 146 selected displays and 36 selected inline expressions matched their expected tokens. The renderer accepted 317 display, 3,084 inline and 295 table-cell expressions, with zero empty display groups. The graph checks covered 941 mentions and 1,006 links, including the Markdown return anchors. JSON exports from one and four workers were byte-identical for all 15 files.

The Swift suite passed 164 tests and the worker suite passed 31. A separate comparison of 200 OpenDataLoader corpus PDFs with OCR disabled found no JSON changes from the pre-expansion build. That comparison covers layout stability only. The counts above do not measure missed equations outside the transcribed set.

## Scanned and outlined equations

### Image-only regression, 2026-12-26

This section records the first scanned-equation pass. See the [first letter-pair baseline](equation-optimization.md) and the [multi-font follow-up](formula-ocr-comparison.md) for the later checks and reproduction commands.

The release build used the existing local image model. Vision could not allocate its image surface in this environment. The CLI used Tesseract 5.5.3 with English data for page text and number positions. This fallback is available with `--latex` when Vision throws and the language list is empty or English-only. Library clients opt in via `ParseOptions.tesseractFallback`. Page images used by the fallback are written to a private temporary directory and deleted on return. No OCR service is involved.

The fixtures contain 28 distinct expressions. Render the three Computer Modern fixtures at 150 and 300 dpi and repeat the first two fixtures in TX. These ten PDFs are generated from clean typeset pages. They do not cover skew, handwriting, noisy photocopies, or single unnumbered displays. Some fixes used these examples during development.

| Set | Numbered instances located | Matching math structure | Source previews | Incorrect LaTeX |
| --- | ---: | ---: | ---: | ---: |
| Computer Modern | 56/56 | 56/56 | 0 | 0 |
| TX | 40/40 | 38/40 | 2 | 0 |

Before adding the fallback, page OCR failed on all six Computer Modern scans here. TX initially matched 31/40 after the first Computer Modern fixes. Both remaining previews are equation (11) of `ExtendedMath.tex`. The decoder disagreed between Latin v and Greek nu at different scales. In JSON the display has a region and an empty formulas array. Markdown embeds the source image and retains the equation anchor.

The checker verifies that generated PDFs lack a text layer. It requires one numbered display per reference in reading order. It compares KaTeX MathML trees with the reference expressions, ignoring spacing, styling and redundant grouping while retaining ordered operands, script arguments, rows and columns. This measures structural agreement and does not test algebraic equivalence. Strict mode fails on a missing tag, extra display, preview, rendering error or mismatch. The optional `--allow-source` flag still reports every preview separately and rejects missed tags and incorrect output.

Run from the repository root after installing the formula worker. Set `renderer` to the local KaTeX bundle used by the reader. The five source PDFs can also be reused from the preceding fixture runs.

```sh
set -e
swift build -c release
cli="$(swift build -c release --show-bin-path)/ioom-pdf"
py=.build/math-ocr/venv/bin/python
work=$(mktemp -d)
mkdir -p "$work/typeset" "$work/articles"
for name in cm tx ext-cm ext-tx verify; do
    case "$name" in
        cm|tx) source_tex=ComplexMath ;;
        ext-*) source_tex=ExtendedMath ;;
        verify) source_tex=VerificationMath ;;
    esac
    extra=""
    case "$name" in *tx) extra='\def\TX{1}' ;; esac
    pdflatex -no-shell-escape -interaction=nonstopmode -halt-on-error \
        -output-directory="$work/typeset" -jobname="$name" "$extra\input{Tests/Fixtures/$source_tex.tex}"
done
"$py" tools/check_scanned_math.py "$work/scans" --generate "$work/typeset" --include-tx
for src in "$work/scans"/*.pdf; do
    "$cli" "$src" --latex --math-ocr-root "$PWD" -o "$work/articles/$(basename "$src" .pdf).json"
done
"$py" tools/check_scanned_math.py "$work/articles" --katex "$renderer"
"$py" tools/check_scanned_math.py "$work/articles" --katex "$renderer" --include-tx --allow-source
node tools/check_math_render.cjs "$renderer" "$work/articles"/*.json
```

### Equation regions on OpenDataLoader

The 200 one-page documents include 23 pages with 58 annotated equations. The benchmark disables OCR and checks all pages, including pages without equations. Each annotated rectangle can match one exported block on the same page with intersection over union of at least 0.5. A single block covering two numbered lines can score at most one hit. The exported region includes equation numbers, which some annotations exclude. A low overlap still counts as a miss. These scores measure layout only.

| Build | Detected | Matched | Recall | Precision |
| --- | ---: | ---: | ---: | ---: |
| Before scan and outline work | 20 | 10 | 17.2% | 50.0% |
| Initial scan and outline support | 45 | 29 | 50.0% | 64.4% |
| Follow-up, complete regions | 58 | 38 | 65.5% | 65.5% |

The parser now detects some single-column formulas drawn entirely with filled PDF paths. It preserves the source when the path outlines do not provide reliable character identities. Legacy encodings and grouped displays still need work. This corpus was used for debugging.

Set `corpus` to a local checkout containing `ground-truth/reference.json` and `pdfs/`. Omit `--engine` to score existing JSON exports.

```sh
python3 tools/check_equation_regions.py "$corpus" "$work/regions" --engine "$cli" --verbose
python3 tools/check_equation_regions.py "$corpus" "$work/regions" --body
```

The separate `--body` measurement uses the optional expression rectangle when available and the original region otherwise. It matched 58 of 58 labels on the same development corpus. Neither measurement evaluates LaTeX. Add `--check-formulas` to the command with `--engine` to run the local formula worker on three pages and verify four transcriptions.

At the initial scan and outline checkpoint all 15 native-text JSON exports matched the preceding build byte for byte. The existing Markdown and strict rendering checks passed on the same set. The unit suites at that checkpoint passed 167 Swift tests and 36 Python tests.
