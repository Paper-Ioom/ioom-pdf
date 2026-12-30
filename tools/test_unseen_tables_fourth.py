from collections import Counter
import re
import unittest

import check_scanned_results as papers
import check_unseen_tables as first
import check_unseen_tables_extra as second
import check_unseen_tables_third as third
import check_unseen_tables_fourth as fourth
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = fourth.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for i, expected in enumerate(fourth.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutD(unittest.TestCase):
    def test_independence(self):
        hashes = {sha for _, sha in fourth.SOURCES.values()}
        self.assertEqual(len(hashes), 11)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        for group in (first, second, third):
            self.assertTrue(hashes.isdisjoint(sha for _, sha in group.SOURCES.values()))
        self.assertNotIn("fourth_scorer", first.rubric())
        self.assertNotIn("fourth_scorer", third.rubric())
        self.assertIn("fourth_scorer", fourth.rubric())
        positive = {stem.split("-")[0] for stem, refs in fourth.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in fourth.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(fourth.SOURCES))

    def test_missing_tables_and_ocr_failures_keep_full_denominators(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in fourth.PAGES:
                result.update(fourth.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["merged_targets"], result["negatives"], result["value_targets"]),
                             (20, 17, 17, 2, 9, 104))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 9) if doc else (20, 0))
            self.assertEqual((result["shape"], result["merged_span"], result["values"]), (0, 0, 0))

    def test_every_cell_can_be_credited(self):
        result = Counter()
        for stem, refs in fourth.PAGES.items():
            if any(r.colspans or r.rowspans for r in refs.values()):
                self.assertEqual(len(refs), 1)
            doc = page(*(perfect_table(stem, n) for n in refs))
            result.update(fourth.score_page(stem, doc))
        self.assertEqual((result["shape"], result["span"], result["merged_span"],
                          result["negative_clear"], result["values"]), (17, 17, 2, 9, 104))
        numbers = [v for tables in fourth.VALUES.values() for grid in tables.values()
                   for row in grid for v in row if re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", v)]
        self.assertEqual(len(numbers), 59)

    def test_precision_and_an_omitted_table_on_the_same_page(self):
        stem = "pmlr-5"
        example = perfect_table(stem, 4)
        example["table"]["rows"][2]["cells"][1]["runs"] = [{"text": "0.6789"}]
        scores = fourth.score_page(stem, page(example))
        self.assertEqual((scores["matched"], scores["targets"], scores["values"], scores["value_targets"]),
                         (1, 2, 7, 16))

    def test_unmerged_header_prevents_value_credit(self):
        stem = "apa-1"
        example = perfect_table(stem, 1)
        example["table"]["rows"][0]["cells"] = [{"columnSpan": 1}] * 4
        scores = fourth.score_page(stem, page(example))
        self.assertEqual((scores["merged_shape"], scores["merged_span"], scores["values"]), (1, 0, 0))
        scores = fourth.score_page("phil-1", page(example))
        self.assertEqual((scores["extra"], scores["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
