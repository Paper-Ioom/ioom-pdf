#!/usr/bin/env python3
"""Holdout M, a source-only continuation of the TeX Live draw for I/J/L.

Use the same 20261230 shuffle. From indices 89–107 omit multiple tables
or panels (90/98/100/104), the related conic example (91), ambiguous row
groups (95/96), decimal IDs (101/102) and a cell referencing another grid
(105). Add three targeted examples of repeated headings, a tiny grid next
to a diagram and a narrow table in two-column text (116/126/128). This
sample is designed to exercise difficult layouts.

Resume third-page controls after candidate 99. Keep N25/27/28 with code,
running text and a piecewise expression, skipping potential columnar lists
N23/24/26. No shared editions or TeX packages with A–L. Body bounds use
top-left PDF points measured at 216 dpi with outer rules and shading, but
exclude captions, continuation notices and other diagrams.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "arm": ("generic/armenian/manual-e.pdf", "1b92f3ef65bb08bbc5983b1abc932ca425a5e5fb081be1b026f83e7353ac6b59"),
    "numbers": ("latex/dimnum/dimnum.pdf", "a88def9cefd70f0aa65cce12862092411700bd510af7b500067e71f7ef6ec7be"),
    "aliases": ("latex/emo/emo.pdf", "21965d8419daa1842a90d6269941535d3b3263f66831db267b6e9110b12b58cc"),
    "picture": ("generic/pstricks/pst-news05.pdf", "9c1bc4508f719e4abc36c8ba5cb1640d4b8fc501067094127275c276a1c8ff55"),
    "lua": ("luatex/lualibs/lualibs.pdf", "cda4074b8b7e63defe618b5aa11d9b87343f0ff70b54d32491025217d13eb6d4"),
    "tango": ("lualatex/tango/tango-en.pdf", "572477632e26f1d22d5c4b0c8fa7d67bc92f4df843d059fdda9924c6616db45c"),
    "bfh": ("latex/bfh-ci/DEMO-BFHPub.pdf", "dd78353dfedf0b4bd05a3c947790f1126829e33956709ce01f11006c7afff864"),
    "points": ("latex/fontsize/fontsize.pdf", "c382783b0a5aac891c6b87cfd659243c69b9376ca2c62aee90beda1a1565c911"),
    "timeline": ("latex/chronos/chronos-imp.pdf", "083999d49f1a64fdb1b28fd17b0b3db60b548a799f0c6b181189a116207fc05a"),
    "slides": ("latex/ha-prosper/HA-prosper.pdf", "60b53209a3204efe4274220afc76e12318a38b40e8d0ef1279f7624e7ce035ec"),
    "truth": ("latex/askmaps/askmaps.pdf", "c9c6e91776fedc23083b7e397f200ccefdb739baa2f5e9f19a91d5595baf8e20"),
    "inset": ("latex/grid/grid.pdf", "a1d64990f22f4d713cdcabd53406cb58cf88546f04b3357ac28a14be3e52d9f3"),
    "syntax": ("latex/hereapplies/hereapplies-doc.pdf", "ef9faaf62cc0b01fd03ef5eca648ae63e1dfcea26efdaf7ff1e51b537cd5aff8"),
    "review": ("latex/biblatex-chicago/cms-trad-sample.pdf", "db56c7c9d39adaf6335bdbaf9b5e910f9d4085f82b06a7c6125fce3788b04794"),
    "integer": ("latex/intcalc/intcalc.pdf", "4875cde20ccaf2bbeeae017eb05474b9ca1883c4d85a8faaa24808a8a3989e16"),
}

# Points pairs each font size with a second line of spacing measurements
# under the same name. In timeline, Defaults covers Levels through Arrow.
# Keep the wrapped Timeline Year Style label together. For continuing tables
# count just the visible fragment. Empty maps denote negative controls.
PAGES = {
    "arm-2": {1: Reference(10, 8)},
    "numbers-2": {1: Reference(4, 3)},
    "aliases-4": {1: Reference(48, 2)},
    "picture-4": {1: Reference(3, 3)},
    "lua-3": {1: Reference(18, 3)},
    "tango-2": {1: Reference(5, 2)},
    "bfh-6": {1: Reference(3, 3)},
    "points-6": {1: Reference(32, 10, rowspans=tuple((r, 1, 2) for r in range(1, 32, 2)))},
    "timeline-18": {1: Reference(22, 7, ((1, 3, 5),), ((1, 1, 2), (1, 2, 2)))},
    "slides-4": {1: Reference(4, 4)},
    "truth-3": {1: Reference(5, 3)},
    "inset-1": {1: Reference(3, 3)},
    "syntax-3": {},
    "review-3": {},
    "integer-3": {},
}

# Prefixes of logical rows starting with row two. Skip continuations with ().
VALUES = {
    "arm-2": {1: [
        ("Բ բ", "b", "Լ լ", "l", "Ն ն", "n", "Ր ր", "r"),
        ("Գ գ", "g", "Խ խ", "x", "Շ շ", "sh", "Ց ց", "c"),
    ]},
    "numbers-2": {1: [("Abbe number", "V"), ("Activity coefficient", "γ"), ("Albedo", "α")]},
    "aliases-4": {1: [
        ("a-button-blood-type", "a-button"), ("ab-button-blood-type", "ab-button"),
        ("b-button-blood-type", "b-button"), ("o-button-blood-type", "o-button"),
        ("bust-in-silhouette", "bust"), ("busts-in-silhouette", "busts"),
        ("flag-european-union", "eu"), ("globe-showing-americas", "globe-americas"),
    ]},
    "picture-4": {1: [("shift", "vertical shift", "0"), ("showgrid", "show grid", "false")]},
    "lua-3": {1: [
        ("lualibs-lua.lua", "l-lua.lua", "compatibility"),
        ("lualibs-package.lua", "l-package.lua", "Lua file loaders"),
        ("lualibs-lpeg.lua", "l-lpeg.lua", "patterns"),
        ("lualibs-function.lua", "l-function.lua", "defines a dummy function"),
    ]},
    "tango-2": {1: [(), ("no-statement",), ("no-hyperref",), ("no-indent/indent",)]},
    "bfh-6": {1: [("Content 11", "Content 12", "Content 13"), ("Content 21", "Content 22", "Content 23")]},
    "points-6": {1: [
        (), (r"\tinyr", "4.33", "4.60", "4.88", "5.15", "5.42", "5.69", "5.96", "6.23", "6.50"),
        (), (r"\tinyrr", "4.67", "4.96", "5.25", "5.54", "5.83", "6.13", "6.42", "6.71", "7.00"),
        (), (r"\tinyrrr", "5.00", "5.31", "5.63", "5.94", "6.25", "6.56", "6.88", "7.19", "7.50"),
    ]},
    "timeline-18": {1: [
        (), (), ("cronoleg", "on line", "10:10"), ("date centric", "[on line]"),
        ("lavender menace", "on line", "3:3"), ("modern", "on line", "3:3"),
        ("rainbow serif", "on line", "3:3"), ("serif on line", "on line", "3:3"),
    ]},
    "slides-4": {1: [
        ("3.7x", "0.09", "3.8", "0.10"), ("3.9", "0.11", "4.0", "0.12"), ("4.11", "0.13", "4.2", "0.13"),
    ]},
    "truth-3": {1: [("0", "0", "1"), ("0", "1", "0"), ("1", "0", "1"), ("1", "1", "1")]},
    "inset-1": {1: [("Left", "Center", "Right"), ("Start", "Middle", "End")]},
}


_spec = spec_from_file_location("_holdout_m", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), twelfth_scorer=suite.digest(Path(__file__)),
                twelfth_bounds=suite.digest(Path(__file__).with_name("unseen_twelfth_bounds.json")))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v09-twelfth"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
