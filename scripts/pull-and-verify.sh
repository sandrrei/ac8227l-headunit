#!/usr/bin/env bash
# Pull the on-device backup to the PC and verify every image.
# Usage: ./scripts/pull-and-verify.sh [destination-dir]
set -euo pipefail

DEST="${1:-./backup-$(date +%Y%m%d)}"
mkdir -p "$DEST"

adb pull /sdcard/rb/. "$DEST"
cd "$DEST"

echo "--- verifying against md5.txt generated on the device"
md5sum -c md5.txt

echo "--- cross-checking device hashes vs local hashes"
adb exec-out "su 0 sh -c 'cd /sdcard/rb && md5sum *.img'" | sort -k2 > md5-device.txt
md5sum *.img | sort -k2 > md5-local.txt
diff md5-local.txt md5-device.txt && echo "ALL IDENTICAL"

echo
echo "Backup stored in: $(pwd)"
echo "Keep at least two copies (e.g. local disk + Nextcloud) before modifying the unit."
