#!/usr/bin/env python3
"""Holdout L, continuing the TeX Live 2026 draw used for I and J.

Take candidate indices 43–88 of the 20261230 shuffle in order, one page
per package. Keep a single captioned grid with an integer ID, including
wrapped lists, nested spans, partial tables, slides and sparse matrices.
Exclude decimal IDs (46/48/50/53/59/60/62/67/73/83/85), symbol charts or
panels (43/47/52/58/80), multiple tables (65/69/72/77/79/86), a caption
without a body (70), and a rotated example (84).

Extend the same third-page controls from N12 through N22, resuming the
draw after candidate 54 for N15 onward. N12 repeats a source from I.
Omit N17/N19/N21 for ambiguous lists or grids. Check all editions and
package names against A–J. Use only the original pages to assign labels.
Bounds in top-left PDF points cover visible table bodies including rules,
measured at 216 dpi. Exclude captions, notes and unrelated diagrams.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "key": ("latex/keycommand/keycommand.pdf", "5e344bfe3450c70079eb504008f2b12bbf0e2a9d2e298d1a1c732c46dc5725a2"),
    "greek": ("latex/begingreek/begingreek.pdf", "1fb90ebdff4bf132be3d7d8b4bc35e35350447b89358960f98baaa174d169d8e"),
    "train": ("latex/thubeamer/thubeamer-example-en.pdf", "2f6a4a40452e432f3dd5f785ec010b0ea28bfddef53e8f6bb457375e81439476"),
    "size": ("latex/fontscale/fontscale.pdf", "5480cba1589a46d0ac61182cb711f0b3eefafc1d6a2c861b76ca9d47f08f86b8"),
    "complex": ("lualatex/luacomplex/luacomplex.pdf", "58400971a189c651ebd4231b34d60ef32eb34c1de527de978aa24b14ba0b752e"),
    "bib": ("latex/bibleref-french/bibleref-french-francais.pdf", "267721108842c3923934079879fc0b0fdec23950d70276cd75b2fbcbef996d12"),
    "chassis": ("latex/ftc-notebook/example-notebook.pdf", "4a05edb4a9d0ce6fe84d147822a5a536de375fcd9c856222a9a616fe019c9590"),
    "circle": ("latex/ebezier/ebezier.pdf", "1485d6273f798a231e2aedf276a9e129e2fd5f4efc99e7c8b84ae0373c557613"),
    "patch": ("latex/hopatch/hopatch.pdf", "09b8a9a94a3c136c87d1233cfd3fb79724516b98b813ceadcb6cb543534d0c7e"),
    "family": ("fonts/fontinst/manual/fontinst.pdf", "6afaea386532cd0a0b2d5d23782aea0650f7bf7573a8047eb7c386f9979dd402"),
    "grade": ("latex/grading-scheme/grading-scheme.pdf", "d637ba4dce7d3bb027c408325321dd0e56daecfc684bf5bfeaea824a65712eab"),
    "catalan": ("generic/babel-catalan/catalan.pdf", "04e9b53894d1237c96e576bf26a732ca63bfe76195ddebb22bd35861e5feb17c"),
    "smile": ("latex/emoji/emoji-doc.pdf", "5b7f8b6fba011d685650d183a8469f90f14b31556c18e9b7d10f114b9a336b3a"),
    "cite": ("bibtex/apacite/apacite.pdf", "c481b0b37cfee6aabf7d2a1785ab67b6bfe252803b523d893144a2936f3f98cb"),
    "toc": ("latex/tocloft/tocloft.pdf", "bd11f53f52b651329c0e48d2d895e813e26d915dacf5892fa94b05337cc4bdff"),
    "german": ("latex/translations/translations-manual.pdf", "7b3b1399dd1522e817dfd97136329747d96616645e8dfea7a439c8ba530fd0a4"),
    "fraction": ("latex/moodle/moodle.pdf", "3439bc3d7c47412143fa0f0a17816a1d33370066ad8a3b64b07b9f66e7316c77"),
    "example": ("latex/visualfaq/visualFAQ.pdf", "f7c5f861a5b12e6d7e3d77818e9f828edb72c43f249040ff37c76574b4e8cedf"),
    "section": ("xelatex/unisugar/unisugar.pdf", "56507e3464a1f377dea09b27600ebc7f8b1e3c867f0846e7ad25e5f2a9c260b2"),
    "cost": ("latex/quicktype/QuicktypeSample.pdf", "5d2ff02500fd0102bd1b5a182b92f6479b78043567d8d1765fb6ec839b5b1874"),
    "scopes": ("latex/zref-clever/zref-clever-doc.pdf", "63300ddabb8962db38f58bba30c58cdf347874caba967348389d490984edd091"),
    "block": ("latex/schemabloc/schemabloc.pdf", "8d0471cfdb1272e983c96b829e16bb439dd412d54b4d326ffe807851eeea1074"),
    "jfm": ("luatex/evangelion-jfm/Eva-JFM_doc-sc.pdf", "0c442547fe6f919f1ad53fd1a16aecba7bb4928d856a7918febd5a9ed80a5034"),
    "math": ("fonts/notomath/notomath-doc.pdf", "180665e700293e53c2eb4cae7bc3a197b32f8693e764ab1af9b40ae0feba484b"),
    "patgen": ("generic/knuth-pdf/other/patgen.pdf", "b28f14fba9818224b29eec0083180fb5fa92c5741b1ed672d53386f73d95f605"),
    "code": ("latex/bibtopic/bibtopic.pdf", "8eb57cd6bdf8f095c81ba86d218660604c785421523f017217422d993ec0838f"),
    "install": ("latex/oberdiek/stackrel.pdf", "43720cb4f2c348c50fb871749ec9ebd145cf61e4640d16f9215d552dda3b9cb7"),
    "thai": ("latex/lshort-thai/lsh132.pdf", "124c1cd829f5b0045bad637eb4ff20f1736cc4c1dbb312a2a3cbbb3bc9da2a88"),
    "contents": ("texlive/texlive-zh-cn/texlive-zh-cn.pdf", "7a60a115c1a96171da043bf6ecc1688b6ab8836ecea91438bcb172b012af4d79"),
}


# In grade the four nested scoring operators precede the task and points.
# Section headings consume all remaining slots. Each numeric score occupies
# its own last column, including the two shallow tasks at the top.
GRADE = Reference(
    16, 6,
    colspans=((1, 2, 4), (2, 2, 4), (3, 3, 4), (4, 4, 3), (9, 4, 3), (13, 4, 3)),
    rowspans=((1, 1, 16), (3, 2, 14), (4, 3, 9), (5, 4, 4), (10, 4, 3), (13, 3, 4), (14, 4, 3)),
)

# Count logical records including headers, keeping lists and wrapped prose
# inside their cells. Family has two ruled body bands of font lists. German
# stops at the rule before "continues". Scopes has three heading lines and
# 24 options, but blank stubs do not uniquely determine the vertical spans.
# Block alternates symbol and code records under two shared group headings.
PAGES = {
    "key-6": {1: Reference(4, 4)},
    "greek-2": {1: Reference(13, 3)},
    "train-8": {1: Reference(6, 2)},
    "size-3": {1: Reference(11, 4)},
    "complex-2": {1: Reference(13, 3)},
    "bib-2": {1: Reference(11, 2)},
    "chassis-11": {2: Reference(4, 2)},
    "circle-7": {1: Reference(10, 2)},
    "patch-2": {1: Reference(4, 2)},
    "family-12": {1: Reference(3, 4)},
    "grade-2": {1: GRADE},
    "catalan-1": {1: Reference(11, 2)},
    "smile-3": {1: Reference(12, 6)},
    "cite-11": {1: Reference(7, 2)},
    "toc-4": {1: Reference(10, 6, ((1, 3, 2), (1, 5, 2)), ((1, 1, 2), (1, 2, 2)))},
    "german-12": {1: Reference(34, 2)},
    "fraction-8": {1: Reference(13, 11, ((1, 2, 10),), ((1, 1, 2),))},
    "example-8": {1: Reference(3, 2)},
    "section-3": {1: Reference(8, 3)},
    "cost-1": {1: Reference(5, 6)},
    "scopes-14": {1: Reference(27, 6, score_spans=False)},
    "block-5": {1: Reference(5, 5, ((1, 2, 2), (1, 4, 2)))},
    "jfm-3": {},
    "math-3": {},
    "patgen-3": {},
    "code-3": {},
    "install-3": {},
    "thai-3": {},
    "contents-3": {},
}

# Exact row prefixes beginning on logical row two. () skips a row, including
# placeholders below merged cells. Keep printed case, punctuation and zeros.
VALUES = {
    "greek-2": {1: [
        ("Artemisia", "artemisia"), ("Baskerville", "gfsbaskerville"), ("Bodoni", "bodoni"),
        ("Complutum", "complutum"), ("Didot", "udidot"), ("Neohellenic", "neohellenic"),
        ("Porson", "porson"), ("Solomos", "solomos"), ("Greek Times", "txr"), ("Kerkis", "mak"),
        ("LX", "llcmss"), ("Default", "lmr"),
    ]},
    "train-8": {1: [
        ("posting_id", "34250"), ("image", "32412"), ("image_phash", "28735"),
        ("title", "33117"), ("label_group", "11014"),
    ]},
    "size-3": {1: [
        (r"\tiny", "6", "7", "8"), (r"\scriptsize", "7", "8", "9"),
        (r"\footnotesize", "8", "9", "10"), (r"\small", "9", "10", "11"),
        (r"\normalsize", "10", "11", "12"), (r"\large", "11", "12", "14"),
        (r"\Large", "12", "14", "16"), (r"\LARGE", "14", "16", "18"),
        (r"\huge", "16", "18", "21"), (r"\Huge", "18", "21", "24"),
    ]},
    "complex-2": {1: [
        (r"\cpxNew", r"\cpxNew{c}{r}{i}"), (r"\cpxPrint", r"\cpxPrint{a}"),
        (r"\cpxAdd", r"\cpxAdd{c}{a}{b}"), (r"\cpxSub", r"\cpxSub{d}{a}{b}"),
        (r"\cpxMul", r"\cpxMul{e}{a}{b}"), (r"\cpxDiv", r"\cpxDiv{f}{a}{b}"),
        (r"\cpxInv", r"\cpxInv{g}{a}"), (r"\cpxRe", r"\cpxRe{h}{a}"),
        (r"\cpxIm", r"\cpxIm{j}{a}"), (r"\cpxMod", r"\cpxMod{m}{a}"),
        (r"\cpxPrinArg", r"\cpxPrinArg{p}{a}"), (r"\cpxOp",),
    ]},
    "bib-2": {1: [
        ("default",), ("defaultshorter",), ("jerusalem",), ("colombe",), ("colombefull",),
        ("NBS",), ("NBSfull",), ("TOB",), ("TOBfull",), ("text",),
    ]},
    "chassis-11": {2: [("Testing New Designs",), ("Low Cost",), ("Analogous to Typical Competition Robots",)]},
    "circle-7": {1: [
        ("f", "full circle"), ("l", "left half circle"), ("r", "right half circle"),
        ("b", "bottom half circle"), ("t", "top half circle"),
        ("lb or bl",), ("lt or tl",), ("rb or br",), ("rt or tr",),
    ]},
    "patch-2": {1: [(r"\AfterPackage",), (r"\AtEndOfPackageFile",), (r"\AtEndPackage",)]},
    "family-12": {1: [("non-italic",), ("italic",)]},
    "catalan-1": {1: [(r"\lgem",), (r"\up",), (r"\-",)]},
    "toc-4": {1: [
        (), ("part", "-1", "0"), ("chapter", "0", "0", "1.5"),
        ("section", "1", "1.5", "2.3", "0", "1.5"), ("subsection", "2", "3.8", "3.2", "1.5", "2.3"),
        ("subsubsection", "3", "7.0", "4.1", "3.8", "3.2"), ("paragraph", "4", "10.0", "5.0", "7.0", "4.1"),
        ("subparagraph", "5", "12.0", "6.0", "10.0", "5.0"), ("figure/table", "(1)", "1.5", "2.3", "1.5", "2.3"),
    ]},
    "german-12": {1: [
        ("Abstract", "Zusammenfassung"), ("Addresses", "Adressen"), ("addresses", "Adressen"),
        ("Address", "Adresse"), ("address", "Adresse"), ("and", "und"), ("Appendix", "Anhang"),
    ]},
    "fraction-8": {1: [
        (), ("20", "0", "5"), ("10",), ("9",), ("8",), ("7",), ("6",),
        ("5",), ("4",), ("3",), ("2",), ("1", "0", "100"),
    ]},
    "example-8": {1: [("Ænean",), ("Sed",)]},
    "section-3": {1: [
        ("part", r"\part"), ("chapter", r"\chapter"), ("section", r"\section"),
        ("sub-section", r"\section"), ("sub-sub-section", r"\subsection"),
        ("paragraph", r"\paragraph"), ("sub-paragraph", r"\subparagraph"),
    ]},
    "cost-1": {1: [
        ("01.08.2016", "07.08.2016", "2.73", "2.46", "2.32", "2.01"),
        ("08.08.2016", "14.08.2016", "2.64", "2.38", "2.25", "1.98"),
        ("15.08.2016", "21.08.2016", "2.71", "2.44", "2.31", "2.03"),
        ("22.08.2016", "28.08.2016", "2.35", "2.11", "1.99", "1.76"),
    ]},
    "block-5": {1: [("Symbole",), ("code",), ("Symbole",), ("code",)]},
}


_spec = spec_from_file_location("_holdout_l", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), eleventh_scorer=suite.digest(Path(__file__)),
                eleventh_bounds=suite.digest(Path(__file__).with_name("unseen_eleventh_bounds.json")))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v09-eleventh"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
