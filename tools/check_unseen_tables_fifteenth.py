#!/usr/bin/env python3
"""P: Chinese OCR on captioned and uncaptioned tables.

One original per new TeX Live package, excluding A-O sources and SHA-256s.
Select and label before evaluating. These are 216 DPI simulated scans, a
targeted stress test rather than a random sample. Include simplified and
traditional characters, repeated tables, Chinese/Latin labels, numeric
cells, and a wide merged heading. Five controls cover a FAQ, circuits,
a math exam, a journal and calligraphy practice.

Use K's one-to-one IoU matching with no caption requirement. Coordinates
bound visible table content, rules and shading in top-left PDF points.
Exclude notes, neighboring code and the title artwork above the publishing
grid. Count wrapped cells as one row, including parenthetical annotations
in the traditional grid. Keep a blank second heading in punctstyles.
Transcribe selected exact cells at 1-based logical positions, joining
soft wraps. Empty caption strings indicate unnumbered grids.

    python tools/check_unseen_tables_fifteenth.py --prepare
    python tools/check_unseen_tables_fifteenth.py --run CLI --name baseline
    python tools/check_unseen_tables_fifteenth.py --check baseline
"""
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
LABELS = HERE / "unseen_fifteenth_bounds.json"
PAGES = json.loads(LABELS.read_bytes())

# Separate module globals keep K's reference set and runner unchanged.
_spec = spec_from_file_location("_fifteenth_external", HERE / "check_external_scan_tables.py")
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
    for flag, default in (("--root", ".build/v11-fifteenth"), ("--library", "/")):
        if not any(arg == flag or arg.startswith(flag + "=") for arg in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
