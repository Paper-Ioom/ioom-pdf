#!/usr/bin/env python3
"""Local image-to-LaTeX worker for IoomPDF. No inference-time network access."""

import argparse
from bisect import bisect_left, bisect_right
from collections import Counter
from contextlib import closing
from ctypes import c_double, create_string_buffer
from dataclasses import dataclass, replace
from difflib import SequenceMatcher
from functools import cached_property
from hashlib import sha256
import json
import math
from pathlib import Path
import re
import sys
import unicodedata

import numpy as np
from PIL import Image, ImageDraw
import pypdfium2 as pdfium
import pypdfium2.raw as pdf


MATH_FONT = re.compile(r"^(?:CM(?:MI|SY|EX|R\d|BX|SS)|LM(?:Math|Roman|Mono|Sans)|MS[AB]M|[A-Za-z-]+Math)")
UPRIGHT_MATH_FONT = re.compile(r"^(?:CMR\d|LM(?:Roman|Mono|Sans))")
GREEK = dict(zip("αβγδεζηθικλμνξοπρστυφχψωΓ∆ΔΘΛΞΠΣΥΦΨΩ", (
    "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi o pi rho sigma "
    "tau upsilon phi chi psi omega Gamma Delta Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega"
).split()))
SYMBOLS = {char: "\\" + name + " " for char, name in GREEK.items() if name != "o"}
SYMBOLS.update({
    "ϵ": r"\varepsilon ", "ϕ": r"\varphi ", "ϑ": r"\vartheta ", "ς": r"\varsigma ",
    "−": "-", "±": r"\pm ", "∓": r"\mp ", "·": r"\cdot ", "×": r"\times ", "÷": r"\div ",
    "∑": r"\sum ", "∏": r"\prod ", "∫": r"\int ", "√": r"\sqrt ", "∂": r"\partial ", "∇": r"\nabla ",
    "∞": r"\infty ", "∈": r"\in ", "∉": r"\notin ", "∅": r"\varnothing ", "∼": r"\sim ",
    "≤": r"\leq ", "≥": r"\geq ", "≠": r"\ne ", "≈": r"\approx ", "≡": r"\equiv ",
    "∥": r"\Vert ", "∣": r"\mid ", "→": r"\to ", "↔": r"\leftrightarrow ", "⇒": r"\implies ",
    "′": "'", "″": "''", "…": r"\ldots ", "⋯": r"\cdots ", "⊤": r"\top ",
    "⌊": r"\lfloor ", "⌋": r"\rfloor ", "⌈": r"\lceil ", "⌉": r"\rceil ",
    "⟨": r"\langle ", "⟩": r"\rangle ", "〈": r"\langle ", "〉": r"\rangle ",
    "{": r"\{", "}": r"\}", "%": r"\%", "&": r"\&", "#": r"\#", "_": r"\_",
})
ACCENTS = {"¯": "bar", "ˆ": "hat", "˜": "tilde", "˙": "dot", "̈": "ddot", "⃗": "vec"}
SCRIPT_DIGITS = dict(zip("⁰¹²³⁴⁵⁶⁷⁸⁹₀₁₂₃₄₅₆₇₈₉", "01234567890123456789"))
OPERATORS = set("=+-−±×·∈∉≈≠≤≥∣|/<>→∼")
FORMULA_PUNCTUATION = set("()[]{}.,;:!?")
NAMED_OPERATORS = {"argmax": r"\operatorname{arg\,max} ", "argmin": r"\operatorname{arg\,min} ",
                   "sign": r"\operatorname{sign} ", "w.p.": r"\text{w.p.}\quad ",
                   **{name: "\\" + name + " " for name in ("min", "max", "log", "exp", "lim", "sin", "cos", "sup", "inf")}}
OPERATOR_WORD = re.compile(r"w\.p\.|argmax|argmin|sign|min|max|log|exp|lim|sin|cos|sup|inf")


@dataclass(frozen=True, slots=True)
class Glyph:
    char: str
    font: str
    size: float
    x: float
    base: float
    rect: tuple
    latex: str | None = None
    mapped: bool = True

    @property
    def math(self):
        return bool(MATH_FONT.match(self.font)) or (
            self.char in SYMBOLS and self.char not in FORMULA_PUNCTUATION and self.char not in "%&#_"
        ) or self.char in ACCENTS or self.char in SCRIPT_DIGITS

    @property
    def seed(self):
        return self.math and not UPRIGHT_MATH_FONT.match(self.font)


class Page:
    def __init__(self, page, *, check_mapping=False):
        self.page = page
        self.check_mapping = check_mapping
        self.unmapped_centers = []
        self.width, self.height = page.get_size()
        self.rotation = page.get_rotation()
        self.l, self.b, self.r, self.t = page.get_bbox()

    def point(self, x, y):
        if self.rotation == 90:
            return y - self.b, x - self.l
        if self.rotation == 180:
            return self.r - x, y - self.b
        if self.rotation == 270:
            return self.t - y, self.r - x
        return x - self.l, self.t - y

    def read_glyphs(self):
        with closing(self.page.get_textpage()) as text:
            font_buffer = create_string_buffer(256)
            font_names = {}
            x, y = c_double(), c_double()
            left, bottom, right, top = c_double(), c_double(), c_double(), c_double()
            raw = text.raw
            unicode_at = pdf.FPDFText_GetUnicode
            font_at = pdf.FPDFText_GetFontInfo
            origin_at = pdf.FPDFText_GetCharOrigin
            box_at = pdf.FPDFText_GetCharBox
            size_at = pdf.FPDFText_GetFontSize
            mapping_error_at = pdf.FPDFText_HasUnicodeMapError
            upright = self.rotation == 0
            page_left, page_top = self.l, self.t
            for index in range(text.count_chars()):
                char_id = unicode_at(raw, index)
                if not 32 <= char_id <= 0x10ffff or 0xd800 <= char_id <= 0xdfff:
                    if (self.check_mapping and (char_id == 0 or mapping_error_at(raw, index))
                            and box_at(raw, index, left, right, bottom, top)
                            and right.value > left.value and top.value > bottom.value):
                        self.unmapped_centers.append(self.point((left.value + right.value) / 2,
                                                               (bottom.value + top.value) / 2))
                    yield None
                    continue
                length = font_at(raw, index, font_buffer, len(font_buffer), None)
                name = font_buffer.value if 0 < length <= len(font_buffer) else b""
                font_info = font_names.get(name)
                if font_info is None:
                    font = name.decode(errors="replace").split("+")[-1]
                    font_names[name] = font_info = (font, bool(MATH_FONT.match(font)))
                font, math_font = font_info
                if not origin_at(raw, index, x, y):
                    continue
                # PDFium returns this box in left, right, bottom, top order.
                if not box_at(raw, index, left, right, bottom, top):
                    raise pdfium.PdfiumError("Failed to get charbox.")
                if upright:
                    lx, rx = left.value - page_left, right.value - page_left
                    by, ty = page_top - bottom.value, page_top - top.value
                    rectangle = (min(lx, rx), min(by, ty), max(lx, rx), max(by, ty))
                    origin = (x.value - page_left, page_top - y.value)
                else:
                    first, last = self.point(left.value, bottom.value), self.point(right.value, top.value)
                    rectangle = (min(first[0], last[0]), min(first[1], last[1]),
                                 max(first[0], last[0]), max(first[1], last[1]))
                    origin = self.point(x.value, y.value)
                mapped = not self.check_mapping or not math_font or mapping_error_at(raw, index) == 0
                yield Glyph(chr(char_id), font, size_at(raw, index), *origin, rectangle, mapped=mapped)

    @cached_property
    def glyph_index(self):
        # Keep source order and separators even when a crop intersects multiple columns.
        positions = []
        breaks = 0
        for order, glyph in enumerate(self.read_glyphs()):
            if glyph is None:
                breaks += 1
                continue
            center_y = (glyph.rect[1] + glyph.rect[3]) / 2
            if math.isfinite(center_y):
                positions.append((center_y, order, breaks, glyph))
        positions.sort()
        return positions, breaks

    def within(self, rect, scripts=False):
        x, y, width, height = rect
        positions, breaks = self.glyph_index
        inset = 4 if scripts else 1
        start = bisect_left(positions, (y - inset,))
        end = bisect_right(positions, (y + height + inset, math.inf))
        selected = []
        for center_y, order, before, glyph in positions[start:end]:
            if not y - 1 <= center_y <= y + height + 1 and not (scripts and glyph.math):
                continue
            left, _, right, _ = glyph.rect
            center_x = (left + right) / 2
            within_width = x - 1 <= center_x <= x + width + 1
            if scripts and glyph.font.startswith("CMEX"):
                # PDFKit can start a paragraph at the limits of a large
                # operator whose main glyph sits just outside that rectangle.
                within_width = left <= x + width + 1.5 and right >= x - 1.5
            if within_width:
                selected.append((order, before, glyph))
        selected.sort()
        found = []
        previous = 0
        for _, before, glyph in selected:
            if found and before != previous:
                found.append(None)
            found.append(glyph)
            previous = before
        if found and previous < breaks:
            found.append(None)
        return found

    def has_unmapped_glyphs(self, rect):
        x, y, width, height = rect
        return any(x - 1 <= cx <= x + width + 1 and y - 1 <= cy <= y + height + 1
                   for cx, cy in self.unmapped_centers)

    def image(self, rect, mask=()):
        x, y, w, h = rect
        scale = image_scale(rect)
        x, y = max(0, x), max(0, y)
        crop = (x, max(0, self.height - y - h), max(0, self.width - x - w), y)
        with closing(self.page.render(scale=scale, crop=crop, grayscale=True)) as bitmap:
            image = bitmap.to_pil().convert("L")
        draw = ImageDraw.Draw(image)
        for left, top, right, bottom in mask:
            draw.rectangle(((left - x - 1) * scale, (top - y - 1) * scale,
                            (right - x + 1) * scale, (bottom - y + 1) * scale), fill=255)
        return image

    @cached_property
    def horizontal_rules(self):
        """Return the ink bounds of straight PDF rules in upright coordinates."""
        rules = []
        for path in self.page.get_objects(filter=[pdf.FPDF_PAGEOBJ_PATH], max_depth=1):
            if not 2 <= pdf.FPDFPath_CountSegments(path.raw) <= 5:
                continue
            try:
                left, bottom, right, top = path.get_pos()
            except pdfium.PdfiumError:
                continue
            a, b = self.point(left, bottom), self.point(right, top)
            x0, x1 = sorted((a[0], b[0]))
            if x1 - x0 >= 1.7 and abs(a[1] - b[1]) <= 1.20:
                rules.append((x0, x1, (a[1] + b[1]) / 2))
        return rules


def image_scale(rect):
    return min(3.4, 1400 / max(rect[2:]))


def union(glyphs):
    return (min(g.rect[0] for g in glyphs), min(g.rect[1] for g in glyphs),
            max(g.rect[2] for g in glyphs), max(g.rect[3] for g in glyphs))


def box(rect, padding=2):
    x, y, right, bottom = rect
    return (x - padding, y - padding, right - x + 2 * padding, bottom - y + 2 * padding)


def trim_ink(image):
    bounds = image.point(lambda value: 255 if value < 155 else 0).getbbox()
    if bounds is None:
        raise ValueError("empty formula crop")
    return image.crop(bounds)


class ImageRecognizer:
    def __init__(self, models, threads):
        self.models = models
        self.threads = threads
        self.cache = {}

    @cached_property
    def runtime(self):
        import onnxruntime

        onnxruntime.disable_telemetry_events()
        options = onnxruntime.SessionOptions()
        options.intra_op_num_threads = self.threads
        options.inter_op_num_threads = 1
        options.log_severity_level = 3
        # Dynamic crop and token sizes can leave large CPU arenas resident in all three sessions.
        options.enable_cpu_mem_arena = False
        return onnxruntime, options

    @cached_property
    def tokenizer(self):
        from tokenizers import Tokenizer

        return Tokenizer.from_file(str(self.models / "tokenizer.json"))

    def session(self, name):
        runtime, options = self.runtime
        return runtime.InferenceSession(str(self.models / (name + ".onnx")), options,
                                        providers=["CPUExecutionProvider"])

    @cached_property
    def encoder(self):
        return self.session("encoder")

    @cached_property
    def decoder(self):
        return self.session("decoder")

    @cached_property
    def resizer(self):
        return self.session("image_resizer")

    @staticmethod
    def tensor(image, factor):
        width = max(1, min(672, round(image.width * factor)))
        height = max(1, min(192, round(image.height * factor)))
        resized = image.resize((width, height), Image.Resampling.LANCZOS)
        padded = Image.new("L", (math.ceil(width / 32) * 32, math.ceil(height / 32) * 32), 255)
        padded.paste(resized, (0, 0))
        return ((np.asarray(padded, dtype=np.float32) / 255 - .7931) / .1738)[None, None]

    def __call__(self, image):
        image = trim_ink(image)
        key = (image.size, sha256(image.tobytes()).digest())
        if key in self.cache:
            return self.cache[key]
        limit = min(672 / image.width, 192 / image.height)
        input_image = self.tensor(image, min(1, limit))
        target = (int(np.argmax(self.resizer.run(None, {"input": input_image})[0])) + 1) * 32
        if abs(target - input_image.shape[-1]) >= 32:
            input_image = self.tensor(image, min(limit, target / image.width))
        context = self.encoder.run(None, {"input": input_image})[0]
        # Bound a malformed/repeating decode by the width of the valid crop.
        max_tokens = min(208, max(36, input_image.shape[-1] // 3))
        tokens = np.empty((1, max_tokens + 1), dtype=np.int64)
        mask = np.ones(tokens.shape, dtype=bool)
        tokens[0, 0] = 1
        for i in range(1, max_tokens + 1):
            output = self.decoder.run(None, {"x": tokens[:, :i], "mask": mask[:, :i], "context": context})[0]
            token = int(np.argmax(output[0, -1]))
            if token == 2:
                value = self.tokenizer.decode(tokens[0, 1:i].tolist()).replace(" ", "").replace("Ġ", " ").strip()
                value = value.replace(r"\bf{", r"\mathbf{").replace(r"\bold{", r"\mathbf{")
                self.cache[key] = value if valid_latex(value) else None
                return self.cache[key]
            tokens[0, i] = token
        self.cache[key] = None
        return None


def valid_latex(latex):
    if not latex or "$" in latex or re.search(r"(\\qquad\s*){4,}", latex):
        return False
    depth = 0
    for token in re.finditer(r"\\[{}]|[{}]", latex):
        if token.group() == "{":
            depth += 1
        elif token.group() == "}":
            depth -= 1
            if depth < 0:
                return False
    return depth == 0


def glyph_token(glyph):
    if glyph.latex is not None:
        return glyph.latex
    char, font = glyph.char, glyph.font
    if char == " ":
        return ""
    if font.startswith("CMEX"):
        # Computer Modern large operators have a different encoding from prose.
        if char in "PX∑":
            return r"\sum "
        if char in "Y∏":
            return r"\prod "
        if char in "Z∫":
            return r"\int "
        if ord(char) >= 0xe000:
            return ""
    if font.startswith("MSBM") and char.isascii() and char.isupper():
        return r"\mathbb{" + char + "}"
    if font.startswith("CMSY") and char.isascii() and char.isupper():
        return r"\mathcal{" + char + "}"
    if char in "οΟ":
        return "o" if char == "ο" else "O"
    value = SYMBOLS.get(char, char)
    if font.startswith(("CMBX", "CMMIB")) and char.isalpha():
        return (r"\boldsymbol{" if not char.isascii() else r"\mathbf{") + value.strip() + "}"
    return value


def operator_glyphs(glyphs):
    source = "".join(g.char for g in glyphs)
    values = []
    index = 0
    while index < len(glyphs):
        g = glyphs[index]
        match = OPERATOR_WORD.match(source, index) if g.font.startswith(("CMR", "Nimbus", "LMRoman")) else None
        if source.startswith("\u0338=", index):
            values.append(replace(g, latex=r"\ne "))
            index += 2
        elif match and all(abs(g.base - member.base) < .8 and member.font == g.font
                           for member in glyphs[index:match.end()]):
            values.append(replace(g, rect=union(glyphs[index:match.end()]), latex=NAMED_OPERATORS[match.group()]))
            index = match.end()
        else:
            values.append(g)
            index += 1
    return values


def slash_fractions(glyphs, baseline, nominal, render=None):
    fractions = []
    left = 0
    for index, slash in enumerate(glyphs):
        if slash.char != "/" or slash.size < nominal * .85 or not left < index < len(glyphs) - 1:
            continue
        top, bottom = glyphs[index - 1], glyphs[index + 1]
        if index - 1 > left and glyphs[index - 2].size > top.size * 1.18 and top.size < nominal * .65:
            top = glyphs[index - 2]
        if (max(top.size, bottom.size) >= nominal * .86 or min(top.size, bottom.size) < nominal * .48
                or top.base > baseline - 1.0 or (bottom.base < top.base + .8 and not bottom.font.startswith("CMEX"))):
            continue
        start, end = index - 1, index + 2
        while start > left:
            preceding = glyphs[start - 1]
            if preceding.size >= nominal * .86 or (preceding.base > baseline - .65 and preceding.size >= top.size * .9):
                break
            start -= 1
        while end < len(glyphs) and glyphs[end].size < nominal * .86:
            end += 1
        render = render or glyph_latex
        numerator = render(glyphs[start:index])
        denominator = render(glyphs[index + 1:end])
        fractions.extend(glyphs[left:start])
        fractions.append(replace(slash, latex=r"\frac{" + numerator + "}{" + denominator + "}"))
        left = end
    return fractions + glyphs[left:]


def glyph_latex(glyphs, baseline=None, nominal=None):
    glyphs = [g for g in glyphs if not g.char.isspace()]
    if not glyphs:
        return ""
    nominal = nominal or max(g.size for g in glyphs)
    if baseline is None:
        baseline = row_baseline(glyphs, nominal)
    glyphs = operator_glyphs(slash_fractions(glyphs, baseline, nominal))
    parts = []
    index = 0
    while index < len(glyphs):
        g = glyphs[index]
        if g.char in ACCENTS and parts:
            parts[-1] = "\\" + ACCENTS[g.char] + "{" + parts[-1].strip() + "}"
        elif g.char in SCRIPT_DIGITS and parts:
            op = "_" if g.char in "₀₁₂₃₄₅₆₇₈₉" else "^"
            parts.append(op + "{" + SCRIPT_DIGITS[g.char] + "}")
        elif parts and g.size < nominal * .86 and abs(g.base - baseline) > .7 and not g.font.startswith("CMEX"):
            end = index + 1
            while end < len(glyphs) and glyphs[end].size < nominal * .86 and abs(glyphs[end].base - baseline) > .6:
                end += 1
            for op, script in (("^", [v for v in glyphs[index:end] if v.base < baseline]),
                               ("_", [v for v in glyphs[index:end] if v.base >= baseline])):
                if script:
                    parts.append(op + "{" + glyph_latex(script) + "}")
            index = end
            continue
        else:
            parts.append(glyph_token(g))
        index += 1
    return "".join(parts).strip()


def row_baseline(glyphs, nominal):
    levels = Counter(round(g.base, 1) for g in glyphs if g.size >= nominal * .86
                     and not g.font.startswith("CMEX") and g.char not in ACCENTS)
    return levels.most_common(1)[0][0] if levels else glyphs[0].base


def geometry_atom(glyph, members, x, baseline, size, latex):
    return replace(glyph, char="\ufffc", font="MathObject", x=x, base=baseline,
                   rect=union(members), size=size, latex=latex)


def consume_radical_rules(glyphs, rules):
    glyphs = list(glyphs)
    for radical in [g for g in glyphs if g.char == "√"]:
        matches = [rule for rule in rules if abs(rule[0] - radical.rect[2]) < 2.4
                   and abs(rule[2] - radical.rect[1]) < 1.6]
        if not matches or radical not in glyphs:
            continue
        left, right, y = min(matches, key=lambda rule: abs(rule[0] - radical.rect[2]) + abs(rule[2] - radical.rect[1]))
        index = glyphs.index(radical)
        contents = [g for g in glyphs if g != radical
                    and left - .9 <= glyph_center(g)[0] <= right + .4
                    and y + .5 < glyph_center(g)[1] < radical.rect[3] + radical.size * .55]
        if contents:
            size = max(g.size for g in contents)
            atom = geometry_atom(radical, [radical] + contents, radical.x, row_baseline(contents, size),
                                 size, r"\sqrt{" + inline_latex(contents) + "}")
            glyphs[index] = atom
            glyphs = [g for g in glyphs if g not in contents]
            rules.remove((left, right, y))
    return glyphs


def glyph_center(glyph):
    x0, y0, x1, y1 = glyph.rect
    return (x0 + x1) / 2, (y0 + y1) / 2


def operator_limits(glyphs):
    """Attach limits to the ink rectangle even when PDF text order interleaves them."""
    glyphs = list(glyphs)
    large = [g for g in glyphs if g.font.startswith("CMEX") and g.char in "X∑Y∏Z∫"
             and g.rect[3] - g.rect[1] >= g.size * 1.1]
    for operator in large:
        x0, y0, x1, y1 = operator.rect
        center_x, center_y = glyph_center(operator)
        sides = []
        for upper in (True, False):
            candidates = []
            for g in glyphs:
                if g.size > .86 * operator.size or g.char in ACCENTS or g.font.startswith("CMEX"):
                    continue
                x, y = glyph_center(g)
                dy = y0 - y if upper else y - y1
                if -0.65 <= dy <= operator.size * .95 and abs(x - center_x) <= operator.size * 3:
                    candidates.append(g)
            # Start at the limit's center and take adjacent script glyphs at
            # comparable heights. This also captures the limits' own scripts.
            anchor = min((g for g in candidates if x0 - 1.6 <= glyph_center(g)[0] <= x1 + 1.6),
                         key=lambda g: abs(glyph_center(g)[0] - center_x), default=None)
            if anchor is None:
                sides.append([])
                continue
            strip = sorted((g for g in candidates if abs(g.base - anchor.base) <= operator.size * .35),
                           key=lambda g: g.rect[0])
            i = j = strip.index(anchor)
            while i and strip[i].rect[0] - strip[i - 1].rect[2] <= operator.size * .36:
                i -= 1
            while j + 1 < len(strip) and strip[j + 1].rect[0] - strip[j].rect[2] <= operator.size * .36:
                j += 1
            members = set(strip[i:j + 1])
            sides.append([g for g in glyphs if g in members])
        top, bottom = sides
        if not top and not bottom:
            continue
        latex = glyph_token(operator).strip()
        for marker, items in zip("^_", sides):
            if items:
                latex += marker + "{" + inline_latex(items) + "}"
        atom = geometry_atom(operator, [operator] + top + bottom, x0, center_y + operator.size * .25,
                             operator.size, latex)
        consumed = set(top + bottom)
        glyphs = [atom if g == operator else g for g in glyphs if g not in consumed]
    return glyphs


def fraction_row(indices, glyphs, y, above):
    def baseline(g):
        return glyph_center(g)[1] + g.size * .25 if g.font.startswith("CMEX") else g.base

    candidates = [glyphs[i] for i in indices
                  if abs(baseline(glyphs[i]) - y) <= glyphs[i].size * (.95 if above else 1.48)
                  and glyphs[i].char not in ACCENTS]
    if not candidates:
        return indices
    size = max(g.size for g in candidates)
    anchor = min((g for g in candidates if g.size >= .87 * size),
                 key=lambda g: abs(baseline(g) - y - g.size * (-.42 if above else .93)))
    return [i for i in indices if abs(baseline(glyphs[i]) - baseline(anchor)) < size * .76]


def vector_fractions(glyphs, rules, nominal):
    """Reduce fraction rules inside-out before separating the display baselines."""
    glyphs = list(glyphs)
    count = 0
    active = set(rules)
    for left, right, y in sorted(active, key=lambda rule: (rule[1] - rule[0], rule[2])):
        above, below = [], []
        neighbors = [other_y for a, b, other_y in active if abs(other_y - y) > .9
                     and min(b, right) - max(a, left) > .72 * min(b - a, right - left)]
        ceiling = max((level for level in neighbors if level < y), default=y - nominal * 1.65)
        floor = min((level for level in neighbors if level > y), default=y + nominal * 1.65)
        for index, g in enumerate(glyphs):
            x, mid = glyph_center(g)
            if not left - .55 <= x <= right + .55:
                continue
            if g.rect[0] < left - 1.35 or g.rect[2] > right + 1.35:
                continue
            if g.latex is None and g.rect[1] < y - 1.2 and g.rect[3] > y + 1.2:
                continue
            distance = y - mid
            if g.latex is not None:
                distance = y - g.base
            if abs(distance) < .75 or abs(distance) > nominal * 1.65 or not ceiling < y - distance < floor:
                continue
            (above if distance > 0 else below).append(index)
        above = fraction_row(above, glyphs, y, above=True)
        below = fraction_row(below, glyphs, y, above=False)
        if not above or not below:
            continue
        numerator, denominator = [glyphs[i] for i in above], [glyphs[i] for i in below]
        # A bar covering only a narrow slice of either row is likely decorative.
        width = right - left
        bounds = union(numerator + denominator)
        if bounds[2] - bounds[0] < width * .48:
            continue
        center = (left + right) / 2
        if any(abs((union(items)[0] + union(items)[2]) / 2 - center) > max(1.5, width * .27)
               for items in (numerator, denominator)):
            continue
        size = nominal
        local = [g for g in glyphs if (g.rect[2] < left + .4 or g.rect[0] > right - .4)
                 and abs(g.base - (y + g.size * .25)) < 1.05 and abs(g.x - center) < width / 2 + 14
                 and not g.font.startswith("CMEX")]
        if local:
            size = max(g.size for g in local)
        latex = r"\frac{" + inline_latex(numerator) + "}{" + inline_latex(denominator) + "}"
        atom = geometry_atom(numerator[0], numerator + denominator, left, y + size * .25, size, latex)
        consumed = set(above + below)
        first = min(consumed)
        glyphs = [atom if i == first else g for i, g in enumerate(glyphs) if i == first or i not in consumed]
        active.remove((left, right, y))
        count += 1
    return glyphs, count


def display_atoms(page, region, glyphs):
    if not glyphs:
        return glyphs, 0
    x, y, w, h = region
    rules = [rule for rule in page.horizontal_rules if x - 1 <= rule[0] < rule[1] <= x + w + 1
             and y <= rule[2] <= y + h]
    nominal = max(g.size for g in glyphs)
    glyphs = consume_radical_rules(glyphs, rules)
    glyphs = operator_limits(glyphs)
    return vector_fractions(glyphs, rules, nominal)


def stacked_fractions(glyphs, image, region, nominal, baseline, render=glyph_latex):
    """Use ink between overlapping baselines to distinguish fractions from scripts."""
    x, y = max(0, region[0]), max(0, region[1])
    scale = image_scale(region)
    inline = render is not glyph_latex
    values = []
    index = 0
    while index < len(glyphs):
        top = glyphs[index]
        after_large_operator = (index > 0 and glyphs[index - 1].font.startswith("CMEX")
                                and top.rect[0] < glyphs[index - 1].rect[2])
        if (not after_large_operator and top.base < baseline - nominal * .3
                and not top.font.startswith("CMEX") and top.char not in ACCENTS):
            end = index + 1
            while end < len(glyphs) and (abs(glyphs[end].base - top.base) < 1 or (
                glyphs[end].size < top.size * .85 and glyphs[end].base < baseline - nominal * .2
                and glyphs[end].x < glyphs[end - 1].rect[2] + 3
            ) or (
                inline and glyphs[end].char == "√" and end + 1 < len(glyphs)
                and abs(glyphs[end + 1].base - top.base) < 1
            )):
                end += 1
            lower = end
            if inline and end + 1 < len(glyphs) and glyphs[end].char == "√":
                end += 1
            if end < len(glyphs) and glyphs[end].base > baseline + nominal * .2:
                bottom = glyphs[end]
                while end < len(glyphs) and (abs(glyphs[end].base - bottom.base) < 1 or (
                    glyphs[end].size < bottom.size * .85 and glyphs[end].base > baseline + nominal * .2
                    and glyphs[end].x < glyphs[end - 1].rect[2] + 3
                ) or (
                    inline and glyphs[end].char == "√" and abs(glyphs[end].size - bottom.size) < 1
                )):
                    end += 1
                numerator, denominator = glyphs[index:lower], glyphs[lower:end]
                a, b = union(numerator), union(denominator)
                left, right = max(a[0], b[0]), min(a[2], b[2])
                width = max(a[2], b[2]) - min(a[0], b[0])
                aligned = right - left >= max(1.5, width * .25) and abs(a[0] + a[2] - b[0] - b[2]) < width * .65
                if inline:
                    aligned = right - left > .45 and abs((a[0] + a[2] - b[0] - b[2]) / 2) < max(2.2, width * .20)
                if aligned and width < 65 and not bottom.font.startswith("CMEX"):
                    px0, px1 = round((min(a[0], b[0]) - x) * scale), round((max(a[2], b[2]) - x) * scale)
                    # A radical in the denominator can reach all the way to
                    # the rule, so use the glyphs on the denominator baseline.
                    denominator_top = min((g.rect[1] for g in denominator if g.char != "√"), default=b[1]) if inline else b[1]
                    py0 = round((a[3] + .3 - y) * scale)
                    py1 = round((denominator_top - y) * scale)
                    if px1 > max(0, px0) and py1 > max(0, py0):
                        if callable(image):
                            image = image()
                        strip = image[max(0, py0):py1, max(0, px0):px1]
                        if strip.size and ((strip < 180).mean(axis=1) >= .72).any():
                            latex = r"\frac{" + render(numerator) + "}{" + render(denominator) + "}"
                            values.append(replace(top, base=baseline, size=nominal, rect=union(numerator + denominator),
                                                  latex=latex))
                            index = end
                            continue
        values.append(top)
        index += 1
    return values


def underbraces(glyphs, nominal, baseline):
    # CMEX represents a horizontal brace as several separate glyphs and rules.
    values = []
    index = 0
    while index < len(glyphs):
        parts = glyphs[index:index + 4]
        if (len(parts) == 4 and all(g.font.startswith("CMEX") and g.base > baseline + nominal * .45 for g in parts)
                and "".join(g.char for g in parts) == "|{z}"):
            start = next((i for i, g in enumerate(values) if g.x >= parts[0].x - 1), len(values))
            end = index + 4
            while end < len(glyphs) and glyphs[end].base > baseline + nominal and glyphs[end].size < nominal:
                end += 1
            if start < len(values):
                latex = r"\underbrace{" + glyph_latex(values[start:], baseline, nominal) + "}"
                if end > index + 4:
                    latex += "_{" + glyph_latex(glyphs[index + 4:end]) + "}"
                values[start:] = [replace(values[start], char="~", base=baseline, size=nominal, latex=latex)]
                index = end
                continue
        values.append(glyphs[index])
        index += 1
    return values


def numbers_in(glyphs, numbers):
    ordered = [g for g in glyphs if g is not None and not g.char.isspace()]
    text = "".join(g.char for g in ordered)
    used = set()
    found = []
    for number in numbers:
        label = "(" + number["value"] + ")"
        x, y, w, h = number["rect"]
        matches = [m.start() for m in re.finditer(re.escape(label), text) if m.start() not in used]
        matches = [i for i in matches if abs(ordered[i + len(label) - 1].rect[2] - (x + w)) < 8
                   and y - 5 <= ordered[i].base <= y + h + 6]
        if matches:
            start = min(matches, key=lambda i: abs(ordered[i].base - (y + h)))
            members = ordered[start:start + len(label)]
            used.add(start)
            found.append((number["value"], union(members), members))
    return found


def display_rows(glyphs):
    if not glyphs:
        return []
    # A display row is anchored by several full-size glyphs. Smaller scripts
    # and the high origins of large operators may lie outside those baselines.
    nominal = max(g.size for g in glyphs)
    dominant = Counter(round(g.base, 1) for g in glyphs if g.size >= nominal * .87
                       and not g.font.startswith("CMEX") and g.char not in ACCENTS)
    baselines = []
    for baseline, count in dominant.most_common():
        if count < 3:
            continue
        if all(abs(baseline - existing) >= max(8, nominal * 1.08) for existing in baselines):
            baselines.append(baseline)
    if not baselines:
        return [glyphs]
    baselines.sort()
    rows = [[] for _ in baselines]
    parent = None
    index = 0
    for glyph in glyphs:
        visual_center = (glyph.rect[1] + glyph.rect[3]) / 2
        y = visual_center + nominal * .23 if glyph.font.startswith("CMEX") else glyph.base
        script = parent and (glyph.size < parent.size * .86 or glyph.char in ACCENTS)
        keep_parent = (script and abs(glyph.base - parent.base) < nominal * .91
                       and parent.x - 1 <= glyph.x <= rows[index][-1].rect[2] + nominal * .5)
        if not keep_parent:
            index = min(range(len(baselines)), key=lambda i: abs(y - baselines[i]))
            parent = glyph
        rows[index].append(glyph)
    return [row for row in rows if row]


def raster_brace(rows, image, region):
    if len(rows) < 2:
        return None
    # A two-row left brace can be drawn as a glyph without a Unicode mapping.
    # Look for a tall, narrow ink component between the equals sign and cases.
    first, last = rows[-2:]
    start = min(g.x for g in first)
    nominal = max(g.size for g in first)
    if abs(row_baseline(first, nominal) - row_baseline(last, nominal)) > nominal * 1.8:
        return None
    for equal in last + first:
        if equal.char != "=" or not 10 < start - equal.rect[2] < nominal * 2.35:
            continue
        x, y = max(0, region[0]), max(0, region[1])
        scale = image_scale(region)
        left, right = equal.rect[2] + 2, start - 2
        top, bottom = union(first)[1] - 2, union(last)[3] + 1
        if callable(image):
            image = image()
        strip = image[max(0, round((top - y) * scale)):round((bottom - y) * scale),
                      max(0, round((left - x) * scale)):round((right - x) * scale)]
        if strip.size and (strip < 170).any(axis=1).sum() > nominal * scale * 1.55:
            return (left + right) / 2
    return None


def piecewise(rows, image, region):
    brace_pieces = {"\uf8f1", "\uf8f2", "\uf8f3", "\uf8f4"}
    brace_rows = [i for i, row in enumerate(rows) if any(g.font.startswith("CMEX") and g.char in brace_pieces for g in row)]
    if len(brace_rows) >= 2:
        left = min(g.x for i in brace_rows for g in rows[i] if g.font.startswith("CMEX") and g.char in brace_pieces)
        first, last = brace_rows[0], brace_rows[-1]
    else:
        left = raster_brace(rows, image, region)
        if left is None:
            return None
        first, last = len(rows) - 2, len(rows) - 1
    prefixes, branches = [], []
    for row in rows[first:last + 1]:
        before = [g for g in row if g.x < left - 1]
        after = [g for g in row if g.x > left + 3]
        if before:
            prefixes.append(inline_latex(before))
        if after:
            branches.append(after)
    if not prefixes or len(branches) < 2:
        return None
    # The condition column has a repeated start. A gap within one expression
    # (for example before a minus sign) need not recur on the other rows.
    starts = Counter()
    for row in branches:
        starts.update(round(second.x / 2) for first, second in zip(row, row[1:]) if second.x - first.rect[2] > 7)
    prefixes = [inline_latex(row) for row in rows[:first]] + prefixes
    head = r" \\ ".join(prefixes)
    split = starts.most_common(1)
    if split and split[0][1] >= 2:
        x = split[0][0] * 2 - 1
        values = [inline_latex([g for g in row if g.x < x]) + " & " + case_condition([g for g in row if g.x >= x])
                  for row in branches]
    else:
        values = [inline_latex(row) for row in branches]
    latex = head + r"\begin{cases}" + r" \\ ".join(values) + r"\end{cases}"
    remaining = rows[last + 1:]
    if remaining:
        latex += r" \\ " + r" \\ ".join(glyph_latex(row) for row in remaining)
    return r"\begin{gathered}" + latex + r"\end{gathered}" if len(prefixes) > 1 or remaining else latex


def case_condition(glyphs):
    for word in ("otherwise", "if", "when"):
        prefix = glyphs[:len(word)]
        if "".join(g.char for g in prefix) == word and all(not g.math for g in prefix):
            return r"\text{" + word + " }" + inline_latex(glyphs[len(word):])
    return inline_latex(glyphs)


def inline_row_break(previous, current):
    return previous.x - current.x > 60 and current.base - previous.base > 7


def inline_spans(glyphs):
    # Preserve the PDF's order so the subscript immediately after a superscript
    # stays attached to the same base character.
    spans, current, positions = [], [], []
    plain = ""
    right_edge = 0
    math_roles = [False] * len(glyphs)
    source = "".join(g.char if g else " " for g in glyphs)
    for match in OPERATOR_WORD.finditer(source):
        start, end = match.span()
        following = next((g for g in glyphs[end:end + 4] if g and not g.char.isspace()), None)
        if following and following.math:
            if not start or source[start - 1].isspace() or source[start - 1] in OPERATORS:
                math_roles[start:end] = [True] * (end - start)

    def flush():
        nonlocal right_edge
        # Upright Computer Modern can also be used for a numeric relation.
        numeric_relation = (any(g.char in "=≤≥≠" for g in current[1:-1])
                            and sum(g.char.isdecimal() for g in current) >= 2)
        if current and (any(g.seed for g in current) or numeric_relation):
            while current and current[-1].char in ".,;:!?":
                current.pop()
                positions.pop()
            if current:
                spans.append((positions[0], positions[-1] + 1, tuple(current)))
        current.clear()
        positions.clear()
        right_edge = 0

    for position, glyph in enumerate(glyphs):
        if glyph is None:
            plain += " "
            # PDFium inserts line breaks within stacked scripts as well.
            continue
        start = len(plain)
        plain += glyph.char
        if glyph.char.isspace():
            continue
        if (math_roles[position] or glyph.math or glyph.char == "µ" or (current and glyph.char == "\u0338")
                or (current and glyph.char in OPERATORS | FORMULA_PUNCTUATION and not glyph.font)):
            # Upright CMR text may be the main paragraph font as well.
            if UPRIGHT_MATH_FONT.match(glyph.font) and glyph.char.isascii() and glyph.char.isalpha() and not math_roles[position]:
                neighbors = [g for g in glyphs[max(0, position - 1):position + 2] if g and g is not glyph]
                if any(g.font == glyph.font and g.char.isascii() and g.char.isalpha() for g in neighbors):
                    flush()
                    continue
            if current:
                previous = current[-1]
                row_break = inline_row_break(previous, glyph)
                limit = max(10, glyph.size, previous.size)
                if (previous.char in OPERATORS or glyph.char in OPERATORS) and not row_break:
                    limit *= 1.75
                has_connection = previous.char in OPERATORS or glyph.char in OPERATORS
                if (row_break and not has_connection) or (
                    not row_break and (abs(glyph.base - previous.base) > 1.5 * max(previous.size, glyph.size)
                                       or glyph.x - right_edge > limit)
                ):
                    flush()
                elif row_break:
                    right_edge = 0
            current.append(glyph)
            positions.append(start)
            right_edge = max(right_edge, glyph.rect[2])
        else:
            flush()
    flush()
    return plain, spans


def inline_script(glyph, nominal, baseline):
    if glyph.char in SCRIPT_DIGITS:
        return "_" if glyph.char in "₀₁₂₃₄₅₆₇₈₉" else "^"
    if glyph.char in ACCENTS or glyph.char == "√" or glyph.font.startswith("CMEX"):
        return None
    delta = glyph.base - baseline
    # TeX uses the same scriptscript size for levels three and deeper.
    small = glyph.size < nominal * .87 or (nominal <= 5.2 and glyph.size <= nominal + .15)
    if small and abs(delta) > max(.76, nominal * .11):
        return "_" if delta > 0 else "^"
    return None


def inline_radicals(glyphs, render):
    result = []
    i = 0
    while i < len(glyphs):
        glyph = glyphs[i]
        if glyph.char != "√" or i + 1 == len(glyphs):
            result.append(glyph)
            i += 1
            continue
        operand = glyphs[i + 1]
        end = i + 2
        # The next atom starts beneath the radical's horizontal shoulder.
        # Group bracketed radicands as an atom as well.
        if operand.char in "([":
            opening = operand.char
            closing = ")" if opening == "(" else "]"
            depth = 1
            while end < len(glyphs) and depth:
                depth += int(glyphs[end].char == opening) - int(glyphs[end].char == closing)
                end += 1
            if depth:
                end = i + 2
        result.append(replace(glyph, base=operand.base, rect=union(glyphs[i:end]),
                              latex=r"\sqrt{" + render(glyphs[i + 1:end]) + "}"))
        i = end
    return result


def inline_latex(glyphs):
    if not glyphs:
        return ""
    nominal = max(g.size for g in glyphs)
    baseline = row_baseline([g for g in glyphs if g.char != "√"] or glyphs, nominal)
    glyphs = operator_glyphs(slash_fractions(inline_relations(glyphs), baseline, nominal, inline_latex))
    glyphs = inline_radicals(glyphs, inline_latex)
    atoms = []
    i = 0
    while i < len(glyphs):
        glyph = glyphs[i]
        if glyph.char in ACCENTS and atoms:
            atoms[-1] = "\\" + ACCENTS[glyph.char] + "{" + atoms[-1].strip() + "}"
        elif atoms and inline_script(glyph, nominal, baseline):
            scripts = {"^": [], "_": []}
            while i < len(glyphs) and (side := inline_script(glyphs[i], nominal, baseline)):
                member = glyphs[i]
                scripts[side].append(replace(member, char=SCRIPT_DIGITS[member.char], base=baseline)
                                     if member.char in SCRIPT_DIGITS else member)
                i += 1
            for side, script in scripts.items():
                if script:
                    atoms[-1] += side + "{" + inline_latex(script) + "}"
            continue
        else:
            if glyph.font.startswith("CMEX") and glyph.char in "DE":
                atoms.append(r"\left\langle " if glyph.char == "D" else r"\right\rangle ")
            else:
                atoms.append({"µ": r"\mu ", "∗": r"\ast "}.get(glyph.char, glyph_token(glyph)))
        i += 1
    return "".join(atoms).strip()


def inline_relations(glyphs):
    negated = {"=": r"\ne ", "∈": r"\notin ", "≤": r"\nleq ", "≥": r"\ngeq "}
    updates, marks = {}, set()
    for i, mark in enumerate(glyphs):
        if mark.char not in ("/", "\u0338"):
            continue
        center_x = (mark.rect[0] + mark.rect[2]) / 2
        for j in range(max(0, i - 3), min(len(glyphs), i + 4)):
            g = glyphs[j]
            if g.char in negated and g.rect[0] <= center_x <= g.rect[2] and abs(g.base - mark.base) < 1.5:
                updates[j] = replace(g, latex=negated[g.char])
                marks.add(i)
                break
    return [updates.get(i, g) for i, g in enumerate(glyphs) if i not in marks]


def render_inline(group, page):
    # A line break does not split a mathematical expression. Each row still
    # needs its own baseline when recovering scripts and horizontal fraction bars.
    cuts = [0] + [i for i in range(1, len(group)) if inline_row_break(group[i - 1], group[i])] + [len(group)]
    pieces = []
    for start, end in zip(cuts, cuts[1:]):
        row = list(group[start:end])
        # Text extraction can list the radical before the numerator even
        # when it surrounds the denominator. The radicand is on the lower row.
        for i in range(len(row) - 2):
            radical, top, bottom = row[i:i + 3]
            if (radical.char == "√" and top.base < radical.base - 1.5 and bottom.base > radical.base + 2
                    and radical.x <= top.x <= bottom.rect[2]):
                row[i:i + 2] = top, radical
        nominal = max(g.size for g in row)
        baseline = row_baseline([g for g in row if g.char != "√"] or row, nominal)
        # Ignore shallow scripts with no plausible numerator and denominator.
        raised = any(g.base < baseline - nominal * .29 and g.char not in ACCENTS for g in row)
        lowered = any(g.base > baseline + nominal * .24 for g in row)
        if raised and lowered and page is not None:
            area = box(union(row), padding=1)
            row = stacked_fractions(row, lambda: np.asarray(page.image(area)), area, nominal, baseline, inline_latex)
        pieces.append(inline_latex(row))
    return " ".join(pieces)


def normalize(text):
    value, offsets = [], []
    for index, char in enumerate(text):
        if char.isspace() or char in "\u00ad\u200b":
            continue
        if char.isascii():
            value.append(char.lower())
            offsets.append(index)
            continue
        for normalized in unicodedata.normalize("NFKC", char).casefold():
            if normalized.isspace():
                continue
            value.append({"−": "-", "’": "'", "‐": "-", "′": "'"}.get(normalized, normalized))
            offsets.append(index)
    return "".join(value), offsets


def inline_for(item, pages):
    glyphs = []
    glyph_pages = {}
    for region in item["regions"]:
        page = pages[region["page"]]
        found = page.within(region["rect"], scripts=True)
        glyphs += found + [None]
        glyph_pages.update((id(g), page) for g in found if g and g.math)
    source, spans = inline_spans(glyphs)
    if not spans:
        return []
    plain_text = item["text"]
    before, old_map = normalize(source)
    after, new_map = normalize(plain_text)
    if not before or not after:
        return []
    if before == after:
        alignment = {i: i for i in range(len(before))}
    else:
        alignment = {}
        for i, j, length in SequenceMatcher(None, before, after, autojunk=False).get_matching_blocks():
            alignment.update((first, second) for first, second in zip(range(i, i + length), range(j, j + length)))
    runs = [(left, right, group, bisect_left(old_map, left), bisect_left(old_map, right))
            for left, right, group in spans]
    inventory = Counter(char for _, _, _, start, stop in runs for char in before[start:stop])
    replacements = []
    missing = Counter()
    for left, right, group, start, stop in runs:
        matches = [alignment[i] for i in range(start, stop) if i in alignment]
        if not matches:
            continue
        lower, upper = matches[0], matches[-1] + 1
        expected = Counter(before[start:stop])
        anchored = False
        lo = -1 if start == 0 else alignment.get(start - 1)
        hi = len(after) if stop == len(before) else alignment.get(stop)
        if lo is not None and hi is not None and lo < lower < upper <= hi:
            # The adjacent text still anchors this span even when PDFKit
            # reordered a numerator, denominator, or superscript.
            observed = Counter(after[lo + 1:hi])
            extra = observed - expected
            common = (observed & expected).total()
            if common >= math.ceil((stop - start) * .60) and extra.total() <= 2 and extra <= inventory:
                lower, upper = lo + 1, hi
                anchored = True
        if not anchored and len(matches) < math.ceil((stop - start) * .55):
            continue
        a, b = new_map[lower], new_map[upper - 1] + 1
        if replacements and a < replacements[-1][1] or b - a > max(12, (right - left) * 1.7):
            continue
        accents = {g.char for g in group if g.char in ACCENTS}
        while a and plain_text[a - 1] in accents and (not replacements or a > replacements[-1][1]):
            a -= 1
        prefix_space = bool(a and plain_text[a - 1].isalnum())
        suffix_space = b < len(plain_text) and plain_text[b].isalnum()
        start_clean = left == 0 or source[left - 1].isspace() or not source[left - 1].isalnum()
        end_clean = right == len(source) or source[right].isspace() or not source[right].isalnum()
        if ((prefix_space and not start_clean) or (suffix_space and not end_clean)
                or (not anchored and (prefix_space or suffix_space) and 3 * len(matches) < 2 * (stop - start))):
            continue
        page = next((glyph_pages[id(g)] for g in group if id(g) in glyph_pages), None)
        latex = render_inline(group, page)
        if valid_latex(latex):
            replacements.append((a, b, latex, prefix_space, suffix_space))
            if anchored:
                missing.update(expected - Counter(normalize(plain_text[a:b])[0]))
    result = [{**utf16_range(plain_text, a, b), "latex": latex,
               "prefixSpace": prefix_space, "suffixSpace": suffix_space}
              for a, b, latex, prefix_space, suffix_space in replacements]
    if result and missing:
        detached = detached_scripts(before, after, alignment, missing, new_map, plain_text)
        detached = [(a, b) for a, b in detached
                    if not any(a < formula_end and formula_start < b for formula_start, formula_end, *_ in replacements)]
        if detached:
            result[0]["detached"] = [utf16_range(plain_text, a, b) for a, b in detached]
    return result


def utf16_range(text, start, end):
    return {"start": len(text[:start].encode("utf-16-le")) // 2,
            "length": len(text[start:end].encode("utf-16-le")) // 2}


def detached_scripts(source, target, alignment, missing, offsets, text):
    """Remove a displaced short fragment only when it accounts for missing glyphs."""
    ranges = []
    first, last = alignment.get(0), alignment.get(len(source) - 1)

    def matches_missing(value):
        return (len(value) == 1 or not (value.isascii() and value.isalpha())) and Counter(value) <= missing

    if first is not None and 0 < first <= 3 and source[:5] == target[first:first + 5]:
        extra = target[:first]
        if len(source) >= 5 and matches_missing(extra):
            ranges.append((0, offsets[first]))
            missing.subtract(Counter(extra))
    if last is not None and 0 < len(target) - last - 1 <= 3 and source[-5:] == target[last - 4:last + 1]:
        extra = target[last + 1:]
        if len(source) >= 5 and matches_missing(extra):
            ranges.append((offsets[last] + 1, len(text)))
            missing.subtract(Counter(extra))
    if missing:
        reverse = {j: i for i, j in alignment.items()}
        for j in range(1, len(target) - 1):
            i = offsets[j]
            if (first is not None and last is not None and first < j < last
                    and j not in reverse and text[i] in ACCENTS and 0 < i < len(text) - 1
                    and text[i - 1].isspace() and text[i + 1].isspace()
                    and j - 1 in reverse and reverse.get(j + 1) == reverse[j - 1] + 1
                    and matches_missing(target[j])):
                ranges.append((i, i + 2))
                missing.subtract(Counter(target[j]))
    return ranges


def complete_pdf_formula(glyphs):
    # A relation in mapped math fonts can be reconstructed from the PDF. Keep
    # image recognition available for suspect mappings and incomplete geometry.
    return any(g.char in "=≤≥≠≈<>" for g in glyphs) and all(
        g.mapped and MATH_FONT.match(g.font) and (
            32 <= ord(g.char) < 127 or g.char in SYMBOLS or g.char in ACCENTS or g.char in SCRIPT_DIGITS
        ) for g in glyphs
    )


def display_for(item, pages, recognizer, stats):
    area = item["region"]
    page = pages[area["page"]]
    region = area["rect"]
    raw = page.within(region)
    numbers = item["numbers"]
    labels = numbers_in(raw, numbers)
    used = {g for _, _, members in labels for g in members}
    mask = [rect for _, rect, _ in labels]
    for number in numbers:
        if not any(label == number["value"] for label, _, _ in labels):
            x, y, w, h = number["rect"]
            width = min(w, 5 * len(number["value"]) + 10)
            mask.append((x + w - width, y, x + w, y + h))
    glyphs = [g for g in raw if g is not None and not g.char.isspace() and g not in used]
    complete = not page.has_unmapped_glyphs(region) and complete_pdf_formula(glyphs)
    glyphs, fractions = display_atoms(page, region, glyphs)
    rows = display_rows(glyphs)
    if len(numbers) <= 1:
        latex = recognize_rows(page, region, mask, rows, recognizer, stats, fractions, complete=complete)
        return [{"latex": latex, "number": numbers[0]["value"] if numbers else None}] if latex else []

    if len(rows) < len(numbers):
        return []

    # Geometry, rather than model tokens, attaches the actual source tags.
    index = 0
    results = []
    for number in numbers:
        index = min(range(index, len(rows)), key=lambda i: abs(np.median([g.base for g in rows[i]]) - number["rect"][1]))
        row = rows[index]
        latex = recognize_rows(page, box(union(row)), mask, [row], recognizer, stats, fractions, complete=complete)
        if not latex:
            return []
        results.append({"latex": latex, "number": number["value"]})
        index += 1
        if index == len(rows) and len(results) < len(numbers):
            return []
    return results


def recognize_rows(page, region, mask, rows, recognizer, stats, fractions=0, *, complete=False):
    glyph_count = sum(len(row) for row in rows)
    ambiguous = any(g.font.startswith("CMEX") and 0xe000 <= ord(g.char) <= 0xf8ff
                    for row in rows for g in row)
    image = pixels = None

    def get_image():
        nonlocal image
        if image is None:
            image = page.image(region, mask)
        return image

    def get_pixels():
        nonlocal pixels
        if pixels is None:
            pixels = np.asarray(get_image())
        return pixels

    geometric_rows = []
    for row in rows:
        nominal = max(g.size for g in row)
        baseline = row_baseline(row, nominal)
        if not fractions:
            row = stacked_fractions(row, get_pixels, region, nominal, baseline, inline_latex)
        geometric_rows.append(underbraces(row, nominal, baseline))
    cases = piecewise(geometric_rows, get_pixels, region)
    if cases and valid_latex(cases):
        stats["display_geometry"] += 1
        return cases
    values = [inline_latex(row) for row in geometric_rows]
    use_model = not glyph_count or (ambiguous and len(rows) <= 2 and region[3] < 42) or (
        not complete and len(rows) == 1 and glyph_count <= 16 and region[3] <= 28)
    if use_model:
        try:
            latex = recognizer(get_image())
        except ValueError:
            latex = None
        native = "".join(values)
        commands = (r"\sum", r"\frac", r"\mathbb", r"\mathcal", r"\leq", r"\geq", r"\min")
        agrees = latex and all(latex.count(token) == native.count(token) for token in (*commands, "=", "^", "_"))
        if latex and (not glyph_count or (ambiguous and not values) or agrees):
            stats["display_image"] += 1
            return latex
    if values and all(valid_latex(value) for value in values):
        stats["display_geometry"] += 1
        return values[0] if len(values) == 1 else r"\begin{gathered}" + r" \\ ".join(values) + r"\end{gathered}"
    if use_model:
        return None
    try:
        latex = recognizer(get_image())
    except ValueError:
        return None
    if latex:
        stats["display_image"] += 1
    return latex


def recognize_document(request, recognizer, stats):
    display_pages = {item["region"]["page"] for item in request["display"]}
    jobs = [((item["region"]["page"],), "display", item) for item in request["display"]]
    for item in request["inline"]:
        indices = tuple(dict.fromkeys(region["page"] for region in item["regions"]))
        if indices:
            jobs.append((indices, "inline", item))
    jobs.sort(key=lambda job: job[0][0])
    last_use = {page: index for index, (indices, _, _) in enumerate(jobs) for page in indices}
    result = {"display": {}, "inline": {}}
    with closing(pdfium.PdfDocument(request["pdf"])) as document:
        pages = {}
        for index, (indices, kind, item) in enumerate(jobs):
            for page in indices:
                if page not in pages:
                    pages[page] = Page(document[page], check_mapping=page in display_pages)
            if kind == "display":
                formulas = display_for(item, pages, recognizer, stats)
            else:
                formulas = inline_for(item, pages)
            if formulas:
                result[kind][item["id"]] = formulas
            # A cross-page paragraph can keep its neighbors alive until their final use.
            for page in indices:
                if last_use[page] == index:
                    pages.pop(page).page.close()
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", required=True, type=Path)
    parser.add_argument("--threads", type=int, default=2)
    parser.add_argument("request", type=Path)
    parser.add_argument("result", type=Path)
    args = parser.parse_args()
    request = json.loads(args.request.read_text())
    recognizer = ImageRecognizer(args.models, max(1, args.threads)) if request["display"] else None
    stats = Counter()
    result = recognize_document(request, recognizer, stats)
    args.result.write_text(json.dumps(result, ensure_ascii=False), encoding="utf-8")
    print("Formula OCR:", dict(stats), file=sys.stderr)


if __name__ == "__main__":
    main()
