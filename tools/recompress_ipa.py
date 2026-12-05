#!/usr/bin/env python3
"""Recompress an IPA with bounded buffers, preserving its entries and metadata."""

import argparse
import copy
import shutil
import stat
import tempfile
import zipfile
from pathlib import Path


def recompress_ipa(path: Path) -> tuple[int, int]:
    original_size = path.stat().st_size
    # A sibling temporary file permits atomic replacement on the same filesystem.
    with tempfile.NamedTemporaryFile(dir=path.parent, suffix=".ipa.tmp", delete=False) as tmp:
        temporary = Path(tmp.name)
    try:
        with zipfile.ZipFile(path) as source, zipfile.ZipFile(
            temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6
        ) as target:
            target.comment = source.comment
            for original_info in source.infolist():
                info = copy.copy(original_info)
                is_symlink = stat.S_ISLNK(info.external_attr >> 16)
                info.compress_type = zipfile.ZIP_STORED if is_symlink else zipfile.ZIP_DEFLATED
                with source.open(original_info) as reader, target.open(info, "w") as writer:
                    shutil.copyfileobj(reader, writer, length=1024 * 1024)
        if temporary.stat().st_size < original_size:
            temporary.replace(path)
        return original_size, path.stat().st_size
    finally:
        temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args()
    before, after = recompress_ipa(args.ipa)
    print(f"IPA: {before / 1024**2:.2f} MiB -> {after / 1024**2:.2f} MiB")
