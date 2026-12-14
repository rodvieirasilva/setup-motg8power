# Custom boot visuals (RJ romantic theme)

The phone's boot chain is themed after the RJ romantic palette (the same
"Blue Romantic" colors as the Glance dashboard), so the always-on homelab
phone looks like the rest of the RJ apps when it restarts.

| Stage                       | Stock                                      | Themed                                   |
| --------------------------- | ------------------------------------------ | ---------------------------------------- |
| Bootloader logo             | blue screen, yellow Motorola batwing       | dark navy, RJ logo                       |
| Bootloader warning screens  | orange/yellow/red "bootloader is unlocked" | the same RJ screen - no warning text     |
| Boot animation              | Motorola video + colorful loop             | RJ logo fade-in + breathing loop         |
| "Phone is starting…"        | framework string                           | "R♥J is starting…"                       |
| Unlocked-bootloader warning | drawn by the bootloader itself             | **cannot be removed safely** (see below) |

## The scripts

| Script                               | Role                                                                                                                            |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------- |
| `scripts/setup/custom-boot.sh`       | the entry point: builds the images, patches the partitions/APKs, installs the Magisk module, keeps the stock backups            |
| `scripts/tools/moto_logo.py`         | decodes/encodes the Motorola `MotoLogo` container and its `MotoRun` RLE images: `list`, `extract`, `patch`, `verify`, `recolor` |
| `scripts/tools/patch_arsc_string.py` | patches one string inside an APK's `resources.arsc` in place: `show`, `patch` - every other byte of the APK stays identical     |
| `scripts/ops/wait-for-phone.sh`      | the reboot test: reboots and verifies every phone service comes back                                                            |

Everything is driven from the repo:

```bash
mise run boot-install     # theme everything (--all)
mise run boot-status      # what is currently applied
mise run boot-restore     # stock logo partition (active slot) + remove the Magisk module
```

or selectively:

```bash
./scripts/setup/custom-boot.sh --logo                 # logo partition only
./scripts/setup/custom-boot.sh --logo --both-slots    # also the inactive slot
./scripts/setup/custom-boot.sh --animation            # boot animation only
./scripts/setup/custom-boot.sh --framework            # the startup string only
```

A reboot is needed to see any of it. `mise run reboot-test` reboots and waits
for every service to come back (all checks green as of 2026-12-14).

## How each piece works

### Bootloader logo (`logo_a` / `logo_b`)

The logo partition holds a `MotoLogo` container: a 13-byte header
(`MotoLogo\0` + header end offset), a table of 32-byte entries (`name[24]`,
`offset u32`, `size u32`), an optional version block and `MotoRun` RLE images
(BGR pixels, runs of up to `0x7FFF`). `moto_logo.py` reads and writes it:

- `list` shows the 27 images (`logo_boot`, `orange1/2`, `yellow1/2`, `red1`,
  `redeio1`, `lock_cfm`, `unlock_cfm`, the small fastboot UI images, ...).
- `patch` replaces one image, in place when it fits, otherwise it appends it
  into free space and rewrites that entry's offset.
- `verify` decodes the image again and compares it with the RGB we meant to
  write - that is the safety net before `dd`.

What `custom-boot.sh` changes:

- `logo_boot` becomes a 1080x2300 RJ image (dark navy background, the
  `glance/assets/rj-logo.png` scaled to 800x240 and centered).
- `orange1`, `orange2`, `yellow1`, `yellow2`, `red1`, `redeio1` - every
  bootloader warning screen - become the same RJ image.
- `lock_cfm`/`unlock_cfm` keep their text: they are the fastboot
  lock/unlock confirmations, not warnings, and are only shown on purpose.
- Every other image is verified byte-for-byte identical to the stock one.

Both slots are themed (`--both-slots`): the bootloader briefly shows the
inactive slot's stock images too. Each slot has its own stock backup.

The partition is written with `dd` from root and read back for an `md5sum`
comparison. Before the first write the stock image is backed up twice: on the
phone (`/data/adb/rj-boot/logo<slot>.stock.bin`) and on this machine
(`.build/boot-backup/`, gitignored).

`--restore` restores the **active** slot and removes the module. For the
inactive slot:

```bash
adb shell su -c 'dd if=/data/adb/rj-boot/logo_a.stock.bin of=/dev/block/by-name/logo_a bs=1M conv=fsync'
```

### Boot animation (Magisk module)

`/product/media/bootanimation.zip` holds two H.264 videos (1080x2300, 24 fps),
`sol.png` and `videodesc.txt`. `build_animation` regenerates:

- `01_moto.mp4` - one shot, the RJ logo fades in from the background color
  (1.5 s fade, 3 s total).
- `02_loop.mp4` - a 1.58 s loop with short fades, the "breathing" logo.
- `sol.png` - a solid background of our own. The stock one is the **blue
  Motorola screen**, and the player shows it as a pre-roll/fallback: keeping
  it produced a 1 s blue flash between two RJ screens. This was found by
  comparing average colors (`#448fd7` vs the stock boot logo `#3f8dda`).
- `videodesc.txt` - `1 0` / `0 1`: play the first video once, loop the second.

Entries are stored uncompressed (`zip -0`): the player reads the videos
straight from the zip. The zip is installed in the `rj-romantic` Magisk
module, which overlays the stock file at boot.

### "Phone is starting…" -> "R♥J is starting…"

That text is `android:string/android_start_title` (`0x01040112`) in
`/system/framework/framework-res.apk`. The overlay route is blocked on this
build: overlays signed with anything but Motorola's platform key are rejected
and the framework defines no `<overlayable>`.

`patch_arsc_string.py` patches the string inside `resources.arsc` instead. The
global string pool stores UTF-8 strings as
`[utf16 length][utf8 length][bytes][NUL]`; a replacement that is **not longer
than the original** is NUL-padded, so every offset in the pool and every other
byte of the APK stays identical - only the string bytes and the zip entry CRC
change. That length limit is real: the slot holds 20 bytes, so
`"R♥J homelab is starting..."` (28 bytes) does not fit, `"R♥J is starting…"`
(exactly 20) does.

Checks done before shipping: the patched 51,757,444-byte APK still parses with
`aapt2 dump resources` and shows the new string; the phone boots with it.

Two details for whoever repeats this:

- Only the default (`()`) string is patched. The phone's locale is `en-US`; a
  Portuguese locale would still show the stock `pt` translation.
- Once the module is active, `/system/framework/framework-res.apk` **is** the
  patched overlay. A new patch must therefore be made against the module's
  copy (`/data/adb/modules/rj-romantic/system/framework/framework-res.apk`),
  not the "stock" path - the tool will not find the original string anymore.

## The unlocked-bootloader warning

The warning ("bootloader is unlocked... press power button to stop") is
**drawn by the bootloader itself**, not read from the logo partition: after
replacing every warning image on both slots it still appears. The only ways to
remove it are patching `aboot` (a bad write bricks the phone - never on the
always-on homelab server) or re-locking the bootloader (loses root, Magisk and
the whole homelab). It stays.

## The Magisk module

`/data/adb/modules/rj-romantic`:

```
module.prop
system/product/media/bootanimation.zip
system/framework/framework-res.apk     # only after --framework
```

`install_module` merges instead of replacing, so running `--animation` after
`--framework` never drops the framework APK (or the reverse). The module is
enabled on the next boot.

**If it bootloops**: hold volume-down while booting for Magisk's core-only
mode, then remove `/data/adb/modules/rj-romantic` and reboot. The logo
partition is independent of the module - `--restore` handles it.

## Does a Magisk update break it?

No. Modules live in `/data/adb/modules` and survive Magisk app/core updates.
The logo partition is not touched by Magisk at all.

What _would_ undo it:

- uninstalling Magisk (modules are removed; the logo partition stays themed)
- a system update/OTA (rewrites the system partition, and often the logo
  partition of the inactive slot)
- a factory reset (`/data` gone: module and backups gone together)

Re-running `boot-install` after any of those re-applies the theme.
