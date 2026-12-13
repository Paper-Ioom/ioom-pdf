# Ioom PDF benchmarks

The v0.2 measurements were collected on December 13, 2026 on an Apple M2 Pro with 12 CPU cores, 16 GB RAM and macOS 27.0.1. The CLI was built in release mode with Swift 6.4. Every timing includes process startup, parsing and file output. Setup, evaluation and downloads are outside the timed interval. RSS is reported in MiB (1,048,576 bytes).

[README results](../README.md#benchmarks) · [200 ODL pages](benchmarks/v0.2-odl.csv) · [67 paper and comparison runs](benchmarks/v0.2-runs.csv)

## Paper regression

The [input log](benchmarks/v0.2-papers.csv) lists the SHA-256 of each input, page count, OCR use, export status and scored fields. Each run used the same parser build. For each file we verified the input hash against the earlier round, ran JSON with `--jobs 1` and `--jobs 4` and checked for byte equality. Markdown used `--jobs 4 --figure-format pdf --dpi 108`. Scans used the recorded OCR language settings. All 154 files produced all three exports, with no reported OCR errors on 16 OCR pages. The separate 12-paper series below overlaps this corpus.

| Round | Focus | PDFs | Pages | Ordered bylines | Author–affiliation links |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 | Scans, covers and duplicates | 20 | 320 | 14/14 | — |
| 2 | Multilingual metadata and grants | 15 | 163 | 13/13 | — |
| 3 | Long and multi-page bylines | 29 | 470 | 26/26 | — |
| 4 | Affiliation tables and page breaks | 41 | 988 | 41/41 | 3,576/3,578 |
| 5 | Mixed layouts and unmarked affiliations | 49 | 1,155 | 49/49 | 3,446/3,446 |

This is a development regression suite. The five rounds have 128 original inputs and 26 controlled variants such as rasterizations, a removed cover, duplicated pages and shifted page breaks. These variants share content with their originals. Input counts therefore cannot be interpreted as independent papers. A blank CSV field or a dash above denotes an unscored item. The sample PDFs and annotation files are outside this repository.

- **Rounds 1 and 2** checked metadata on 14 and 13 originals respectively. Titles and author lists matched on all 27 originals. Venue names matched 13/13 in each round. Round 1 recovered 8/8 labeled DOIs. Round 2 recovered 4/4 and left 9/9 DOI-free cases empty. We found 17/17 and 20/20 labeled grant IDs and 413/413 and 133/133 expected numbered reference labels. Label recovery does not establish whether every entry was segmented correctly. On the Numdam variant without its cover, the journal remained unset.
- **Round 3** matched 29/29 titles and 342/342 individual author occurrences across 26 ordered lists. The other three papers use contribution groups. Checks against the recorded group rosters recovered 134/134, 201/201 and 391/391 names. They are excluded from the individual-list denominator.
- **Round 4** included 29 originals and 12 controlled reflows. All 41 bylines matched in order (2,890 people). Three titles differed from the labels (`24-1540`, `joss-aff` and `plos-aff`). Two of 3,578 links failed strict address comparison because the same place name used a separate diacritic in one Euclid affiliation. We retained both mismatches.
- **Round 5** matched 3,043 people in 49 ordered lists, 881 printed addresses and 3,446 distinct author–address pairs. Four inputs had multi-page bylines, ten had multi-page affiliations, 25 lacked superscripts and 14 had complex markers. These sets overlap. All 697 people and 537 addresses listed after their respective first pages matched. All 362 people with multiple known affiliations had complete links. Seven others had no reliable assignment and were left unlinked.

**Scoring.** Each byline must match the full normalized name sequence. The checks use normalized letters and digits with case folding and recorded spelling or transliteration aliases where applicable. In rounds 4 and 5 we followed each author's `affiliationIndices` into the actual output addresses and compared the associated text to labeled entries. A printed marker alone cannot establish a match. Repeated references to the same address by the same author count once. One round 5 label repeated the same link three times, reducing 3,448 raw mentions to 3,446 unique pairs. No scores are extrapolated to unseen PDFs.

## ODL-Bench corpus

We used the [ODL-Bench snapshot at 7af1d8f](https://github.com/opendataloader-project/opendataloader-bench/tree/7af1d8f4d0c09f51ea1a5c6ba5f66e993286d109), which includes 200 single-page PDFs from [Upstage DP-Bench](https://huggingface.co/datasets/upstage/dp-bench) and reference Markdown. We inspected errors on this corpus and used them to tune layout, table and heading detection. The results describe the tested pages. An independent test set would be needed to measure generalization.

The [upstream evaluator](https://github.com/opendataloader-project/opendataloader-bench/blob/7af1d8f4d0c09f51ea1a5c6ba5f66e993286d109/src/evaluator.py) scored new v0.2 CLI exports, archived v0.1.9 exports and the two [published OpenDataLoader prediction sets](https://github.com/opendataloader-project/opendataloader-bench/tree/7af1d8f4d0c09f51ea1a5c6ba5f66e993286d109/prediction). All four runs had 200 predictions. Only Ioom's timings were measured here.

| Parser | Overall | NID | NID-S | TEDS | TEDS-S | MHS | MHS-S |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Ioom PDF v0.2** | 0.8792 | 0.8908 | 0.8819 | 0.7799 | 0.8431 | 0.8770 | 0.9458 |
| Ioom PDF v0.1.9 | 0.8791 | 0.8907 | 0.8816 | 0.7799 | 0.8431 | 0.8768 | 0.9458 |
| OpenDataLoader PDF 2.2.1 | 0.8312 | 0.9023 | 0.9049 | 0.4887 | 0.5128 | 0.7395 | 0.8252 |
| OpenDataLoader PDF 2.2.1 Hybrid | 0.9066 | 0.9337 | 0.9083 | 0.9276 | 0.9447 | 0.8208 | 0.8759 |

- **Reading order.** NID compares the normalized text sequence on 200 pages. NID-S excludes tables.
- **Tables.** TEDS compares table structure and cell text on 42 pages. TEDS-S checks structure alone.
- **Headings.** MHS compares heading hierarchy and content on 107 pages. MHS-S checks structure alone.
- **Overall.** Each page receives the mean of its applicable NID, TEDS and MHS scores. The overall result is the mean of the 200 page scores. The supplementary metrics ending in `-S` are excluded. Scores range from zero to one, with higher values indicating closer matches.

The [per-page CSV](benchmarks/v0.2-odl.csv) leaves inapplicable scores blank. Each pass used one warm-up on the first input, followed by all 200 PDFs in filename order with the default Markdown settings and a fresh CLI process per file. The second pass used the same binary after the paper tests. All 200 pairs of Markdown files matched byte for byte.

| Pass | Total | Median | p95 | Median peak RSS | Max peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| First | 78.56 s | 127 ms | 222 ms | 26.6 MiB | 146.7 MiB |
| Repeat | 24.81 s | 109 ms | 188 ms | 26.6 MiB | 146.4 MiB |

Vision ran on two pages. On the first pass, page `01030000000141` took 51.02 s. A process sample during the delay showed a wait inside Vision text recognition. The same page took 0.63 s on the repeat. Both totals include that page. RSS uses Darwin `wait4` and p95 uses nearest rank. [Previous v0.1.9 results](benchmarks/v0.1.9-odl.csv)

### Reproducing the scores

Build the CLI from this tag. With the pinned ODL-Bench checkout in `$ODL` and its Python dependencies installed, run these commands from the Ioom PDF repository. Use a fresh output directory for each engine.

```sh
predictions="$PWD/.build/odl-v0.2/prediction"
mkdir -p "$predictions/ioom-pdf/markdown"
for pdf in "$ODL"/pdfs/*.pdf; do
    name=$(basename "$pdf" .pdf)
    .build/release/ioom-pdf "$pdf" -o "$predictions/ioom-pdf/markdown/$name.md"
done
python3 "$ODL/src/evaluator.py" --ground-truth-dir "$ODL/ground-truth/markdown" \
    --prediction-root "$predictions" --engine ioom-pdf
```

Read `evaluation.json` in the engine directory. Keep the table markup, headings and whitespace as exported. The scoring command can also evaluate the published predictions by pointing it at a copy of the upstream `prediction` directory and selecting `opendataloader` or `opendataloader-hybrid`.

## Paper exports

The `papers` rows in the [run log](benchmarks/v0.2-runs.csv) cover 55 measured JSON exports. Each case ran once to warm caches and then 5–11 times in separate processes. The [README](../README.md#paper-exports-on-apple-silicon) reports median wall time and maximum CLI peak RSS from Darwin `wait4`. The separate OCR and LaTeX processes contribute to wall time. Their memory is excluded.

- **FedBAT.** Use the 22-page [publisher PDF](https://proceedings.mlr.press/v235/li24ca.html) with `--no-ocr`. For the separate formula case, add `--latex` after installing the local worker.
- **Other papers.** Use default JSON export for the two-page image-only Nash input, Kass et al.'s eight-page PLOS publication, Mask R-CNN, Attention Is All You Need and BERT. The input SHA-256 values are in the CSV.
- **Consistency.** Across 12 documents (117 pages), JSON exported with automatic concurrency matched `--jobs 1` byte for byte. All 12 Markdown exports succeeded. Repeated JSON runs for each of the seven timed configurations also matched byte for byte.
- **Formulas.** The FedBAT LaTeX result contained 420 inline and 82 display formulas. No transcription accuracy score was assigned.

## Local parser comparison

The `comparison` rows in the [run log](benchmarks/v0.2-runs.csv) are a separate comparison between the v0.2 CLI and LiteParse 2.23.3. The tools ran on the same machine with the inputs and configuration below, alternating order after one warm-up each. Each tool ran three measured times per input. The benchmark used macOS `/usr/bin/time -l`, which reports elapsed seconds to two decimal places.

| PDF | Parser | Wall time (s) | Peak RSS (MiB) |
| --- | --- | --- | --- |
| FedBAT | Ioom PDF v0.2 | 0.27 / 0.26 / 0.27 | 100.0 / 100.2 / 99.8 |
| FedBAT | LiteParse 2.23.3 | 0.25 / 0.25 / 0.25 | 100.8 / 99.1 / 97.9 |
| PLOS scan | Ioom PDF v0.2 | 1.04 / 1.05 / 1.01 | 127.6 / 124.8 / 128.2 |
| PLOS scan | LiteParse 2.23.3 | 1.14 / 1.20 / 1.14 | 182.1 / 185.2 / 183.4 |

FedBAT medians were 0.27 s for Ioom PDF and 0.25 s for LiteParse. On the scan they were 1.04 s and 1.14 s. The seven-case series above ran separately. The two JSON schemas contain different levels of detail. [Previous v0.1.9 comparison](benchmarks/v0.1.9-runs.csv)

The [quality checks](#quality-checks) gave Ioom 45/45 reading pairs and 12/12 numeric cells, with one edit in the OCR excerpt. LiteParse matched 34/45 pairs and made zero OCR edits. Its tested CLI output had no typed table cells for the selected table. A missing table score is shown as a dash.

Ioom used automatic concurrency with `--no-ocr` for FedBAT and Vision OCR for both scan pages. LiteParse used `lit parse --format json --extract-blocks --num-workers 4` with `--no-ocr` for FedBAT and Tesseract 5.5.3 for the scan. Both exported local JSON with LaTeX and image previews disabled.

### Comparison inputs

| Input | Source | Pages and construction |
| --- | --- | --- |
| FedBAT | [Li et al., ICML 2024, PMLR 235](https://proceedings.mlr.press/v235/li24ca.html) | All 22 pages of the publisher PDF `li24ca.pdf`, with the original text layer. |
| PLOS scan | [Grimm, Berger, and Mammola, PLOS Computational Biology, 2026](https://doi.org/10.1371/journal.pcbi.1014419) | The first two pages of the printable PDF, rasterized at 180 DPI in grayscale and placed as one image per original-size page. |

Generate the image-only input from the printable PLOS PDF with PyMuPDF 2.2.

```python
import pymupdf

with pymupdf.open("grimm.pdf") as original, pymupdf.open() as scan:
    for index in range(2):
        page = original[index]
        raster = page.get_pixmap(dpi=180, colorspace=pymupdf.csGRAY)
        scan.new_page(width=page.rect.width, height=page.rect.height).insert_image(
            page.rect, pixmap=raster
        )
    scan.save("plos-scan.pdf", deflate=True)
```

## Historical four-parser comparison

Measured on December 11, 2026 on an Apple M2 Pro with 12 CPU cores, 16 GB of RAM, and macOS 27.0.1. The Ioom executable was built in release mode from [v0.1](https://github.com/theorionaltas/ioom-pdf/tree/v0.1). The other tools used their native Apple Silicon packages with Python 3.13.0 or Node.js 26.7.0.

Run each tool once to warm the file and model caches, then run three more times with the tool order rotated. Launch a new process for every run and write JSON to disk. Measure wall time and maximum RSS with macOS `/usr/bin/time -l`. Setup and weight downloads happen before timing, while each process's initialization is included. Compare the median wall time and the highest measured RSS for each input.

All four runs use local processing. Native text extraction is used for FedBAT and OCR is enabled for both scan pages. LaTeX recognition and sidecar image export are disabled. JSON structure and output size vary by tool.

| Parser | Configuration |
| --- | --- |
| Ioom PDF v0.1 | Release executable with automatic page concurrency. `--no-ocr` for FedBAT and default Vision OCR for the scan. |
| LiteParse 2.23.3 | `lit parse --format json --extract-blocks --num-workers 4`. `--no-ocr` for FedBAT and `--ocr-backend tesseract` for the scan. [CLI reference](https://developers.llamaindex.ai/liteparse/cli-reference/) |
| PyMuPDF4LLM 2.2 | `pymupdf4llm.to_json` with PyMuPDF Layout 2.2. `use_ocr=False` for FedBAT. For the scan, set `use_ocr=True`, `force_ocr=True`, and `ocr_function=tesseract_api.exec_ocr`. [JSON API](https://pymupdf.readthedocs.io/en/latest/classes/document/conversion.html), [OCR plugins](https://pymupdf.readthedocs.io/en/latest/pymupdf4llm/ocr-plugins.html) |
| Docling 2.158.0 | `DocumentConverter` with `PdfPipelineOptions`, CPU with four threads, Heron layout, and TableFormer Accurate. `do_ocr=False` for FedBAT. For the scan, enable OCR with `TesseractCliOcrOptions(lang=["eng"], force_full_page_ocr=True)`. Serialize `result.document.export_to_dict()` to JSON. [Pipeline options](https://docling-project.github.io/docling/reference/pipeline_options/) |

The environment used Tesseract 5.5.3 with English data and `OMP_THREAD_LIMIT=4`. Docling ran with predownloaded [Heron weights](https://huggingface.co/docling-project/docling-layout-heron/tree/8f39ad3c0b4c58e9c2d2c84a38465abf757272d8) and [TableFormer weights from v2.3.0](https://huggingface.co/docling-project/docling-models/tree/v2.3.0/model_artifacts/tableformer/accurate).

| Input | Parser | Wall times in seconds | Peak RSS in MiB per run | JSON bytes |
| --- | --- | --- | --- | ---: |
| FedBAT | Ioom PDF | 0.77 / 0.75 / 0.78 | 153.5 / 155.9 / 154.1 | 786,923 |
| FedBAT | LiteParse | 0.42 / 0.39 / 0.29 | 98.7 / 98.6 / 100.7 | 798,073 |
| FedBAT | PyMuPDF4LLM | 9.82 / 10.17 / 9.95 | 772.7 / 778.8 / 748.6 | 9,392,418 |
| FedBAT | Docling | 18.54 / 21.62 / 19.85 | 3,072.5 / 2,757.0 / 2,876.5 | 587,482 |
| Scan | Ioom PDF | 0.86 / 0.86 / 0.91 | 125.0 / 125.9 / 125.7 | 41,005 |
| Scan | LiteParse | 1.22 / 1.18 / 1.16 | 181.6 / 182.1 / 183.8 | 125,854 |
| Scan | PyMuPDF4LLM | 3.58 / 3.34 / 3.46 | 458.2 / 454.0 / 455.6 | 1,147,431 |
| Scan | Docling | 11.41 / 10.09 / 10.30 | 1,335.7 / 1,380.6 / 1,309.7 | 28,212 |

| Parser | Reading order pairs | Table cells | Scan character error ↓ |
| --- | ---: | ---: | ---: |
| Ioom PDF v0.1 | 45/45 | 12/12 | 0.05% |
| [LiteParse](https://github.com/run-llama/liteparse) 2.23.3 | 34/45 | — | 0.00% |
| [PyMuPDF4LLM](https://pymupdf.readthedocs.io/en/latest/pymupdf4llm/index.html) 2.2 | 45/45 | 12/12 | 0.00% |
| [Docling](https://github.com/docling-project/docling) 2.158.0 | 45/45 | 12/12 | 0.05% |

## Quality checks

Both the v0.2 comparison and the earlier four-parser run use the following checks.

- **Reading order.** Inspect FedBAT page 3 and record ten anchors in human reading order. Use `Preliminaries`, `FL involves`, `FedAvg`, `we employ SignSGD`, `Motivations and Objectives`, `The binarized updates`, `In light of this`, `3.2. Learnable Binarization`, `floor function`, and `It is worth noting`. Locate the first occurrence of each in the exported page text. Check all 45 ordered pairs and count a missing anchor as an incorrect pair.
- **Table cells.** Check the six score columns of the `FedAvg` and `FedBAT` rows in the FMNIST group of FedBAT Table 1 on page 7. Compare the first decimal in each structured cell at its row and column position. The expected values are `92.5, 90.7, 88.9, 92.0, 90.5, 88.7` for FedAvg and `92.5, 90.8, 89.1, 91.8, 90.6, 89.0` for FedBAT. The LiteParse CLI JSON omitted table cells for this page, so its cell score is unavailable.
- **OCR characters.** Use the three full body paragraphs on scan page 2 beginning at “They do so for three main reasons” and ending at “read and evaluate the SI”. The reference comes from the original text layer and was checked against the PDF page. Compare it with the best contiguous span of the exported OCR text via Levenshtein edit distance divided by the 1,987 reference characters. On the December 11 run, Ioom and Docling each had one edit. LiteParse and PyMuPDF4LLM each had zero edits on this excerpt.

For the order and OCR checks, normalize Unicode with NFKC, case-fold, join words broken by line-end hyphens, and remove punctuation and whitespace. This lets the OCR check measure letter and digit recognition independently of spacing. Use Ioom's ordered sections and blocks, LiteParse's page text, PyMuPDF4LLM's ordered layout boxes and text spans, and Docling's body sequence with page provenance. The accuracy audit covers the listed regions in two English-language inputs.

## Layout examples

The README uses PDF pages annotated by Ioom PDF's `--layout-pdf` export.

- **Two columns and equations.** Page 3 of Li et al., *FedBAT: Communication-Efficient Federated Learning via Learnable Binarization*, ICML 2024, PMLR 235, pp. 29074–29095. The source is licensed under CC BY 4.0. [Original publication](https://proceedings.mlr.press/v235/li24ca.html), [PMLR license agreement](https://proceedings.mlr.press/pmlr-license-agreement.html)
- **Front matter and funding.** Page 1 of Kass et al., *Ten Simple Rules for Effective Statistical Practice*, PLOS Computational Biology, 2016, e1004961. The source is licensed under CC BY. [Original publication and license](https://doi.org/10.1371/journal.pcbi.1004961)
- **Image-only page with OCR.** Page 2 of Grimm, Berger, and Mammola, *Ten simple rules for making the supplement increase your paper’s impact*, PLOS Computational Biology, 2026, e1014419. The page was rasterized at 180 DPI before Ioom OCR and layout annotation. The source is licensed under CC BY. [Original publication and license](https://doi.org/10.1371/journal.pcbi.1014419)
