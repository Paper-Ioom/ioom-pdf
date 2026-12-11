# Local PDF parsing comparison

Measured on December 11, 2026 on an Apple M2 Pro with 12 CPU cores, 16 GB of RAM, and macOS 27.0.1. The Ioom executable was built in release mode from [v0.1](https://github.com/theorionaltas/ioom-pdf/tree/v0.1). The other tools used their native Apple Silicon packages with Python 3.13.0 or Node.js 26.7.0.

## Inputs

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

## Performance method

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

## Quality checks

- **Reading order.** Inspect FedBAT page 3 and record ten anchors in human reading order. Use `Preliminaries`, `FL involves`, `FedAvg`, `we employ SignSGD`, `Motivations and Objectives`, `The binarized updates`, `In light of this`, `3.2. Learnable Binarization`, `floor function`, and `It is worth noting`. Locate the first occurrence of each in the exported page text. Check all 45 ordered pairs and count a missing anchor as an incorrect pair.
- **Table cells.** Check the six score columns of the `FedAvg` and `FedBAT` rows in the FMNIST group of FedBAT Table 1 on page 7. Compare the first decimal in each structured cell at its row and column position. The expected values are `92.5, 90.7, 88.9, 92.0, 90.5, 88.7` for FedAvg and `92.5, 90.8, 89.1, 91.8, 90.6, 89.0` for FedBAT. The LiteParse CLI JSON omitted table cells for this page, so its cell score is unavailable.
- **OCR characters.** Use the three full body paragraphs on scan page 2 beginning at “They do so for three main reasons” and ending at “read and evaluate the SI”. The reference comes from the original text layer and was checked against the PDF page. Compare it with the best contiguous span of the exported OCR text via Levenshtein edit distance divided by the 1,987 reference characters. Ioom and Docling each had one edit. LiteParse and PyMuPDF4LLM each had zero edits on this excerpt.

For the order and OCR checks, normalize Unicode with NFKC, case-fold, join words broken by line-end hyphens, and remove punctuation and whitespace. This lets the OCR check measure letter and digit recognition independently of spacing. Use Ioom's ordered sections and blocks, LiteParse's page text, PyMuPDF4LLM's ordered layout boxes and text spans, and Docling's body sequence with page provenance. The accuracy audit covers the listed regions in two English-language inputs.

## Layout examples

The README uses PDF pages annotated by Ioom PDF's `--layout-pdf` export.

- **Two columns and equations.** Page 3 of Li et al., *FedBAT: Communication-Efficient Federated Learning via Learnable Binarization*, ICML 2024, PMLR 235, pp. 29074–29095. The source is licensed under CC BY 4.0. [Original publication](https://proceedings.mlr.press/v235/li24ca.html), [PMLR license agreement](https://proceedings.mlr.press/pmlr-license-agreement.html)
- **Front matter and funding.** Page 1 of Kass et al., *Ten Simple Rules for Effective Statistical Practice*, PLOS Computational Biology, 2016, e1004961. The source is licensed under CC BY. [Original publication and license](https://doi.org/10.1371/journal.pcbi.1004961)
- **Image-only page with OCR.** Page 2 of Grimm, Berger, and Mammola, *Ten simple rules for making the supplement increase your paper’s impact*, PLOS Computational Biology, 2026, e1014419. The page was rasterized at 180 DPI before Ioom OCR and layout annotation. The source is licensed under CC BY. [Original publication and license](https://doi.org/10.1371/journal.pcbi.1014419)
