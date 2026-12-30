#!/usr/bin/env python3
"""Holdout C. TeX Live 2026 documentation, sample article and published papers.

Use --prepare once, then --run PATH --name baseline and --run PATH --name candidate.
Recheck with --check NAME. Runs share an immutable manifest in .build/v06-unseen.
Keep the input scans alongside both runs for digest verification.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


# Relative to the TeX Live doc/latex folder. Use locally installed originals.
SOURCES = {
    "ald": ("ualberta/03_References/Reference_PDFs/Aldrich2017-OSM_Classic_an_Optical_Imaging_Technique_for_Accurately_Determining_Strain.pdf", "97af0249ef0f127270c6876972b85dbc4d2d2d45e45784422c13aa2a5518f36f"),
    "tug": ("multibibliography/tug-paper.pdf", "052902b8a388b47356ef239f6b822ce52275940c1bdb3d73ce9714152292ac32"),
    "bio": ("biocon/manual.pdf", "1bdb92addadfb483e5be1b9b1583ba78d988634a3aced20cdc571534577b4458"),
    "aas": ("aastex/aastex701-sample.pdf", "b79307f65f25d093ac2ab13c9cdb0ae476eb39323f7d273b728fe5b441e0aa18"),
    "chemnum": ("chemnum/chemnum_en.pdf", "6023bb424c7034fdd2db3db57e40f731a6466b39e313264ec0f43526e2c97e19"),
    "formula": ("chemformula/chemformula-manual.pdf", "8ac3ab0d24094c03e2394caa54d1b9416f0f71d3138d9013a1550c313c85b0ea"),
    "chem": ("chemmacros/chemmacros-manual.pdf", "1d819954137ffed9799d8879c418854e530938d9b6e276a71420a3b01902b0fd"),
    "greek": ("chemgreek/chemgreek_en.pdf", "a907679c242a5b2746b73bf32700420916a9d579da1f6222303d224b37780012"),
    "quotes": ("csquotes/csquotes.pdf", "deba3e585784b7ec793caa0371693d058a384665ba13d1e5330fb81da6d54757"),
    "poly": ("polyglossia/polyglossia.pdf", "54516d0554b3bcc8b8c376f1290965dde7af876b1ad34a601a6852eb607b8e58"),
    "font": ("mathfont/mathfont-user-guide.pdf", "5dc86db1e84defacaa352989ef03207613a102472f5fa72568693f106cbf70f2"),
    "patent": ("uspatent/PatentApplicationGuide.pdf", "c82cbe02115cbc68b5cba640c2eeca109d7bba9e661c9c9d657104ba6286b464"),
    "causal": ("causets/causets.pdf", "4ec7e67f6d0693533885e4c3bc8f4e207f29a22003ff2e43b928585ee1c451b3"),
    "symbols": ("milsymb/milsymb.pdf", "643b7b113d8649463e1d0e8c848c244408df0754eb52bdd455b3cf47276f5414"),
}


# One numbered table per positive page. Include header rows and blank cells,
# exclude notes below the bottom rule. Continued prose in a cell is one row.
# Span triples are one-based (row, column, extent). The patent examples have
# nested vertical groups. Symbols and quotes include rotated column headings.
PAGES = {
    "aas-6": {2: Reference(15, 4)},
    "formula-11": {1: Reference(9, 3)},
    "chemnum-22": {1: Reference(14, 3)},
    "chem-12": {1: Reference(5, 4)},
    "chem-13": {2: Reference(2, 9)},
    "chem-40": {3: Reference(10, 3)},
    "chem-69": {5: Reference(5, 3)},
    "greek-6": {1: Reference(12, 2)},
    "greek-8": {2: Reference(25, 4)},
    "quotes-3": {1: Reference(23, 2)},
    "quotes-18": {2: Reference(19, 2)},
    "quotes-19": {3: Reference(17, 4)},
    "quotes-20": {4: Reference(5, 22, ((1, 2, 21),))},
    "quotes-21": {5: Reference(8, 22, ((1, 2, 21),))},
    "quotes-32": {6: Reference(7, 4, ((1, 1, 2), (1, 3, 2)))},
    "poly-7": {2: Reference(36, 3)},
    "poly-36": {5: Reference(5, 2)},
    "font-2": {1: Reference(4, 3)},
    "font-3": {2: Reference(15, 3, rowspans=((2, 3, 6), (8, 3, 8)))},
    "font-4": {3: Reference(25, 4)},
    "font-7": {5: Reference(9, 5)},
    "font-10": {6: Reference(3, 3)},
    "font-12": {7: Reference(8, 3, rowspans=((3, 3, 5),))},
    "patent-26": {1: Reference(9, 3, rowspans=((2, 1, 4), (6, 1, 4)))},
    "patent-27": {2: Reference(19, 4, rowspans=(
        (2, 1, 3), (5, 1, 3), (8, 1, 3), (11, 1, 3), (14, 1, 3), (17, 1, 3),
        (2, 2, 9), (11, 2, 9)))},
    "causal-3": {1: Reference(4, 3)},
    "symbols-8": {2: Reference(14, 13, ((1, 2, 12),), ((1, 1, 2),))},
    "symbols-11": {4: Reference(8, 2)},
    "symbols-49": {17: Reference(11, 7, ((1, 1, 7),))},
}

# Independent documents for controls. Includes equations, plots, screenshots,
# diagrams, numbered lists, code, two-column text and references.
PAGES.update({f"{name}-{page}": {} for name, pages in {
    "ald": range(2, 7), "tug": range(1, 5), "bio": (1, 2),
}.items() for page in pages})


def column(words):
    return [(s,) for s in words.split()]


# Exact strings in specified data cells starting at row 2, column 1.
# An empty tuple skips the row. A missing table always loses every position.
VALUES = {
    "aas-6": {2: [(str(n),) for n in range(1, 15)]},
    "formula-11": {1: column("single double triple dotted deloc tdeloc")},
    "chemnum-22": {1: column("English American German French Spanish Italian Catalan "
                             "Portuguese Dutch Danish Swedish Finnish Norwegian")},
    "chem-40": {3: column("mass volume fraction amount equiv purity concentration solvent solution-name")},
    "greek-6": {1: column("default var-default textgreek upgreek newtx kpfonts pxgreeks "
                         "mathdesign fourier textalpha fontspec")},
    "poly-36": {5: [("classic", "classic"), ("medieval", "modern"),
                    ("modern", "modern"), ("ecclesiastic", "modern")]},
    "font-4": {3: column("upper lower diacritics greekupper greeklower digits operator "
                         "delimiters radical symbols bigops")},
    "patent-26": {1: [("1", "Name", "VisioDrawing"), (), (), (), ("2", "Name", "TpXDrawing")]},
    "causal-3": {1: column("1 2 3")},
    "symbols-11": {4: [("assault command post", "ASLT"), ("command group", "CMD"),
                       ("forward command post", "FWD"), ("main command post", "MAIN"),
                       ("rear command post", "REAR"), ("tactical operations centre", "TOC"),
                       ("tactical command post", "TAC")]},
}


# The frozen A runner reads module globals. Instantiate a private copy so
# callers can score A and C in the same process without changing A's labels.
_spec = spec_from_file_location("_holdout_c", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_score = suite.score_page
_base_rubric = suite.rubric


def rubric():
    return dict(_base_rubric(), third_scorer=suite.digest(Path(__file__)))


def score_page(stem, doc):
    counts = _base_score(stem, doc)
    merged = any(r.colspans or r.rowspans for r in PAGES[stem].values())
    counts["merged_targets"] = int(merged)
    counts["merged_shape"] = counts["shape"] if merged else 0
    counts["merged_span"] = counts["span"] if merged else 0
    return counts


suite.rubric, suite.score_page = rubric, score_page


if __name__ == "__main__":
    if not any(a == "--root" or a.startswith("--root=") for a in sys.argv[1:]):
        sys.argv.extend(["--root", ".build/v06-unseen"])
    suite.main()
