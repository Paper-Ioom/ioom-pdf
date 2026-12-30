from collections import Counter
import unittest

from check_scanned_tables import ReferenceTable, compare, match


def table(rows):
    def cell(span, text):
        return {"columnSpan": span, "runs": [{"text": text}]}
    return {"table": {"columnCount": 2, "rows": [
        {"cells": [cell(span, text) for span, text in row]} for row in rows]}}


class ScannedTableMetrics(unittest.TestCase):
    def test_match_prefers_two_regions_and_disallows_double_credit(self):
        refs = [(0, 0, 1, .5), (0, .5, 1, 1)]
        both = (0, 0, 1, 1)
        self.assertEqual(len(match(refs, [both])), 1)
        self.assertEqual(match(refs, [both, refs[0]]), {0: (1, 1.), 1: (0, .5)})
        self.assertEqual(match(refs[:1], [both, refs[0], refs[0]]), {0: (1, 1.)})
        self.assertFalse(match(refs, [(0, 0, .1, .1)]))

    def test_text_scores_require_correct_spans_and_preserve_punctuation(self):
        ref = ReferenceTable('<tr><th colspan="2">A &amp; B</th></tr><tr><td>１.２</td><td></td></tr>')
        counts = Counter()
        compare(ref, table([[(1, "A"), (1, "B")], [(1, "1.2"), (1, "")]]), counts)
        self.assertEqual(counts["shape"], 1)
        self.assertEqual(counts["exact"], 0)
        self.assertEqual(counts["cells"], 0)
        compare(ref, table([[(2, "A&B")], [(1, "1,2"), (1, "")]]), counts)
        self.assertEqual(counts["exact"], 1)
        self.assertEqual(counts["cells"], 2)
        self.assertEqual(counts["correct"], 1)

    def test_row_and_column_spans_require_correct_empty_continuations(self):
        ref = ReferenceTable('<tr><td rowspan="2" colspan="2">a</td></tr>'
                             '<tr><td>c</td></tr>')
        self.assertEqual(ref.shape, (2, 3))
        ref = ReferenceTable('<tr><td rowspan="2" colspan="2">a</td><td>b</td></tr>'
                             '<tr><td>c</td></tr>')
        block = table([[(2, "a"), (1, "b")], [(2, ""), (1, "c")]])
        block["table"]["columnCount"] = 3
        first, second = block["table"]["rows"]
        first["cells"][0]["rowSpan"] = 2
        second["cells"][0]["rowSpan"] = 0
        counts = Counter()
        compare(ref, block, counts)
        self.assertEqual((counts["exact_rowspan"], counts["correct"], counts["blanks"]), (1, 3, 0))
        second["cells"].reverse()
        compare(ref, block, counts)
        self.assertEqual(counts["exact"], 1)
        second["cells"].reverse()
        second["cells"][0]["runs"][0]["text"] = "lost"
        compare(ref, block, counts)
        self.assertEqual(counts["exact"], 1)

    def test_row_spans_and_unstructured_crops_are_not_exact(self):
        ref = ReferenceTable('<tr><td rowspan="2">a</td><td>b</td></tr><tr><td>c</td></tr>')
        counts = Counter()
        compare(ref, {"kind": "table"}, counts)
        self.assertFalse(counts)
        compare(ref, table([[(1, "a"), (1, "b")], [(1, ""), (1, "c")]]), counts)
        self.assertEqual(counts["shape"], 1)
        self.assertEqual(counts["exact"], 0)
        self.assertEqual(counts["cells"], 0)


if __name__ == "__main__":
    unittest.main()
