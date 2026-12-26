#!/usr/bin/env python3
"""Evaluate complete equation regions on a local single-page OpenDataLoader benchmark."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess


# Hand-checked regressions. The corpus itself only supplies rectangles.
# For unnumbered displays the second entry is the vertical center in points.
FORMULAS = {
    "01030000000032.pdf": [(1, 420, r"\frac{d}{dt}\frac{\partial L}{\partial\dot{q}}"
                                    r"-\frac{\partial L}{\partial q}=0.")],
    "01030000000142.pdf": [(1, 366, r"\int^{\pi}_{0}\sqrt{1+\cos^{2}x}dx.")],
    "01030000000145.pdf": [
        (1, 520, r"\frac{1}{\sqrt{w}}=\frac{\ln(Re\sqrt{w})+14-\frac{5.6}{k}}{k},"),
        (1, "4.1", r"\lim_{n\to\infty}\frac{|p-p_{n+1}|}{|p-p_{n}|^{\alpha}}=\lambda,"),
    ],
}


def iou(a, b):
    def area(box):
        return max(0, box[2] - box[0]) * max(0, box[3] - box[1])
    shared = area((max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])))
    return shared / (area(a) + area(b) - shared) if shared else 0


def matches(expected, found):
    # Maximum one-to-one matching, so a merged block never counts twice.
    candidates = [[j for j, p in enumerate(found) if iou(g, p) >= .5] for g in expected]
    owner = {}

    def assign(i, visited):
        for j in candidates[i]:
            if j in visited:
                continue
            visited.add(j)
            if j not in owner or assign(owner[j], visited):
                owner[j] = i
                return True
        return False

    return sum(assign(i, set()) for i in range(len(expected)))


def evaluate(reference, article, *, body=False):
    if len(article["pages"]) != 1:
        raise ValueError("expected one page per document")
    width, height = article["pages"][0]["size"]
    expected, found = [], []
    for element in reference["elements"]:
        if element["category"] == "Equation":
            xs = [p["x"] * width for p in element["coordinates"]]
            ys = [p["y"] * height for p in element["coordinates"]]
            expected.append((min(xs), min(ys), max(xs), max(ys)))
    for section in article.get("sections", []):
        for block in section.get("blocks", []):
            if block["block"]["kind"] == "equation":
                bounds = block["region"]["bounds"]
                if body and block["block"].get("equationBodyBounds") is not None:
                    (left, top), (width, height) = bounds
                    bounds = block["block"]["equationBodyBounds"]
                    (x, y), (w, h) = bounds
                    if not (w > 0 and h > 0 and x >= left - 1e-6 and y >= top - 1e-6
                            and x + w <= left + width + 1e-6 and y + h <= top + height + 1e-6):
                        raise ValueError(f"invalid equation selection in {article.get('sourceFileName')}")
                (x, y), (w, h) = bounds
                found.append((x, y, x + w, y + h))
    return len(expected), len(found), matches(expected, found)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("corpus", type=Path)
    parser.add_argument("exports", type=Path)
    parser.add_argument("--engine", type=Path, help="run the executable and replace JSON in exports")
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--body", action="store_true", help="use the expression selection when available")
    parser.add_argument("--check-formulas", action="store_true", help="also verify four transcribed expressions")
    args = parser.parse_args()
    data = json.loads((args.corpus / "ground-truth/reference.json").read_text())
    if args.check_formulas and not FORMULAS.keys() <= data.keys():
        parser.error("the local corpus is missing one or more transcription examples")
    if args.engine:
        args.exports.mkdir(exist_ok=True, parents=True)

    def score(name):
        if Path(name).name != name or not name.endswith(".pdf"):
            raise ValueError("expected PDF basenames")
        output = args.exports / (Path(name).stem + ".json")
        if args.engine:
            options = []
            if args.check_formulas and name in FORMULAS:
                options = ["--latex", "--math-ocr-root", str(Path(__file__).resolve().parents[1])]
            subprocess.run([str(args.engine.resolve()), str(args.corpus / "pdfs" / name),
                            "--no-ocr", "--jobs", "1", "--overwrite", *options, "-o", str(output)],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        return evaluate(data[name], json.loads(output.read_text()), body=args.body)

    with ThreadPoolExecutor(max_workers=3) as workers:
        results = list(workers.map(score, data))
    if args.verbose:
        for name, (ref, count, hits) in zip(data, results):
            if ref or count:
                print(f"{name}  annotated {ref}  detected {count}  matches {hits}")
    ref, count, hits = map(sum, zip(*results))
    mode = "body selection" if args.body else "complete region"
    print(f"{mode}, {len(data)} pages, {sum(n > 0 for n, _, _ in results)} with equations")
    print(f"IoU >= 0.5  matched {hits}  annotated {ref}  predicted {count}  "
          f"recall {hits/max(1, ref):.1%}  precision {hits/max(1, count):.1%}")
    if args.check_formulas:
        from check_scholarly import match_math
        errors = []
        for name, cases in FORMULAS.items():
            article = json.loads((args.exports / Path(name).with_suffix(".json")).read_text())
            match_math(name, article, errors, display_cases=cases)
        if errors:
            raise SystemExit("\n".join(errors))
        print(f"Verified {sum(map(len, FORMULAS.values()))} hand-transcribed expressions")


if __name__ == "__main__":
    main()
