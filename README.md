# AC8227L Android Head Unit — Reverse Engineering, Backup & Upgrade

Notes, scripts and findings for a cheap Chinese 2-DIN Android car radio
(model **B9212B**) built on the **MediaTek AC8227L**. The unit claims to run
Android 10, but it actually runs Android 8.1, so apps that need Android 10+
(e.g. recent **Waze** builds) refuse to install.

Goal of the project: get a newer Android (Treble GSI, Android 10+) running on
the original kernel and vendor partition, while keeping the stock car features
(radio, MCU, steering-wheel keys, reverse camera).

> ⚠️ Everything here can brick your unit. Make and verify a full backup first.

---

## 1. What the unit claims vs. what it really is

| Settings / "System Info" says | Reality (verified via ADB)              |
|-------------------------------|-----------------------------------------|
| Android 10.0                  | **SDK 27 = Android 8.1 Oreo**           |
| Kernel 4.14.116               | **Linux 3.18.79** (`uname -a`)          |
| CPU "8239 (1.5GHz x 4)"       | **MediaTek AC8227L**, 4× Cortex-A7 (ARMv7, `0xc07`) |
| Build `android-trunk-p0`      | Cosmetic string                          |
| 2 GB RAM / 32 GB flash        | 2 GB RAM / ~29 GB eMMC (matches)        |
| Display 1024×600 LVDS         | Matches                                  |

How to check on your own unit:

```sh
adb shell getprop ro.build.version.sdk     # 27 = 8.1, 28 = 9, 29 = 10
adb shell getprop ro.board.platform        # ac8227l
adb shell getprop ro.product.cpu.abi       # armeabi-v7a (32-bit only)
adb shell uname -a
adb shell cat /proc/cpuinfo
```

Hostname in the ADB prompt: `8227L_demo`.

### Relevant system properties

| Property                       | Value         |
|--------------------------------|---------------|
| `ro.build.type` / `ro.build.tags` | `user` / `test-keys` |
| `ro.debuggable`                | `1`           |
| `ro.secure`                    | `1`           |
| `ro.treble.enabled`            | `true`        |
| `ro.vndk.version`              | *(empty)*     |
| `ro.build.system_root_image`   | *(empty)* → A-only, non system-as-root |
| `ro.boot.dynamic_partitions`   | *(empty)* → no `super` partition |
| `ro.boot.verifiedbootstate`    | `green`       |
| `ro.boot.veritymode`           | `disabled`    |
| SELinux                        | `Permissive` (set on kernel cmdline) |

Kernel cmdline also carries vendor flags such as `xy_carplay=1`,
`xy_insidefm=1`, `xy_ahd=0`, `xy_dsp=0`.

---


## Android 10 (GSI) — working

A phh-treble Android 10 GSI now boots on this unit with Wi-Fi, audio, touch,
bezel keys and already-installed apps such as Waze. Boot and recovery stay
stock (they are signed). The image is built from the public GSI plus files
from your own backup with `scripts/build-gsi-image.sh`.
Full write-up: [docs/android10-gsi.md](docs/android10-gsi.md).

## 2. Root access (already present)

The firmware ships the AOSP debug `su`, restricted to the `shell` group (ADB):

```
-rwsr-x--- root shell u:object_r:su_exec:s0 /system/xbin/su
```

Apps cannot use it, but ADB can. It does **not** accept `-c`:

```sh
adb shell
su              # root shell
su 0 id         # run a single command as root
```

`su -c id` fails with `su: invalid uid/gid '-c'` — that is why the unit
looks "rooted but locked".

---

## 3. Partition layout (eMMC `mmcblk0`)

There is no `/dev/block/by-name` symlink directory in the running system;
names come from sysfs:

```sh
for p in /sys/block/mmcblk0/mmcblk0p*; do
  echo "$(basename $p) $(grep PARTNAME $p/uevent | cut -d= -f2)"
done
```

| Node          | Name       | Size     | Purpose |
|---------------|------------|----------|---------|
| mmcblk0boot0  | —          | 4 MiB    | **Preloader** (first-stage bootloader) |
| mmcblk0boot1  | —          | 4 MiB    | eMMC boot area 2 |
| p1            | PRO_INFO   | 3 MiB    | Factory/product info ⚠️ unique |
| p2            | NVRAM      | 5 MiB    | Wi-Fi/BT MAC, calibration ⚠️ unique |
| p3            | PROTECT_F  | 10 MiB   | NVRAM backup ⚠️ unique |
| p4            | PROTECT_S  | 10 MiB   | NVRAM backup ⚠️ unique |
| p5            | SECCFG     | 128 KiB  | Bootloader lock state |
| p6            | LK         | 384 KiB  | Little Kernel (bootloader / fastboot) |
| p7            | TEE1       | 5 MiB    | Trusted Execution Environment |
| p8            | TEE2       | 5 MiB    | TEE backup |
| p9            | ARM2       | 4 MiB    | Probably the second-core firmware (fast reverse camera) |
| p10           | BOOTIMG    | 16 MiB   | Kernel 3.18 + ramdisk |
| p11           | RECOVERY   | 16 MiB   | Recovery |
| p12           | SEC_RO     | 6 MiB    | Secure RO |
| p13           | MISC       | 512 KiB  | Boot control / misc |
| p14           | LOGO       | 3 MiB    | Boot logo |
| p15           | METAZONE   | 1 MiB    | — |
| p16           | ODMDTBO    | 512 KiB  | Device-tree overlays |
| **p17**       | **VENDOR** | 512 MiB  | **HALs and drivers — reused by a GSI** |
| p18           | EXPDB      | 10 MiB   | Crash dumps |
| p19           | KB         | 1 MiB    | — |
| p20           | DKB        | 1 MiB    | — |
| p21           | FRP        | 1 MiB    | Factory reset protection |
| **p22**       | **ANDROID**| 1.5 GiB  | **= system — replaced by a GSI** |
| p23           | CACHE      | 256 MiB  | Cache |
| p24           | userdata   | ~26.5 GiB| User data |
| rpmb          | —          | 4 MiB    | Replay-protected area (not readable, not needed) |

Kernel's fstab path: `/dev/block/platform/soc/11230000.mmc/by-name/<NAME>`.
`/system` and `/vendor` are ext4 with **no dm-verity flags**; `/data` uses
`encryptable=footer`.

⚠️ **Never** write PRO_INFO / NVRAM / PROTECT_F / PROTECT_S images taken from
another unit, and never publish your own: they contain device-unique data.

---

## 4. Full backup (no PC tools besides ADB)

Backs up everything except `userdata` (~2.5 GB). Runs `dd` on the device,
then pulls and verifies.

```sh
adb push scripts/backup-on-device.sh /sdcard/
adb shell
su
sh /sdcard/backup-on-device.sh        # every line must say OK
exit; exit

./scripts/pull-and-verify.sh ~/radio-backup   # must end with ALL IDENTICAL
```

Note: piping `dd` through `adb exec-out "su 0 dd …"` produced empty files on
this unit — dumping to `/sdcard` first and using `adb pull` works reliably.

Keep at least two copies (local disk + cloud) before touching anything.

---

## 5. Restore

### 5a. Unit still boots (ADB + root)

Push the image and write it back from a root shell:

```sh
adb push mmcblk0p10.img /sdcard/
adb shell
su
dd if=/sdcard/mmcblk0p10.img of=/dev/block/mmcblk0p10 bs=1048576
sync
```

- Safe this way: BOOTIMG, RECOVERY, LOGO, LK, MISC, NVRAM-family (own backup only).
- **System / vendor**: do not overwrite while mounted — use recovery or BROM (5b).
- **Preloader (boot0)** is write-protected by the kernel; only touch it if you
  really must: `echo 0 > /sys/block/mmcblk0boot0/force_ro` before `dd`.

### 5b. Unit does not boot — MediaTek BROM mode *(untested on this unit)*

MediaTek SoCs expose a USB boot ROM mode that works even with a broken
preloader. Candidate tools:

- [mtkclient](https://github.com/bkerler/mtkclient) — e.g. `python mtk w BOOTIMG mmcblk0p10.img`
- SP Flash Tool — needs a scatter file built from the table above.

Whether AC8227L is supported by mtkclient still has to be confirmed.

---

## 6. Stock vendor apps (to port into a GSI)

From `ls /system/app /system/priv-app`. The `Gala*`, `Pve*`, `Xy*`, `Backcar`
and `*Canbus*` packages are the head-unit specific ones; the rest is AOSP,
MediaTek or Google.

| Package | Likely role |
|---------|-------------|
| `GalaRadio_integrate` | FM/AM radio app (talks to the MCU tuner) |
| `FMRadio` (priv-app) | MediaTek FM stack |
| `GalaMusic`, `GalaVideo`, `GalaProvider` | Media player + content provider |
| `Backcar` (priv-app) | Reverse camera |
| `BrakeCheck` | Video-while-driving lock (handbrake input) |
| `CopyCanbus`, `PvCanset` | CAN-bus decoder setup |
| `XyautoSettings`, `XYAppSettingView` | "Car Settings" / factory menus |
| `LauncherXYAll`, `Launcher` (priv-app) | Head-unit launcher |
| `PveThemeSetting`, `PveOtaCheck`, `PveDownload`, `Pveapsbridge` | Theme, OTA and bridge services |
| `XyInstallApk` | Vendor APK installer |
| `ZlinkActivationCode` | ZLink (CarPlay / Android Auto projection) |
| `BTSuite`, `BtTool`, `MtkBluetooth` | Bluetooth hands-free / music |
| `QuickBootManager` | Fast boot / suspend on ignition |
| `LogoSelector` | Boot logo picker |
| `YGPS`, `EngineerMode`, `MTKLogger`, `AutoTest` | MediaTek debug / test tools |
| `EasyRemind` | — |

Still to inventory: native daemons and vendor framework jars that talk to the
MCU (`/system/bin`, `/system/framework`, `init.svc.*` properties).

---

## 7. Waze in the meantime

Because the unit is Android 8.1, the last Waze release that supports
Android 8 (the version before **5.9.90**, `armeabi-v7a` variant) can be
side-loaded. Disable auto-updates for Waze in the Play Store afterwards.

---

## 8. Roadmap — Treble GSI

- [x] Identify real SoC, Android and kernel versions
- [x] Find root access
- [x] Full verified eMMC backup
- [x] Inventory vendor apps in `/system` (see section 6)
- [ ] Inventory native MCU/CAN daemons and vendor framework jars
- [ ] Study `/vendor/manifest.xml` and the MCU serial interface
- [ ] Test an Android 10+ **arm32 A-only** GSI on `ANDROID` (system)
- [ ] Port stock car apps/services into the GSI (Magisk module or system overlay)
- [ ] Confirm BROM recovery path (mtkclient / SP Flash Tool)

Known risks: kernel 3.18 lacks features newer Android expects (eBPF etc.),
no public kernel source for AC8227L, `ro.vndk.version` empty (vendor may not
be fully Treble-clean), 2 GB RAM.

---

## Disclaimer

For educational purposes. You are responsible for your own hardware.
Do not modify an infotainment system in a way that distracts you while driving.
