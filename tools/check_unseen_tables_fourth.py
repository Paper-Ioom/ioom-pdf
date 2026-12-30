#!/usr/bin/env python3
"""Holdout D. Independent journal and conference samples, manuals and a chart example.

Run --prepare once per root. Then --run PATH --name baseline and --run PATH --name
candidate. Use --check NAME to verify each saved run against the frozen manifest.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


# TeX Live 2026 doc/latex. Examples are not measurements from research studies.
# Select only one version of each repeated sample (e.g. bar chart vs pie chart).
SOURCES = {
    "pmlr": ("jmlr/pmlr-sample.pdf", "9a979ba5ef59d876b186ac941b00ed4b01cf2ac102482f571e6fb4b29f44a9c3"),
    "proc": ("confproc/example/papers/p_001.pdf", "c6224e51bbd7931827556abc42057faf49023aa29995b0d027b9968b342d7746"),
    "marks": ("datatool/samples/sample-barchart.pdf", "b0c87e3b167e2315034d9d2ca7660b52589c70e9357ee4e140c1b903335bbdeb"),
    "spie": ("spie/article.pdf", "905d4e4927bde380686b3ec29e8c85e8f41db103416f081be880450564d23f2e"),
    "apa": ("apa7/samples/shortsample.pdf", "cabe91da4a09790ec3fac62d493e4bab94646d04c70ff6eb211bf90c340faa54"),
    "tufte": ("xtufte/sample-book.pdf", "5b87e0204ca459cd16035b25d489702657d88c49853d95afd510d5a7ec81b2b7"),
    "stats": ("cjs-rcs-article/cjs-rcs-article.pdf", "ace021ffb45da8fca501340b6d981294f615a86b4db969643801a6836beb01c2"),
    "nano": ("beilstein/BJNANO_Technical_Handbook.pdf", "f2056ff325868ae612feb3b113880ae69b3369c8f211bcc103b542ec15b12811"),
    "phil": ("resphilosophica/rpsample.pdf", "9c45a0005b9594cf423b87c225a207731ba174cdd95d1e92808ef4e1c3799fe6"),
    "power": ("ieeepes/ieeepes_doc.pdf", "897572314b17263fc1d29539b1559d33bf85c3fdbf44ff2a0a844ffc9c91cc38"),
    "hep": ("hep-paper/hep-paper-documentation.pdf", "f80358ddf818428280047ee8d32fd00b093f9086db78a686aa4a3231e76e56ee"),
}


# One-based pages with all their numbered tables. Logical header rows count
# once each, even if a heading wraps. In the two grouped headings only the
# intermediate column group has a spanning label. The outer header labels
# are top-aligned with empty slots in the next row. Exclude notes and legends.
PAGES = {
    "pmlr-5": {4: Reference(5, 2), 5: Reference(5, 2)},
    "proc-1": {1: Reference(5, 2)},
    "marks-1": {1: Reference(7, 6)},
    "spie-1": {1: Reference(8, 2)},  # No header.
    "apa-1": {1: Reference(5, 4, ((1, 2, 2),))},
    "tufte-19": {1: Reference(11, 4), 2: Reference(6, 3), 3: Reference(5, 3)},
    "tufte-24": {4: Reference(6, 2)},
    "tufte-30": {5: Reference(9, 2)},
    "stats-8": {6: Reference(8, 4), 7: Reference(9, 2)},
    "nano-5": {2: Reference(7, 2), 3: Reference(3, 2), 4: Reference(4, 2)},
    "nano-8": {5: Reference(11, 6, ((1, 2, 5),))},
}
PAGES.update({f"{name}-{page}": {} for name, pages in {
    "phil": (1, 2, 3), "power": (1, 2, 3, 5), "hep": (2, 3),
}.items() for page in pages})


# Upper-left rectangles starting at row two. Empty tuples skip a row.
# Decimal strings include printed precision without typographic digit grouping.
# Every selected position requires the entire grid to pass shape and spans.
VALUES = {
    "pmlr-5": {
        4: [("Data1", "0.12345"), ("Data2", "0.67890"), ("Data3", "0.54321"), ("Data4", "0.09876")],
        5: [("Data1", "0.12345"), ("Data2", "10.6789"), ("Data3", "50.543"), ("Data4", "200.09876")],
    },
    "marks-1": {1: [
        ("Jane", "Brown", "75", "84", "80", "80"),
        ("John", "Smith, Jr", "68", "57", "72", "66"),
        ("Zack", "Watts", "32", "43", "49", "41"),
        ("Hillary", "Rix", "87", "88", "86", "87"),
        ("Zöe", "Adams", "52", "48", "57", "52"),
        ("Andy", "Brown", "42", "52", "54", "49"),
    ]},
    "apa-1": {1: [(), (), ("Probabilistic", "80", "20*", "200")]},
    "tufte-19": {1: [
        (r"\tiny", "5", "6"), (r"\scriptsize", "7", "8"), (r"\footnotesize", "8", "10"),
        (r"\small", "9", "12"), (r"\normalsize", "10", "14"), (r"\large", "11", "15"),
        (r"\Large", "12", "16"), (r"\LARGE", "14", "18"), (r"\huge", "20", "30"),
        (r"\Huge", "24", "36"),
    ]},
    "tufte-30": {5: [(), (), (), ("Section", "1"), ("Subsection", "2"), ("Subsubsection", "3"),
                     ("Paragraph", "4"), ("Subparagraph", "5")]},
    "stats-8": {7: [(s,) for s in "R SAS SPSS Stata Python Julia C C++".split()]},
}


# Reuse the frozen runner without changing the reference data of other suites.
_spec = spec_from_file_location("_holdout_d", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
_base_score = suite.score_page


def rubric():
    return dict(_base_rubric(), fourth_scorer=suite.digest(Path(__file__)))


def score_page(stem, doc):
    counts = _base_score(stem, doc)
    merged = any(ref.colspans or ref.rowspans for ref in PAGES[stem].values())
    # Both pages with merged cells have exactly one table.
    counts["merged_targets"] = int(merged)
    counts["merged_shape"] = counts["shape"] if merged else 0
    counts["merged_span"] = counts["span"] if merged else 0
    return counts


suite.rubric, suite.score_page = rubric, score_page


if __name__ == "__main__":
    if not any(a == "--root" or a.startswith("--root=") for a in sys.argv[1:]):
        sys.argv.extend(["--root", ".build/v06-unseen/fourth"])
    suite.main()
