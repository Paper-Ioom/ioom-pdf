#!/usr/bin/env python3
"""Generate image-only OpenDataLoader table pages or score existing CLI JSON exports."""
import argparse
from collections import Counter
from contextlib import closing
from html.parser import HTMLParser
import json
from pathlib import Path
import unicodedata


def references(corpus, pages, include_negatives=False):
    data = json.loads((corpus / "ground-truth/reference.json").read_text(encoding="utf-8"))
    selected = {}
    for filename, page in sorted(data.items()):
        tables = [e for e in page["elements"] if e["category"] == "Table"]
        if not tables and not include_negatives:
            continue
        key = int(Path(filename).stem[-4:])
        if pages and key not in pages:
            continue
        if key in selected or any(e["page"] != 1 for e in tables):
            raise ValueError(f"expected a unique single-page table sample for {filename}")
        selected[key] = filename, tables
    missing = set(pages or []) - selected.keys()
    if missing or not selected:
        raise ValueError(f"no matching pages for {sorted(missing) or corpus}")
    return selected


def generate(directory, corpus, samples, dpi):
    import pypdfium2 as pdf

    directory.mkdir(parents=True, exist_ok=True)
    for key, (filename, _) in samples.items():
        target = directory / f"odl-{key}.pdf"
        with closing(pdf.PdfDocument(corpus / "pdfs" / filename)) as doc:
            if len(doc) != 1:
                raise ValueError(f"expected one page in {filename}")
            with closing(doc[0].render(scale=dpi / 72, grayscale=True)) as bitmap:
                bitmap.to_pil().save(target, format="PDF", resolution=dpi, quality=95)
        with closing(pdf.PdfDocument(target)) as scan:
            if scan[0].get_textpage().count_chars():
                raise ValueError(f"unexpected text layer in {target}")
    print(f"Generated {len(samples)} image-only pages at {dpi} dpi in {directory}")


class ReferenceTable(HTMLParser):
    """ODL supplies HTML row fragments with both literal ampersands and entities."""

    def __init__(self, html):
        super().__init__()
        self.spans = []
        self.heights = []
        self.text = []
        self.rowspan = False
        self.content = None
        self.feed(html)
        self.close()
        # HTML omits cells covered from above. Swift emits explicit zero-height
        # continuations so older clients can still index a rectangular row.
        self.layout = []
        active = {}
        for index, (widths, heights) in enumerate(zip(self.spans, self.heights)):
            row = []
            column = 0
            for width, height in zip(widths, heights):
                while column in active:
                    row.append((1, 0))
                    column += 1
                if width < 1 or height < 1 or index + height > len(self.spans):
                    raise ValueError("invalid HTML table span")
                for col in range(column, column + width):
                    if col in active:
                        raise ValueError("overlapping HTML table spans")
                    if height > 1:
                        active[col] = index + height
                row.append((width, height))
                column += width
            while column in active:
                row.append((1, 0))
                column += 1
            self.layout.append(row)
            active = {x: end for x, end in active.items() if end > index + 1}
        self.shape = len(self.layout), max(sum(w for w, _ in row) for row in self.layout)

    def handle_starttag(self, tag, attrs):
        if tag == "tr":
            self.spans.append([])
            self.heights.append([])
        elif tag in ("td", "th"):
            attrs = dict(attrs)
            self.heights[-1].append(int(attrs.get("rowspan", 1)))
            self.rowspan |= self.heights[-1][-1] > 1
            self.spans[-1].append(int(attrs.get("colspan", 1)))
            self.content = []

    def handle_data(self, data):
        if self.content is not None:
            self.content.append(data)

    def handle_endtag(self, tag):
        if tag in ("td", "th"):
            self.text.append("".join(self.content))
            self.content = None


def reference_box(element):
    points = element["coordinates"]
    xs, ys = zip(*[(p["x"], p["y"]) for p in points])
    return min(xs), min(ys), max(xs), max(ys)


def output_box(block, size):
    (x, y), (w, h) = block["bounds"]
    width, height = size
    return x / width, y / height, (x + w) / width, (y + h) / height


def iou(a, b):
    width = max(0, min(a[2], b[2]) - max(a[0], b[0]))
    height = max(0, min(a[3], b[3]) - max(a[1], b[1]))
    overlap = width * height
    area = sum((r[2] - r[0]) * (r[3] - r[1]) for r in (a, b))
    return overlap / (area - overlap) if overlap else 0


def match(expected, actual):
    """Maximize match count, then total IoU. ODL has at most three references per page."""
    states = {0: (0., {})}
    for j, box in enumerate(actual):
        previous = list(states.items())
        for i, ref in enumerate(expected):
            score = iou(ref, box)
            if score < 0.5:
                continue
            for mask, (total, matches) in previous:
                target = mask | (1 << i)
                if target != mask and (target not in states or states[target][0] < total + score):
                    states[target] = total + score, {**matches, i: (j, score)}
    return max(states.values(), key=lambda state: (len(state[1]), state[0]))[1]


def normalize(text):
    return "".join(unicodedata.normalize("NFKC", text).split())


def compare(ref, block, counts):
    table = block.get("table")
    if table:
        rows = table["rows"]
        shape = len(rows), table["columnCount"]
    elif block.get("tableRows"):
        rows = block["tableRows"]
        shape = len(rows), max(map(len, rows))
    else:
        return "no structure"
    counts["structured"] += 1
    counts["shape"] += shape == ref.shape
    result = f"output {shape[0]}x{shape[1]}"
    if not table:
        return result + " spans unavailable"
    layout, text = [], []
    for row in rows:
        layout.append([])
        for cell in row["cells"]:
            height, width = cell.get("rowSpan", 1), cell["columnSpan"]
            value = "".join(run["text"] for run in cell["runs"])
            if height == 0:
                if value or not 1 <= width <= shape[1]:
                    return result + " invalid continuation"
                layout[-1].extend([(1, 0)] * width)
            else:
                layout[-1].append((width, height))
                text.append(value)
    if shape != ref.shape or layout != ref.layout:
        return result + " structure differs"
    counts["exact"] += 1
    counts["exact_rowspan"] += ref.rowspan
    if len(text) != len(ref.text):
        raise ValueError("mismatched cell counts despite identical spans")
    pairs = [(normalize(a), normalize(b)) for a, b in zip(ref.text, text)]
    counts["blanks"] += sum(not a for a, _ in pairs)
    counts["spurious"] += sum(not a and bool(b) for a, b in pairs)
    pairs = [(a, b) for a, b in pairs if a]
    correct = sum(a == b for a, b in pairs)
    counts["correct"] += correct
    counts["cells"] += len(pairs)
    return result + f" structure exact, text {correct}/{len(pairs)}"


def check(directory, samples, details):
    counts = Counter()
    for key, (_, elements) in samples.items():
        path = directory / f"odl-{key}.json"
        doc = json.loads(path.read_text(encoding="utf-8"))
        if doc["pageCount"] != 1:
            raise ValueError(f"expected one exported page in {path}")
        counts["ocr"] += doc["ocrPageCount"]
        counts["errors"] += len(doc["ocrErrors"])
        if doc["ocrErrors"] or doc["ocrPageCount"] != 1:
            print(f"{path.stem} OCR pages {doc['ocrPageCount']}, errors {doc['ocrErrors']}")
        blocks = [item["block"] for section in doc.get("sections", []) for item in section.get("blocks", [])
                  if item["block"]["kind"] == "table"]
        boxes = [output_box(b, doc["pages"][0]["size"]) for b in blocks]
        matches = match([reference_box(e) for e in elements], boxes)
        counts["reference"] += len(elements)
        counts["predicted"] += len(blocks)
        if not elements:
            counts["negative"] += 1
            counts["negative_hits"] += bool(blocks)
        counts["matched"] += len(matches)
        for i, element in enumerate(elements):
            ref = ReferenceTable(element["content"]["html"])
            counts["rowspan"] += ref.rowspan
            counts["all_cells"] += sum(bool(normalize(x)) for x in ref.text)
            label = f"{path.stem} table {i + 1} expected {ref.shape[0]}x{ref.shape[1]}"
            if ref.rowspan:
                label += " (rowspan)"
            if i in matches:
                j, score = matches[i]
                counts["matched_rowspan"] += ref.rowspan
                label += f" block {j + 1} IoU {score:.3f} " + compare(ref, blocks[j], counts)
            else:
                label += " missed"
            if details:
                print(label)
        if details:
            for j in sorted(set(range(len(blocks))) - {j for j, _ in matches.values()}):
                print(f"{path.stem} block {j + 1} false positive")
    print(f"Pages {len(samples)}, OCR pages {counts['ocr']}, OCR errors {counts['errors']}")
    print(f"Reference tables {counts['reference']}, predicted {counts['predicted']}, "
          f"matched (IoU >= 0.5) {counts['matched']}, missed {counts['reference'] - counts['matched']}, "
          f"false positives {counts['predicted'] - counts['matched']}")
    print(f"Matched with structure {counts['structured']}, exact dimensions {counts['shape']}, "
          f"exact dimensions and spans {counts['exact']}")
    print(f"Rowspan references {counts['rowspan']}, matched {counts['matched_rowspan']}, "
          f"exact structures {counts['exact_rowspan']}")
    print(f"Exact nonempty cells in exact structures {counts['correct']}/{counts['cells']}")
    print(f"Exact nonempty cells over all references (inexact structures score zero) "
          f"{counts['correct']}/{counts['all_cells']}")
    print(f"Nonempty predictions for reference blanks {counts['spurious']}/{counts['blanks']}")
    if counts["negative"]:
        print(f"False-positive pages without reference tables {counts['negative_hits']}/{counts['negative']}")
    if counts["errors"] or counts["ocr"] != len(samples):
        raise SystemExit("Expected one successful OCR page per export.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="output PDF directory or existing JSON directory")
    op = parser.add_mutually_exclusive_group(required=True)
    op.add_argument("--generate", type=Path, metavar="CORPUS", help="ODL root with pdfs/ and ground-truth/")
    op.add_argument("--check", type=Path, metavar="CORPUS", help="ODL root with ground-truth/reference.json")
    parser.add_argument("--pages", type=int, nargs="+", help="only these ODL numbers (default: all table pages)")
    parser.add_argument("--include-negatives", action="store_true", help="also include pages without table labels")
    parser.add_argument("--details", action="store_true", help="report each table match, miss and false positive")
    parser.add_argument("--dpi", type=int, help="raster resolution for --generate only (default 216)")
    args = parser.parse_args()
    if args.dpi is not None and (not args.generate or not 144 <= args.dpi <= 600):
        parser.error("--dpi requires --generate and a resolution between 144 and 600")
    try:
        samples = references(args.generate or args.check, args.pages, args.include_negatives)
        if args.generate:
            generate(args.directory, args.generate, samples, args.dpi or 216)
        else:
            check(args.directory, samples, args.details)
    except (OSError, ValueError) as error:
        parser.error(str(error))
