#!/usr/bin/env python3
"""Generate image-only paper pages or verify numbered displays in their raw CLI exports."""
import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re

from check_kfed import DISPLAYS
from check_scanned_math import render


# These are specific editions. Avoid silently scoring a different page after a PDF update.
SOURCES = {
    "adam": "eab9c73ae2ceda884b94830bda99312254bac4806f6c9f045cbab90721ecda31",
    "attention": "d87d482d5ae7960e2e43d7dd6d21377e60e73e8fce1bf2a01aff7aca8a08c537",
    "kfed": "531cf6bef0543e4613dd295d4391e37f5c4451f57c425907394bbe062961de48",
}

# Printed label -> (approximate vertical center in points, reference TeX).
PAGES = {
    "adam-3": {
        "1": (500, r"v_t=(1-\beta_2)\sum_{i=1}^t\beta_2^{t-i}\cdot g_i^2"),
        "2": (582, r"\mathbb{E}[v_t]=\mathbb{E}\left[(1-\beta_2)\sum_{i=1}^t\beta_2^{t-i}\cdot g_i^2\right]"),
        "3": (616, r"=\mathbb{E}[g_t^2]\cdot(1-\beta_2)\sum_{i=1}^t\beta_2^{t-i}+\zeta"),
        "4": (640, r"=\mathbb{E}[g_t^2]\cdot(1-\beta_2^t)+\zeta"),
    },
    "attention-4": {"1": (412, r"\mathrm{Attention}(Q,K,V)=\mathrm{softmax}(\frac{QK^T}{\sqrt{d_k}})V")},
    "attention-5": {"2": (510, r"\mathrm{FFN}(x)=\max(0,xW_1+b_1)W_2+b_2")},
    "attention-7": {"3": (571, r"lrate=d_{\mathrm{model}}^{-0.5}\cdot\mathrm{min}("
                               r"step\_num^{-0.5},step\_num\cdot warmup\_steps^{-1.5})")},
    **{f"kfed-{page}": {n: (y, ref) for p, y, n, ref in DISPLAYS if p == page and n}
       for page in (3, 4)},
}


def generate(directory, corpus, kfed, dpi):
    import pypdfium2 as pdf

    directory.mkdir(parents=True, exist_ok=True)
    for name, digest in SOURCES.items():
        src = kfed if name == "kfed" and kfed else corpus / f"{name}.pdf"
        if hashlib.sha256(src.read_bytes()).hexdigest() != digest:
            raise ValueError(f"unexpected edition of {src}, expected SHA-256 {digest}")
        with closing(pdf.PdfDocument(src)) as doc:
            for key in PAGES:
                paper, page = key.rsplit("-", 1)
                if paper != name:
                    continue
                target = directory / f"{key}.pdf"
                with closing(doc[int(page) - 1].render(scale=dpi / 72, grayscale=True)) as bitmap:
                    bitmap.to_pil().save(target, format="PDF", resolution=dpi, quality=95)
                with closing(pdf.PdfDocument(target)) as scan:
                    if scan[0].get_textpage().count_chars():
                        raise ValueError(f"unexpected text layer in {target}")


def read_page(doc, key, errors, *, answers=None, unscored=None):
    if answers is None:
        answers = PAGES[key]
    if doc["pageCount"] != 1 or doc["ocrPageCount"] != 1 or doc["ocrErrors"]:
        errors.append(f"{key} expected one successful page OCR")
    found = {}
    for group in doc["formulas"]["display"]:
        block = doc["sections"][group["sectionIndex"]]["blocks"][group["blockIndex"]]["block"]
        tags = [n["value"] for n in block.get("equationNumbers", [])]
        formulas = group["formulas"]
        if not tags and not any(f.get("number") for f in formulas):
            if None not in answers:
                if unscored is not None:
                    unscored.append((key, "transcribed" if formulas else "source"))
                continue
            tags = [None]
        if len(tags) != 1 or tags[0] not in answers or tags[0] in found:
            errors.append(f"{key} unexpected or repeated tags {tags}")
            continue
        number = tags[0]
        if formulas and (len(formulas) != 1 or formulas[0].get("number") != number or not formulas[0]["latex"]):
            errors.append(f"{key} ({number}) invalid formula/label pairing")
            continue
        region = group["region"]
        (_, top), (width, height) = region["bounds"]
        y = answers[number][0]
        if (region["pageIndex"] != 0 or min(width, height) <= 0 or abs(top + height / 2 - y) > 10
                or not top <= y <= top + height):
            errors.append(f"{key} ({number}) misplaced source region {region}")
            continue
        found[number] = formulas[0]["latex"] if formulas else ""
    if list(found) != list(answers):
        errors.append(f"{key} labels in reading order {list(found)}, expected {list(answers)}")
    return found


def references(key, number, ref):
    if number is None:
        # Attach the norm index to the entire paired delimiter, as printed.
        paired = re.sub(r"\\Vert(.+?)\\Vert", r"\\left\\|\1\\right\\|", ref)
        return {ref, paired}
    if (key, number) == ("kfed-4", "4"):
        # Both spellings print upright 'and' and 'min'. Keep this equivalence local.
        return {ref.replace(r"\text{and}", word).replace(r"\min", sub)
                for word in (r"\text{and}", r"\mathrm{and}") for sub in (r"\min", r"\mathrm{min}")}
    return {ref}


def check(directory, bundle, max_source, kfed_inequality=False):
    errors, pairs, unscored = [], [], []
    for key, answers in PAGES.items():
        if kfed_inequality and key == "kfed-4":
            extra = {None: (y, ref) for p, y, n, ref in DISPLAYS if p == 4 and n is None}
            answers = {**extra, **answers}
        doc = json.loads((directory / f"{key}.json").read_text())
        found = read_page(doc, key, errors, answers=answers, unscored=unscored)
        for number, (_, ref) in answers.items():
            pairs.append((key, number, references(key, number, ref), found.get(number)))
    values = {v for _, _, refs, actual in pairs for v in (*refs, actual) if v}
    trees = render(sorted(values), bundle, keep_variants=True)
    good = source = missed = wrong = 0
    for key, number, refs, actual in pairs:
        if not all(trees[v] for v in refs):
            raise ValueError(f"invalid reference in {key} ({number})")
        if actual is None:
            missed += 1
        elif not actual:
            source += 1
            print(f"{key} ({number}) source fallback")
        elif any(trees[actual] == trees[v] for v in refs):
            good += 1
        else:
            wrong += 1
            errors.append(f"{key} ({number}) unexpected transcription {actual}")
    print(f"Matching {good}/{len(pairs)}  source {source}  incorrect {wrong}  missed {missed}")
    for key, status in unscored:
        print(f"Outside reference set  {key}  unnumbered  {status}")
    if source > max_source:
        errors.append(f"Source fallback count {source} exceeds the limit of {max_source}.")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    op = parser.add_mutually_exclusive_group(required=True)
    op.add_argument("--generate", type=Path, metavar="CORPUS", help="directory containing the original PDFs")
    op.add_argument("--katex", type=Path, metavar="BUNDLE", help="path to the reader's katex.min.js")
    parser.add_argument("--kfed", type=Path, help="override the input path to kfed.pdf")
    parser.add_argument("--dpi", type=int, default=216)
    parser.add_argument("--max-source", type=int, default=0)
    parser.add_argument("--kfed-inequality", action="store_true",
                        help="also require the unnumbered inequality on page 4 of k-FED")
    args = parser.parse_args()
    if args.dpi <= 0 or args.max_source < 0:
        parser.error("expected positive dpi and nonnegative max-source")
    if args.generate:
        generate(args.directory, args.generate, args.kfed, args.dpi)
    else:
        check(args.directory, args.katex, args.max_source, args.kfed_inequality)
