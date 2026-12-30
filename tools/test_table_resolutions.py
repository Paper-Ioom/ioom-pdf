import unittest

import check_table_resolutions as scores


class ResolutionTests(unittest.TestCase):
    def test_switching_groups_preserves_references_across_resolutions(self):
        page = {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": {}, "sections": []}
        total = []
        for _ in range(2):
            for group, (labels, pages) in scores.GROUPS.items():
                measure = scores.scorer(labels)
                counts = [measure(stem, page) for stem in pages]
                total.append((group, sum(row["targets"] for row in counts),
                              sum(row["value_targets"] for row in counts)))
                self.assertTrue(all(row["shape"] == row["values"] == 0 for row in counts))
        self.assertEqual(total, [("A", 13, 8), ("B", 7, 0), ("C", 4, 17)] * 2)
        self.assertIn("longtable-6", scores.a.PAGES)

    def test_invalid_ocr_never_receives_credit(self):
        score = scores.scorer(scores.b)("makecell-11", {"pageCount": 1, "ocrPageCount": 0})
        self.assertEqual(score["targets"], 2)
        self.assertEqual(score["errors"], 1)
        self.assertEqual(score["span"], 0)

    def test_holdouts_keep_missing_tables_and_controls_in_dpi_sweep(self):
        page = {"pageCount": 1, "ocrPageCount": 1, "ocrErrors": {}, "sections": []}
        observed = []
        for group, (labels, pages) in scores.holdouts(["I", "J", "L", "M"]).items():
            judge = scores.scorer(labels)
            counts = [judge(stem, page) for stem in pages]
            observed.append((group, len(pages), sum(c["targets"] for c in counts),
                             sum(c["negatives"] for c in counts), sum(c["value_targets"] for c in counts)))
        self.assertEqual(observed, [("I", 32, 24, 8, 189), ("J", 16, 11, 5, 104), ("L", 29, 22, 7, 248), ("M", 15, 12, 3, 142)])
        self.assertEqual(set(scores.GROUPS), set("ABC"))


class ExternalResolutionTests(unittest.TestCase):
    def test_isolated_dpi_keeps_rubrics_and_ocr_failures_separate(self):
        import check_external_resolutions as external
        for letter, targets, values in [("K", 13, 182), ("N", 18, 281), ("O", 15, 262)]:
            low = external.scorer(letter, 144)
            high = external.scorer(letter, 300)
            self.assertEqual((low.rubric()["dpi"], high.rubric()["dpi"]), (144, 300))
            self.assertEqual(low.PAGES, high.PAGES)
            results = [low.score_page(page, {}) for page in low.PAGES]
            self.assertEqual(sum(s["errors"] for s in results), len(low.PAGES))
            self.assertEqual(sum(s["missed"] for s in results), targets)
            self.assertEqual(sum(s["value_targets"] for s in results), values)
