#!/usr/bin/env python3
"""Supplementary holdout with its own manifest and runs.

Usage mirrors check_unseen_tables.py, rooted in .build/v05-unseen/second.
Once per dataset use --prepare. Compare --check baseline with --check candidate
after running each binary with --run PATH --name NAME. Keep both groups separate.
"""
import sys

import check_unseen_tables as suite
from check_unseen_tables import Reference

SOURCES = {
    "geometry": ("geometry/geometry.pdf", "204c918f24f4772fc13ddd8cdd6c98975a74cc022cc08021554ebc99076faf4c"),
    "multicol": ("tools/multicol.pdf", "32f335a300149c61ca3c90b32d7254151c4bb49fda42add5069f6a745dad6923"),
    "amsldoc": ("amsmath/amsldoc.pdf", "7ce8c58e3e18326e2734cd41d8ec85307da281e55d0c15fe6548b2698b588037"),
    "listings": ("listings/listings.pdf", "2f05fd401b9b31428eedf18252f4491f00dd9d301e3f0b2ba265c7ef2f76762d"),
    "makecell": ("makecell/makecell.pdf", "3c3ad084b9de687d75e11ba586ab4049f9b9db9896891be403571f84fff89aeb"),
    "floatrow": ("floatrow/floatrow.pdf", "39c3f5d52db368966b2dab0e24ba00aab4a37d1b98b86c89a1b36b82a1568a74"),
    "subfig": ("subfig/subfig.pdf", "68ddf3a3f000f1c3b317aa87008daab521ed4d919e1f5d34e344d31fe2348dc6"),
    "unicode": ("unicode-math/unicode-math.pdf", "9bebea8e99b0271a8a294da0511e01d9628ec285343148f1dfc03cfb8c41ac3b"),
}
PAGES = {f"{stem}-{page}": {} for stem, pages in {
    "geometry": (2, 4, 5, 7, 8),
    "multicol": range(1, 7),
    "amsldoc": (5, 6, 11, 12, 13, 14, 15),
    "listings": (4, 5, 8, 9, 10, 11),
}.items() for page in pages}
MERGED = Reference(9, 3, ((1, 2, 2),), ((1, 1, 2), (3, 3, 2), (5, 3, 2), (7, 3, 3)))
PAGES.update({
    "makecell-4": {1: Reference(7, 2), 2: Reference(2, 2)},
    "makecell-11": {5: MERGED, 6: MERGED},
    "makecell-12": {7: MERGED},
    "makecell-22": {11: MERGED},
    "floatrow-10": {1: Reference(3, 3)},
    "subfig-20": {4: Reference(11, 4)},
    "unicode-7": {2: Reference(8, 3), 3: Reference(6, 3)},
    "unicode-12": {5: Reference(6, 3, ((1, 2, 2),))},
    "unicode-13": {6: Reference(5, 3, ((1, 2, 2),))},
})

if __name__ == "__main__":
    suite.SOURCES, suite.PAGES, suite.VALUES = SOURCES, PAGES, {}
    if not any(a == "--root" or a.startswith("--root=") for a in sys.argv[1:]):
        sys.argv.extend(["--root", ".build/v05-unseen/second"])
    suite.main()
