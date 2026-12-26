#!/usr/bin/env python3
"""Check end-to-end exports of the TeX fixture, optionally including JOS 006771."""
import argparse
import json
from pathlib import Path
import sys

from check_scholarly import check_links, match_math

# Compare ordered tokens. Match the original hierarchy, including the scope
# of the exponent outside the parentheses and the 2 inside each denominator.
FIXTURE = [
    r"p_{i}=\frac{\exp(\bar{z}_{i}/\tau)}{1+\sum_{k\ne i}\exp(\bar{z}_{k}/\tau)}",
    r"s=\left(\frac{u_{i}}{\Vert u_{i}\Vert_{2}}\right)^{T}"
    r"\left(\frac{v_{j}}{\Vert v_{j}\Vert_{2}}\right)",
    r"d=\frac{x-\mu}{\sqrt{\frac{a+b}{n}+\epsilon}}",
    r"r=\frac{\frac{a}{b}+\frac{c}{d}}{1+\frac{x}{y}}",
    r"V=\sum^{N}_{k=1}\frac{(x_{k}-\mu)^{2}}{N-1}",
    r"P=\begin{pmatrix}a_{i}&b_{i}\\c_{j}&d_{j}\end{pmatrix}",
    r"w_{D^{s}_{i}}=\alpha_{t+1}+\beta_{t-1}",
    r"B=\begin{bmatrix}1&0&-1\\0&2&0\\-1&0&1\end{bmatrix}",
]

# One-based PDF page and printed equation number. Preserve the source's
# uppercase S in (11) and the explicit multiplication dot in its last term.
PAPER = [
    (5, "1", r"\operatorname{arg\,min}_{\boldsymbol{\Psi}}E_{\mathcal{T}_{i}\in\mathbf{D}^{meta}_{train}}"
             r"[\mathcal{L}(\mathbf{D}^{i}_{test}|\mathbf{D}^{i}_{train},\boldsymbol{\Psi})]+\mathcal{R}(\boldsymbol{\Psi})"),
    (6, "2", r"\boldsymbol{\Theta}\gets\operatorname{arg\,min}_{\boldsymbol{\Theta}}"
             r"\mathbb{E}_{(\mathbf{x},y)\in\mathbf{D}_{base}}[\mathcal{L}^{ce}(\mathbf{w}^{T}_{b}"
             r"f^{GAP}_{\theta}(\mathbf{x}),y)]+\mathcal{R}(\boldsymbol{\Theta})"),
    (6, "3", r"\mathcal{L}^{ce}=-\log(p_{y}(\mathbf{x}))"),
    (7, "4", r"c^{q}=\operatorname{arg\,max}_{c\in(1,2,...,N)}p_{c}(\mathbf{x}^{q})"),
    (7, "5", r"p_{c}(x^{q})=\frac{\exp(\bar{f}^{T}_{c}\bar{f}^{q}/\tau)}"
             r"{\exp(\bar{f}^{T}_{c}\bar{f}^{q}/\tau)+\sum_{j\in(1,2,...,N),j\ne c}\exp(\bar{f}^{T}_{j}\bar{f}^{q}/\tau)}"),
    (7, "6", r"\mathcal{L}(\mathbf{D}^{i}_{test}|\mathbf{D}^{i}_{train},\boldsymbol{\Psi})="
             r"-\frac{1}{N_{q}}\sum_{\mathbf{x}^{q}\in\mathbf{D}^{i}_{test}}\log p_{y}(\mathbf{x}^{q})"),
    (7, "7", r"\mathbf{F}^{s}=[\mathbf{V}^{s},\mathbf{T}^{s}]"),
    (7, "8", r"r_{ij}=\left(\frac{\mathbf{F}^{s}_{i}}{\Vert\mathbf{F}^{s}_{i}\Vert_{2}}\right)^{T}"
             r"\left(\frac{\mathbf{F}^{q}_{j}}{\Vert\mathbf{F}^{q}_{j}\Vert_{2}}\right)"),
    (8, "9", r"\mathbf{r}^{s}=(\mathbf{r}^{s}_{1},\mathbf{r}^{s}_{2},...,\mathbf{r}^{s}_{m}),m=h\times w"),
    (8, "10", r"\mathbf{A}^{s}=(A^{s}_{1},A^{s}_{2},...,A^{s}_{m})"),
    (8, "11", r"A^{S}_{i}=\frac{\exp(\mathbf{w}^{T}\mathbf{r}^{s}_{i}/\tau)}"
              r"{\exp(\mathbf{w}^{T}\mathbf{r}^{s}_{i}/\tau)+\sum_{j\in(1,2,...,m),j\ne i}"
              r"\exp(\mathbf{w}^{T}\cdot\mathbf{r}^{s}_{j}/\tau)}"),
    (8, "12", r"\begin{gathered}\mathbf{f}^{s}=GAP((1+\mathbf{A}^{s})\odot\mathbf{V}^{s})"
              r"\\\mathbf{f}^{q}=GAP((1+\mathbf{A}^{q})\odot\mathbf{V}^{q})\end{gathered}"),
    (8, "13", r"\begin{gathered}\mathbf{v}_{\mathbf{x},aligned}=g_{\sigma}(f^{GAP}_{\theta}(\mathbf{x}))"
              r"\\\mathbf{t}_{y,aligned}=g_{\varphi}(Word2Vec(y))\end{gathered}"),
    (8, "14", r"\boldsymbol{\Phi}\gets\operatorname{arg\,min}_{\boldsymbol{\Phi}}\mathbb{E}_{(\mathbf{x},y)\in"
              r"\mathbf{D}_{base}}[\mathcal{L}^{ce}(\mathbf{t}^{T}_{aligned}\mathbf{v}_{\mathbf{x},aligned},y)]"),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Contains cm.json and tx.json from Tests/Fixtures/ComplexMath.tex")
    parser.add_argument("--with-paper", action="store_true", help="Also check software.json from the JOS paper")
    parser.add_argument("--markdown", action="store_true", help="Verify the matching --backlinks Markdown files")
    args = parser.parse_args()
    errors = []
    fixture = [(1, str(i), tex) for i, tex in enumerate(FIXTURE, 1)]
    cases = {"cm": fixture, "tx": fixture}
    if args.with_paper:
        cases["software"] = PAPER
    for name, examples in cases.items():
        data = json.loads((args.directory / (name + ".json")).read_text(encoding="utf-8"))
        score = match_math(name, data, errors, display_cases=examples)
        groups = data["formulas"]["display"]
        fallbacks = sum(not group["formulas"] for group in groups)
        if fallbacks or sum(len(g["formulas"]) for g in groups) != len(examples):
            errors.append(f"{name}: unexpected display count or source fallback")
        markdown = (args.directory / (name + ".md")).read_text(encoding="utf-8") if args.markdown else None
        check_links(name, data, markdown, errors)
        print(f"{name} display {score['display']}/{score['display_total']}, source fallbacks {fallbacks}")
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
