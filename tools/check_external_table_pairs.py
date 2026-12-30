#!/usr/bin/env python3
"""Identify losses hidden by aggregate counts on caption-independent K/N/O/P/Q runs.

han_edits sums per-cell edit distances between Han-only strings in the
han_targets reference cells, with han_chars as the reference length. A
missing or structurally incompatible table loses all its reference Han.
non_han_with_han counts other checked cells containing unexpected Han,
and non_han_insertions counts the characters in them. These diagnostics
do not change the exact-cell score or the --fail-on-loss criteria.
"""
import argparse
from collections import Counter, defaultdict
from importlib import import_module
import json
from pathlib import Path
import re

from check_scanned_results import Reference, spans_match

MODULES = {"K": "check_external_scan_tables", "N": "check_unseen_tables_thirteenth",
           "O": "check_unseen_tables_fourteenth", "P": "check_unseen_tables_fifteenth",
           "Q": "check_unseen_tables_sixteenth"}
METRICS = ("matched", "iou90", "shape", "span", "values", "negative_clear")
HAN = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U000323af]")


def edit_distance(expected, actual):
    """Unit-cost Levenshtein distance with one row of reference-sized state."""
    if expected == actual:
        return 0
    previous = list(range(len(expected) + 1))
    for i, got in enumerate(actual, 1):
        current = [i]
        for j, want in enumerate(expected, 1):
            current.append(min(previous[j] + 1, current[-1] + 1,
                               previous[j - 1] + (got != want)))
        previous = current
    return previous[-1]


def aligned_cells(key, ref, pair, blocks, marks):
    """Expose logical cell positions only after the frozen structure checks."""
    if pair is None:
        return {}
    j, overlap = pair
    marks["matched"].add(key)
    if overlap >= .9:
        marks["iou90"].add(key)
    table = blocks[j].get("table") or {}
    rows = table.get("rows") or []
    if (len(rows), table.get("columnCount")) != (ref["rows"], ref["cols"]):
        return {}
    marks["shape"].add(key)
    if not spans_match(Reference(len(rows), ref["cols"], ref["colspans"]), rows):
        return {}
    marks["span"].add(key)
    found = {}
    for r, row in enumerate(rows, 1):
        c = 1
        for cell in row["cells"]:
            found[r, c] = "".join(run["text"] for run in cell.get("runs", []))
            c += cell["columnSpan"]
    return found


def successes(suite, name, doc):
    counts = suite.score_page(name, doc)
    if counts["errors"]:
        raise ValueError(f"{name}: OCR failure")
    marks = defaultdict(set)
    if counts["negative_clear"]:
        marks["negative_clear"].add(name)
    counts.update(han_targets=0, han_values=0, han_chars=0, han_edits=0,
                  non_han_with_han=0, non_han_insertions=0)
    refs = suite.PAGES[name]["tables"]
    blocks = [i["block"] for section in doc.get("sections", []) for i in section.get("blocks", [])
              if i["block"]["kind"] == "table"]
    pairs = suite.match([r["box"] for r in refs], [suite.box(b) for b in blocks])
    for i, ref in enumerate(refs):
        key = f"{name}/T{i + 1}"
        found = aligned_cells(key, ref, pairs.get(i), blocks, marks)
        for r, c, value in ref["checks"]:
            actual = found.get((r, c))
            expected_han = HAN.findall(value)
            actual_han = HAN.findall(actual or "")
            if expected_han:
                counts["han_targets"] += 1
                counts["han_chars"] += len(expected_han)
                counts["han_edits"] += edit_distance(expected_han, actual_han)
            elif actual_han:
                counts["non_han_with_han"] += 1
                counts["non_han_insertions"] += len(actual_han)
            if actual == value:
                marks["values"].add(f"{key}/R{r}C{c}")
                counts["han_values"] += int(bool(expected_han))
    for metric in METRICS:
        if counts[metric] != len(marks[metric]):
            raise ValueError(f"{name}: disagreement with frozen metric {metric}")
    return counts, marks


def compare(letter, before, after):
    module = import_module(MODULES[letter])
    suite = getattr(module, "external", module)
    manifest = suite.suite.verify(before.parent)
    if after.parent != before.parent and suite.suite.verify(after.parent) != manifest:
        raise ValueError("different inputs")
    records = [json.loads((d / "run.json").read_bytes()) for d in (before, after)]
    for record in records:
        if record["manifest"] != manifest or set(record["files"]) != set(suite.PAGES):
            raise ValueError("invalid or incomplete run")
    totals = [Counter(), Counter()]
    changes, losses = {}, {}
    for name in suite.PAGES:
        points, extras = [], []
        for i, directory in enumerate((before, after)):
            file = records[i]["files"][name]
            path = directory / f"{name}.json"
            if file["code"] or file["digest"] != suite.suite.digest(path):
                raise ValueError(f"{name}: failed run or changed output")
            counts, marks = successes(suite, name, json.loads(path.read_bytes()))
            totals[i].update(counts)
            extras.append(counts["extra"])
            points.append(marks)
        if extras[0] != extras[1]:
            changes[name] = extras
        for metric in METRICS:
            lost = points[0][metric] - points[1][metric]
            if lost:
                losses.setdefault(metric, []).extend(sorted(lost))
    return dict(manifest=manifest, builds=[r["binary"] for r in records], before=totals[0],
                after=totals[1], losses=losses, extra_changes=changes)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", choices=tuple(MODULES))
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--fail-on-loss", action="store_true")
    args = parser.parse_args()
    result = compare(args.group, args.before, args.after)
    print(json.dumps(result, indent=2, sort_keys=True))
    if args.fail_on_loss and (result["losses"] or any(b > a for a, b in result["extra_changes"].values())):
        raise SystemExit(1)
