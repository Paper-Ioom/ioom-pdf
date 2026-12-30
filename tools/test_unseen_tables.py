import json
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from check_unseen_tables import PAGES, SOURCES, digest, rubric, save, score_page, verify
import check_unseen_tables_extra as extra


def page(*blocks):
    return {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": [],
            "sections": [{"blocks": [{"block": block} for block in blocks]}]}


def block(number, rows):
    return {"kind": "table", "text": f"Table {number}. Example",
            "table": {"columnCount": sum(rows[0]), "rows": [
                {"cells": [{"columnSpan": span} for span in widths]} for widths in rows]}}


class UnseenTables(unittest.TestCase):
    def test_supplement_has_distinct_sources_and_its_own_population(self):
        primary = {sha for _, sha in SOURCES.values()}
        secondary = {sha for _, sha in extra.SOURCES.values()}
        self.assertFalse(primary & secondary)
        self.assertEqual(len(secondary), 8)
        self.assertEqual(len(extra.PAGES), 33)
        self.assertEqual(sum(not targets for targets in extra.PAGES.values()), 24)
        refs = [ref for targets in extra.PAGES.values() for ref in targets.values()]
        self.assertEqual((len(refs), sum(ref.score_spans for ref in refs)), (12, 12))

    def test_cli_ocr_errors_dictionary(self):
        clean = score_page("array-5", dict(page(), ocrErrors={}))
        failed = score_page("array-5", dict(page(), ocrErrors={"1": "failed"}))
        self.assertEqual((clean["negative_clear"], clean["errors"]), (1, 0))
        self.assertEqual((failed["negative_clear"], failed["errors"]), (0, 1))

    def test_frozen_population_and_misses(self):
        self.assertEqual(len(SOURCES), 6)
        counts = Counter()
        for stem in PAGES:
            counts.update(score_page(stem, page()))
        self.assertEqual((counts["pages"], counts["targets"], counts["span_targets"],
                          counts["value_targets"], counts["negatives"]), (16, 20, 17, 54, 3))
        self.assertEqual((counts["matched"], counts["span"], counts["values"]), (0, 0, 0))

    def test_errors_do_not_remove_denominators_or_earn_negative_credit(self):
        counts = score_page("siunitx-51", {})
        self.assertEqual((counts["targets"], counts["value_targets"], counts["errors"]), (2, 8, 1))
        counts = score_page("array-5", dict(page(), ocrErrors=["OCR failed"]))
        self.assertEqual((counts["negatives"], counts["negative_clear"], counts["errors"]), (1, 0, 1))
        counts = score_page("array-5", page(block(2, [[1, 1]])))
        self.assertEqual((counts["negative_clear"], counts["extra"]), (0, 1))

    def test_first_match_only_with_caption_on_the_same_page(self):
        sample = block(22, [[1] * 4] * 5)
        other = dict(sample, text="Table 22.1")
        counts = score_page("siunitx-49", page(dict(sample, table=None), sample, other))
        self.assertEqual((counts["predicted"], counts["matched"], counts["extra"],
                          counts["structured"]), (3, 1, 2, 0))
        self.assertEqual(score_page("siunitx-51", page(sample))["extra"], 1)

    def test_wrong_span_prevents_exact_credit(self):
        sample = block(3, [[1, 1, 1], [3], [2, 1], [1, 1, 1]])
        counts = score_page("longtable-6", page(sample))
        self.assertEqual((counts["shape"], counts["span"], counts["targets"]), (1, 1, 4))
        sample["table"]["rows"][2]["cells"].reverse()
        counts = score_page("longtable-6", page(sample))
        self.assertEqual((counts["shape"], counts["span"]), (1, 0))
        uncertain = block(2, [[1] * 6] * 11)
        counts = score_page("array-11", page(uncertain))
        self.assertEqual((counts["shape"], counts["span"], counts["span_targets"]), (1, 0, 0))

    def test_exact_precision_and_numeric_gate(self):
        sample = block(1, [[1, 1]] * 43)
        rows = sample["table"]["rows"]
        rows[1]["cells"][0]["runs"] = [{"text": "2."}, {"text": "21"}]
        rows[2]["cells"][1]["runs"] = [{"text": "3.2"}]
        counts = score_page("biblatex-8", page(sample))
        self.assertEqual((counts["values"], counts["value_targets"]), (1, 30))
        rows[-1]["cells"].pop()
        self.assertEqual(score_page("biblatex-8", page(sample))["values"], 0)

    def test_manifest_integrity_and_no_overwrite(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            inputs = root / "inputs"
            inputs.mkdir()
            hashes = {}
            for stem in PAGES:
                sample = inputs / f"{stem}.pdf"
                sample.write_bytes(stem.encode())
                hashes[stem] = digest(sample)
            manifest = root / "manifest.json"
            save(manifest, {"rubric": rubric(), "inputs": hashes})
            self.assertEqual(verify(root), digest(manifest))
            with self.assertRaises(FileExistsError):
                save(manifest, {})
            sample.write_bytes(b"modified")
            with self.assertRaisesRegex(ValueError, "changed page input"):
                verify(root)
            content = json.loads(manifest.read_text())
            content["rubric"]["dpi"] = 100
            manifest.write_text(json.dumps(content))
            with self.assertRaisesRegex(ValueError, "changed after freeze"):
                verify(root)


if __name__ == "__main__":
    unittest.main()
