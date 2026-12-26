import unittest
from collections import Counter
from unittest.mock import Mock

import numpy as np
from PIL import Image

from formula_ocr import (ImageRecognizer, ItalicMatch, PageScanVotes, disputed_calligraphy,
                         paired_fences, scan_identifiers)


def example():
    ink = np.zeros((48, 155), dtype=bool)
    ink[13:15, 42:62] = ink[19:21, 42:62] = True
    ink[10:28, 6:10] = ink[10:14, 6:21] = ink[14:21, 18:21] = True
    ink[13:26, 74:81] = ink[10:27, 142:146] = ink[14:17, 139:149] = True
    return ink


def observe(page, tag, ink, reads, letter, accepted=None, strong=True):
    image = Image.fromarray(np.where(ink, 0, 255).astype(np.uint8))
    page.observe({"id": tag, "numbers": [{"value": tag}]}, image, ink, 30,
                 ItalicMatch(letter, strong), [(v, .005) for v in reads], accepted)


class ScanVotesTests(unittest.TestCase):
    def test_late_anchor_confirms_local_candidate_without_copying_the_letter(self):
        for reverse in (False, True):
            page = PageScanVotes()
            ink = example()
            calls = [
                ("4", ink, [r"p_j=V_j+t", r"\rho_j=v_j+t"], "v", None),
                ("5", ink, [], r"\nu", r"p_j=\nu_j+t"),
            ]
            for args in reversed(calls) if reverse else calls:
                observe(page, *args)
            display, stats = {}, Counter()
            page.restore(display, stats)
            self.assertEqual(display, {"4": [{"latex": "p_j=v_j+t", "number": "4"}]})
            self.assertEqual(stats["page_confirmed"], 1)

    def test_no_borrowing_across_scripts_pages_or_different_ink(self):
        ink = example()
        changed = ink.copy()
        changed[10:28, 6:21] = True
        for reference, patch in [(r"p_j=\nu_i+t", ink), (r"p_j=\nu_j+t", changed),
                                 (r"p_j=v_j+t", ink), (r"x_j=\nu_j+t", ink)]:
            page = PageScanVotes()
            observe(page, "1", ink, [r"p_j=v_j+t", r"\rho_j=v_j+t"], "v")
            observe(page, "2", patch, [], r"\nu", reference)
            display = {}
            page.restore(display, Counter())
            self.assertEqual(display, {})
        first, second = PageScanVotes(), PageScanVotes()
        observe(first, "1", ink, ["p_j=v_j+t", "q_j=v_j+t"], "v")
        observe(second, "2", ink, [], r"\nu", r"p_j=\nu_j+t")
        for page in (first, second):
            page.restore(display, Counter())
        self.assertEqual(display, {})

    def test_tail_must_be_the_only_dispute_and_match_the_printed_patch(self):
        ink = example()
        changed = ink.copy()
        changed[14:17, 139:149] = False
        for second, patch, expected in [("p=v_i+l", ink, True), ("q=v_i+l", ink, False),
                                        ("p=v_i+l", changed, False), ("p=v_k+l", ink, False)]:
            page = PageScanVotes()
            observe(page, "2", ink, ["p=v_i+t", second], "v")
            observe(page, "3", patch, [], r"\nu", r"p=\nu_i+t")
            display = {}
            page.restore(display, Counter())
            self.assertEqual(bool(display), expected)

    def test_weak_template_cannot_supply_an_unseen_letter(self):
        ink = example()
        page = PageScanVotes()
        observe(page, "2", ink, [r"p=\nu_i+t", r"q=\nu_i+t"], "v", strong=False)
        observe(page, "3", ink, [], r"\nu", r"p=\nu_i+t")
        display = {}
        page.restore(display, Counter())
        self.assertEqual(display, {})

    def test_competing_anchors_and_multiple_winners_abstain(self):
        for other in ["p", "q"]:
            page = PageScanVotes()
            ink = example()
            observe(page, "1", ink, ["p=v_i+t", "q=v_i+t"], "v")
            observe(page, "2", ink, [], r"\nu", r"p=\nu_i+t")
            observe(page, "3", ink, [], r"\nu", other + r"=\nu_i+t")
            display = {}
            page.restore(display, Counter())
            self.assertEqual(display, {})

    def test_calligraphic_symbol_disagreement_requires_confirmation(self):
        value = r"g(T)=\sum_{i\in{\cal T}_j}T_i"
        other = r"g(\mathcal{T})=\sum_{i\in T_j}T_i"
        votes = [(value, .01), (other, .01)]
        self.assertTrue(disputed_calligraphy(value, votes))
        self.assertFalse(disputed_calligraphy(value, votes + [(value, .005)]))
        self.assertFalse(disputed_calligraphy("x=T_i", [("x=T_i", .01)]))

    def test_plain_winner_needs_independent_alphabet_and_script_evidence(self):
        plain = r"g(S)=\sum_{j\in S_i}S_j"
        misplaced = r"g(S)=\sum_{j\in{\cal S}_i}S_j"
        votes = [(plain, .005), (plain, .006), (misplaced, .01)]
        self.assertTrue(disputed_calligraphy(plain, votes))
        self.assertFalse(disputed_calligraphy(plain, votes[:2] + [(misplaced, .05)]))
        model = ImageRecognizer(None, 1)
        ink = example()
        image = Image.fromarray(np.where(ink, 0, 255).astype(np.uint8))
        styled = r"g(\mathcal{S})"

        def confirm(left, choices=votes):
            model.scan_candidates = Mock(return_value=iter(left))
            return model.confirm_calligraphy(plain, image, ink, 30, choices, (20, 22))

        reading = (styled, .005)
        self.assertEqual(confirm([reading, reading]), styled + r"=\sum_{j\in S_i}S_j")
        self.assertIsNone(confirm([reading, ("g(S)", .01)]))
        self.assertIsNone(confirm([(r"g(\mathcal{R})", .005)] * 2))
        self.assertIsNone(confirm([(styled, .014)] * 2))
        self.assertIsNone(confirm([reading, reading], [votes[0], (plain.replace("S_i", "S_k"), .005), votes[2]]))

    def test_scalable_fences_respect_group_order_and_command_boundaries(self):
        for value in (r"\left\{a+\left[x\right]\right.", r"f:x\rightarrow y", r"a\leftarrow b",
                      r"\left(\frac{1}{x}\right]", r"\left\|x\right\|"):
            self.assertTrue(paired_fences(value), value)
        for value in (r"\right|x\left|", r"\left(\frac{a\right)}{b}", r"\left\|x\right\|\right\|"):
            self.assertFalse(paired_fences(value), value)

    def test_invalid_fence_retry_requires_two_agreeing_readings(self):
        model = ImageRecognizer(None, 1)
        image = Image.new("L", (160, 22), 0)
        good = (r"\left\|x\right\|", .01)
        for reads in ([good], [good, (good[0], .03)], [good, (good[0] + "_2", .01)]):
            model.scan_candidates = Mock(return_value=iter(reads))
            self.assertIsNone(model.recheck_fences(image, 128))
        for alternative, expected in [(r"x\geqslant y", r"x\geq y"), (r"x\leqslant y", None), ("x>y", None)]:
            model.scan_candidates = Mock(return_value=iter([(r"x\geq y", .005), (alternative, .01)]))
            self.assertEqual(model.recheck_fences(image, 128), expected)
        model.resizer = Mock()
        model.resizer.run.return_value = [np.array([0., 0., 0., 1.])]
        model._decode = Mock(return_value=(good[0] + r"\right\|", .01))
        model.scan_candidates = Mock(return_value=iter([good, good]))
        self.assertEqual(model(image), good[0])
        self.assertEqual(model(image), good[0])
        self.assertEqual(model._decode.call_count, 1)
        self.assertEqual(model.scan_candidates.call_count, 1)
        self.assertEqual(model.scan_candidates.call_args.args[-1], (112, 120))

    def test_identifier_underscores_need_both_word_context_and_baseline_evidence(self):
        expr = "abc_{-}def+ghi_{-}jkl"
        ink = example()
        for offset in (75, 109):
            ink[30:32, offset:offset + 16] = True
        self.assertEqual(scan_identifiers(expr, ink, 30), r"abc\_def+ghi\_jkl")
        for original in ["x_{-}y+u_{-}v", "abc_{-}def", "abc_{-}def+y_{-}z"]:
            self.assertEqual(scan_identifiers(original, ink, 30), original)
        ink[30:32, 109:125] = False
        self.assertEqual(scan_identifiers(expr, ink, 30), expr)
        ink[21:23, 109:125] = True
        self.assertEqual(scan_identifiers(expr, ink, 30), expr)


if __name__ == "__main__":
    unittest.main()
