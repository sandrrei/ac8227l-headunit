#!/system/bin/sh
# AC8227L: the audio part of what the stock system_server did at boot.
export LD_PRELOAD=
k() { echo "<3>xy-audio-init: $*" > /dev/kmsg; }
k "start"
/system/bin/xyamp init > /dev/null 2>&1; k "xyamp init rc=$?"
# 05 17 ACC-on answer, 64 GPS ready, 07 09 HW backcar first, 07 07 main volume,
# 03 04 01 01 boot audio enable, 03 0C 01 3C MCU mute level, 06 00 MCU unmute
/system/bin/xymcu send 05,17 64 07,09 07,07 03,04,01,01 03,0C,01,3C 06,00 > /dev/null 2>&1; k "xymcu rc=$?"
