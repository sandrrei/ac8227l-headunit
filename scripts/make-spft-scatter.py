#!/usr/bin/env python3
"""
Generate an SP Flash Tool (V1.1.2) scatter file for the AC8227L head unit
from docs/partition-layout.txt.

Only the partitions given with --download get is_download: true (with the
image file name); everything else is listed but never written.

    ./scripts/make-spft-scatter.py docs/partition-layout.txt \
        --platform MT8127 --download ANDROID=mmcblk0p22.img \
        > ~/radio-backup-ac8227l/rb/AC8227L_Android_scatter.txt

The scatter must sit in the same folder as the image files it names.
"""
import argparse

ap = argparse.ArgumentParser()
ap.add_argument("layout")
ap.add_argument("--platform", default="MT8127", help="chip name SP Flash Tool expects")
ap.add_argument("--project", default="8227L_demo")
ap.add_argument("--download", action="append", default=[], metavar="NAME=FILE")
a = ap.parse_args()

dl = dict(x.split("=", 1) for x in a.download)

rows = []
for line in open(a.layout):
    p = line.split()
    if len(p) == 4:
        rows.append((int(p[2]) * 512, p[1], int(p[3]) * 512))
rows.sort()

out = [
    "############################################################################################################",
    "#",
    "#  General Setting",
    "#",
    "############################################################################################################",
    "- general: MTK_PLATFORM_CFG",
    "  info: ",
    "    - config_version: V1.1.2",
    f"      platform: {a.platform}",
    f"      project: {a.project}",
    "      storage: EMMC",
    "      boot_channel: MSDC_0",
    "      block_size: 0x20000",
    "############################################################################################################",
    "#",
    "#  Layout Setting",
    "#",
    "############################################################################################################",
]


def entry(idx, name, fname, download, ptype, addr, size, region, op):
    return [
        f"- partition_index: SYS{idx}",
        f"  partition_name: {name}",
        f"  file_name: {fname}",
        f"  is_download: {'true' if download else 'false'}",
        f"  type: {ptype}",
        f"  linear_start_addr: 0x{addr:x}",
        f"  physical_start_addr: 0x{addr:x}",
        f"  partition_size: 0x{size:x}",
        f"  region: {region}",
        "  storage: HW_STORAGE_EMMC",
        "  boundary_check: true",
        "  is_reserved: false",
        f"  operation_type: {op}",
        "  reserve: 0x00",
        "",
    ]


# GPT devices: the primary GPT occupies 0..first partition, the backup GPT
# sits right after the last partition. SP Flash Tool compares these too.
pgpt_size = rows[0][0]
last_end = rows[-1][0] + rows[-1][2]
GPT_TAIL = 0x80000

out += entry(0, "preloader", "NONE", False, "SV5_BL_BIN", 0, 0x40000, "EMMC_BOOT_1", "BOOTLOADERS")
out += entry(1, "pgpt", "NONE", False, "NORMAL_ROM", 0, pgpt_size, "EMMC_USER", "INVISIBLE")
for i, (addr, name, size) in enumerate(rows, start=2):
    f = dl.get(name)
    out += entry(i, name, f if f else "NONE", bool(f), "NORMAL_ROM", addr, size,
                 "EMMC_USER", "UPDATE" if f else "INVISIBLE")

out += entry(len(rows) + 2, "sgpt", "NONE", False, "NORMAL_ROM", last_end, GPT_TAIL, "EMMC_USER", "RESERVED")

missing = set(dl) - {r[1] for r in rows}
if missing:
    raise SystemExit(f"unknown partition(s): {', '.join(missing)}")
print("\n".join(out))
