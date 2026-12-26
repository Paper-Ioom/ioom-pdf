#!/usr/bin/env python3
"""Rasterize the local TeX fixtures or check the resulting --latex exports."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import subprocess
from xml.etree import ElementTree as ET

from check_complex_math import FIXTURE as COMPLEX
from check_extended_math import FIXTURE as EXTENDED, VERIFY

# Use the paired delimiters printed in ExtendedMath.tex for the MathML
# reference. Without them KaTeX attaches the power solely to the closing ].
EXTENDED_SOURCE = [s.replace(r"=[", r"=\left[").replace(r"]^", r"\right]^") for s in EXTENDED]
FIXTURES = {"cm": COMPLEX, "ext-cm": EXTENDED_SOURCE, "verify": VERIFY}
TX_FIXTURES = {"tx": COMPLEX, "ext-tx": EXTENDED_SOURCE}
DPI = (150, 300)
LETTER_DPI = (120, 150, 180, 210, 240, 300, 360)
LETTERS = [expr % letter for expr in (
    r"z_i=%s_{i+1}^2+x_{i-1}^2",
    r"F(t)=\frac{%s_j}{1+t^2}",
    r"U_{a_i^k}=%s_{j+1}^2+w_{j-1}^2",
) for letter in ("v", r"\nu")]
PROBE = [
    r"q_{n}=v_{n-1}^{2}+r_{n+1}^{2}",
    r"q_{n}=\nu_{n-1}^{2}+r_{n+1}^{2}",
    r"B(t)=\frac{\nu_{k}}{1+t^{4}}",
    r"B(t)=\frac{v_{k}}{1+t^{4}}",
    r"b_{s}=\nu_{s}+\lambda_{r}",
    r"b_{s}=v_{s}+\lambda_{r}",
]
PROBE_DPI = (192, 264)
PROBE_FONTS = ("cm", "txfonts", "newtxmath", "pxfonts")
AUDIT_DPI = (168, 288)
AUDIT_FONTS = ("mathpazo", "stix", "cmbright", "libertinust1math")
CASE_PROBE = [
    r"p_j=V_j+t",
    r"L(x)=\frac{V_j}{1+x^2}",
    r"r_i=V_{i+1}^2+d_{i-1}^2",
    r"p_j=v_j+t",
    r"p_j=\nu_j+t",
    r"V_i=v_{i-1}+t",
]
CASE_DPI = (180, 270)
CASE_FONTS = ("cm", "txfonts", "cmbright", "fourier", "kpfonts", "arevmath")


def generate(source, dest, fixtures, resolutions=DPI):
    import pypdfium2 as pdf

    dest.mkdir(exist_ok=True, parents=True)
    for name in fixtures:
        with closing(pdf.PdfDocument(source / (name + ".pdf"))) as doc:
            if len(doc) != 1:
                raise ValueError(f"expected a single page in {name}.pdf")
            for dpi in resolutions:
                with closing(doc[0].render(scale=dpi / 72, grayscale=True)) as bitmap:
                    path = dest / f"{name}{dpi}.pdf"
                    bitmap.to_pil().save(path, format="PDF", resolution=dpi, quality=95)
                with closing(pdf.PdfDocument(path)) as scan:
                    if scan[0].get_textpage().count_chars():
                        raise ValueError(f"unexpected text layer in {path}")


def structure(node, keep_variants=False):
    """Keep argument boundaries and ordered cells. Optionally distinguish math alphabets."""
    tag = node.tag.split("}")[-1]
    if tag in {"annotation", "mspace"}:
        return ()
    if tag in {"span", "math", "semantics", "mstyle", "mrow"}:
        return tuple(item for child in node for item in structure(child, keep_variants))
    if not len(node):
        text = (node.text or "").strip().replace("ˉ", "‾")
        if not text and tag == "mtext":
            return ()
        if keep_variants:
            # MathML renders multi-letter identifiers upright by default.
            default = "italic" if tag == "mi" and len(text) == 1 else "normal"
            return ((tag, text, node.get("mathvariant", default)),)
        return ((tag, text),)
    return ((tag, tuple(structure(child, keep_variants) for child in node)),)


def render(values, bundle, *, keep_variants=False):
    program = """
    const katex = require(process.argv[1]);
    const values = JSON.parse(require("fs").readFileSync(0, "utf8"));
    process.stdout.write(JSON.stringify(values.map(value => {
        try {
            return katex.renderToString(value, {output:"mathml", throwOnError:true,
                strict:"error", trust:false, displayMode:true});
        } catch { return null; }
    })));
    """
    data = subprocess.run(["node", "-e", program, str(bundle.resolve())], check=True,
                          input=json.dumps(values), text=True, capture_output=True)
    return {v: structure(ET.fromstring(out), keep_variants) if out else None
            for v, out in zip(values, json.loads(data.stdout))}


def read_pairs(directory, fixtures, resolutions):
    pairs = {}
    errors = []
    for name, answers in fixtures.items():
        for dpi in resolutions:
            key = f"{name}{dpi}"
            doc = json.loads((directory / f"{key}.json").read_text())
            if doc["ocrPageCount"] != 1 or doc["ocrErrors"]:
                errors.append(f"{key} page OCR failed")
            found = {}
            for group in doc["formulas"]["display"]:
                block = doc["sections"][group["sectionIndex"]]["blocks"][group["blockIndex"]]["block"]
                tags = [n["value"] for n in block.get("equationNumbers", [])]
                results = group["formulas"]
                if len(tags) != 1 or tags[0] in found or group["region"]["pageIndex"] != 0:
                    errors.append(f"{key} unexpected or repeated tags {tags}")
                    continue
                if results and (len(results) != 1 or results[0].get("number") != tags[0]):
                    errors.append(f"{key} mismatched formula label {tags}")
                    continue
                found[tags[0]] = results[0]["latex"] if results else ""
            if list(found) != [str(i) for i in range(1, len(answers) + 1)]:
                errors.append(f"{key} labels in reading order {list(found)}")
            pairs[key] = [(ref, found.get(str(i))) for i, ref in enumerate(answers, 1)]
    return pairs, errors


def check(directory, bundle, fixtures, allow_source=False, resolutions=DPI, max_source=None, baseline=None):
    pairs, errors = read_pairs(directory, fixtures, resolutions)
    previous = {}
    if baseline is not None:
        previous, invalid = read_pairs(baseline, fixtures, resolutions)
        if invalid:
            raise SystemExit("Cannot pair invalid baseline exports.\n" + "\n".join(invalid))
    values = {s for batch in (pairs, previous) for group in batch.values() for pair in group for s in pair if s}
    trees = render(sorted(values), bundle)
    retained = gained = lost = 0
    total = fallbacks = wrong = missed = 0
    for key, group in pairs.items():
        good = 0
        for number, (reference, value) in enumerate(group, 1):
            if not trees[reference]:
                raise ValueError(f"invalid reference {reference}")
            correct = bool(value) and trees[value] == trees[reference]
            if previous:
                old = previous[key][number - 1][1]
                was_correct = bool(old) and trees[old] == trees[reference]
                if was_correct and not correct:
                    lost += 1
                    errors.append(f"{key} ({number}) was correct in the baseline")
                elif correct:
                    if was_correct:
                        retained += 1
                    else:
                        gained += 1
            if correct:
                good += 1
            elif value is None:
                missed += 1
                errors.append(f"{key} ({number}) missed")
            elif not value:
                fallbacks += 1
                print(f"{key} ({number}) source fallback")
            else:
                wrong += 1
                errors.append(f"{key} ({number}) expected {reference}, got {value}")
        print(f"{key}  located {sum(val is not None for _, val in group)}/{len(group)}"
              f"  matching MathML {good}/{len(group)}")
        total += good
    if previous:
        print(f"Paired  retained {retained}  gained {gained}  lost {lost}")
    print(f"Matching {total}/{sum(map(len, pairs.values()))}  source {fallbacks}"
          f"  incorrect {wrong}  missed {missed}")
    if max_source is not None and fallbacks > max_source:
        errors.append(f"Source fallback count {fallbacks} exceeds the limit of {max_source}.")
    elif max_source is None and fallbacks and not allow_source:
        errors.append("Strict recognition check requires LaTeX for every example.")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="scan output directory or exported JSON directory")
    parser.add_argument("--baseline", type=Path, metavar="DIR",
                        help="pair with earlier exports and fail if any previously correct instance regresses")
    suite = parser.add_mutually_exclusive_group()
    suite.add_argument("--include-tx", action="store_true", help="also use tx.pdf and ext-tx.pdf")
    suite.add_argument("--letter-pairs", action="store_true", help="use letters-cm.pdf and letters-tx.pdf at seven DPIs")
    suite.add_argument("--font-probe", action="store_true", help="use the four 11pt ItalicFontProbe fixtures")
    suite.add_argument("--font-audit", action="store_true", help="repeat the probe on four additional typefaces")
    suite.add_argument("--case-probe", action="store_true", help="check capitals and mixed-case expressions at 12pt")
    policy = parser.add_mutually_exclusive_group()
    policy.add_argument("--allow-source", action="store_true", help="report source previews separately without failing")
    policy.add_argument("--max-source", type=int, help="fail above this many source previews")
    op = parser.add_mutually_exclusive_group(required=True)
    op.add_argument("--generate", type=Path, metavar="PDF_DIR", help="read cm.pdf, ext-cm.pdf and verify.pdf")
    op.add_argument("--katex", type=Path, metavar="BUNDLE", help="path to the reader's katex.min.js")
    args = parser.parse_args()
    if args.baseline is not None and args.generate:
        parser.error("--baseline requires --katex")
    if args.max_source is not None and args.max_source < 0:
        parser.error("--max-source must be nonnegative")
    fixtures = {**FIXTURES, **TX_FIXTURES} if args.include_tx else FIXTURES
    resolutions = DPI
    if args.letter_pairs:
        fixtures = {"letters-cm": LETTERS, "letters-tx": LETTERS}
        resolutions = LETTER_DPI
    elif args.font_probe:
        fixtures = {"probe-" + name: PROBE for name in PROBE_FONTS}
        resolutions = PROBE_DPI
    elif args.font_audit:
        fixtures = {"probe-" + name: PROBE for name in AUDIT_FONTS}
        resolutions = AUDIT_DPI
    elif args.case_probe:
        fixtures = {"case-" + name: CASE_PROBE for name in CASE_FONTS}
        resolutions = CASE_DPI
    if args.generate:
        generate(args.generate, args.directory, fixtures, resolutions)
    else:
        check(args.directory, args.katex, fixtures, args.allow_source, resolutions, args.max_source, args.baseline)
