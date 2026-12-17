#!/usr/bin/env python3
"""Corrects ReXGlue 0.13.1 vexptefp / vexptefp128 exponent overflow in generated C++.

Run after every `rexglue codegen`.

vexptefp computes 2^x for four floats at a time. The Xbox 360 returns 0 for underflow and +inf
for overflow. ReXGlue 0.13.1 builds IEEE exponent bits without clamping, so values below -127
wrap around into huge positive numbers. Clamping x to [-127, 128] preserves exact console behavior
for 0, +inf, and NaN.
"""

import argparse
import re
from pathlib import Path

BLOCK = re.compile(
    r"(// vexptefp(?:128)? [^\n]*\n(?:[^\n]*\n){1,2}?\t+simde__m128 x = )"
    r"simde_mm_load_ps\((ctx\.v\d+\.f32)\);"
)
LIMITED = (
    r"\1simde_mm_max_ps(simde_mm_set1_ps(-127.0f), "
    r"simde_mm_min_ps(simde_mm_set1_ps(128.0f), simde_mm_load_ps(\2)));"
)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("generated", nargs="?", default="local/generated/default", type=Path)
    generated = parser.parse_args().generated
    fixed = done = total = 0
    for path in sorted(generated.glob("*.cpp")):
        text = path.read_text(encoding="utf-8")
        uses = text.count("// vexptefp")
        if not uses:
            continue
        total += uses
        new, count = BLOCK.subn(LIMITED, text)
        fixed += count
        done += text.count("simde_mm_max_ps(simde_mm_set1_ps(-127.0f), simde_mm_min_ps(simde_mm_set1_ps(128.0f)")
        if count:
            path.write_text(new, encoding="utf-8")
    if total and fixed + done != total:
        parser.exit(1, f"FAIL: {total} uses of vexptefp in {generated}, {fixed} fixed, {done} fixed before\n")
    print(f"PASS: {total} uses of vexptefp, {fixed} fixed now, {done} before")


if __name__ == "__main__":
    main()
