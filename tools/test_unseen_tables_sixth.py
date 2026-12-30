from collections import Counter
from pathlib import PurePosixPath
import unittest

import check_scanned_results as papers
import check_unseen_tables as first
import check_unseen_tables_extra as second
import check_unseen_tables_third as third
import check_unseen_tables_fourth as fourth
import check_unseen_tables_fifth as fifth
import check_unseen_tables_sixth as sixth
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = sixth.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            rows[row - 1 + offset]["cells"][column - 1]["rowSpan"] = 0 if offset else height
    for i, expected in enumerate(sixth.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutF(unittest.TestCase):
    def test_independent_editions_and_template_families(self):
        # A-E paths are relative to doc/latex. F may use any doc/ subtree.
        previous = [source for group in (first, second, third, fourth, fifth)
                    for source in group.SOURCES.values()]
        hashes = {sha for _, sha in sixth.SOURCES.values()}
        families = {PurePosixPath(path).parts[1] for path, _ in sixth.SOURCES.values()}
        self.assertEqual(len(hashes), len(sixth.SOURCES))
        self.assertEqual(len(families), len(sixth.SOURCES))
        self.assertEqual(len(families), 20)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        self.assertFalse(hashes & {sha for _, sha in previous})
        self.assertFalse(families & {PurePosixPath(path).parts[0] for path, _ in previous})
        self.assertNotIn("sixth_scorer", first.rubric())
        self.assertIn("sixth_scorer", sixth.rubric())
        positive = {stem.split("-")[0] for stem, refs in sixth.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in sixth.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(sixth.SOURCES))

    def test_denominators_include_misses_and_ocr_errors(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in sixth.PAGES:
                result.update(sixth.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["negatives"], result["value_targets"]), (31, 25, 25, 10, 209))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 10) if doc else (31, 0))
            self.assertEqual((result["shape"], result["span"], result["values"]), (0, 0, 0))

    def test_every_position_can_be_credited(self):
        result = Counter()
        for stem, refs in sixth.PAGES.items():
            result.update(sixth.score_page(stem, page(*(perfect_table(stem, n) for n in refs))))
        self.assertEqual((result["shape"], result["span"], result["values"],
                          result["negative_clear"]), (25, 25, 209, 10))

    def test_missing_spans_block_values(self):
        for row in (0, 1, 2):
            sample = perfect_table("lect-4", 1)
            if row == 0:
                sample["table"]["rows"][row]["cells"] = [{"columnSpan": 1} for _ in range(4)]
            else:
                sample["table"]["rows"][row]["cells"][0].pop("rowSpan")
            result = sixth.score_page("lect-4", page(sample))
            self.assertEqual((result["shape"], result["span"], result["values"]), (1, 0, 0))

    def test_lost_precision_and_spurious_table(self):
        sample = perfect_table("lect-4", 1)
        sample["table"]["rows"][1]["cells"][3]["runs"] = [{"text": "38.0"}]
        result = sixth.score_page("lect-4", page(sample))
        self.assertEqual((result["values"], result["value_targets"]), (7, 8))
        result = sixth.score_page("geo-2", page(sample))
        self.assertEqual((result["extra"], result["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
