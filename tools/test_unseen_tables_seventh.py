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
import check_unseen_tables_seventh as seventh
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = seventh.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            rows[row - 1 + offset]["cells"][column - 1]["rowSpan"] = 0 if offset else height
    for i, expected in enumerate(seventh.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutG(unittest.TestCase):
    def test_independent_editions_and_template_families(self):
        # A-E use paths from doc/latex. F and G start one level higher.
        prior = [("latex/" + path, sha) for group in (first, second, third, fourth, fifth)
                 for path, sha in group.SOURCES.values()]
        prior.extend(sixth.SOURCES.values())
        hashes = {sha for _, sha in seventh.SOURCES.values()}
        families = {PurePosixPath(path).parts[1] for path, _ in seventh.SOURCES.values()}
        self.assertEqual(len(hashes), len(seventh.SOURCES))
        self.assertEqual(len(families), len(seventh.SOURCES))
        self.assertEqual(len(families), 13)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        self.assertFalse(hashes & {sha for _, sha in prior})
        self.assertFalse(families & {PurePosixPath(path).parts[1] for path, _ in prior})
        self.assertNotIn("seventh_scorer", first.rubric())
        self.assertIn("seventh_scorer", seventh.rubric())
        positive = {stem.split("-")[0] for stem, refs in seventh.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in seventh.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(seventh.SOURCES))

    def test_denominators_include_misses_and_ocr_errors(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in seventh.PAGES:
                result.update(seventh.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["negatives"], result["value_targets"]), (23, 18, 18, 6, 177))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 6) if doc else (23, 0))
            self.assertEqual((result["shape"], result["span"], result["values"]), (0, 0, 0))

    def test_every_position_can_be_credited(self):
        result = Counter()
        for stem, refs in seventh.PAGES.items():
            result.update(seventh.score_page(stem, page(*(perfect_table(stem, n) for n in refs))))
        self.assertEqual((result["shape"], result["span"], result["values"],
                          result["negative_clear"]), (18, 18, 177, 6))

    def test_missing_spans_block_values(self):
        for row in (0, 1):
            sample = perfect_table("idx-3", 1)
            cells = sample["table"]["rows"][row]["cells"]
            if row:
                cells[0].pop("rowSpan")
            else:
                cells[1:] = [{"columnSpan": 1} for _ in range(3)]
            result = seventh.score_page("idx-3", page(sample))
            self.assertEqual((result["shape"], result["span"], result["values"]), (1, 0, 0))

    def test_missing_table_and_spurious_detection(self):
        sample = perfect_table("cook-9", 2)
        result = seventh.score_page("cook-9", page(sample))
        self.assertEqual((result["matched"], result["targets"], result["values"],
                          result["value_targets"]), (1, 2, 18, 22))
        result = seventh.score_page("graph-2", page(sample))
        self.assertEqual((result["extra"], result["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
