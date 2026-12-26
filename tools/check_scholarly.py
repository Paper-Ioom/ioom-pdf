#!/usr/bin/env python3
"""Review local JSON exports against selected, manually transcribed PDF equations.

The examples are development regressions. Matching LaTeX tokens is conservative
and does not establish mathematical equivalence or measure full-paper accuracy.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import sys

from check_kfed import DISPLAYS, check as check_kfed, check_ranges, tokens

# (one-based page, printed tag or approximate y center in points, expected TeX).
# A multi-tag block contributes one transcription per printed equation.
ADAM = [
    (3, "1", r"v_{t}=(1-\beta_{2})\sum^{t}_{i=1}\beta^{t-i}_{2}\cdot g^{2}_{i}"),
    (3, "2", r"\mathbb{E}[v_{t}]=\mathbb{E}[(1-\beta_{2})\sum^{t}_{i=1}\beta^{t-i}_{2}\cdot g^{2}_{i}]"),
    (3, "3", r"=\mathbb{E}[g^{2}_{t}]\cdot(1-\beta_{2})\sum^{t}_{i=1}\beta^{t-i}_{2}+\zeta"),
    (3, "4", r"=\mathbb{E}[g^{2}_{t}]\cdot(1-\beta^{t}_{2})+\zeta"),
    (4, "5", r"R(T)=\sum^{T}_{t=1}[f_{t}(\theta_{t})-f_{t}(\theta^{\ast})]"),
    (8, "6", r"v_{t}=\beta^{p}_{2}v_{t-1}+(1-\beta^{p}_{2})|g_{t}|^{p}"),
    (8, "7", r"=(1-\beta^{p}_{2})\sum^{t}_{i=1}\beta^{p(t-i)}_{2}\cdot|g_{i}|^{p}"),
    (9, "8", r"u_{t}=\lim_{p\to\infty}(v_{t})^{1/p}=\lim_{p\to\infty}"
              r"((1-\beta^{p}_{2})\sum^{t}_{i=1}\beta^{p(t-i)}_{2}\cdot|g_{i}|^{p})^{1/p}"),
    (9, "9", r"=\lim_{p\to\infty}(1-\beta^{p}_{2})^{1/p}(\sum^{t}_{i=1}\beta^{p(t-i)}_{2}\cdot|g_{i}|^{p})^{1/p}"),
    (9, "10", r"=\lim_{p\to\infty}(\sum^{t}_{i=1}(\beta^{(t-i)}_{2}\cdot|g_{i}|)^{p})^{1/p}"),
    (9, "11", r"=\max(\beta^{t-1}_{2}|g_{1}|,\beta^{t-2}_{2}|g_{2}|,...,\beta_{2}|g_{t-1}|,|g_{t}|)"),
    (9, "12", r"u_{t}=\max(\beta_{2}\cdot u_{t-1},|g_{t}|)"),
    (12, 185, r"\lambda f(x)+(1-\lambda)f(y)\geq f(\lambda x+(1-\lambda)y)"),
    (12, 236, r"f(y)\geq f(x)+\nabla f(x)^{T}(y-x)"),
    (12, 352, r"\sum^{T}_{t=1}\sqrt{\frac{g^{2}_{t,i}}{t}}\leq 2G_{\infty}\Vert g_{1:T,i}\Vert_{2}"),
    (12, 486, r"\begin{gathered}\sum^{T}_{t=1}\sqrt{\frac{g^{2}_{t,i}}{t}}="
              r"\sum^{T-1}_{t=1}\sqrt{\frac{g^{2}_{t,i}}{t}}+\sqrt{\frac{g^{2}_{T,i}}{T}}"
              r"\\\leq 2G_{\infty}\Vert g_{1:T-1,i}\Vert_{2}+\sqrt{\frac{g^{2}_{T,i}}{T}}"
              r"\\=2G_{\infty}\sqrt{\Vert g_{1:T,i}\Vert^{2}_{2}-g^{2}_{T}}+\sqrt{\frac{g^{2}_{T,i}}{T}}\end{gathered}"),
    (12, 705, r"G_{\infty}\sqrt{\Vert g_{1:T,i}\Vert^{2}_{2}-g^{2}_{T}}+\sqrt{\frac{g^{2}_{T,i}}{T}}"
              r"\leq 2G_{\infty}\Vert g_{1:T,i}\Vert_{2}"),
]

ATTENTION = [
    (4, "1", r"Attention(Q,K,V)=\operatorname{softmax}(\frac{QK^{T}}{\sqrt{d_{k}}})V"),
    (5, 106, r"\begin{gathered}MultiHead(Q,K,V)=Concat(head_{1},...,head_{h})W^{O}"
             r"\\\text{where }head_{i}=Attention(QW^{Q}_{i},KW^{K}_{i},VW^{V}_{i})\end{gathered}"),
    (5, "2", r"FFN(x)=\max(0,xW_{1}+b_{1})W_{2}+b_{2}"),
    (6, 302, r"\begin{gathered}PE_{(pos,2i)}=\sin(pos/10000^{2i/d_{model}})"
             r"\\PE_{(pos,2i+1)}=\cos(pos/10000^{2i/d_{model}})\end{gathered}"),
    (7, "3", r"lrate=d^{-0.5}_{model}\cdot\min(step\_num^{-0.5},step\_num\cdot warmup\_steps^{-1.5})"),
]

FEDBAT = [
    (3, "1", r"\min_{\mathbf{w}}F(\mathbf{w})=\sum^{N}_{k=1}p_{k}F_{k}(\mathbf{w}),"),
    (3, "2", r"\mathbf{w}_{t+1}=\mathbf{w}_{t}+\sum_{k\in\mathbb{S}_{t}}p^{'}_{k}"
             r"(\mathbf{w}^{k}_{t+1}-\mathbf{w}_{t}),"),
    (3, "3", r"\mathbf{w}_{t+1}=\mathbf{w}_{t}+\sum_{k\in\mathbb{S}_{t}}p^{'}_{k}"
             r"\alpha\cdot\operatorname{sign}(\mathbf{w}^{k}_{t+1}-\mathbf{w}_{t})."),
    (3, "4", r"\min_{\mathbf{m}^{k}_{t+1}}F_{k}(\mathbf{w}_{t}+\mathbf{m}^{k}_{t+1}),"),
    (3, "5", r"\min_{\mathbf{m}^{k}_{t+1},\alpha^{k}_{t+1}}F_{k}(\mathbf{w}_{t}+"
             r"\mathcal{S}(\mathbf{m}^{k}_{t+1},\alpha^{k}_{t+1})),"),
    (3, "6", r"\mathcal{S}(x,\alpha)=\begin{cases}\alpha &x>\alpha,\\"
             r"\mathcal{S}^{'}(x,\alpha)&-\alpha\leq x\leq\alpha,\\-\alpha&x<-\alpha,\end{cases}"),
    (3, "7", r"\begin{gathered}\mathcal{S}^{'}(x,\alpha)=\alpha(2\lfloor\frac{\alpha+x}{2\alpha}+\zeta\rfloor-1)"
             r"\\=\begin{cases}\alpha&\text{w.p.}\quad\frac{\alpha+x}{2\alpha},\\"
             r"-\alpha&\text{w.p.}\quad\frac{\alpha-x}{2\alpha}.\end{cases}\end{gathered}"),
    (3, "8", r"\frac{\partial\mathcal{S}}{\partial x}=\begin{cases}0&x>\alpha,\\"
             r"1&-\alpha\leq x\leq\alpha,\\0&x<-\alpha,\end{cases}"),
    (3, "9", r"\frac{\partial\mathcal{S}}{\partial\alpha}=\begin{cases}1&x>\alpha,\\"
             r"2\lfloor\frac{\alpha+x}{2\alpha}+\zeta\rfloor-\frac{x+\alpha}{\alpha}"
             r"&-\alpha\leq x\leq\alpha,\\-1&x<-\alpha,\end{cases}"),
    (3, "10", r"\alpha=\alpha^{'}e^{\rho\alpha_{e}},"),
]

DISPLAYS_BY_PAPER = {
    "kfed": [(page, tag or y, tex) for page, y, tag, tex in DISPLAYS],
    "adam": ADAM, "attention": ATTENTION, "li24ca": FEDBAT,
}
INLINE = {
    "adam": {3: [r"(1-\beta_{1})=\sqrt{1-\beta_{2}}", r"|\hat{m}_{t}/\sqrt{\hat{v}_{t}}|<1",
                 r"|\Delta_{t}|<\alpha", r"|\mathbb{E}[g]/\sqrt{\mathbb{E}[g^{2}]}|\leq 1",
                 r"(c\cdot\hat{m}_{t})/(\sqrt{c^{2}\cdot\hat{v}_{t}})=\hat{m}_{t}/\sqrt{\hat{v}_{t}}",
                 r"v_{t}=\beta_{2}\cdot v_{t-1}+(1-\beta_{2})\cdot g^{2}_{t}"]},
    "attention": {4: [r"\sqrt{d_{k}}", r"\frac{1}{\sqrt{d_{k}}}"],
                  7: [r"\beta_{1}=0.9", r"\beta_{2}=0.98", r"\epsilon=10^{-9}",
                      r"O(k\cdot n\cdot d+n\cdot d^{2})", r"warmup\_steps=4000"]},
    "li24ca": {3: [r"\hat{\mathbf{m}}^{k}_{t+1}", r"\mathbf{w}^{k}_{t+1}-\mathbf{w}_{t}",
                   r"\{-1,1\}\to\{0,1\}", r"\zeta\sim U(0,1)"]},
    "bert": {7: [r"s_{null}=S\cdot C+E\cdot C", r"s_{\hat{i},j}=\max_{j\geq i}S\cdot T_{i}+E\cdot T_{j}",
                 r"s_{\hat{i},j}>s_{null}+\tau"]},
    "mask-rcnn": {3: [r"L=L_{cls}+L_{box}+L_{mask}", r"Km^{2}", r"m\times m", r"[x/16]"]},
}

def match_math(name, article, errors, *, display_cases=None, inline_cases=None):
    displays = []
    inline = defaultdict(list)
    math = article["formulas"]
    for group in math["display"]:
        region = group["region"]
        (_, y), (_, h) = region["bounds"]
        block = article["sections"][group["sectionIndex"]]["blocks"][group["blockIndex"]]
        if block["block"]["kind"] != "equation" or block["region"] != region:
            errors.append(f"{name}: invalid display source")
        for f in group["formulas"]:
            displays.append((region["pageIndex"] + 1, y + h / 2, f.get("number"), tokens(f["latex"])))
    for group in math["inline"]:
        src = group["source"]
        if src["kind"] == "abstract":
            owner = article["frontMatter"]["abstract"]
        elif src["kind"] == "footnote":
            owner = article["footnotes"][src["footnoteIndex"]]
        else:
            owner = article["sections"][src["sectionIndex"]]["blocks"][src["blockIndex"]]["block"]
            if src["kind"] == "algorithmLine":
                owner = owner["algorithmLines"][src["algorithmLineIndex"]]
        if not check_ranges(owner["text"], group["formulas"]):
            errors.append(f"{name}: overlapping or invalid UTF-16 offsets {src}")
        if src["kind"] == "paragraph":
            for f in group["formulas"]:
                inline[group["regions"][0]["pageIndex"] + 1].append(tokens(f["latex"]))
    score = Counter()
    if display_cases is None:
        display_cases = DISPLAYS_BY_PAPER.get(name, [])
    for page, key, expected in display_cases:
        score["display_total"] += 1
        items = [tex for p, y, label, tex in displays if p == page and
                 (label == key if isinstance(key, str) else label is None and abs(y - key) < 10)]
        if items == [tokens(expected)]:
            score["display"] += 1
        else:
            errors.append(f"{name} p.{page} display {key}: expected {expected}, found {items}")
    if inline_cases is None:
        inline_cases = INLINE.get(name, {})
    for page, examples in inline_cases.items():
        for tex in examples:
            score["inline_total"] += 1
            if tokens(tex) in inline[page]:
                score["inline"] += 1
            else:
                errors.append(f"{name} p.{page}: missing inline expression {tex}")
    return score


def check_links(name, article, markdown, errors):
    graph = article.get("referenceGraph")
    if not graph:
        errors.append(f"{name}: missing reference graph")
        return Counter()
    targets = {t["id"]: t for t in graph["targets"]}
    if len(targets) != len(graph["targets"]):
        errors.append(f"{name}: duplicate IDs")
    reverse = defaultdict(list)
    kinds = Counter()
    resolved = defaultdict(list)
    seen = set()
    for i, link in enumerate(graph["mentions"]):
        s, b = link["sectionIndex"], link["blockIndex"]
        text = article["sections"][s]["blocks"][b]["block"]["text"].encode("utf-16-le")
        start, length = link["range"]
        span = text[2*start:2*(start+length)].decode("utf-16-le")
        if (not span.strip() or start < 0 or length < 1 or 2*(start+length) > len(text)
                or (s, b, start, length) in seen or not link["targets"]):
            errors.append(f"{name}: bad source for mention {i}")
        seen.add((s, b, start, length))
        resolved[span].append(link["targets"])
        for target in link["targets"]:
            if target not in targets:
                errors.append(f"{name}: missing {target}")
                continue
            kinds[targets[target]["kind"]] += 1
            reverse[target].append(i)
    bib = {e["id"]: e for e in article.get("information", {}).get("bibliography", [])}
    for key, target in targets.items():
        s, b = target["sectionIndex"], target["blockIndex"]
        item = article["sections"][s]["blocks"][b]
        if reverse[key] != target["backlinks"] or not target["regions"]:
            errors.append(f"{name}: invalid return links or source for {key}")
        if target["kind"] == "bibliography":
            first = bib[key]["occurrences"][0]
            if (first["sectionIndex"], first["blockIndex"]) != (s, b):
                errors.append(f"{name}: bibliography target mismatch {key}")
        elif target["kind"] == "equation":
            tag = item["block"]["equationNumbers"][target["equationIndex"]]["value"]
            if not key.endswith("equation-" + tag.lower()):
                errors.append(f"{name}: equation tag mismatch {key}")
        elif item.get("identifier") != key or item["block"]["kind"] != target["kind"]:
            errors.append(f"{name}: object target mismatch {key}")
    examples = {
        "kfed": {"(3)": ["equation-3"], "Algorithm-1": ["algorithm-1"],
                 "Table 2": ["table-2"], "Figure 4": ["figure-4"]},
        "adam": {"eq. (1)": ["equation-1"], "algorithms 1 and 2": ["algorithm-1", "algorithm-2"]},
        "li24ca": {"Eq.13-14": ["equation-13", "equation-14"]},
        "mask-rcnn": {"Figures 2 and 4": ["figure-2", "figure-4"]},
        "attention": {"[29, 2, 5]": ["bib-29", "bib-2", "bib-5"]},
    }
    for text, ids in examples.get(name, {}).items():
        if ids not in resolved[text]:
            errors.append(f"{name}: wrong links for {text!r}")
    for text, family in {"bert": [("Radford et al. (2018)", "Radford"), ("Dai and Le, 2015", "Dai")],
                         "kfed": [("(McMahan et al., 2017)", "McMahan")]}.get(name, []):
        if not any(family in bib[ids[0]]["occurrences"][0]["text"]["text"] for ids in resolved[text]):
            errors.append(f"{name}: wrong author link for {text!r}")
    if markdown is not None:
        anchors = re.findall(r'<a id="([^"]+)"', markdown)
        links = Counter(re.findall(r"\]\(#([\w.-]+)\)", markdown))
        if len(set(anchors)) != len(anchors) or set(links) - set(anchors):
            errors.append(f"{name}: duplicate or unresolved Markdown anchor")
        for i, link in enumerate(graph["mentions"]):
            if links[f"mention-{i}"] != len(link["targets"]):
                errors.append(f"{name}: Markdown backlink count mismatch for mention {i}")
        for key, indices in reverse.items():
            if links[key] != len(indices):
                errors.append(f"{name}: Markdown citation count mismatch for {key}")
    return Counter(mentions=len(graph["mentions"]), edges=sum(kinds.values()), **kinds)


def report(stats):
    return (f"display {stats['display']}/{stats['display_total']}, inline "
            f"{stats['inline']}/{stats['inline_total']}, "
            f"{stats['mentions']} mentions, {stats['edges']} links")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Directory with six JSON exports (see docs/scholarly-regression.md)")
    parser.add_argument("--math-only", action="store_true", help="Allow baseline JSON without a reference graph")
    parser.add_argument("--markdown", action="store_true", help="Also check --backlinks exports in the same directory")
    args = parser.parse_args()
    errors, total = [], Counter()
    for name in sorted(set(DISPLAYS_BY_PAPER) | set(INLINE)):
        article = json.loads((args.directory / (name + ".json")).read_text(encoding="utf-8"))
        if name == "kfed" and not check_kfed(article):
            errors.append("kfed: layout or math regression")
        stats = match_math(name, article, errors)
        if not args.math_only:
            md = (args.directory / (name + ".md")).read_text(encoding="utf-8") if args.markdown else None
            stats.update(check_links(name, article, md, errors))
        print(name, report(stats))
        total.update(stats)
    print("Total", report(total))
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
