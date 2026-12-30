#!/usr/bin/env python3
"""Holdout G, independent technical references from TeX Live 2026 doc/.

Use --prepare once, then --run CLI --name NAME for each version. Reuse the
same frozen inputs with --check NAME to verify a saved run.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "lin": ("latex/linearregression/linearregression.pdf", "8a5cfebaa504e9103c9dc6ed6a771c860ae4075836abece2b441cc2428a70bf5"),
    "alg": ("latex/pseudocode/pseudocode.pdf", "3d9020a7e7881a737e2c338cc60e22ff5ffb039fa855be0ce1809a2c85360cb2"),
    "emp": ("latex/mathtools/empheq.pdf", "e2bb97f6c5fdacf8761bc89e7fd59e0abee90c2e85ad93353dca089941520a98"),
    "skb": ("latex/skb/user-guide.pdf", "a7e3c3f43bde75467785bce04883fb733b4de752f837c082766fd8f50e435067"),
    "opt": ("latex/ltxkeys/ltxkeys-guide.pdf", "b4b76361df729df1444383d514ba3aff8025d553b8ca848a1c8f56328281f51c"),
    "spec": ("xelatex/nanicolle/nanicolle-doc-en.pdf", "63768f9ca3f13255b63ffc06c85d98767a01188b33013ffbdb7a06227077baa6"),
    "spell": ("luatex/spelling/spelling-doc.pdf", "6188883f3974bf5b79430d2b0124db308ee4d757884dcbfda7edb3ed9d4a25cc"),
    "idx": ("latex/idxlayout/idxlayout.pdf", "d6ae32e559d1328bf534b9e5164fb7a357d35824b457d6a2080fb66469733fcd"),
    "sim": ("latex/wargame/wargame.pdf", "795d307853207abbf967bcea20429b3633b09df114f249afe93c8274f7ead27a"),
    "cook": ("latex/cooking-units/cooking-units.pdf", "7db9700a255a5daea84e5f0877ec83a2aacce34c4e8ad64a1a23ea233c27dc54"),
    "file": ("latex/currfile/currfile.pdf", "528ed8bb092d0717fda9edc6a544f6d326dfa2d6094a6972aafab28f4fa90f0b"),
    "graph": ("metapost/base/mpgraph.pdf", "574e422dbac107f2efa5c239eaec9ee9720afdb6fe0d14966dbc01ed6b13dec5"),
    "nav": ("latex/hyperref/paper.pdf", "31629237d207b5b4c511e52991f9804de5bb6cbe39cec8a8a2d4adb67c62bf0e"),
}


# One-based physical pages, printed captions and logical grid coordinates.
# For lin, the ten ruled bands are rows, including multiline result cells.
# The two keys in each of the final skb-11 bands share a description.
# Grouped headings cover columns named by the partial horizontal rule.
PAGES = {
    "lin-7": {1: Reference(10, 2)},
    "alg-7": {1: Reference(13, 2)},
    "emp-5": {2: Reference(7, 3)},
    "emp-8": {3: Reference(18, 4, ((1, 1, 3),))},
    "emp-9": {4: Reference(6, 2)},
    "skb-11": {1: Reference(8, 3)},
    "skb-14": {3: Reference(3, 3)},
    "opt-5": {1: Reference(8, 3)},
    "opt-37": {2: Reference(9, 5)},
    "spec-5": {1: Reference(4, 5)},
    "spell-10": {1: Reference(13, 4)},
    "idx-3": {1: Reference(5, 4, ((1, 2, 3),), ((1, 1, 2),))},
    "sim-7": {1: Reference(7, 6, ((1, 1, 2), (1, 4, 2)))},
    "sim-31": {11: Reference(15, 5, ((15, 3, 3),))},
    "cook-8": {1: Reference(16, 6)},
    "cook-9": {2: Reference(8, 3), 3: Reference(5, 2)},
    "file-7": {1: Reference(6, 3)},
    "graph-1": {}, "graph-2": {}, "graph-3": {},
    "nav-1": {}, "nav-2": {}, "nav-3": {},
}

# Exact strings, beginning in the second logical row. Empty tuples skip
# a row. Preserve punctuation, capitalization, and the spelling as printed.
VALUES = {
    "lin-7": {1: [("Number of points", "24"), ("Mean values of the coordinates",),
                  ("Minimum values of the coordinates",), ("Maximum values of the coordinates",)]},
    "alg-7": {1: [(), (), (), (), (), (r"\EXIT", "exit"), (r"\AND", "and"), (r"\OR", "or"),
                  (r"\NOT", "not"), (r"\TRUE", "true"), (r"\FALSE", "false")]},
    "emp-5": {2: [("box",), ("innerbox",), ("left",), ("right",), ("outerbox",), ("marginbox",)]},
    "emp-8": {3: [("Original", "Normal", "Bigger", "Symbol")]},
    "emp-9": {4: [("overload",), ("overload2",), ("ntheorem",), ("newmultline",), ("oldmultline",)]},
    "skb-11": {1: [("root",), ("pub",), ("rep",), ("fig",), ("sli",)]},
    "skb-14": {3: [("from",), ("level",)]},
    "opt-5": {1: [("tracingkeys", "false"), ("keyparser", ";"), ("keydepthlimit", "4"),
                  ("reservenopath", "false"), ("allowemptypath", "false"), ("pathkeys", "false"),
                  ("endcallbackline", "false")]},
    "opt-37": {2: [("choice", "ordkey", "cmdkey", "stylekey", "choicekey"),
                   ("boolkey", ".do", ".code", "set", "setkeys"), (), (),
                   ("ifdef", "boolean", "tog", "toggle", "switch"), ("true", "false", "on", "off", "count")]},
    "spec-5": {1: [(r"\collect", "1", "Foo, Bar", "3141"), (r"\collect", "2", "Foo, Bar", "3142"),
                   (r"\collect", "3", "Foo, Bar", "3143")]},
    "spell-10": {1: [("LATIN CAPITAL LIGATURE IJ",), ("LATIN SMALL LIGATURE IJ",),
                     ("LATIN CAPITAL LIGATURE OE",), ("LATIN SMALL LIGATURE OE",)]},
    "idx-3": {1: [(), ("abshang", "2", "1", "1.5"), ("relhang", "1.5", "1", "2"), ("singlepar", "1")]},
    "sim-7": {1: [("east", "E"), ("north east", "NE"), ("north west", "NW"),
                  ("west", "W"), ("south west", "SW"), ("south east", "SE")]},
    "cook-8": {1: [("kilogramme", "kg", "kg", "metre", "m", "m"),
                   ("decagramme", "dag", "dag", "decimetre", "dm", "dm"),
                   ("gramme", "g", "g", "centimetre", "cm", "cm"),
                   ("ounce", "oz", "oz", "millimitre", "mm", "mm"),
                   ("pound", "lb", "lb", "inch", "in", "in")]},
    "cook-9": {2: [("pinch", "pn", "pinch"), ("tablespoon", "EL", "EL"), ("teaspoon", "TL", "TL"),
                   ("dessertspoonful", "dsp", "dsp."), ("coffeespoonful", "csp", "csp."),
                   ("saltspoonful", "ssp", "ssp.")],
               3: [("eVc-2",), ("hbareV-1",), ("chbareV-1",), ("(chbareV-1)3",)]},
    "file-7": {1: [(r"\finkdir", r"\currfiledir"), (r"\finkbase", r"\currfilebase", "currfile"),
                   (r"\finkext", r"\currfileext", "dtx"), (r"\finkfile", r"\currfilename", "currfile.dtx"),
                   (r"\finkpath", r"\currfilepath", "currfile.dtx")]},
}


_spec = spec_from_file_location("_holdout_g", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), seventh_scorer=suite.digest(Path(__file__)))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v07-seventh"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
