from collections import Counter
import unittest

import check_scanned_results as papers
import check_unseen_tables as first
import check_unseen_tables_extra as second
import check_unseen_tables_third as third


def page(*blocks):
    return {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": {},
            "sections": [{"blocks": [{"block": block} for block in blocks]}]}


def perfect_table(stem):
    (number, ref), = third.PAGES[stem].items()
    widths = {(i, j): w for i, j, w in ref.colspans}
    heights = {(i, j): h for i, j, h in ref.rowspans}
    for i, j, h in ref.rowspans:
        for offset in range(1, h):
            heights[i + offset, j] = 0
    rows = []
    for i in range(1, ref.rows + 1):
        cells = []
        j = 1
        while j <= ref.cols:
            width = widths.get((i, j), 1)
            cells.append({"columnSpan": width, "rowSpan": heights.get((i, j), 1)})
            j += width
        rows.append({"cells": cells})
    for i, targets in enumerate(third.VALUES.get(stem, {}).get(number, ()), 1):
        for j, expected in enumerate(targets):
            rows[i]["cells"][j]["runs"] = [{"text": expected}]
    return {"kind": "table", "text": f"Table {number}. Test",
            "table": {"columnCount": ref.cols, "rows": rows}}


class HoldoutC(unittest.TestCase):
    def test_independent_sources_and_runner(self):
        hashes = {digest for _, digest in third.SOURCES.values()}
        self.assertEqual(len(hashes), 14)
        self.assertTrue(hashes.isdisjoint(papers.SOURCES.values()))
        for group in (first, second):
            self.assertTrue(hashes.isdisjoint(sha for _, sha in group.SOURCES.values()))
        self.assertNotIn("third_scorer", first.rubric())
        self.assertIn("third_scorer", third.rubric())
        self.assertIs(first.rubric()["pages"], first.PAGES)
        self.assertIs(third.rubric()["pages"], third.PAGES)
        self.assertEqual({s.split("-")[0] for s in third.PAGES}, set(third.SOURCES))
        positive = {s.split("-")[0] for s, refs in third.PAGES.items() if refs}
        negative = {s.split("-")[0] for s, refs in third.PAGES.items() if not refs}
        self.assertTrue(positive.isdisjoint(negative))

    def test_missing_tables_and_ocr_failures_keep_every_denominator(self):
        for doc in (page(), {}):
            counts = Counter()
            for stem in third.PAGES:
                counts.update(third.score_page(stem, doc))
            self.assertEqual((counts["pages"], counts["targets"], counts["span_targets"],
                              counts["merged_targets"], counts["value_targets"], counts["negatives"]),
                             (40, 29, 29, 9, 95, 11))
            self.assertEqual((counts["matched"], counts["merged_span"], counts["values"]), (0, 0, 0))
            self.assertEqual((counts["errors"], counts["negative_clear"]), (0, 11) if doc else (40, 0))

    def test_every_position_is_reachable(self):
        counts = Counter()
        for stem, refs in third.PAGES.items():
            with self.subTest(stem=stem):
                if refs:
                    self.assertEqual(len(refs), 1)
                    doc = page(perfect_table(stem))
                else:
                    doc = page()
                counts.update(third.score_page(stem, doc))
        self.assertEqual((counts["shape"], counts["span"], counts["merged_shape"],
                          counts["merged_span"], counts["values"], counts["negative_clear"]),
                         (29, 29, 9, 9, 95, 11))

    def test_continuations_gate_exact_text_and_numbers(self):
        stem = "patent-26"
        block = perfect_table(stem)
        rows = block["table"]["rows"]
        rows[1]["cells"][0]["runs"] = [{"text": "01"}]
        rows[5]["cells"][1]["runs"] = [{"text": "name"}]
        result = third.score_page(stem, page(block))
        self.assertEqual((result["values"], result["value_targets"]), (4, 6))
        rows[2]["cells"][0]["rowSpan"] = 1
        result = third.score_page(stem, page(block))
        self.assertEqual((result["shape"], result["merged_span"], result["values"]), (1, 0, 0))

    def test_correct_shape_with_split_heading_and_false_positives(self):
        stem = "symbols-8"
        block = perfect_table(stem)
        block["table"]["rows"][0]["cells"][1:] = [{"columnSpan": 1}] * 12
        result = third.score_page(stem, page(block, perfect_table(stem)))
        self.assertEqual((result["merged_shape"], result["merged_span"], result["extra"]), (1, 0, 1))
        result = third.score_page("ald-2", page(block))
        self.assertEqual((result["negative_clear"], result["extra"]), (0, 1))


if __name__ == "__main__":
    unittest.main()
