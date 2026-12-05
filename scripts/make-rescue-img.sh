#!/usr/bin/env bash
# Build a RAM-only "rescue" image from the stock recovery for `fastboot boot`.
#
# Same kernel and boot parameters as the stock recovery, but the ramdisk:
#   - starts adbd as root, no authorization (ro.secure=0, ro.adb.secure=0)
#   - has a static busybox as /system/bin/sh (+ applets) so `adb shell` works
#   - does NOT start the recovery program (nothing runs on its own)
#
# Nothing is written to the device: `fastboot boot rescue.img` runs it from RAM.
#
# Usage: ./scripts/make-rescue-img.sh <stock-recovery.img> <busybox-armv7-static> <out.img>
set -euo pipefail

REC="${1:?usage: $0 <stock-recovery.img> <busybox> <out.img>}"
BB="${2:?busybox path}"
OUT="${3:?output image}"

die() { echo "ERROR: $*" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
BOOTIMG="python3 $HERE/bootimg.py"
file "$BB" | grep -q "ARM.*statically linked" || die "$BB is not a static ARM binary"

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

# ---- unpack (header is kept byte-for-byte when repacking)
$BOOTIMG info "$REC"
$BOOTIMG unpack "$REC" "$W/unpacked"

# ---- ramdisk: optional MediaTek 512-byte header (magic 0x58881688)
RD="$W/unpacked/ramdisk"
MTK_NAME=""
if [ "$(head -c 4 "$RD" | od -An -tx1 | tr -d ' ')" = "88168858" ]; then
  MTK_NAME=$(dd if="$RD" bs=1 skip=8 count=32 2>/dev/null | tr -d '\0')
  echo "MediaTek ramdisk header found (name: $MTK_NAME)"
  tail -c +513 "$RD" > "$W/rd.gz"
else
  cp "$RD" "$W/rd.gz"
fi

mkdir "$W/root"
( cd "$W/root" && gzip -dc "$W/rd.gz" | cpio -idm --quiet )
[ -f "$W/root/init.rc" ] || die "ramdisk does not look like a recovery ramdisk"

# ---- modifications
R="$W/root"
for f in default.prop prop.default; do
  [ -f "$R/$f" ] && [ ! -L "$R/$f" ] || continue
  sed -i -e 's/^ro.secure=.*/ro.secure=0/' -e 's/^ro.adb.secure=.*/ro.adb.secure=0/' \
         -e 's/^ro.debuggable=.*/ro.debuggable=1/' "$R/$f"
  grep -q '^ro.secure=' "$R/$f" || echo "ro.secure=0" >> "$R/$f"
  grep -q '^ro.adb.secure=' "$R/$f" || echo "ro.adb.secure=0" >> "$R/$f"
  echo "service.adb.root=1" >> "$R/$f"
done

# do not start the recovery program: add "disabled" to its service block
awk '
  /^service recovery / { print; print "    disabled"; next }
  { print }
' "$R/init.rc" > "$W/init.rc" && mv "$W/init.rc" "$R/init.rc"
chmod 750 "$R/init.rc"

# shell for adbd
mkdir -p "$R/system/bin"
cp "$BB" "$R/system/bin/busybox"
chmod 755 "$R/system/bin/busybox"
for a in sh ls cat dd mount umount sync reboot md5sum id mkdir rm cp mv chmod grep head tail \
         blockdev sleep df dmesg ps kill find xxd od wc sed; do
  ln -sf busybox "$R/system/bin/$a"
done

# ---- repack ramdisk (+ MediaTek header if the original had one)
( cd "$R" && find . | sort | cpio -o -H newc --quiet --owner=0:0 ) | gzip -9 > "$W/new.gz"
if [ -n "$MTK_NAME" ]; then
  python3 - "$W/new.gz" "$W/new.rd" "$MTK_NAME" <<'PY'
import struct, sys
data = open(sys.argv[1], "rb").read()
name = sys.argv[3].encode()[:32].ljust(32, b"\0")
hdr = struct.pack("<II", 0x58881688, len(data)) + name
hdr = hdr.ljust(512, b"\xff")
open(sys.argv[2], "wb").write(hdr + data)
PY
else
  cp "$W/new.gz" "$W/new.rd"
fi

# ---- kernel: hide the device-tree fstab so init does not mount /system early
#      (a broken /system would otherwise make init panic before adbd starts)
$BOOTIMG hide-dt-fstab "$W/unpacked/kernel" "$W/kernel.patched"

# ---- rebuild: original header, patched kernel, new ramdisk
$BOOTIMG repack "$REC" "$W/new.rd" "$OUT" "$W/kernel.patched"
echo "OK: $OUT ($(stat -c %s "$OUT") bytes)"
