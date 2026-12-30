"""Only mandatory two-view checks may stop on the first rejection."""

from itertools import product
from unittest import TestCase
from unittest.mock import Mock

from PIL import Image

from formula_ocr import ImageRecognizer


class MandatoryPairTests(TestCase):
    def setUp(self):
        self.model = ImageRecognizer(None, 1)
        self.image = Image.new("L", (160, 24), 0)
        self.model.tensor = lambda image, factor: round(image.width * factor)

    def test_veto_skips_the_other_view_and_success_preserves_tex_preference(self):
        reads = {112: (r"x\geq y", .02), 120: (r"x\geqslant y", .009)}
        self.model._decode = Mock(side_effect=lambda width, **kwargs: reads[width])
        self.assertEqual(self.model.recheck_fences(self.image, 128), r"x\geq y")
        self.assertEqual([call.args[0] for call in self.model._decode.call_args_list], [120, 112])
        for rejected in [(None, float("inf")), (r"x\right)", .001), ("x=y", .0201)]:
            self.model._decode.reset_mock()
            reads[120] = rejected
            self.assertIsNone(self.model.recheck_fences(self.image, 128))
            self.model._decode.assert_called_once()

    def test_two_scale_consensus_matches_exhaustive_vote(self):
        choices = [("a", .01), ("a", .02), ("b", .002), ("a", .021), (None, float("inf"))]
        for a, b in product(choices, repeat=2):
            reads = {112: a, 120: b}
            self.model._decode = lambda width, **kwargs: reads[width]
            expected = a[0] if a[0] == b[0] and min(a[1], b[1]) <= .01 and max(a[1], b[1]) <= .02 else None
            self.assertEqual(self.model.confirmed_read(self.image, 160, (112, 120)), expected, (a, b))

    def test_duplicate_sizes_and_longer_retry_lists(self):
        self.model._decode = Mock(return_value=("a", .003))
        self.assertIsNone(self.model.confirmed_read(self.image, 160, (700, 704)))
        self.model._decode.assert_called_once()
        self.model._decode = Mock(side_effect=[(None, float("inf")), ("a", .003), ("a", .015)])
        self.assertEqual(self.model.confirmed_read(self.image, 160, (100, 110, 120)), "a")
        self.assertEqual(self.model._decode.call_count, 3)
