#!/usr/bin/env python3
"""Frozen scan holdout from six published TeX Live 2026 manuals, not research papers.

Use --prepare once, then --run PATH --name baseline and --run PATH --name candidate.
--check NAME verifies a saved run. No predictions are inputs to sample selection.
"""
import argparse
from collections import Counter
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time

from check_scanned_results import CAPTION, Reference, spans_match


# Paths relative to the TeX Live doc/latex directory. Local public package manuals
# are not redistributed. Only one edition per document and one render per page.
SOURCES = {
    "siunitx": ("siunitx/siunitx.pdf", "d8fe5ede4703493ced64ccb4c61ac9754b63f82db32fc617e4210edd46f01f43"),
    "xcolor": ("xcolor/xcolor.pdf", "f095276516ac3ee29bce161cea7663e367f70f3b84368c68e2d5a0fcdb2fc77d"),
    "microtype": ("microtype/microtype.pdf", "450aaa3781339006e87d90c3625c6a03c1fb0bde352e86cec33b32a9993f57f1"),
    "longtable": ("tools/longtable.pdf", "df92ee2b59d062de34e6fdb3a9198a79635d5f4f8c74fcaf0a2e2980cdbca373"),
    "biblatex": ("biblatex/biblatex.pdf", "3a227b8cb4b1a34aec87be8eec514a857c5d6a57d44ffe8e8b3cc366703c20e4"),
    "array": ("tools/array.pdf", "0658a9d390c79720e78dfa2e8db007e0f9b499368563256d3bb2e3678db85d7b"),
}

# One-based physical pages and printed table numbers. Manual transcription of
# visible grids before running either engine. Include headers, exclude legends
# and notes below closing rules. Empty maps are preselected negative controls.
# The two token lists in array share a header baseline, with a shorter right
# half. Only visual dimensions are scored there and in the microtype tables
# whose aligned multi-line labels do not uniquely determine vertical spans.
MULTI = Reference(4, 3, ((2, 1, 3), (3, 1, 2)))
PAGES = {
    "array-5": {},
    "array-11": {2: Reference(11, 6, score_spans=False)},
    "biblatex-6": {},
    "biblatex-8": {1: Reference(43, 2)},
    "biblatex-40": {4: Reference(6, 3)},
    "longtable-4": {2: Reference(2, 3)},
    "longtable-6": {number: MULTI for number in range(3, 7)},
    "microtype-6": {1: Reference(14, 9, score_spans=False)},
    "microtype-11": {2: Reference(10, 6, score_spans=False)},
    "siunitx-4": {},
    "siunitx-8": {1: Reference(8, 3)},
    "siunitx-49": {22: Reference(5, 4)},
    "siunitx-51": {24: Reference(5, 6), 25: Reference(5, 1)},
    "siunitx-52": {26: Reference(3, 2), 27: Reference(3, 2)},
    "xcolor-10": {2: Reference(4, 6), 3: Reference(13, 4)},
    "xcolor-45": {7: Reference(11, 4), 8: Reference(13, 12)},
}

# Exact strings in upper-left data rectangles after the header. Limit to
# unambiguous decimal tokens, including version numbers with trailing zeros.
VALUES = {
    "biblatex-8": {1: [(f"2.{n}", f"3.{n}") for n in range(21, 6, -1)]},
    "siunitx-49": {22: [(v,) * 4 for v in ("2.3456", "34.2345", "56.7835", "90.473")]},
    "siunitx-51": {24: [(v,) * 2 for v in ("2.3", "34.23", "56.78", "3.76")]},
}
DPI = 216


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def rubric():
    return {"sources": SOURCES, "pages": PAGES, "values": VALUES, "dpi": DPI,
            "scorer": digest(Path(__file__)),
            "shared_scorer": digest(Path(__file__).with_name("check_scanned_results.py"))}


def save(path, obj):
    with path.open("x", encoding="utf-8") as stream:
        json.dump(obj, stream, indent=2, sort_keys=True)
        stream.write("\n")


def prepare(root, library):
    for name, (relative, expected) in SOURCES.items():
        if digest(library / relative) != expected:
            raise ValueError(f"unexpected {name} edition, expected {expected}")
    import pypdfium2 as pdf

    inputs = root / "inputs"
    inputs.mkdir(parents=True)
    hashes = {}
    for stem in PAGES:
        name, page = stem.split("-")
        dest = inputs / f"{stem}.pdf"
        with closing(pdf.PdfDocument(library / SOURCES[name][0])) as doc:
            with closing(doc[int(page) - 1].render(scale=DPI / 72, grayscale=True)) as bitmap:
                bitmap.to_pil().save(dest, format="PDF", resolution=DPI, quality=95)
        with closing(pdf.PdfDocument(dest)) as scan:
            if len(scan) != 1 or scan[0].get_textpage().count_chars():
                raise ValueError(f"{stem}: expected an image-only page")
        hashes[stem] = digest(dest)
    save(root / "manifest.json", {"rubric": rubric(), "inputs": hashes})


def verify(root):
    manifest = json.loads((root / "manifest.json").read_text())
    if manifest["rubric"] != json.loads(json.dumps(rubric())):
        raise ValueError("scorer or reference changed after freeze")
    for stem in PAGES:
        if manifest["inputs"][stem] != digest(root / "inputs" / f"{stem}.pdf"):
            raise ValueError(f"{stem}: changed page input")
    return digest(root / "manifest.json")


def score_page(stem, doc):
    counts = Counter(pages=1)
    refs = PAGES[stem]
    counts["targets"] = len(refs)
    counts["span_targets"] = sum(ref.score_spans for ref in refs.values())
    counts["value_targets"] = sum(len(row) for grid in VALUES.get(stem, {}).values() for row in grid)
    counts["negatives"] = int(not refs)
    if doc.get("pageCount") != 1 or doc.get("ocrPageCount") != 1 or doc.get("ocrErrors") not in ({}, []):
        counts["errors"] = 1
        return counts
    seen = set()
    for section in doc.get("sections", []):
        for item in section.get("blocks", []):
            block = item["block"]
            if block["kind"] != "table":
                continue
            counts["predicted"] += 1
            match = CAPTION.match(block.get("text", ""))
            number = int(match[1]) if match else None
            if number not in refs or number in seen:
                counts["extra"] += 1
                continue
            seen.add(number)
            counts["matched"] += 1
            ref = refs[number]
            table = block.get("table") or {}
            rows = table.get("rows")
            width = table.get("columnCount")
            if not isinstance(rows, list) or not rows or type(width) is not int or width <= 0:
                continue
            counts["structured"] += 1
            if (len(rows), width) != (ref.rows, ref.cols):
                continue
            counts["shape"] += 1
            if not ref.score_spans or not spans_match(ref, rows):
                continue
            counts["span"] += 1
            for row, values in zip(rows[1:], VALUES.get(stem, {}).get(number, ())):
                for cell, expected in zip(row["cells"], values):
                    actual = "".join(run["text"] for run in cell.get("runs", []))
                    counts["values"] += actual == expected
    counts["negative_clear"] = int(not refs and not counts["predicted"])
    return counts


def run(root, directory, cli, manifest):
    directory.mkdir()
    binary = digest(cli)
    files = {}
    for stem in PAGES:
        output = directory / f"{stem}.json"
        start = time.monotonic()
        with (directory / f"{stem}.log").open("xb") as log:
            proc = subprocess.run([cli.resolve(), root / "inputs" / f"{stem}.pdf",
                                   "--jobs", "1", "-o", output], stdout=log, stderr=subprocess.STDOUT)
        files[stem] = {"seconds": time.monotonic() - start, "code": proc.returncode,
                       "digest": digest(output) if output.exists() else None}
    if digest(cli) != binary:
        raise ValueError("executable changed during run")
    save(directory / "run.json", {"cli": str(cli), "binary": binary, "manifest": manifest, "files": files})


def check(directory, manifest):
    record = json.loads((directory / "run.json").read_text())
    if record["manifest"] != manifest:
        raise ValueError("mismatched manifest")
    counts = Counter()
    for stem in PAGES:
        file = record["files"][stem]
        doc = {}
        if file["code"] == 0 and file["digest"]:
            output = directory / f"{stem}.json"
            if digest(output) != file["digest"]:
                raise ValueError("changed output")
            doc = json.loads(output.read_text())
        counts.update(score_page(stem, doc))
        counts["wall_seconds"] += file["seconds"]
    for key in ("errors", "matched", "structured", "shape", "span", "values", "negative_clear", "extra"):
        counts.setdefault(key, 0)
    print(json.dumps(counts, indent=2, sort_keys=True))
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(".build/v05-unseen"))
    parser.add_argument("--library", type=Path, default=Path("/usr/local/texlive/2026/texmf-dist/doc/latex"))
    parser.add_argument("--name", help="new run label, e.g. baseline")
    op = parser.add_mutually_exclusive_group(required=True)
    op.add_argument("--prepare", action="store_true")
    op.add_argument("--run", type=Path, metavar="CLI")
    op.add_argument("--check", metavar="NAME")
    args = parser.parse_args()
    try:
        if args.prepare:
            prepare(args.root, args.library)
            print(verify(args.root))
            return
        name = args.check or args.name
        if not name or not re.fullmatch(r"[A-Za-z0-9_-]+", name):
            parser.error("provide a valid run name")
        directory = args.root / name
        manifest = verify(args.root)
        if args.run:
            run(args.root, directory, args.run, manifest)
        check(directory, manifest)
    except (OSError, TypeError, ValueError, KeyError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
