#!/usr/bin/env python3
"""Holdout H, frozen numbered tables and negative controls from TeX Live 2026.

Source selection used the original PDF text and printed page only. Verify
package names and file digests against A–G with test_unseen_tables_eighth.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "below": ("latex/combelow/combelow.pdf", "4d2a0456e91ef69df97e5bbb90991b2b1aae837694786662354e619e67c6b942"),
    "cite": ("latex/biblatex-apa/biblatex-apa-test.pdf", "ba90222a2bedcf5ce857f4397308c4f66673cd75a65de5160a30146d659ed90f"),
    "slopes": ("latex/pmgraph/pmgraph.pdf", "918b900f9da6c9b76610cbe02382722f641637a73609c3228e317a8434598768"),
    "addr": ("latex/directory/directory.pdf", "35810d727947ce3647723049dd7c2b98b2dee5ff13fe8a3b8b41544082c3890b"),
    "license": ("latex/cclicenses/cclicenses_short.pdf", "0da1fff33819a45963895c11e1e1dc5492233f118ae4745a767aff8db15f24a0"),
    "types": ("latex/mdwtools/mdwtab.pdf", "282ede7e8f098da2f77f4cc63b3b31723e45c669aecd218c29b83f7dbe24d078"),
    "conf": ("latex/active-conf/active-conf.pdf", "af439f131460b31a128c74f465ca5103abb2b155d92e76279e7248c9449c0cab"),
    "cache": ("latex/cachepic/cachepic.pdf", "90d3408985032923a0c4e69287b7429692a5a2980c1f77b9821d7771d0f75e9e"),
    "side": ("latex/sidenotes/caesar_example.pdf", "20589baefa9a8298739950db976231bafdfbd498521b74d8802f4c2c8a1f36d7"),
    "poly": ("latex/polynom/polynom.pdf", "0dd27f4c6e7a15901bb47058080b0fe7c1bb202d0136835e9970ff6e490d7ae1"),
    "box": ("latex/minibox/minibox.pdf", "83ee68490537782e5b10394d2983a55bd3a483e3a21b975c29ada3d4f86ff22c"),
    "back": ("latex/background/background.pdf", "eaba99745a1c8554e95bbe6e6c50ef7898699e0ced74b55688ffd1094f5c0bdf"),
    "integral": ("latex/bigints/bigints.pdf", "d69be503c5dfc452d28377ecb21f188896ff052818e7b0794c749547dfaceb2f"),
    "tool": ("latex/etoolbox/etoolbox.pdf", "e2dac554667ab096511224035127bc5e90cf8c5fe2f844cb8b4e320b3013526b"),
    "algo": ("latex/algorithm2e/algorithm2e.pdf", "92de3fb38f6f157cfccbf126caf19d875f1491aca4953755fe39aae1bd57e8ca"),
    "verbs": ("latex/fancyvrb/fancyvrb-doc.pdf", "26fbb4bb3b70e510fbd473fe11c185b4f90f6146b2ea7c4322a4707ccc48eee4"),
}


# Logical rows follow the printed entries, not wrapped baselines. In types-7
# the two full-width group titles belong to Table 1. The unnumbered array
# below the footnote is a separate example. The three widths on side-11
# have distinct captions, including the narrow table in the page margin.
PAGES = {
    "below-2": {1: Reference(8, 2)},
    "cite-6": {1: Reference(7, 3)},
    "slopes-2": {1: Reference(4, 6)},
    "addr-13": {1: Reference(34, 4)},
    "license-1": {1: Reference(6, 3)},
    "types-7": {1: Reference(19, 2, ((1, 1, 2), (12, 1, 2)))},
    "conf-4": {1: Reference(4, 4)},
    "cache-2": {1: Reference(9, 2)},
    "side-11": {1: Reference(2, 3), 2: Reference(2, 9), 3: Reference(2, 13)},
    "poly-4": {5: Reference(2, 2), 6: Reference(3, 2)},
    "box-2": {1: Reference(10, 2)},
    "back-4": {1: Reference(14, 3)},
    "integral-3": {1: Reference(11, 3)},
    "tool-2": {}, "algo-3": {}, "verbs-6": {},
}

# Literal prefixes of data rows, starting at logical row two.
VALUES = {
    "cite-6": {1: [("One author",), ("Two authors",), ("Three or more authors",)]},
    "license-1": {1: [(r"\cc",), (r"\ccby",), (r"\ccnc",), (r"\ccnd",), (r"\ccsa",)]},
    "types-7": {1: [("Name", "Meaning"), ("l",), ("c",), ("r",)]},
    "conf-4": {1: [("1", "4", "7", "10"), ("2", "5", "8", "11"), ("3", "6", "9", "12")]},
    "cache-2": {1: [("pdf",), ("eps",), ("all",), ("multi",), ("tight",), ("notex",), ("nopic",)]},
    "side-11": {
        1: [("0.50", "0.47", "0.48")],
        2: [("0.50", "0.47", "0.48", "0.50", "0.47", "0.48", "0.60", "0.39", "1.00")],
        3: [("0.50", "0.47", "0.48", "0.50", "0.47", "0.48", "0.60", "0.39", "1.00", "0.50", "0.47", "0.48", "0.60")],
    },
    "back-4": {1: [("pages",), ("firstpage",), ("placement",), ("contents",), ("color",)]},
    "integral-3": {1: [(r"\bigint",), (r"\bigints",), (r"\bigintss",)]},
}


_spec = spec_from_file_location("_holdout_h", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), eighth_scorer=suite.digest(Path(__file__)))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v07-eighth"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
