# Scholarly PDF regression using k-FED

The development fixture is the [ten-page PMLR paper by Dennis, Li and Smith](https://proceedings.mlr.press/v139/dennis21a/dennis21a.pdf).
Use the original PDF. Its SHA-256 is `531cf6bef0543e4613dd295d4391e37f5c4451f57c425907394bbe062961de48`.
The local sample keeps that file at `output/k-FED-Typeset.ioom/source.pdf`. A new checkout can use a separate copy of the PDF.

## Run on macOS

From the repository root, install the optional worker once with `python3 tools/install_formula_ocr.py`.
The following commands read the PDF directly. They do not load corrections from a sample package.

```sh
set -e
pdf=output/k-FED-Typeset.ioom/source.pdf
shasum -a 256 "$pdf"
swift test
.build/math-ocr/venv/bin/python tools/test_formula_ocr.py
swift build
bin=$(swift build --show-bin-path)
work=$(mktemp -d)
for jobs in 1 4; do
    "$bin/ioom-pdf" "$pdf" --latex --math-ocr-root "$PWD" --jobs "$jobs" -o "$work/kfed-$jobs.json"
done
cmp "$work/kfed-1.json" "$work/kfed-4.json"
python3 tools/check_kfed.py "$work/kfed-1.json"
"$bin/ioom-pdf" "$pdf" --latex --math-ocr-root "$PWD" -o "$work/kfed.md"
```

The checker exits with an error for a mismatch. The reviewed targets include

- 12 display blocks with page, vertical position, source block, printed number and ordered LaTeX tokens. The two lines of one derivation share a block.
- 13 headings in order with their levels, two numbered algorithms with five and eight steps, and four figures. A crop check separates Table 1 from Figure 1.
- Both tables with headers and cell values, seven selected inline expressions, and UTF-16 range checks on inline and cell formulas.

The original run located 7 of 12 displays and matched 0 transcriptions. The updated run located and matched all 12. The fixture informed the implementation. These counts measure regression coverage on this paper. A token comparison ignores spacing and can reject equivalent TeX. Rendering checks alone cannot detect incorrect mathematical content.

## Schema 1 table math

When LaTeX is enabled, `formulas.tableCells` can contain groups with `sectionIndex`, `blockIndex`, `rowIndex`, `cellIndex`, `region` and `formulas`. All indices start at zero. Count physical cells in the row before expanding column spans. Each replacement uses the inline formula format. Its UTF-16 range addresses the concatenated original text runs of that cell. Preserve the original runs for search and source references. Existing readers can skip this optional key.

## Rebuild a local PaperIoom sample

This optional example requires the PaperIoom source tree with the JSON importer, a local original package with source PDF and annotations, and the same worker setup. Set `app` to the client source folder. Use a fresh destination. The program refuses an existing destination.

```sh
app=output/PaperIoom/PaperIoom
bin=$(swift build --show-bin-path)
swiftc -parse-as-library -I "$bin" -L "$bin" -lIoomPDF \
  "$app/Models/ParsedDocument.swift" "$app/Models/IoomDocument.swift" \
  "$app"/Services/PDF/*.swift "$app"/Services/Storage/Ioom*.swift \
  Integrations/PaperIoom/Examples/Reparse.swift -o "$bin/reparse"
"$bin/reparse" output/k-FED-Typeset.ioom output/k-FED-Engine.ioom
python3 tools/check_kfed.py output/k-FED-Engine.ioom/engine.json
```

The example regenerates the engine snapshot, media, table math and algorithm transcripts. It preserves annotation IDs and verifies quoted text on readback. It searches by exact quote, matching the original page where available, then uses surrounding text to resolve duplicates. Ambiguous, missing or cross-block quotes stop the export. These migration steps run in the example tool. Automatic migration in the macOS client is outside this example.
