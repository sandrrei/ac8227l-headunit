#!/system/bin/sh
# Full eMMC backup of an AC8227L head unit, run ON THE DEVICE as root.
#   adb push scripts/backup-on-device.sh /sdcard/
#   adb shell
#   su
#   sh /sdcard/backup-on-device.sh
# Skips userdata (p24) and the RPMB area.

OUT=/sdcard/rb
LAST=23   # last partition to back up (p24 = userdata)

mkdir -p "$OUT" && cd "$OUT" || exit 1

PARTS="mmcblk0boot0 mmcblk0boot1"
i=1
while [ $i -le $LAST ]; do PARTS="$PARTS mmcblk0p$i"; i=$((i+1)); done

for p in $PARTS; do
  echo "== $p"
  dd if=/dev/block/$p of=$p.img bs=1048576 || echo "ERROR $p"
done

cat /proc/partitions > partitions.txt
for p in /sys/block/mmcblk0/mmcblk0p*; do
  echo "$(basename $p) $(grep PARTNAME $p/uevent | cut -d= -f2)"
done > partnames.txt
getprop > getprop.txt
md5sum *.img > md5.txt

FAIL=0
for p in $PARTS; do
  a=$(md5sum /dev/block/$p | cut -d' ' -f1)
  b=$(md5sum $p.img | cut -d' ' -f1)
  if [ "$a" = "$b" ]; then echo "OK $p"; else echo "MISMATCH $p"; FAIL=1; fi
done

[ $FAIL -eq 0 ] && echo "All partitions verified." || echo "Some partitions FAILED - re-run."
