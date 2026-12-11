import unittest
from collections import Counter
from dataclasses import replace
from unittest.mock import Mock

import numpy as np

from formula_ocr import (Glyph, Page, complete_pdf_formula, detached_scripts, inline_latex,
                         operator_limits, recognize_rows, stacked_fractions, vector_fractions)


def glyph(char, x, baseline, size=10, font="CMMI10"):
    return Glyph(char, font, size, x, baseline, (x, baseline - size * .55, x + size * .53, baseline))


class PageRegionTests(unittest.TestCase):
    def test_region_lookup_keeps_source_order_separators_and_math_margin(self):
        base = Glyph("x", "CMR10", 10, 13, 22, (13, 15, 17, 22))
        script = Glyph("2", "CMMI10", 6, 15, 8, (15, 4, 18, 8))
        prose = Glyph("a", "Helvetica", 6, 16, 8, (16, 4, 19, 8))
        limit = Glyph("P", "CMEX10", 10, 20, 18, (20, 10, 26, 18))
        distant = glyph("z", 70, 15)
        page = Page.__new__(Page)
        page.read_glyphs = lambda: iter([None, base, None, None, script, prose, distant, limit, None])
        self.assertEqual(page.within((12, 10, 7, 15)), [base, None])
        self.assertEqual(page.within((12, 10, 7, 15), scripts=True), [base, None, script, limit, None])
        self.assertEqual(page.within((30, 10, 7, 15), scripts=True), [])


class InlineFormulaTests(unittest.TestCase):
    def test_nested_scripts_follow_the_base(self):
        group = [glyph("x", 0, 10), glyph("k", 5, 6, 7),
                 glyph("t", 5, 12, 7), glyph("0", 9, 14, 5)]
        self.assertEqual(inline_latex(group), r"x^{k}_{t_{0}}")
        sum_limits = [glyph("P", 0, 3, font="CMEX10"), glyph("i", 9, 13, 7),
                      glyph("\u0338", 12, 13, 7), glyph("=", 12, 13, 7),
                      glyph("j", 16, 13, 7), glyph("x", 22, 10)]
        self.assertEqual(inline_latex(sum_limits), r"\sum _{i\ne j}x")

    def test_fraction_requires_a_horizontal_rule(self):
        group = [glyph("x", 0, 10), glyph("1", 7, 6, 7), glyph("y", 7, 14, 7)]
        area = (0, 0, 17, 17)
        pixels = np.full((58, 58), 255, dtype=np.uint8)
        self.assertEqual(inline_latex(stacked_fractions(group, pixels, area, 10, 10, inline_latex)),
                         r"x^{1}_{y}")
        pixels[30, 23:38] = 0
        self.assertEqual(inline_latex(stacked_fractions(group, pixels, area, 10, 10, inline_latex)),
                         r"x\frac{1}{y}")

    def test_detached_fragment_requires_the_same_missing_glyph(self):
        alignment = {i: i + 1 for i in range(5)}
        offsets = [0, 2, 3, 4, 5, 6]
        self.assertEqual(detached_scripts("there", "kthere", alignment, Counter("k"), offsets, "k there"),
                         [(0, 2)])
        self.assertEqual(detached_scripts("there", "kthere", alignment, Counter("j"), offsets, "k there"),
                         [])
        self.assertEqual(detached_scripts("ab", "a\u0304b", {0: 0, 1: 2}, Counter("\u0304"), [0, 2, 4], "a ¯ b"),
                         [(2, 4)])


class DisplayFormulaTests(unittest.TestCase):
    def test_mapped_short_formula_needs_no_preview_or_model(self):
        row = [glyph("x", 0, 10), glyph("=", 6, 10), glyph("1", 13, 10)]
        region = (0, 0, 20, 14)
        page = Mock()
        recognizer = Mock(return_value="x=1")
        self.assertTrue(complete_pdf_formula(row))
        self.assertEqual(recognize_rows(page, region, [], [row], recognizer, Counter(), complete=True), "x=1")
        page.image.assert_not_called()
        recognizer.assert_not_called()

        row[-1] = replace(row[-1], mapped=False)
        self.assertFalse(complete_pdf_formula(row))
        self.assertEqual(recognize_rows(page, region, [], [row], recognizer, Counter()), "x=1")
        page.image.assert_called_once_with(region, [])
        recognizer.assert_called_once_with(page.image.return_value)

    def test_equation_with_no_text_can_use_the_image_recognizer(self):
        page = Mock()
        recognizer = Mock(return_value="x+1=2")
        region = (0, 0, 30, 10)
        stats = Counter()
        self.assertEqual(recognize_rows(page, region, [], [], recognizer, stats), "x+1=2")
        self.assertEqual(stats["display_image"], 1)
        page.image.assert_called_once_with(region, [])
        recognizer.assert_called_once_with(page.image.return_value)

    def test_nested_vector_rules_separate_fraction_levels(self):
        symbols = [glyph("a", 4, 5.2, 7), glyph("b", 4, 14.5, 7), glyph("c", 3, 28.7)]
        atoms, count = vector_fractions(symbols, [(0, 11, 19.5), (2, 9, 8)], 10)
        self.assertEqual(count, 2)
        self.assertEqual(inline_latex(atoms), r"\frac{\frac{a}{b}}{c}")

    def test_limits_join_the_sum_even_when_its_glyphs_are_interleaved(self):
        operator = Glyph("X", "CMEX10", 10, 11, 10, (11, 10, 23, 24))
        symbols = [glyph("T", 10, 7, 7), operator, glyph("−", 15, 7, 7), glyph("1", 20, 7, 7),
                   glyph("x", 26, 19.5), glyph("t", 11, 31, 7), glyph("=", 16, 31, 7), glyph("0", 21, 31, 7)]
        self.assertEqual(inline_latex(operator_limits(symbols)), r"\sum^{T-1}_{t=0}x")


if __name__ == "__main__":
    unittest.main()
