#!/usr/bin/env python3
"""Q: mixed-language and non-TeX tables selected before running the parser.

One page per new TeX Live package or macOS/Xcode manual, disjoint from A-P.
This targeted small holdout includes Chinese, Latin, numeric and symbolic
cells. Three controls contain poster panels, margin notes and a patch.
Use K's 216 DPI image-only preparation and one-to-one geometry matching.

Boxes include shading and rules in top-left PDF points. Count each question
and its answers as one row, each visible manual entry as one row, and the
separate latexmk baseline under Makefile as a row with a blank first cell.
The shaded pages heading covers three columns. Positions are one-based.
Only selected exact strings are scored. Captions are not required.

    python tools/check_unseen_tables_sixteenth.py --prepare
    python tools/check_unseen_tables_sixteenth.py --run CLI --name baseline
    python tools/check_unseen_tables_sixteenth.py --check baseline
"""
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
LABELS = HERE / "unseen_sixteenth_bounds.json"
PAGES = json.loads(LABELS.read_bytes())

# Separate module globals keep K's reference set and runner unchanged.
_spec = spec_from_file_location("_sixteenth_external", HERE / "check_external_scan_tables.py")
external = module_from_spec(_spec)
_spec.loader.exec_module(external)
suite = external.suite
external.LABELS = LABELS
external.PAGES = suite.PAGES = PAGES
score_page = suite.score_page = external.score_page
_base_rubric = external.rubric


def rubric():
    frozen = _base_rubric()
    frozen["digests"][Path(__file__).name] = suite.digest(Path(__file__))
    return frozen


external.rubric = suite.rubric = rubric
suite.__doc__ = __doc__

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v11-sixteenth"), ("--library", "/")):
        if not any(arg == flag or arg.startswith(flag + "=") for arg in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
