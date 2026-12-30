"""Checks for the image-only paper benchmark. No PDF or model required."""
import unittest
from xml.etree import ElementTree as ET

from check_scanned_math import structure
from check_scanned_papers import read_page


def export(*labels):
    return {
        "pageCount": 1, "ocrPageCount": 1, "ocrErrors": [],
        "sections": [{"blocks": [{"block": {"equationNumbers": [{"value": n}]}} for n, _ in labels]}],
        "formulas": {"display": [
            {"blockIndex": i, "sectionIndex": 0, "region": {"pageIndex": 0, "bounds": [[100, y - 8], [210, 16]]},
             "formulas": [{"number": n, "latex": "x+y"}]}
            for i, (n, y) in enumerate(labels)
        ]},
    }


class ScannedPaperTests(unittest.TestCase):
    def test_check_math_alphabets_at_each_occurrence(self):
        def tree(s):
            return structure(ET.fromstring(s), keep_variants=True)
        self.assertNotEqual(tree('<math><mi mathvariant="script">T</mi><mi>T</mi></math>'),
                            tree('<math><mi>T</mi><mi mathvariant="script">T</mi></math>'))
        self.assertNotEqual(tree('<mi>E</mi>'), tree('<mi mathvariant="double-struck">E</mi>'))
        self.assertNotEqual(tree('<mi>v</mi>'), tree('<mi mathvariant="normal">v</mi>'))
        self.assertEqual(tree('<mi>max</mi>'), tree('<mi mathvariant="normal">max</mi>'))

    def test_single_noninitial_label_can_retain_the_source(self):
        doc = export(("3", 571))
        doc["formulas"]["display"][0]["formulas"] = []
        errors = []
        self.assertEqual(read_page(doc, "attention-7", errors), {"3": ""})
        self.assertEqual(errors, [])

    def test_unlabelled_display_cannot_replace_a_numbered_one(self):
        answers = {None: (240, "x"), "4": (595, "y")}
        doc = export(("0", 240), ("4", 595))
        doc["sections"][0]["blocks"][0]["block"]["equationNumbers"] = []
        doc["formulas"]["display"][0]["formulas"] = [{"latex": "x"}]
        errors = []
        self.assertEqual(read_page(doc, "kfed-4", errors, answers=answers), {None: "x", "4": "x+y"})
        self.assertEqual(errors, [])
        doc["formulas"]["display"].pop()
        read_page(doc, "kfed-4", errors, answers=answers)
        self.assertTrue(errors)

    def test_extra_unnumbered_displays_are_reported_outside_the_score(self):
        doc = export(("0", 105), ("2", 510))
        doc["sections"][0]["blocks"][0]["block"]["equationNumbers"] = []
        for formulas, status in [([], "source"), ([{"latex": "x+y"}], "transcribed")]:
            doc["formulas"]["display"][0]["formulas"] = formulas
            errors, extra = [], []
            found = read_page(doc, "attention-5", errors, unscored=extra)
            self.assertEqual(found, {"2": "x+y"})
            self.assertEqual(extra, [("attention-5", status)])
            self.assertFalse(errors)

    def test_duplicate_or_misplaced_tags_fail_even_with_one_correct_read(self):
        for extra in [("3", 571), ("2", 571), ("3", 321)]:
            errors = []
            read_page(export(extra, ("3", 571)), "attention-7", errors)
            self.assertTrue(errors)

    def test_mismatched_tag_and_adjacent_swapped_crops_fail(self):
        doc = export(("1", 500), ("2", 616), ("3", 582), ("4", 640))
        doc["formulas"]["display"][0]["formulas"][0]["number"] = "4"
        errors = []
        self.assertEqual(read_page(doc, "adam-3", errors), {"4": "x+y"})
        self.assertTrue(errors)


if __name__ == "__main__":
    unittest.main()
