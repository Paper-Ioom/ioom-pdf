from collections import Counter
import unittest

import check_scanned_results as papers
import check_unseen_tables as first
import check_unseen_tables_extra as second
import check_unseen_tables_third as third
import check_unseen_tables_fourth as fourth
import check_unseen_tables_fifth as fifth
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = fifth.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    label = ("I", "II", "III", "IV")[number - 1] if stem.startswith("aps-") else number
    sample = block(label, widths)
    rows = sample["table"]["rows"]
    for i, expected in enumerate(fifth.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutE(unittest.TestCase):
    def test_source_independence_and_manifest(self):
        hashes = {sha for _, sha in fifth.SOURCES.values()}
        self.assertEqual(len(hashes), 9)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        for group in (first, second, third, fourth):
            self.assertTrue(hashes.isdisjoint(sha for _, sha in group.SOURCES.values()))
        for group in (first, third, fourth):
            self.assertNotIn("fifth_scorer", group.rubric())
        self.assertIn("fifth_scorer", fifth.rubric())
        positive = {s.split("-")[0] for s, refs in fifth.PAGES.items() if refs}
        negative = {s.split("-")[0] for s, refs in fifth.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(fifth.SOURCES))

    def test_missing_tables_and_ocr_failures_keep_all_denominators(self):
        for doc in ({}, page()):
            scores = Counter()
            for stem in fifth.PAGES:
                scores.update(fifth.score_page(stem, doc))
            self.assertEqual((scores["pages"], scores["negatives"], scores["targets"],
                              scores["span_targets"], scores["value_targets"]), (15, 5, 12, 12, 143))
            self.assertEqual((scores["roman_targets"], scores["roman_value_targets"]), (4, 72))
            self.assertEqual((scores["errors"], scores["negative_clear"]), (0, 5) if doc else (15, 0))

    def test_all_reference_positions_are_reachable(self):
        scores = Counter()
        for stem, refs in fifth.PAGES.items():
            doc = page(*(perfect_table(stem, n) for n in refs))
            scores.update(fifth.score_page(stem, doc))
        self.assertEqual((scores["shape"], scores["span"], scores["values"],
                          scores["negative_clear"]), (12, 12, 143, 5))
        self.assertEqual((scores["roman_matched"], scores["roman_span"], scores["roman_values"]),
                         (4, 4, 72))

    def test_exact_caption_numerals_and_no_mutation(self):
        sample = perfect_table("aps-4", 1)
        for label in ("1", "IX", "I.1", "II", "IV", "l"):
            wrong = dict(sample, text=f"Table {label}. Caption")
            result = fifth.score_page("aps-4", page(wrong))
            self.assertEqual((result["matched"], result["extra"]), (0, 1))
        sample["text"] = "TABLE I. Example"
        self.assertEqual(fifth.score_page("aps-4", page(sample))["matched"], 1)
        self.assertEqual(fifth.score_page("acm-3", page(sample))["matched"], 0)
        self.assertEqual(sample["text"], "TABLE I. Example")

    def test_unmerged_headers_and_lost_precision(self):
        sample = perfect_table("aps-5", 2)
        sample["table"]["rows"][0]["cells"] = [{"columnSpan": 1}] * 5
        result = fifth.score_page("aps-5", page(sample))
        self.assertEqual((result["shape"], result["span"], result["values"]), (1, 0, 0))
        sample = perfect_table("aps-4", 1)
        sample["table"]["rows"][3]["cells"][2]["runs"] = [{"text": "300"}]
        result = fifth.score_page("aps-4", page(sample))
        self.assertEqual((result["values"], result["value_targets"]), (11, 12))


if __name__ == "__main__":
    unittest.main()
