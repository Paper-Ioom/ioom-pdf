#!/usr/bin/env python3
"""Check raw formula exports from three TeX fixtures and optionally three papers."""
import argparse
import json
from pathlib import Path
import sys

from check_scholarly import check_links, match_math

# These are the tokens printed by Tests/Fixtures/ExtendedMath.tex. The first
# step has a separate unnumbered LHS. The neighboring steps must not absorb it.
FIXTURE = [
    r"\begin{gathered}R(a,b)\\=\frac{a}{a+b}\end{gathered}",
    r"=\frac{1}{1+\frac{b}{a}}",
    r"=\frac{a^{2}}{a^{2}+ab}",
    r"L=\prod^{n}_{j=1}\frac{p_{j}}{1+p_{j}}",
    r"H=\sum^{N}_{i=1}\sum^{i}_{j=1}\frac{x_{ij}}{i+j}",
    r"I=\int^{1}_{0}(1-t)^{2}dt",
    r"f(x)=\begin{cases}x^{2},&x>0\\0,&x\leq0\end{cases}",
    r"(f\circ g)(x)=f(g(x))",
    r"A_{i}=S\setminus\{i\}",
    r"Z=[1+\frac{a_{i}}{b_{i}}]^{-2}",
    r"U_{a^{k}_{i}}=v^{2}_{j+1}+w^{2}_{j-1}",
    r"M=\begin{bmatrix}x_{1}&y_{1}\\-x_{2}&y_{2}\end{bmatrix}",
]

# A separate 12pt single-column set written after the two-column repairs.
VERIFY = [
    r"D_{i}=\frac{x_{i}-\bar{x}}{\sqrt{1+\frac{a_{i}}{b_{i}}}}",
    r"P_{n}=\prod^{n}_{r=2}\frac{r-1}{r+1}",
    r"B_{n}=\sum^{n}_{r=0}\binom{n}{r}(-t)^{r}",
    r"A=\begin{bmatrix}1&x_{i}&y_{i}\\1&x_{j}&y_{j}\end{bmatrix}",
    r"h(t)=\begin{cases}t^{3},&t<0\\t^{2},&t\geq0\end{cases}",
    r"z_{b^{t}_{j}}=\frac{1}{2}(u_{i-1}+u_{i+1})",
    r"J=\int^{1}_{-1}(1-t^{2})^{3}dt",
    r"R=\left(\frac{\frac{x}{y}+1}{1+\frac{y}{x}}\right)^{-1}",
]

# Printed equations in Optimizing Differential Privacy in Federated Analytics.
# Keep (9)'s definition and both continuations of (11). In (5) and (6) the
# superscript -1 on q is nested inside the subscript of omega.
OMEGA = r"\omega^{f_{1}\circ\chi_{1}}_{q,1,w_{j}}"
OMEGA_MU = r"\omega^{\mu_{1}}_{q,1,w_{j}}"
CONV = r"\sum_{s_{1}\in I_{1}}\eta^{\neg}(s-s_{1})"
PUBLI = [
    (4, "1", r"Pr[M(X)\in S]\leq e^{\epsilon}\cdot Pr[M(X^{'})\in S]+\delta"),
    (4, "2", r"u_{M}(X)=\sum_{s\in\mathcal{S}}Pr(M(X)=s)d_{X}(s,g(X))."),
    (7, "3", r"\sum_{s\in\mathbb{Z}}r_{x,s}|x-s|\leq\frac{2q}{1-q^{2}},x\in\mathbb{Z}."),
    (8, "4", r"\leq\sum_{x\in\mathbb{Z}}f_{1}\circ\chi^{0}_{1}(x)r_{x+f_{1}(w^{'}_{j},0),s}"
             r"=Pr(R^{j}_{M,\chi_{1}}(w^{'}_{j})=s)."),
    (9, "5", r"\sum_{s_{1}\in\mathbb{Z}}\eta^{\neg}(s-s_{1})\sum_{x\in I_{1}}"
             + OMEGA + r"(x)r_{x,s_{1}}\leq0"),
    (9, "6", r"\sum_{s_{1}\in\mathbb{Z}}\eta^{\neg}(s-s_{1})\sum_{x\in I_{1}}"
             r"\omega^{f_{1}\circ\chi_{1}}_{q^{-1},1,w_{j}}(x)r_{x,s_{1}}\geq0"),
    (9, "7", r"\sum_{x\in\mathbb{Z}}f_{1}\circ\chi_{1}(x)r_{x,s}=\eta_{1}(s),\forall s\in\mathbb{Z}"),
    (10, "8", r"\sum_{e<|E|}\sum_{y\in I_{1}}A_{x,y}|y+e-x|\cdot r_{x,y+e}"
              r"\leq2\sum^{E-1}_{e=1}SGDL(e)|e|."),
    (10, "9", r"\begin{gathered}" + CONV + r"u_{q}(s_{1})\leq0\\u_{q}(s_{1}):=-" + OMEGA_MU
              + r"\ast SGDL_{1/m}(s_{1})+\sum_{x\in I_{1}}" + OMEGA + r"(x)r_{x,s_{1}}\end{gathered}"),
    (10, "10", r"(\mu^{\neg}\ast u_{q})\ast SGDL_{m-1/m}(s)\leq(q^{-1}-q)\cdot\mu\ast Geo(s)."),
    (10, "11", r"\begin{gathered}" + CONV + r"u_{q}(s_{1})\\\leq-" + CONV + r"\cdot" + OMEGA_MU
               + r"\ast SGDL_{1/m}(s_{1})\\=-\sum_{x\in I_{1}}" + OMEGA_MU
               + r"(x)(\mu^{\neg}\ast Geo)(s-x).\end{gathered}"),
    (11, "12", r"\sum_{x\in I_{1}}" + OMEGA + r"(x)\Delta(x)\leq0."),
]

# The right-hand sides differ in the two upper bounds on p.7. Both must
# retain the entire untagged left side, with the sums in their printed order.
UPPER_BOUND = (r"\begin{gathered}\Vert\frac{1}{N}\sum_{n\in\mathcal{N}}\nabla F_{n}(\mathbf{y}^{k,0}_{n})"
               r"-\frac{1}{N}\sum_{n\in\mathcal{M}^{k}}\gamma^{k}_{n}\nabla F_{n}(\mathbf{y}^{k,0}_{n})\Vert"
               r"\\\leq\frac{1}{N}\sum_{n\in\mathcal{N}}")
SELECTION = [
    (3, "1", r"F_{n}(\mathbf{x})=\frac{1}{|\mathcal{D}_{n}|}\sum_{\xi\in\mathcal{D}_{n}}f_{n}(\mathbf{x};\xi),"),
    (3, "2", r"\min_{\mathbf{x}}F(\mathbf{x})=\sum^{N}_{n=1}p_{n}F_{n}(\mathbf{x}),"),
    (3, "3", r"\mathbf{x}^{k,j+1}_{n}=\mathbf{x}^{k,j}_{n}-\eta_{k}\nabla F_{n}"
             r"(\mathbf{x}^{k,j}_{n};\xi^{k,j}_{n}),j=0,1,...,H-1,"),
    (5, "4", r"T^{k}_{n,com}=\frac{\theta^{k}_{n}R}{C^{k}_{n}},"),
    (5, "5", r"T^{k}_{n}=HT^{k}_{n,cmp}+T^{k}_{n,com}."),
    (5, "6", r"T^{k}=\max_{n\in\mathcal{M}^{k}}T^{k}_{n}."),
    (5, "7", r"\begin{gathered}\min F(\mathbf{x}^{K})\\s.t.\begin{cases}\sum^{K-1}_{k=0}T^{k}<T&"
             r"\\|\mathcal{M}^{k}|=M,&\forall k\\0<\theta^{k}_{n}\leq1,&\forall n,\forall k\end{cases}.\end{gathered}"),
    (5, "8", r"\alpha_{k}=\Vert\frac{1}{N}\sum_{n\in\mathcal{M}^{k}}\gamma^{k}_{n}\nabla F_{n}(\mathbf{y}^{k,0}_{n})"
             r"-\frac{1}{N}\sum_{n\in\mathcal{N}}\nabla F_{n}(\mathbf{y}^{k,0}_{n})\Vert,"),
    (6, "9", r"\beta^{k}_{n}=\Vert\tilde{\mathbf{G}}^{k}_{n}-\mathbf{G}^{k}_{n}\Vert,"),
    (7, "10", UPPER_BOUND + r"\Vert\nabla F_{n}(\mathbf{y}^{k,0}_{n})-\nabla F_{\pi^{k}(n)}"
              r"(\mathbf{y}^{k,0}_{\pi^{k}(n)})\Vert.\end{gathered}"),
    (7, "11", UPPER_BOUND + r"\min_{i\in\mathcal{M}^{k}}\Vert\nabla F_{n}(\mathbf{y}^{k,0}_{n})"
              r"-\nabla F_{i}(\mathbf{y}^{k,0}_{i})\Vert=V(\mathcal{M}^{k}).\end{gathered}"),
    (7, "12", r"\begin{gathered}\mathcal{M}^{k}\gets\mathcal{M}^{k}\cup\{n^{\ast}\},n^{\ast}\\"
              r"=\operatorname{arg\,max}_{n\in\mathcal{N}\setminus\mathcal{M}^{k}}"
              r"[\bar{V}(\mathcal{M}^{k}\cup\{n\})-\bar{V}(\mathcal{M}^{k})].\end{gathered}"),
    (7, "13", r"\begin{gathered}\mathbb{E}[\Vert\tilde{\mathbf{G}}^{k}_{n}-\mathbf{G}^{k}_{n}\Vert^{2}]"
              r"\leq(1-\theta^{k}_{n})\Vert\mathbf{G}^{k}_{n}\Vert^{2}\\\leq(1-\theta^{k}_{n})H^{2}G^{2}.\end{gathered}"),
    (7, "14", r"\begin{gathered}\min\sum_{n\in\mathcal{M}^{k}}(1-\theta^{k}_{n})H^{2}G^{2}\\"
              r"s.t.\begin{cases}\sum^{k-1}_{i=0}T^{i}+(K-k)T^{k}<T\\0<\theta^{k}_{n}\leq1,"
              r"\forall n,\forall k\end{cases}.\end{gathered}"),
]

EVENT = r"\sigma^{-1}(1)=g"
VECTOR = r"\mathbf{y}=\mathbf{y}^{'}_{\sigma^{-1}}"
SHUFFLE = [
    (6, "1", r"\begin{gathered}Pr[" + EVENT + r"|\mathbf{y}_{\sigma}=\mathbf{y}^{'}]\\"
             r"=Pr[" + EVENT + "|" + VECTOR + r"]\end{gathered}"),
    (6, "2", r"=\frac{Pr[" + EVENT + r"\wedge " + VECTOR + "]}{Pr[" + VECTOR + "]}"),
    (6, "3", r"=\frac{Pr[" + EVENT + r"]\cdot Pr[" + VECTOR + "|" + EVENT
             + r"]}{\sum_{\sigma_{1}\in\mathcal{P}_{n}}Pr[\sigma=\sigma_{1}]\cdot Pr["
             + VECTOR + r"|\sigma=\sigma_{1}]}"),
    (6, "4", r"=\frac{\frac{1}{n}\cdot\frac{P(y^{'}_{g})}{Q(y^{'}_{g})}\cdot\prod^{n}_{j=1}Q(y^{'}_{j})}"
             r"{\sum^{n}_{i=1}\frac{1}{n}\cdot\frac{P(y^{'}_{i})}{Q(y^{'}_{i})}\cdot\prod^{n}_{j=1}Q(y^{'}_{j})}"),
    (6, "5", r"=\frac{\frac{P(y^{'}_{g})}{Q(y^{'}_{g})}}{\sum^{n}_{i=1}\frac{P(y^{'}_{i})}{Q(y^{'}_{i})}}."),
    (6, "6a", r"F(t)=Pr_{y\sim P}[\frac{P(y)}{Q(y)}\leq t],"),
    (6, "6b", r"G(t)=Pr_{y\sim Q}[\frac{P(y)}{Q(y)}\leq t],"),
    (6, "7", r"\beta_{n}(P,Q)=f(+\infty)+\int^{M}_{0}f(t)G^{n-1}(t)dt."),
    (7, "8", r"\begin{gathered}\beta^{k}_{n}(P,Q)=\\f(+\infty)+\sum^{k}_{j=1}\int^{M}_{0}"
             r"\binom{n-1}{j-1}f(t)G^{n-j}(t)(1-G(t))^{j-1}dt.\end{gathered}"),
    (7, "9", r"f(t)=t\cdot g(t)."),
    (7, "10", r"\beta_{n}(P,Q)=\frac{1}{n}(M-\int^{M}_{0}G^{n}(t)dt)+f(+\infty)."),
]


# Unnumbered samples use their vertical center in PDF points.
UNNUMBERED = {
    "selection": (9, 474, r"\Delta^{k}_{n}=\begin{cases}Q_{l^{k}_{n}}(\tilde{\mathbf{G}}^{k}_{n}),&l^{k}_{n}\ne0"
                  r"\\Q_{l^{k^{'}}_{n}}(\tilde{\mathbf{G}}^{k^{'}}_{n}),&l^{k}_{n}=0\end{cases}."),
    "shuffle": (6, 675, r"\begin{gathered}Pr[" + VECTOR + "|" + EVENT
                + r"]=\sum_{\sigma_{\ast}\in\mathcal{P}^{'}_{n}}\frac{1}{(n-1)!}"
                r"Pr[\mathbf{y}=\mathbf{y}^{'}_{\sigma^{-1}_{\ast}}]\\"
                r"=P(y^{'}_{g})\cdot\prod_{j\ne g}Q(y^{'}_{j}).\end{gathered}"),
    "publi": (5, 446, r"SGDL_{\beta}(x)=(1-q)^{2\beta}\sum^{\infty}_{k=|x|}\binom{\beta+k-1}{k}"
              r"\binom{\beta+k-|x|-1}{k-|x|}q^{2k-|x|}."),
}
INLINE = {
    "selection": {3: [r"k\in\{0,1,...,K-1\}", r"\mathcal{M}^{k}\subseteq\mathcal{N}",
                      r"\mathbf{x}^{k,0}_{n}=\mathbf{x}^{k}", r"\tilde{\mathbf{G}}^{k}_{n}"]},
    "shuffle": {6: [r"y_{i}=y^{'}_{\sigma^{-1}(i)}", r"\mathcal{P}^{'}_{n}=\{\sigma|\sigma^{-1}(1)=g\}",
                    r"|\mathcal{P}^{'}_{n}|=(n-1)!", r"P(y^{'}_{i})/Q(y^{'}_{i})=\infty"]},
    "publi": {10: [r"\mu_{1}=A\circ\chi_{1}", r"e\geq E:=\max\{b-x,x-a\}",
                   r"r_{x,s_{1}}=\sum_{y\in I_{1}}A_{x,y}SGDL_{1/m}(s_{1}-y)",
                   r"\mu=\mu_{1}\ast\mu^{\neg}"]},
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--with-papers", action="store_true", help="Include selection, shuffle and publi JSON")
    parser.add_argument("--markdown", action="store_true", help="Also check --backlinks Markdown exports")
    args = parser.parse_args()
    fixture = [(1, str(i), tex) for i, tex in enumerate(FIXTURE, 1)]
    cases = {"ext-cm": fixture, "ext-tx": fixture,
             "verify": [(1, str(i), tex) for i, tex in enumerate(VERIFY, 1)]}
    if args.with_papers:
        cases.update(selection=SELECTION, shuffle=SHUFFLE, publi=PUBLI)
    errors = []
    for name, examples in cases.items():
        data = json.loads((args.directory / (name + ".json")).read_text(encoding="utf-8"))
        score = match_math(name, data, errors, display_cases=examples)
        groups = data["formulas"]["display"]
        numbers = [f.get("number") for g in groups for f in g["formulas"] if f.get("number")]
        fallbacks = sum(not g["formulas"] for g in groups)
        if fallbacks or numbers != [key for _, key, _ in examples]:
            errors.append(f"{name}: unexpected number sequence {numbers} or source fallback")
        if name in ("ext-cm", "ext-tx", "verify") and (
                sum(len(g["formulas"]) for g in groups) != len(examples) or data.get("frontMatter", {}).get("title")):
            errors.append(f"{name}: spurious display or document title")
        if name == "publi":
            algorithms = [item["block"] for section in data["sections"] for item in section.get("blocks", [])
                          if item["block"]["kind"] == "algorithm"]
            if len(algorithms) != 5:
                errors.append("publi: missing algorithm or duplicate caption")
            for g in groups:
                if g["region"]["pageIndex"] >= 13:
                    errors.append("publi: prose or pseudocode classified as a display on pp.14–16")
        markdown = (args.directory / (name + ".md")).read_text(encoding="utf-8") if args.markdown else None
        check_links(name, data, markdown, errors)
        summary = f"{name} numbered {score['display']}/{score['display_total']}, source fallbacks {fallbacks}"
        if name in UNNUMBERED:
            extra = match_math(name, data, errors, display_cases=[UNNUMBERED[name]], inline_cases=INLINE[name])
            summary += f", unnumbered {extra['display']}/1, inline {extra['inline']}/{extra['inline_total']}"
        print(summary)
    for message in errors:
        print(message, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
