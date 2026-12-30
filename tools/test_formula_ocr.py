import unittest
from collections import Counter
from dataclasses import replace
from unittest.mock import Mock, patch

import numpy as np
import pypdfium2 as pdfium
import pypdfium2.raw as pdf
from PIL import Image

from formula_ocr import (Glyph, ImageRecognizer, Page, binomial_atoms, complete_pdf_formula, consume_overlines, consume_radical_rules,
                         detached_scripts, display_atoms, display_for, enclosed_arrays, join_extensible_delimiters, valid_latex,
                         inline_for, inline_latex, inline_spans, join_extensible_bars, leading_italic, operator_limits,
                         ItalicMatch, classify_italic, italic_profiles, italic_scores, replace_leading_italic,
                         matches_grid, nested_fraction_count, plausible_scan, recognize_rows, render_inline,
                         scan_grid, short_initial_stroke, stacked_fractions, tex_encoding, vector_fractions)


def glyph(char, x, baseline, size=10, font="CMMI10"):
    return Glyph(char, font, size, x, baseline, (x, baseline - size * .55, x + size * .53, baseline))


class ScanTests(unittest.TestCase):
    def test_only_confident_consensus_can_skip_the_third_scale(self):
        image = Image.new("L", (96, 24), 0)
        model = ImageRecognizer(None, 1)
        high = ("x=y", .002)
        disputed = ("x=y_{i}", .004)
        for votes, expected in [([high, high, high], 2), ([high, disputed, high], 3),
                                ([("x=y", .011), high, disputed], 3), ([high, ("x=y", .012), disputed], 3),
                                ([(None, float("inf")), high, high], 3)]:
            model._decode = Mock(side_effect=votes)
            list(model.scan_candidates(image, 24))
            self.assertEqual(model._decode.call_count, expected, votes)
        model._decode = Mock(return_value=high)
        self.assertEqual(len(list(model.scan_candidates(image, 24, (19, 22, 16)))), 3)

    def test_agreeing_first_letter_recheck_needs_no_second_vote(self):
        model = ImageRecognizer(None, 1)
        model._decode = Mock(side_effect=[(r"x=\nu_{j}", .002)] * 3)
        self.assertEqual(model.scanned(Image.new("L", (96, 24), 0), 24), r"x=\nu_{j}")
        self.assertEqual(model._decode.call_count, 3)

    def test_repeating_scan_stops_before_the_token_cap(self):
        model = ImageRecognizer(None, 1)
        model.encoder = Mock()
        model.encoder.run.return_value = [np.zeros((1, 1))]
        model.decoder = Mock()
        model.decoder.run.return_value = [np.array([[[0., 20., 0.]]])]
        model.tokenizer = Mock()
        model.tokenizer.decode.return_value = "x=abcdefghi+z" * 2
        self.assertEqual(model._decode(np.zeros((1, 1, 24, 192)), score=True), (None, float("inf")))
        self.assertEqual(model.decoder.run.call_count, 32)

    def test_repeated_latin_greek_conflict_keeps_the_source(self):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (96, 24), 0)
        greek = [(r"x=\nu_{j}", .003)]
        latin = [(r"x=v_{j}", .004)]
        model.scan_candidates = Mock(side_effect=[greek * 3, latin * 2, latin * 3, greek * 2,
                                                  greek * 3, greek * 2])
        self.assertIsNone(model.scanned(image, 30))
        self.assertIsNone(model.scanned(image, 30))
        self.assertEqual(model.scanned(image, 30), r"x=\nu_{j}")

    def test_letter_check_requires_an_unambiguous_position(self):
        self.assertEqual(leading_italic(r"X={\frac{\nu_{1}}{a}}"), r"\nu")
        self.assertEqual(leading_italic(r"Y=v^2"), "v")
        for value in [r"x=a+v_j", r"x=\nu_j=z", r"x=velocity", r"x=\nuclide_i", r"x=\vec{v}_i"]:
            self.assertIsNone(leading_italic(value))

    def test_italic_profiles_allow_registration_error_and_reject_unrelated_ink(self):
        for templates in italic_profiles():
            for letter, profile in zip(("v", r"\nu") * (len(templates) // 2), templates, strict=True):
                pixels = np.full((30, 30), 255, dtype=np.uint8)
                pixels[5:23, 7:7 + profile.shape[1]] = np.round(255 - 220 * profile / profile.max())
                scores = italic_scores(Image.fromarray(pixels), 6, 6, 21, templates)
                self.assertEqual(classify_italic(scores), ItalicMatch(letter, strong=True))
            for color in (0, 255):
                scores = italic_scores(Image.new("L", (30, 30), color), 6, 6, 21, templates)
                self.assertIsNone(classify_italic(scores))

    def test_weak_typeface_fit_does_not_veto_a_decode(self):
        self.assertIsNone(classify_italic(np.array([.88, .87])))
        self.assertEqual(classify_italic(np.array([.97, .975])), ItalicMatch(None))
        self.assertEqual(classify_italic(np.array([.96, .98])), ItalicMatch(r"\nu"))
        self.assertEqual(classify_italic(np.array([.98, .95])), ItalicMatch("v", strong=True))

    @patch("formula_ocr.leading_italic_shape")
    def test_case_changes_require_a_strong_lowercase_match_at_the_same_position(self, shape):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (96, 24), 0)
        original = r"V_{i}=V_{i-1}+t"
        model._decode = Mock(return_value=(original, .001))
        shape.return_value = None  # The full-height stroke is consistent with a capital.
        self.assertEqual(model.scanned(image, 30), original)
        for match in [ItalicMatch(None), ItalicMatch("v")]:
            shape.return_value = match
            self.assertIsNone(model.scanned(image, 30))
        shape.return_value = ItalicMatch(r"\nu", strong=True)
        self.assertEqual(model.scanned(image, 30), r"V_{i}=\nu_{i-1}+t")
        shape.return_value = ItalicMatch("v", strong=True)
        self.assertEqual(model.scanned(image, 30), r"V_{i}=v_{i-1}+t")
        self.assertEqual(replace_leading_italic(r"V={\frac{V_j}{V_k}}", "v"), r"V={\frac{v_j}{V_k}}")
        shape.reset_mock()
        for other in [r"x=V_{i}+v_j", r"x=V_{i}+\nu_j", r"V_i=x_j", r"x=\Vec{V}_i"]:
            model._decode = Mock(return_value=(other, .001))
            self.assertEqual(model.scanned(image, 30), other)
        shape.assert_not_called()

    def test_stroke_height_excludes_scripts_and_rejects_partial_caps(self):
        ink = np.zeros((36, 40), dtype=bool)
        self.assertFalse(short_initial_stroke(ink, 20))
        ink[10:25, 6:9] = True
        ink[22:34, 19:24] = True  # trailing subscript
        self.assertTrue(short_initial_stroke(ink, 20))
        ink[:4, 6] = True         # detached mark
        self.assertFalse(short_initial_stroke(ink, 20))
        ink[:12, 6] = True        # one full-height stroke
        self.assertFalse(short_initial_stroke(ink, 20))

    @patch("formula_ocr.leading_italic_shape", return_value=ItalicMatch(r"\nu", strong=True))
    def test_conflicting_low_loss_tail_requires_an_independent_vote(self, _shape):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (96, 24), 0)
        t, ell = r"a=\nu_i+t", r"a=\nu_i+l"
        choices = [(t, .008), (ell, .010), (ell, .019)]
        model._decode = Mock(side_effect=choices + [(t, .003), (t, .004)])
        self.assertIsNone(model.scanned(image, 30))
        self.assertEqual(model._decode.call_count, 5)
        model._decode = Mock(side_effect=choices + [(ell, .003)])
        self.assertEqual(model.scanned(image, 30), ell)
        self.assertEqual(model._decode.call_count, 4)
        # When the first pass already hit the image-size limit, there
        # is no independent larger view to count as a second vote.
        model._decode = Mock(return_value=(t, .012))
        self.assertIsNone(model.scanned(Image.new("L", (1400, 24), 0), 30))
        model._decode.assert_called_once()

    @patch("formula_ocr.leading_italic_shape", return_value=ItalicMatch("v", strong=True))
    def test_nested_script_confirmation_uses_intermediate_sizes(self, _shape):
        model = ImageRecognizer(None, 1)
        model.tensor = lambda image, factor: round(factor * 30)
        expected = r"X_{a_i^k}=v_j"
        intact = r"X_{a_i^k}=\nu_j"
        other = r"X_{\alpha_i^k}=\nu_j"
        reads = {16: (other, .004), 19: (intact, .017), 21: (intact, .015),
                 18: (other, .008), 20: (intact, .002), 22: (r"X_{a_i}=\nu_j", .013)}
        model._decode = Mock(side_effect=lambda target, **kwargs: reads[target])
        self.assertEqual(model.scanned(Image.new("L", (230, 45), 0), 30), expected)
        self.assertEqual([call.args[0] for call in model._decode.call_args_list], [16, 19, 21, 18, 20])

    def test_full_height_capital_is_preserved_during_a_tiebreak(self):
        model = ImageRecognizer(None, 1)
        a, b = r"a=V_i+x", r"a=V_i+\chi"
        model.scan_candidates = Mock(side_effect=[
            [(b, .011), (a, .008), (b, .028)],
            [(a, .001), (r"a=v_i+z", .0001)],
        ])
        self.assertEqual(model.scanned(Image.new("L", (96, 24), 0), 30), a)

    @patch("formula_ocr.leading_italic_shape", return_value=ItalicMatch("v", strong=True))
    def test_clear_profile_can_rescue_unanimous_wrong_letter_in_numerator(self, _shape):
        model = ImageRecognizer(None, 1)
        model._decode = Mock(return_value=(r"\overline{A}=\frac{\nu_{k}}{1+t^{2}}", .001))
        result = model.scanned(Image.new("L", (96, 24), 0), 30)
        self.assertEqual(result, r"\overline{A}=\frac{v_{k}}{1+t^{2}}")
        self.assertEqual(model._decode.call_count, 2)

    @patch("formula_ocr.leading_italic_shape", return_value=ItalicMatch("v"))
    def test_italic_shape_only_changes_the_disputed_token(self, shape):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (96, 24), 0)
        original = (r"\overline{U}_{a_i^k}=\nu_{j+1}^2", .003)
        other = (r"\overline{U}_{a_i^i}=v_{j+1}^2", .007)
        model.scan_candidates = Mock(side_effect=[[original] * 2, [other]])
        self.assertEqual(model.scanned(image, 30), r"\overline{U}_{a_i^k}=v_{j+1}^2")
        # With a weak match, a letter elsewhere in the formula cannot
        # corroborate the one next to the equals sign.
        model.scan_candidates = Mock(side_effect=[[original] * 2, [(r"U=\frac{v_i}{z}", .003), (r"U=x+v_i", .001)]])
        self.assertIsNone(model.scanned(image, 30))
        shape.return_value = ItalicMatch(None)
        model.scan_candidates = Mock(return_value=[original] * 2)
        self.assertIsNone(model.scanned(image, 30))
        model.scan_candidates.assert_called_once()

    @patch("formula_ocr.leading_italic_shape", return_value=ItalicMatch(r"\nu", strong=True))
    def test_italic_shape_does_not_resolve_disagreement_elsewhere(self, _shape):
        model = ImageRecognizer(None, 1)
        greek = (r"\alpha=\nu_{j}", .003)
        latin = (r"a=\nu_{j}", .011)
        model.scan_candidates = Mock(side_effect=[[greek, latin], [], [latin]])
        self.assertIsNone(model.scanned(Image.new("L", (96, 24), 0), 30))

    def test_scan_dispatch_preserves_number_and_source_on_failure(self):
        page, model = Mock(), Mock()
        page.within.return_value = []
        region = [40, 50, 200, 30]
        item = {"region": {"page": 0, "rect": region}, "scanned": True,
                "numbers": [{"value": "4", "rect": [225, 60, 12, 10]}]}
        stats = Counter()
        model.scanned.side_effect = [None, ValueError("empty"), r"x=\frac{1}{2}"]
        self.assertEqual(display_for(item, [page], model, stats), [])
        self.assertEqual(display_for(item, [page], model, stats), [])
        self.assertEqual(display_for(item, [page], model, stats), [{"number": "4", "latex": r"x=\frac{1}{2}"}])
        page.image.assert_called_with(region, [(225, 60, 237, 70)])
        model.scanned.assert_called_with(page.image.return_value, 34)
        self.assertEqual(stats["display_image"], 1)
        model.assert_not_called()

    def test_two_row_matrix_is_not_a_binomial(self):
        ink = np.zeros((50, 100), dtype=bool)
        ink[21:30, :8] = True
        ink[22:24, 15:28] = ink[27:29, 15:28] = True
        ink[:, 36:39] = ink[:, 97:100] = True
        for y in (5, 32):
            for x in (44, 77):
                ink[y:y+10, x:x+9] = True
        kind, _, rows, columns = scan_grid(ink, 20)
        self.assertEqual((kind, len(rows), len(columns)), ("bmatrix", 2, 2))
        self.assertFalse(matches_grid(r"M=\binom{a}{b}", kind, 2, 2))
        self.assertFalse(matches_grid(r"M=\begin{bmatrix}a&b\\c\end{bmatrix}", kind, 2, 2))
        good = r"M=\begin{bmatrix}a&b\\{c}&d\end{bmatrix}"
        self.assertTrue(matches_grid(good, kind, 2, 2))
        self.assertTrue(valid_latex(good))
        self.assertFalse(valid_latex(good.replace("{c}", "{c")))
        ink[:, 97:100] = False
        self.assertIsNone(scan_grid(ink, 20))

    def test_incomplete_or_repeating_prediction_is_rejected(self):
        for value in (r"x=\left(1", r"x=\begin{array}a&b\end{matrix}", r"a\\b", "x=^2", "x_{}",
                      r"x=\frac{1}{3}x=\frac{1}{3}"):
            self.assertFalse(plausible_scan(value))
        model = ImageRecognizer(None, 1)
        model._decode = Mock(return_value=("x=y", .2))
        self.assertIsNone(model.scanned(Image.new("L", (80, 24), 0), 30))

    def test_nested_bars_require_content_on_both_sides(self):
        ink = np.zeros((80, 105), dtype=bool)
        ink[40, 1:104] = True
        for y, x in ((19, 11), (61, 74)):
            ink[y, x:x+18] = True
            ink[y-12:y-5, x+5:x+12] = ink[y+5:y+12, x+5:x+12] = True
        self.assertEqual(nested_fraction_count(ink, 30), 3)
        ink[66:] = False
        self.assertEqual(nested_fraction_count(ink, 30), 2)


class PageRegionTests(unittest.TestCase):
    def test_stretched_pixel_masks_are_rules_without_loading_bitmaps(self):
        page = Page.__new__(Page)
        page.rotation, page.l, page.t = 0, 0, 100
        page.page = Mock()

        def image(pos, size=(1, 1), color=pdf.FPDF_COLORSPACE_UNKNOWN):
            obj = Mock(level=0, type=pdf.FPDF_PAGEOBJ_IMAGE)
            obj.get_pos.return_value = pos
            obj.get_size.return_value = size
            obj.get_metadata.return_value = Mock(bits_per_pixel=1, colorspace=color)
            return obj

        first = image((0, 80.25, 11, 80.75))
        second = image((2, 91.75, 9, 92.25))
        photo = image((10, 90, 50, 91), (400, 10))
        color = image((10, 90, 50, 91), color=pdf.FPDF_COLORSPACE_DEVICEGRAY)
        vertical = image((10, 65, 10.5, 90))
        objects = [first, photo, second, color, vertical]
        page.page.get_objects.return_value = objects
        self.assertEqual(page.horizontal_rules, [(0, 11, 19.5), (2, 9, 8)])
        symbols = [glyph("a", 4, 5.2, 7), glyph("b", 4, 14.5, 7), glyph("c", 3, 28.7)]
        atoms, count = display_atoms(page, (0, 0, 32, 32), symbols)
        self.assertEqual(count, 2)
        self.assertEqual(inline_latex(atoms), r"\frac{\frac{a}{b}}{c}")
        page.page.get_objects.assert_called_once()
        photo.get_metadata.assert_not_called()
        for obj in objects:
            obj.get_bitmap.assert_not_called()

    def test_scaled_text_matrix_and_subset_font_slots(self):
        page = Page.__new__(Page)
        page.rotation, page.l, page.t = 0, 0, 200
        page.check_mapping = True
        page.math_glyphs = {"CMEX10": {"2": "summationdisplay", "7": ""}}
        page.unmapped_centers = []
        page.page = Mock()
        text = page.page.get_textpage.return_value
        text.count_chars.return_value = 7
        chars = [2, 7, 13, 48, 48, 33, 40]
        faces = [b"ABCDXY+CMEX10", b"CMEX10", b"", b"CMSY7", b"CMR7", b"CMEX10", b"CMEX10"]

        def font(_, i, buf, *args):
            buf.value = faces[i]
            return len(buf.value) + 1

        def bounds(_, i, left, right, bottom, top):
            left.value, right.value = i * 10, i * 10 + (0 if i == 2 else 6)
            bottom.value, top.value = 10, 40 if i >= 5 else 18
            return True

        def matrix(_, i, ptr):
            ptr._obj.c, ptr._obj.d = (6, 8) if i == 0 else (0, 7)
            return True

        with patch("formula_ocr.pdf") as api:
            api.FS_MATRIX = pdf.FS_MATRIX
            api.FPDFText_GetCharBox.side_effect = bounds
            api.FPDFText_GetFontInfo.side_effect = font
            api.FPDFText_GetUnicode.side_effect = lambda _, i: chars[i]
            api.FPDFText_GetFontSize.side_effect = lambda _, i: 1 if i < 5 else 10
            api.FPDFText_GetMatrix.side_effect = matrix
            api.FPDFText_HasUnicodeMapError.return_value = True
            api.FPDFText_GetCharOrigin.return_value = True
            values = list(page.read_glyphs())
        self.assertEqual([g.char if g else None for g in values], ["∑", None, None, "′", "0", ")", "{"])
        self.assertEqual([g.size for g in values if g], [10, 7, 7, 10, 10])
        self.assertEqual(page.unmapped_centers, [(13, 186)])

    def test_numbered_fraction_steps_keep_unnumbered_rows_and_tags(self):
        page = Mock()
        page.horizontal_rules = []
        page.has_unmapped_glyphs.return_value = False
        item = {"region": {"page": 0, "rect": [0, 0, 120, 85]}, "numbers": []}
        raw = [glyph(c, i * 6, 10) for i, c in enumerate("R(x)")]
        for n, y in enumerate((30, 50), 1):
            item["numbers"].append({"value": str(n), "rect": [90, y - 8, 18, 10]})
            raw += [glyph("=", 25, y), replace(glyph("F", 34, y), latex=rf"\frac{{{n}}}{{x}}")]
            raw += [glyph(c, 90 + i * 6, y) for i, c in enumerate(f"({n})")]
        raw += [glyph(c, 25 + i * 6, 70) for i, c in enumerate("+ab")]
        page.within.return_value = raw
        result = display_for(item, [page], lambda _: None, Counter())
        self.assertEqual(result, [
            {"number": "1", "latex": r"\begin{gathered}R(x) \\ =\frac{1}{x}\end{gathered}"},
            {"number": "2", "latex": r"\begin{gathered}=\frac{2}{x} \\ +ab\end{gathered}"},
        ])
        # Two tags tied to the same row must leave the source intact.
        page.within.return_value = [replace(g, base=30) if g.base == 50 else g for g in raw]
        item["numbers"][1]["rect"][1] = 22
        self.assertEqual(display_for(item, [page], lambda _: None, Counter()), [])

    def test_unresolved_symbols_preserve_the_pdf_fallback(self):
        page, recognizer = Mock(), Mock()
        item = {"region": {"page": 0, "rect": [0, 0, 30, 20]}, "numbers": []}
        for symbol in (glyph("\uf8eb", 8, 10, font="txex"), glyph(",", 8, 10, font="txsyc")):
            page.within.return_value = [glyph("j", 0, 10), symbol, glyph("i", 16, 10)]
            self.assertEqual(display_for(item, [page], recognizer, Counter()), [])
        recognizer.assert_not_called()
        self.assertFalse(valid_latex("x=\uf8eb"))
        self.assertTrue(valid_latex("x=(a,b)"))

    def test_nested_form_rules_keep_their_page_coordinates(self):
        page = Page.__new__(Page)
        page.rotation, page.l, page.t = 0, 0, 200
        outer = Mock(level=0, type=pdf.FPDF_PAGEOBJ_FORM)
        outer.get_matrix.return_value = pdfium.PdfMatrix(2, 0, 0, 2, 10, 5)
        inner = Mock(level=1, type=pdf.FPDF_PAGEOBJ_FORM)
        inner.get_matrix.return_value = pdfium.PdfMatrix(1, 0, 0, 1, 3, 7)
        path = Mock(level=2, type=pdf.FPDF_PAGEOBJ_PATH)
        path.get_pos.return_value = (4, 8, 12, 8)
        sibling = Mock(level=0, type=pdf.FPDF_PAGEOBJ_PATH)
        sibling.get_pos.return_value = (4, 8, 12, 8)
        page.page = Mock()
        page.page.get_objects.return_value = [outer, inner, path, sibling]
        with patch.object(pdf, "FPDFPath_CountSegments", return_value=2):
            self.assertEqual(page.horizontal_rules, [(24, 40, 165), (4, 12, 192)])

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
    def test_factorial_stays_inside_the_formula_but_sentence_punctuation_does_not(self):
        values = [glyph(c, i * 6, 20, font="CMMI10" if c == "n" else "CMR10")
                  for i, c in enumerate("(n-1)!.")]
        _, spans = inline_spans(values)
        self.assertEqual(inline_latex(spans[0][2]), "(n-1)!")
        self.assertEqual(spans[0][:2], (0, 6))
        self.assertFalse(glyph("\\", 0, 10, font="Helvetica").math)

    def test_script_crossing_the_main_baseline_stays_with_its_parent(self):
        row = [glyph("w", 0, 20), glyph("D", 6, 22, 7), glyph("s", 10, 19.5, 5),
               glyph("i", 10, 24, 5), glyph("+", 14, 20), glyph("z", 19, 20)]
        self.assertEqual(inline_latex(row), r"w_{D^{s}_{i}}+z")

    def test_tall_radical_groups_fraction_without_neighbor(self):
        root = Glyph("√", "CMEX10", 10, 0, 1, (0, 1, 8, 23))
        row = [root, glyph("x", 11, 10), glyph("y", 11, 22), glyph("+", 22, 16), glyph("a", 30, 16)]
        rules = [(8, 19, 1), (10, 17, 13)]
        self.assertEqual(inline_latex(consume_radical_rules(row, rules)), r"\sqrt{\frac{x}{y}}+a")
        self.assertEqual(rules, [])

    def test_accent_stays_inside_the_index(self):
        mark = Glyph("ˆ", "CMR10", 10, 6, 10, (6, 1, 8, 3))
        row = [glyph("s", 0, 10), mark, glyph("i", 6, 12, 7),
               glyph(",", 10, 12, 7), glyph("j", 13, 12, 7)]
        self.assertEqual(inline_latex(row), r"s_{\hat{i},j}")

    def test_named_operators_respect_word_and_font_boundaries(self):
        def row(text, font):
            return [glyph(ch, 5*i, 10, font=font) for i, ch in enumerate(text)]
        self.assertEqual(inline_latex(row("softmax(x)", "CMR10")), r"\operatorname{softmax} (x)")
        self.assertEqual(inline_latex(row("cos(x)", "CMMI10")), r"\cos (x)")
        self.assertEqual(inline_latex(row("cos", "CMMI10")), "cos")
        self.assertEqual(inline_latex(row("max", "CMTT10")), r"\max")
        self.assertEqual(inline_latex(row("cos(x)", "URWPalladioL-Roma")), r"\cos (x)")
        self.assertEqual(inline_latex(row("ln(x)", "Palatino-Roman")), r"\ln (x)")
        self.assertEqual(inline_latex(row("cost", "URWPalladioL-Roma")), "cost")
        self.assertEqual(inline_latex(row("ln", "CMMI10")), "ln")

    def test_single_list_and_note_markers_remain_text(self):
        for marker in "•†‡":
            self.assertEqual(inline_spans([glyph(marker, 0, 10, font="CMSY10")])[1], [])
        self.assertTrue(inline_spans([glyph("x", 0, 10)])[1])

    def test_table_cell_does_not_borrow_scripts_from_adjacent_rows(self):
        page = Mock()
        page.within.return_value = []
        item = {"text": "x", "regions": [{"page": 0, "rect": [0, 5, 10, 10]}]}
        inline_for({**item, "tableCell": True}, [page])
        page.within.assert_called_once_with([0, 5, 10, 10], scripts=False)
        inline_for(item, [page])
        page.within.assert_called_with([0, 5, 10, 10], scripts=True)

    def test_algorithm_line_keeps_its_scripts_without_neighboring_variables(self):
        page = Page.__new__(Page)
        page.read_glyphs = lambda: iter([
            glyph("a", 0, 10, 7),
            glyph("x", 0, 20), glyph("k", 5, 16, 7), glyph("t", 5, 22, 7),
            glyph("b", 0, 27, 7),
        ])
        item = {"id": "1:2:step:3", "text": "xkt", "regions": [{"page": 0, "rect": [0, 11, 16, 12]}]}
        formula, = inline_for(item, [page])
        self.assertEqual((formula["latex"], formula["start"], formula["length"]), ("x^{k}_{t}", 0, 3))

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
    def test_overline_does_not_take_a_fraction_bar(self):
        z = glyph("z", 1, 10)
        rules = [(0, 7, 3)]
        self.assertEqual(inline_latex(consume_overlines([z], rules)), r"\bar{z}")
        self.assertFalse(rules)
        fraction = [glyph("x", 1, 2), z]
        rules = [(0, 7, 3)]
        self.assertEqual(consume_overlines(fraction, rules), fraction)
        self.assertEqual(rules, [(0, 7, 3)])

    def test_only_complete_delimiter_pairs_are_joined(self):
        def piece(c, x, y):
            return Glyph(c, "txex", 10, x, y, (x, y, x + 3, y + 7))
        left = [piece("\uf8eb", 0, 0), piece("\uf8ec", 0, 6), piece("\uf8ed", 0, 12)]
        right = [piece("\uf8f6", 19, 0), piece("\uf8f7", 19, 6), piece("\uf8f8", 19, 12)]
        body = [glyph("y", 6, 12)]
        self.assertEqual(inline_latex(join_extensible_delimiters(left + body + right)), "(y)")
        for broken in (left + body, left[1:] + body + right, left + body + right[:-1],
                       left[:1] + [piece("\uf8ec", 3, 6)] + left[2:] + body + right):
            self.assertEqual(join_extensible_delimiters(broken), broken)

    def test_matrix_requires_consistent_columns(self):
        left = Glyph("(", "CMEX10", 10, 0, 0, (0, 0, 4, 26))
        right = replace(left, char=")", x=34, rect=(34, 0, 38, 26))
        body = [glyph("a", 6, 10), glyph("b", 23, 10), glyph("c", 6, 22), glyph("d", 23, 22)]
        self.assertEqual(inline_latex(enclosed_arrays([left, *body, right])),
                         r"\begin{pmatrix}a & b \\ c & d\end{pmatrix}")
        for row in (body[:-1], body[:-1] + [glyph("d", 28, 22)], body[:2]):
            self.assertEqual(enclosed_arrays([left, *row, right]), [left, *row, right])

    def test_binomial_requires_context_and_centered_rows(self):
        left = Glyph("(", "CMEX10", 10, 10, 0, (10, 0, 14, 25))
        right = replace(left, char=")", x=35, rect=(35, 0, 39, 25))
        body = [glyph(c, 15 + i * 6, y) for y, text in [(9, "n-1"), (22, "k-1")]
                for i, c in enumerate(text)]
        column = [left, *body, right]
        self.assertEqual(enclosed_arrays(column), column)
        integral = glyph("∫", 1, 16)
        self.assertEqual(inline_latex(enclosed_arrays([integral, *column])), r"\int \binom{n-1}{k-1}")

    def test_nested_solidus_does_not_leave_its_subscript(self):
        row = [glyph("S", 2, 20)] + [glyph(c, 8 + i * 3, 20.4, 5) for i, c in enumerate("m-1")]
        row += [glyph("/", 17, 21.8, 7), glyph("m", 21, 21.8, 5), glyph("+", 25, 20), glyph("v", 30, 20)]
        self.assertEqual(inline_latex(row), "S_{m-1/m}+v")
        self.assertEqual(inline_latex([glyph("a", 1, 20), glyph("/", 7, 20), glyph("b", 13, 20)]), "a/b")

    def test_single_brace_keeps_the_lhs_and_trailing_period(self):
        prefix = [glyph("f", 0, 17), glyph("=", 6, 17), Glyph("{", "CMEX10", 10, 14, 1, (14, 1, 19, 28))]
        first = [glyph("1", 23, 10), glyph(",", 29, 10), glyph("x", 42, 10),
                 glyph(">", 49, 10), glyph("0", 57, 10)]
        second = [glyph("0", 23, 24), glyph(",", 29, 24), glyph("x", 42, 24),
                  glyph("≤", 49, 24), glyph("0", 57, 24), glyph(".", 73, 17)]
        result = recognize_rows(None, (0, 0, 80, 32), [], [prefix + first, second], None, Counter())
        self.assertEqual(result, r"f=\begin{cases}1, & x>0 \\ 0, & x\leq 0\end{cases}.")
        self.assertFalse(valid_latex("˜k"))

    def test_low_norm_index_stays_in_the_denominator(self):
        row = [glyph("a", 5, 6), glyph("∥", 0, 21), glyph("v", 5, 21),
               glyph("∥", 10, 21), glyph("2", 15, 28.5, 7)]
        # The subscript ink is more than 1.65 em below the bar.
        atoms, count = vector_fractions(row, [(0, 19, 10)], 10)
        self.assertEqual(count, 1)
        self.assertEqual(inline_latex(atoms), r"\frac{a}{\Vert v\Vert _{2}}")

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


class TeXFontTests(unittest.TestCase):
    def test_legacy_slots_are_scoped_to_the_font(self):
        self.assertEqual(tex_encoding("TeX-matha10")["ˆ"], "×")
        self.assertEqual(tex_encoding("TeX-mathx10")["ˆ"], "(")
        self.assertEqual(tex_encoding("CMSY7")["k"], "∥")
        for font in ("Helvetica", "CMMI10", "TeX-matha10Alternate", "CMSYMBOL"):
            self.assertEqual(tex_encoding(font), {})

    def test_math_is_decoded_without_changing_utf16_alignment(self):
        page = Mock()
        page.within.return_value = [
            glyph("📝", 0, 12, font="Helvetica"),
            glyph("k", 11, 12),
            replace(glyph("′", 16, 8, 7, "TeX-matha7"), raw_char="1"),
            replace(glyph("=", 20, 12, font="TeX-matha10"), raw_char="“"),
            glyph("1", 29, 12, font="CMR10"),
        ]
        item = {"text": "📝 k1 “1", "regions": [{"page": 0, "rect": [0, 0, 40, 20]}]}
        formula, = inline_for(item, {0: page})
        self.assertEqual((formula["latex"], formula["start"], formula["length"]), ("k'=1", 3, 5))

    def test_neighboring_operators_have_distinct_limits(self):
        first = Glyph("∑", "TeX-mathx10", 10, 10, 10, (10, 10, 21, 24))
        second = replace(first, x=26, rect=(26, 10, 37, 24))
        row = [first, glyph("i", 14, 31, 7), glyph("1", 19, 31, 7), second,
               glyph("j", 25, 31, 7), glyph("2", 30, 31, 7)]
        self.assertEqual(inline_latex(operator_limits(row)), r"\sum_{i1}\sum_{j2}")

    def test_scriptscript_fraction_is_an_exponent(self):
        page = Mock(horizontal_rules=[(6, 10, 14.5)])
        row = [glyph("x", 0, 20), glyph("1", 6.5, 13.4, 5), glyph("3", 6.5, 18.6, 5)]
        self.assertEqual(render_inline(row, page), r"x^{\frac{1}{3}}")

    def test_stacked_delimiters_and_preposed_accents(self):
        bar = Glyph("∥", "CMEX10", 10, 5, 4, (5, 4, 8, 10))
        lower = replace(bar, rect=(5, 10, 8, 16))
        other = replace(bar, x=12, rect=(12, 4, 15, 10))
        self.assertEqual(len(join_extensible_bars([bar, lower, other])), 2)
        self.assertEqual(inline_latex([glyph("¯", 0, 8), glyph("θ", 0, 10)]), r"\bar{\theta}")
        left = Glyph(chr(96), "TeX-mathx10", 10, 3, 2, (3, 2, 6, 18))
        right = replace(left, char="˘", x=14, rect=(14, 2, 17, 18))
        row = [left, glyph("n", 8, 8, 7), glyph("r", 8, 16, 7), right]
        self.assertEqual(inline_latex(binomial_atoms(row)), r"\binom{n}{r}")
        self.assertEqual(binomial_atoms([left, right]), [left, right])


if __name__ == "__main__":
    unittest.main()
