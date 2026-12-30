import unittest
from unittest.mock import Mock, patch

import numpy as np
from PIL import Image

from formula_ocr import (ImageRecognizer, ItalicMatch, best_scan, incomplete_call, scan_identifiers,
                         scan_vote_key, scanned_equals, verified_accents)


class ScanConsensusTests(unittest.TestCase):
    @patch("formula_ocr.leading_italic_shape", return_value=ItalicMatch("v", strong=True))
    def test_capped_retry_cannot_confirm_its_own_script(self, _shape):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (1000, 20), 0)
        for cost in (.012, .019):
            # Only the latter cost triggers the retry at 20 and 22.
            model._decode = Mock(return_value=(r"x=\nu_i+t", cost))
            self.assertIsNone(model.scanned(image, 20))
            model._decode.assert_called_once()

    def test_invalid_capped_decode_is_not_repeated(self):
        model = ImageRecognizer(None, 1)
        model._decode = Mock(return_value=(None, float("inf")))
        for _ in range(2):
            self.assertIsNone(model.scanned(Image.new("L", (72, 320), 0), 20))
        self.assertEqual(model._decode.call_count, 2)

    def test_script_retry_retains_the_distinct_intermediate_size(self):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (720, 32), 0)
        # Scale 19 hits the width cap. 17 still provides a fresh vote.
        model._decode = Mock(side_effect=[("x=y", .004), ("x=y_i", .007), ("x=y_i", .008)])
        self.assertEqual(model.scanned(image, 20), "x=y_i")
        self.assertEqual(model._decode.call_count, 3)

    def test_different_scopes_do_not_outvote_a_better_candidate(self):
        for a, b in [
            ("x^{2}z=y", "x^{2z}=y"),
            ("x_{i}+1=y", "x_{i+1}=y"),
            ("{xy}_i", "xy_i"),
            (r"\frac{ab}{c}", r"\frac{a}{bc}"),
            (r"\frac{a}{bc}", r"\frac{a}{b}c"),
            (r"\frac{x_{ij}}{k}", r"\frac{x_{i}j}{k}"),
            (r"\sqrt{xy}", r"\sqrt{x}y"),
            (r"\sqrt[3]{x+1}", r"\sqrt[3]{x}+1"),
            (r"\overset{a}{x+y}", r"\overset{a}{x}+y"),
            (r"\underset{i}{ab}", r"\underset{i}{a}b"),
            (r"\textcolor{red}{ab}", r"\textcolor{red}{a}b"),
            (r"{\cal T}A", r"{\cal TA}"),
            (r"{\bf X}Y", r"{\bf XY}"),
            (r"\nu x", r"\nux"),
        ]:
            with self.subTest(a=a, b=b):
                self.assertEqual(best_scan([(a, .015), (b, .008), ("z=t", .001)]), "z=t")

    def test_equivalent_groups_retain_votes_and_original_tex(self):
        for a, b in [
            ("x^{{2}}z=y", "x^2z=y"),
            (r"X={\frac{\nu_{i}}{x+y}}", r"X=\,\frac{\nu_i}{x+y}"),
            (r"\bar{z}_i", r"\overline{{{z}}}_{i}"),
            (r"\{a_{i}\}", r"\{a_i\}"),
        ]:
            with self.subTest(a=a, b=b):
                self.assertEqual(scan_vote_key(a), scan_vote_key(b))
                self.assertEqual(best_scan([(a, .015), (b, .008), ("z=t", .001)]), b)


class LocalVerificationTests(unittest.TestCase):
    def setUp(self):
        self.model = ImageRecognizer(None, 2)
        self.image = Image.new("L", (240, 40), 255)
        self.image.paste(0, (0, 5, 82, 32))
        self.image.paste(0, (96, 11, 116, 25))
        self.image.paste(0, (130, 5, 240, 32))

    def verify(self, result, choices, *parts):
        self.model.scan_candidates = Mock(side_effect=[iter(p) for p in parts])
        return self.model.verify_local_read(result, self.image, np.asarray(self.image) < 155, 30, choices)

    def test_blackboard_prefix_cannot_change_scripts_or_supply_a_new_letter(self):
        first, second = r"=\mathbb{Z}[a_i]+z", r"=\mathbb{N}[a_i]+z"
        choices = [(first, .003), (second, .004)]
        vote = (r"=\mathbb{N}[a_i]", .003)
        self.assertEqual(self.verify(first, choices, [vote, vote]), second)
        for replies in [[vote], [vote, (r"=\mathbb{Z}[a_i]", .005)],
                        [(r"=\mathbb{H}[a_i]", .001)] * 2, [(r"=\mathbb{N}[a_j]", .002)] * 2]:
            self.assertEqual(self.verify(first, choices, replies), first)
        self.assertEqual(self.verify(first, [(first, .003), (second.replace("a_i", "a_j"), .004)]), first)
        self.model.scan_candidates.assert_not_called()

    @patch("formula_ocr.scanned_equals", return_value=(96, 14, 12, 20))
    def test_weak_read_needs_two_matching_votes_per_side(self, _equals):
        value = r"f(A)=A_i+A_j"
        votes = [(value, .012)]
        lhs, rhs = [(r"f(\mathcal{A})", .005)] * 2, [("=A_i+A_j", .007)] * 2
        self.assertEqual(self.verify(value, votes, lhs, rhs), r"f(\mathcal{A})=A_i+A_j")
        self.assertEqual(self.verify(value, votes, lhs[:1]), value)
        self.assertEqual(self.verify(value, votes, lhs, [("=A_i+A_k", .005)] * 2), value)
        self.assertEqual(self.verify(value, votes, [(r"f(\mathcal{B})", .005)] * 2), value)
        self.assertEqual(self.verify(value, votes * 2), value)
        self.model.scan_candidates.assert_not_called()

    @patch("formula_ocr.scanned_equals", return_value=(96, 14, 12, 20))
    def test_function_name_cannot_acquire_the_arguments_alphabet(self, _equals):
        value = "A(A)=A+A"
        self.assertEqual(self.verify(value, [(value, .011)], [(r"\mathcal{A}(A)", .005)] * 2), value)

    def test_accent_disagreement_cannot_remove_argument_groups(self):
        for original, disputed in [(r"\frac{\bar{x}}{y}", r"\frac\tilde{x}{y}"),
                                   (r"x^{\bar{x}}", r"x^\tilde{x}"),
                                   (r"\bar{x}_j", r"\tilde{x}_i")]:
            self.assertIsNone(verified_accents(original, disputed))
        self.assertEqual(verified_accents(r"f({\bar{x}}_i+\bar{y})", r"f(\tilde{x}_i+\bar{y})"),
                         r"f({\tilde{x}}_i+\bar{y})")

    def test_change_only_a_disputed_accent_and_verify_opposite_operand(self):
        value = r"\left\|x\right\|_p\leq f({\bar{y}}_j)"
        other = r"\|x\|_p\leq f(\tilde{y}_j)"
        choices = [(value, .013), (other, .015)]
        right = [(r"f(\tilde{y}_j)", .003)] * 2
        left = [(r"\|x\|_p", .008)] * 2
        self.assertEqual(self.verify(value, choices, right, left), r"\|x\|_p\leq f({\tilde{y}}_j)")
        self.assertEqual(self.verify(value, choices, right, [(r"\|x\|_q", .001)] * 2), value)
        self.assertEqual(self.verify(value, choices, right[:1]), value)
        self.assertEqual(self.verify(value, choices, [(r"f(\tilde{y}_i)", .001)] * 2), value)
        self.assertEqual(self.verify(value, [(value, .013), (other.replace("_j", "_i"), .015)]), value)
        self.assertEqual(self.verify(value, [(value, .013), (other.replace("leq", "geq"), .015)]), value)
        self.model.scan_candidates.assert_not_called()

    def test_ordinary_equations_never_trigger_extra_crops(self):
        for value in [r"a=b+c", r"g(B)=B_i", r"x\geq\bar{y}", r"=\mathbb{A}[b]"]:
            self.assertEqual(self.verify(value, [(value, .012)]), value)
            self.model.scan_candidates.assert_not_called()

    @patch("formula_ocr.scanned_equals", return_value=(96, 14, 12, 20))
    def test_full_retries_cannot_override_an_independent_conflict(self, _equals):
        result = r"h(B)={\cal B}_i+B_j"
        lhs = [(r"h({\cal B})", .004)] * 2
        self.assertEqual(self.verify(result, [(result, .012)], lhs, [("=B_i+B_k", .005)] * 2), result)
        self.assertEqual(self.verify(result, [(result, .012)], lhs, [], [("h(B)=B_i+B_j", .004)] * 2),
                         r"h({\cal B})=B_i+B_j")

    def test_mixed_accent_scope_keeps_other_indices_and_rejects_changed_tail(self):
        original = r"\bar{x_i}+\bar{x}_i+\bar{z_j}=a"
        expected = r"\bar{x}_i+\bar{x}_i+\bar{z_j}=a"
        # The worker normally returns braced indices. Only x has competing scopes.
        original = original.replace("_i", "_{i}").replace("_j", "_{j}")
        expected = expected.replace("_i", "_{i}").replace("_j", "_{j}")
        for probe, answer in [(expected, expected), (expected[:-1] + "b", original), (None, original)]:
            self.model.confirmed_read = Mock(return_value=probe)
            self.assertEqual(self.model.recheck_accent_scope(self.image, 288, original, original), answer)
        self.model.confirmed_read.reset_mock()
        self.assertEqual(self.model.recheck_accent_scope(self.image, 288, expected, expected), expected)
        self.model.confirmed_read.assert_not_called()

    def test_broken_read_needs_two_low_loss_alternatives(self):
        original = r"\bar{x_{j}}+\bar{x_{j}}\right)"
        good = (r"\bar{x}_{j}+\bar{x}_{j}", .009)
        for second in [good, (good[0] + "+1", .005), (good[0], .04)]:
            self.model.scan_candidates = Mock(return_value=iter([good, second]))
            self.assertEqual(self.model.recheck_accent_scope(self.image, 288, original, None),
                             good[0] if second == good else None)

    def test_fractional_pixel_allowance_is_limited_to_repeated_identifiers(self):
        ink = np.zeros((42, 150), dtype=bool)
        ink[15:17, 10:33] = ink[21:23, 10:33] = True
        ink[30:32, 45:60] = ink[30:32, 84:99] = True
        self.assertIsNone(scanned_equals(ink, 28.33))
        expr = "abc_{-}def+ghi_{-}jkl"
        self.assertEqual(scan_identifiers(expr, ink, 28.33), r"abc\_def+ghi\_jkl")
        ink[15:17, 33] = ink[21:23, 33] = True
        self.assertEqual(scan_identifiers(expr, ink, 28.33), expr)

    def test_flat_call_must_contradict_visible_punctuation_to_be_rejected(self):
        pixels = np.zeros((40, 180), dtype=bool)
        pixels[:, 2:4] = True
        pixels[15:17, 20:40] = pixels[22:24, 20:40] = True
        pixels[24:31, 80:84] = pixels[24:31, 112:116] = True
        pixels[2:38, 170:176] = True

        def rejected(text):
            image = Image.fromarray(np.where(pixels, 0, 255).astype(np.uint8))
            return incomplete_call(text, image)

        self.assertTrue(rejected("h=F(x,y,z,"))
        self.assertTrue(rejected(r"h=F(x,y,z_{i},z_{\it i})"))
        for value in ["h=F(x,y,z)", "h=F(x,y,y)", "h=F(x,y,z,w)", "h=F(x,y,h(z,z))",
                      r"h=F(x,\,y,z,z)", "h=F(x,y,z_i,z_j)"]:
            self.assertFalse(rejected(value))
        pixels[24:31, 145:149] = True
        self.assertFalse(rejected("h=F(x,y,z,z)"))
        pixels[:, 170:176] = False
        self.assertFalse(rejected("h=F(x,y,z,"))
