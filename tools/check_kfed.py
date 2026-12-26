#!/usr/bin/env python3
"""Score a raw --latex JSON export of the 10-page PMLR k-FED PDF.

Use the original document (SHA-256 531cf6bef0543e4613dd295d4391e37f5c4451f57c425907394bbe062961de48).
These checks do not read a PaperIoom package, corrected document or rendered Markdown.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import sys


# One-based page, approximate vertical center in PDF points, printed number, LaTeX.
# The two lines of the first corollary inequality share one display block.
DISPLAYS = [
    (3, 392, "1", r"\phi(\mathcal{T})=\sum^{k}_{j=1}\sum_{i\in T_{j}}\Vert A_{i}-\mu(T_{j})\Vert^{2}_{2}."),
    (3, 520, "2", r"\tilde{\Delta}_{r}:=\sqrt{k}\frac{\Vert A-C\Vert}{\sqrt{n_{r}}}."),
    (3, 650, "3", r"\Vert\mu_{r}-\mu_{s}\Vert_{2}\geq c(\tilde{\Delta}_{r}+\tilde{\Delta}_{s})."),
    (4, 240, None, r"\Vert\bar{A}_{i}-\mu_{r}\Vert_{2}-\Vert\bar{A}_{i}-\mu_{s}\Vert_{2}"
                  r"\geq(\frac{1}{\sqrt{n_{r}}}+\frac{1}{\sqrt{n_{s}}})\Vert A-C\Vert."),
    (4, 595, "4", r"\Delta_{r}=k'\frac{\Vert A-C\Vert}{\sqrt{n_{r}}},\quad\text{and}\quad"
                 r"\lambda=\sqrt{k'}(\frac{\Vert A-C\Vert}{\sqrt{n_{\min}}})."),
    (5, 400, None, r"T'_{r}=\{i:A^{(z)}_{i}\in U^{(z)}_{s}\quad\text{and}\quad"
                  r"\theta^{(z)}_{s}\in\tau_{r},z\in[Z],s\in[k^{(z)}]\}."),
    (5, 196, None, r"\Vert\mu(T_{r})-\mu(T_{s})\Vert_{2}\geq c\sqrt{m_{0}}(\Delta_{r}+\Delta_{s})."),
    (5, 240, None, r"\Vert\mu(T_{r})-\mu(T_{s})\Vert_{2}\geq 10\sqrt{m_{0}}\lambda."),
    (5, 631, None, r"\begin{gathered}\Vert\mu_{r}-\mu_{s}\Vert_{2}\geq c\sqrt{m_{0}k}"
                  r"(\frac{\Vert A-C\Vert}{\sqrt{n_{r}}}+\frac{\Vert A-C\Vert}{\sqrt{n_{s}}})"
                  r"\\=c\sqrt{m_{0}}(\Delta_{r}+\Delta_{s}).\end{gathered}"),
    (5, 710, None, r"\Vert\mu_{r}-\mu_{s}\Vert_{2}\geq 10\sqrt{m_{0}}k^{\frac{1}{4}}"
                  r"(\frac{\Vert A-C\Vert}{\sqrt{n_{r}}}+\frac{\Vert A-C\Vert}{\sqrt{n_{s}}})."),
    (6, 394, None, r"\Vert\mu_{r}-\mu_{s}\Vert_{2}\geq\frac{c\sqrt{km_{0}}\sigma_{\max}}{\sqrt{w_{\min}}}"
                  r"\operatorname{polylog}(\frac{d}{w_{\min}})."),
    (6, 464, None, r"\Vert\mu_{r'}-\mu_{s'}\Vert_{2}\geq\frac{c\sqrt{m_{0}}k^{\frac{1}{4}}\sigma_{\max}}"
                  r"{\sqrt{w_{\min}}}\operatorname{polylog}(\frac{d}{w_{\min}})."),
]

HEADINGS = [
    (2, "1. Introduction"), (2, "2. Background and Related Work"),
    (2, "3. k-FED: Preliminaries and Main Results"), (3, "3.1. Centralized k-means"),
    (3, "3.2. k-FED: Method and Main Result"), (2, "4. Applications and Experiments"),
    (3, "4.1. Separating Mixture of Gaussians"), (3, "4.2. Empirical Evaluation on Real Data"),
    (4, "4.2.1. PROPERTIES OF k-FED"), (4, "4.2.2. APPLICATIONS OF k-FED"),
    (2, "5. Conclusion"), (2, "6. Acknowledgements"), (2, "References"),
]

TABLES = {
    "table-1": [
        ["Parameters", "Accuracy"],
        ["(d=100,k=16,m_{0}=5,c=100)", r"100.00\pm 0.00"],
        ["(d=100,k=64,m_{0}=5,c=100)", r"98.82\pm 0.70"],
        ["(d=300,k=64,m_{0}=5,c=100)", r"99.27\pm 0.73"],
        ["(d=300,k=100,m_{0}=5,c=100)", r"98.40\pm 0.80"],
        ["(d=300,k=16,m_{0}=5,c=100)", r"100.00\pm 0.00"],
    ],
    "table-2": [
        ["", "Global", "IFCA", "k-FED"],
        ["100 devices (k'=1)", "95.0", "98.0", "98.0"],
        ["200 devices (k'=1)", "94.5", "97.2", "97.8"],
        ["100 devices (k'=2)", "95.3", "95.6", "97.1"],
        ["200 devices (k'=2)", "94.5", "95.1", "96.4"],
    ],
}


def tokens(tex):
    # Ignore spacing, never conflate a command with subsequent letters.
    return re.findall(r"\\[a-zA-Z]+|\\.|[^\s]", tex)


def center(region):
    (_, y), (_, h) = region["bounds"]
    return region["pageIndex"] + 1, y + h / 2


def render_cell(cell, formulas):
    raw = "".join(run["text"] for run in cell["runs"]).encode("utf-16-le")
    cursor, output = 0, ""
    for item in formulas:
        start, end = item["start"] * 2, (item["start"] + item["length"]) * 2
        if not cursor <= start < end <= len(raw):
            raise ValueError("Invalid cell range")
        output += raw[cursor:start].decode("utf-16-le") + item["latex"]
        cursor = end
    return output + raw[cursor:].decode("utf-16-le")


def check_ranges(text, formulas):
    raw = text.encode("utf-16-le")
    spans = [span for f in formulas for span in [f, *f.get("detached", [])]]
    cursor = 0
    for span in sorted(spans, key=lambda value: value["start"]):
        start = 2 * span["start"]
        end = start + 2 * span["length"]
        if not cursor <= start < end <= len(raw):
            return False
        try:
            raw[start:end].decode("utf-16-le")
        except UnicodeDecodeError:
            return False
        cursor = end
    return True


def check(article):
    sections = article["sections"]
    blocks = {(s, b): entry for s, section in enumerate(sections)
              for b, entry in enumerate(section.get("blocks", []))}
    objects = {entry["identifier"]: entry["block"] for entry in blocks.values() if "identifier" in entry}
    formulas = article.get("formulas", {})
    displays = formulas.get("display", [])
    found = correct = 0
    failures = []
    for page, y, number, expected in DISPLAYS:
        matches = [g for g in displays if center(g["region"])[0] == page and abs(center(g["region"])[1] - y) < 10]
        if len(matches) != 1:
            failures.append(f"p.{page} y={y}: {len(matches)} matching displays")
            continue
        found += 1
        group = matches[0]
        block = blocks[group["sectionIndex"], group["blockIndex"]]
        values = group["formulas"]
        if (block["block"]["kind"] == "equation" and block["region"] == group["region"]
                and len(values) == 1 and values[0].get("number") == number
                and tokens(values[0]["latex"]) == tokens(expected)):
            correct += 1
        else:
            failures.append(f"p.{page} y={y}: incorrect transcription, tag or source")
    print(f"Displays: {found}/{len(DISPLAYS)} located, {correct}/{len(DISPLAYS)} token matches")
    if len(displays) != len(DISPLAYS):
        failures.append(f"Expected {len(DISPLAYS)} displays, found {len(displays)}")
    headings = [(s.get("level"), s["heading"]["text"]) for s in sections if "heading" in s]
    if headings != HEADINGS:
        failures.append("Incorrect heading sequence or levels")
    for label, count in [("algorithm-1", 5), ("algorithm-2", 8)]:
        steps = objects.get(label, {}).get("algorithmLines", [])
        if [x.get("label") for x in steps] != [f"{n}:" for n in range(1, count + 1)]:
            failures.append(f"Incorrect steps for {label}")
    kinds = Counter(entry["block"]["kind"] for entry in blocks.values())
    for kind, count in [("figure", 4), ("table", 2), ("algorithm", 2), ("equation", 12)]:
        if kinds[kind] != count:
            failures.append(f"Expected {count} {kind} blocks, found {kinds[kind]}")
    if any(f"figure-{i}" not in objects for i in range(1, 5)) or objects.get("figure-1", {}).get("bounds", [[0, 0]])[0][1] < 225:
        failures.append("Incorrect figure labels or chart includes table")
    cells = {}
    for item in formulas.get("tableCells", []):
        entry = blocks[item["sectionIndex"], item["blockIndex"]]
        key = entry["identifier"], item["rowIndex"], item["cellIndex"]
        cell = entry["block"]["table"]["rows"][item["rowIndex"]]["cells"][item["cellIndex"]]
        if (key in cells or item["region"]["pageIndex"] != entry["region"]["pageIndex"]
                or item["region"]["bounds"] != cell["bounds"]
                or not check_ranges("".join(run["text"] for run in cell["runs"]), item["formulas"])):
            failures.append(f"Invalid table formula source {key}")
        cells[key] = item["formulas"]
    for name, expected in TABLES.items():
        table = objects.get(name, {}).get("table", {})
        actual = [[render_cell(cell, cells.get((name, r, c), [])) for c, cell in enumerate(row["cells"])]
                  for r, row in enumerate(table.get("rows", []))]
        if actual != expected or table["rows"][0]["role"] != "header":
            failures.append(f"Incorrect caption link, structure or cell text for {name}")
    for group in formulas.get("inline", []):
        src = group["source"]
        if src["kind"] == "abstract":
            owner = article["frontMatter"]["abstract"]
        elif src["kind"] == "footnote":
            owner = article["footnotes"][src["footnoteIndex"]]
        else:
            owner = blocks[src["sectionIndex"], src["blockIndex"]]["block"]
            if src["kind"] == "algorithmLine":
                owner = owner["algorithmLines"][src["algorithmLineIndex"]]
        if not check_ranges(owner["text"], group["formulas"]):
            failures.append(f"Invalid inline formula offsets in {src}")
    inline = [tokens(f["latex"]) for g in formulas.get("inline", []) for f in g["formulas"]]
    for expected in ["(k')", r"(k'\leq\sqrt{k})", r"A\in\mathbb{R}^{n\times d}", r"\Omega(k^{\frac{1}{4}})",
                     r"\sqrt{k}\binom{\sqrt{k}}{2}", "k'=1", "k'=2"]:
        if tokens(expected) not in inline:
            failures.append(f"Missing inline {expected}")
    for failure in failures:
        print(failure, file=sys.stderr)
    return not failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", type=Path)
    args = parser.parse_args()
    sys.exit(0 if check(json.loads(args.export.read_text(encoding="utf-8"))) else 1)
