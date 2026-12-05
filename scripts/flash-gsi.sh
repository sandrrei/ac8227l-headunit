#!/usr/bin/env bash
# Flash a raw (non-sparse) system image to the ANDROID partition of an
# AC8227L head unit over ADB, then wipe /data via the stock recovery.
#
# Usage:
#   ./scripts/flash-gsi.sh <system-raw.img>            # flash + wipe data
#   ./scripts/flash-gsi.sh <system-raw.img> --no-wipe  # flash only
#
# Works from the stock firmware (root via `su 0`) and from a userdebug GSI
# (root via `adb root`). Convert sparse images first: simg2img in.img out.img
#
# WARNING: wiping erases userdata (apps, settings). Have a verified backup.
set -euo pipefail

IMG="${1:?usage: $0 <system-raw.img> [--no-wipe]}"
WIPE=1; [ "${2:-}" = "--no-wipe" ] && WIPE=0

PART=mmcblk0p22          # ANDROID (= system) on this unit
PARTNAME=ANDROID
DEV=/dev/block/$PART
TMP=/data/local/tmp/system-flash.img

die()  { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

# ---------------------------------------------------------------- host checks
[ -f "$IMG" ] || die "image not found: $IMG"
file "$IMG" | grep -q "sparse" && die "sparse image - convert with: simg2img $IMG raw.img"
SIZE=$(stat -c %s "$IMG")
[ $((SIZE % 4096)) -eq 0 ] || die "image size is not a multiple of 4096"

step "Waiting for device"
adb wait-for-device

# root helper: GSI (adb root) or stock (su 0)
if adb root 2>/dev/null | grep -q -E "restarting|already running as root"; then
  sleep 3; adb wait-for-device
fi
if [ "$(adb shell id -u | tr -d '\r')" = "0" ]; then
  R() { adb shell "$*"; }
else
  [ "$(adb shell su 0 id -u | tr -d '\r')" = "0" ] || die "no root (neither adb root nor su 0)"
  R() { adb shell "su 0 sh -c '$*'"; }
fi
echo "root OK"

# ------------------------------------------------------------- device checks
step "Checking device"
PLATFORM=$(adb shell getprop ro.board.platform | tr -d '\r')
[ "$PLATFORM" = "ac8227l" ] || [ "$PLATFORM" = "" ] || die "unexpected platform: $PLATFORM"
NAME=$(R "grep PARTNAME /sys/block/mmcblk0/$PART/uevent" | tr -d '\r' | cut -d= -f2)
[ "$NAME" = "$PARTNAME" ] || die "$PART is '$NAME', expected '$PARTNAME'"
PSIZE=$(( $(R "cat /sys/block/mmcblk0/$PART/size" | tr -d '\r') * 512 ))
[ "$SIZE" -le "$PSIZE" ] || die "image ($SIZE) larger than partition ($PSIZE)"
echo "platform=$PLATFORM  $PART=$NAME  partition=$PSIZE  image=$SIZE"

# ---------------------------------------------------------------- push image
step "Pushing image to $TMP"
adb push "$IMG" "$TMP"
LOCAL_MD5=$(md5sum "$IMG" | cut -d' ' -f1)
REMOTE_MD5=$(R "md5sum $TMP" | tr -d '\r' | cut -d' ' -f1)
[ "$LOCAL_MD5" = "$REMOTE_MD5" ] || die "md5 mismatch after push"
echo "md5 OK ($LOCAL_MD5)"

# ------------------------------------------------------------------- confirm
echo
echo "About to write $IMG to $DEV ($PARTNAME)."
[ $WIPE -eq 1 ] && echo "Then /data will be WIPED via recovery."
read -r -p "Type YES to continue: " ans
[ "$ans" = "YES" ] || die "aborted"

# --------------------------------------------------------------------- flash
step "Writing $DEV"
R "dd if=$TMP of=$DEV bs=1048576 && sync"

step "Verifying written data"
BLOCKS=$((SIZE / 4096))
DEV_MD5=$(R "dd if=$DEV bs=4096 count=$BLOCKS 2>/dev/null | md5sum" | tr -d '\r' | cut -d' ' -f1)
[ "$DEV_MD5" = "$LOCAL_MD5" ] || die "verification FAILED - do not reboot, re-run the flash"
echo "verify OK"
R "rm -f $TMP"

# ---------------------------------------------------------------- wipe / boot
if [ $WIPE -eq 1 ]; then
  step "Scheduling data wipe in recovery and rebooting"
  R "mkdir -p /cache/recovery && echo --wipe_data > /cache/recovery/command"
  adb reboot recovery
else
  step "Rebooting"
  adb reboot
fi

echo
echo "Done. Restart with the ignition afterwards so the MCU and reverse camera resync."
echo "If it bootloops: adb wait-for-device; adb root; then flash the stock image with this script."
