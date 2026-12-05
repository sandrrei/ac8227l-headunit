# Android 10 GSI on the AC8227L head unit

Status (Dec 2026): **boots and is usable in the car.** phh-treble Android 10
(v222, `system-quack-arm-aonly-vanilla`) on the stock Android 8.1 vendor, boot
and recovery partitions untouched.

| Works | Does not work (yet) |
|-------|---------------------|
| Boot, display, touch, bezel keys (home, back, vol±, power = mute) | Google services (vanilla GSI: no Play Store, YouTube, Firebase apps) |
| Wi-Fi | FM radio (tuner is driven by the MCU, no app yet) |
| Audio through the car speakers | Steering-wheel keys, ACC-off sleep, time sync (MCU bridge) |
| Already-installed apps (e.g. Waze) | Reverse camera app, factory settings (8888) app |
| | Android Bluetooth (controller has no BLE; Q stack aborts) |

## Constraints

- The LK only boots `boot`/`recovery` images signed with XYAuto's private
  RSA-2048 key (256-byte signature after the image; none of the AOSP test,
  verity, platform, shared or media keys match). So the **8.1 ramdisk and its
  `init` stay**. Everything below works around an Android 8.1 `init` running an
  Android 10 `/system`.
- `system`, `vendor` and the other partitions are not verified, so they can be
  written with SP Flash Tool (Download Only, one partition). See
  `scripts/make-spft-scatter.py`.

## Build and flash

```bash
cd tools/xyaudio && make && cd ../..          # static ARM helpers (needs arm-linux-gnueabihf-gcc)
simg2img system-quack-arm-aonly-vanilla.img gsi-raw.img   # if the GSI is sparse
scripts/build-gsi-image.sh gsi-raw.img backup/mmcblk0p22.img backup/mmcblk0p17.img gsi-ac8227l.img
scripts/make-spft-scatter.py --download ANDROID=gsi-ac8227l.img ...   # then SP Flash Tool, Download Only
```

The script works on a copy with `debugfs` (no root, no mount). Proprietary
libraries are taken from **your own backup** of the stock system partition;
none are stored in this repository.

First boot converts `/data`; afterwards the stock system will probably need a
factory reset. Leftover data from 8.1 also breaks some apps; see "Data
migration" below.

## What was wrong, in boot order

Each problem was found with logs from the 8.1 kernel's `console-ramoops`
(`/sys/fs/pstore`). It survives a warm reset and an SP Flash Tool cycle as long as the
unit keeps power (the yellow memory wire keeps it powered; use the RST button,
not the ignition, between test boot and reading the log). Only kernel console
levels 0–3 reach ramoops, so debug lines must be written as `<3>...` to
`/dev/kmsg`.

1. **SELinux policy does not compile** → `init` panics, LK shows "fastboot mode".
   The 8.1 init compiles the split policy itself
   (`secilc plat.cil -M true -G -N -c 30 mapping/27.0.cil nonplat_sepolicy.cil`,
   no `-m`), so duplicate type declarations are fatal, and XYAuto's vendor
   policy references three types XYAuto added to the *stock system* policy
   (`hal_dvr`, `hal_iap`, `hal_metalogo`). Fix: `tools/gsi/fix-sepolicy.py`
   (removes 7 duplicate declarations, adds the three types).
2. **`servicemanager`/`hwservicemanager` "No such file or directory"** →
   critical-service panic, then a hung reboot (frozen logo). Every Q binary
   uses `/system/bin/linker -> /apex/com.android.runtime/bin/linker`; phh
   mounts `/apex` on `early-fs`, but the 8.1 `init.rc` starts those services
   on `init`. Fix: `tools/gsi/apex-setup.rc` runs `apexd --bootstrap` on
   `early-init`.
3. **`netd` and `zygote` restart loop.** The 8.1 `init.rc` never runs
   `start apexd`, so `com.android.resolv`, `conscrypt` and `media` are not
   mounted. Fix: bind-mount the flattened APEXes in `apex-setup.rc`.
4. **Random early crashes.** `vendor/etc/init/hw/init.aee.rc` exports
   `LD_PRELOAD=libdirect-coredump.so` on `init`; Q binaries cannot load it
   (phh clears it only on `post-fs`). Fix: `export LD_PRELOAD :` on
   `late-init` (`gsi-ac8227l.rc`).
5. **`audioserver` SIGSEGV** → `system_server` waits forever for
   `media.audio_policy`. The Q policy engine crashes on the MediaTek volume
   file (`AUDIO_STREAM_ALTERNATE`). Fix: bind-mount the AOSP 10 volume curves
   over `/vendor/etc/audio_policy_volumes.xml` and `default_volume_tables.xml`.
6. **`system_server` crash in TrustManagerService** (keystore is null). The
   MTEE keymaster 3.0 HAL fails `configure` (`KM2_UREE ret=-38`) because the
   TEE gets the GSI's OS version/patch level. Fix (phh's method, done
   statically): patch `/system/lib/vndk-27/libsoftkeymasterdevice.so` to read
   `ro.keymaster.xxx.{release,security_patch}` and set them to the stock
   `10.0` / `2020-02-01`. phh's own `rw-system.sh` skips this device because
   the boot partition is called `BOOTIMG`.
7. **Missing vendor-side libraries** (`CANNOT LINK`, `audio.primary` "error -19",
   camera, NVRAM). On this platform many libraries used by `/vendor` blobs lived
   in the stock `/system/lib`. Fix: copy them (`tools/gsi/vendor-libs.txt`) into
   `/system/lib/vndk-27`.
8. `ro.build.fingerprint` missing (Q init computes it, 8.1 init does not) →
   added to `build.prop`.

## Hardware glue that lived in the stock `system_server`

The XYAuto service `NewkeypadMonitor` (in `mediatek-services.jar`) disappears
with the stock `/system`. Pieces re-implemented so far:

- **Audio.** Android output → MediaTek codec → `cd3313` audio processor
  (configured by the kernel when playback starts) → power amplifier. The MCU
  keeps the amplifier muted until the ARM side answers it. `xy-audio-init.sh`
  (run on `sys.boot_completed`) does what the stock service did:
  - `xyamp init`: `/dev/mygpio` ioctls `accpoweron`, `ampctrlonoff(0)`,
    `setAMPrange(100)`, `setmt3561mute(0)` (codes in `tools/xyaudio/xyamp.c`).
  - `xymcu send 05,17 64 07,09 07,07 03,04,01,01 03,0C,01,3C 06,00`: ACC-on
    answer (stops the MCU's `05 11` every ~3 s), GPS ready, HW back-car first,
    main volume, boot audio enable, MCU mute level, **MCU unmute (`06 00`)**.
  - The ADAU1701 DSP (`/dev/adau1701`, `libadau.so`) is **not populated** on
    this board (I2C writes fail); `xyadau` is kept as a research tool.
- **Bezel keys**: `tools/gsi/mtk-tpd.kl` (683 → mute as on stock, 686/687 → volume).

Still to do: an MCU bridge daemon (key group `0x10`, ACC off/sleep `0x05`,
time `0x21`, radio `0x13`) and an FM radio app.

## Data migration (from the 8.1 `/data`)

- Wi-Fi: "Cannot add/update network before store is read" → move
  `/data/misc/wifi/WifiConfigStore.xml` and `softap.conf` away, reboot.
- "Media keeps stopping": `pm clear com.android.providers.downloads com.android.providers.media`.
- Bluetooth keeps stopping: `settings put global bluetooth_on 0`.
- Old Play Store / Google apps from 8.1: uninstall or ignore (no GMS on vanilla).

## Root on the GSI

`adb root` restarts `adbd` and USB does not come back: use
`adb shell su 0 <cmd>` instead.
