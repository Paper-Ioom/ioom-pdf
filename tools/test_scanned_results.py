from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from check_scanned_results import NUMBERS, PAGES, PANEL_NUMBERS, SPARSE_GRID, Reference, compare, generate, score_page


def page(*blocks):
    return {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": [],
            "sections": [{"blocks": [{"block": block} for block in blocks]}]}


def table(caption, rows, cols):
    return {"kind": "table", "text": caption,
            "table": {"columnCount": cols, "rows": [
                {"cells": [{"columnSpan": 1} for _ in range(cols)]} for _ in range(rows)]}}


def ablations():
    panels = [{"label": label, "table": table("", rows, cols)["table"]}
              for label, rows, cols in [("a", 6, 4), ("b", 4, 4), ("c", 6, 7), ("d", 4, 7), ("e", 4, 5)]]
    rows = panels[2]["table"]["rows"]
    for i in (2, 4):
        rows[i]["cells"][0]["rowSpan"] = 2
        rows[i + 1]["cells"][0]["rowSpan"] = 0
    panels[4]["table"]["rows"][0]["cells"][1]["runs"] = [{"text": "mask branch"}]
    return {"kind": "table", "text": "Table 2. Ablations", "tablePanels": panels}


def panel_scores(block):
    counts = Counter()
    score_page("mask-rcnn-6", page(block), counts)
    return counts


def sparse_table():
    block = table("Table 3. Variations", 21, 13)
    rows = block["table"]["rows"]
    for start, height in [(2, 4), (6, 2), (8, 7), (15, 4)]:
        rows[start]["cells"][0]["rowSpan"] = height
        for row in rows[start + 1:start + height]:
            row["cells"][0]["rowSpan"] = 0
    for row, values in zip(rows[1:], SPARSE_GRID):
        for cell, text in zip(row["cells"][-len(values):], values):
            if text != ".":
                cell["runs"] = [{"text": text}]
    rows[19]["cells"][1:10] = [{"columnSpan": 9, "runs": [{"text": "text alternative"}]}]
    return block


def sparse_scores(block):
    counts = Counter()
    score_page("attention-9", page(block), counts)
    return counts["sparse_numeric"], counts["sparse_blank"]


class ScannedResultTables(unittest.TestCase):
    def test_missing_tables_stay_in_all_eligible_denominators(self):
        counts = Counter()
        for stem in PAGES:
            score_page(stem, page(), counts)
        self.assertEqual(len(PAGES), 13)
        self.assertEqual((counts["reference"], counts["shape_refs"], counts["span_refs"]), (18, 16, 14))
        self.assertEqual(counts["structured"], 0)
        self.assertEqual((counts["panel_refs"], counts["panel_exact"]), (5, 0))
        self.assertEqual(counts["numeric_cells"], 108)
        self.assertEqual(sum(counts[key] for key in NUMBERS), 0)
        self.assertEqual((counts["sparse_numeric_refs"], counts["sparse_blank_refs"]), (95, 136))
        self.assertEqual((counts["sparse_numeric"], counts["sparse_blank"]), (0, 0))

    def test_sparse_cells_count_precision_omissions_and_false_fills_separately(self):
        block = sparse_table()
        counts = Counter()
        score_page("attention-9", page(block), counts)
        self.assertEqual((counts["shape"], counts["exact"], counts["numeric_cells"]), (1, 0, 0))
        self.assertEqual(sparse_scores(block), (95, 136))
        rows = block["table"]["rows"]
        rows[1]["cells"][9]["runs"] = [{"text": "100"}, {"text": "K"}]
        rows[2]["cells"][1]["runs"] = [{"text": "6"}]  # Unprinted base value.
        rows[3]["cells"][10]["runs"] = [{"text": "5.0"}]  # Printed as 5.00.
        rows[8]["cells"][1]["runs"] = []
        rows[19]["cells"][-1]["runs"] = [{"text": "0"}]
        self.assertEqual(sparse_scores(block), (93, 134))

    def test_sparse_grid_requires_group_spans_and_explicit_blank_slots(self):
        block = sparse_table()
        rows = block["table"]["rows"]
        rows[19]["cells"][1:2] = [{"columnSpan": 7}, {"columnSpan": 2}]
        self.assertEqual(sparse_scores(block), (95, 136))
        rows[19]["cells"][2]["columnSpan"] = 3  # Encroaches on the score.
        self.assertEqual(sparse_scores(block), (0, 0))
        rows[19]["cells"][2]["columnSpan"] = 2
        rows[3]["cells"][0]["rowSpan"] = 1
        self.assertEqual(sparse_scores(block), (0, 0))
        rows[3]["cells"][0]["rowSpan"] = 0
        rows[2]["cells"].pop(1)
        self.assertEqual(sparse_scores(block), (0, 0))
        legacy = {"kind": "table", "text": "Table 3.", "tableRows": [[""] * 13] * 21}
        self.assertEqual(sparse_scores(legacy), (0, 0))

    def test_numeric_cells_preserve_precision_and_ignore_method_labels(self):
        key = ("mask-rcnn-8", 6)
        block = table("Table 6.", 3, 6)
        rows = block["table"]["rows"]
        for row, values in zip(rows[1:], ["59.8 86.2 66.7 55.1 67.4", "64.2 86.6 69.7 58.7 73.0"]):
            for cell, value in zip(row["cells"][1:], values.split()):
                cell["runs"] = [{"text": value}]
        rows[1]["cells"][1]["runs"] = [{"text": "59"}, {"text": ".8"}]
        rows[2]["cells"][-1]["runs"] = [{"text": "73"}]
        counts = Counter()
        score_page(key[0], page(block), counts)
        self.assertEqual(counts[key], 9)
        self.assertEqual(counts["numeric_cells"], 30)  # Missing Table 4 contributes 20.

    def test_bad_header_span_invalidates_every_number(self):
        key = ("bert-16", 8)
        block = table("Table 8.", 9, 6)
        rows = block["table"]["rows"]
        rows[0]["cells"] = [{"columnSpan": 3}, {"columnSpan": 3}]
        rows[1]["cells"] = [{"columnSpan": width} for width in (1, 1, 1, 1, 2)]
        for row, line in zip(rows[3:], NUMBERS[key]):
            for cell, text in zip(row["cells"], line.split()):
                cell["runs"] = [{"text": text}]
        rows[3]["cells"][0]["runs"] = [{"text": "80"}]
        counts = Counter()
        score_page(key[0], page(block), counts)
        self.assertEqual((counts[key], counts["numeric_cells"]), (35, 36))
        rows[1]["cells"].reverse()
        counts = Counter()
        score_page(key[0], page(block), counts)
        self.assertEqual((counts[key], counts["numeric_cells"]), (0, 36))

    def test_numbered_matches_are_page_local_and_do_not_reward_duplicates(self):
        counts = Counter()
        doc = page(table("Table 6. Last", 3, 6), table("Table 4: First", 5, 6),
                   {"kind": "table", "text": "Table 5. Crop only"}, table("Table 5. Duplicate", 5, 4),
                   table("Table 5.2", 5, 4), table("Table 1. Other", 5, 4),
                   table("See Table 5", 5, 4), {"kind": "figure", "text": "Table 5."})
        score_page("mask-rcnn-8", doc, counts)
        self.assertEqual((counts["predicted"], counts["matched"], counts["structured"]), (7, 3, 2))
        self.assertEqual((counts["shape"], counts["exact"]), (2, 2))

    def test_uncertain_spans_and_flat_panel_predictions_never_get_exact_credit(self):
        counts = Counter()
        score_page("bert-9", page(table("Table 7:", 14, 3)), counts)
        score_page("mask-rcnn-6", page(table("Table 2.", 6, 4)), counts)
        score_page("bert-8", page(table("Table 5:", 7, 6)), counts)
        self.assertEqual((counts["structured"], counts["shape"], counts["exact"]), (2, 1, 0))
        self.assertEqual((counts["panel_predicted"], counts["panel_exact"]), (0, 0))

    def test_panel_metrics_keep_signs_precision_and_denominator(self):
        block = ablations()
        panels = block["tablePanels"]
        for panel in panels:
            grid = PANEL_NUMBERS[("mask-rcnn-6", 2)][panel["label"]]
            for row, line in zip(panel["table"]["rows"][1:], grid):
                values = line.split()
                for cell, value in zip(row["cells"][-len(values):], values):
                    cell["runs"] = [{"text": value}]
        counts = panel_scores(block)
        self.assertEqual((counts["panel_numeric"], counts["panel_numeric_refs"]), (66, 66))
        panels[1]["table"]["rows"][-1]["cells"][2]["runs"] = [{"text": "7.1"}]
        panels[4]["table"]["rows"][2]["cells"][-2]["runs"] = [{"text": "54"}]
        self.assertEqual(panel_scores(block)["panel_numeric"], 64)
        panels.pop()
        counts = panel_scores(block)
        self.assertEqual((counts["panel_numeric"], counts["panel_numeric_refs"]), (0, 66))

    def test_five_exact_panels_count_as_one_structure_and_no_single_grids(self):
        counts = panel_scores(ablations())
        self.assertEqual((counts["panel_predicted"], counts["panel_matched"], counts["panel_shape"],
                          counts["panel_exact"], counts["panel_refs"]), (5, 5, 5, 5, 5))
        self.assertEqual((counts["reference"], counts["structured"]), (1, 1))
        self.assertEqual((counts["shape_refs"], counts["span_refs"], counts["shape"], counts["exact"]),
                         (0, 0, 0, 0))

    def test_panel_order_count_and_parent_grid_are_strict(self):
        block = ablations()
        panels = block["tablePanels"]
        panels[0], panels[1] = panels[1], panels[0]
        counts = panel_scores(block)
        self.assertEqual((counts["panel_matched"], counts["panel_exact"], counts["structured"]), (3, 3, 0))
        panels[0], panels[1] = panels[1], panels[0]
        last = panels.pop()
        counts = panel_scores(block)
        self.assertEqual((counts["panel_exact"], counts["panel_refs"], counts["structured"]), (4, 5, 0))
        panels.extend([last, last])
        counts = panel_scores(block)
        self.assertEqual((counts["panel_predicted"], counts["structured"]), (6, 0))
        panels.pop()
        for field in ("table", "tableRows"):
            grid = table("", 4, 5)["table"]
            self.assertEqual(panel_scores({**block, field: grid if field == "table" else [["x"]]})["structured"], 0)

    def test_panels_require_complete_columns_and_positioned_spans(self):
        block = ablations()
        panels = block["tablePanels"]
        top = panels[4]["table"]
        top["columnCount"] = 4
        counts = panel_scores(block)
        self.assertEqual((counts["panel_shape"], counts["panel_exact"], counts["structured"]), (4, 4, 0))
        top["columnCount"] = 5
        top["rows"][0]["cells"] = [{"columnSpan": n} for n in (2, 1, 1, 1)]
        panels[3]["table"]["rows"][1]["cells"].pop()
        panels[2]["table"]["rows"][3]["cells"][0]["runs"] = [{"text": "repeated"}]
        counts = panel_scores(block)
        self.assertEqual((counts["panel_shape"], counts["panel_exact"], counts["structured"]), (5, 2, 0))

    def test_mask_branch_heading_has_its_own_column_next_to_the_blank_stub(self):
        block = ablations()
        header = block["tablePanels"][4]["table"]["rows"][0]["cells"]
        header[0], header[1] = header[1], header[0]
        counts = panel_scores(block)
        self.assertEqual((counts["panel_shape"], counts["panel_exact"], counts["structured"]), (5, 4, 0))

    def test_legacy_or_incomplete_panel_grids_do_not_get_exact_credit(self):
        block = ablations()
        panels = block["tablePanels"]
        panels[0].pop("table")
        panels[0]["tableRows"] = [["a", "b", "c", "d"]] * 6
        panels[1]["table"]["rows"][0].pop("cells")
        panels[3]["table"]["rows"][0]["cells"][0].pop("columnSpan")
        counts = panel_scores(block)
        self.assertEqual((counts["panel_shape"], counts["panel_exact"], counts["structured"]), (4, 2, 0))

    def test_spans_require_the_right_positions_and_empty_continuations(self):
        counts = Counter()
        ref = Reference(2, 3, ((1, 2, 2),), ((1, 1, 2),))
        block = table("Table 1.", 2, 3)
        first, second = [row["cells"] for row in block["table"]["rows"]]
        first.pop()
        first[0]["rowSpan"] = 2
        first[1]["columnSpan"] = 2
        second[0]["rowSpan"] = 0
        compare(ref, block, counts)
        self.assertEqual(counts["exact"], 1)
        first.reverse()
        compare(ref, block, counts)
        first.reverse()
        second[0]["runs"] = [{"text": "stray"}]
        compare(ref, block, counts)
        second.pop(0)
        compare(ref, block, counts)
        self.assertEqual((counts["shape"], counts["exact"]), (4, 1))

    def test_legacy_rows_score_only_dimensions(self):
        counts = Counter()
        compare(Reference(2, 2), {"tableRows": [["a", "b"], ["c", "d"]]}, counts)
        self.assertEqual((counts["structured"], counts["shape"], counts["exact"]), (1, 1, 0))

    def test_incomplete_ocr_and_unexpected_pdf_edition_fail(self):
        with self.assertRaises(ValueError):
            score_page("bert-7", dict(page(), ocrPageCount=0), Counter())
        with TemporaryDirectory() as temp:
            source = Path(temp)
            (source / "attention.pdf").write_bytes(b"different edition")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                generate(source / "output", source)
            self.assertFalse((source / "output").exists())


if __name__ == "__main__":
    unittest.main()
