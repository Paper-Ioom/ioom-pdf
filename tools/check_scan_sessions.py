#!/usr/bin/env python3
"""Build a fixed multi-page workload or compare its raw serial and concurrent exports."""
import argparse
from contextlib import closing
import json
from pathlib import Path


# All 42 ODL table pages plus six pages without tables. Keep group order fixed:
# a session sees different combinations of dense, sparse and cropped reads.
GROUPS = {
    "dense": [51, 52, 53, 82, 88, 128],
    "sparse": [110, 127, 89, 90, 187, 189],
    "narrow": [45, 116, 119, 121, 132, 165, 166, 197, 64],
    "forms": [146, 149, 150, 182, 200],
    "mixed": [2, 8, 15, 18, 23, 26],
    "other": [46, 47, 78, 81, 83, 84, 117, 120, 122, 130, 147, 170, 178, 180, 188, 190],
}


def generate(directory, pages):
    import pypdfium2 as pdf

    directory.mkdir(parents=True, exist_ok=True)
    for name, numbers in GROUPS.items():
        with closing(pdf.PdfDocument.new()) as document:
            for number in numbers:
                path = pages / f"odl-{number}.pdf"
                with closing(pdf.PdfDocument(path)) as page:
                    if len(page) != 1 or page[0].get_textpage().count_chars():
                        raise ValueError(f"expected one image-only page in {path}")
                    document.import_pages(page)
            document.save(directory / f"{name}.pdf")
    print(f"Built {len(GROUPS)} documents in {directory}")


def check(directory, others):
    total = 0
    for name, numbers in GROUPS.items():
        source = directory / f"{name}.json"
        data = source.read_bytes()
        doc = json.loads(data)
        if doc["pageCount"] != len(numbers) or doc["ocrPageCount"] != len(numbers) or doc["ocrErrors"]:
            raise ValueError(f"incomplete OCR in {source}")
        for folder in others:
            candidate = folder / source.name
            if candidate.read_bytes() != data:
                raise ValueError(f"JSON differs between {source} and {candidate}")
        total += len(numbers)
    print(f"Identical JSON in {len(others) + 1} configurations, {len(GROUPS)} documents, {total} OCR pages")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="PDF output or first JSON directory")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--generate", type=Path, metavar="SCANS",
                        help="directory from check_scanned_tables.py --generate with --include-negatives")
    action.add_argument("--check", type=Path, metavar="JSON", nargs="+", help="other JSON directories")
    args = parser.parse_args()
    try:
        if args.generate:
            generate(args.directory, args.generate)
        else:
            check(args.directory, args.check)
    except (OSError, ValueError, KeyError) as error:
        parser.error(str(error))
