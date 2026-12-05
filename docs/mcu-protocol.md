# AC8227L / XYAuto head unit — MCU protocol notes

Findings from analysing the stock firmware (`F9212B_00020_V001`, Android 8.1,
XYAuto "gongban" board). These are our own notes on the interface; no vendor
code is reproduced here.

## Where the car logic lives

On this firmware the car-specific logic does **not** run in a normal app.
It is part of `system_server`, inside the vendor's
`/system/framework/mediatek-services.jar`:

| Service (in system_server) | Talks to | Native library | JNI class |
|----------------------------|----------|----------------|-----------|
| `NewkeypadMonitor` | Main MCU | `libSerial_key.so` | `Xynewkeyinfo.SerialPort` |
| `CanbusMonitor`    | CAN decoder box | `libSerial_port.so` | `Xycanbusinfo.SerialPort` |
| — | External box | `libSerial_box.so` | `XyboxInfor.SerialPort` |

Consequence: a Treble GSI ships a clean AOSP framework, so all of this
disappears. Keys, ACC/power handling, volume knob, CAN and MCU time sync must
be re-implemented (e.g. as a persistent privileged "MCU bridge" app).

The reverse camera (`Backcar` priv-app + `vendor.autochips.hardware.backcar@1.0`
HAL) and the FM tuner (`android.hardware.broadcastradio@1.x` HAL) are separate
and expected to survive a GSI.

## Serial ports

| Device | Baud | Used for |
|--------|------|----------|
| `/dev/ttyMT2` | 115200 | **Main MCU** (keys, power/ACC, volume, time, radio, MCU upgrade) |
| `/dev/ttyMT3` | 38400 default (from `Settings.System canbus_bandrate`, 9600 … 4 Mbaud) | **CAN decoder box** |
| `/dev/ttyMT1` | — | MediaTek connectivity (`wmt_launcher`) |

Permissions are set by `/vendor/etc/init/hw/init.ac8227l.rc` (vendor, so they
survive a GSI). Note: a comment there says "ttyMT3 for mcu", but the code
opens the MCU on `ttyMT2`.

Other device nodes used by `libSerial_key.so`: `/dev/mygpio`, `/dev/kd_camera_hw`.

## Frame format (ARM ⇄ MCU, both directions)

```
0x5A 0xA5 LEN PAYLOAD[LEN-1] CHK
```

- `LEN` = payload length + 1
- `CHK` = two's complement of the 8-bit sum of the **payload bytes only**
  (`CHK = (-(sum(payload)) ) & 0xFF`; header and LEN are not included)
- Payload byte 0 is the command group, byte 1 usually the sub-command.

Example — ask MCU version (payload `23 00`):
`5A A5 03 23 00 DD`

The stock sender spaces queued frames by ~20 ms.

## ARM → MCU commands seen

| Payload (hex) | Meaning |
|---------------|---------|
| `23 00` | Read MCU version |
| `04 03 01` | Single-chip mode |
| `04 04` | Screen rotate |
| `04 05 01` / `04 05 02` | Rotate +/− (3-IO) |
| `05 06` | ARM power off |
| `05 0C` | Reboot ARM |
| `05 13` / `05 14` | Lock / unlock screen |
| `05 15` | ACC OFF acknowledged |
| `05 16` | ARM going to sleep |
| `05 17` | ACC ON answered |
| `07 07` | Main volume |
| `07 08` | Quick-boot on |
| `07 09` | Hardware back-car first |
| `31 00 01` | Ask time from MCU |
| `54` | Go to launcher |
| `64` | GPS ready |
| `44` | End MCU upgrade mode |

## MCU → ARM groups seen

| Group | Handled as |
|-------|------------|
| `0x02` | IR / key-learning config update |
| `0x05` | Power-key / ACC control (sub `0x0D…0x16` map to key codes, `0xA4` special) |
| `0x10` | Key event (key code, value, press/release; volume knob with step count) |
| `0x12` | Device info |
| `0x13` | Radio info |
| `0x21` | Time: sub `00` = MCU asks time, sub `01` = MCU sends time |
| `0x2F` | MCU debug |
| `0x33` | MCU version info |
| `0x34` | Key learning |
| `0x38` | Key data import/export |
| `0x3A` | Time info |
| `0x3C` | MCU device |
| `0x3F` | Serial-number info |
| `0x4B` | MCU upgrade status |
| `0x50` | MCU upgrade step |
| `0x66` | Display info |
| `0x7A` | MCU requests user code |
| `0x96` | Extra device info (SD card state) |
| `0xBA` | Touch/GT panel info |

Before boot completes, only `05 A4` and `21 01` are processed.

## JNI functions in `libSerial_key.so` (`Xynewkeyinfo.SerialPort`)

`open(String path, int baud, int flags)` (static, returns `FileDescriptor`),
`close`, `accpoweron/off`, `ampctrlonoff(int)`, `setAMPrange(int)`, `btreset`,
`checkboard`, `usbpoweron/off`, `usbrepoweron`, `setBackcarStatus(int)`,
`setAvinVideo(int)`, `setBCS(int)`, `setFmPowerenable(int)`, `getFmState`,
`getXyFmType`, `setGPIO(int)`, `gpio124Low`, `setmt3561blenable(int)`,
`setmt3561mute(int)`, `cpnavilight(int)`, `closeupgradelight`,
`disablepowerkey`, `setnavitosystem(String)`, `sleeptestsuspend/resume`,
`synctpmtz`, `getxylcmtype`, `getxymipiicindex`, `get7729State`,
`getgc0313State`.

A replacement app can declare a Java class with the same package/class name
(`Xynewkeyinfo.SerialPort`) and the same native signatures, then
`System.loadLibrary("Serial_key")`.

## Open questions

- Exact key-code table for group `0x10` (needs live capture or deeper reading).
- Full ACC-off / sleep sequence and timing.
- CAN box protocol (depends on the car's decoder model).

## Bezel touch keys (not MCU)

The keys printed on the glass (power, home, back, vol+, vol−) are reported by
the touch panel driver as normal Linux key events on `mtk-tpd`
(`/dev/input/event1`). They never go through the MCU.

| Key | Linux code | Stock mapping (`/system/usr/keylayout/Generic.kl`) |
|-----|-----------|------------------------------------------------------|
| Home | 172 `KEY_HOMEPAGE` | `HOME` |
| Back | 158 `KEY_BACK` | `BACK` |
| Vol+ | 686 (0x2AE) | `PVE_VOL_ADD` (vendor-only keycode) |
| Vol− | 687 (0x2AF) | `PVE_VOL_DEC` (vendor-only keycode) |
| Power | 683 (0x2AB) | `PVE_POWER` (vendor-only keycode; acts as mute) |

A GSI ships a clean `Generic.kl`, so the three `PVE_*` keys are lost. Fix for
a GSI: add `/vendor/usr/keylayout/mtk-tpd.kl` mapping 686/687/683 to
`VOLUME_UP` / `VOLUME_DOWN` / `VOLUME_MUTE`. Do **not** add it on the stock
firmware (it would override the vendor handling).

## Live MCU traffic observed (stock firmware)

- Group `0x12` (device state) arrives about once per second: heartbeat.
- Extra `0x12` frames on reverse gear and headlight changes; headlights also
  trigger a DSP (ADAU1701) brightness/audio adjustment.
- `0x21` time sync shortly after boot.
- Ignition off: MCU sends group `0x05` every ~3 s until power is cut.

Notes:
- `adb reboot` restarts Android only; the MCU and the ARM2 fast-camera core
  stay in their old state, so the reverse camera may not work until the
  ignition is cycled. Always restart with the ignition after experiments.
- `Settings.System newkeypad_debug=1` should enable raw byte logging in
  `NewkeypadMonitor`, but did not take effect in testing.
