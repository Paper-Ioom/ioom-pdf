#!/usr/bin/env python3
"""Local image-to-LaTeX worker for IoomPDF. No inference-time network access."""

import argparse
from bisect import bisect_left, bisect_right
from collections import Counter
from contextlib import closing
from ctypes import byref, c_double, create_string_buffer
from dataclasses import dataclass, replace
from difflib import SequenceMatcher
from functools import cache, cached_property
from hashlib import file_digest, sha256
import json
import math
from pathlib import Path
import platform
import re
import sys
import unicodedata

import numpy as np
from PIL import Image, ImageDraw
import pypdfium2 as pdfium
import pypdfium2.raw as pdf


MATH_FONT = re.compile(r"^(?:TeX-math[ax]\d+$|CM(?:MI|SY|EX|R\d|BX|SS)|LM(?:Math|Roman|Mono|Sans)|MS[AB]M|[A-Za-z-]+Math)")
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
    "∥": r"\Vert ", "∣": r"\mid ", "→": r"\to ", "↔": r"\leftrightarrow ", "⇒": r"\implies ", "⊙": r"\odot ",
    "′": "'", "″": "''", "…": r"\ldots ", "⋯": r"\cdots ", "⊤": r"\top ",
    "◦": r"\circ ", "∘": r"\circ ", "∧": r"\wedge ", "∨": r"\vee ", "¬": r"\neg ",
    "⊆": r"\subseteq ", "∖": r"\setminus ", "∗": r"\ast ",
    "⌊": r"\lfloor ", "⌋": r"\rfloor ", "⌈": r"\lceil ", "⌉": r"\rceil ",
    "⟨": r"\langle ", "⟩": r"\rangle ", "〈": r"\langle ", "〉": r"\rangle ",
    "{": r"\{", "}": r"\}", "%": r"\%", "&": r"\&", "#": r"\#", "_": r"\_",
})
# These Type 1 fonts can expose legacy slot names as unrelated Unicode
# characters. Keep the PDFium text separately for alignment with PDFKit.
TEX_MATHA = {
    "p": "(", "q": ")", "r": "[", "s": "]", "t": "{", "u": "}",
    "“": "=", "´": "−", "`": "+", "ˆ": "×", "¨": "·", "˘": "±", "{": "/",
    "ď": "≤", "ě": "≥", "ă": "<", "ą": ">", "‰": "≠", "«": "≈", "!": "≪",
    "P": "∈", "Y": "∪", "Ð": "←", "@": "∀", "?": "√", "1": "′", "˚": "∗",
}
TEX_MATHX = {"ÿ": "∑", "ř": "∑", "ˆ": "(", "˙": ")", "´": "(", "¯": ")", "a": "√"}
SYMBOLS.update({"ϵ": r"\epsilon ", "≪": r"\ll ", "Ω": r"\Omega ", "∪": r"\cup ", "←": r"\gets ", "∀": r"\forall "})


# Only use these slots for glyphs with ink. CR and space may instead be
# layout inserted by PDFium. The same code points in text fonts stay untouched.
CMEX_SLOTS = {0: "(", 1: ")", 2: "[", 3: "]", 13: "∥", 16: "(", 17: ")", 18: "(", 19: ")",
              20: "[", 21: "]", 32: "("}

# For subset fonts these slots can be reassigned. Only translate known glyph
# names from the page's PDF /Differences table, never arbitrary PDF strings.
MATH_GLYPH_NAMES = {
    "summationtext": "∑", "summationdisplay": "∑", "producttext": "∏", "productdisplay": "∏",
    "integraltext": "∫", "integraldisplay": "∫", "bardbl": "∥", "vextenddouble": "∥",
    "vextendsingle": "|", "bracelefttp": "⎧", "braceleftmid": "⎨", "braceleftbt": "⎩", "braceex": "⎪",
    "bracehtipupleft": "|", "bracehtipdownright": "{", "bracehtipdownleft": "z", "bracehtipupright": "}",
    "prime": "′", "emptyset": "∅", "union": "∪", "arrowleft": "←", "arrowright": "→",
    "element": "∈", "nabla": "∇", "universal": "∀", "lessequal": "≤", "greaterequal": "≥",
    "asteriskmath": "∗", "negationslash": "\u0338", "reflexsubset": "⊆", "epsilon1": "ϵ",
    **{stem + suffix: symbol for stem, symbol in (
        ("parenleft", "("), ("parenright", ")"), ("bracketleft", "["), ("bracketright", "]"),
        ("braceleft", "{"), ("braceright", "}"), ("radical", "√")
    ) for suffix in ("big", "Big", "bigg", "Bigg")},
}


def tex_encoding(font):
    if font == "txex":
        return {"!": ")", '"': "[", "#": "]", "P": "∑", "X": "∑", "Q": "∏", "Y": "∏",
                "R": "∫", "Z": "∫", "p": "√", "q": "√", "r": "√", "s": "√"}
    if re.fullmatch(r"TeX-matha\d+", font):
        return TEX_MATHA
    if re.fullmatch(r"TeX-mathx\d+", font):
        return TEX_MATHX
    if re.fullmatch(r"CMEX\d+", font):
        # Large brackets, wide hats and fixed-size radicals in Computer Modern.
        return {'"': "[", "#": "]", "!": ")", "h": "[", "i": "]", "b": "ˆ", "c": "ˆ", "d": "ˆ",
                "p": "√", "q": "√", "r": "√", "s": "√"}
    if re.fullmatch(r"CMSY\d+", font):
        return {"k": "∥"}
    return {}


ACCENTS = {"¯": "bar", "ˆ": "hat", "˜": "tilde", "˙": "dot", "̈": "ddot", "⃗": "vec"}
SCRIPT_DIGITS = dict(zip("⁰¹²³⁴⁵⁶⁷⁸⁹₀₁₂₃₄₅₆₇₈₉", "01234567890123456789"))
OPERATORS = set("=+-−±×·∈∉≈≠≤≥∣|/<>→∼")
FORMULA_PUNCTUATION = set("()[]{}.,;:!?")
NAMED_OPERATORS = {"argmax": r"\operatorname{arg\,max} ", "argmin": r"\operatorname{arg\,min} ",
                   "sign": r"\operatorname{sign} ", "w.p.": r"\text{w.p.}\quad ",
                   **{name: "\\" + name + " " for name in ("min", "max", "log", "ln", "exp", "lim", "sin", "cos", "sup", "inf")}}
NAMED_OPERATORS.update({"softmax": r"\operatorname{softmax} ", "polylog": r"\operatorname{polylog} ", "and": r"\quad\text{and}\quad "})
OPERATOR_WORD = re.compile(r"softmax|polylog|w\.p\.|argmax|argmin|sign|min|max|log|ln(?=\()|exp|lim|sin|cos|sup|inf")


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
    raw_char: str | None = None

    @property
    def math(self):
        return bool(MATH_FONT.match(self.font)) or (
            self.char in SYMBOLS and self.char not in FORMULA_PUNCTUATION and self.char not in "%&#_"
        ) or self.char in ACCENTS or self.char in SCRIPT_DIGITS

    @property
    def seed(self):
        return self.math and not UPRIGHT_MATH_FONT.match(self.font)


class Page:
    def __init__(self, page, *, check_mapping=False, math_glyphs=None):
        self.page = page
        self.math_glyphs = math_glyphs or {}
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
            matrix = pdf.FS_MATRIX()
            upright = self.rotation == 0
            page_left, page_top = self.l, self.t
            for index in range(text.count_chars()):
                char_id = source_id = unicode_at(raw, index)
                # CMEX slot 13 is an extensible double bar. PDFium also emits
                # synthetic CRs, which have no painted box or CMEX font.
                if (char_id <= 32 and box_at(raw, index, left, right, bottom, top)
                        and right.value > left.value and top.value > bottom.value):
                    length = font_at(raw, index, font_buffer, len(font_buffer), None)
                    face = font_buffer.value.split(b"+")[-1] if 0 < length <= len(font_buffer) else b""
                    name = self.math_glyphs.get(face.decode(errors="replace"), {}).get(str(char_id))
                    if name is not None and mapping_error_at(raw, index):
                        if name in MATH_GLYPH_NAMES:
                            char_id = ord(MATH_GLYPH_NAMES[name])
                    elif (face.startswith(b"CMEX") or face == b"txex") and char_id in CMEX_SLOTS:
                        char_id = ord(CMEX_SLOTS[char_id])
                    elif face.startswith(b"CMMI") and char_id == 15:
                        char_id = ord("ϵ")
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
                    font_names[name] = font_info = (font, bool(MATH_FONT.match(font)), tex_encoding(font))
                font, math_font, encoding = font_info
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
                raw_char = chr(char_id)
                char = encoding.get(raw_char, raw_char) if source_id == char_id else raw_char
                if source_id in (18, 19, 20, 21):
                    raw_char = chr(source_id)
                size = size_at(raw, index)
                # Some publishers set Tf to one unit and scale the text
                # matrix instead. Its vertical axis includes rotation.
                if 0 < size <= 1.5 and pdf.FPDFText_GetMatrix(raw, index, byref(matrix)):
                    effective = size * math.hypot(matrix.c, matrix.d)
                    if 2 <= effective <= 256:
                        size = effective
                if (font.startswith("CMEX") and char in "()" and source_id == ord(char)
                        and mapping_error_at(raw, index) and rectangle[3] - rectangle[1] > 2.7 * size):
                    # In CMEX slots 40/41 encode the largest fixed braces.
                    char = "{" if char == "(" else "}"
                if char == "\\" and (font.startswith("CMSY") or font == "txsy"):
                    char = "∖"
                if font.startswith("CMSY") and char in "06" and mapping_error_at(raw, index):
                    # The legacy symbol font stores a prime and a negation
                    # overlay in slots that look like text digits.
                    char = "′" if char == "0" else "\u0338"
                if font == "txsyc" and char == "," and mapping_error_at(raw, index):
                    # TX slot 44 is a struck equality. A punctuation mark has
                    # much less ink and must never trigger this substitution.
                    width, height = rectangle[2] - rectangle[0], rectangle[3] - rectangle[1]
                    if .4 * size < width < .9 * size and .4 * size < height < .9 * size:
                        char = "≠"
                yield Glyph(char, font, size, *origin, rectangle, mapped=mapped,
                            raw_char=raw_char if raw_char != char else None)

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
        # PDFium reports a path in its immediate container's coordinate system.
        # Objects arrive depth first. Each parent form contributes one transform.
        transforms = [pdfium.PdfMatrix()]
        kinds = [pdf.FPDF_PAGEOBJ_PATH, pdf.FPDF_PAGEOBJ_FORM, pdf.FPDF_PAGEOBJ_IMAGE]
        for path in self.page.get_objects(filter=kinds, max_depth=6):
            if path.level >= len(transforms) or transforms[path.level] is None:
                continue
            transform = transforms[path.level]
            if path.type == pdf.FPDF_PAGEOBJ_FORM:
                del transforms[path.level + 1:]
                try:
                    transforms.append(path.get_matrix().multiply(transform))
                except pdfium.PdfiumError:
                    transforms.append(None)
                continue
            # Some older TeX exports paint a scaled 1 × 1 stencil instead
            # of a path. Check the mask metadata without decoding any bitmap.
            stencil = path.type == pdf.FPDF_PAGEOBJ_IMAGE
            segments = 0 if stencil else pdf.FPDFPath_CountSegments(path.raw)
            if not stencil and not 2 <= segments <= 5:
                continue
            try:
                if stencil and path.get_size() != (1, 1):
                    continue
                left, bottom, right, top = path.get_pos()
                if stencil:
                    meta = path.get_metadata()
                    if meta.bits_per_pixel != 1 or meta.colorspace != pdf.FPDF_COLORSPACE_UNKNOWN:
                        continue
            except pdfium.PdfiumError:
                continue
            a = self.point(*transform.on_point(left, bottom))
            b = self.point(*transform.on_point(right, top))
            x0, x1 = sorted((a[0], b[0]))
            # PDFium expands stroked line bounds on both sides. Larger TX
            # rules exceed 1.2 pt even though their centerline is horizontal.
            max_height = 1.6 if segments == 2 and x1 - x0 >= 4 else 1.2
            if x1 - x0 >= 1.7 and abs(a[1] - b[1]) <= max_height:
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


SCAN_COST_LIMIT = .075
PAIR_COST_LIMIT = .02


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
    def split_decoder(self):
        # Old installs and custom models still use their original decoder.
        if self.models is None or self.threads != 2 or not (self.models / "decoder-v1.json").is_file():
            return None
        try:
            manifest = json.loads((self.models / "decoder-v1.json").read_text())
            if (not isinstance(manifest, dict) or manifest.get("machine") != platform.machine()
                    or manifest.get("runtime") != self.runtime[0].__version__):
                return None
            for name in ("decoder.onnx", "decoder_image.onnx", "decoder_step.onnx"):
                with (self.models / name).open("rb") as handle:
                    if manifest.get(name) != file_digest(handle, "sha256").hexdigest():
                        return None
            return self.session("decoder_image"), self.session("decoder_step")
        except Exception as exc:
            # Optional cache: a partial installation or an incompatible
            # runtime must not prevent use of the original model.
            print(f"Formula decoder cache unavailable: {exc}", file=sys.stderr)
            return None

    @cached_property
    def decoder(self):
        return self.split_decoder[1] if self.split_decoder else self.session("decoder")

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
        factor = min(1, limit)
        input_image = self.tensor(image, factor)
        target = (int(np.argmax(self.resizer.run(None, {"input": input_image})[0])) + 1) * 32
        if abs(target - input_image.shape[-1]) >= 32:
            factor = min(limit, target / image.width)
            input_image = self.tensor(image, factor)
        value = self._decode(input_image)[0]
        if value and (r"\left" in value or r"\right" in value or value.count(r"\bar") > 1):
            width = round(image.width * factor)
            primary = value
            # An unmatched \right cannot render. Recheck just below the
            # resizer's 32-pixel bin, never delete a delimiter by guessing.
            if not paired_fences(value):
                value = self.recheck_fences(image, width)
            if width >= 256 and primary.count(r"\bar") > 1:
                value = self.recheck_accent_scope(image, width, compact_scan(primary), value)
        self.cache[key] = value
        return value

    def recheck_accent_scope(self, image, width, primary, value):
        """Check repeated indexed bases after a broken read or inconsistent accent scopes."""
        inside = re.compile(r"\\bar\{([A-Za-z])(_\{[A-Za-z0-9]+\})\}")
        outside = re.compile(r"\\bar\{([A-Za-z])\}\}?(_\{[A-Za-z0-9]+\})")
        indexed = set(inside.findall(primary))
        if value:
            indexed.intersection_update(outside.findall(primary))
        if not indexed:
            return value
        # Sample the low end of the next smaller 32-pixel bin. Require two
        # identical full readings, including the entire tail after the indices.
        alternate = self.confirmed_read(image, image.width, (width - 60, width - 56))
        if not alternate or not indexed.issubset(outside.findall(alternate)):
            return value
        if not value:
            return alternate
        # For renderable input, only move an index out of the accent. Compare
        # the two styles of norm fences without changing the original fences.
        def key(text):
            fixed = text.replace(r"\left\|", r"\|").replace(r"\right\|", r"\|")
            return scan_vote_key(re.sub(r"\{(\\bar\{[A-Za-z]\})\}(?=_)", r"\1", fixed))

        proposed = inside.sub(lambda m: r"\bar{" + m[1] + "}" + m[2] if m.groups() in indexed else m[0], primary)
        return proposed if key(proposed) == key(alternate) else value

    def recheck_fences(self, image, width):
        if width < 64:
            return None
        reads = self.scan_candidates(image, image.width, (width - 16, width - 8), require_pair=True)
        first = next(reads, None)
        if not first or first[1] > PAIR_COST_LIMIT:
            return None
        second = next(reads, None)
        if not second or second[1] > PAIR_COST_LIMIT:
            return None
        # A slanted equality bar is typographic. Do not relax the direction
        # or strictness of the relation, or any script on the operands.
        def relation_style(value):
            return re.sub(r"\\(geq|leq)slant(?![a-zA-Z])", r"\\\1", value)

        return first[0] if relation_style(first[0]) == relation_style(second[0]) else None

    def _decode(self, input_image, *, score=False):
        context = self.encoder.run(None, {"input": input_image})[0]
        feed = {"context": context}
        if self.split_decoder:
            # Keys and values depend on this image alone. Never reuse them
            # across crops, scales or pages. Token attention still sees every prefix.
            project, _ = self.split_decoder
            feed = dict(zip((item.name for item in project.get_outputs()), project.run(None, feed), strict=True))
        decoder = self.decoder
        # Bound a malformed/repeating decode by the width of the valid crop.
        max_tokens = min(208, max(36, input_image.shape[-1] // 3))
        if score:
            max_tokens = min(208, max(72, input_image.shape[-1] // 2))
        cost = 0.
        tokens = np.empty((1, max_tokens + 1), dtype=np.int64)
        mask = np.ones(tokens.shape, dtype=bool)
        tokens[0, 0] = 1
        for i in range(1, max_tokens + 1):
            feed["x"], feed["mask"] = tokens[:, :i], mask[:, :i]
            logits = decoder.run(None, feed)[0][0, -1]
            token = int(np.argmax(logits))
            if score:
                cost += math.log(float(np.exp(logits - logits[token]).sum()))
                # Every future term is nonnegative. Even padding all the
                # way to the token cap with zero-cost tokens cannot save this read.
                if cost / max_tokens >= SCAN_COST_LIMIT:
                    return None, math.inf
            # A view of the last row retains the whole prefix × vocabulary
            # allocation. Release it before the next decoder call.
            del logits
            if token == 2:
                value = self.tokenizer.decode(tokens[0, 1:i].tolist()).replace(" ", "").replace("Ġ", " ").strip()
                value = value.replace(r"\bf{", r"\mathbf{").replace(r"\bold{", r"\mathbf{")
                return (value, cost / i) if valid_latex(value) else (None, math.inf)
            tokens[0, i] = token
            if score and i >= 32 and i % 8 == 0:
                # Do not spend the rest of the token budget on a decoder
                # loop that already fails the complete-candidate check.
                prefix = self.tokenizer.decode(tokens[0, 1:i + 1].tolist())
                if repeated_scan_text(prefix.replace(" ", "").replace("Ġ", " ")):
                    return None, math.inf
        return None, math.inf

    def scan_candidates(self, image, em, targets=(16, 19, 21), *, seen=None, require_pair=False):
        """Use the measured tag height as a font scale. Cost ranks decodes of the same ink."""
        limit = min(672 / image.width, 192 / image.height)
        if seen is None:
            seen = set()

        def read(target):
            factor = min(limit, target / em)
            size = max(1, round(image.width * factor)), max(1, round(image.height * factor))
            if size in seen:
                return None
            seen.add(size)
            value, cost = self._decode(self.tensor(image, factor), score=True)
            if value:
                value = compact_scan(value).removeprefix("{}")
            if value and cost < SCAN_COST_LIMIT and plausible_scan(value):
                return value, cost
            return None

        if require_pair:
            # Probe the larger size (closest to the failed full-width read)
            # first. A single rejection makes a two-out-of-two vote impossible.
            # Preserve the caller's preference between equivalent TeX spellings.
            smaller, larger = targets
            high = read(larger)
            if high and high[1] <= PAIR_COST_LIMIT:
                low = read(smaller)
                if low and low[1] <= PAIR_COST_LIMIT:
                    yield low
                    yield high
            return

        first = None
        for target in targets:
            candidate = read(target)
            if not candidate:
                continue
            yield candidate
            # Only the initial pass can end early. Explicit retries
            # (scripts, ambiguous letters, fractions) retain all votes.
            value, cost = candidate
            if targets == (16, 19, 21) and cost <= .0075:
                if value == first:
                    return
                first = value

    def scanned(self, image, em, *, observe=None):
        image = trim_ink(image)
        if image.height < .4 * em or image.width < em:
            return None
        # A multi-line derivation can put the LHS above and entirely to the
        # left of the next line. Require the relation in the second crop.
        ink = np.asarray(image) < 155
        bands = ink_bands(ink.any(axis=1), .40 * em)
        if len(bands) == 2:
            top, bottom = [ink[a:b].any(axis=0).nonzero()[0] for a, b in bands]
            if top[-1] < bottom[0]:
                parts = [trim_ink(image.crop((0, a, image.width, b))) for a, b in bands]
                lhs, rhs = [best_scan(self.scan_candidates(part, em)) for part in parts]
                if lhs and rhs and rhs.startswith("=") and "=" not in lhs:
                    return r"\begin{gathered}" + lhs + r" \\ " + rhs + r"\end{gathered}"
                return None

        grid = scan_grid(ink, em)
        # Share actual (unpadded) sizes across retries of this crop only.
        # Targets above the model limit all decode the very same pixels.
        seen = set()
        choices = list(self.scan_candidates(image, em, seen=seen))
        if grid:
            kind, _, rows, columns = grid
            # Whole-image recognition can turn a matrix into a binomial or
            # drop a column. Check both dimensions before trusting its cells.
            whole = best_scan((v, cost) for v, cost in choices if matches_grid(v, kind, len(rows), len(columns)))
            return whole or self.scan_cells(image, em, grid)
        fractions = {v.count(r"\frac") for v, _ in choices}
        if len(fractions) > 1 and max(fractions) >= 3:
            minimum = nested_fraction_count(ink, em)
            if minimum >= 3:
                # Slight changes to the horizontal raster can separate a
                # small numerator from its bar at low scan resolutions.
                for ratio in (.96, 1.04):
                    adjusted = image.resize((round(image.width * ratio), image.height), Image.Resampling.LANCZOS)
                    choices.extend(self.scan_candidates(adjusted, em, (20,)))
                choices.extend(self.scan_candidates(image, em, (23,), seen=seen))
                return best_scan((v, c) for v, c in choices if v.count(r"\frac") >= minimum)
        retry = ()
        if not choices or min(cost for _, cost in choices) > .015:
            retry = (20, 22)
        elif len({v.count("_") for v, _ in choices}) > 1:
            # Resolve a disputed script using two intermediate scales.
            retry = (17, 22)
        if retry:
            choices.extend(self.scan_candidates(image, em, retry, seen=seen))
        result = best_scan(choices)
        if result and disputed_calligraphy(result, choices):
            result = self.confirm_calligraphy(result, image, ink, em, choices, retry, seen=seen)
        elif result:
            result = self.verify_local_read(result, image, ink, em, choices, seen=seen)
        if result and "_{-}" in result:
            result = scan_identifiers(result, ink, em)
        primary = ambiguous_letters(result) if result else []
        if not primary:
            # A short, sans-serif v can be decoded as a capital. Inspect
            # only this scripted position. Other capitals stay untouched.
            if not result or "V" not in result or leading_italic(result) != "V":
                return result
            primary = ["V"]
        shape = None
        if len(primary) == 1 and leading_italic(result) == primary[0]:
            shape = leading_italic_shape(image, ink, em, result)
        reads = list(choices)
        output = self.resolve_italic(image, em, result, primary, choices, retry, shape, reads, seen=seen)
        if (observe is not None and shape and shape.letter and not leading_fraction(result)
                and (shape.strong or primary != ["V"])):
            observe(image, ink, em, shape, reads, output)
        return output

    def confirmed_read(self, image, em, scales, *, seen=None):
        """Two distinct raster sizes must agree, with at least one low-loss decode."""
        winner = None
        # Keep the original visitation order when another pass shares the sizes.
        paired = len(scales) == 2 and seen is None
        for value, cost in self.scan_candidates(image, em, scales, seen=seen, require_pair=paired):
            if cost > PAIR_COST_LIMIT:
                continue
            if winner is not None:
                if value == winner[0] and min(cost, winner[1]) <= .01:
                    return value
                return None
            winner = value, cost
        return None

    def verify_local_read(self, result, image, ink, em, choices, *, seen=None):
        """Use the original pixels to arbitrate a narrow dispute. Never guess a new identifier."""
        def read(start, stop, scales):
            part = trim_ink(image.crop((start, 0, stop, image.height)))
            return self.confirmed_read(part, em, scales)

        # A weak single read can move the font of a repeated argument
        # across the equals sign. Check BOTH sides, retaining '=' on the right.
        if ("(" in result and "=" in result and sum(c <= .02 for _, c in choices) == 1
                and any(v == result and .0075 < c <= .02 for v, c in choices)):
            lhs, _, rhs = plain_alphabet(result).partition("=")
            arg = re.fullmatch(r"(?:\\[a-zA-Z]+|[A-Za-z])\(([A-Z])\)", lhs)
            if (arg and lhs == result.partition("=")[0] and not ambiguous_letters(result)
                    and len(re.findall(r"(?<![A-Za-z])" + arg[1] + r"(?![A-Za-z])", rhs)) >= 2
                    and set(CALLIGRAPHIC.findall(result)) <= {arg[1]}):
                relation = scanned_equals(ink, em)
                if relation and 0 < (cut := relation[0] - relation[1]) < .45 * image.width:
                    left = read(0, cut, (21, 22, 20, 23))
                    if (left and left.startswith(lhs.partition("(")[0] + "(")
                            and plain_alphabet(left) == lhs and CALLIGRAPHIC.findall(left) == [arg[1]]):
                        right = read(cut, image.width, (16.5, 18.5))
                        if right == "=" + rhs:
                            return left + right
                        # A crop may start too close to a summation limit.
                        # Never override a conflicting, confirmed local read.
                        if (not right and CALLIGRAPHIC.search(result) and
                                self.confirmed_read(image, em, (18, 20), seen=seen) == lhs + "=" + rhs):
                            return left + "=" + rhs

        # A bracketed blackboard-bold operator is small relative to a long
        # continuation line. All tokens following the letter must agree.
        if result.startswith(r"=\mathbb{"):
            pattern = re.compile(r"=\\mathbb\{[A-Z]\}\[[^][]+\]")
            candidates = {v for v, c in choices if c <= .02 and pattern.match(v)}
            if (result in candidates and len(candidates) > 1
                    and len({v.partition("}")[2] for v in candidates}) == 1):
                bands = ink_bands(ink.any(axis=0), .35 * em)
                end = next((b for _, b in bands if 2.5 * em <= b <= .6 * image.width), None)
                if end:
                    prefix = read(0, end, (16, 18))
                    for v in candidates:
                        if prefix == pattern.match(v)[0]:
                            return v

        # A bar and a tilde may differ by a single pixel. Locate an isolated
        # relation between wide gaps, then verify the entire disputed suffix.
        if (r"\bar{" in result or r"\tilde{" in result) and any(
                (r"\tilde{" in v) != (r"\tilde{" in result) for v, _ in choices):
            relation = re.compile(r"(\\(?:geq?|leq?)(?![A-Za-z])|[=<>])")
            sides = relation.split(result)
            if len(sides) != 3 or not (suffix := sides[2].lstrip()):
                return result
            alternatives = {}
            for value, cost in choices:
                parts = relation.split(value)
                if cost <= .05 and len(parts) == 3 and parts[1] == sides[1]:
                    other = parts[2].lstrip()
                    corrected = verified_accents(suffix, other)
                    if corrected and corrected != suffix:
                        alternatives[other] = corrected
            if alternatives:
                bands = ink_bands(ink.any(axis=0), .35 * em)
                cuts = [(a, bands[i + 1][0]) for i, (a, b) in enumerate(bands)
                        if 0 < i < len(bands) - 1 and .45 * em < b - a < .9 * em
                        and .25 * image.width < a and b < .75 * image.width]
                if len(cuts) == 1:
                    start, end = cuts[0]
                    right = read(end, image.width, (19, 21))
                    if right in alternatives:
                        # Recheck the opposite side too. Its only allowed change
                        # is the sizing of a single matched pair of norm fences.
                        left = read(0, start, (16, 18))
                        lhs = sides[0].rstrip()
                        fixed = re.fullmatch(r"\\left\\\|([^|]+)\\right\\\|(.*)", lhs)
                        if left == lhs or fixed and left == r"\|" + fixed[1] + r"\|" + fixed[2]:
                            return left + result[len(lhs):-len(suffix)] + alternatives[right]
        return result

    def confirm_calligraphy(self, result, image, ink, em, choices, retry, *, seen=None):
        """Verify a single change of alphabet on the short side of an equality."""
        relation = scanned_equals(ink, em)
        if not relation:
            return None
        end, width, _, _ = relation
        if end - width > image.width * .45 or end <= width:
            return None
        plain = plain_alphabet(result)
        lhs, equals, rhs = plain.partition("=")
        if not equals or not lhs or not rhs or ambiguous_letters(plain):
            return None
        # The same symbol must have been read in both alphabets in this
        # formula. Do not repair an unrelated letter or a different script.
        disputed = {m[1] for v, cost in choices if cost <= .02 and plain_alphabet(v) == plain
                    for m in CALLIGRAPHIC.finditer(v) if m[1] in lhs and m[1] in rhs}
        if len(disputed) != 1:
            return None
        left = trim_ink(image.crop((0, 0, end - width, image.height)))
        local = list(self.scan_candidates(left, em, (21, 22), require_pair=True))
        if len(local) != 2 or local[0][0] != local[1][0] or max(c for _, c in local) > PAIR_COST_LIMIT:
            return None
        styled = local[0][0]
        if (min(c for _, c in local) > .0075 or plain_alphabet(styled) != lhs
                or CALLIGRAPHIC.findall(styled) != list(disputed)):
            return None
        # Require two full decodes matching every token outside the
        # proposed change. Never count a capped or repeated scale twice.
        support = sum(v == plain and c <= .02 for v, c in choices)
        if support < 2 and not retry and min(672 / image.width, 192 / image.height) * em > 22:
            for v, c in self.scan_candidates(image, em, (20, 22), seen=seen):
                support += int(v == plain and c <= .02)
                if support >= 2:
                    break
        return styled + "=" + rhs if support >= 2 else None

    def resolve_italic(self, image, em, result, primary, choices, retry, shape, reads, *, seen=None):
        if primary == ["V"] and shape is None:
            # A tall capital needs no substitution. If the rest is split
            # between two low-loss reads, break the tie at smaller sizes
            # without letting a different letter change the capital.
            capitals = [(v, c) for v, c in choices if c <= .02 and leading_italic(v) == "V"]
            if not retry and len({v for v, _ in capitals}) > 1:
                capitals.extend((v, c) for v, c in self.scan_candidates(image, em, (14, 15), seen=seen)
                                if c <= .02 and leading_italic(v) == "V")
                return best_scan(capitals)
            return result
        if primary == ["V"] and not shape.strong:
            return None
        if shape is not None and shape.letter is None:
            return None

        def alternatives():
            for v, cost in self.scan_candidates(image, em, (14, 15), seen=seen):
                reads.append((v, cost))
                yield v

        alternate = alternatives()
        if shape:
            # Agreement about the first letter says nothing about other
            # symbols. Require independent support for the rest of the
            # expression, especially if another letter or script changed.
            rest = replace_leading_italic(result)

            def supports_rest(candidate, cost):
                return cost <= .02 and replace_leading_italic(candidate) == rest

            supporting = [cost for v, cost in choices if supports_rest(v, cost)]
            if not supporting:
                return None
            # Two mediocre votes can outvote a better reading of a
            # different symbol. Ask for another vote in this case.
            disputed = (len(supporting) == 2 and min(supporting) > .0075
                        and min(c for _, c in choices) < min(supporting))
            if len(supporting) < 2 or disputed:
                # A retry above might already include scale 22. Never count
                # an identical decode twice as corroborating evidence.
                if retry:
                    return None
                if disputed:
                    # Interpolate between the primary targets (16, 19, 21).
                    # Enlarging again can lose a small nested superscript.
                    extra = (18, 20)
                elif primary == ["V"]:
                    extra = (18, 14, 15)
                elif shape.strong and min(supporting) <= .0075:
                    extra = (22, 14, 15)
                else:
                    extra = (22,)
                # For a capped tensor, a larger target would only repeat
                # the final primary decode. Smaller targets can still help.
                limit = min(672 / image.width, 192 / image.height) * em
                extra = tuple(scale for scale in extra if scale < limit)
                for v, cost in self.scan_candidates(image, em, extra, seen=seen):
                    reads.append((v, cost))
                    if supports_rest(v, cost):
                        break
                else:
                    # For a weak letter, an alternative read can only
                    # nominate a local candidate for page corroboration.
                    if (not shape.strong and not leading_fraction(result)
                            and len({replace_leading_italic(v) for v, c in choices if c <= .02}) > 1):
                        for v in alternate:
                            if leading_italic(v) == shape.letter:
                                break
                    return None
            if primary == [shape.letter]:
                return result
            # A close match needs an actual decoder vote at the same
            # position. Strong, well-separated shapes can supply a letter
            # that every scale confused, but only after the rest was verified.
            if not shape.strong:
                def agrees(v):
                    return (leading_italic(v) == shape.letter
                            and leading_fraction(v) == leading_fraction(result))

                if not any(agrees(v) for v, _ in choices) and not any(agrees(v) for v in alternate):
                    return None
            # Keep all other tokens, including the winning scripts.
            return replace_leading_italic(result, shape.letter)
        first = ambiguous_letters(next(alternate, ""))
        if first != primary and len(first) == len(primary):
            if ambiguous_letters(next(alternate, "")) == first:
                return None
        return result

    def scan_cells(self, image, em, grid):
        kind, end, rows, columns = grid
        prefix = trim_ink(image.crop((0, 0, end, image.height)))
        lhs, lines = None, []
        for top, bottom in rows:
            cells = []
            for left, right in columns:
                # Isolated digits are highly ambiguous to the decoder. Keep
                # the printed "LHS =" with each cell and require agreement.
                cell = image.crop((left, top, right, bottom))
                height = max(prefix.height, cell.height)
                pair = Image.new("L", (prefix.width + round(.3 * em) + cell.width, height), 255)
                pair.paste(prefix, (0, (height - prefix.height) // 2))
                pair.paste(cell, (pair.width - cell.width, (height - cell.height) // 2))
                options = []
                for value, cost in self.scan_candidates(trim_ink(pair), em, (19, 22, 16)):
                    head, sep, body = value.partition("=")
                    if head and sep and body and body[0] not in "^_=" and (lhs is None or head == lhs):
                        options.append((value, cost))
                        if cost < .005:
                            break
                value = best_scan(options)
                if not value:
                    return None
                lhs, body = value.split("=", 1)
                cells.append(body)
            lines.append("&".join(cells))
        return lhs + r"=\begin{" + kind + "}" + r" \\ ".join(lines) + r"\end{" + kind + "}"


def ink_bands(projection, gap):
    """Half-open intervals of ink separated by at least gap blank pixels."""
    points = np.flatnonzero(projection)
    if not len(points):
        return []
    groups = np.split(points, np.flatnonzero(np.diff(points) > gap) + 1)
    return [(int(group[0]), int(group[-1]) + 1) for group in groups]


def nested_fraction_count(ink, em):
    """Count inner bars with ink above and below, within a larger fraction."""
    bars = []
    margin = max(2, round(.05 * em))
    for y in range(margin, len(ink) - margin):
        for left, right in ink_bands(ink[y], 1):
            if right - left < .32 * em or ink[y - margin:y + margin + 1:2 * margin, left:right].any():
                continue
            if not any(abs(y - cy) <= margin and abs(x - left) <= margin for cy, x, _ in bars):
                bars.append((y, left, right))
    if not bars:
        return 0
    center, start, end = max(bars, key=lambda b: b[2] - b[1])
    count = 1
    for y, left, right in bars:
        if left < start or right > end or abs(center - y) < em * .35:
            continue
        top, bottom = (0, center - margin) if y < center else (center + margin, len(ink))
        middle = (left + right) // 2
        area = ink[:, middle - margin:middle + margin + 1]
        if area[top:y - margin].any() and area[y + margin:bottom].any():
            count += 1
    return count


def scan_grid(ink, em):
    """Detect a small, regularly spaced array following a printed equals sign."""
    height, width = ink.shape
    if height < 1.8 * em:
        return None
    spans = ink_bands(ink.any(axis=0), 1)
    tall = [i for i, (a, b) in enumerate(spans)
            if b - a < .7 * em and ink[:, a:b].any(axis=1).mean() > .94]
    if not tall or tall[0] < 2 or len(tall) > 2:
        return None
    left, start = spans[tall[0]]
    x, end = spans[tall[0] - 1]
    bars = ink_bands(ink[:, x:end].any(axis=1), 1)
    if len(bars) != 2 or any(b - a > .12 * em for a, b in bars) or end - x < .4 * em:
        return None
    delimiter = ink[:, left:start]
    if len(tall) == 2 and spans[tall[1]][1] == width:
        stop = spans[tall[1]][0]
        kind = "bmatrix" if delimiter.mean(axis=0).max() > .85 else "pmatrix"
    elif (len(tall) == 1 and delimiter.shape[1] >= .25 * em
          and delimiter.mean(axis=0).max() < .85
          and delimiter[height // 3:2 * height // 3].any(axis=0).mean() > .5):
        stop, kind = width, "cases"
    else:
        return None
    inside = ink[:, start:stop]
    rows = ink_bands(inside.any(axis=1), .25 * em)
    columns = [(start + a, start + b) for a, b in ink_bands(inside.any(axis=0), .72 * em)]
    if not (2 <= len(rows) <= 4 and 2 <= len(columns) <= 4 and len(rows) * len(columns) <= 12):
        return None
    if kind == "cases" and len(columns) != 2:
        return None
    if any(not ink[y:z, a:b].any() for y, z in rows for a, b in columns):
        return None
    return kind, end, rows, columns


def matches_grid(value, kind, height, width):
    if r"\begin{" + kind + "}" not in value:
        opening, closing = {"bmatrix": ("[", "]"), "pmatrix": ("(", ")"), "cases": (r"\{", ".")}[kind]
        if not (r"\begin{array}" in value and opening in value and closing in value):
            return False
    rows = value.split(r"\\")
    return len(rows) == height and all(row.count("&") == width - 1 for row in rows)


def compact_scan(value):
    return re.sub(r"(?<![a-zA-Z]) +| +(?![a-zA-Z])", "", value)


def repeated_scan_text(value):
    return re.search(r"(.{12,})\1", compact_scan(value)) is not None


def paired_fences(value):
    r"""Check scalable delimiter order and TeX grouping, ignoring commands like \rightarrow."""
    if r"\left" not in value and r"\right" not in value:
        return True
    stack = []
    for token in re.findall(r"\\\\|\\[{}]|\\(?:left|right)(?![a-zA-Z])|[{}]", value):
        if token in ("{", r"\left"):
            stack.append(token)
        elif token in ("}", r"\right"):
            expected = "{" if token == "}" else r"\left"
            if not stack or stack.pop() != expected:
                return False
    return not stack


def plausible_scan(value):
    if any(token in value for token in (r"\atop", r"\overset", r"\frac{}", "^{}", "_{}", "=^", "=_")):
        return False
    if not paired_fences(value):
        return False
    envs = re.findall(r"\\begin\{([a-z]+)\}", value)
    if envs != list(reversed(re.findall(r"\\end\{([a-z]+)\}", value))):
        return False
    if not envs and (r"\\" in value or "&" in value or "begin{" in value or "end{" in value):
        return False
    # Reject a decoder loop which repeats the same equation in the same crop.
    return not repeated_scan_text(value)


CALLIGRAPHIC = re.compile(r"(?:\\mathcal\s*\{\s*|\{\s*\\cal\s+)([A-Z])\s*\}")


def incomplete_call(value, image):
    """Check a truncated list or repeated final argument against printed punctuation."""
    if "=" not in value or value.count(",") < 2 or "(" not in value:
        return False
    match = re.fullmatch(r"[^()=]+=[^()=]+\(([^()]+)(\)?)[.]?", compact_scan(value))
    if not match or r"\," in match[1]:
        return False

    def simple_index(item):
        return re.sub(r"\{\\(?:it|rm) ([a-zA-Z])\}", r"{\1}", item)

    args = match[1].split(",")
    if len(args) < 3:
        return False
    truncated = not match[2] and not args[-1]
    repeated = match[2] and simple_index(args[-1]) == simple_index(args[-2])
    if not (truncated or repeated):
        return False
    # Legitimate functions can repeat arguments. Require a tall closing
    # fence and corroborating comma strokes in the original crop.
    image = trim_ink(image)
    ink = np.asarray(image) < 155
    relation = scanned_equals(ink, .8 * image.height)
    if not relation:
        return False
    end, width, top, bottom = relation
    center = (top + bottom) / 2
    runs = ink_bands(ink[:, end:].any(axis=0), 1)
    commas = 0
    for a, b in runs:
        if b - a > .5 * width:
            continue
        ys = np.flatnonzero(ink[:, end + a:end + b].any(axis=1))
        if (a, b) == runs[-1] and ys[0] < center - .5 * width and ys[-1] > center + .5 * width:
            return commas >= 2 and (truncated or commas == len(args) - 2)
        if (.08 * width <= b - a <= .28 * width and .28 * width <= ys[-1] - ys[0] + 1 <= .55 * width
                and center < ys[0] < center + .4 * width):
            commas += 1
    return False


def verified_accents(original, other):
    """Transfer only accent names. Keep every group, script and operand in the original."""
    command = re.compile(r"\\(?:bar|tilde)(?=\{)")
    # A redundant group after a binary operator or opening parenthesis
    # may enclose a single accented atom. Never strip a command argument.
    grouping = re.compile(r"(?<=[(=+,\-])\{(\\(?:bar|tilde)\{(?:\\[a-zA-Z]+|[a-zA-Z])\})\}")
    if command.split(grouping.sub(r"\1", original)) != command.split(grouping.sub(r"\1", other)):
        return None
    names = iter(command.findall(other))
    return command.sub(lambda _: next(names), original)


def plain_alphabet(value):
    return compact_scan(CALLIGRAPHIC.sub(r" \1 ", value))


def disputed_calligraphy(result, choices):
    # A plain winner can also have lost the only calligraphic occurrence.
    if not any(r"\cal" in v or r"\mathcal" in v for v, _ in choices):
        return False
    reads = [v for v, cost in choices if cost <= .02]
    letters = {letter for v in (*reads, result) if r"\cal" in v or r"\mathcal" in v
               for letter in CALLIGRAPHIC.findall(v) if letter in CALLIGRAPHIC.sub("", v)}
    for letter in letters:
        def positions(value):
            tokens = CALLIGRAPHIC.sub(lambda m: "@" + m[1], value)
            return tuple(t.startswith("@") for t in re.findall("@?" + letter, tokens))

        expected = positions(result)
        votes = [positions(v) for v in reads]
        if any(v != expected for v in votes) and (not any(expected) or votes.count(expected) < 2):
            return True
    return False


IDENTIFIER_JOIN = re.compile(r"(?<![a-zA-Z\\])((?:[a-z] *){3,})_\{-\}(?=(?: *[a-z]){3,})")


def scan_identifiers(value, ink, em):
    """Disambiguate repeated literal underscores from mathematical subscripts."""
    count = value.count("_{-}")
    if count < 2 or len(IDENTIFIER_JOIN.findall(value)) != count:
        return value
    # An integer raster can round the edge of either bar outwards.
    # Keep the strict width bound for all other callers.
    relation = scanned_equals(ink, em, round_width=True)
    if not relation:
        return value
    end, _, upper, lower = relation
    center = (upper + lower) / 2
    # A literal underscore is below the baseline. A minus sign in an
    # index normally sits higher and is shorter. Require one row of
    # matching, isolated strokes and a one-to-one count.
    for y in range(round(center + .36 * em), min(len(ink), round(center + .55 * em))):
        runs = [(a, b) for a, b in ink_bands(ink[y, end:], 1) if .45 * em <= b - a <= .8 * em]
        if len(runs) != count:
            continue
        gap = max(2, round(.15 * em))
        if all(ink[y-gap:y+gap, end+a+1:end+b-1].any(axis=1).sum() <= .13 * em for a, b in runs):
            return value.replace("_{-}", r"\_")
    return value


AMBIGUOUS_LETTER = re.compile(r"\\nu(?![a-zA-Z])|(?<![a-zA-Z\\])v(?![a-zA-Z])")


def ambiguous_letters(value):
    return AMBIGUOUS_LETTER.findall(value)


LEADING_ITALIC = re.compile(r"[^=]*=\{*(?:\\frac\{)?(v|V|\\nu)(?=[_^])")


def leading_italic(value):
    match = LEADING_ITALIC.match(value) if value.count("=") == 1 else None
    return match[1] if match else None


def replace_leading_italic(value, replacement=""):
    match = LEADING_ITALIC.match(value) if value.count("=") == 1 else None
    if not match:
        return None
    return value[:match.start(1)] + replacement + value[match.end(1):]


def leading_fraction(value):
    return value.partition("=")[2].lstrip("{").startswith(r"\frac{")


@dataclass(frozen=True, slots=True)
class ItalicMatch:
    # A missing letter means a plausible but inconclusive shape. Returning
    # no match at all is reserved for unrelated typefaces or layouts.
    letter: str | None
    strong: bool = False


@cache
def italic_profiles():
    """Unit-length stroke profiles for v and nu, built once per worker."""
    # Left/right extents of each stroke at selected heights on an 18-unit
    # grid. Measured on isolated glyphs, independently of the test formulas.
    # At the join, the second stroke may narrow to zero.
    rows = (0, 1, 2, 4, 6, 8, 10, 12, 14, 16, 17)
    # Stroke boundaries in tenths of a unit, paired v then nu.
    shapes = (
        (
            # txfonts
            (
                (28, 2, 29, 35, 38, 41, 42, 44, 45, 45, 46),
                (55, 58, 60, 64, 67, 69, 71, 73, 75, 70, 60),
                (126, 123, 126, 139, 133, 122, 108, 93, 75, 60, 50),
                (150, 157, 159, 155, 146, 135, 120, 104, 88, 70, 60),
            ),
            (
                (39, 2, 23, 39, 44, 48, 49, 48, 46, 43, 42),
                (55, 61, 65, 71, 74, 76, 75, 72, 70, 66, 58),
                (142, 135, 134, 133, 126, 114, 98, 81, 66, 60, 50),
                (171, 173, 171, 159, 145, 130, 115, 98, 82, 66, 58),
            ),
            # pxfonts
            (
                (13, 9, 69, 55, 40, 29, 23, 20, 21, 29, 39),
                (94, 90, 82, 69, 58, 51, 47, 46, 50, 99, 84),
                (130, 119, 114, 142, 141, 137, 131, 120, 105, 99, 84),
                (155, 162, 165, 165, 161, 155, 145, 134, 119, 99, 84),
            ),
            (
                (43, 26, 9, 43, 47, 48, 48, 48, 48, 47, 47),
                (65, 67, 68, 69, 70, 70, 71, 72, 73, 80, 73),
                (158, 141, 143, 146, 141, 132, 118, 101, 82, 80, 73),
                (169, 175, 176, 170, 159, 146, 130, 113, 97, 80, 73),
            ),
        ),
        (
            # stix
            (
                (50, 9, 23, 25, 20, 14, 8, 3, 1, 7, 17),
                (67, 65, 62, 57, 51, 45, 40, 34, 33, 94, 75),
                (122, 119, 121, 139, 141, 136, 128, 116, 100, 94, 75),
                (151, 155, 158, 157, 153, 148, 140, 130, 116, 94, 75),
            ),
            (
                (37, 0, 20, 26, 29, 32, 36, 39, 43, 46, 48),
                (51, 53, 54, 58, 61, 65, 68, 72, 97, 76, 64),
                (154, 151, 147, 140, 131, 121, 107, 90, 97, 76, 64),
                (162, 161, 159, 154, 147, 139, 128, 114, 97, 76, 64),
            ),
            # libertinust1math
            (
                (30, 3, 0, 21, 17, 12, 8, 4, 4, 9, 18),
                (58, 58, 55, 51, 46, 42, 37, 33, 32, 86, 71),
                (102, 99, 102, 115, 115, 112, 106, 97, 84, 86, 71),
                (130, 135, 138, 138, 136, 132, 126, 117, 105, 86, 71),
            ),
            (
                (29, 2, 2, 30, 31, 32, 33, 34, 35, 37, 37),
                (53, 54, 55, 55, 57, 58, 59, 60, 62, 60, 51),
                (131, 125, 123, 124, 121, 110, 96, 80, 64, 60, 51),
                (155, 157, 155, 148, 136, 123, 109, 94, 78, 60, 51),
            ),
        ),
        (
            # cmbright
            (
                (0, 2, 3, 6, 9, 13, 16, 19, 23, 26, 27),
                (25, 26, 28, 31, 34, 38, 41, 44, 46, 65, 60),
                (135, 129, 123, 111, 100, 88, 76, 65, 53, 65, 60),
                (159, 153, 147, 136, 124, 112, 101, 89, 77, 65, 60),
            ),
            (
                (37, 35, 33, 28, 25, 20, 16, 11, 8, 3, 1),
                (61, 60, 58, 53, 49, 44, 41, 36, 32, 59, 35),
                (160, 156, 153, 147, 137, 125, 109, 89, 60, 59, 35),
                (182, 181, 178, 171, 162, 150, 135, 116, 93, 59, 35),
            ),
            # mathpazo
            (
                (12, 9, 70, 54, 40, 29, 22, 20, 21, 29, 39),
                (94, 89, 82, 69, 58, 51, 46, 45, 50, 99, 84),
                (130, 119, 114, 142, 141, 137, 130, 120, 105, 99, 84),
                (155, 161, 165, 165, 161, 154, 146, 134, 118, 99, 84),
            ),
            (
                (44, 29, 13, 40, 38, 37, 35, 33, 32, 33, 37),
                (64, 66, 66, 66, 64, 63, 61, 59, 60, 80, 66),
                (154, 146, 145, 140, 133, 125, 116, 104, 86, 80, 66),
                (171, 170, 166, 157, 148, 138, 128, 116, 101, 80, 66),
            ),
        ),
        # Wide sans-serif (Arev). The right stroke extends beyond
        # the normal 18-unit square, especially near the top.
        (
            (
                (3, 1, 25, 36, 42, 45, 48, 52, 55, 59, 62),
                (48, 56, 62, 68, 72, 75, 79, 82, 87, 109, 104),
                (170, 164, 158, 147, 136, 124, 113, 101, 91, 109, 104),
                (199, 196, 190, 178, 167, 155, 144, 132, 121, 109, 104),
            ),
            (
                (4, 2, 25, 39, 44, 46, 47, 47, 47, 47, 47),
                (48, 58, 64, 70, 73, 76, 76, 76, 111, 91, 81),
                (173, 171, 168, 160, 149, 135, 116, 97, 111, 91, 81),
                (201, 199, 197, 190, 179, 167, 151, 132, 111, 91, 81),
            ),
        ),
    )
    heights = np.arange(18)

    def profile(shape, width):
        x = np.arange(width)

        def stroke(left, right):
            return np.clip(np.minimum(right, x + 1) - np.maximum(left, x), 0, 1)

        edges = [np.interp(heights, rows, col)[:, None] / 10 for col in shape]
        ink = np.minimum(1, stroke(*edges[:2]) + stroke(*edges[2:]))
        # Approximate horizontal and vertical sampling blur.
        for _ in range(2):
            padded = np.pad(ink, ((1, 1), (0, 0)))
            ink = (.6 * ink + .2 * (padded[2:] + padded[:-2])).T
        return ink / np.linalg.norm(ink)

    return tuple(np.stack([profile(shape, width) for shape in group])
                 for group, width in zip(shapes, (18, 18, 18, 22), strict=True))


def italic_scores(image, x, y, width, templates):
    """Compare both strokes and the tip, allowing a three-pixel registration error."""
    scores = np.zeros(len(templates))
    rows, cols = templates.shape[1:]
    for ratio in (.82, .87, .92):
        scale = width * ratio / 18
        crop = image.transform((cols + 6, rows + 6), Image.Transform.AFFINE,
                               (scale, 0, x - 3 * scale, 0, scale, y - 3 * scale),
                               resample=Image.Resampling.BILINEAR, fillcolor=255)
        ink = 1 - np.asarray(crop) / 255.
        patches = np.lib.stride_tricks.sliding_window_view(ink, (rows, cols))
        norms = np.linalg.norm(patches, axis=(-2, -1))
        similarity = np.einsum("xyij,kij->xyk", patches, templates) / np.maximum(norms[..., None], 1e-6)
        scores = np.maximum(scores, similarity.max(axis=(0, 1)))
    # Compare the two letter identities across typefaces. Two fonts
    # agreeing on a letter must not count as competing hypotheses.
    return scores.reshape(-1, 2).max(axis=0)


def classify_italic(scores):
    peak = scores.max()
    gap = abs(scores[0] - scores[1])
    if peak < .94:
        return None
    if gap < .010:
        return ItalicMatch(None)
    letter = "v" if scores[0] > scores[1] else r"\nu"
    return ItalicMatch(letter, strong=bool(peak >= .95 and gap >= .025))


def scanned_equals(ink, em, *, round_width=False):
    """Return the bounds of a single isolated pair of horizontal bars."""
    relations = []
    for left, end in ink_bands(ink.any(axis=0), 1):
        width = end - left
        if not max(14, .46 * em) <= width <= (math.ceil(.8 * em) if round_width else .8 * em):
            continue
        part = ink[:, left:end]
        bars = ink_bands(part.any(axis=1), 1)
        if len(bars) == 2 and all(b - a <= .21 * width and part[a:b].any(axis=0).mean() > .86
                                  for a, b in bars):
            relations.append((end, width, bars[0][0], bars[1][1]))
    return relations[0] if len(relations) == 1 else None


def leading_italic_shape(image, ink, em, value):
    """Locate one scripted v/nu immediately after a printed equals sign or atop a fraction."""
    if not leading_italic(value):
        return None
    relation = scanned_equals(ink, em)
    if relation is None:
        return None
    end, width, upper, lower = relation
    start = end + 2
    # Horizontal bar spacing relative to its length is a useful proxy
    # for x-height. Allow neighbouring sizes to compete at the boundary.
    aspect = (lower - upper) / width
    center = (upper + lower) / 2
    # The first part of a scripted letter excludes its trailing index.
    # A cropped capital V can look exactly like a short sans-serif v.
    # Check the full-height stroke before considering any local patch.
    rhs = ink[:, start:]
    numerator_top = None
    if leading_fraction(value):
        bars = np.flatnonzero(rhs.sum(axis=1) > .65 * rhs.shape[1])
        if not len(bars):
            return None
        rhs = rhs[:bars[0]]
        rows = np.flatnonzero(rhs.any(axis=1))
        if not len(rows):
            return None
        numerator_top = int(rows[0])
    capital = leading_italic(value) == "V"
    if capital and not short_initial_stroke(rhs, width):
        return None
    candidates = []
    ranges = ((.44, .62, 1.), (.39, .53, .91), (.27, .44, .81))
    for (low, high, scale), templates in zip(ranges, italic_profiles()[:-1], strict=True):
        if low <= aspect <= high:
            scores = score_leading_italic(image, start, center, width * scale, numerator_top, len(rhs), templates)
            if scores is not None:
                candidates.append(scores)
    # Compare identities within the best-fitting size. A nu in one
    # typeface can resemble a smaller v in a different typeface.
    match = classify_italic(max(candidates, key=np.max)) if candidates else None
    if capital and not match:
        # Only retry for a physically short capital with no regular fit.
        # The broader window also captures more of the neighbouring script.
        if .39 <= aspect <= .53:
            scores = score_leading_italic(image, start, center, width * .94, numerator_top, len(rhs),
                                          italic_profiles()[-1])
            if scores is not None and max(scores) >= .97 and abs(scores[0] - scores[1]) >= .04:
                return classify_italic(scores)
        # The observed height contradicts V but does not distinguish v
        # from nu on its own. Keep the preview rather than guessing.
        return ItalicMatch(None)
    return match


def short_initial_stroke(rhs, width):
    cols = np.flatnonzero(rhs.any(axis=0))
    if not len(cols):
        return False
    body = rhs[:, cols[0]:cols[0] + round(.44 * width)]
    spans = ink_bands(body.any(axis=1), 1)
    return len(spans) == 1 and .55 * width <= spans[0][1] - spans[0][0] < width


def score_leading_italic(image, start, center, width, numerator_top, bottom, templates):
    if numerator_top is None:
        top, height = round(center - .44 * width), round(.92 * width)
    else:
        top, height = numerator_top, round(.87 * width)
    if top < 0 or top + height > bottom:
        return None
    band = np.asarray(image)[top:top + height, start:]
    cols = np.flatnonzero((band < 165).any(axis=0))
    if not len(cols) or cols[0] + .6 * width > band.shape[1]:
        return None
    return italic_scores(image, start + cols[0], top, width, templates)


def operand_patch(image, left, right):
    if right <= left:
        return None
    body = trim_ink(image.crop((left, 0, right, image.height)))
    if min(body.size) < 6 or body.width > 3 * body.height:
        return None
    ink = 1. - np.asarray(body.resize((20, 20), Image.Resampling.BILINEAR), dtype=np.float32) / 255
    return body.size, ink / max(np.linalg.norm(ink), 1e-6)


def same_operand(a, b, minimum):
    return (a is not None and b is not None
            and all(abs(x - y) <= 2 for x, y in zip(a[0], b[0]))
            and float(np.sum(a[1] * b[1])) >= minimum)


class PageScanVotes:
    """Corroborate an existing reading with a distinct, already accepted display."""

    def __init__(self):
        self.anchors = {}
        self.pending = []

    def observe(self, item, image, ink, em, shape, reads, output):
        if len(self.anchors) + len(self.pending) >= 64:
            return
        relation = scanned_equals(ink, em)
        if not relation:
            return
        end, width, _, _ = relation
        # A key removes just the disputed glyph. Every other token, including
        # indices and exponents, must already occur in this crop's own decode.
        if output:
            if not valid_latex(output) or leading_italic(output) != shape.letter:
                return
        else:
            local = [v for v, c in reads if c <= .02 and leading_italic(v) and not leading_fraction(v)]
            votes = Counter(replace_leading_italic(v, shape.letter) for v in local)
            candidates = {v for v in votes if valid_latex(v) and len(ambiguous_letters(v)) == 1}
            # A weak profile still needs a local reading of the letter.
            # If that reading disagrees on the left, require two separate
            # local votes for the rest and an exact match of the entire RHS.
            right = {v.partition("=")[2] for v in local}
            eligible = {v for v in candidates if shape.strong or v in local
                        or (votes[v] >= 2 and v.partition("=")[2] in right)}
            if len(candidates) < 2 or not eligible:
                return
        lhs = operand_patch(image, 0, end - width)
        runs = ink_bands(ink[:, end:].any(axis=0), .18 * width)
        tail = operand_patch(image, end + runs[-1][0], end + runs[-1][1]) if runs else None
        if output:
            key = replace_leading_italic(output)
            # Two competing anchors make the reference ambiguous.
            self.anchors[key] = None if key in self.anchors else (shape.letter, lhs, tail)
        else:
            self.pending.append((item, candidates, eligible, shape.letter, lhs, tail))

    def restore(self, display, stats):
        # Never propagate a rescued reading to a third equation. Resolve only
        # after collecting all independent anchors, regardless of page order.
        for item, candidates, eligible, letter, lhs, tail in self.pending:
            if item["id"] in display:
                continue
            lhs_only = len({v.partition("=")[2] for v in candidates}) == 1
            tail_only = len({re.sub(r"(?<=[+-])(?:[a-zA-Z]|\\[a-zA-Z]+)$", "", v)
                             for v in candidates}) == 1
            matches = []
            for value in eligible:
                anchor = self.anchors.get(replace_leading_italic(value))
                if not anchor or anchor[0] == letter:
                    continue
                if ((lhs_only and same_operand(lhs, anchor[1], .95)) or
                        (tail_only and same_operand(tail, anchor[2], .98))):
                    matches.append(value)
            if len(matches) == 1:
                display[item["id"]] = [{"latex": matches[0], "number": item["numbers"][0]["value"]}]
                stats["display_image"] += 1
                stats["page_confirmed"] += 1


def scan_vote_key(value):
    # Keep control words intact and distinguish x^{ab} from x^{a}b.
    # A whole atom may have extra braces, as in x={\frac{a}{b}}.
    tokens = [t for t in re.findall(r"\\[a-zA-Z]+|\\.|[^\s]", value) if t != r"\,"]
    groups = [[]]
    for i, token in enumerate(tokens):
        if token == "{":
            groups.append([])
        elif token == "}":
            if len(groups) == 1:
                return value
            inner = groups.pop()
            outer = groups[-1]
            prev = outer[-1] if outer else ""
            argument = prev in ("^", "_", "]") or (isinstance(prev, str) and prev.startswith("\\"))
            second = len(outer) >= 2 and outer[-2] in (
                r"\frac", r"\dfrac", r"\tfrac", r"\binom", r"\dbinom", r"\tbinom",
                r"\overset", r"\underset", r"\stackrel", r"\textcolor")
            scoped = any(t in (r"\cal", r"\bf", r"\it", r"\rm", r"\sf", r"\tt", r"\color") for t in inner)
            base = i + 1 < len(tokens) and tokens[i + 1] in ("^", "_")
            if scoped or len(inner) != 1 and (argument or second or base):
                outer.append(tuple(inner))
            else:
                outer.extend(inner)
        else:
            groups[-1].append(r"\bar" if token == r"\overline" else token)
    return tuple(groups[0]) if len(groups) == 1 else value


def best_scan(choices):
    choices = list(choices)
    if not choices:
        return None
    # Group only for voting. Emit an original candidate, including its styling.
    values = {value for value, _ in choices}
    if len(values) == 1:
        return choices[0][0]
    keys = {value: scan_vote_key(value) for value in values}
    votes = Counter(keys[value] for value, _ in choices)
    return min(choices, key=lambda entry: entry[1] - .012 * votes[keys[entry[0]]])[0]


def valid_latex(latex):
    if not latex or "$" in latex or re.search(r"(\\qquad\s*){4,}", latex):
        return False
    if not latex.isascii() and any(ch in ACCENTS or ch in BRACE_PARTS or unicodedata.category(ch) == "Co"
                                   for ch in latex):
        return False
    depth = 0
    # A row terminator followed immediately by a grouped cell is not \{.
    for token in re.finditer(r"\\\\|\\[{}]|[{}]", latex):
        if token.group() == "{":
            depth += 1
        elif token.group() == "}":
            depth -= 1
            if depth < 0:
                return False
    return depth == 0


BRACE_PARTS = {"\uf8f1", "\uf8f2", "\uf8f3", "\uf8f4", "⎧", "⎨", "⎩", "⎪"}


def case_brace(glyphs):
    """Identify an unmatched tall left brace, fixed-size or built from pieces."""
    pieces = [g for g in glyphs if g.font.startswith(("CMEX", "txex")) and g.char in BRACE_PARTS]
    if len(pieces) >= 2 and max(g.x for g in pieces) - min(g.x for g in pieces) < 1:
        return replace(pieces[0], char="{", rect=union(pieces))
    braces = [g for g in glyphs if g.char in "{}" and g.font.startswith(("CMEX", "txex"))
              and g.rect[3] - g.rect[1] >= 1.75 * g.size]
    return braces[0] if len(braces) == 1 and braces[0].char == "{" else None


def unsupported_math_glyph(glyph):
    # A comma in the TX complementary symbol font can be a relation (≠).
    # Other fonts can expose delimiter pieces as private-use code points.
    # Remaining bracket fragments indicate incomplete runs. CMEX case
    # braces have their own reconstruction path after row separation.
    if glyph.char in BRACE_PARTS and glyph.font.startswith(("CMEX", "txex")):
        return False
    return ((glyph.font == "txsyc" and glyph.char == ",") or
            "\uf8eb" <= glyph.char <= "\uf8f0" or "\uf8f6" <= glyph.char <= "\uf8fb" or
            (unicodedata.category(glyph.char) == "Co" and not glyph.font.startswith("CMEX")))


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
        if char in "QY∏":
            return r"\prod "
        if char in "RZ∫":
            return r"\int "
        if ord(char) >= 0xe000:
            return ""
    if (font.startswith("MSBM") or font == "txsyb") and char.isascii() and char.isupper():
        return r"\mathbb{" + char + "}"
    if (font.startswith("CMSY") or font == "txsy") and char.isascii() and char.isupper():
        return r"\mathcal{" + char + "}"
    if char in "οΟ":
        return "o" if char == "ο" else "O"
    value = SYMBOLS.get(char, char)
    if (font.startswith(("CMBX", "CMMIB")) or font in ("rtxb", "NimbusRomNo9L-Medi")) and char.isalpha():
        return (r"\boldsymbol{" if not char.isascii() else r"\mathbf{") + value.strip() + "}"
    return value


def operator_glyphs(glyphs):
    source = "".join(g.char for g in glyphs)
    values = []
    index = 0
    while index < len(glyphs):
        g = glyphs[index]
        match = OPERATOR_WORD.match(source, index) if g.font.startswith(("CMR", "Nimbus", "LMRoman", "CMTT")) else None
        if g.font in ("URWPalladioL-Roma", "Palatino-Roman"):
            # These upright faces also carry the surrounding prose. Recognize
            # an isolated operator, never a substring such as "cos" in "cost".
            match = OPERATOR_WORD.match(source, index)
            if match and any(0 <= i < len(glyphs) and glyphs[i].font == g.font
                             and glyphs[i].char.isalpha() and abs(glyphs[i].base - g.base) < .8
                             for i in (index - 1, match.end())):
                match = None
        if g.font.startswith("CMMI"):
            candidate = OPERATOR_WORD.match(source, index)
            if (candidate and source[candidate.end():candidate.end() + 1] == "("
                    and (index == 0 or not source[index - 1].isalpha())):
                match = candidate
        if source.startswith("and", index) and g.font.startswith("Nimbus") and (
                index == 0 or glyphs[index - 1].font != g.font) and (
                index + 3 == len(glyphs) or glyphs[index + 3].font != g.font):
            match = re.compile("and").match(source, index)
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
            # A tall radical can enclose a full fraction. Resolve the interior
            # before replacing its glyphs, leaving neighboring rules available.
            inner = [rule for rule in rules if left - .5 <= rule[0] and rule[1] <= right + .5
                     and y + 1 < rule[2] < radical.rect[3]]
            original = contents
            if inner:
                contents, _ = vector_fractions(contents, inner, size)
                for rule in inner:
                    rules.remove(rule)
            atom = geometry_atom(radical, [radical] + contents, radical.x, row_baseline(contents, size),
                                 size, r"\sqrt{" + inline_latex(contents) + "}")
            glyphs[index] = atom
            glyphs = [g for g in glyphs if g not in original]
            rules.remove((left, right, y))
    return glyphs


def glyph_center(glyph):
    x0, y0, x1, y1 = glyph.rect
    return (x0 + x1) / 2, (y0 + y1) / 2


def operator_limits(glyphs):
    """Attach limits to the ink rectangle even when PDF text order interleaves them."""
    glyphs = list(glyphs)
    large = [g for g in glyphs if g.font.startswith(("CMEX", "TeX-mathx", "txex")) and g.char in "X∑Y∏Z∫"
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
                # Adjacent sums can have limits separated by less than one word
                # space. A limit belongs to the nearest operator on this row.
                if any(abs(glyph_center(other)[1] - center_y) < operator.size * .4
                       and abs(glyph_center(other)[0] - x) < abs(center_x - x) for other in large):
                    continue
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


def consume_overlines(glyphs, rules):
    """Distinguish a short accent drawn just above a letter from a fraction."""
    glyphs = list(glyphs)
    for rule in rules[:]:
        left, right, y = rule
        width = right - left
        inside = [g for g in glyphs if left <= glyph_center(g)[0] <= right]
        letters = [g for g in inside if g.char.isalpha() and g.latex is None
                   and .2 * g.size <= width <= 1.1 * g.size
                   and .50 * g.size < g.base - y < 1.05 * g.size
                   and 0 < g.rect[1] - y < .28 * g.size
                   and abs(glyph_center(g)[0] - (left + right) / 2) < .16 * g.size]
        if len(letters) != 1:
            continue
        letter = letters[0]
        # The numerator above the main fraction bar cannot belong to an
        # accent inside its denominator.
        ceiling = max((level for a, b, level in rules if level < y and a <= left and right <= b),
                      default=-math.inf)
        if any(max(ceiling, y - 1.15 * letter.size) < glyph_center(g)[1] <= y for g in inside):
            continue
        index = glyphs.index(letter)
        glyphs[index] = replace(letter, latex=r"\bar{" + glyph_token(letter).strip() + "}")
        rules.remove(rule)
    return glyphs


def vector_fractions(glyphs, rules, nominal):
    """Reduce fraction rules inside-out before separating the display baselines."""
    glyphs = list(glyphs)
    count = 0
    active = set(rules)
    for left, right, y in sorted(active, key=lambda rule: (rule[1] - rule[0], rule[2])):
        above, below = [], []
        neighbors = [other_y for a, b, other_y in active if abs(other_y - y) > .9
                     and min(b, right) - max(a, left) > .72 * min(b - a, right - left)]
        ceiling = max((level for level in neighbors if level < y), default=-math.inf)
        floor = min((level for level in neighbors if level > y), default=math.inf)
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
            # A lower limit or a norm index extends beyond the baseline of
            # its denominator. Let fraction_row check it against that row.
            reach = 2.05 if g.size < nominal * .87 else 1.65
            if abs(distance) < .75 or abs(distance) > nominal * reach or not ceiling < y - distance < floor:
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
        # A fraction typeset in scriptscript glyphs may itself be an
        # exponent. Keep its smaller scale unless it shares the row axis.
        member_size = max(g.size for g in numerator + denominator)
        size = member_size / .7 if member_size < nominal * .6 else nominal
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


def join_extensible_bars(glyphs):
    joined = []
    for g in glyphs:
        if joined and g.char in "∥|" and (g.font.startswith("CMEX") or g.font == "txex"):
            prev = joined[-1]
            if (prev.char == g.char and prev.font == g.font and abs(prev.x - g.x) < .5
                    and abs(prev.rect[3] - g.rect[1]) < 1):
                joined[-1] = replace(prev, rect=union([prev, g]))
                continue
        joined.append(g)
    return [replace(g, base=glyph_center(g)[1] + .25 * g.size)
            if g.font == "txex" and g.char in "∥∑∏∫" else g for g in joined]


def join_extensible_delimiters(glyphs):
    """Recover matched parentheses and brackets. Leave broken runs unresolved."""
    pieces = {"\uf8eb": ("\uf8ec", "\uf8ed", "("), "\uf8f6": ("\uf8f7", "\uf8f8", ")"),
              "\uf8ee": ("\uf8ef", "\uf8f0", "["), "\uf8f9": ("\uf8fa", "\uf8fb", "]")}
    result, openings = [], []
    i = 0
    while i < len(glyphs):
        first = glyphs[i]
        if not first.font.startswith(("txex", "CMEX")) or first.char not in pieces:
            result.append(first)
            i += 1
            continue
        extension, end, token = pieces[first.char]
        j = i + 1
        while j < len(glyphs) and glyphs[j].char == extension:
            j += 1
        if j == len(glyphs) or glyphs[j].char != end:
            return glyphs
        group = glyphs[i:j + 1]
        if any(g.font != first.font or abs(g.x - first.x) > .5 or
               g.rect[1] <= prev.rect[1] or abs(g.rect[1] - prev.rect[3]) > first.size * .2
               for prev, g in zip(group, group[1:])):
            return glyphs
        left, top, right, bottom = union(group)
        if token in "([":
            openings.append((right, top, bottom, token))
        else:
            if not openings:
                return glyphs
            edge, y0, y1, opening = openings.pop()
            if (opening + token not in ("()", "[]") or left <= edge or
                    max(abs(top - y0), abs(bottom - y1)) > first.size * .25):
                return glyphs
        result.append(replace(first, char=token, rect=(left, top, right, bottom),
                              base=(top + bottom) / 2 + first.size * .25))
        i = j + 1
    return glyphs if openings else result


def matrix_latex(body, size, environment, *, allow_binomial=False):
    """Require repeated full-size baselines, column gaps and aligned centers."""
    levels = []
    for g in body:
        if g.size >= .86 * size and all(abs(g.base - level) > .22 * size for level in levels):
            levels.append(g.base)
    levels.sort()
    if len(levels) < 2 or any(not .86 * size <= b - a <= 2 * size for a, b in zip(levels, levels[1:])):
        return None
    rows = [[] for _ in levels]
    for g in body:
        index = min(range(len(levels)), key=lambda i: abs(g.base - levels[i]))
        row = rows[index]
        if not row or g.rect[0] - row[-1][-1].rect[2] > .58 * size:
            row.append([])
        row[-1].append(g)
    columns = len(rows[0])
    if allow_binomial and environment == "pmatrix" and len(rows) == 2 and all(len(row) == 1 for row in rows):
        upper, lower = (row[0] for row in rows)
        left, right = (union(row) for row in (upper, lower))
        if abs((left[0] + left[2]) - (right[0] + right[2])) < size * .65:
            return r"\binom{" + inline_latex(upper) + "}{" + inline_latex(lower) + "}"
    if columns < 2 or any(len(row) != columns for row in rows):
        return None
    for column in zip(*rows):
        centers = [(bounds[0] + bounds[2]) / 2 for bounds in map(union, column)]
        if max(centers) - min(centers) > .36 * size:
            return None
    content = r" \\ ".join(" & ".join(inline_latex(cell) for cell in row) for row in rows)
    return r"\begin{" + environment + "}" + content + r"\end{" + environment + "}"


def enclosed_arrays(glyphs):
    """Reduce tall matched enclosures only after their fractions are resolved."""
    result, starts = [], []
    for g in glyphs:
        if g.char in "()[]" and g.rect[3] - g.rect[1] >= 1.75 * g.size:
            if g.char in "([":
                starts.append(len(result))
            elif starts:
                start = starts.pop()
                first = result[start]
                kind = {"()": "pmatrix", "[]": "bmatrix"}.get(first.char + g.char)
                body = result[start + 1:]
                if (kind and body and abs(first.rect[1] - g.rect[1]) < .25 * g.size
                        and abs(first.rect[3] - g.rect[3]) < .25 * g.size and first.x < g.x):
                    # A two-entry column can also be a vector. Only prefer
                    # a binomial in a sum/product or integral, after fractions.
                    coefficient = any(glyph_token(v).startswith((r"\sum", r"\prod", r"\int"))
                                      and abs(glyph_center(v)[1] - glyph_center(first)[1]) < g.size
                                      for v in result[:start])
                    latex = matrix_latex(body, g.size, kind, allow_binomial=coefficient)
                    if latex is None:
                        # Reconstruct the scalable TX and CMEX delimiters
                        # around an atom. Preserve other fonts' existing TeX.
                        if (len(body) != 1 or not body[0].latex or
                                not first.font.startswith(("txex", "CMEX"))):
                            result.append(g)
                            continue
                        latex = r"\left" + first.char + body[0].latex + r"\right" + g.char
                    result[start:] = [geometry_atom(first, [first, *body, g], first.x,
                                                    glyph_center(g)[1] + .25 * g.size, g.size, latex)]
                    continue
        result.append(g)
    return result


def display_atoms(page, region, glyphs):
    if not glyphs:
        return glyphs, 0
    x, y, w, h = region
    rules = [rule for rule in page.horizontal_rules if x - 1 <= rule[0] < rule[1] <= x + w + 1
             and y <= rule[2] <= y + h]
    nominal = max(g.size for g in glyphs)
    glyphs = join_extensible_bars(glyphs)
    glyphs = consume_radical_rules(glyphs, rules)
    glyphs = consume_overlines(glyphs, rules)
    glyphs = operator_limits(binomial_atoms(glyphs))
    glyphs, count = vector_fractions(glyphs, rules, nominal)
    return enclosed_arrays(glyphs), count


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


def display_rows(glyphs, label_baselines=()):
    if not glyphs:
        return []
    # A display row is anchored by several full-size glyphs. Smaller scripts
    # and the high origins of large operators may lie outside those baselines.
    nominal = max(g.size for g in glyphs)
    brace = case_brace(glyphs)
    # The LHS of a cases environment is vertically centered. It must not
    # outvote either branch when choosing the full-size baselines.
    dominant = Counter(round(g.base, 1) for g in glyphs if g.size >= nominal * .87
                       and not g.font.startswith("CMEX") and g.char not in ACCENTS
                       and not (brace and g.x <= brace.x + 1 and brace.rect[1] <= g.base <= brace.rect[3]))
    baselines = []
    for baseline, count in dominant.most_common():
        # After fraction reconstruction a whole step can consist of
        # just "=" and a fraction. Require a printed number at that level.
        if count < 3 and not any(abs(baseline - y) <= nominal * .32 for y in label_baselines):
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
    brace = case_brace([g for row in rows for g in row])
    if brace:
        left = brace.x
        levels = [i for i, row in enumerate(rows) if any(
            g.x > left + 3 and g.size >= .86 * brace.size and brace.rect[1] <= g.base <= brace.rect[3] for g in row)]
        if len(levels) < 2:
            return None
        first, last = levels[0], levels[-1]
    else:
        left = raster_brace(rows, image, region)
        if left is None:
            return None
        first, last = len(rows) - 2, len(rows) - 1
    prefixes, branches = [], []
    suffix = ""
    right = max(g.x for row in rows[first:last + 1] for g in row)
    for row in rows[first:last + 1]:
        before = [g for g in row if g.x < left - 1]
        after = [g for g in row if g.x > left + 3]
        if (brace and after and after[-1].char in ".," and after[-1].x == right
                and abs(after[-1].base - glyph_center(brace)[1] - .25 * brace.size) < .3 * brace.size
                and after[-1].x - max((g.rect[2] for g in after[:-1]), default=right) > brace.size * .5):
            suffix = after.pop().char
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
    latex = head + r"\begin{cases}" + r" \\ ".join(values) + r"\end{cases}" + suffix
    remaining = rows[last + 1:]
    if remaining:
        latex += r" \\ " + r" \\ ".join(glyph_latex(row) for row in remaining)
    return r"\begin{gathered}" + latex + r"\end{gathered}" if len(prefixes) > 1 or remaining else latex


def case_condition(glyphs):
    for word in ("otherwise", "if", "when", "where"):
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
                # Keep a tightly attached factorial, but leave sentence
                # punctuation in the surrounding source text.
                if (len(current) > 1 and current[-1].char == "!" and current[-1].font.startswith("CMR")
                        and (current[-2].char.isalnum() or current[-2].char in ")]!")
                        and current[-1].x - current[-2].rect[2] < current[-1].size * .22):
                    break
                current.pop()
                positions.pop()
            if current and not (len(current) == 1 and current[0].char in "•†‡"):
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
        plain += glyph.raw_char or glyph.char
        if glyph.char.isspace():
            continue
        if (math_roles[position] or glyph.math
                or (current and glyph.char == "=" and position + 1 < len(glyphs)
                    and any(math_roles[position + 1:position + 3]))
                or (current and glyph.font.startswith("CMTT") and glyph.char.isalpha()
                    and glyph.size < .87 * current[0].size and glyph.base > current[0].base + .7)
                or (current and glyph.char == "_" and position + 1 < len(glyphs)
                    and glyphs[position + 1] and glyphs[position + 1].math) or glyph.char == "µ" or (current and glyph.char == "\u0338")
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


def align_script_slashes(glyphs, baseline, nominal):
    """Keep a raised numerator on the same script as its solidus."""
    for i, slash in enumerate(glyphs):
        if (slash.char != "/" or not 0 < i < len(glyphs) - 1
                or not inline_script(slash, nominal, baseline)):
            continue
        numerator, denominator = glyphs[i - 1], glyphs[i + 1]
        if (max(numerator.size, denominator.size) >= .87 * slash.size
                or not .12 * slash.size < slash.base - numerator.base < .55 * slash.size
                or abs(denominator.base - slash.base) > .1 * slash.size):
            continue
        # TeX raises the whole numerator of a slanted fraction. Its first
        # glyphs can touch the main baseline and detach from the subscript.
        for j in range(i - 1, -1, -1):
            g = glyphs[j]
            if (abs(g.base - numerator.base) > .4 or abs(g.size - numerator.size) > .4
                    or glyphs[j + 1].x - g.rect[2] > .5 * slash.size):
                break
            glyphs[j] = replace(g, base=slash.base)


def inline_latex(glyphs):
    if not glyphs:
        return ""
    nominal = max(g.size for g in glyphs)
    baseline = row_baseline([g for g in glyphs if g.char != "√"] or glyphs, nominal)
    # Accents can precede their base in the PDF content stream.
    glyphs = list(glyphs)
    align_script_slashes(glyphs, baseline, nominal)
    for i in range(len(glyphs) - 2, -1, -1):
        mark, base = glyphs[i:i + 2]
        if (mark.char in ACCENTS and base.char.isalpha() and mark.base < base.base
                and base.rect[0] - .5 <= glyph_center(mark)[0] <= base.rect[2] + .5):
            # Bind an accent on a smaller index before collecting its siblings.
            if base.size < nominal * .87 and mark.rect[1] < base.rect[1]:
                latex = "\\" + ACCENTS[mark.char] + "{" + glyph_token(base).strip() + "}"
                glyphs[i:i + 2] = [replace(base, latex=latex)]
            else:
                glyphs[i:i + 2] = base, mark
    glyphs = operator_glyphs(slash_fractions(inline_relations(glyphs), baseline, nominal, inline_latex))
    glyphs = inline_radicals(glyphs, inline_latex)
    atoms = []
    i = 0
    while i < len(glyphs):
        glyph = glyphs[i]
        if glyph.char in ACCENTS and atoms:
            atoms[-1] = "\\" + ACCENTS[glyph.char] + "{" + atoms[-1].strip() + "}"
        elif glyph.char == "′" and glyph.raw_char == "1" and atoms:
            atoms[-1] += "'"
        elif atoms and inline_script(glyph, nominal, baseline):
            scripts = {"^": [], "_": []}
            parent = parent_side = None
            while i < len(glyphs):
                member = glyphs[i]
                side = inline_script(member, nominal, baseline)
                # An index can have its own upper and lower scripts. The
                # innermost one can even cross the main baseline. Keep that
                # smaller run with its parent for the recursive pass.
                if (parent and member.size < parent.size * .87 and member.char not in ACCENTS and
                        parent.x <= member.x <= scripts[parent_side][-1].rect[2] + parent.size * .55
                        and abs(member.base - parent.base) <= parent.size * .75):
                    side = parent_side
                elif not side:
                    break
                else:
                    if member.char == "′" and scripts["_"] and member.size < scripts["_"][-1].size * .87:
                        side = "_"
                    parent, parent_side = member, side
                scripts[side].append(replace(member, char=SCRIPT_DIGITS[member.char], base=baseline)
                                     if member.char in SCRIPT_DIGITS else member)
                i += 1
            # A prime on a subscript can sit almost on the main baseline.
            if (i < len(glyphs) and glyphs[i].char == "′" and scripts["_"]
                    and glyphs[i].size < scripts["_"][-1].size * .87):
                scripts["_"].append(glyphs[i])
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


def binomial_atoms(row):
    # mathx uses a tall pair of parentheses for a two-level binomial.
    result = []
    for g in row:
        if g.char == "˘" and g.font.startswith("TeX-mathx"):
            start = next((i for i in reversed(range(len(result)))
                          if result[i].font == g.font and result[i].char == "`"), None)
            if start is not None:
                opening = result[start]
                middle = glyph_center(opening)[1]
                inner = result[start + 1:]
                top = [a for a in inner if glyph_center(a)[1] < middle]
                bottom = [a for a in inner if glyph_center(a)[1] >= middle]
                if (top and bottom and all(a.size < g.size * .87 for a in inner)
                        and abs(g.base - opening.base) < 1
                        and abs(glyph_center(top[0])[0] - glyph_center(bottom[0])[0]) < g.size):
                    latex = r"\binom{" + inline_latex(top) + "}{" + inline_latex(bottom) + "}"
                    result[start:] = [geometry_atom(opening, result[start:] + [g], opening.x,
                                                    middle + g.size * .25, g.size, latex)]
                    continue
        result.append(g)
    return result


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
        row = join_extensible_bars(row)
        if page is not None and (any(g.char == "√" for g in row)
                                 or sum(g.size < nominal * .6 for g in row) >= 2):
            left, top, right, bottom = union(row)
            rules = [r for r in page.horizontal_rules if left - 2 < r[0] < r[1] < right + 2
                     and top - 1 <= r[2] <= bottom + 1]
            row = consume_radical_rules(row, rules)
            row, _ = vector_fractions(row, rules, nominal)
        row = binomial_atoms(row)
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
    # Cell and algorithm instruction boxes already include their own scripts.
    # The wider paragraph margin can pull math from the preceding or next row.
    # FormulaOCRRequest identifies each algorithm line by its ":step:" suffix.
    expand_scripts = not item.get("tableCell", False) and ":step:" not in item.get("id", "")
    for region in item["regions"]:
        page = pages[region["page"]]
        found = page.within(region["rect"], scripts=expand_scripts)
        # PDFKit omits these display-only controls from paragraph text.
        # Cropped paragraphs may contain only half of the delimiter pair.
        found = [None if g and g.raw_char in ("\x12", "\x13", "\x14", "\x15") else g for g in found]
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
        if any(unsupported_math_glyph(g) for g in group):
            continue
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
    tx_math = any(g.font in ("txsy", "rtxmi", "txex") for g in glyphs)
    return any(g.char in "=≤≥≠≈<>" for g in glyphs) and all(
        g.mapped and (MATH_FONT.match(g.font) or (tx_math and g.font.startswith(("rtx", "tx", "NimbusRomNo9L")))) and (
            32 <= ord(g.char) < 127 or g.char in SYMBOLS or g.char in ACCENTS or g.char in SCRIPT_DIGITS
        ) for g in glyphs
    )


def display_for(item, pages, recognizer, stats, votes=None):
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
    if item.get("scanned") and not glyphs and len(numbers) == 1:
        tag = numbers[0]
        em = image_scale(region) * min(24, max(6, tag["rect"][3]))
        try:
            image = page.image(region, mask)
            if votes is None:
                latex = recognizer.scanned(image, em)
            else:
                latex = recognizer.scanned(image, em, observe=lambda *args: votes.observe(item, *args))
        except ValueError:
            return []
        if not latex or not valid_latex(latex):
            return []
        stats["display_image"] += 1
        return [{"latex": latex, "number": tag["value"]}]
    if any(g.char in "\uf8eb\uf8ee\uf8f6\uf8f9" for g in glyphs):
        glyphs = join_extensible_delimiters(glyphs)
    if any(unsupported_math_glyph(g) for g in glyphs):
        # Retain the source crop and reference target instead of guessing a
        # relation or emitting a visually incomplete fraction.
        return []
    complete = not page.has_unmapped_glyphs(region) and complete_pdf_formula(glyphs)
    glyphs, fractions = display_atoms(page, region, glyphs)
    anchors = {value: members[-1].base for value, _, members in labels}
    rows = display_rows(glyphs, anchors.values() if len(numbers) > 1 or fractions else ())
    if len(numbers) <= 1:
        latex = recognize_rows(page, region, mask, rows, recognizer, stats, fractions, complete=complete)
        return [{"latex": latex, "number": numbers[0]["value"] if numbers else None}] if latex else []

    if len(rows) < len(numbers):
        return []

    # Preserve unnumbered lines, including a leading LHS or a final
    # continuation. Never assign two different tags to the same row.
    baselines = [row_baseline(row, max(g.size for g in row)) for row in rows]
    targets = [anchors.get(n["value"], n["rect"][1] + .75 * n["rect"][3]) for n in numbers]
    matches = [min(range(len(rows)), key=lambda i: abs(baselines[i] - y)) for y in targets]
    if any(i >= j for i, j in zip(matches, matches[1:])):
        return []
    cuts = [0]
    for i, j in zip(matches, matches[1:]):
        midpoint = (baselines[i] + baselines[j]) / 2
        cuts.append(next((k for k in range(i + 1, j) if baselines[k] > midpoint), j))
    cuts.append(len(rows))
    results = []
    for number, start, end in zip(numbers, cuts, cuts[1:]):
        group = rows[start:end]
        crop = box(union([g for row in group for g in row]))
        latex = recognize_rows(page, crop, mask, group, recognizer, stats, fractions, complete=complete)
        if not latex:
            return []
        results.append({"latex": latex, "number": number["value"]})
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
    values = [case_condition(row) for row in geometric_rows]
    use_model = not glyph_count or (ambiguous and len(rows) <= 2 and region[3] < 42) or (
        not complete and len(rows) == 1 and glyph_count <= 16 and region[3] <= 28)
    if use_model:
        try:
            latex = recognizer(get_image())
            if latex and not glyph_count and incomplete_call(latex, get_image()):
                return None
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
        votes = {}
        for index, (indices, kind, item) in enumerate(jobs):
            for page in indices:
                if page not in pages:
                    pages[page] = Page(document[page], check_mapping=page in display_pages,
                                       math_glyphs=request.get("mathGlyphs", {}).get(str(page)))
            if kind == "display":
                page_votes = None
                if item.get("scanned") and isinstance(recognizer, ImageRecognizer):
                    if indices[0] not in votes:
                        votes[indices[0]] = PageScanVotes()
                    page_votes = votes[indices[0]]
                formulas = display_for(item, pages, recognizer, stats, page_votes)
            else:
                formulas = inline_for(item, pages)
            if formulas:
                result[kind][item["id"]] = formulas
            # A cross-page paragraph can keep its neighbors alive until their final use.
            for page in indices:
                if last_use[page] == index:
                    if page in votes:
                        votes.pop(page).restore(result["display"], stats)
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
