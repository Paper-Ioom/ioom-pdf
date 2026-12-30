#!/usr/bin/env python3
"""Holdout F. Run --prepare once, then --run CLI --name NAME per release.

Inputs come from TeX Live 2026 doc/ (several different document trees).
Use --check NAME to verify the saved input, reference and output hashes.
"""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import sys

from check_scanned_results import Reference


SOURCES = {
    "cmp": ("latex/cmpj/template.pdf", "b394781204a4c21c1eadc932ef3d9aa0f24c149f90d1942306862d9db25ed115"),
    "lect": ("lualatex/lecturenotes/sample/lecturenotes-sample.pdf", "303ab1359d4223ff25007eedf69f909a3867819d1c83f53ac780a91a9aa13699"),
    "prtec": ("latex/prtec/PRTEC24-template.pdf", "7d92bc6b53929eda80239a8bb4bd5526c1bc26ca8ad89e2acf1decf255fc1fb8"),
    "chem": ("latex/achemso/achemso-demo.pdf", "7650977b90cc7057377d8e4756e3bca47326bb1809aeacb317e631798e40b03e"),
    "bar": ("latex/makebarcode/makebarcode.pdf", "2a6a2711ef372e8b0d12c6a28c8e75b47a7e57090fbfeeb6853c5abe28fccc4e"),
    "env": ("latex/envlab/elguide.pdf", "244a83aad9043034b73fb38fbfb8a1ab9e71bb7ab1ba5c4a0cace272bd738627"),
    "aiaa": ("latex/aiaa/author_guide.pdf", "eac5120429b196d0d0be13053566de110e8bf0ad1e3ff00133c22c87c1546f6e"),
    "imac": ("latex/imac/imac.pdf", "d1a175203a75b82759fbaa3e3ad4aecff40858a696c087a745327834ffaec451"),
    "asce": ("latex/ascelike/ascexmpl.pdf", "905a78b153b8c54b01dadda638a161387fdf7b0d868590610a8144f763e81315"),
    "jac": ("latex/jacow/JACoW_LaTeX_A4.pdf", "a7accb7f2095da1212ee88492fc79be9d2eca92fac0915bf87b698069f3e1a3a"),
    "cnb": ("latex/cnbwp/cnbpaper.pdf", "0f1a2e506f79bc9a303c90ae94d8f785f90ec202ff4c5041af31693d6d43591b"),
    "hind": ("latex/hindawi-latex-template/hindawi_latex_template.pdf", "601548d6bb5853431fd9d4354935f258a9219d12e2399d459c7c2bab35a4bb2d"),
    "iscra": ("latex/iscram/iscram-class-doc.pdf", "7e401d0bed2698747b7640f6d3fdd6e290ed5a8629072ab8d9befad134a52e0e"),
    "ecca": ("bibtex/economic/ecca-ex.pdf", "5e63eb7591a6427ae4d656a2c3404b18c7b07705097f4416af7a2734b8b452b8"),
    "asme": ("latex/asmejour/asmejour-template.pdf", "ce3c8245ac591648b1a35842cf7cbb50936a7a0559159935d7bba1227200ad1f"),
    "ean": ("latex/ean13isbn/ean13isbn.pdf", "20c137f82a881cd307fc1018162482f7d9675ead86c57d394ce31816bdd3a841"),
    "ling": ("xelatex/langsci/examples/samplepaper.pdf", "a67cad9f415012295ed3fc42d473218b316f3785c86cef22df4ea44140f6adea"),
    "geo": ("metapost/mp3d/paper1997corrected.pdf", "c3006610cd32ba1f98e73924c9d8100faf401e913a952d37382f41c8d43fcf7c"),
    "meta": ("plain/metatex/mtpaper.pdf", "4f1bf4b37b18e8150579f83ca24bcc6241066d19a39052bc555f5a85efdb164d"),
    "euro": ("generic/dcpic/eurotex2001.pdf", "9959bd2bb57e32780b9c78e17791a52a2da5825246b826e6ebeab10c01329651"),
}


# Logical rows include headers. Printed units wrapped within a header cell
# belong to that cell. In IMAC II a rule separates a second header row.
# In the lecture notes, D labels two columns and the group numbers span tests.
PAGES = {
    "cmp-5": {1: Reference(9, 10, rowspans=((2, 1, 2), (4, 1, 2), (6, 1, 2), (8, 1, 2)))},
    "lect-4": {1: Reference(7, 4, ((1, 1, 2),), ((2, 1, 3), (5, 1, 3)))},
    "prtec-4": {1: Reference(4, 5)},
    "chem-4": {1: Reference(5, 2)},
    "chem-5": {2: Reference(3, 2)},
    "bar-5": {2: Reference(8, 5)},
    "env-7": {1: Reference(4, 4), 2: Reference(9, 3)},
    "env-9": {3: Reference(8, 8), 4: Reference(3, 8)},
    "aiaa-6": {1: Reference(5, 4)},
    "imac-2": {1: Reference(6, 3), 2: Reference(5, 4, rowspans=((1, 1, 2),))},
    "asce-5": {1: Reference(6, 2)},
    "jac-1": {1: Reference(5, 3)},
    "cnb-4": {1: Reference(5, 3)},
    "hind-1": {1: Reference(2, 2)},
    "iscra-6": {1: Reference(4, 3)},
    "ecca-4": {1: Reference(11, 3)},
    "asme-2": {1: Reference(3, 3), 2: Reference(4, 3)},
    "asme-4": {3: Reference(6, 4)},
    "asme-5": {4: Reference(14, 6)},
    "ean-2": {1: Reference(10, 9)},
    "ling-2": {1: Reference(3, 5)},
    "geo-1": {}, "geo-2": {}, "geo-3": {}, "geo-4": {},
    "meta-1": {}, "meta-2": {}, "meta-3": {},
    "euro-1": {}, "euro-2": {}, "euro-3": {},
}

# Exact printed positions, beginning at row 2. Empty tuples skip entire
# rows, e.g. the intervening math labels in ASME table 3.
VALUES = {
    "lect-4": {1: [("5", "test 1", "285", "38.00"), (), (), ("10", "test 1", "430", "28.67")]},
    "prtec-4": {1: [("1", "0.5", "731", "117", "0.15"), ("2", "0.5", "1799", "620", "0.16"),
                    ("3", "1.3", "198", "124", "0.17")]},
    "chem-4": {1: [("Entry one", "Entry two"), ("Entry three", "Entry four"),
                   ("Entry five", "Entry five"), ("Entry seven", "Entry eight")]},
    "bar-5": {2: [("S1.2", "1.2", "1.219", "13.1", "38.2"), ("S1.1", "1.1", "1.118", "12.0", "35.0"),
                  ("S1", "1.0", "1.016", "10.9", "31.8"), ("S.9", "0.9", "0.914", "9.8", "28.7"),
                  ("S.8", "0.8", "0.813", "8.7", "25.4"), ("S.7", "0.7", "0.711", "7.1", "22.3"),
                  ("S.6", "0.625", "0.635", "6.4", "19.8")]},
    "env-7": {1: [("Envelopes", "One", "Settable", "Yes"), ("Labels", "Several", "Not rotated", "No"),
                  ("Big Labels", "Several", "Not rotated", "Yes")],
              2: [(), (), (), (), ("c6envelope", "162 mm", "114 mm"), ("c65envelope", "224 mm", "114 mm"),
                  ("c5envelope", "229 mm", "162 mm"), ("dlenvelope", "220 mm", "110 mm")]},
    "env-9": {3: [("avery5160label",), ("avery5161label",), ("avery5162label",), ("avery5163label",),
                  ("avery5164label",), ("avery5262label",), ("herma4625label",)],
              4: [("avery5163biglabel",), ("avery5164biglabel",)]},
    "aiaa-6": {1: [("center", "doctor", "0.2", "10.55"), ("tab", "dentist", "0.15", "33.12"),
                   ("worse",), ("better", "home", "43.9", "12.34")]},
    "imac-2": {2: [(), ("1", "0.0168", "0.3343", "0.3413"), ("2", "0.0260", "0.2867", "0.4431"),
                   ("3", "0.2579", "0.4529", "0.3710")]},
    "asce-5": {1: [("Number of particles", "4008"), ("Particle sizes", "Multiple")]},
    "jac-1": {1: [("Top",), ("Bottom",), ("Left",), ("Right",)]},
    "cnb-4": {1: [("Zlatovláska", "1.68", "62.3"), ("Dlouhý", "12.6", "98.1"),
                  ("Široký", "1.83", "386"), ("Bystrozraký", "1.74", "74.2")]},
    "hind-1": {1: [("Three", "Four")]},
    "iscra-6": {1: [("Setting A", "125", "95"), ("Setting B", "85", "102"), ("Setting C", "98", "85")]},
    "ecca-4": {1: [("Brown", "2000"), ("Jones", "1999b"), ("Jones", "1999a"), ("Brown and Smith", "2000")]},
    "asme-2": {1: [("Run 11", "12.5", "103.4"), ("Run 12", "24", "68.3")]},
    "asme-4": {3: [("3.92069", "5.70943", "6.32429", "7.08757"), (),
                   ("0.7258", "0.6237", "0.6807", "0.7964"), (), ("400.2", "462.1", "371.0", "371.8")]},
    "asme-5": {4: [("0.00", "0.00000", "1.00000", "1.10", "0.88021", "0.11980"),
                   ("0.05", "0.05637", "0.94363", "1.20", "0.91031", "0.08969"),
                   ("0.10", "0.11246", "0.88754", "1.30", "0.93401", "0.06599")]},
    "ling-2": {1: [("absolute", "12", "34", "23", "13"), ("relative", "3.1", "8.9", "5.7", "3.2")]},
}


_spec = spec_from_file_location("_holdout_f", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
score_page = suite.score_page


def rubric():
    return dict(_base_rubric(), sixth_scorer=suite.digest(Path(__file__)))


suite.rubric = rubric

if __name__ == "__main__":
    for flag, default in (("--root", ".build/v07-holdout"), ("--library", "/usr/local/texlive/2026/texmf-dist/doc")):
        if not any(a == flag or a.startswith(flag + "=") for a in sys.argv[1:]):
            sys.argv.extend([flag, default])
    suite.main()
