import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import check_unseen_table_pairs as pairs


def table_page(first_row):
    rows = [{"cells": [{"columnSpan": 1, "runs": [{"text": v}]} for v in values]}
            for values in [["A", "B", "C", "D"], first_row] + [["X"] * 4] * 3]
    block = {"kind": "table", "text": "Table 22: Readings", "table": {"columnCount": 4, "rows": rows}}
    return {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": {}, "sections": [{"blocks": [{"block": block}]}]}


class PairAuditTests(unittest.TestCase):
    def test_offsetting_changes_are_visible(self):
        suite = pairs.scorer("A")
        docs = [table_page(["2.3456", "", "", ""]), table_page(["", "2.3456", "", ""])]
        (a, x), (b, y) = [pairs.successes(suite, "siunitx-49", d, "A") for d in docs]
        self.assertEqual(a["values"], b["values"])
        self.assertEqual(x["values"] - y["values"], {"siunitx-49/T22/R2C1"})
        self.assertEqual(y["values"] - x["values"], {"siunitx-49/T22/R2C2"})

    def test_first_duplicate_and_unreadable_scan(self):
        suite = pairs.scorer("A")
        doc = table_page(["2.3456"] * 4)
        doc["sections"][0]["blocks"] *= 2
        counts, success = pairs.successes(suite, "siunitx-49", doc, "A")
        self.assertEqual(counts["extra"], 1)
        self.assertEqual(len(success["values"]), 4)
        doc["ocrErrors"] = {"1": "unreadable"}
        counts, success = pairs.successes(suite, "siunitx-49", doc, "A")
        self.assertEqual(counts["errors"], 1)
        self.assertFalse(any(success.values()))

    def test_run_manifest_and_file_integrity(self):
        suite = pairs.scorer("A")
        stem = "siunitx-49"
        suite.PAGES = {stem: suite.PAGES[stem]}
        suite.verify = lambda _: "frozen"
        with TemporaryDirectory() as tmp, patch.object(pairs, "scorer", return_value=suite):
            runs = [Path(tmp) / s for s in ("before", "after")]
            for path in runs:
                path.mkdir()
                out = path / (stem + ".json")
                out.write_text(json.dumps(table_page(["2.3456"] * 4)))
                record = {"binary": path.name, "manifest": "frozen",
                          "files": {stem: {"code": 0, "digest": suite.digest(out)}}}
                (path / "run.json").write_text(json.dumps(record))
            self.assertFalse(any(pairs.audit("A", *runs)["losses"].values()))
            out.write_text("{}")
            with self.assertRaisesRegex(ValueError, "changed output"):
                pairs.audit("A", *runs)
            record["manifest"] = "other"
            (runs[1] / "run.json").write_text(json.dumps(record))
            with self.assertRaisesRegex(ValueError, "changed manifest"):
                pairs.audit("A", *runs)

    def test_a_and_b_are_isolated(self):
        a, b = pairs.scorer("A"), pairs.scorer("B")
        self.assertIn("siunitx-49", a.PAGES)
        self.assertNotIn("siunitx-49", b.PAGES)
        self.assertTrue(a.VALUES)
        self.assertFalse(b.VALUES)

    def test_overlap_uses_edges_and_swift_sizes(self):
        box = [10, 20, 110, 60]
        self.assertEqual(pairs.overlap(box, [[10, 20], [100, 40]]), 1)
        self.assertEqual(pairs.overlap(box, [[10, 20], [50, 40]]), 0.5)
        self.assertEqual(pairs.overlap(box, [[10, 60], [100, 40]]), 0)
        self.assertEqual(pairs.overlap(box, None), 0)
        with self.assertRaises(ValueError):
            pairs.overlap([10, 20, 0, 60], None)

    def test_missing_and_duplicate_regions_cannot_boost_iou(self):
        suite = pairs.scorer("A")
        ref = {"22": [10, 20, 110, 60]}
        doc = table_page([""] * 4)
        blocks = doc["sections"][0]["blocks"]
        for box in ([[40, 110], [50, 50]], [[10, 20], [100, 40]]):
            if "bounds" in blocks[0]["block"]:
                blocks.append({"block": dict(blocks[0]["block"], bounds=box)})
            else:
                blocks[0]["block"]["bounds"] = box
        for article in (doc, {}, dict(doc, ocrErrors={"1": "error"})):
            self.assertEqual(pairs.regions(suite, "A", "siunitx-49", article, ref), {"siunitx-49/T22": 0})

    def test_incorrect_structure_is_not_a_successful_recovery(self):
        suite = pairs.scorer("J")
        stem, key = "extract-28", "extract-28/T1"
        refs = suite.PAGES[stem]
        marks = {k: set() for k in pairs.METRICS}
        for name, previous in (("matched", "missing"), ("structured", "crop_only"),
                               ("shape", "wrong_shape"), ("span", "wrong_spans")):
            self.assertEqual(pairs.stages(stem, refs, marks, {key: 0.9})[key], previous)
            marks[name].add(key)
        self.assertEqual(pairs.stages(stem, refs, marks, {key: 0.5})[key], "correct_structure")
        self.assertEqual(pairs.stages(stem, refs, marks, {key: 0.49})[key], "wrong_region")

    def test_unscored_spans_are_never_counted_as_correct(self):
        refs = pairs.scorer("I").PAGES["define-3"]
        marks = {k: {"define-3/T1"} for k in pairs.METRICS}
        self.assertEqual(pairs.stages("define-3", refs, marks, {}), {"define-3/T1": "shape_only"})

    def test_all_region_labels_have_their_own_valid_box(self):
        for letter, suffix in (("G", "seventh"), ("H", "eighth"), ("I", "ninth"), ("J", "tenth"), ("L", "eleventh"), ("M", "twelfth")):
            suite = pairs.scorer(letter)
            path = Path(__file__).with_name(f"unseen_{suffix}_bounds.json")
            refs = json.loads(path.read_bytes())
            self.assertEqual({stem: set(labels) for stem, labels in refs.items()},
                             {stem: set(map(str, labels)) for stem, labels in suite.PAGES.items() if labels})
            for labels in refs.values():
                for edges in labels.values():
                    self.assertEqual(pairs.overlap(edges, None), 0)
