from collections import Counter
import json
from pathlib import Path, PurePosixPath
import unittest

import check_scanned_results as papers
from check_unseen_table_pairs import scorer
import check_unseen_tables_twelfth as holdout
from test_unseen_tables import block, page


def perfect_table(stem):
    ref = holdout.PAGES[stem][1]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(1, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            rows[row - 1 + offset]["cells"][column - 1]["rowSpan"] = 0 if offset else height
    for i, values in enumerate(holdout.VALUES[stem][1], 1):
        for j, text in enumerate(values):
            rows[i]["cells"][j]["runs"] = [{"text": text}]
    return sample


class HoldoutM(unittest.TestCase):
    def test_independent_editions_and_packages_including_k(self):
        hashes = set(papers.SOURCES.values())
        families = set()
        for letter in "ABCDEFGHIJL":
            for path, sha in scorer(letter).SOURCES.values():
                hashes.add(sha)
                families.add(PurePosixPath(path).parts[0 if letter < "F" else 1].casefold())
        external = Path(__file__).with_name("external_scan_tables.json")
        for sample in json.loads(external.read_bytes()).values():
            hashes.add(sample["sha256"])
            if "/texmf-dist/doc/" in sample["path"]:
                path = sample["path"].split("/texmf-dist/doc/")[1]
                families.add(PurePosixPath(path).parts[1].casefold())
        self.assertEqual(len(holdout.SOURCES), 15)
        self.assertEqual({s.split("-")[0] for s in holdout.PAGES}, set(holdout.SOURCES))
        for path, sha in holdout.SOURCES.values():
            family = PurePosixPath(path).parts[1].casefold()
            self.assertNotIn(sha, hashes)
            self.assertNotIn(family, families)
            hashes.add(sha)
            families.add(family)

    def test_frozen_body_bounds(self):
        path = Path(__file__).with_name("unseen_twelfth_bounds.json")
        bounds = json.loads(path.read_bytes())
        self.assertEqual(holdout.rubric()["twelfth_bounds"], holdout.suite.digest(path))
        self.assertEqual(set(bounds), {s for s, refs in holdout.PAGES.items() if refs})
        for stem, boxes in bounds.items():
            self.assertEqual(set(boxes), set(map(str, holdout.PAGES[stem])))
            for x0, y0, x1, y1 in boxes.values():
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)

    def test_misses_and_ocr_failures_keep_denominators(self):
        for doc in ({}, page()):
            totals = Counter()
            for stem in holdout.PAGES:
                totals.update(holdout.score_page(stem, doc))
            self.assertEqual((totals["pages"], totals["targets"], totals["span_targets"],
                              totals["negatives"], totals["value_targets"]), (15, 12, 12, 3, 142))
            self.assertEqual((totals["errors"], totals["negative_clear"]), (0, 3) if doc else (15, 0))
            self.assertEqual((totals["shape"], totals["span"], totals["values"]), (0, 0, 0))

    def test_all_cells_reachable(self):
        totals = Counter()
        for stem, refs in holdout.PAGES.items():
            doc = page(perfect_table(stem)) if refs else page()
            totals.update(holdout.score_page(stem, doc))
        self.assertEqual((totals["shape"], totals["span"], totals["values"],
                          totals["negative_clear"]), (12, 12, 142, 3))

    def test_shared_header_and_pair_continuations(self):
        for stem, row, column, field in (("timeline-18", 0, 2, "columnSpan"),
                                         ("timeline-18", 1, 1, "rowSpan"),
                                         ("points-6", 31, 0, "rowSpan")):
            sample = perfect_table(stem)
            sample["table"]["rows"][row]["cells"][column][field] = 1
            totals = holdout.score_page(stem, page(sample))
            self.assertEqual((totals["shape"], totals["span"], totals["values"]), (1, 0, 0))

    def test_printed_precision_and_negative_controls(self):
        sample = perfect_table("slides-4")
        sample["table"]["rows"][1]["cells"][3]["runs"] = [{"text": "0.1"}]
        totals = holdout.score_page("slides-4", page(sample))
        self.assertEqual((totals["values"], totals["value_targets"]), (11, 12))
        for stem, refs in holdout.PAGES.items():
            if not refs:
                totals = holdout.score_page(stem, page(sample))
                self.assertEqual((totals["extra"], totals["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
