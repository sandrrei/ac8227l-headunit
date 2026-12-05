#!/usr/bin/env python3
"""
Minimal Android boot/recovery image (header v0/v1) unpacker and repacker.

Repacking keeps the original header byte-for-byte (addresses, page size,
cmdline, os_version, name...) and only replaces the ramdisk, updating its
size and the SHA-1 id. No dependency on mkbootimg.

    bootimg.py unpack <image> <dir>
    bootimg.py repack <original-image> <new-ramdisk> <out-image> [new-kernel]
    bootimg.py hide-dt-fstab <kernel-in> <kernel-out>
    bootimg.py info   <image>
"""
import hashlib
import os
import struct
import sys

HDR = struct.Struct("<8s10I16s512s32s1024s")   # v0 header (1632 bytes)


def pad(n, page):
    return (page - n % page) % page


def parse(path):
    data = open(path, "rb").read()
    if data[:8] != b"ANDROID!":
        sys.exit("not an Android boot image")
    f = HDR.unpack_from(data, 0)
    h = dict(kernel_size=f[1], kernel_addr=f[2], ramdisk_size=f[3], ramdisk_addr=f[4],
             second_size=f[5], second_addr=f[6], tags_addr=f[7], page_size=f[8],
             header_version=f[9], os_version=f[10], name=f[11], cmdline=f[12])
    page = h["page_size"]
    if page not in (2048, 4096, 8192, 16384):
        sys.exit(f"unexpected page size {page}")
    dtbo = b""
    if h["header_version"] == 1:
        dtbo_size, dtbo_off, hdr_size = struct.unpack_from("<IQI", data, HDR.size)
        h["dtbo_size"] = dtbo_size
    off = page
    kernel = data[off:off + h["kernel_size"]]; off += h["kernel_size"] + pad(h["kernel_size"], page)
    ramdisk = data[off:off + h["ramdisk_size"]]; off += h["ramdisk_size"] + pad(h["ramdisk_size"], page)
    second = data[off:off + h["second_size"]]; off += h["second_size"] + pad(h["second_size"], page)
    if h["header_version"] == 1 and h.get("dtbo_size"):
        dtbo = data[off:off + h["dtbo_size"]]
    hdr_bytes = data[:page]
    return h, hdr_bytes, kernel, ramdisk, second, dtbo


def build(h, hdr_bytes, kernel, ramdisk, second, dtbo):
    page = h["page_size"]
    hdr = bytearray(hdr_bytes)
    struct.pack_into("<I", hdr, 16, len(ramdisk))          # ramdisk_size
    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, second):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    if h["header_version"] == 1:
        sha.update(dtbo)
        sha.update(struct.pack("<I", len(dtbo)))
    digest = sha.digest().ljust(32, b"\0")
    id_off = 8 + 10 * 4 + 16 + 512
    hdr[id_off:id_off + 32] = digest
    out = bytes(hdr)
    for blob in (kernel, ramdisk, second):
        out += blob + b"\0" * pad(len(blob), page)
    if dtbo:
        out += dtbo + b"\0" * pad(len(dtbo), page)
    return out


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    cmd = sys.argv[1]
    if cmd == "info":
        h, *_ = parse(sys.argv[2])
        for k, v in h.items():
            if isinstance(v, bytes):
                v = v.rstrip(b"\0").decode(errors="replace")
            elif isinstance(v, int) and k.endswith("addr"):
                v = hex(v)
            print(f"{k}: {v}")
    elif cmd == "unpack":
        h, hdr, kernel, ramdisk, second, dtbo = parse(sys.argv[2])
        d = sys.argv[3]
        os.makedirs(d, exist_ok=True)
        for name, blob in (("kernel", kernel), ("ramdisk", ramdisk), ("second", second), ("dtbo", dtbo)):
            if blob:
                open(os.path.join(d, name), "wb").write(blob)
        print(f"unpacked to {d} (page {h['page_size']}, header v{h['header_version']})")
    elif cmd == "repack":
        h, hdr, kernel, _, second, dtbo = parse(sys.argv[2])
        ramdisk = open(sys.argv[3], "rb").read()
        if len(sys.argv) > 5:
            kernel = open(sys.argv[5], "rb").read()
            struct.pack_into("<I", hdr := bytearray(hdr), 8, len(kernel))
            hdr = bytes(hdr)
            h["kernel_size"] = len(kernel)
        img = build(h, hdr, kernel, ramdisk, second, dtbo)
        open(sys.argv[4], "wb").write(img)
        # self-check
        h2, hdr2, k2, r2, s2, d2 = parse(sys.argv[4])
        assert k2 == kernel and r2 == ramdisk and s2 == second
        assert hdr2[:8] == hdr[:8] and hdr2[20:576] == hdr[20:576]
        print(f"repacked {sys.argv[4]} ({len(img)} bytes); kernel/header identical, ramdisk replaced")
    elif cmd == "hide-dt-fstab":
        k = bytearray(open(sys.argv[2], "rb").read())
        n = hide_dt_fstab(k)
        open(sys.argv[3], "wb").write(k)
        print(f"renamed {n} device-tree 'fstab' node(s) to 'fstax'")
        if n == 0:
            sys.exit("no fstab node found in appended device tree")
    else:
        sys.exit(__doc__)


def hide_dt_fstab(k):
    """Rename the /firmware/android/fstab node of appended DTBs to 'fstax'.

    Oreo's first-stage init mounts /system and /vendor from that node; without
    it the (recovery) ramdisk boots without touching /system at all.
    Same-length rename, so the DTB stays valid.
    """
    count = 0
    pos = 0
    while True:
        pos = k.find(b"\xd0\x0d\xfe\xed", pos)
        if pos < 0:
            return count
        total = int.from_bytes(k[pos + 4:pos + 8], "big")
        off_struct = int.from_bytes(k[pos + 8:pos + 12], "big")
        size_struct = int.from_bytes(k[pos + 36:pos + 40], "big") if total > 40 else 0
        if 0 < total < 4 * 1024 * 1024 and off_struct < total:
            s0 = pos + off_struct
            s1 = s0 + (size_struct or (total - off_struct))
            i = s0
            while True:
                i = k.find(b"\x00\x00\x00\x01fstab\x00", i, s1)
                if i < 0:
                    break
                k[i + 4:i + 9] = b"fstax"
                count += 1
                i += 10
        pos += 4


if __name__ == "__main__":
    main()
