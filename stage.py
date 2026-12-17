#!/usr/bin/env python3
"""Stage the verified LEGO Marvel Super Heroes executable for local ReXGlue code generation.

Accepts:
  - An Xbox 360 .iso file
  - A folder containing one .iso file
  - A default.xex file directly (or an extracted folder containing default.xex)
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
import tempfile


PROJECT = Path(__file__).resolve().parent
sys.path.insert(0, str(PROJECT / "tools"))
from verify_disc import DiscImage, verify


def write_if_changed(path: Path, data: bytes) -> None:
    if path.is_file() and path.read_bytes() == data:
        return
    with tempfile.TemporaryDirectory(dir=path.parent) as scratch:
        staged = Path(scratch) / path.name
        staged.write_bytes(data)
        staged.replace(path)


def find_xex_in_folder(folder: Path) -> Path | None:
    for item in folder.iterdir():
        if item.is_file() and item.name.lower() == "default.xex":
            return item
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "source",
        type=Path,
        help="an Xbox 360 ISO, a default.xex file, or a folder containing either",
    )
    parser.add_argument("--work-dir", type=Path, default=PROJECT / "local")
    args = parser.parse_args()
    source = args.source

    try:
        manifest = json.loads((PROJECT / "disc-manifest.json").read_text(encoding="utf-8"))
        expected_hash = manifest["discs"]["1"]["executables"]["default.xex"]
        executables: dict[str, bytes] = {}

        if source.is_file() and source.suffix.lower() == ".xex":
            data = source.read_bytes()
            actual_hash = hashlib.sha256(data).hexdigest()
            if actual_hash != expected_hash:
                raise ValueError(
                    f"default.xex SHA-256 mismatch: got {actual_hash}, expected {expected_hash}"
                )
            executables["default.xex"] = data
        elif source.is_dir() and (xex := find_xex_in_folder(source)) is not None:
            data = xex.read_bytes()
            actual_hash = hashlib.sha256(data).hexdigest()
            if actual_hash != expected_hash:
                raise ValueError(
                    f"default.xex SHA-256 mismatch: got {actual_hash}, expected {expected_hash}"
                )
            executables["default.xex"] = data
        else:
            if source.is_dir():
                images = [
                    path
                    for path in source.iterdir()
                    if path.is_file()
                    and path.suffix.lower() == ".iso"
                    and not path.name.startswith(".")
                ]
                if len(images) != 1:
                    raise ValueError("expected one ISO or default.xex in the source folder")
                source = images[0]

            disc = verify(source, manifest)
            with source.open("rb") as stream:
                image = DiscImage(stream, source.stat().st_size)
                for name, expected in manifest["discs"][str(disc)]["executables"].items():
                    entry = image.find_file(name)
                    executables[name] = image.read(entry.offset, entry.length)
                    if hashlib.sha256(executables[name]).hexdigest() != expected:
                        raise ValueError(f"{name} changed after disc verification")

        work_dir = args.work_dir.resolve()
        work_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        (work_dir / "input").mkdir(exist_ok=True)
        for name, executable in executables.items():
            (work_dir / "input" / name).parent.mkdir(parents=True, exist_ok=True)
            write_if_changed(work_dir / "input" / name, executable)
        write_if_changed(
            work_dir / "legomarvel_manifest.toml",
            (PROJECT / "legomarvel_manifest.toml").read_bytes(),
        )
        template = Path("templates/codegen/register_cpp.inja")
        (work_dir / template.parent).mkdir(parents=True, exist_ok=True)
        write_if_changed(work_dir / template, (PROJECT / template).read_bytes())
        (work_dir / "src").mkdir(exist_ok=True)
        write_if_changed(work_dir / "CMakeLists.txt", (PROJECT / "mac-app/CMakeLists.txt").read_bytes())
        write_if_changed(work_dir / "src/main.cpp", (PROJECT / "mac-app/main.cpp").read_bytes())
        write_if_changed(work_dir / "src/renderer_options.h", (PROJECT / "renderer_options.h").read_bytes())
        for overrides in sorted(PROJECT.glob("overrides*.toml")):
            write_if_changed(work_dir / overrides.name, overrides.read_bytes())
        write_if_changed(work_dir / "src/game_fixes.cpp", (PROJECT / "game_fixes.cpp").read_bytes())
    except (OSError, ValueError) as exc:
        parser.exit(1, f"FAIL LEGO Marvel: {exc}\n")

    print(f"Staged verified executables and ReXGlue inputs in {work_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
