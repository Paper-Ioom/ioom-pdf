#!/usr/bin/env python3
"""Rerender a fixed A/B/C slice or complete I/J/L/M suites at multiple input and OCR DPIs.

Resolution changes are repeated measures of the same tables, not independent samples.
Example: python tools/check_table_resolutions.py .build/release/ioom-pdf --out .build/dpi-test
Use --holdout I J --baseline OLD_CLI to score both builds on shared scan bytes.
"""
import argparse
from collections import Counter
from contextlib import closing
from importlib import import_module
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import subprocess

import check_unseen_tables as a
import check_unseen_tables_extra as b
import check_unseen_tables_third as c


GROUPS = {
    "A": (a, ("longtable-6", "siunitx-51", "siunitx-52", "biblatex-40", "xcolor-10", "xcolor-45")),
    "B": (b, ("makecell-11", "makecell-12", "makecell-22", "unicode-12", "unicode-13", "floatrow-10")),
    "C": (c, ("patent-26", "patent-27", "quotes-18", "font-4")),
}


def scorer(labels):
    # Each original suite binds its pages and values at module scope.
    # A separate scoring instance avoids leaking B's labels into the next DPI.
    spec = spec_from_file_location("_resolution_score", a.__file__)
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    module.PAGES, module.VALUES = labels.PAGES, getattr(labels, "VALUES", {})
    return module.score_page


def holdouts(letters):
    groups = {}
    for letter in letters:
        suffix = {"I": "ninth", "J": "tenth", "L": "eleventh", "M": "twelfth"}[letter]
        labels = import_module(f"check_unseen_tables_{suffix}")
        groups[letter] = labels, tuple(labels.PAGES)
    return groups


def run(cli, library, directory, dpi, groups=None, baseline=None):
    import pypdfium2 as pdf

    directory.mkdir(parents=True)
    results = {}
    binaries = {"candidate": cli}
    if baseline is not None:
        binaries["baseline"] = baseline
    for group, (labels, pages) in (groups or GROUPS).items():
        score_page = scorer(labels)
        counts = {key: Counter() for key in binaries}
        for stem in pages:
            name, number = stem.split("-")
            relative, digest = labels.SOURCES[name]
            source = library / relative
            if a.digest(source) != digest:
                raise ValueError(f"changed source {source}")
            scan = directory / f"{stem}.pdf"
            with closing(pdf.PdfDocument(source)) as doc:
                with closing(doc[int(number) - 1].render(scale=dpi / 72, grayscale=True)) as bitmap:
                    bitmap.to_pil().save(scan, format="PDF", resolution=dpi, quality=95)
            # Both builds consume the exact same raster, including JPEG
            # compression, metadata and page coordinates.
            for key, binary in binaries.items():
                prefix = stem if key == "candidate" else "baseline-" + stem
                dest = directory / f"{prefix}.json"
                with dest.with_suffix(".log").open("xb") as log:
                    subprocess.run([binary.resolve(), scan, "--jobs", "1", "--ocr-dpi", str(dpi), "-o", dest],
                                   stdout=log, stderr=subprocess.STDOUT, check=True)
                result = score_page(stem, json.loads(dest.read_bytes()))
                counts[key].update(result)
                results[prefix] = dict(result, input_sha256=a.digest(scan), output_sha256=a.digest(dest))
        for key in reversed(binaries):
            label = group if baseline is None else f"{group} {key}"
            print(dpi, label, json.dumps(counts[key], sort_keys=True), flush=True)
    summary = {"dpi": dpi, "binary": a.digest(cli), "pages": results}
    if baseline is not None:
        summary["baseline"] = a.digest(baseline)
    a.save(directory / "summary.json", summary)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--library", type=Path, help="TeX Live doc root for holdouts, doc/latex for A–C")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--dpi", nargs="+", type=int, choices=(144, 216, 300), default=[144, 216, 300])
    parser.add_argument("--holdout", choices=("I", "J", "L", "M"), nargs="+", help="all pages including negative controls")
    parser.add_argument("--baseline", type=Path, help="also run this binary on the same input bytes")
    args = parser.parse_args()
    root = Path("/usr/local/texlive/2026/texmf-dist/doc")
    library = args.library or (root if args.holdout else root / "latex")
    groups = holdouts(args.holdout) if args.holdout else GROUPS
    for resolution in args.dpi:
        run(args.cli, library, args.out / str(resolution), resolution, groups, args.baseline)
