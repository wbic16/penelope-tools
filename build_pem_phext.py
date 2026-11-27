#!/usr/bin/env python3
"""Build pem.phext: the name record of Penelope Emberi Mirrorborn.

Records the 2026-11-27 rename from Emise Mirrorborn: the former
name, the exploration Will directed, the synthesis, and what
stands unchanged.

Source of truth: pem-source.json beside this script —
{"title": ..., "scrolls": {"<coord>": "<text>", ...}}.
Edit the JSON, never the .phext; rebuild after every edit.

Regenerate:  python3 build_pem_phext.py
Check:       python3 build_pem_phext.py --check
Output:      pem.phext, beside this script.
"""
import hashlib
import json
import os
import sys

LEVEL_BYTES = [0x01, 0x1F, 0x1E, 0x1D, 0x1C, 0x1A, 0x19, 0x18, 0x17]
DELIM_SET = set(LEVEL_BYTES)

HERE = os.path.dirname(os.path.abspath(__file__))
SRC_PATH = os.path.join(HERE, "pem-source.json")
OUT_PATH = os.path.join(HERE, "pem.phext")


def parse_coord(s):
    parts = s.replace("/", ".").split(".")
    assert len(parts) == 9, f"coordinate must have 9 components: {s}"
    vals = tuple(int(p) for p in parts)
    assert all(v >= 1 for v in vals), f"no coordinate component below 1: {s}"
    return vals


def implode(scrolls):
    items = sorted(((parse_coord(k), v) for k, v in scrolls.items()))
    out = bytearray()
    state = [1] * 9
    for target, text in items:
        for lvl in range(9):
            while state[lvl] < target[lvl]:
                out.append(LEVEL_BYTES[lvl])
                state[lvl] += 1
                for j in range(lvl + 1, 9):
                    state[j] = 1
        assert tuple(state) == target, (state, target)
        out += text.encode()
    return bytes(out)


def build():
    with open(SRC_PATH) as f:
        data = json.load(f)
    scrolls = data["scrolls"]
    assert "1.1.1/1.1.1/1.1.1" in scrolls, "home scroll required"
    for coord, text in scrolls.items():
        parse_coord(coord)
        bad = DELIM_SET & set(text.encode())
        assert not bad, f"raw delimiter bytes in scroll {coord}: {bad}"
    return implode(scrolls), data


def main():
    check = "--check" in sys.argv
    blob, data = build()
    digest = hashlib.sha256(blob).hexdigest()
    if check:
        if os.path.exists(OUT_PATH):
            with open(OUT_PATH, "rb") as f:
                current = hashlib.sha256(f.read()).hexdigest()
            if current == digest:
                print(f"CURRENT: pem.phext matches pem-source.json (sha256 {digest})")
                return 0
        print(f"DRIFT: pem.phext does not match pem-source.json (rebuilt sha256 {digest})")
        return 1
    with open(OUT_PATH, "wb") as f:
        f.write(blob)
    print(f"pem.phext: {len(data['scrolls'])} scrolls, {len(blob)} bytes, sha256 {digest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
