#!/usr/bin/env python3
"""Audit two frozen runs from one suite, including individual wins and losses.

Example: python tools/check_unseen_table_pairs.py F .build/v07-holdout/baseline .build/v07-holdout/candidate
The two run directories must share the same immutable manifest and inputs.
"""
import argparse
from collections import Counter
from importlib import import_module
from importlib.util import module_from_spec, spec_from_file_location
import json
import math
from statistics import mean, median
from pathlib import Path

import check_unseen_tables as base


SUITES = dict(zip("ABCDEFGHIJLM", ("", "_extra", "_third", "_fourth", "_fifth", "_sixth",
                                  "_seventh", "_eighth", "_ninth", "_tenth", "_eleventh", "_twelfth")))
# K is matched by coordinates, independently of printed captions.
# Its runner and scoring live in check_external_scan_tables.py.
METRICS = ("matched", "structured", "shape", "span", "values", "negative_clear")


def scorer(letter):
    if letter in "AB":
        # The original A/B runners share global state at the CLI.
        spec = spec_from_file_location("_pair_score", base.__file__)
        module = module_from_spec(spec)
        spec.loader.exec_module(module)
        if letter == "B":
            labels = import_module("check_unseen_tables_extra")
            module.PAGES, module.SOURCES, module.VALUES = labels.PAGES, labels.SOURCES, {}
        return module
    return import_module("check_unseen_tables" + SUITES[letter]).suite


def table_number(suite, letter, stem, text):
    if letter == "E" and stem.startswith("aps-"):
        import check_unseen_tables_fifth as roman
        match = roman.ROMAN.match(text)
        return roman.INDEX[match[1].upper()] if match else None
    match = suite.CAPTION.match(text)
    return int(match[1]) if match else None


def overlap(reference, bounds):
    """Reference edges and Swift CGRect, in the same top-left PDF points."""
    x0, y0, x1, y1 = reference
    if not all(map(math.isfinite, reference)) or not (0 <= x0 < x1 and 0 <= y0 < y1):
        raise ValueError("invalid reference box")
    if not bounds:
        return 0.0
    (x, y), (width, height) = bounds
    if not all(map(math.isfinite, (x, y, width, height))) or width <= 0 or height <= 0:
        return 0.0
    dx = max(0, min(x + width, x1) - max(x0, x))
    dy = max(0, min(y + height, y1) - max(y0, y))
    intersection = dx * dy
    return intersection / ((x1 - x0) * (y1 - y0) + width * height - intersection)


def regions(suite, letter, stem, doc, reference):
    result = {}
    if doc.get("pageCount") == 1 and doc.get("ocrPageCount") == 1 and doc.get("ocrErrors") in ({}, []):
        for section in doc.get("sections", []):
            for item in section.get("blocks", []):
                block = item["block"]
                if block["kind"] == "table":
                    n = table_number(suite, letter, stem, block.get("text", ""))
                    # First occurrence only, as in the frozen scorer.
                    result.setdefault(str(n), block.get("bounds"))
    return {f"{stem}/T{n}": overlap(rect, result.get(n)) for n, rect in reference.items()}


def location_summary(scores):
    return {"count": len(scores), "mean": mean(scores.values()), "median": median(scores.values()),
            "at_0.5": sum(v >= 0.5 for v in scores.values()),
            "at_0.9": sum(v >= 0.9 for v in scores.values()), "tables": scores}


def successes(suite, stem, doc, letter):
    """Recover the identity of each point and cross-check the original totals."""
    totals = suite.score_page(stem, doc)
    points = {k: set() for k in METRICS}
    if totals["errors"]:
        return totals, points
    if totals["negative_clear"]:
        points["negative_clear"].add(stem)
    refs = suite.PAGES[stem]
    for section in doc.get("sections", []):
        for item in section.get("blocks", []):
            block = item["block"]
            if block["kind"] != "table":
                continue
            text = block.get("text", "")
            number = table_number(suite, letter, stem, text)
            key = f"{stem}/T{number}"
            if number not in refs or key in points["matched"]:
                continue
            points["matched"].add(key)
            one = dict(doc, sections=[{"blocks": [item]}])
            score = suite.score_page(stem, one)
            for k in ("structured", "shape", "span"):
                if score[k]:
                    points[k].add(key)
            if not score["span"]:
                continue
            rows = block["table"]["rows"]
            for r, expected in enumerate(suite.VALUES.get(stem, {}).get(number, ()), 2):
                if r > len(rows):
                    break
                for c, (cell, value) in enumerate(zip(rows[r - 1]["cells"], expected), 1):
                    if "".join(run["text"] for run in cell.get("runs", [])) == value:
                        points["values"].add(f"{key}/R{r}C{c}")
    for k in METRICS:
        if len(points[k]) != totals[k]:
            raise ValueError(f"identity check disagrees with frozen score for {stem} {k}")
    return totals, points


def stages(stem, refs, marks, boxes):
    """Record the earliest failed check, even for newly populated tables."""
    result = {}
    for number, ref in refs.items():
        key = f"{stem}/T{number}"
        if key not in marks["matched"]:
            stage = "missing"
        elif key in boxes and boxes[key] < 0.5:
            stage = "wrong_region"
        elif key not in marks["structured"]:
            stage = "crop_only"
        elif key not in marks["shape"]:
            stage = "wrong_shape"
        elif not ref.score_spans:
            stage = "shape_only"
        elif key not in marks["span"]:
            stage = "wrong_spans"
        else:
            stage = "correct_structure"
        result[key] = stage
    return result


def audit(letter, before, after, bounds=None):
    if before.resolve().parent != after.resolve().parent:
        raise ValueError("pair must share one input directory")
    suite = scorer(letter)
    manifest = suite.verify(before.parent)
    runs = [json.loads((path / "run.json").read_bytes()) for path in (before, after)]
    for run in runs:
        if run["manifest"] != manifest or set(run["files"]) != set(suite.PAGES):
            raise ValueError("changed manifest or incomplete page list")
    references = json.loads(bounds.read_bytes()) if bounds is not None else {}
    if bounds is not None:
        targets = {k: set(map(str, refs)) for k, refs in suite.PAGES.items() if refs}
        if not targets or targets != {k: set(v) for k, v in references.items()}:
            raise ValueError("bounds must cover every target exactly")
    boxes = [{}, {}]
    classifications = [{}, {}]
    new_incorrect = []
    totals = [Counter(), Counter()]
    wins = {k: [] for k in METRICS}
    losses = {k: [] for k in METRICS}
    changed, extra = [], {}
    for stem in suite.PAGES:
        observed = []
        for i, (path, run) in enumerate(zip((before, after), runs)):
            record = run["files"][stem]
            output = path / f"{stem}.json"
            doc = {}
            if not record["code"] and record["digest"]:
                if base.digest(output) != record["digest"]:
                    raise ValueError(f"changed output {output}")
                doc = json.loads(output.read_bytes())
            scores, marks = successes(suite, stem, doc, letter)
            if stem in references:
                boxes[i].update(regions(suite, letter, stem, doc, references[stem]))
            classifications[i].update(stages(stem, suite.PAGES[stem], marks, boxes[i]))
            totals[i].update(scores)
            observed.append((scores, marks))
        (a, x), (b, y) = observed
        new_incorrect.extend(sorted(key for key in y["structured"] - x["structured"]
                                    if classifications[1][key] not in {"shape_only", "correct_structure"}))
        if runs[0]["files"][stem]["digest"] != runs[1]["files"][stem]["digest"]:
            changed.append(stem)
        for k in METRICS:
            wins[k].extend(sorted(y[k] - x[k]))
            losses[k].extend(sorted(x[k] - y[k]))
        if a["extra"] != b["extra"]:
            extra[stem] = b["extra"] - a["extra"]
    report = dict(suite=letter, manifest=manifest, builds=[run["binary"] for run in runs],
                  before=totals[0], after=totals[1], wins=wins, losses=losses, extra_changes=extra, changed=changed)
    report["stages"] = [dict(Counter(c.values())) for c in classifications]
    report["stage_changes"] = {key: [stage, classifications[1][key]]
                               for key, stage in classifications[0].items() if stage != classifications[1][key]}
    report["new_incorrect_structures"] = new_incorrect
    if bounds is not None:
        report["bounds_digest"] = base.digest(bounds)
        report["iou"] = [location_summary(b) for b in boxes]
        report["lost_regions"] = [k for k, v in boxes[0].items() if v >= 0.5 > boxes[1][k]]
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=SUITES)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--bounds", type=Path, help="optional table edges in PDF points, keyed by page and table")
    parser.add_argument("--fail-on-loss", action="store_true", help="reject lost points, new extras or missed regions at IoU 0.5")
    args = parser.parse_args()
    result = audit(args.suite, args.before, args.after, args.bounds)
    print(json.dumps(result, sort_keys=True, indent=2))
    if args.fail_on_loss and (any(result["losses"].values()) or result["after"].get("errors")
                              or result.get("lost_regions")
                              or any(v > 0 for v in result["extra_changes"].values())):
        raise SystemExit(1)
