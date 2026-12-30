#!/usr/bin/env python3
"""Install the optional formula recognizer under the project's build directory."""

from hashlib import file_digest
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import NamedTemporaryFile
from urllib.request import urlopen
import venv


ROOT = Path(__file__).resolve().parent.parent / ".build" / "math-ocr"
MODELS = "https://huggingface.co/inYourOwnBrowser/rapid-latex-ocr-onnx/resolve/0d0a23977b50433b07cdf95513ed7b7e45d3a761/"
HASHES = {
    "decoder.onnx": "bd695497bf1b22279b7626f5916c79226e1e244c84355f8da7edfd2d921d0072",
    "encoder.onnx": "01bf5dc25539ca0cd5b1bd29296ea495977a6ba5f629dc4178277809d26e5e7d",
    "image_resizer.onnx": "e0b075c39700f64d50400f39c8fc186bbb3b5d84d31864008313f376603aca9d",
    "tokenizer.json": "1dc27b18d6a518d0d5ff3f4bb7bd98521fe80ad39e5b2a246d4109f1bb9d5019",
}
DEPENDENCIES = (
    "numpy>=1.26,<3",
    "onnxruntime==1.32.0",
    "Pillow==13.0.0",
    "pypdfium2==4.30.0",
    "tokenizers==0.23.3",
)


def digest(path):
    with path.open("rb") as handle:
        return file_digest(handle, "sha256").hexdigest()


def ensure_model(path, expected):
    if path.is_file() and digest(path) == expected:
        return
    print(f"Downloading {path.name}", flush=True)
    with NamedTemporaryFile(dir=path.parent, delete=False) as handle:
        temporary = Path(handle.name)
    try:
        with urlopen(MODELS + path.name, timeout=60) as response, temporary.open("wb") as handle:
            shutil.copyfileobj(response, handle)
        if digest(temporary) != expected:
            raise RuntimeError(f"Checksum mismatch for {path.name}")
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def main():
    if sys.version_info < (3, 11):
        sys.exit("Use Python 3.11 or newer to install the formula recognizer.")
    environment = ROOT / "venv"
    python = environment / "bin" / "python"
    if not python.is_file():
        venv.EnvBuilder(with_pip=True).create(environment)
    elif subprocess.run([python, "-m", "pip", "--version"], stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL).returncode:
        subprocess.run([python, "-m", "ensurepip"], check=True)
    subprocess.run([python, "-m", "pip", "install", "--no-cache-dir", "--only-binary=:all:", *DEPENDENCIES], check=True)
    models = ROOT / "models"
    models.mkdir(parents=True, exist_ok=True)
    for filename, expected in HASHES.items():
        ensure_model(models / filename, expected)
    # Graph specialization is optional. Use the worker's protobuf and ONNX
    # runtime, and leave the portable decoder usable if verification fails.
    prepare = Path(__file__).with_name("prepare_formula_decoder.py")
    if subprocess.run([python, prepare]).returncode:
        print("Could not prepare the fast decoder. Keeping the original model.", file=sys.stderr)
    print("Local formula OCR is ready.")


if __name__ == "__main__":
    main()
