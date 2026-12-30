#!/usr/bin/env python3
"""N: Chinese documents and system manuals, frozen before parser evaluation.

Select one page per new source, excluding earlier packages and editions.
Screen public TeX Live docs for Chinese captions and Chinese prose, and
mandoc pages for tbl rules. Keep varied, visually unambiguous originals,
including a list of tables and ruled paper as negatives. This purposive
sample uses 216 DPI simulated scans, not physical scans.

Use K's unmodified caption-independent scoring. Boxes in top-left PDF points
cover ink and rules without captions. Count the shared-rule campus grid as a
single table with two header rows at positions 1 and 4. Score separately
framed font panels as two tables. Wrapped labels count as one row, including
the fields in the ASCII packet header. Checks use exact 1-based cell text.

    python tools/check_unseen_tables_thirteenth.py --prepare
    python tools/check_unseen_tables_thirteenth.py --run CLI --name baseline
    python tools/check_unseen_tables_thirteenth.py --check baseline
"""
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
LABELS = HERE / "unseen_thirteenth_bounds.json"
PAGES = json.loads(LABELS.read_bytes())

# Separate module globals keep K's reference set and runner unchanged.
_spec = spec_from_file_location("_thirteenth_external", HERE / "check_external_scan_tables.py")
external = module_from_spec(_spec)
_spec.loader.exec_module(external)
suite = external.suite
external.LABELS = LABELS
external.PAGES = suite.PAGES = PAGES
score_page = external.score_page
_base_rubric = external.rubric


def rubric():
    frozen = _base_rubric()
    frozen["digests"][Path(__file__).name] = suite.digest(Path(__file__))
    return frozen


external.rubric = suite.rubric = rubric
suite.__doc__ = __doc__

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v10-thirteenth"), ("--library", "/")):
        if not any(arg == flag or arg.startswith(flag + "=") for arg in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
