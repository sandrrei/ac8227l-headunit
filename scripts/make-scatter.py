#!/usr/bin/env python3
"""
Generate an old-style MediaTek scatter.txt ("NAME 0xADDRESS" per partition)
from the live partition layout, for the stock AC8227L recovery, which refuses
packages without a scatter.txt matching the device.

Layout file: one line per partition, "mmcblkXpN NAME START_SECTOR SIZE_SECTORS"
(as produced by the command in docs/mcu-protocol.md / README).

    ./scripts/make-scatter.py radio-partition-layout.txt > scatter.txt
"""
import sys

rows = []
for line in open(sys.argv[1]):
    parts = line.split()
    if len(parts) != 4:
        continue
    _, name, start, size = parts
    rows.append((int(start) * 512, name, int(size) * 512))
rows.sort()

include_preloader = "--with-preloader" in sys.argv
out = []
if include_preloader:
    out += ["preloader 0x0"]
for addr, name, _ in rows:
    out += [f"{name} 0x{addr:x}"]  # one line per GPT partition, no braces
print("\n".join(out))
