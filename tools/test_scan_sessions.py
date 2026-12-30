import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest

from check_scan_sessions import GROUPS, check


class SessionComparisonTests(unittest.TestCase):
    def test_workload_has_distinct_pages(self):
        pages = [number for group in GROUPS.values() for number in group]
        self.assertEqual(len(pages), 48)
        self.assertEqual(len(set(pages)), len(pages))

    def test_requires_complete_and_identical_recognition(self):
        with tempfile.TemporaryDirectory() as root, contextlib.redirect_stdout(io.StringIO()):
            folders = [Path(root) / name for name in ["serial", "concurrent"]]
            for folder in folders:
                folder.mkdir()
                for name, pages in GROUPS.items():
                    doc = {"pageCount": len(pages), "ocrPageCount": len(pages), "ocrErrors": {}}
                    (folder / f"{name}.json").write_text(json.dumps(doc))
            check(folders[0], folders[1:])
            sample = "dense.json"
            (folders[1] / sample).write_text("{}")
            with self.assertRaisesRegex(ValueError, "JSON differs"):
                check(folders[0], folders[1:])
            for folder in folders:
                partial = {"pageCount": 6, "ocrPageCount": 5, "ocrErrors": {}}
                (folder / sample).write_text(json.dumps(partial))
            with self.assertRaisesRegex(ValueError, "incomplete OCR"):
                check(folders[0], folders[1:])
