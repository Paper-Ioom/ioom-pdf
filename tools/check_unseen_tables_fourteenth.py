#!/usr/bin/env python3
"""O: Chinese table captions under mixed-script and numeric layouts.

Select one page per new public TeX Live package after excluding A-N sources.
This is a targeted sample, chosen from originals before any O predictions.
All positive pages have Chinese 表 labels. Numeric pages stress symbols,
multiple scales and sparse regression entries. Mixed pages combine Chinese
and Latin text or commands. Controls include two lists of tables, margin
labels and a numbered installation guide. All scans are simulated at 216 DPI.

Use K's unmodified caption-independent scoring. Boxes from the top left in
PDF points include rules and ink, excluding captions, notes and marginalia.
Each printed data line in the regression is a row. Treat the diagonal stub
as one cell and the upper parameter heading as spanning two columns.
Captions are transcribed for diagnostics only. Only selected exact cell
strings are scored. Coordinates use one-based logical rows and columns.

    python tools/check_unseen_tables_fourteenth.py --prepare
    python tools/check_unseen_tables_fourteenth.py --run CLI --name baseline
    python tools/check_unseen_tables_fourteenth.py --check baseline
"""
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
LABELS = HERE / "unseen_fourteenth_bounds.json"
PAGES = json.loads(LABELS.read_bytes())

# Separate module globals keep K's reference set and runner unchanged.
_spec = spec_from_file_location("_fourteenth_external", HERE / "check_external_scan_tables.py")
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
    for flag, default in (("--root", ".build/v10-fourteenth"), ("--library", "/")):
        if not any(arg == flag or arg.startswith(flag + "=") for arg in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
