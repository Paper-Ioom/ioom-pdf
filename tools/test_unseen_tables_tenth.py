from collections import Counter
import json
from pathlib import Path, PurePosixPath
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
import check_unseen_tables_ninth as ninth
import check_unseen_tables_tenth as tenth
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = tenth.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            rows[row - 1 + offset]["cells"][column - 1]["rowSpan"] = 0 if offset else height
    for i, expected in enumerate(tenth.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutJ(unittest.TestCase):
    def test_independent_editions_and_template_families(self):
        # A-E use paths from doc/latex. F–J start one level higher.
        prior = [("latex/" + path, sha) for group in (first, second, third, fourth, fifth)
                 for path, sha in group.SOURCES.values()]
        prior.extend(sixth.SOURCES.values())
        prior.extend(seventh.SOURCES.values())
        prior.extend(eighth.SOURCES.values())
        prior.extend(ninth.SOURCES.values())
        hashes = {sha for _, sha in tenth.SOURCES.values()}
        families = {PurePosixPath(path).parts[1].casefold() for path, _ in tenth.SOURCES.values()}
        self.assertEqual(len(hashes), len(tenth.SOURCES))
        self.assertEqual(len(families), len(tenth.SOURCES))
        self.assertEqual(len(families), 16)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        self.assertFalse(hashes & {sha for _, sha in prior})
        self.assertFalse(families & {PurePosixPath(path).parts[1].casefold() for path, _ in prior})
        self.assertNotIn("tenth_scorer", first.rubric())
        self.assertIn("tenth_scorer", tenth.rubric())
        positive = {stem.split("-")[0] for stem, refs in tenth.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in tenth.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(tenth.SOURCES))

    def test_denominators_include_misses_and_ocr_errors(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in tenth.PAGES:
                result.update(tenth.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["negatives"], result["value_targets"]), (16, 11, 11, 5, 104))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 5) if doc else (16, 0))
            self.assertEqual((result["shape"], result["span"], result["values"]), (0, 0, 0))

    def test_every_position_can_be_credited(self):
        result = Counter()
        for stem, refs in tenth.PAGES.items():
            result.update(tenth.score_page(stem, page(*(perfect_table(stem, n) for n in refs))))
        self.assertEqual((result["shape"], result["span"], result["values"],
                          result["negative_clear"]), (11, 11, 104, 5))

    def test_bounds_cover_all_numbered_tables_and_are_frozen(self):
        source = Path(__file__).with_name("unseen_tenth_bounds.json")
        bounds = json.loads(source.read_bytes())
        self.assertEqual(tenth.rubric()["tenth_bounds"], tenth.suite.digest(source))
        self.assertEqual(set(bounds), {k for k, refs in tenth.PAGES.items() if refs})
        for stem, by_number in bounds.items():
            self.assertEqual(set(by_number), set(map(str, tenth.PAGES[stem])))
            for x0, y0, x1, y1 in by_number.values():
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)

    def test_partial_rule_requires_both_rowspans(self):
        for column in (0, 1):
            sample = perfect_table("conic-12", 1)
            sample["table"]["rows"][4]["cells"][column]["rowSpan"] = 1
            result = tenth.score_page("conic-12", page(sample))
            self.assertEqual((result["shape"], result["span"], result["values"]), (1, 0, 0))

    def test_wrapped_subheadings_and_exact_row_numbers(self):
        sample = perfect_table("bibstyle-6", 1)
        sample["table"]["rows"][2]["cells"][1]["runs"] = [{"text": "Authors"}]
        result = tenth.score_page("bibstyle-6", page(sample))
        self.assertEqual((result["values"], result["value_targets"]), (9, 10))
        sample["table"]["rows"][0]["cells"][2]["columnSpan"] = 1
        result = tenth.score_page("bibstyle-6", page(sample))
        self.assertEqual((result["span"], result["values"]), (0, 0))

    def test_wrong_caption_number_and_non_table_controls(self):
        sample = perfect_table("komavar-3", 2)
        sample["text"] = "Table 1. Other"
        result = tenth.score_page("komavar-3", page(sample))
        self.assertEqual((result["extra"], result["matched"], result["values"]), (1, 0, 0))
        for stem in ("mini-3", "access-3", "columns-3"):
            result = tenth.score_page(stem, page(sample))
            self.assertEqual((result["extra"], result["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
