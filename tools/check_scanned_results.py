#!/usr/bin/env python3
"""Generate image-only paper pages or score their numbered result tables in CLI JSON."""
import argparse
from collections import Counter
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re
from typing import NamedTuple


# Page numbers and table labels belong to these editions.
SOURCES = {
    "attention": "d87d482d5ae7960e2e43d7dd6d21377e60e73e8fce1bf2a01aff7aca8a08c537",
    "bert": "987545ffb087f1ece898142c403a516baeabeb70ce19089397fac6f7db12c3d4",
    "mask-rcnn": "bce24de6a1084ca80629e940d86a88187537ef18d6fd90df78dffba7b9dc9cc7",
    "scikit-learn": "1c338a6b3c6c1dcafda3990a8098b8b50dd6c77616361396fb75f6822c6e0778",
}


class Reference(NamedTuple):
    rows: int
    cols: int
    colspans: tuple = ()
    rowspans: tuple = ()
    score_spans: bool = True
    header_prefix: tuple = ()  # Occupied (True) or blank (False) heading slots.


# Manually read from the rendered pages before inspecting any CLI predictions.
# Printed table number -> dimensions, then (1-based row, column, span) triples.
# Count logical header and group rows. Wrapped headings stay in one cell.
# None excludes a caption from the single-grid dimensions and span metrics.
SQUAD = ((1, 2, 2), (1, 4, 2), (3, 1, 5), (7, 1, 5), (10, 1, 5))
PAGES = {
    "attention-6": {1: Reference(5, 4)},
    "attention-8": {2: Reference(12, 5, ((1, 2, 2), (1, 4, 2), (11, 4, 2), (12, 4, 2)), ((1, 1, 2),))},
    "attention-9": {3: Reference(21, 13, rowspans=((3, 1, 4), (7, 1, 2), (9, 1, 7), (16, 1, 4)),
                                 score_spans=False)},  # Unclear right edge of group E.
    "bert-6": {1: Reference(7, 10)},  # Sample sizes form the second header row.
    "bert-7": {2: Reference(15, 5, SQUAD), 3: Reference(11, 5, SQUAD), 4: Reference(8, 3)},
    "bert-8": {5: None},  # Parenthesized metrics may be wrapped headings or a separate row.
    "bert-9": {6: Reference(8, 7, ((1, 1, 3), (1, 5, 3))),
               7: Reference(14, 3, score_spans=False)},  # Left-aligned group labels fit in column one.
    "bert-16": {8: Reference(9, 6, ((1, 1, 3), (1, 4, 3), (2, 5, 2)))},
    "mask-rcnn-5": {1: Reference(7, 8)},
    "mask-rcnn-6": {2: None},  # All five panels below must pass for structure credit.
    "mask-rcnn-7": {3: Reference(8, 8)},
    "mask-rcnn-8": {4: Reference(5, 6), 5: Reference(5, 4), 6: Reference(3, 6)},
    "scikit-learn-4": {1: Reference(8, 7)},  # Include License and exclude notes below the rule.
}

# Read in page order from the printed panel captions, independently of the
# extractor. Include the delta rows in b and d. In e the vertical divider
# continues through the header. The first slot is blank, "mask branch" is
# above the network specification in the second slot.
PANELS = {
    ("mask-rcnn-6", 2): (
        ("a", Reference(6, 4)),
        ("b", Reference(4, 4)),
        ("c", Reference(6, 7, rowspans=((3, 1, 2), (5, 1, 2)))),
        ("d", Reference(4, 7)),
        ("e", Reference(4, 5, header_prefix=(False, True))),
    ),
}

# Manually transcribed from the five ablation panels, including printed
# signs and precision. Only the rightmost metric columns are graded.
PANEL_NUMBERS = {
    ("mask-rcnn-6", 2): {
        "a": ("30.3 51.2 31.5", "32.7 54.2 34.3", "33.6 55.2 35.3", "35.4 57.3 37.5", "36.7 59.5 38.9"),
        "b": ("24.8 44.1 25.1", "30.3 51.2 31.5", "+5.5 +7.1 +6.4"),
        "c": ("26.9 48.8 26.4", "27.2 49.2 27.1", "27.1 48.9 27.1", "30.2 51.0 31.8", "30.3 51.2 31.5"),
        "d": ("23.6 46.5 21.6 28.2 52.7 26.9", "30.9 51.8 32.1 34.0 55.3 36.4", "+7.3 +5.3 +10.5 +5.8 +2.6 +9.5"),
        "e": ("31.5 53.7 32.8", "31.5 54.0 32.6", "33.6 55.2 35.3"),
    },
}

# Strings transcribed from the page images. Each grid covers the lower-right
# rectangle of the table: all data fields for BERT, all but the method label
# for Mask R-CNN. Preserve decimal precision and percent signs verbatim.
NUMBERS = {
    ("bert-9", 6): (
        "3 768 12 5.84 77.9 79.8 88.4",
        "6 768 3 5.24 80.6 82.2 90.7",
        "6 768 12 4.68 81.9 84.8 91.3",
        "12 768 12 3.99 84.4 86.7 92.9",
        "12 1024 16 3.54 85.7 86.9 93.3",
        "24 1024 16 3.23 86.6 87.8 93.7",
    ),
    ("bert-16", 8): (
        "80% 10% 10% 84.2 95.4 94.9",
        "100% 0% 0% 84.3 94.9 94.0",
        "80% 0% 20% 84.1 95.2 94.6",
        "80% 20% 0% 84.4 95.2 94.7",
        "0% 20% 80% 83.7 94.8 94.6",
        "0% 0% 100% 83.6 94.9 94.6",
    ),
    ("mask-rcnn-8", 4): (
        "61.8 84.9 67.5 57.1 68.2",
        "62.4 84.0 68.5 59.1 68.1",
        "62.7 87.0 68.4 57.4 71.1",
        "63.1 87.3 68.7 57.8 71.4",
    ),
    ("mask-rcnn-8", 6): (
        "59.8 86.2 66.7 55.1 67.4",
        "64.2 86.6 69.7 58.7 73.0",
    ),
}

# Separate from NUMBERS so that the original 108-cell series stays comparable.
# Table 3, rows 2–21, columns 2–13. A dot denotes a printed blank: do not
# inherit base values. In group E score only the three rightmost slots, since
# the preceding prose does not establish a unique column span.
SPARSE_KEY = ("attention-9", 3)
SPARSE_GRID = tuple(line.split() for line in (
    "6 512 2048 8 64 64 0.1 0.1 100K 4.92 25.8 65",
    ". . . 1 512 512 . . . 5.29 24.9 .",
    ". . . 4 128 128 . . . 5.00 25.5 .",
    ". . . 16 32 32 . . . 4.91 25.8 .",
    ". . . 32 16 16 . . . 5.01 25.4 .",
    ". . . . 16 . . . . 5.16 25.1 58",
    ". . . . 32 . . . . 5.01 25.4 60",
    "2 . . . . . . . . 6.11 23.7 36",
    "4 . . . . . . . . 5.19 25.3 50",
    "8 . . . . . . . . 4.88 25.5 80",
    ". 256 . . 32 32 . . . 5.75 24.5 28",
    ". 1024 . . 128 128 . . . 4.66 26.0 168",
    ". . 1024 . . . . . . 5.12 25.4 53",
    ". . 4096 . . . . . . 4.75 26.2 90",
    ". . . . . . 0.0 . . 5.77 24.6 .",
    ". . . . . . 0.2 . . 4.95 25.5 .",
    ". . . . . . . 0.0 . 4.67 25.3 .",
    ". . . . . . . 0.2 . 5.47 25.7 .",
    "4.92 25.7 .",
    "6 1024 4096 16 . . 0.3 . 300K 4.33 26.4 213",
))

CAPTION = re.compile(r"^\s*Table\s*([1-9][0-9]*)(?=$|\s|[.:](?![0-9]))", re.IGNORECASE)


def generate(directory, corpus, dpi=216):
    for name, digest in SOURCES.items():
        source = corpus / f"{name}.pdf"
        if hashlib.sha256(source.read_bytes()).hexdigest() != digest:
            raise ValueError(f"unexpected edition of {source}, expected SHA-256 {digest}")

    import pypdfium2 as pdf

    directory.mkdir(parents=True, exist_ok=True)
    for name in SOURCES:
        with closing(pdf.PdfDocument(corpus / f"{name}.pdf")) as document:
            for stem in PAGES:
                paper, page = stem.rsplit("-", 1)
                if paper != name:
                    continue
                target = directory / f"{stem}.pdf"
                with closing(document[int(page) - 1].render(scale=dpi / 72, grayscale=True)) as bitmap:
                    bitmap.to_pil().save(target, format="PDF", resolution=dpi, quality=95)
                with closing(pdf.PdfDocument(target)) as scan:
                    if len(scan) != 1 or scan[0].get_textpage().count_chars():
                        raise ValueError(f"expected one image-only page in {target}")
    print(f"Generated {len(PAGES)} image-only pages at {dpi} dpi in {directory}")


def spans_match(ref, rows):
    """Verify every cell position, including explicit empty rowSpan=0 continuations."""
    covered = {(r + offset, c) for r, c, height in ref.rowspans for offset in range(1, height)}
    widths = {(r, c): width for r, c, width in ref.colspans}
    heights = {(r, c): height for r, c, height in ref.rowspans}
    for i, row in enumerate(rows, 1):
        if not isinstance(row, dict) or not isinstance(row.get("cells"), list):
            return False
        j = 1
        for cell in row["cells"]:
            if not isinstance(cell, dict):
                return False
            width, height = cell.get("columnSpan"), cell.get("rowSpan", 1)
            if type(width) is not int or type(height) is not int:
                return False
            if (i, j) in covered:
                if width != 1 or height != 0 or any(run["text"] for run in cell.get("runs", [])):
                    return False
            elif width != widths.get((i, j), 1) or height != heights.get((i, j), 1):
                return False
            j += width
        if j != ref.cols + 1:
            return False
    return len(rows) == ref.rows


def compare_panels(refs, block, counts, key):
    """Score each position and require an exact, ordered set for its parent."""
    panels = block.get("tablePanels") or []
    if not isinstance(panels, list):
        return "invalid panel array"
    counts["panel_predicted"] += len(panels)
    results = []
    exact = 0
    for index, (label, ref) in enumerate(refs):
        if index >= len(panels):
            results.append(f"{label} missing")
            continue
        panel = panels[index]
        if not isinstance(panel, dict) or panel.get("label") != label:
            results.append(f"{label} wrong label or order")
            continue
        counts["panel_matched"] += 1
        table = panel.get("table")
        if not isinstance(table, dict) or not isinstance(table.get("rows"), list):
            results.append(f"{label} no grid")
            continue
        rows, cols = table["rows"], table.get("columnCount")
        shape = f"{label} {len(rows)}x{cols}"
        if type(cols) is not int or (len(rows), cols) != (ref.rows, ref.cols):
            results.append(f"{shape} expected {ref.rows}x{ref.cols}")
            continue
        counts["panel_shape"] += 1
        if not spans_match(ref, rows):
            results.append(f"{shape} spans differ")
            continue
        if ref.header_prefix:
            cells = rows[0]["cells"][:len(ref.header_prefix)]
            occupied = tuple(any(run["text"].strip() for run in cell.get("runs", [])) for cell in cells)
            if occupied != ref.header_prefix:
                results.append(f"{shape} heading positions differ")
                continue
        results.append(f"{shape} exact")
        exact += 1
    counts["panel_exact"] += exact
    if block.get("table") or block.get("tableRows"):
        results.append("unexpected parent grid")
    elif len(panels) == exact == len(refs):
        counts["structured"] += 1
        for panel in panels:
            grid = PANEL_NUMBERS.get(key, {}).get(panel["label"], ())
            for row, line in zip(panel["table"]["rows"][1:], grid):
                values = line.split()
                for cell, expected in zip(row["cells"][-len(values):], values):
                    actual = "".join(run["text"] for run in cell.get("runs", []))
                    counts["panel_numeric"] += actual == expected
    return f"panels {len(panels)}/{len(refs)} (" + ", ".join(results) + ")"


def score_sparse(ref, rows, counts):
    # Only group E's unscored prose can span multiple columns. Verify the
    # remaining grid, including explicit continuations, before crediting cells.
    spans = []
    for r, values in enumerate(SPARSE_GRID, 2):
        first = ref.cols + 1 - len(values)
        if first == 2:
            continue
        row = rows[r - 1]
        if not isinstance(row, dict) or not isinstance(row.get("cells"), list):
            return
        column = 2
        for cell in row["cells"][1:-len(values)]:
            width = cell.get("columnSpan") if isinstance(cell, dict) else None
            if type(width) is not int or width < 1:
                return
            if width > 1:
                spans.append((r, column, width))
            column += width
        if column != first:
            return
    if not spans_match(ref._replace(colspans=tuple(spans)), rows):
        return
    for row, values in zip(rows[1:], SPARSE_GRID):
        for cell, expected in zip(row["cells"][-len(values):], values):
            actual = "".join(run["text"] for run in cell.get("runs", []))
            if expected == ".":
                counts["sparse_blank"] += actual == ""
            else:
                counts["sparse_numeric"] += actual == expected


def compare(ref, block, counts, key=None):
    if key in PANELS:
        return compare_panels(PANELS[key], block, counts, key)
    table = block.get("table")
    if table and table["rows"] and table["columnCount"] > 0:
        shape = len(table["rows"]), table["columnCount"]
    elif block.get("tableRows") and any(block["tableRows"]):
        rows = block["tableRows"]
        shape = len(rows), max(map(len, rows))
        table = None
    else:
        return "no structure"
    counts["structured"] += 1
    output = f"output {shape[0]}x{shape[1]}"
    if ref is None:
        return output + " (structure presence only)"
    if shape != (ref.rows, ref.cols):
        return output + " dimensions differ"
    counts["shape"] += 1
    if key == SPARSE_KEY and table:
        score_sparse(ref, table["rows"], counts)
    if not ref.score_spans:
        return output + " dimensions exact (spans excluded)"
    if not table:
        return output + " dimensions exact (spans unavailable)"
    if not spans_match(ref, table["rows"]):
        return output + " dimensions exact, spans differ"
    counts["exact"] += 1
    if key in NUMBERS:
        grid = NUMBERS[key]
        for row, line in zip(table["rows"][-len(grid):], grid):
            values = line.split()
            for cell, expected in zip(row["cells"][-len(values):], values):
                actual = "".join(run["text"] for run in cell.get("runs", []))
                counts[key] += actual == expected
    return output + " dimensions and spans exact"


def score_page(stem, doc, counts, details=False):
    if doc["pageCount"] != 1 or doc["ocrPageCount"] != 1 or doc["ocrErrors"]:
        raise ValueError(f"{stem} expected one successfully OCRed page")
    refs = PAGES[stem]
    matched = {}
    for section in doc.get("sections", []):
        for item in section.get("blocks", []):
            block = item["block"]
            if block["kind"] != "table":
                continue
            counts["predicted"] += 1
            caption = CAPTION.match(block.get("text", ""))
            number = int(caption[1]) if caption else None
            # Match the first occurrence, irrespective of its predicted shape.
            if number not in refs or number in matched:
                if details:
                    print(f"{stem} unmatched or duplicate label {number}")
                continue
            matched[number] = block
    counts["matched"] += len(matched)
    for number, ref in refs.items():
        counts["reference"] += 1
        counts["shape_refs"] += ref is not None
        counts["span_refs"] += ref is not None and ref.score_spans
        key = (stem, number)
        counts["panel_refs"] += len(PANELS.get(key, ()))
        counts["panel_numeric_refs"] += sum(len(line.split()) for grid in PANEL_NUMBERS.get(key, {}).values()
                                            for line in grid)
        if key == SPARSE_KEY:
            for values in SPARSE_GRID:
                blanks = values.count(".")
                counts["sparse_blank_refs"] += blanks
                counts["sparse_numeric_refs"] += len(values) - blanks
        if key in NUMBERS:
            counts["numeric_cells"] += sum(len(line.split()) for line in NUMBERS[key])
        result = compare(ref, matched[number], counts, key) if number in matched else "missed"
        if details:
            expected = f" expected {ref.rows}x{ref.cols}" if ref else ""
            print(f"{stem} table {number}{expected} {result}")


def check(directory, details=False):
    counts = Counter()
    for stem in PAGES:
        path = directory / f"{stem}.json"
        score_page(stem, json.loads(path.read_text(encoding="utf-8")), counts, details)
    print(f"Pages {len(PAGES)}, labels matched {counts['matched']}/{counts['reference']}, "
          f"missed {counts['reference'] - counts['matched']}, unmatched blocks {counts['predicted'] - counts['matched']}")
    print(f"Structured {counts['structured']}/{counts['reference']}, "
          f"exact dimensions {counts['shape']}/{counts['shape_refs']}, "
          f"exact dimensions and spans {counts['exact']}/{counts['span_refs']}")
    print(f"Panels predicted {counts['panel_predicted']}/{counts['panel_refs']}, "
          f"labels in order {counts['panel_matched']}/{counts['panel_refs']}, "
          f"exact dimensions {counts['panel_shape']}/{counts['panel_refs']}, "
          f"exact dimensions, spans and heading positions {counts['panel_exact']}/{counts['panel_refs']}")
    print(f"Exact numeric cells in panels {counts['panel_numeric']}/{counts['panel_numeric_refs']} (scored separately)")
    for key, grid in NUMBERS.items():
        total = sum(len(line.split()) for line in grid)
        print(f"{key[0]} table {key[1]} exact numeric cells {counts[key]}/{total}")
    print(f"Exact numeric cells {sum(counts[key] for key in NUMBERS)}/{counts['numeric_cells']} "
          "(missing or inexact structures score zero)")
    print(f"{SPARSE_KEY[0]} table {SPARSE_KEY[1]} sparse numeric cells "
          f"{counts['sparse_numeric']}/{counts['sparse_numeric_refs']}, "
          f"blanks preserved {counts['sparse_blank']}/{counts['sparse_blank_refs']} (scored separately)")
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="output PDF directory or existing CLI JSON directory")
    op = parser.add_mutually_exclusive_group(required=True)
    op.add_argument("--generate", type=Path, metavar="CORPUS", help="directory containing the four original PDFs")
    op.add_argument("--check", action="store_true", help="score numbered tables in the OCR exports")
    parser.add_argument("--details", action="store_true", help="report each table and unmatched block")
    parser.add_argument("--dpi", type=int, help="raster resolution for --generate only (default 216)")
    args = parser.parse_args()
    if args.dpi is not None and (not args.generate or not 144 <= args.dpi <= 600):
        parser.error("--dpi requires --generate and a resolution between 144 and 600")
    try:
        if args.generate:
            generate(args.directory, args.generate, args.dpi or 216)
        else:
            check(args.directory, args.details)
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))
