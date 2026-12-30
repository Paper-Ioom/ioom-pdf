#!/usr/bin/env python3
"""Holdout I. A source-only sample from TeX Live 2026, disjoint from A–H.

Shuffled sorted PDF paths under doc/<collection>/<package> (seed 20261230,
under 8 MB). Read up to 28 pages per source, retaining at most one page per
package. In the first 27 numbered-table candidates, exclude an alternate
conference template and a decimal table ID. Keep a prose-only reference to
Table 1 as a negative. Additional controls were third pages without a table
mention, visually checked to exclude uncaptioned grids. No parser output was
used for selection, transcription or geometry.

Bounds are tight body ink in PDF points from the top left, measured on the
original page at 216 dpi. Include outer rules and fills, omit caption, notes
and continuation text. For reverse video measure light ink instead.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "zhtext": ("latex/zhlipsum/zhlipsum-en.pdf", "a17352352e17780eef41e07ac45e36cbbeed08850adb3e12dc15bf464fc48572"),
    "filedate": ("latex/getfiledate/getfiledate-guide.pdf", "94f8fade09cfd9c2c86c995406786154536cae3c38c39235f8e581836e4657fe"),
    "astro": ("latex/mnras/mnras_guide.pdf", "c195faa06b734afd899c4fa1b8bb87c0bf738f9a7189c186cc5879ba369d2924"),
    "faces": ("latex/jamtimes/jamtimes.pdf", "360177e421f3ba0beb16b90ca7ba62e76d069a1544ca9ad646a7793b4bbfee7b"),
    "droit": ("latex/droit-fr/droit-fr.pdf", "4c6a33435ec2a3e74f43f4d542d7db892f9bd0f39ecf3a6d385ac7f73c70539c"),
    "sheets": ("latex/octavo/tub-octavo.pdf", "a562077f8a6f564b712427055eab07c4eb74dbda1cf8226d87c8540211bf653e"),
    "define": ("latex/ltxnew/ltxnew.pdf", "146597dbcb3f79e3f29f6f5a2198a21bf42c5daf24efe3f63b57c31c9b6b6bcd"),
    "glossary": ("latex/glossaries/glossary2glossaries.pdf", "c63baf97810529536bd20bb4ec0927bad49fcc5bbdd73f799483600d27a4f21d"),
    "work": ("latex/proposal/dfg/proposal/submit.pdf", "233a64350cf06ef5bd9694d1244d17b6170c76b147a51887881db69da895d7ee"),
    "triangle": ("latex/float/float.pdf", "df5a3c52f670473737b57361732d2a2101b99115c932df9551dc8572955cbcf3"),
    "letter": ("latex/newlfm/newlfm.pdf", "1c363d78c4787d2d87b24128ba3d269a80c0aa1f2fbee1b66b2d849326ef0bfc"),
    "isodate": ("latex/isodate/isodateo.pdf", "1307cb0eaf3ae24cc324973e29a2d10a9de577c9cc8e69e8b0a1531e836d4214"),
    "luaplot": ("lualatex/luaplot/luaplot.pdf", "1aaf737525b8673571790de882bb4bcbd69f74b6d90217b501a2e2cee486f3b2"),
    "model": ("metapost/mpcolornames/mpcolornames.pdf", "4c28d11e870403d7a940897ab77065859aca561ae4a8910914dd0e9f501a6c52"),
    "overlay": ("latex/powerdot/powerdot.pdf", "f8eabf3ab42de896b5156cc8d843b77e2ad58b1b227f5794007c3d37871a36dc"),
    "relation": ("latex/pdfmanagement-testphase/l3pdffile.pdf", "d262a208b8ad2d6d9dffbc2f044a698697fb5c7e61610443f074280b3b7e01ac"),
    "paper": ("latex/estcpmm/sample.pdf", "6b2fc9b151192fab25515b9898191850fd45b6fe3222f1d18d3a3295d4396438"),
    "fields": ("latex/metacapture/metacapture-doc.pdf", "aeba5407100f7fa580e0691d0322f7bd2e0738dcae8c3c845c0ea7a7f30bbc32"),
    "trees": ("latex/adtrees/adtreesdoc.pdf", "45be995d316ed95083d20dabcfac9fba6b8d71f9acaa2a69e95aece208b50a8a"),
    "state": ("generic/pst-pdgr/pst-pdgr.pdf", "708ec4d3ed168c74e858190d5c2e97b91ea759d8f25fdc3a950969346c565862"),
    "force": ("latex/beamertheme-trigon/trigon_demo.pdf", "57a134ff600d880ef3379832fb11e6ae7def3d2645ea23be8488038c179f6c7b"),
    "spacing": ("latex/typog/typog-example.pdf", "441a113b35d4540f909b0fe81ef637e655e11814eda52e35ba2455c0f5b26a1e"),
    "cities": ("latex/beamertheme-gotham/gotham-example43dark.pdf", "261a4fb260fcfba19bbedcbc74aeb352c168725c4775e92c9cc1232699241f5e"),
    "penalty": ("luatex/lua-widow-control/lwc-zpravodaj.pdf", "b9e8b50c64e323139a69336b7490edb40bbc7978beba6d776e185ebb2208ed3a"),
    "index": ("support/makeindex/ind.pdf", "91ecc6fbaa9d8e3194bdf3a22cea1ce421ee78ea785b1f35a045900ccdcc4789"),
    "diagnose": ("latex/diagnose/diagnose.pdf", "ecba43e05078dd0684870d74c1572799face0444c4833015c16f0e7c1c47306e"),
    "curve": ("latex/curve/curve.pdf", "242309389be1baa6ca4b8f1af507379f44d5a4c64bb2c5405b328a0ed20f1184"),
    "copy": ("latex/verbatimcopy/verbatimcopy.pdf", "adb40f3e895b7d42ded85c9f1bef59cac42bf31a0abe11f8487f08b3e1aeeebd"),
    "placeholder": ("lualatex/lua-placeholders/lua-placeholders-manual.pdf", "8295c0e09382b9a837c662cf3107059ee3e88890b3695ab4299d97b47e6a3e52"),
    "matrix": ("latex/resolsysteme/ResolSysteme-exemples.pdf", "48bdd577d2dffe1c34f13ea2ff1ea87e55e1f03190032713e2bb044590472e6b"),
    "dtfull": ("latex/datetime2-en-fulltext/datetime2-en-fulltext.pdf", "1042ef7b9e925298fe01da2e91765a769246ed4e2799d051874feb5b46915b87"),
    "paths": ("metapost/featpost/doc/otherinfo/tb88henderson.pdf", "15cc1dc898e120c48db3bec0e121eb144b1f44a7300789e923997c168f110abb"),
}


# Count logical rows. A wrapped title, symbol and unit share one cell unless
# a parent actually groups multiple columns (zhtext). Keep the visible part
# of filedate. In define the sparse fields do not distinguish horizontal
# spans from empty cells, so only dimensions are scored. Fields is a single
# column of named entries, each with an indented explanation.
PAGES = {
    "zhtext-2": {1: Reference(8, 7, ((1, 5, 3),), ((1, 1, 2), (1, 2, 2), (1, 3, 2), (1, 4, 2)))},
    "filedate-2": {1: Reference(17, 3)},
    "astro-3": {1: Reference(17, 3)},
    "faces-4": {1: Reference(18, 3)},
    "droit-6": {1: Reference(12, 3)},
    "sheets-1": {1: Reference(10, 4)},
    "define-3": {1: Reference(15, 5, score_spans=False)},
    "glossary-4": {1: Reference(28, 2)},
    "work-2": {1: Reference(9, 8, ((9, 1, 2),))},
    "triangle-4": {1: Reference(9, 9)},
    "letter-3": {1: Reference(8, 10, rowspans=((2, 1, 4), (6, 1, 2)))},
    "isodate-3": {1: Reference(6, 2)},
    "luaplot-2": {1: Reference(11, 2)},
    "model-2": {1: Reference(5, 2)},
    "overlay-13": {1: Reference(5, 2)},
    "relation-3": {1: Reference(9, 2)},
    "paper-13": {1: Reference(6, 3)},
    "fields-18": {1: Reference(18, 1)},
    "trees-12": {1: Reference(18, 4, ((2, 1, 4), (6, 1, 4), (9, 1, 4)))},
    "state-6": {1: Reference(7, 4)},
    "force-12": {1: Reference(6, 4)},
    "spacing-15": {1: Reference(5, 3)},
    "cities-17": {1: Reference(5, 2)},
    "penalty-16": {2: Reference(7, 4)},
    "index-7": {},
    "diagnose-3": {},
    "curve-3": {},
    "copy-3": {},
    "placeholder-3": {},
    "matrix-3": {},
    "dtfull-3": {},
    "paths-3": {},
}

# Literal prefixes starting on logical row two. () skips a row with no
# designated positions. Preserve punctuation, case and decimal precision.
VALUES = {
    "zhtext-2": {1: [(), ("simp", "50", "S"), ("trad", "50", "T"), ("nanshanjing", "43", "T")]},
    "filedate-2": {1: [("file", "getfiledate.sty"), ("prefix",), ("postfix", "was"), ("width", r"\hsize")]},
    "astro-3": {1: [(r"\sun",), (r"\earth",), (r"\micron",), (r"\degr",)]},
    "faces-4": {1: [("c, n", "jtmrEEc"), ("m, n", "jtmrEEe"), ("m, it", "jtmriEEe")]},
    "droit-6": {1: [(r"\partie", r"\book", "-2"), (r"\titre", r"\part", "-1"), (r"\chapitre", r"\chapter", "0")]},
    "sheets-1": {1: [("Foolscap",), ("Crown", "15 x 20", "127 x 191", "1.500"), ("Post",)]},
    "glossary-4": {1: [("style=list", "style=list"), ("style=altlist", "style=altlist")]},
    "work-2": {1: [("WA1", "Management", "2", "10", "10", "0", "12", "10"), ("WP1.1", "Project Management")]},
    "triangle-4": {1: [("0", "1"), ("1", "1", "1"), ("2", "1", "2", "1"), ("3", "1", "3", "3", "1")]},
    "letter-3": {1: [("Letter", "Business", "L", "L", "L", "L", "L", "L", "L", "busletter")]},
    "isodate-3": {1: [("iso", "ISO date format"), ("num",), ("short",), ("TeX",), ("orig",)]},
    "luaplot-2": {1: [("xmin",), ("xmax",), ("ymin",), ("ymax",), ("plotpts",), ("hor",), ("ver",)]},
    "model-2": {1: [("nomodel", "1"), ("greyscalemodel", "3"), ("rgbmodel", "5"), ("cmykmodel", "7")]},
    "overlay-13": {1: [("x", "Only overlay x"), ("-x",), ("x-",), ("x-y",)]},
    "relation-3": {1: [("Data",), ("Alternative",), ("Supplement",), ("EncryptedPayload",), ("FormData",)]},
    "paper-13": {1: [("Letter",), ("Legal",), ("Junior Legal",), ("Ledger",), ("Tabloid",)]},
    "trees-12": {1: [("plain adtrees",), (r"\ATl", r"\ATlL", r"\ATlA", r"\ATlLA"), (), (), ("extensions",)]},
    "state-6": {1: [("sex", "male, female, unknown", "unknown"), ("condition",), ("deceased", "true, false", "false")]},
    "force-12": {1: [
        ("2D simulation", "9", "2", "9.23"), ("3D simulation", "10.0", "3", "15.039"),
        ("Experiment A", "11.31", "2.5", "13.2"), ("Experiment B", "11.26", "2.7", "12.6"),
        ("Experiment C", "11.33", "2.47", "13.6"),
    ]},
    "spacing-15": {1: [
        ("Interword space", "2", "2.97917pt"), ("Interword stretch", "3", "1.32999pt"),
        ("Interword shrink", "4", "1.38324pt"), ("Extra space", "7", "0.37453pt"),
    ]},
    "cities-17": {1: [
        ("Mexico City", "20,116,842"), ("Shanghai", "19,210,000"),
        ("Peking", "15,796,450"), ("Istanbul", "14,160,467"),
    ]},
    "penalty-16": {2: [
        ("max-cost",), ("emergencystretch", "3em", "1em", "0pt"), ("nobreak", "keep", "keep", "warn"),
        ("widowpenalty", "1", "500", "1"), ("orphanpenalty", "1", "500", "1"), ("brokenpenalty", "1", "500", "1"),
    ]},
}


_spec = spec_from_file_location("_holdout_i", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), ninth_scorer=suite.digest(Path(__file__)),
                ninth_bounds=suite.digest(Path(__file__).with_name("unseen_ninth_bounds.json")))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v08-ninth"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
