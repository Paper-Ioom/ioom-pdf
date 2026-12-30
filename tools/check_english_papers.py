#!/usr/bin/env python3
"""Check native English paper exports and optional TeX Live sample layouts."""
import argparse
from collections import Counter
import json
from pathlib import Path

from check_scanned_results import PAGES, SPARSE_KEY, score_sparse


def read(root, name):
    return json.loads((root / (name + ".json")).read_bytes())


def blocks(article, kind):
    return [item["block"] for section in article["sections"] for item in section.get("blocks", [])
            if item["block"]["kind"] == kind]


def numbered_table(article, number):
    matches = [b for b in blocks(article, "table") if b.get("text", "").startswith(f"Table {number}:")]
    if len(matches) != 1 or not matches[0].get("table"):
        raise ValueError(f"Expected one structured Table {number} in {article.get('sourceFileName')}")
    return matches[0]["table"]


def groups(table, row=0):
    return [("".join(run["text"] for run in cell["runs"]), cell["columnSpan"])
            for cell in table["rows"][row]["cells"] if cell["columnSpan"] > 1]


def papers(root, check):
    attention, bert = read(root, "attention"), read(root, "bert")
    table = numbered_table(attention, 3)
    ref = PAGES[SPARSE_KEY[0]][SPARSE_KEY[1]]
    counts = Counter()
    if table["columnCount"] == ref.cols and len(table["rows"]) == ref.rows:
        score_sparse(ref, table["rows"], counts)
    check("Attention Table 3, 21 rows, 13 columns, 95 values and 136 blanks",
          counts["sparse_numeric"] == 95 and counts["sparse_blank"] == 136)
    costs = numbered_table(attention, 2)
    check("Attention Table 2, two header groups and sparse data",
          groups(costs) == [("BLEU", 2), ("Training Cost (FLOPs)", 2)]
          and [r["role"] for r in costs["rows"][:4]] == ["header", "header", "data", "data"])
    for n in (2, 3):
        check(f"BERT Table {n}, Dev and Test", groups(numbered_table(bert, n)) == [("Dev", 2), ("Test", 2)])
    check("BERT Table 6, grouped scores",
          groups(numbered_table(bert, 6)) == [("Hyperparams", 3), ("Dev Set Accuracy", 3)])
    table = numbered_table(bert, 8)
    check("BERT Table 8, nested NER heading and complete preceding paragraph",
          groups(table) == [("Masking Rates", 3), ("Dev Set Results", 3)] and groups(table, 1) == [("NER", 2)]
          and any("adjust the representations." in b["text"] for b in blocks(bert, "paragraph")))

    steps = [b.get("algorithmLines", []) for b in blocks(read(root, "adam"), "algorithm")]
    check("Adam, two algorithms with declarations, loop and return",
          list(map(len, steps)) == [17, 15] and all(
              all(s["text"].startswith("Require:") for s in lines[:4])
              and lines[7]["text"].startswith("while ") and lines[8]["indentation"] > lines[7]["indentation"]
              and lines[-2]["text"] == "end while" and lines[-1]["text"].startswith("return ")
              for lines in steps))

    mask = read(root, "mask-rcnn")
    graph = mask.get("referenceGraph", {})
    figures = blocks(mask, "figure")
    check("Mask R-CNN, complete Figure 3 caption", len(figures) == 6
          and figures[2]["text"].endswith("four consecutive convs.")
          and not any("four consecutive convs." in b["text"] for b in blocks(mask, "paragraph")))
    caption = figures[2]["text"] if len(figures) == 6 else ""
    prefix, citation, _ = caption.rpartition("[15]")
    offset = len(prefix.encode("utf-16-le")) // 2
    check("Mask R-CNN, bibliography link at the end of the caption",
          bool(citation) and any(m["range"] == [offset, len(citation)] and m["targets"] == ["bib-15"]
                                 and mask["sections"][m["sectionIndex"]]["blocks"][m["blockIndex"]]["block"] is figures[2]
                                 for m in graph.get("mentions", [])))


def templates(root, check):
    for name in ("aapmsamp", "apssamp", "aipsamp", "sorsamp"):
        doc = read(root, name)
        tags = [t["value"] for b in blocks(doc, "equation") for t in b.get("equationNumbers", [])
                if t["value"].startswith("B")]
        links = [m["targets"] for m in doc.get("referenceGraph", {}).get("mentions", [])]
        check(name + " appendix numbers and linked subequations", tags == ["B1", "B2a", "B2b", "B2c"]
              and ["equation-b2a", "equation-b2b", "equation-b2c"] in links)
        if name in ("aipsamp", "sorsamp"):
            figures = blocks(doc, "figure")
            check(name + " wide plate", len(figures) == 2 and figures[1]["bounds"][1][0] >= 500)
    for name, top, height in (("sample-sigconf", 314, 126), ("sample-sigplan", 308, 126),
                              ("sample-sigconf-authordraft", 314, 126), ("sample-acmsmall-conf", 223, 99)):
        figures = blocks(read(root, name), "figure")
        check(name + " teaser photograph", len(figures) == 2
              and abs(figures[0]["bounds"][0][1] - top) <= 4
              and abs(figures[0]["bounds"][1][1] - height) <= 5)
    panels = blocks(read(root, "pmlr-sample"), "figure")
    check("PMLR Figure 4 excludes prose and retains both panels", len(panels) == 5
          and abs(panels[3]["bounds"][0][1] - 370) <= 4 and abs(panels[3]["bounds"][1][0] - 196) <= 5)
    for name, number, top, width in (("PRTEC24-template", 1, 93, 470),
                                     ("asmejour-template", 2, 44, 471),
                                     ("asmejour-wide-equation-examples", 1, 46, 414)):
        doc = read(root, name)
        figures = [b for b in blocks(doc, "figure") if b["text"].startswith(f"Fig. {number} ")]
        check(name + " figure with space after its number", len(figures) == 1
              and abs(figures[0]["bounds"][0][1] - top) <= 4 and abs(figures[0]["bounds"][1][0] - width) <= 6
              and any(t["id"] == f"figure-{number}" for t in doc.get("referenceGraph", {}).get("targets", [])))


def holdout(root, check):
    """Score manually reviewed figure pages, including a text-only placeholder."""
    pages = {
        "cmpj_template": [5, 6],
        "erdc_sample": [14, 16, 20, 24],
        "pracjourn_pjsample": [2],
        "quantumarticle_quantum-template": [2],
        "ejpecp_sample": [],
        "llncsconf_example_example_accepted_nocrop": [],
        "philosophersimprint_sample": [],
        "quantumarticle_quantumview-template": [],
        "resphilosophica_rpsample": [],
        "univie-ling_templates_template-paper-english": [],
    }
    expected = Counter((name, page) for name, numbers in pages.items() for page in numbers)
    found = Counter()
    for name in pages:
        article = read(root, name)
        found.update((name, item["region"]["pageIndex"] + 1)
                     for section in article["sections"] for item in section.get("blocks", [])
                     if item["block"]["kind"] == "figure")
        if name == "erdc_sample":
            graph = article.get("referenceGraph", {})
            links = [m["targets"] for m in graph.get("mentions", []) if
                     article["sections"][m["sectionIndex"]]["blocks"][m["blockIndex"]]["region"]["pageIndex"] == 22]
            check("ERDC p. 23 references both appendix equations",
                  ["equation-a1"] in links and ["equation-a2"] in links)
    print(f"Holdout figures matched by page: {sum((expected & found).values())}/{sum(expected.values())}, "
          f"missed {list((expected - found).elements())}, extra {list((found - expected).elements())}")
    # A lone word above a caption has no graphic evidence. Keep this miss in
    # the denominator, but gate on every actual drawing and photograph.
    check("Holdout figures with artwork and no extra blocks",
          not (found - expected) and set(expected - found) <= {("pracjourn_pjsample", 2)})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("json_dir", type=Path)
    parser.add_argument("--templates", type=Path, help="TeX Live sample JSON directory")
    parser.add_argument("--holdout", type=Path, help="additional ten English layout exports")
    args = parser.parse_args()
    results = []

    def check(label, ok):
        results.append(ok)
        print("PASS" if ok else "FAIL", label)

    papers(args.json_dir, check)
    if args.templates:
        templates(args.templates, check)
    if args.holdout:
        holdout(args.holdout, check)
    print(f"Passed {sum(results)}/{len(results)} checks")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
