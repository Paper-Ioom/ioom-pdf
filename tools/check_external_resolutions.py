#!/usr/bin/env python3
"""Re-render K/N/O/P/Q originals, then compare two builds on identical image bytes.

The main manifests stay fixed at 216 DPI. These are paired sensitivity
checks on the same documents. Do not count them as new holdouts.
Totals include the same extra Han diagnostics as check_external_table_pairs.
"""
import argparse
from collections import Counter
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import subprocess

from check_external_table_pairs import MODULES as SCRIPTS, successes


def scorer(letter, dpi):
    path = Path(__file__).with_name(SCRIPTS[letter] + ".py")
    spec = spec_from_file_location(f"_resolution_{letter}_{dpi}", path)
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    external = getattr(module, "external", module)
    external.DPI = dpi
    return external


def run(letter, dpi, library, out, builds):
    suite = scorer(letter, dpi)
    root = out / str(dpi) / letter
    root.mkdir(parents=True)
    suite.prepare(root, library)
    manifest = json.loads((root / "manifest.json").read_bytes())
    results = {}
    for label, binary in builds.items():
        folder = root / label
        folder.mkdir()
        total = Counter()
        pages = {}
        for name in suite.PAGES:
            src = root / "inputs" / (name + ".pdf")
            if suite.suite.digest(src) != manifest["inputs"][name]:
                raise ValueError(f"changed input for {name}")
            dest = folder / (name + ".json")
            with dest.with_suffix(".log").open("xb") as log:
                subprocess.run([binary.resolve(), src, "--jobs", "1", "--ocr-dpi", str(dpi), "-o", dest],
                               stdout=log, stderr=subprocess.STDOUT, check=True)
            score, _ = successes(suite, name, json.loads(dest.read_bytes()))
            total.update(score)
            pages[name] = dict(score, output_sha256=suite.suite.digest(dest))
        print(dpi, letter, label, json.dumps(total, sort_keys=True), flush=True)
        results[label] = dict(binary=suite.suite.digest(binary), total=total, pages=pages)
    suite.suite.save(root / "summary.json", results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=Path("/"))
    parser.add_argument("--dpi", type=int, nargs="+", choices=(144, 216, 300), default=(144, 300))
    parser.add_argument("--holdout", nargs="+", choices=tuple(SCRIPTS), default=tuple(SCRIPTS))
    args = parser.parse_args()
    for dpi in args.dpi:
        for group in args.holdout:
            run(group, dpi, args.library, args.out, dict(baseline=args.baseline, candidate=args.cli))
