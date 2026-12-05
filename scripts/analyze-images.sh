#!/usr/bin/env bash
# Analyze system (p22) and vendor (p17) images offline, read-only.
# Usage: ./scripts/analyze-images.sh <backup-dir> [report-file]
set -u
DIR="${1:?usage: $0 <backup-dir> [report-file]}"
OUT="${2:-$HOME/radio-analysis.txt}"
S=/mnt/r-sys; V=/mnt/r-ven
sudo mkdir -p "$S" "$V"
mountpoint -q "$S" || sudo mount -o ro,loop "$DIR/mmcblk0p22.img" "$S"
mountpoint -q "$V" || sudo mount -o ro,loop "$DIR/mmcblk0p17.img" "$V"
[ -d "$S/system" ] && S="$S/system"   # system-as-root layout
PAT='xy|mcu|can|gala|car|pve|uart|serial|radio|tuner|backcar|arm2'
{
echo "=== system build.prop";  grep -E "ro\.(build|product|treble|vndk)" "$S/build.prop"
echo; echo "=== vendor build.prop"; grep -E "ro\.(build|product|vndk|board)" "$V/build.prop" 2>/dev/null
echo; echo "=== vendor manifest (HALs)"; grep -E "<name>|<version>|<transport" "$V/manifest.xml"
echo; echo "=== suspicious binaries"; ls "$S/bin" "$S/xbin" "$V/bin" 2>/dev/null | grep -i -E "$PAT"
echo; echo "=== init .rc files mentioning serial ports or vendor services"
grep -rIl -i -E "ttyMT|ttyS|xy|mcu|canbus" "$S/etc/init" "$V/etc/init" 2>/dev/null
echo; echo "=== services defined in those .rc files"
grep -rIh -E "^service " "$S/etc/init" "$V/etc/init" 2>/dev/null | grep -i -E "$PAT"
echo; echo "=== non-AOSP framework jars"
ls "$S/framework" | grep -i -v -E "^(android|com\.android|framework|ext|telephony|services|ims|core|bouncycastle|okhttp|apache|conscrypt|voip|wifi|org\.|javax|oat|arm)"
echo; echo "=== suspicious native libs"; ls "$S/lib" "$V/lib" 2>/dev/null | grep -i -E "$PAT"
echo; echo "=== permissions / features"; ls "$S/etc/permissions" | grep -i -E "xy|gala|car|pve|mtk"
} > "$OUT" 2>&1
echo "Report: $OUT ($(wc -l < "$OUT") lines)"
echo "Unmount when done: sudo umount /mnt/r-sys /mnt/r-ven"
