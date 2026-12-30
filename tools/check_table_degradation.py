#!/usr/bin/env python3
"""Exercise the PDF → OCR → JSON path with a known grid at two source resolutions."""
import argparse
import json
import math
import random
from pathlib import Path
import subprocess
import tempfile


CELLS = [
    ["Station", "Jan", "Feb", "Mar"],
    ["North", "125", "650", "336"],
    ["West", "425", "252", "500"],
    ["South", "456", "812", "327"],
    ["East", "558", "626", "831"],
]
COLUMNS = [38, 180, 272, 365, 440]
# Degrees counterclockwise, blur radius at 216 dpi, retained contrast.
CASES = {
    "clean": (0, 0, 1), "left": (1.3, 0, 1), "right": (-2.2, 0, 1), "small": (.37, 0, 1),
    "light": (0, 0, .22), "blur": (0, 1.5, 1), "blurry": (0, 2, 1),
    "mix": (.8, 1, .29), "faint": (0, 1, .32),
}


def original(scale, fonts, cells=CELLS):
    from PIL import Image, ImageDraw, ImageFont

    image = Image.new("L", (480 * scale, 600 * scale), 255)
    draw = ImageDraw.Draw(image)

    def line(x, y, right, bottom):
        draw.line((x * scale, y * scale, right * scale, bottom * scale), 0, max(1, round(.8 * scale)))

    def text(x, y, value, size=11, bold=False):
        font = fonts / ("Arial Bold.ttf" if bold else "Arial.ttf")
        draw.text((x * scale, y * scale), value, 0, ImageFont.truetype(str(font), size * scale))

    text(38, 34, "Observations from the coastal stations", 16, True)
    text(38, 80, "The observations were collected in three stations near the sea.")
    text(38, 96, "Each station submits its report before the monthly review.")
    text(38, 112, "Every site was open throughout the entire measurement period.")
    text(38, 154, "Table 1. Recorded values by region", 12, True)
    for x in COLUMNS:
        line(x, 180, x, 180 + len(cells) * 27)
    for i in range(len(cells) + 1):
        line(38, 180 + 27 * i, 440, 180 + 27 * i)
    for i, row in enumerate(cells):
        for j, value in enumerate(row):
            text(COLUMNS[j] + 12, 187 + i * 27, value, 11, i == 0)
    text(38, 390, "These results include all four sample sites and three months.")
    text(38, 406, "The following discussion explains regional differences.")
    return image


def assess(document, angle, cells=CELLS, *, values_only=False):
    if document["ocrPageCount"] != 1 or document["ocrErrors"]:
        raise ValueError("expected one successful page of OCR")
    tables = [b["block"] for s in document["sections"] for b in s.get("blocks", []) if b["block"]["kind"] == "table"]
    if len(tables) != 1 or not tables[0].get("table"):
        return 0, []
    table = tables[0]["table"]
    if len(table["rows"]) != len(cells) or table["columnCount"] != len(COLUMNS) - 1:
        return 0, []
    theta = math.radians(-angle)
    correct, errors = 0, []
    for i, row in enumerate(table["rows"]):
        if len(row["cells"]) != len(cells[i]):
            return 0, []
        for j, cell in enumerate(row["cells"]):
            if cell["columnSpan"] != 1 or cell.get("rowSpan", 1) != 1:
                return 0, []
            if not values_only or (i > 0 and j > 0):
                correct += "".join(run["text"] for run in cell["runs"]) == cells[i][j]
            if angle:
                x = (COLUMNS[j] + COLUMNS[j + 1]) / 2 - 240
                y = 180 + (i + .5) * 27 - 300
                cx = x * math.cos(theta) - y * math.sin(theta) + 240
                cy = x * math.sin(theta) + y * math.cos(theta) + 300
                (u, v), (w, h) = cell["bounds"]
                errors.append(max(abs(cx - u - w / 2), abs(cy - v - h / 2)))
    return correct, errors


def number_grid(seed):
    # A fixed seed makes before/after comparisons independent of the OCR text.
    # Keep two decimal places and reuse the same grayscale layout as the main test.
    rng = random.Random(seed)
    grid = [CELLS[0]]
    for label in ("North", "West", "South", "East"):
        count = "".join(rng.choice("111477890") for _ in range(3))
        delta = f"{rng.randrange(-9999, 10000) / 100:+.2f}"
        rate = f"{rng.randrange(-999, 1000) / 10:.1f}%"
        grid.append([label, count, delta, rate])
    return grid


def check_numbers(engine, fonts, directory):
    exact, total = 0, 0
    for scale in (2, 3, 4):
        for seed in range(4):
            grid = number_grid(seed)
            pdf = directory / f"values-{scale}-{seed}.pdf"
            original(scale, fonts, grid).save(pdf, resolution=scale * 72, quality=96)
            result = pdf.with_suffix(".json")
            subprocess.run([engine.resolve(), pdf, "-o", result, "--jobs", "1"], check=True,
                           stdout=subprocess.DEVNULL, timeout=90)
            count, _ = assess(json.loads(result.read_text()), 0, grid, values_only=True)
            fields = (len(grid) - 1) * (len(COLUMNS) - 2)
            print(f"{scale * 72} dpi seed {seed} numeric fields {count}/{fields}")
            exact += count
            total += fields
    print(f"Exact numeric fields {exact}/{total}")


def check(engine, fonts, directory):
    from PIL import Image, ImageFilter

    complete, correct, deviations = 0, 0, []
    per_page = sum(map(len, CELLS))
    for scale in (3, 4):
        base = original(scale, fonts)
        for name, (angle, blur, contrast) in CASES.items():
            page = base
            if angle:
                page = page.rotate(angle, Image.Resampling.BICUBIC, fillcolor=255)
            if blur:
                page = page.filter(ImageFilter.GaussianBlur(blur * scale / 3))
            if contrast < 1:
                page = page.point(lambda x: 255 - int((255 - x) * contrast))
            pdf = directory / f"{scale}-{name}.pdf"
            result = pdf.with_suffix(".json")
            page.save(pdf, resolution=scale * 72, quality=96)
            subprocess.run([engine.resolve(), pdf, "-o", result, "--jobs", "1"], check=True,
                           stdout=subprocess.DEVNULL, timeout=90)
            count, errors = assess(json.loads(result.read_text()), angle)
            print(f"{scale * 72} dpi {name} {count}/{per_page}")
            correct += count
            complete += count == per_page
            deviations.extend(errors)
    total = len(CASES) * 2
    print(f"Exact tables {complete}/{total}, exact cells {correct}/{total * per_page}")
    if deviations:
        print(f"Rotated cells measured {len(deviations)}, max single-axis error {max(deviations):.3f} pt")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", type=Path)
    parser.add_argument("--fonts", type=Path, default=Path("/System/Library/Fonts/Supplemental"),
                        help="directory containing Arial.ttf and Arial Bold.ttf")
    parser.add_argument("--numbers", action="store_true",
                        help="score deterministic counts, signed decimals and percentages at three input resolutions")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temporary:
        (check_numbers if args.numbers else check)(args.engine, args.fonts, Path(temporary))
