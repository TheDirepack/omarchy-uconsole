# Arch Linux ARM for the ClockworkPi uConsole (CM4 and CM5)

Build and configure Arch Linux ARM images for the ClockworkPi uConsole with a
Raspberry Pi Compute Module 4 or 5 (CM5 hardware-unverified). This fork replaces the upstream Omarchy/Hyprland
desktop with a host-first ARM64 image builder producing three disk image profiles for each module,
alongside HackerGadgets AIO V2 hardware integration, a CM4-tuned SDR toolkit,
Valve's optional SteamOS aarch64 preview repositories, and a lean optional
security toolkit.

- **Fork:** [`TheDirepack/arch-uconsole`](https://github.com/TheDirepack/arch-uconsole)
- **Upstream origin:** [`laird/omarchy-uconsole`](https://github.com/laird/omarchy-uconsole), building on the original guide by [`DreadpiratePickles/omarchy-uconsole`](https://github.com/DreadpiratePickles/omarchy-uconsole)

The previous CM4 hardware baseline was tested on a ClockworkPi uConsole with a CM4 Rev 1.1 (4 GB), an AIO V2 expansion board, and kernel `7.1.4-uconsole-cm4+`. This is not on-device validation of the new release images.

---

## Hardware requirements

- **Compute Module:** Raspberry Pi CM4 or CM5. Use the matching image; CM5 is experimental. The microSD instructions below target Lite modules without onboard eMMC. eMMC modules need an appropriate USB boot/`rpiboot` flashing procedure.
- **Storage:** `>= 32 GB` microSD card for the 28 GiB prebuilt images (or
  `>= 16 GB` for a manual install from the base `wdkdot/uconsole-arch` image).
- **Build host (if building images locally):** Linux x86_64/ARM64 host with QEMU
  and at least 60 GB of free disk space for all three profiles.

---

## Image profiles

| Profile | Output archive | Session & highlights |
| --- | --- | --- |
| `core` | `uconsole-<module>-core.img.zst` | Console login; Arch Linux ARM base, matching uConsole kernel/firmware/overlay, shared apps, Mepo, full SDR toolkit, AIO V2 + `chrony`/`gpsd`, SteamOS aarch64 repos |
| `plasma-bigscreen` | `uconsole-<module>-plasma-bigscreen.img.zst` | Core + KDE Plasma Bigscreen (`plasma-meta`, `kde-applications-meta`, Haruna), CUPS, Plasma Login Manager, auto DSI-1 panel rotation |
| `niri-dux` | `uconsole-<module>-niri-dux.img.zst` | Core + Niri + Dux Shell/Greeter/Companions (`dsearch`, `dcal`, `dfiles`, `dgop`), Firefox, Thunar, Foot, Fuzzel, CUPS, systemd-wired `gnome-keyring` |

See [CM4/CM5 core and desktop images](docs/desktop-images.md) for full package,
service, keybinding, and host-builder details.

---

**Release images: hardware-unverified for CM4 and CM5.** Releases include all three profiles for both modules. Choose the `uconsole-cm4-*` or `uconsole-cm5-*` image matching your hardware. CM4 is the previously hardware-tested platform; CM5 remains experimental. Automated build checks do not establish physical compatibility of a newly built image.

## Quick start (CM4 and CM5)

1. **Download** your module and profile from [Releases](https://github.com/TheDirepack/arch-uconsole/releases), including its checksum and all numbered parts if split. Follow [split-image reconstruction](docs/desktop-images.md#automated-releases) before flashing. Alternatively build locally:

   ```bash
   UCONSOLE_MODULE=cm4 ./scripts/build-desktop-images.sh niri-dux
   # For experimental CM5, use UCONSOLE_MODULE=cm5.
   ```

2. **Verify and flash** to a `>= 32 GB` microSD card. The Linux example below uses CM4/Niri; change the image name to match your hardware and profile. Identify the entire removable card with `lsblk`, unmount its partitions, and replace `/dev/sdX` only after confirming the correct device. **Flashing erases the selected device.** Run from the directory containing the verified complete archive and checksum.

   ```bash
   set -o pipefail
   sha256sum -c uconsole-cm4-niri-dux.img.zst.sha256 &&
   zstd -t uconsole-cm4-niri-dux.img.zst &&
   zstd -dc uconsole-cm4-niri-dux.img.zst | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
   ```

3. **First boot:** the matching uConsole kernel, firmware, display overlay,
   `zram`, `keyd` (`Left Alt` -> `Super`), AIO V2 overlays and services,
   `chrony` + `gpsd`, and supplemental package repositories are already configured.
   - Choose your language, regional formats, timezone, hostname, username,
     and password in the first-boot setup. The new account inherits the
     stock shell, sudo and hardware permissions, and image desktop defaults.
   - Connect to Wi-Fi during setup or later. Repository databases and keyrings
     refresh automatically after the first connection. There are no default
     login credentials; root is locked and SSH is disabled by default.

Full instructions, card expansion, and Niri keybindings are in [First boot](docs/desktop-images.md#first-boot). For hardware problems run `aio-doctor` and include the profile, compute module and image build commit when reporting an issue. Do not publish unreviewed logs containing private information.

---

## Manual installation

If you prefer installing step by step onto the stock
[`wdkdot/uconsole-arch`](https://github.com/wdkdot/uconsole-arch) base image
instead of using the fork's image builder, follow the
[Manual installation guide](docs/manual-install.md). It walks through adding the
missing VideoCore boot firmware (`start4.elf`), working around Pacman 7's
Landlock sandbox requirement, fixing the clock and mirrors, and updating
`/boot/config.txt` for the renamed `clockworkpi-uconsole-cm4` overlay.

---

## Documentation

| Guide | Topic |
| --- | --- |
| [CM4/CM5 core and desktop images](docs/desktop-images.md) | Image profiles, preinstalled apps/services, first boot, Niri keybindings, and local QEMU/host-staged build guide |
| [Manual installation](docs/manual-install.md) | Step-by-step setup on top of stock `wdkdot/uconsole-arch` |
| [AIO V2 expansion board](docs/aio-v2.md) | Hardware status, GPIO rails, boot overlays, `aiov2_ctl`, RTC, and `gpsd`/`chrony` time sync |
| [SDR toolkit](docs/sdr-toolkit.md) | Preinstalled radio/GPS tools, SoapySDR backends, and AIO V2 rail launchers |
| [AIO V2 and ARM SDR fixes](docs/aio-sdr-fixes.md) | RTC race, `systemd-networkd` vs NTP, non-root GPIO, BT/SCO audio, speaker amp, `LimeSuite` `SIGILL`, `SoapyRTLSDR`, `Viking`, `SDR++`, and repo PKGBUILDs |
| [SteamOS aarch64 repositories](docs/steamos-aarch64.md) | Enabling and using Valve's `steam-core` and `steam-extra` pacman repositories |
| [Security tooling](docs/security-tools.md) | Optional 56-package Arch ARM security toolkit (`scripts/install-sec-tools.sh`) |
| [Shell setup](docs/shell-setup.md) | Optional Zsh + Zinit + Powerlevel10k + `fzf-tab` + `zoxide` setup (`config/zshrc`) |
| [Desktop fixes](docs/desktop-fixes.md) | Deduplicating `gnome-keyring-daemon` via systemd D-Bus activation |
| [Extras on ARM](docs/extras.md) | Obsidian ARM64 Wayland setup, `lla`, `bat`, `keyd`, and unavailable aarch64 packages |

---

## Repository layout

- `config/` — `config.txt` reference, `keyd` config, `zshrc`, D-Bus keyring activation, AIO V2 udev/systemd/chrony/gpsd configs, SteamOS pacman configs, and static `config/image/` rootfs overlays.
- `scripts/` — `build-desktop-images.sh`, `fix-boot-firmware.sh`, `install-steamos-repos.sh`, `refresh-steamos-repos.sh`, `install-sec-tools.sh`, and package lists.
- `scripts/images/` — Host prefetch (`host-prefetch-packages`), ARM64 cross-compilation (`host-build-packages`), Python wheelhouse (`host-build-wheels`), QEMU guest init/provisioning, and profile package lists.
- `scripts/sdr/` — `aio-run` / `sdr-launch` wrappers, `aio-doctor`, `glycin-warmup.c`, and aarch64 `PKGBUILD` recipes under `scripts/sdr/pkgs/`.
- `docs/` — Hardware, image, SDR, and tooling documentation.

---

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for build validation, hardware testing and pull request guidance.

## Credits

- [`laird/omarchy-uconsole`](https://github.com/laird/omarchy-uconsole) — upstream repository
- [`DreadpiratePickles/omarchy-uconsole`](https://github.com/DreadpiratePickles/omarchy-uconsole) — original uConsole Arch guide
- [`wdkdot/uconsole-arch`](https://github.com/wdkdot/uconsole-arch) — base image and kernel packaging
- [`ak-rex/ClockworkPi-linux`](https://github.com/ak-rex/ClockworkPi-linux) — uConsole Linux kernel
- [`OuinOuin74/linux-clockwork-arch`](https://github.com/OuinOuin74/linux-clockwork-arch) — alternative kernel with Landlock enabled
- [`hackergadgets/aiov2_ctl`](https://github.com/hackergadgets/aiov2_ctl) — AIO V2 board control tool
- [CachyOS](https://github.com/CachyOS/New-Cli-Installer) and [Dux Labs (`duxlabs-dev`)](https://github.com/duxlabs-dev) — desktop package selections and Dux Shell/Greeter/Companions
- [PotatoMania](https://github.com/PotatoMania/uconsole-cm3-arch-image-builder) and [PeterCxy](https://typeblog.net/61092/arch-linux-arm-on-clockworkpi-uconsole-w-rpi-cm5-and-swaywm) — earlier Arch-on-uConsole work

## License

[MIT](LICENSE). Third-party packages, firmware and other upstream material retain their respective licenses.
