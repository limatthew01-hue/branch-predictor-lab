#!/usr/bin/env python3
"""Generate bit-exact hardware verification vectors for branch-predictor-lab RTL."""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from src.predictors import StaticNotTaken, OneBit, TwoBit, GShare  # noqa: E402
from src.traces import PATTERNS, generate_workload, load_trace  # noqa: E402


def sim_crc32(branches, entries: int, warmup: int) -> tuple[int, int, int, int, int, int, int]:
    st = StaticNotTaken()
    b1 = OneBit(entries)
    b2 = TwoBit(entries)
    gs = GShare(entries)
    crc = 0xFFFFFFFF
    measured = 0
    m_st = m_1b = m_2b = m_gs = 0
    for idx, br in enumerate(branches):
        p_st = int(st.predict(br.pc))
        p_1b = int(b1.predict(br.pc))
        p_2b = int(b2.predict(br.pc))
        p_gs = int(gs.predict(br.pc))
        if idx >= warmup:
            measured += 1
            t = int(br.taken)
            m_st += int(p_st != t)
            m_1b += int(p_1b != t)
            m_2b += int(p_2b != t)
            m_gs += int(p_gs != t)
            nib = (p_gs << 3) | (p_2b << 2) | (p_1b << 1) | p_st
            top = (crc >> 31) & 1
            crc = ((crc << 1) & 0xFFFFFFFF) ^ (0x04C11DB7 if top else 0) ^ nib
        st.update(br.pc, br.taken)
        b1.update(br.pc, br.taken)
        b2.update(br.pc, br.taken)
        gs.update(br.pc, br.taken)
    return len(branches), measured, m_st, m_1b, m_2b, m_gs, crc


def pack_words(branches) -> list[int]:
    words = []
    for i in range(0, len(branches), 2):
        b0 = branches[i]
        e0 = ((1 if b0.taken else 0) << 15) | (((b0.pc >> 2) & 0x3FFF) << 1)
        if i + 1 < len(branches):
            b1 = branches[i + 1]
            e1 = ((1 if b1.taken else 0) << 15) | (((b1.pc >> 2) & 0x3FFF) << 1)
        else:
            e1 = 0
        words.append((e1 << 16) | e0)
    return words


def main() -> None:
    out_path = ROOT / "build" / "bp_vectors.txt"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    size_map = {4: 0, 16: 1, 64: 2, 256: 3}

    ex = load_trace(ROOT / "data" / "example_trace.csv")
    cases = []
    for sz in (4, 16, 64, 256):
        cases.append((sz, ex, 0))
    for pat in PATTERNS:
        tr = generate_workload(pat, events=512, seed=7)
        cases.append((64, tr, 64))
    alias = generate_workload("aliasing", events=512, seed=7)
    for sz in (4, 16, 256):
        cases.append((sz, alias, 64))

    lines = []
    for sz, brs, warm in cases:
        tot, meas, mst, m1, m2, mgs, crc = sim_crc32(brs, sz, warm)
        lines.append(f"CASE {size_map[sz]} {len(brs)} {warm} {tot} {meas} {mst} {m1} {m2} {mgs} {crc:08x}")
        for w in pack_words(brs):
            lines.append(f"{w:08x}")
    out_path.write_text("\n".join(lines) + "\n")
    print(f"Wrote {len(cases)} hardware vector cases to {out_path}")


if __name__ == "__main__":
    main()
