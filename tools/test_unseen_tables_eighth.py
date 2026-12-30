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
import check_unseen_tables_eighth as eighth
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = eighth.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            rows[row - 1 + offset]["cells"][column - 1]["rowSpan"] = 0 if offset else height
    for i, expected in enumerate(eighth.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutH(unittest.TestCase):
    def test_independent_editions_and_template_families(self):
        # A-E use paths from doc/latex. F–H start one level higher.
        prior = [("latex/" + path, sha) for group in (first, second, third, fourth, fifth)
                 for path, sha in group.SOURCES.values()]
        prior.extend(sixth.SOURCES.values())
        prior.extend(seventh.SOURCES.values())
        hashes = {sha for _, sha in eighth.SOURCES.values()}
        families = {PurePosixPath(path).parts[1].casefold() for path, _ in eighth.SOURCES.values()}
        self.assertEqual(len(hashes), len(eighth.SOURCES))
        self.assertEqual(len(families), len(eighth.SOURCES))
        self.assertEqual(len(families), 16)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        self.assertFalse(hashes & {sha for _, sha in prior})
        self.assertFalse(families & {PurePosixPath(path).parts[1].casefold() for path, _ in prior})
        self.assertNotIn("eighth_scorer", first.rubric())
        self.assertIn("eighth_scorer", eighth.rubric())
        positive = {stem.split("-")[0] for stem, refs in eighth.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in eighth.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(eighth.SOURCES))

    def test_denominators_include_misses_and_ocr_errors(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in eighth.PAGES:
                result.update(eighth.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["negatives"], result["value_targets"]), (16, 16, 16, 3, 65))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 3) if doc else (16, 0))
            self.assertEqual((result["shape"], result["span"], result["values"]), (0, 0, 0))

    def test_every_position_can_be_credited(self):
        result = Counter()
        for stem, refs in eighth.PAGES.items():
            result.update(eighth.score_page(stem, page(*(perfect_table(stem, n) for n in refs))))
        self.assertEqual((result["shape"], result["span"], result["values"],
                          result["negative_clear"]), (16, 16, 65, 3))


    def test_both_group_headings_are_required(self):
        for row in (0, 11):
            sample = perfect_table("types-7", 1)
            sample["table"]["rows"][row]["cells"] = [{"columnSpan": 1}, {"columnSpan": 1}]
            result = eighth.score_page("types-7", page(sample))
            self.assertEqual((result["shape"], result["span"], result["values"]), (1, 0, 0))

    def test_caption_numbers_and_exact_strings(self):
        sample = perfect_table("side-11", 2)
        sample["table"]["rows"][1]["cells"][0]["runs"] = [{"text": "0.5"}]
        result = eighth.score_page("side-11", page(sample, sample))
        self.assertEqual((result["matched"], result["targets"], result["extra"]), (1, 3, 1))
        self.assertEqual((result["values"], result["value_targets"]), (8, 25))
        sample["text"] = "Table 7. Other"
        self.assertEqual(eighth.score_page("side-11", page(sample))["matched"], 0)
        result = eighth.score_page("verbs-6", page(sample))
        self.assertEqual((result["extra"], result["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
