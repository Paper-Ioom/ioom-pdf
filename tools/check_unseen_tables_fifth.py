#!/usr/bin/env python3
"""Holdout E. Journal and conference samples plus selected author guides.

Prepare once with --prepare, then --run PATH --name NAME for each version.
Use --check NAME to verify saved runs. Default root is .build/v06-unseen/fifth.
"""
from copy import deepcopy
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import re
import sys

from check_scanned_results import Reference


# TeX Live 2026 doc/latex, one edition per source. In particular, do not
# repeat the ACM, Elsevier, AMS or REVTeX examples in their alternative styles.
SOURCES = {
    "acm": ("acmart/samples/sample-sigconf.pdf", "a9d4bb2b2089cdeb4bcf08784ae8f690b27a21d9396d268ca717f027d2c07ec0"),
    "agu": ("aguplus/aguplus.pdf", "4d6c2589017c3f0dc69e1421b9b12602262bcb8cce0fd63e68b9be5dd0f64607"),
    "ams": ("amscls-doc/Author_Handbook_Journals.pdf", "1a96f52825951a3a4f19b9c5d8ea28db4e9f89c5c318a27518a1d2cfeea08229"),
    "casc": ("cascadilla/example.pdf", "a9595a6b1e18b039ad7422f05b1935f8551983b7455a49bafa83d13175c4241b"),
    "aps": ("revtex/sample/aps/apssamp.pdf", "b98ea03b641732f29b6e5906050c08c02e0c917506759f53e2b26699a654ac50"),
    "elsevier": ("els-cas-templates/cas-sc-sample.pdf", "b20a601d0672507d87dbef01777a38180386993cf62b82b2d55a12ad59de603c"),
    "sageep": ("sageep/sample.pdf", "f992853773dd0918827566ef26e71283f0f37d18e770506fa4c06dd90b229318"),
    "annals": ("aomart/aomsample.pdf", "e73585e56dc729960495d5ffe59bcfa85b5978b99c2567aa838cd921751e5cb9"),
    "nrc": ("nrc/userguide.pdf", "6fcff23d39863ee404412af2ef44d43f20b389073ce8d8ae7f2285f1c7d4fcec"),
}


# One-based page and table numbers. Include logical headers, exclude footnotes.
# The short right halves in casc and APS IV have trailing blanks, not spans.
# APS II groups four columns in pairs above a separate label row.
PAGES = {
    "acm-3": {1: Reference(5, 3)},
    "acm-4": {2: Reference(4, 3)},
    "agu-6": {1: Reference(4, 3)},
    "ams-4": {1: Reference(14, 2)},
    "ams-17": {3: Reference(3, 4)},  # No header.
    "casc-2": {1: Reference(8, 4)},
    "aps-4": {1: Reference(4, 4)},
    "aps-5": {2: Reference(7, 5, ((1, 2, 2), (1, 4, 2))),
              3: Reference(4, 5), 4: Reference(12, 8)},
    "elsevier-4": {1: Reference(6, 4)},
    "sageep-2": {1: Reference(6, 3)},
    "annals-1": {}, "annals-2": {}, "annals-3": {}, "nrc-2": {}, "nrc-3": {},
}

# Positions start at the second grid row, including in the headerless table.
# Exact printed strings preserve grouping commas and trailing zeros. Select
# the left half only for APS IV to avoid attached superscript note markers.
VALUES = {
    "acm-4": {2: [(r"\author", "100", "Author"), (r"\table", "300", "For tables"),
                 (r"\table*", "400", "For wider tables")]},
    "agu-6": {1: [("Brixstone",), ("Wilstone",), ("Tipstone",)]},
    "ams-17": {3: [("5", "6", "7", "8"), ("9", "10", "11", "12")]},
    "casc-2": {1: [
        ("Danish", "7,159,576", "Dutch", "8,182,264"),
        ("English", "6,895,608", "French", "8,240,232"),
        ("German", "8,039,792", "Haitian Creole", "7,298,360"),
        ("Hungarian", "8,163,704", "Icelandic", "7,953,120"),
        ("Italian", "9,049,912", "Latin", "7,887,288"),
        ("Maori", "7,064,968", "Spanish", "7,412,232"),
        ("Swedish", "7,597,400"),
    ]},
    "aps-4": {1: [("1", "2", "3.001", "4"), ("10", "20", "30", "40"),
                 ("100", "200", "300.0", "400")]},
    "aps-5": {
        2: [("Ion",), ("K",), ("Mn",), ("Cl",), ("He",), ("Ag",)],
        3: [("one", "two", "three", "four", "five"), ("He", "2", "2.77234", "45672.", "0.69")],
        4: [
            ("Cu", "0.800", "14.10", "2.550"), ("Ag", "0.990", "15.90", "2.710"),
            ("Au", "1.150", "15.90", "2.710"), ("Mg", "0.490", "17.60", "3.200"),
            ("Zn", "0.300", "15.20", "2.970"), ("Cd", "0.530", "17.10", "3.160"),
            ("Hg", "0.550", "17.80", "3.220"), ("Al", "0.230", "15.80", "3.240"),
            ("Ga", "0.310", "16.70", "3.330"), ("In", "0.460", "18.40", "3.500"),
            ("Tl", "0.480", "18.90", "3.550"),
        ],
    },
    "elsevier-4": {1: [("12345", "12345", "123", "12345")] * 5},
    "sageep-2": {1: [("Letter",), ("Legal",), ("Junior Legal",), ("Ledger",), ("Tabloid",)]},
}

# Load an isolated copy of the frozen runner so previous suites keep their data.
_spec = spec_from_file_location("_holdout_e", Path(__file__).with_name("check_unseen_tables.py"))
suite = module_from_spec(_spec)
_spec.loader.exec_module(suite)
suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, VALUES
_base_rubric = suite.rubric
_base_score = suite.score_page
ROMAN = re.compile(r"^\s*Table\s+(I|II|III|IV)(?=$|\s|[.:](?![0-9]))", re.IGNORECASE)
INDEX = {"I": 1, "II": 2, "III": 3, "IV": 4}


def rubric():
    return dict(_base_rubric(), fifth_scorer=suite.digest(Path(__file__)))


def score_page(stem, doc):
    # Only the APS source prints Roman numerals. Require the printed label
    # itself, then map it to the integer key expected by the shared scorer.
    roman = stem.startswith("aps-")
    if roman:
        doc = deepcopy(doc)
        for section in doc.get("sections", []):
            for item in section.get("blocks", []):
                block = item["block"]
                if block["kind"] == "table":
                    match = ROMAN.match(block.get("text", ""))
                    block["text"] = f"Table {INDEX[match[1].upper()]}" if match else ""
    counts = _base_score(stem, doc)
    for key in ("targets", "matched", "shape", "span", "value_targets", "values"):
        counts["roman_" + key] = counts[key] if roman else 0
    return counts


suite.rubric, suite.score_page = rubric, score_page


if __name__ == "__main__":
    if not any(a == "--root" or a.startswith("--root=") for a in sys.argv[1:]):
        sys.argv.extend(["--root", ".build/v06-unseen/fifth"])
    suite.main()
