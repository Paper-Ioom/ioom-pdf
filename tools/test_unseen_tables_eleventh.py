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
import check_unseen_tables_eleventh as eleventh
from test_unseen_tables import block, page


def perfect_table(stem, number):
    ref = eleventh.PAGES[stem][number]
    widths = [[1] * ref.cols for _ in range(ref.rows)]
    for row, column, width in sorted(ref.colspans, reverse=True):
        widths[row - 1][column - 1:column - 1 + width] = [width]
    sample = block(number, widths)
    rows = sample["table"]["rows"]
    for row, column, height in ref.rowspans:
        for offset in range(height):
            logical_column = 1
            for cell in rows[row - 1 + offset]["cells"]:
                if logical_column == column:
                    cell["rowSpan"] = 0 if offset else height
                    break
                logical_column += cell["columnSpan"]
            else:
                raise AssertionError("row span starts inside a merged cell")
    for i, expected in enumerate(eleventh.VALUES.get(stem, {}).get(number, ()), 1):
        for j, value in enumerate(expected):
            rows[i]["cells"][j]["runs"] = [{"text": value}]
    return sample


class HoldoutL(unittest.TestCase):
    def test_independent_editions_and_template_families(self):
        # A-E use paths from doc/latex. F–L start one level higher.
        prior = [("latex/" + path, sha) for group in (first, second, third, fourth, fifth)
                 for path, sha in group.SOURCES.values()]
        prior.extend(sixth.SOURCES.values())
        prior.extend(seventh.SOURCES.values())
        prior.extend(eighth.SOURCES.values())
        prior.extend(ninth.SOURCES.values())
        prior.extend(tenth.SOURCES.values())
        hashes = {sha for _, sha in eleventh.SOURCES.values()}
        families = {PurePosixPath(path).parts[1].casefold() for path, _ in eleventh.SOURCES.values()}
        self.assertEqual(len(hashes), len(eleventh.SOURCES))
        self.assertEqual(len(families), len(eleventh.SOURCES))
        self.assertEqual(len(families), 29)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        self.assertFalse(hashes & {sha for _, sha in prior})
        self.assertFalse(families & {PurePosixPath(path).parts[1].casefold() for path, _ in prior})
        self.assertNotIn("eleventh_scorer", first.rubric())
        self.assertIn("eleventh_scorer", eleventh.rubric())
        positive = {stem.split("-")[0] for stem, refs in eleventh.PAGES.items() if refs}
        negative = {stem.split("-")[0] for stem, refs in eleventh.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))
        self.assertEqual(positive | negative, set(eleventh.SOURCES))

    def test_denominators_include_misses_and_ocr_errors(self):
        for doc in ({}, page()):
            result = Counter()
            for stem in eleventh.PAGES:
                result.update(eleventh.score_page(stem, doc))
            self.assertEqual((result["pages"], result["targets"], result["span_targets"],
                              result["negatives"], result["value_targets"]), (29, 22, 21, 7, 248))
            self.assertEqual((result["errors"], result["negative_clear"]), (0, 7) if doc else (29, 0))
            self.assertEqual((result["shape"], result["span"], result["values"]), (0, 0, 0))

    def test_every_position_can_be_credited(self):
        result = Counter()
        for stem, refs in eleventh.PAGES.items():
            result.update(eleventh.score_page(stem, page(*(perfect_table(stem, n) for n in refs))))
        self.assertEqual((result["shape"], result["span"], result["values"],
                          result["negative_clear"]), (22, 21, 248, 7))

    def test_bounds_cover_all_numbered_tables_and_are_frozen(self):
        source = Path(__file__).with_name("unseen_eleventh_bounds.json")
        bounds = json.loads(source.read_bytes())
        self.assertEqual(eleventh.rubric()["eleventh_bounds"], eleventh.suite.digest(source))
        self.assertEqual(set(bounds), {k for k, refs in eleventh.PAGES.items() if refs})
        for stem, by_number in bounds.items():
            self.assertEqual(set(by_number), set(map(str, eleventh.PAGES[stem])))
            for x0, y0, x1, y1 in by_number.values():
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)

    def test_nested_operators_need_explicit_continuations(self):
        for row, column, height in eleventh.GRADE.rowspans:
            sample = perfect_table("grade-2", 1)
            sample["table"]["rows"][row + height - 2]["cells"][column - 1]["rowSpan"] = 1
            result = eleventh.score_page("grade-2", page(sample))
            self.assertEqual((result["shape"], result["span"]), (1, 0))

    def test_shared_headings_and_printed_precision(self):
        sample = perfect_table("toc-4", 1)
        sample["table"]["rows"][6]["cells"][2]["runs"] = [{"text": "7"}]
        result = eleventh.score_page("toc-4", page(sample))
        self.assertEqual((result["values"], result["value_targets"]), (42, 43))
        sample["table"]["rows"][0]["cells"][2]["columnSpan"] = 1
        result = eleventh.score_page("toc-4", page(sample))
        self.assertEqual((result["span"], result["values"]), (0, 0))

    def test_wrong_caption_number_and_non_table_controls(self):
        sample = perfect_table("chassis-11", 2)
        sample["text"] = "Table 1. Other"
        result = eleventh.score_page("chassis-11", page(sample))
        self.assertEqual((result["extra"], result["matched"], result["values"]), (1, 0, 0))
        for stem, refs in eleventh.PAGES.items():
            if not refs:
                result = eleventh.score_page(stem, page(sample))
                self.assertEqual((result["extra"], result["negative_clear"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
