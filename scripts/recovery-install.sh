#!/usr/bin/env bash
# Let the stock recovery do the work, with /system unmounted and no keys:
#
#   ./scripts/recovery-install.sh install <signed-flash.zip>
#       copies the zip to /data/media/0 and reboots into recovery, which
#       verifies the signature and runs tools/flasher (writes ANDROID).
#
#   ./scripts/recovery-install.sh wipe
#       reboots into recovery and performs a factory reset (wipes /data, /cache).
#
# Works from the stock firmware (root via `su 0`) and from a userdebug GSI
# (root via `adb root`). Install and wipe are separate runs on purpose.
set -euo pipefail

ACTION="${1:?usage: $0 install <zip> | wipe}"
REMOTE=/data/local/tmp/radio-flash.zip      # recovery reads /data directly
PUSH_PATH=$REMOTE

die()  { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

step "Waiting for device"
adb wait-for-device
[ "$(adb get-state)" = "device" ] || die "device not in Android mode ($(adb get-state))"
echo "waiting for Android to finish booting..."; until [ "$(adb shell getprop sys.boot_completed | tr -d "\r")" = "1" ]; do sleep 2; done

if adb root 2>/dev/null | grep -q -E "restarting|already running as root"; then
  sleep 3; adb wait-for-device
fi
if [ "$(adb shell id -u | tr -d '\r')" = "0" ]; then
  R() { adb shell "$*"; }
else
  [ "$(adb shell su 0 id -u | tr -d '\r')" = "0" ] || die "no root (neither adb root nor su 0)"
  R() { adb shell "su 0 sh -c '$*'"; }
fi
PLATFORM=$(adb shell getprop ro.board.platform | tr -d '\r')
[ -z "$PLATFORM" ] || [ "$PLATFORM" = "ac8227l" ] || die "unexpected platform: $PLATFORM"
[ "$(adb shell getprop ro.crypto.state | tr -d '\r')" != "encrypted" ] || die "/data is encrypted; recovery cannot read the zip"

case "$ACTION" in
  install)
    ZIP="${2:?usage: $0 install <signed-flash.zip>}"
    [ -f "$ZIP" ] || die "not found: $ZIP"
    step "Copying package to $REMOTE"
    adb push "$ZIP" "$PUSH_PATH"
    L=$(md5sum "$ZIP" | cut -d' ' -f1)
    D=$(R "md5sum $REMOTE" | tr -d '\r' | cut -d' ' -f1)
    [ "$L" = "$D" ] || die "md5 mismatch after copy"
    echo "md5 OK ($L)"
    CMD="--update_package=$REMOTE"
    ;;
  wipe)
    CMD="--wipe_data"
    ;;
  *) die "unknown action: $ACTION" ;;
esac

echo
echo "Recovery command: $CMD"
read -r -p "Type YES to reboot into recovery and run it: " ans
[ "$ans" = "YES" ] || die "aborted (nothing written to any partition)"

R "mkdir -p /cache/recovery && echo $CMD > /cache/recovery/command"
adb reboot recovery
echo
echo "The recovery is working now. Watch the screen; it reboots by itself when done."
echo "Afterwards restart with the ignition so the MCU and reverse camera resync."
