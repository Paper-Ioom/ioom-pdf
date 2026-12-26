import unittest

from check_equation_regions import evaluate, matches


class RegionTests(unittest.TestCase):
    def setUp(self):
        self.reference = {"elements": [{"category": "Equation", "coordinates": [
            {"x": .1, "y": .1}, {"x": .3, "y": .2}]}]}
        self.equation = {"kind": "equation", "equationBodyBounds": [[10, 10], [20, 10]]}
        self.article = {"pages": [{"size": [100, 100]}], "sections": [{"blocks": [
            {"block": self.equation, "region": {"bounds": [[10, 10], [80, 10]]}}]}]}

    def test_selection_is_optional_and_does_not_change_the_original_metric(self):
        self.assertEqual(evaluate(self.reference, self.article), (1, 1, 0))
        self.assertEqual(evaluate(self.reference, self.article, body=True), (1, 1, 1))
        del self.equation["equationBodyBounds"]
        self.assertEqual(evaluate(self.reference, self.article, body=True), (1, 1, 0))

    def test_selection_must_be_inside_the_preview(self):
        for bad in ([[9, 10], [20, 10]], [[10, 10], [20, 0]], [[10, 10], [20, 11]]):
            self.equation["equationBodyBounds"] = bad
            with self.assertRaises(ValueError):
                evaluate(self.reference, self.article, body=True)

    def test_merged_region_cannot_claim_two_labels_at_half_overlap(self):
        labels = [(0, 0, 10, 5), (0, 5, 10, 10)]
        self.assertEqual(matches(labels, [(0, 0, 10, 10)]), 1)
        self.assertEqual(matches(labels, [(0, 0, 10, 10), labels[0]]), 2)


if __name__ == "__main__":
    unittest.main()
