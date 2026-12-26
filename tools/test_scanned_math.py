"""Regression checks on paired exports, independent of the OCR model and KaTeX."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from check_scanned_math import check


class PairedScanTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.before, self.after = [Path(directory.name) / name for name in ("before", "after")]
        self.before.mkdir()
        self.after.mkdir()

    @staticmethod
    def export(directory, values, tags=("1", "2")):
        blocks = [{"block": {"equationNumbers": [{"value": tag}]}} for tag in tags]
        displays = [
            {"sectionIndex": 0, "blockIndex": i, "region": {"pageIndex": 0},
             "formulas": [{"number": tag, "latex": value}] if value else []}
            for i, (tag, value) in enumerate(zip(tags, values, strict=True))
        ]
        article = {"sections": [{"blocks": blocks}], "formulas": {"display": displays},
                   "ocrPageCount": 1, "ocrErrors": []}
        (directory / "test150.json").write_text(json.dumps(article))

    def compare(self):
        output = StringIO()
        with patch("check_scanned_math.render", return_value={"a": "a", "{a}": "a", "b": "b", "c": "c"}):
            with redirect_stdout(output):
                check(self.after, None, {"test": ["a", "b"]}, resolutions=(150,),
                      max_source=1, baseline=self.before)
        return output.getvalue()

    def test_matching_is_structural_and_counts_newly_correct_results(self):
        self.export(self.before, ("{a}", "c"))
        self.export(self.after, ("a", "b"))
        self.assertIn("retained 1  gained 1  lost 0", self.compare())

    def test_unchanged_total_does_not_hide_a_new_preview(self):
        self.export(self.before, ("a", ""))
        self.export(self.after, ("", "b"))
        with self.assertRaisesRegex(SystemExit, "was correct in the baseline"):
            self.compare()

    def test_duplicate_labels_cannot_silently_overwrite_a_baseline(self):
        self.export(self.before, ("c", "a"), ("1", "1"))
        self.export(self.after, ("a", "b"))
        with self.assertRaisesRegex(SystemExit, "repeated tags"):
            self.compare()


if __name__ == "__main__":
    unittest.main()
