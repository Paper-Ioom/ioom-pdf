#!/usr/bin/env python3
"""Holdout J, a frozen continuation of the original TeX Live source draw.

Use the next eleven single-table pages with integer caption IDs from the
20261230 shuffle after I (candidate indices 27–42, excluding multiple
panels, multiple tables and decimal IDs). Third-page controls 7–11 include
columnar prose and two contents pages. Distinct sources and packages from
A–I. All selections, labels and bounds use the originals alone.

Bounds cover the body including its outermost rules and fills, measured at
216 dpi in PDF points from the top left. Omit legends and captions.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "tensor": ("latex/tensormatrix/tensormatrix.pdf", "605a79ee119451e12a8d6ea4e8d2cac62f3a854a4e39c8ac3ed9f20629005e38"),
    "prerex": ("latex/prerex/intro.pdf", "dc1e362bed0089158aa38ff2352c294e5d820fd4ee033a874223f3841d25452c"),
    "margin": ("latex/oststud/hsrstud-classes.pdf", "af85afb6a4044ff6b61f4c516ee78d6dc1d6792c433ca20cd8c89a2028a706ea"),
    "graph": ("generic/pst-2dplot/pst-2dplot-doc.pdf", "4663843bb497c4667cbe173bdbdee9e685dd4864b8cacff5a971f182a322e751"),
    "komavar": ("latex/komacv-rg/komacv-lco.pdf", "01f39b46b95451d14bd3c46c9cf6a1b1fbad9a44433904c99e2e326f9da12f9e"),
    "bibstyle": ("bibtex/babelbib/babelbib.pdf", "e9cff381862df0ef1a6cc598b0dfd503eac382c9791ce741f86d6604435dcd17"),
    "conic": ("generic/pst-bezier/pst-bezier-doc.pdf", "6aa3df5c57731f7dd79a51654ce070f001a9255c7ef882927abd86c234a5438c"),
    "make": ("support/latex-make/latex-make.pdf", "3c3cb54f0dbbc3b20d15d088b495b9087096ed9613a889192f1078f54747c743"),
    "dirs": ("luatex/luaotfload/luaotfload-latex.pdf", "f932849810e177a2c463a0bccface58fda9effb9b1eadc6ea0541adee918520a"),
    "extract": ("generic/memoize/memoize-doc.pdf", "141848124ee17d05ab674af55e82bc35760a72958acb130b5ef4d88956120622"),
    "invoice": ("latex/invoice-class/doc/invoice-class.pdf", "13cca11c62bb2aa7f0863b2142851e08a67f5471ee42ac0f109ecef1df2790dd"),
    "livees": ("texlive/texlive-es/archive/2017/texlive-es.pdf", "61e3d9897fc9aa52a8c93f1b1603826ebb52a17db7a0aaf89ccc6a60fb476a75"),
    "columns": ("latex/vwcol/vwcol.pdf", "b62f8e73de8ece87d945ee548a07aae0d1f98f0f3b87f59e13b89d9aab32a21b"),
    "access": ("latex/accessibility/accessibility-Anleitung-DE.pdf", "1f827a1708dc7ed7ee2fb6f46f7e9ef13f64c4898300b4d9d844c9dd8d0f4ade"),
    "mini": ("latex/minitoc/examples/mtc-art.pdf", "71168916fa875c91fb8fa3a750d9eb860325d1e78b920da27187df0752d37b4e"),
    "law": ("latex/jurarsp/jurarsp.pdf", "abc4974c086dd79755294a641217005c81a9b57288c10443b729d854943366c8"),
}


# Count logical rows, with shared column groups in bibstyle. The margin
# lists share one grid. In dirs the caption is at the top of the page and
# the OS/path listing below the search paths paragraph is the actual body.
# Keep each OS with its wrapped paths. In conic, a partial rule separates
# two alternatives in just the final column.
PAGES = {
    "tensor-1": {1: Reference(8, 3)},
    "prerex-11": {1: Reference(19, 2)},
    "margin-2": {1: Reference(5, 6)},
    "graph-2": {1: Reference(22, 4)},
    "komavar-3": {2: Reference(20, 6)},
    "bibstyle-6": {1: Reference(15, 4, ((1, 3, 2),), ((1, 1, 2), (1, 2, 2)))},
    "conic-12": {1: Reference(5, 3, rowspans=((4, 1, 2), (4, 2, 2)))},
    "make-4": {1: Reference(6, 4)},
    "dirs-24": {1: Reference(3, 2)},
    "extract-28": {1: Reference(5, 4, rowspans=((2, 1, 3),))},
    "invoice-1": {1: Reference(12, 2)},
    "livees-3": {},
    "columns-3": {},
    "access-3": {},
    "mini-3": {},
    "law-3": {},
}

# Exact row prefixes starting on logical row two. () skips a row, including
# placeholders underneath vertically merged cells.
VALUES = {
    "margin-2": {1: [
        ("huge", "45", "40", "small", "20", "20"), ("large", "35", "35", "tiny", "10", "20"),
        ("big", "30", "30", "minimal", "5", "20"), ("normal", "25", "30"),
    ]},
    "graph-2": {1: [
        ("xmin", "num", "0"), ("xmax", "num", "1"), ("ymin", "num", "0"), ("ymax", "num", "1"),
        ("xgriddiv", "num", "1"), ("ygriddiv", "num", "1"), ("gridstyle", "style", "solid"),
        ("gridcolor", "color", "gray"), ("gridwidth", "dimen", "0.5pt"),
    ]},
    "komavar-3": {2: [
        ("fromacadtitle", r"\acadtitle", "no"), ("fromaddress", r"\address", "yes"),
        ("fromaddresscity", r"\addresscity", "no"), ("fromaddressstreet", r"\addressstreet", "no"),
        ("fromemail", r"\email", "yes"),
    ]},
    "bibstyle-6": {1: [
        (), ("name", "Authors, editors"), ("lastname", "Lastnames of Authors, editors"),
        ("title", "All kinds of titles", r"\emph", r"\emph"), ("jtitle", "Title of journal articles"),
    ]},
    "conic-12": {1: [("Parabola",), ("Ellipse",), ("Hyperbola",)]},
    "make-4": {1: [("DVI",), ("PS", "DVI", "DVIPS"), ("PDF",), ("LUALATEX",), ("DVIPDF", "DVI", "DVIPDFM")]},
    "dirs-24": {1: [("Linux",), ("Mac",)]},
    "extract-28": {1: [
        ("internal", "perl", "extract=perl, or none", "memoize-extract.pl"), (), (),
        ("external", "any", "(extract=no)", "any"),
    ]},
    "invoice-1": {1: [
        (r"\waybill{}", "waybill number"), (r"\shippingdate{}",), (r"\carrier{}", "name of the freight carrier"),
        (r"\destination{}", "destination country"), (r"\toaddress{}", "Destination address"),
    ]},
}


_spec = spec_from_file_location("_holdout_j", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), tenth_scorer=suite.digest(Path(__file__)),
                tenth_bounds=suite.digest(Path(__file__).with_name("unseen_tenth_bounds.json")))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v08-tenth"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
