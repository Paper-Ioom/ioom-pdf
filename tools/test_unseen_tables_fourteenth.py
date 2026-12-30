from collections import Counter
from pathlib import Path
import unittest

import check_external_scan_tables as external
import check_unseen_tables_thirteenth as previous
import check_scanned_results as papers
import check_unseen_tables_fourteenth as holdout
from check_unseen_table_pairs import scorer
from test_external_scan_tables import page, perfect


def package(source):
    if "/texmf-dist/doc/" in source:
        return source.split("/texmf-dist/doc/", 1)[1].split("/")[1].casefold()
    return Path(source).name.casefold()


class FourteenthTests(unittest.TestCase):
    def test_new_editions_and_packages(self):
        known = set(papers.SOURCES.values())
        packages = set()
        for letter in "ABCDEFGHIJLM":
            for source, digest in scorer(letter).SOURCES.values():
                known.add(digest)
                packages.add(Path(source).parts[0 if letter < "F" else 1].casefold())
        for sample in (*external.PAGES.values(), *previous.PAGES.values()):
            known.update((sample["sha256"], sample.get("mandoc_sha256")))
            packages.add(package(sample["path"]))
        for sample in holdout.PAGES.values():
            key = package(sample["path"])
            self.assertNotIn(key, packages)
            packages.add(key)
            for field in ("sha256", "mandoc_sha256"):
                if field in sample:
                    self.assertNotIn(sample[field], known)
                    known.add(sample[field])

    def test_independent_manifest(self):
        frozen = holdout.rubric()
        self.assertEqual(holdout.suite.rubric(), frozen)
        self.assertEqual(holdout.external.rubric(), frozen)
        self.assertIn(Path(holdout.__file__).name, frozen["digests"])
        self.assertIn(holdout.LABELS.name, frozen["digests"])
        self.assertNotIn("diagonal", previous.rubric()["pages"])
        self.assertNotIn("campus", frozen["pages"])
        self.assertNotIn("record", frozen["pages"])

    def test_labels_and_denominators(self):
        total = Counter()
        for name, sample in holdout.PAGES.items():
            tables = sample["tables"]
            for table in tables:
                self.assertRegex(table["caption"], r"^表 [0-9]")
                x0, y0, x1, y1 = table["box"]
                self.assertTrue(0 <= x0 < x1 and 0 <= y0 < y1)
                positions = {(r, c) for r, c, text in table["checks"] if text}
                self.assertEqual(len(positions), len(table["checks"]))
            result = holdout.score_page(name, page(*(perfect(t) for t in reversed(tables))))
            for key in ("matched", "iou90", "shape", "span"):
                self.assertEqual(result[key], len(tables), name)
            self.assertEqual(result["values"], result["value_targets"], name)
            total.update(result)
        self.assertEqual((total["pages"], total["negative_clear"]), (17, 4))
        self.assertEqual((total["targets"], total["value_targets"]), (15, 262))

    def test_split_field_invalidates_span_and_cell_credit(self):
        wireless = perfect(holdout.PAGES["wireless"]["tables"][1])
        cells = wireless["table"]["rows"][0]["cells"]
        cells[1]["columnSpan"] = 1
        cells.append({"columnSpan": 1, "runs": []})
        result = holdout.score_page("wireless", page(wireless))
        self.assertEqual((result["shape"], result["wrong_spans"], result["values"]), (1, 1, 0))
        for control in ("index", "contents", "margins", "guide"):
            self.assertEqual(holdout.score_page(control, page(wireless))["negative_clear"], 0)

    def test_duplicate_wireless_data_does_not_match_both_tables(self):
        first = perfect(holdout.PAGES["wireless"]["tables"][0])
        result = holdout.score_page("wireless", page(first, first))
        self.assertEqual((result["matched"], result["missed"], result["extra"]), (1, 1, 1))


if __name__ == "__main__":
    unittest.main()
