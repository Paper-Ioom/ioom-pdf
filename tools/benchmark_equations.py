#!/usr/bin/env python3
"""Compare two local Ioom CLI builds and their workers, one fresh process per PDF."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
import time


def measure(binary, root, src, out, mode):
    cmd = [binary.resolve(), src.resolve(), "--jobs", "1", "--overwrite", "-o", out]
    if mode not in ("scan", "ocr"):
        cmd.append("--no-ocr")
    if mode in ("latex", "scan"):
        cmd.extend(["--latex", "--math-ocr-root", root.resolve()])
    with out.with_suffix(".log").open("wb") as log:
        start = time.perf_counter()
        with subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT) as child:
            _, status, usage = os.wait4(child.pid, 0)
            child.returncode = os.waitstatus_to_exitcode(status)
            if child.returncode:
                raise RuntimeError(f"CLI exited with {child.returncode}, see {log.name}")
        elapsed = time.perf_counter() - start
    if not out.is_file() or not out.stat().st_size:
        raise RuntimeError(f"No JSON output for {src}")
    # On macOS wait4 reports bytes. This is not a sum of concurrent workers.
    return dict(wall=elapsed, cpu=usage.ru_utime + usage.ru_stime,
                maxrss_mib=usage.ru_maxrss / (2**20 if sys.platform == "darwin" else 1024))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("pdfs", type=Path, nargs="+")
    parser.add_argument("--before-root", type=Path, default=Path("."))
    parser.add_argument("--after-root", type=Path, default=Path("."))
    parser.add_argument("--mode", choices=["layout", "latex", "scan", "ocr"], required=True,
                        help="ocr runs page OCR without formula recognition, scan enables both")
    parser.add_argument("--repeat", type=int, default=2)
    parser.add_argument("--require-identical", action="store_true",
                        help="reject changed JSON or OCR errors in any run, outside the timed interval")
    parser.add_argument("--out", type=Path, required=True, help="new directory for timings and last JSON exports")
    args = parser.parse_args()
    if args.repeat < 1 or len({p.stem.casefold() for p in args.pdfs}) != len(args.pdfs):
        parser.error("use a positive repeat count and distinct PDF stems")
    for path in (args.before, args.after, *args.pdfs):
        if not path.is_file():
            parser.error(f"file not found {path}")
    builds = {"before": (args.before, args.before_root), "after": (args.after, args.after_root)}
    args.out.mkdir(parents=True)
    for name in builds:
        (args.out / name).mkdir()
    totals = {name: [] for name in builds}
    expected = {}
    with (args.out / "samples.jsonl").open("w") as samples:
        for run in range(args.repeat):
            rows = {name: [] for name in builds}
            for i, src in enumerate(args.pdfs):
                # Balance both file-cache and run-order effects across pairs.
                for name in reversed(builds) if (i + run) % 2 else builds:
                    dest = args.out / name / (src.stem + ".json")
                    stats = measure(*builds[name], src, dest, args.mode)
                    if args.require_identical:
                        data = dest.read_bytes()
                        article = json.loads(data)
                        if article.get("ocrErrors") or (args.mode in ("latex", "scan") and "formulas" not in article):
                            raise RuntimeError(f"Incomplete {args.mode} export: {dest}")
                        digest = sha256(data).hexdigest()
                        if expected.setdefault(src, digest) != digest:
                            raise RuntimeError(f"JSON differs in run {run + 1}: {dest}")
                        stats["sha256"] = digest
                    rows[name].append(stats)
                    print(json.dumps(dict(build=name, run=run + 1, pdf=str(src), **stats)), file=samples, flush=True)
            for name, group in rows.items():
                totals[name].append(dict(wall=sum(r["wall"] for r in group), cpu=sum(r["cpu"] for r in group),
                                         maxrss_mib=max(r["maxrss_mib"] for r in group)))
                print(run + 1, name, {k: round(v, 3) for k, v in totals[name][-1].items()}, flush=True)
    summary = {name: {k: median(r[k] for r in group) for k in group[0]} for name, group in totals.items()}
    result = dict(mode=args.mode, jobs=1, files=len(args.pdfs), runs=totals, median=summary,
                  require_identical=args.require_identical,
                  builds={name: [str(p.resolve()) for p in pair] for name, pair in builds.items()})
    (args.out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
