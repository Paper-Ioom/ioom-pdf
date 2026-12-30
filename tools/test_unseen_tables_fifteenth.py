from collections import Counter
from pathlib import Path
import re
import unittest

import check_external_resolutions as resolutions
import check_external_scan_tables as external
import check_external_table_pairs as pairs
import check_scanned_results as papers
import check_unseen_tables_thirteenth as thirteenth
import check_unseen_tables_fourteenth as fourteenth
import check_unseen_tables_fifteenth as holdout
from check_unseen_table_pairs import scorer
from test_external_scan_tables import page, perfect


def package(path):
    return path.split("/texmf-dist/doc/", 1)[1].split("/")[1].casefold()


class FifteenthTests(unittest.TestCase):
    def test_disjoint_sources_and_packages(self):
        known = set(papers.SOURCES.values())
        packages = set()
        for letter in "ABCDEFGHIJLM":
            for path, digest in scorer(letter).SOURCES.values():
                known.add(digest)
                packages.add(Path(path).parts[0 if letter < "F" else 1].casefold())
        for suite in (external, thirteenth, fourteenth):
            for sample in suite.PAGES.values():
                known.update((sample["sha256"], sample.get("mandoc_sha256")))
                if "/texmf-dist/doc/" in sample["path"]:
                    packages.add(package(sample["path"]))
        for sample in holdout.PAGES.values():
            key = package(sample["path"])
            self.assertNotIn(key, packages)
            self.assertNotIn(sample["sha256"], known)
            self.assertRegex(sample["sha256"], r"^[a-f0-9]{64}$")
            packages.add(key)
            known.add(sample["sha256"])

    def test_independent_manifest(self):
        frozen = holdout.rubric()
        self.assertEqual(holdout.suite.rubric(), frozen)
        self.assertEqual(holdout.external.rubric(), frozen)
        self.assertIn(Path(holdout.__file__).name, frozen["digests"])
        self.assertIn(holdout.LABELS.name, frozen["digests"])
        for suite in (external, thirteenth, fourteenth):
            self.assertNotIn("triplicate", suite.rubric()["pages"])
            self.assertNotIn(holdout.LABELS.name, suite.rubric()["digests"])

    def test_labels_and_denominators(self):
        totals = Counter()
        han = uncaptioned = 0
        for name, sample in holdout.PAGES.items():
            tables = sample["tables"]
            for ref in tables:
                x0, y0, x1, y1 = ref["box"]
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)
                positions = {(r, c) for r, c, text in ref["checks"] if text}
                self.assertEqual(len(positions), len(ref["checks"]))
                han += sum(bool(re.search("[一-鿿]", text)) for _, _, text in ref["checks"])
                uncaptioned += not ref["caption"]
            result = holdout.score_page(name, page(*(perfect(t) for t in reversed(tables))))
            for key in ("matched", "iou90", "shape", "span"):
                self.assertEqual(result[key], len(tables), name)
            self.assertEqual(result["values"], result["value_targets"], name)
            totals.update(result)
        self.assertEqual((totals["pages"], totals["negative_clear"]), (20, 5))
        self.assertEqual((totals["targets"], totals["value_targets"]), (19, 430))
        self.assertEqual((han, uncaptioned), (201, 12))

    def test_duplicate_content_needs_distinct_locations(self):
        first = perfect(holdout.PAGES["triplicate"]["tables"][0])
        result = holdout.score_page("triplicate", page(first, first, first))
        self.assertEqual((result["matched"], result["missed"], result["extra"]), (1, 2, 2))
        self.assertEqual(result["values"], 9)
        for name, sample in holdout.PAGES.items():
            if not sample["tables"]:
                self.assertEqual(holdout.score_page(name, page(first))["negative_clear"], 0)

    def test_exact_han_and_merged_header_gate(self):
        ref = holdout.PAGES["publishing"]["tables"][0]
        block = perfect(ref)
        cells = block["table"]["rows"][0]["cells"]
        cells[2]["runs"][0]["text"] = "商業出版"
        result = holdout.score_page("publishing", page(block))
        self.assertEqual(result["values"], len(ref["checks"]) - 1)
        cells[1]["columnSpan"] = 2
        cells[2]["columnSpan"] = 3
        result = holdout.score_page("publishing", page(block))
        self.assertEqual((result["shape"], result["wrong_spans"], result["values"]), (1, 1, 0))


class HanDiagnosticsTests(unittest.TestCase):
    def measure(self, name, *blocks):
        doc = page(*blocks)
        counts, _ = pairs.successes(holdout.external, name, doc)
        for metric, value in holdout.score_page(name, doc).items():
            self.assertEqual(counts[metric], value, metric)
        return counts

    def test_dpi_isolation_and_full_denominators(self):
        self.assertEqual(pairs.MODULES["P"], holdout.__name__)
        for dpi in (144, 300):
            suite = resolutions.scorer("P", dpi)
            self.assertEqual(suite.rubric()["dpi"], dpi)
            self.assertEqual(holdout.rubric()["dpi"], 216)
            self.assertEqual(suite.PAGES, holdout.PAGES)
            totals = Counter()
            for name in suite.PAGES:
                counts, _ = pairs.successes(suite, name, page())
                totals.update(counts)
            self.assertEqual((totals["missed"], totals["han_targets"]), (19, 201))
            self.assertEqual(totals["han_chars"], 1033)
            self.assertEqual(totals["han_edits"], totals["han_chars"])
            self.assertEqual(totals["non_han_with_han"], 0)

    def test_han_errors_are_per_cell_and_non_han_changes_are_separate(self):
        blocks = [perfect(ref) for ref in holdout.PAGES["triplicate"]["tables"]]
        rows = blocks[0]["table"]["rows"]
        # The combined Han sequence is unchanged, but one cell gains a character
        # and its neighbor loses it. The last header differs only in Latin text.
        for cell, text in zip(rows[0]["cells"], ("甲乙", "", "丙x")):
            cell["runs"][0]["text"] = text
        rows[2]["cells"][0]["runs"][0]["text"] = "one四𠀀"
        counts = self.measure("triplicate", *reversed(blocks))
        self.assertEqual((counts["han_chars"], counts["han_edits"]), (18, 2))
        self.assertEqual((counts["han_targets"], counts["han_values"]), (18, 15))
        self.assertEqual((counts["non_han_with_han"], counts["non_han_insertions"]), (1, 2))
        self.assertEqual(counts["values"], 23)

    def test_missed_cropped_or_misaligned_table_loses_all_reference_han(self):
        ref = holdout.PAGES["publishing"]["tables"][0]
        block = perfect(ref)
        good = self.measure("publishing", block)
        self.assertEqual(good["han_edits"], 0)
        cells = block["table"]["rows"][0]["cells"]
        cells[2]["runs"][0]["text"] = "商業出版"
        self.assertEqual(self.measure("publishing", block)["han_edits"], 1)
        cells[1]["columnSpan"], cells[2]["columnSpan"] = 2, 3
        bad_span = self.measure("publishing", block)
        block["table"]["columnCount"] += 1
        bad_width = self.measure("publishing", block)
        del block["table"]
        crop = self.measure("publishing", block)
        for result in (bad_span, bad_width, crop, self.measure("publishing")):
            self.assertEqual(result["han_chars"], good["han_chars"])
            self.assertEqual(result["han_edits"], good["han_chars"])
            self.assertEqual(result["han_values"], 0)


if __name__ == "__main__":
    unittest.main()
