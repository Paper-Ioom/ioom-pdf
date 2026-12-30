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
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = ninth.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            rows[row - 1 + offset]["cells"][column - 1]["rowSpan"] = 0 if offset else height
    for i, expected in enumerate(ninth.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutI(unittest.TestCase):
    def test_independent_editions_and_template_families(self):
        # A-E use paths from doc/latex. F–I start one level higher.
        prior = [("latex/" + path, sha) for group in (first, second, third, fourth, fifth)
                 for path, sha in group.SOURCES.values()]
        prior.extend(sixth.SOURCES.values())
        prior.extend(seventh.SOURCES.values())
        prior.extend(eighth.SOURCES.values())
        hashes = {sha for _, sha in ninth.SOURCES.values()}
        families = {PurePosixPath(path).parts[1].casefold() for path, _ in ninth.SOURCES.values()}
        self.assertEqual(len(hashes), len(ninth.SOURCES))
        self.assertEqual(len(families), len(ninth.SOURCES))
        self.assertEqual(len(families), 32)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        self.assertFalse(hashes & {sha for _, sha in prior})
        self.assertFalse(families & {PurePosixPath(path).parts[1].casefold() for path, _ in prior})
        self.assertNotIn("ninth_scorer", first.rubric())
        self.assertIn("ninth_scorer", ninth.rubric())
        positive = {stem.split("-")[0] for stem, refs in ninth.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in ninth.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(ninth.SOURCES))

    def test_denominators_include_misses_and_ocr_errors(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in ninth.PAGES:
                result.update(ninth.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["negatives"], result["value_targets"]), (32, 24, 23, 8, 189))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 8) if doc else (32, 0))
            self.assertEqual((result["shape"], result["span"], result["values"]), (0, 0, 0))

    def test_every_position_can_be_credited(self):
        result = Counter()
        for stem, refs in ninth.PAGES.items():
            result.update(ninth.score_page(stem, page(*(perfect_table(stem, n) for n in refs))))
        self.assertEqual((result["shape"], result["span"], result["values"],
                          result["negative_clear"]), (24, 23, 189, 8))

    def test_bounds_cover_all_numbered_tables_and_are_frozen(self):
        source = Path(__file__).with_name("unseen_ninth_bounds.json")
        bounds = json.loads(source.read_bytes())
        self.assertEqual(ninth.rubric()["ninth_bounds"], ninth.suite.digest(source))
        self.assertEqual(set(bounds), {k for k, refs in ninth.PAGES.items() if refs})
        for stem, by_number in bounds.items():
            self.assertEqual(set(by_number), set(map(str, ninth.PAGES[stem])))
            for x0, y0, x1, y1 in by_number.values():
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)

    def test_grouped_heading_needs_both_directions(self):
        for row, column, key in [(0, 4, "columnSpan"), (0, 1, "rowSpan"), (1, 1, "rowSpan")]:
            sample = perfect_table("zhtext-2", 1)
            sample["table"]["rows"][row]["cells"][column][key] = 1
            result = ninth.score_page("zhtext-2", page(sample))
            self.assertEqual((result["shape"], result["span"], result["values"]), (1, 0, 0))

    def test_numeric_precision_and_prose_reference(self):
        sample = perfect_table("force-12", 1)
        sample["table"]["rows"][2]["cells"][1]["runs"] = [{"text": "10"}]
        result = ninth.score_page("force-12", page(sample))
        self.assertEqual((result["values"], result["value_targets"]), (19, 20))
        result = ninth.score_page("index-7", page(sample))
        self.assertEqual((result["extra"], result["negative_clear"]), (1, 0))

    def test_wrong_table_number_does_not_earn_credit(self):
        sample = perfect_table("penalty-16", 2)
        sample["text"] = "Table 1. Other"
        result = ninth.score_page("penalty-16", page(sample))
        self.assertEqual((result["extra"], result["matched"], result["values"]), (1, 0, 0))


if __name__ == "__main__":
    unittest.main()
