#!/usr/bin/env bash
# Build a bootable Android 10 system image for the AC8227L head unit from the
# phh-treble GSI (arm a-only, Android 10) plus files from YOUR OWN stock backup.
# Works on a copy with debugfs: no root, no mounting.
#
# usage: scripts/build-gsi-image.sh GSI_RAW.img STOCK_SYSTEM.img STOCK_VENDOR.img OUT.img
#   GSI_RAW.img       raw ext4 GSI (convert a sparse one first with simg2img)
#   STOCK_SYSTEM.img  backup of mmcblk0p22 (ANDROID)
#   STOCK_VENDOR.img  backup of mmcblk0p17 (VENDOR)
# needs: debugfs, e2fsck (e2fsprogs), python3; optional: secilc (policy self-check)
# tools/xyaudio/out/{xyamp,xymcu} must be built first (cd tools/xyaudio && make).
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
GSI=$1 SYS=$2 VEN=$3 OUT=$4
T=$REPO/tools/gsi X=$REPO/tools/xyaudio/out
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
for f in "$GSI" "$SYS" "$VEN" "$X/xyamp" "$X/xymcu"; do [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }; done

dfs()  { debugfs -R "$1" "$2" 2>/dev/null; }
get()  { dfs "dump $2 $3" "$1"; [ -s "$3" ] || { echo "cannot read $2 from $1" >&2; exit 1; }; }
CMDS=$W/cmds; : > "$CMDS"
# put SRC DEST_DIR NAME GID MODE LABEL  (replaces an existing file)
put() { printf 'cd %s\nrm %s\nwrite %s %s\nset_inode_field %s uid 0\nset_inode_field %s gid %s\nset_inode_field %s mode %s\nea_set %s security.selinux %s\\000\n' \
          "$2" "$3" "$1" "$3" "$3" "$3" "$4" "$3" "$5" "$3" "$6" >> "$CMDS"; }

echo "== copying GSI"
cp --reflink=auto "$GSI" "$OUT"
dfs "stat /bin/linker" "$OUT" | grep -q symlink || { echo "not an Android 10 phh GSI?" >&2; exit 1; }

echo "== SELinux: make the split policy load under the 8.1 init"
get "$OUT" /etc/selinux/plat_sepolicy.cil "$W/plat.cil"
get "$OUT" /etc/selinux/mapping/27.0.cil "$W/map.cil"
get "$VEN" /etc/selinux/nonplat_sepolicy.cil "$W/ven.cil"
python3 "$T/fix-sepolicy.py" "$W/plat.cil" "$W/map.cil" "$W/ven.cil" "$W/plat2.cil" "$W/map2.cil"
if command -v secilc >/dev/null; then
  secilc "$W/plat2.cil" -M true -G -N -c 30 "$W/map2.cil" "$W/ven.cil" -o "$W/pol" -f /dev/null \
    && echo "   policy compiles with the 8.1 init arguments" || { echo "policy does not compile" >&2; exit 1; }
fi
put "$W/plat2.cil" /etc/selinux plat_sepolicy.cil 0 0100644 u:object_r:sepolicy_file:s0
put "$W/map2.cil" /etc/selinux/mapping 27.0.cil 0 0100644 u:object_r:sepolicy_file:s0

echo "== init: APEX bootstrap early, head-unit fixes"
put "$T/apex-setup.rc" /etc/init apex-setup.rc 0 0100644 u:object_r:system_file:s0
put "$T/gsi-ac8227l.rc" /etc/init gsi-ac8227l.rc 0 0100644 u:object_r:system_file:s0
printf 'mkdir /etc/gsi-ac8227l\nset_inode_field /etc/gsi-ac8227l mode 040755\nea_set /etc/gsi-ac8227l security.selinux u:object_r:system_file:s0\\000\n' >> "$CMDS"
for f in audio_policy_volumes.xml default_volume_tables.xml wpa_supplicant_overlay.conf; do
  put "$T/$f" /etc/gsi-ac8227l "$f" 0 0100644 u:object_r:vendor_configs_file:s0
done
put "$T/mtk-tpd.kl" /usr/keylayout mtk-tpd.kl 0 0100644 u:object_r:system_file:s0
put "$X/xyamp" /bin xyamp 2000 0100755 u:object_r:system_file:s0
put "$X/xymcu" /bin xymcu 2000 0100755 u:object_r:system_file:s0
put "$T/xy-audio-init.sh" /bin xy-audio-init.sh 2000 0100755 u:object_r:system_file:s0

echo "== keymaster: read ro.keymaster.xxx.* instead of the GSI version"
get "$OUT" /lib/vndk-27/libsoftkeymasterdevice.so "$W/km.so"
python3 - "$W/km.so" <<'PY'
import sys
p=sys.argv[1]; b=open(p,'rb').read()
for a,c in ((b'ro.build.version.release\0',b'ro.keymaster.xxx.release\0'),
            (b'ro.build.version.security_patch\0',b'ro.keymaster.xxx.security_patch\0')):
    if b.count(c)==1: continue
    assert b.count(a)==1, a; b=b.replace(a,c)
open(p,'wb').write(b)
PY
put "$W/km.so" /lib/vndk-27 libsoftkeymasterdevice.so 0 0100644 u:object_r:system_lib_file:s0

echo "== build.prop"
get "$OUT" /build.prop "$W/build.prop"
if ! grep -q '^# --- AC8227L' "$W/build.prop"; then
  fp=$(sed -n 's/^ro.system.build.fingerprint=//p' "$W/build.prop")
  sed "s|@FINGERPRINT@|$fp|" "$T/build.prop.append" >> "$W/build.prop"
fi
put "$W/build.prop" / build.prop 0 0100600 u:object_r:system_file:s0

echo "== vendor-side libraries from the stock system backup"
mkdir -p "$W/libs"
grep -vE '^\s*(#|$)' "$T/vendor-libs.txt" | while read -r l; do
  get "$SYS" "/lib/$l" "$W/libs/$l"
  put "$W/libs/$l" /lib/vndk-27 "$l" 0 0100644 u:object_r:system_lib_file:s0
done

echo "== writing $(grep -c '^write' "$CMDS") files"
debugfs -w -f "$CMDS" "$OUT" 2>&1 | grep -iE 'error|no space|corrupt' && { echo "debugfs reported errors" >&2; exit 1; } || true
e2fsck -fn "$OUT" >/dev/null 2>&1 || { echo "e2fsck found problems in $OUT" >&2; exit 1; }
dfs "cat /etc/init/gsi-ac8227l.rc" "$OUT" | cmp -s - "$T/gsi-ac8227l.rc" || { echo "verification failed" >&2; exit 1; }
echo "OK: $OUT ($(stat -c %s "$OUT") bytes). Flash it to ANDROID (mmcblk0p22) with SP Flash Tool, Download Only."
