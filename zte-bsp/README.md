# zte-bsp — DEXP C18 kernel from the ZTE Blade L9 SC7731E source

This directory builds a **real, source-based kernel for the DEXP C18** from the
ZTE Blade L9 (P731F21) tree, which is the same Unisoc SC7731E / `sp7731e_1h10`
(Pike2) BSP family as the C18:

- `https://github.com/plushie-neko/android_kernel_zte_P731F21`
- pinned commit `67223c83c48802daa3e3f39770b69b0bc1d98cf6` (branch `main`)

## Kernel version (resolved)

The repository *description* says "4.14.193" (the OEM base, branch
`backup/4.14.193-shallow`, Makefile `SUBLEVEL = 193`). The `main` branch is
**Linux 4.14.336**: commit `78886aa5dd Merge 'deprecated/android-4.14-stable'
(Linux 4.14.336 EOL) into ZTE P731F21 OEM base`. Our build pins `main`, so the
built kernel release is `4.14.336…`. See `../C18_ZTE_KERNEL_BUILD.md`.

## What is here

| Path | Purpose |
|---|---|
| `c18-zte.config` | full kernel config = stock C18 config + the deltas in `c18-zte.fragment` |
| `c18-zte.fragment` | the deltas, documented |
| `stock-c18-boot_a.dtb0` | the **stock C18 base DTB**, used byte-identical except for `/chosen/bootargs` |
| `rescue/init.sh` | C18 rescue `/init` (USB serial + RNDIS + Dropbear SSH + dmesg + markers + heartbeat) |
| `rescue/initramfs.list` | initramfs contents (placeholder-driven; dropbear/ssh optional) |
| `rescue/etc/*` | static `/etc` (passwd/group/shadow/profile) for the rescue shell |
| `mkrescue.py` | packs the rescue boot image (header v2 + LK dt_table + AVB footer), no external tools |
| `inspect_bootimg.py` | verifies size/header/dtb/avb/sha256 of a built image |
| `avbtool.py` | unsigned AVB hash footer (copied from the project's tools) |

## Hardware description policy

The kernel **code** comes from the ZTE tree; the **hardware description** stays
the C18's. The stock C18 base DTB is embedded unchanged apart from the
length-preserving `/chosen/bootargs` edit (`loglevel=1` → `loglevel=7`, add
`printk.time=1`). The **dtbo partition is not touched** — the bootloader still
merges the stock C18 overlay, so GPIO/regulator/panel/touch stay as shipped.

## Build

The reproducible build runs in GitHub Actions:
`.github/workflows/build-c18-zte.yml` (adds ARM cross binutils + AOSP clang
r383902b, fetches the pinned ZTE commit, applies `c18-zte.config`, builds
`Image`/`zImage`/modules, packs the rescue image, uploads artifacts).
Local Windows has no Linux toolchain, so CI is the supported path.
