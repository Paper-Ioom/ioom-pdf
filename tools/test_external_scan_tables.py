from collections import Counter
from importlib import import_module
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import check_external_scan_tables as external
import check_scanned_results as papers
import check_unseen_tables as primary


def page(*blocks):
    return {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": {},
            "sections": [{"blocks": [{"block": block} for block in blocks]}]}


def perfect(ref):
    x0, y0, x1, y1 = ref["box"]
    span = {(r, c): w for r, c, w in ref["colspans"]}
    values = {(r, c): text for r, c, text in ref["checks"]}
    rows = []
    for r in range(1, ref["rows"] + 1):
        c, cells = 1, []
        while c <= ref["cols"]:
            w = span.get((r, c), 1)
            cells.append({"columnSpan": w, "runs": [{"text": values.get((r, c), "")}]})
            c += w
        rows.append({"cells": cells})
    return {"kind": "table", "bounds": [[x0, y0], [x1 - x0, y1 - y0]],
            "table": {"rows": rows, "columnCount": ref["cols"]}}


class ExternalScanTests(unittest.TestCase):
    def test_distinct_provenance_and_isolated_runner(self):
        suffixes = ("", "_extra", "_third", "_fourth", "_fifth", "_sixth", "_seventh", "_eighth", "_ninth", "_tenth")
        previous = set(papers.SOURCES.values())
        for suffix in suffixes:
            previous.update(digest for _, digest in import_module("check_unseen_tables" + suffix).SOURCES.values())
        pages = external.PAGES.values()
        hashes = {s["sha256"] for s in pages}
        self.assertEqual(len(hashes), len(external.PAGES))
        self.assertTrue(previous.isdisjoint(hashes))
        self.assertTrue(previous.isdisjoint(s["mandoc_sha256"] for s in pages if "mandoc_sha256" in s))
        self.assertIn("longtable-6", primary.PAGES)
        self.assertNotIn("record", primary.PAGES)

    def test_empty_document_does_not_hide_misses(self):
        for valid in [False, True]:
            total = Counter()
            for name in external.PAGES:
                total.update(external.score_page(name, page() if valid else {}))
            self.assertEqual((total["pages"], total["negatives"], total["missed"]), (17, 6, 13))
            self.assertEqual((total["targets"], total["span_targets"], total["value_targets"]), (13, 13, 182))
            self.assertEqual(total["errors"], 0 if valid else 17)
            self.assertEqual(total["negative_clear"], 6 if valid else 0)

    def test_every_captionless_label_can_earn_credit_in_reverse_order(self):
        for name, entry in external.PAGES.items():
            refs = entry["tables"]
            for ref in refs:
                coords = [(r, c) for r, c, text in ref["checks"] if text]
                self.assertEqual(len(set(coords)), len(ref["checks"]))
                x0, y0, x1, y1 = ref["box"]
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)
            result = external.score_page(name, page(*(perfect(t) for t in reversed(refs))))
            for key in ("matched", "iou90", "shape", "span"):
                self.assertEqual(result[key], len(refs), name)
            self.assertEqual(result["values"], result["value_targets"], name)
            self.assertEqual(result["extra"], 0)

    def test_missing_or_duplicate_boxes_cannot_boost_hits(self):
        one = perfect(external.PAGES["references"]["tables"][0])
        duplicate = external.score_page("references", page(one, one))
        self.assertEqual((duplicate["matched"], duplicate["extra"], duplicate["missed"]), (1, 1, 1))
        for bounds in (None, [[1, 1], [0, -1]], [[0, 1], [float("nan"), 1]], [[0, 0], [20, 20]]):
            one["bounds"] = bounds
            stats = external.score_page("references", page(one))
            self.assertEqual((stats["matched"], stats["extra"], stats["values"]), (0, 1, 0))
        self.assertEqual(external.score_page("cover", page(one))["negative_clear"], 0)

    def test_correct_size_but_wrong_merge_gets_no_value_credit(self):
        one = perfect(external.PAGES["record"]["tables"][0])
        row = one["table"]["rows"][1]
        row["cells"][1]["columnSpan"] = 4
        row["cells"].append({"columnSpan": 1, "runs": []})
        data = external.score_page("record", page(one))
        self.assertEqual((data["shape"], data["wrong_spans"], data["span"], data["values"]), (1, 1, 0, 0))

    def test_text_is_exact_and_only_after_structure(self):
        one = perfect(external.PAGES["trace"]["tables"][0])
        one["table"]["rows"][1]["cells"][0]["runs"][0]["text"] = "04"
        result = external.score_page("trace", page(one))
        self.assertEqual((result["values"], result["value_targets"]), (9, 10))
        one["table"]["rows"].pop()
        result = external.score_page("trace", page(one))
        self.assertEqual((result["wrong_shape"], result["values"]), (1, 0))
        del one["table"]
        result = external.score_page("trace", page(one))
        self.assertEqual((result["matched"], result["crop_only"], result["values"]), (1, 1, 0))

    def test_changed_predictions_and_incomplete_runs_fail_verification(self):
        with TemporaryDirectory() as path:
            root = Path(path)
            files = {}
            for key in external.PAGES:
                output = root / f"{key}.json"
                output.write_text(json.dumps(page()))
                files[key] = {"digest": external.suite.digest(output), "seconds": 1.0, "code": 0}
            metadata = {"manifest": "test", "files": files}
            (root / "run.json").write_text(json.dumps(metadata))
            output.write_text("{}")
            with self.assertRaisesRegex(ValueError, "changed output"):
                external.check(root, "test")
            files.pop("trace")
            (root / "run.json").write_text(json.dumps(metadata))
            with self.assertRaisesRegex(ValueError, "incomplete"):
                external.check(root, "test")


class ExternalPairsTests(unittest.TestCase):
    def test_match_identities_ignore_order_and_detect_replaced_cells(self):
        import check_external_table_pairs as pairs
        import check_unseen_tables_thirteenth as cn
        name = next(k for k, s in cn.PAGES.items() if len(s["tables"]) == 2)
        blocks = [perfect(ref) for ref in cn.PAGES[name]["tables"]]
        counts, old = pairs.successes(cn.external, name, page(*blocks))
        self.assertEqual(counts["han_values"], counts["han_targets"])
        self.assertGreater(counts["han_targets"], 0)
        self.assertEqual(pairs.successes(cn.external, name, page(*reversed(blocks)))[1], old)
        r, c, _ = cn.PAGES[name]["tables"][1]["checks"][0]
        blocks[1]["table"]["rows"][r - 1]["cells"][c - 1]["runs"] = []
        _, new = pairs.successes(cn.external, name, page(*blocks))
        self.assertEqual(old["values"] - new["values"], {f"{name}/T2/R{r}C{c}"})

    def test_invalid_page_aborts_comparison(self):
        import check_external_table_pairs as pairs
        with self.assertRaises(ValueError):
            pairs.successes(external, next(iter(external.PAGES)), {})
