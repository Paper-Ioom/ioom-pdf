from collections import Counter
from pathlib import Path
import unittest

import check_external_resolutions as resolutions
import check_external_scan_tables as external
import check_external_table_pairs as pairs
import check_scanned_results as papers
import check_unseen_tables_thirteenth as thirteenth
import check_unseen_tables_fourteenth as fourteenth
import check_unseen_tables_fifteenth as fifteenth
import check_unseen_tables_sixteenth as holdout
from check_unseen_table_pairs import scorer
from test_external_scan_tables import page, perfect


def package(path):
    if "/texmf-dist/doc/" not in path:
        return Path(path).name.casefold()
    return path.split("/texmf-dist/doc/", 1)[1].split("/")[1].casefold()


class SixteenthTests(unittest.TestCase):
    def test_disjoint_sources_and_packages(self):
        known = set(papers.SOURCES.values())
        packages = set()
        for letter in "ABCDEFGHIJLM":
            for path, digest in scorer(letter).SOURCES.values():
                known.add(digest)
                packages.add(Path(path).parts[0 if letter < "F" else 1].casefold())
        for suite in (external, thirteenth, fourteenth, fifteenth):
            for sample in suite.PAGES.values():
                known.update((sample["sha256"], sample.get("mandoc_sha256")))
                packages.add(package(sample["path"]))
        for sample in holdout.PAGES.values():
            key = package(sample["path"])
            self.assertNotIn(key, packages)
            packages.add(key)
            for field in ("sha256", "mandoc_sha256"):
                if field in sample:
                    self.assertNotIn(sample[field], known)
                    self.assertRegex(sample[field], r"^[a-f0-9]{64}$")
                    known.add(sample[field])

    def test_independent_manifest(self):
        frozen = holdout.rubric()
        self.assertEqual(holdout.suite.rubric(), frozen)
        self.assertEqual(holdout.external.rubric(), frozen)
        self.assertIn(Path(holdout.__file__).name, frozen["digests"])
        self.assertIn(holdout.LABELS.name, frozen["digests"])
        for suite in (external, thirteenth, fourteenth, fifteenth):
            self.assertNotIn("watermarks", suite.rubric()["pages"])
            self.assertNotIn(holdout.LABELS.name, suite.rubric()["digests"])

    def test_controls_dpi_and_reference_cells(self):
        self.assertEqual(pairs.MODULES["Q"], holdout.__name__)
        low = resolutions.scorer("Q", 144)
        self.assertEqual(low.PAGES, holdout.PAGES)
        self.assertEqual((low.rubric()["dpi"], holdout.rubric()["dpi"]), (144, 216))
        total = Counter()
        for name, sample in holdout.PAGES.items():
            refs = sample["tables"]
            for ref in refs:
                x, y, right, bottom = ref["box"]
                self.assertTrue(0 <= x < right and 0 <= y < bottom)
                positions = {(r, c) for r, c, text in ref["checks"] if text}
                self.assertEqual(len(positions), len(ref["checks"]))
            doc = page(*(perfect(ref) for ref in reversed(refs)))
            result, _ = pairs.successes(holdout.external, name, doc)
            for key in ("matched", "iou90", "shape", "span"):
                self.assertEqual(result[key], len(refs), name)
            self.assertEqual(result["values"], result["value_targets"], name)
            total.update(result)
        self.assertEqual((total["pages"], total["negative_clear"]), (9, 3))
        self.assertEqual((total["targets"], total["value_targets"]), (9, 118))
        self.assertEqual((total["han_targets"], total["han_chars"]), (18, 85))

    def test_duplicate_location_and_failed_span(self):
        ref = holdout.PAGES["choices"]["tables"][0]
        result = holdout.score_page("choices", page(perfect(ref), perfect(ref)))
        self.assertEqual((result["matched"], result["missed"], result["extra"]), (1, 3, 1))
        block = perfect(holdout.PAGES["watermarks"]["tables"][0])
        block["table"]["rows"][0]["cells"] = [{"columnSpan": 1, "runs": []} for _ in range(3)]
        score, _ = pairs.successes(holdout.external, "watermarks", page(block))
        self.assertEqual((score["wrong_spans"], score["values"], score["han_edits"]), (1, 0, 4))


if __name__ == "__main__":
    unittest.main()
