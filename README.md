# linux-c18 — mainline Linux for the DEXP C18 (Unisoc SC7731E)

This repo is a **fork/adaptation of [`denizkoekden/gtelwifi-mainline`]**
(mainline Linux 7.3.x for the Samsung Galaxy Tab E, **SC7730SE**) retargeted at
the **DEXP C18** (Unisoc **SC7731E**, board `sp7731e_1h10`). The two SoCs are the
same "sharkle/SC8830" family, so most of the reference bring-up applies.

> Current state: the pipeline builds the **first real C18 image**. The tree now
> carries `dts/sc7731e.dtsi` + `dts/sp7731e-1h10.dts`, a `pike2` machine
> descriptor and a Pike2 USB-PHY bring-up, and `mkimage.py` grew a `c18` mode
> that emits an **Android boot image header v2 with the DTB embedded** (the
> stock `dtb` partition is empty). First boot set: UART1 console + DWC2 USB
> gadget. eMMC, display, touch and WiFi come next.

## Build (no Linux/WSL needed — GitHub Actions)

The build runs the project's own Docker image on a GitHub runner. Locally you
only need to `git push`.

1. Put your SSH **public** key into `buildkit/ssh/authorized_keys`
   (it is baked into the rescue initramfs; login is key-only).
2. Create a GitHub repo and push this tree.
3. Actions → `build-mainline-image` → *Run workflow*.
4. Download the `c18-mainline-bootimg` artifact (`c18-mainline.img`).

The image is an **Android v2 boot image with the C18 DTB embedded** and contains
a rescue initramfs: status screen, USB network `10.55.0.1`, SSH, and a serial
shell over USB — the bring-up infra we need.

### Local build (if you ever get a Linux box)

```sh
docker/run.sh sh -c "git clone --depth 1 -b v7.3.1 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git /src/linux \
  && cd /src/linux && git -c user.name=build -c user.email=build@localhost am /work/patches/*.patch"
docker/run.sh env O=/src/kout /work/buildkit/build.sh /src/linux
```

## Flashing (Windows)

We have a full read-only backup of the C18 (`../backup/dump/`). Keep it.

- **Write only the `boot` partition** (`boot_a`, `mmcblk0p38`, 64 MiB). Do not
  touch the bootloader / GPT / `prodnv` / NV while iterating.
- The C18 bootloader is **unlocked** (`ro.boot.flash.locked=0`,
  `verifiedbootstate=orange`), so images are not signature-checked.
- From Windows: `fastboot flash boot <img>` (device in fastboot = `18D1:4EE0`),
  or `adb reboot autodloader` + `spd_dump` for raw partition writes.
- Backup-first reminder: `fastboot getvar`/`spd_dump` recipe in
  `../backup/FINDINGS_C18.md`.

## Layout

| Path | Content |
|---|---|
| `patches/` | kernel patches against Linux `v7.3.1` stable (`git am`) — from the reference |
| `buildkit/` | kernel config fragments, boot-image packer (`mkimage.py`), rescue initramfs, test progs |
| `docker/` | cross-build container (`arm-linux-gnueabihf`, dtc, cpio, …) |
| `.github/workflows/build.yml` | CI: build the boot image, upload artifact |

## Roadmap: SC7730 → SC7731E

1. **Smoke build** (done) → SC7730 image artifact, validates toolchain/CI.
2. **Add C18 board DT** (done, first cut): `dts/sp7731e-1h10.dts` +
   `dts/sc7731e.dtsi` (SoC: PSCI, GIC, SC8830 INTC, gate clocks, UART1, DWC2).
   Sources: `../backup/stock/sp7731e_1h10.dts` (real device DT),
   `../backup/wcn/src/arch/arm/boot/dts/pike2.dtsi` (vendor SC7731E).
3. **Adapt config** (in progress): `buildkit/gtelwifi.config` + `CONFIG_ARM_PSCI`;
   C18 has **SC2720 PMIC** (reference: SC2723). eMMC `sdhci-sc7730`, dwc2 USB,
   PWM backlight, DISPC, i2c still to be enabled for the C18.
4. **Bring-up order**: UART console → PMIC/clock → eMMC + initramfs →
   USB gadget (net/ssh) → **touch (FT5436 / GSLx680, i2c‑2)** → display (DISPC)
   → audio/GPU(lima)/sensors.
5. **WiFi is the special case**: the C18 uses an **integrated Unisoc Marlin2
   (SC2332) WCN over SIPC/SPIPE**, not the BCM43430A1 of the reference. See
   `../backup/WCN_PORT_NOTES.md`. The reference's `0107 ... modem-core CP-loader
   and SIPC` patch is the starting point.

## Differences from the reference (important)

| | gtelwifi (SC7730SE) | DEXP C18 (SC7731E) |
|---|---|---|
| Board | `sc7730-samsung-gtelwifi` | `sp7731e-1h10` |
| `sprd,sc-id` | `8830 REV 0x20000` | `sp7731e 1h10 1000` |
| PMIC | SC2723 | **SC2720** (same `sc27xx` family) |
| WiFi/BT | Broadcom BCM43430A1 (SDIO) | **Unisoc Marlin2** (integrated, SIPC) |
| Touch | zinitix | **FocalTech FT5436 / GSLx680** (i2c‑2) |
| Boot img | KERNEL partition (16 MiB) | `boot_a` (64 MiB), separate `dtbo` |
| RAM | 1.5 GB | **2 GB** |
| Display | DSI panel | DSI 3-lane **1024×600**, panel `lcd6202` |

## License

GPL-2.0-only (see `LICENSE`), inheriting the reference. Kernel patches carry
their own `Assisted-by:` tags — check any upstream project's AI policy before
submitting.

[`denizkoekden/gtelwifi-mainline`]: https://github.com/denizkoekden/gtelwifi-mainline
