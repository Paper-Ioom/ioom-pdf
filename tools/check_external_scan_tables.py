#!/usr/bin/env python3
"""K: caption-independent, non-TeX table holdout. No document bytes distributed.

These are deliberately varied local examples, not a random population. Five
stock macOS/Xcode manuals have original tbl tables (including ASCII borders).
Six more positive sources use Word, LibreOffice, Cairo, Chromium or WeasyPrint.
The latter PDFs ship in the TeX Live documentation tree but were not typeset
by TeX. Six distinct negative sources include agreements, an illustrated
guide, a cover, a changelog and a specimen. Every page is rasterized.

Labels were read from the source alone before running either parser. Bounds
include ink, outside borders and shading, in PDF points from top left. Count
wrapped headings as one row. For the HarfBuzz continuation count the visible
rows only. Use 1-based logical positions in merged cells. A candidate counts
as a match at IoU >= .50. No printed table number is required.

    python tools/check_external_scan_tables.py --prepare
    python tools/check_external_scan_tables.py --run CLI --name baseline
    python tools/check_external_scan_tables.py --check baseline

--library defaults to / on the machine with these installed editions.
Elsewhere provide a local mirror with the same relative paths and /usr/bin/mandoc.
"""
from collections import Counter, defaultdict
from contextlib import closing
from importlib.util import module_from_spec, spec_from_file_location
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys

from check_scanned_results import Reference, spans_match
from check_scanned_tables import match


HERE = Path(__file__).resolve().parent
LABELS = HERE / "external_scan_tables.json"
PAGES = json.loads(LABELS.read_bytes())
DPI = 216

# Use an isolated copy so importing this script cannot change another suite.
_spec = spec_from_file_location("_external_runner", HERE / "check_unseen_tables.py")
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.PAGES = PAGES


def rubric():
    scripts = [Path(__file__), LABELS, Path(suite.__file__), HERE / "check_scanned_tables.py",
               HERE / "check_scanned_results.py"]
    return {"pages": PAGES, "dpi": DPI, "digests": {p.name: suite.digest(p) for p in scripts}}


def prepare(root, library):
    import pypdfium2 as pdf

    inputs = root / "inputs"
    for name, sample in PAGES.items():
        if suite.digest(library / sample["path"]) != sample["sha256"]:
            raise ValueError(f"{name}: expected the frozen source edition")
    inputs.mkdir(parents=True)
    hashes = {}
    for name, sample in PAGES.items():
        source = library / sample["path"]
        dest = inputs / f"{name}.pdf"
        if "mandoc_sha256" in sample:
            with source.open("rb") as stream:
                source = subprocess.run(["/usr/bin/mandoc", "-T", "pdf"], stdin=stream,
                                        stdout=subprocess.PIPE, env={"LANG": "C", "PATH": "/usr/bin:/bin"},
                                        check=True).stdout
            if hashlib.sha256(source).hexdigest() != sample["mandoc_sha256"]:
                raise ValueError(f"{name}: mandoc changed the reference layout")
        with closing(pdf.PdfDocument(source)) as document, closing(document[sample["page"] - 1]) as page:
            with closing(page.render(scale=DPI / 72, grayscale=True)) as bitmap:
                bitmap.to_pil().save(dest, format="PDF", resolution=DPI, quality=95)
        with closing(pdf.PdfDocument(dest)) as scan:
            if len(scan) != 1 or scan[0].get_textpage().count_chars():
                raise ValueError(f"{name}: expected a one-page image-only PDF")
        hashes[name] = suite.digest(dest)
    suite.save(root / "manifest.json", {"rubric": rubric(), "inputs": hashes})


def box(block):
    try:
        (x, y), (w, h) = block["bounds"]
        if all(type(v) in (int, float) and math.isfinite(v) for v in (x, y, w, h)) and w > 0 and h > 0:
            return x, y, x + w, y + h
    except (KeyError, ValueError, TypeError):
        pass
    return 0, 0, 0, 0


def score_page(name, doc):
    refs = PAGES[name]["tables"]
    counts = Counter(pages=1, targets=len(refs), span_targets=len(refs),
                     value_targets=sum(len(r["checks"]) for r in refs), negatives=int(not refs))
    if doc.get("pageCount") != 1 or doc.get("ocrPageCount") != 1 or doc.get("ocrErrors") not in ({}, []):
        counts["errors"] = 1
        counts["missed"] = len(refs)
        return counts
    blocks = [item["block"] for section in doc.get("sections", []) for item in section.get("blocks", [])
              if item["block"]["kind"] == "table"]
    pairs = match([r["box"] for r in refs], [box(block) for block in blocks])
    counts.update(predicted=len(blocks), matched=len(pairs), extra=len(blocks) - len(pairs),
                  negative_clear=int(not refs and not blocks), missed=len(refs) - len(pairs))
    for i, (j, iou) in pairs.items():
        counts["iou90"] += int(iou >= 0.9)
        ref = refs[i]
        table = blocks[j].get("table") or {}
        rows, width = table.get("rows"), table.get("columnCount")
        if not isinstance(rows, list) or not rows or type(width) is not int or width <= 0:
            counts["crop_only"] += 1
            continue
        counts["structured"] += 1
        if (len(rows), width) != (ref["rows"], ref["cols"]):
            counts["wrong_shape"] += 1
            continue
        counts["shape"] += 1
        if not spans_match(Reference(len(rows), width, ref["colspans"]), rows):
            counts["wrong_spans"] += 1
            continue
        counts["span"] += 1
        values = {}
        for r, row in enumerate(rows, 1):
            c = 1
            for cell in row["cells"]:
                values[r, c] = "".join(run["text"] for run in cell.get("runs", []))
                c += cell["columnSpan"]
        counts["values"] += sum(values.get((r, c)) == expected for r, c, expected in ref["checks"])
    return counts


def check(directory, manifest):
    record = json.loads((directory / "run.json").read_bytes())
    if record["manifest"] != manifest or set(record["files"]) != set(PAGES):
        raise ValueError("manifest mismatch or incomplete run")
    totals = Counter()
    families = defaultdict(Counter)
    pages = {}
    for name, sample in PAGES.items():
        file = record["files"][name]
        doc = {}
        if file["code"] == 0 and file["digest"]:
            output = directory / f"{name}.json"
            if suite.digest(output) != file["digest"]:
                raise ValueError(f"{name}: changed output")
            doc = json.loads(output.read_bytes())
        pages[name] = score_page(name, doc)
        families[sample["family"]].update(pages[name])
        totals.update(pages[name])
        totals["wall_seconds"] += file["seconds"]
    for key in ("errors", "matched", "iou90", "structured", "shape", "span", "values",
                "negative_clear", "extra", "missed", "crop_only", "wrong_shape", "wrong_spans"):
        totals.setdefault(key, 0)
    print(json.dumps(dict(totals, by_family=families, by_page=pages), indent=2, sort_keys=True))
    return totals


suite.rubric = rubric
suite.prepare = prepare
suite.check = check

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v09-external"), ("--library", "/")):
        if not any(arg == flag or arg.startswith(flag + "=") for arg in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
