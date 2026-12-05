# uConsole CM4 and CM5 core and desktop images

All three profiles target the ClockworkPi uConsole with a Raspberry Pi Compute
Module 4 or 5 (CM5 hardware-unverified). **Core** builds an Arch Linux ARM system
with the matching uConsole kernel, boot firmware, shared applications, Mepo,
the full SDR toolkit, AIO V2 support,
and SteamOS aarch64 preview repositories. **Plasma Bigscreen** and
**Niri + Dux** are built on top of snapshots of Core.

---

## Profiles

| Profile | Output archive | Session | Display manager & locker |
| --- | --- | --- | --- |
| `core` | `uconsole-<module>-core.img.zst` | Console (`multi-user.target`) | Console login |
| `plasma-bigscreen` | `uconsole-<module>-plasma-bigscreen.img.zst` | KDE Plasma Bigscreen (`plasma-meta`, `kde-applications-meta`, Haruna) | Plasma Login Manager (`plasmalogin`) & Plasma Screen Locker |
| `niri-dux` | `uconsole-<module>-niri-dux.img.zst` | Niri + Dux Shell, Firefox, Thunar, Foot, Fuzzel, File Roller, Mousepad, Zathura, mpv | `greetd` + Dux Greeter (`dms-greeter`) & Dux lock screen |

Each image records its profile in `/etc/uconsole-image-profile` and its full
installed package manifest in `/etc/uconsole-image-packages.txt`.

---

## What is included

### Base & Core

- **Base system & kernel:** `wdkdot/uconsole-arch` rootfs upgraded with
  `linux-uconsole-<module>-git`, matching boot firmware and
  `clockworkpi-uconsole-<module>` overlay, `zram-generator` (`zstd`, `zram-size = ram`), `keyd` (`Left Alt`
  mapped to `Super`), `NetworkManager`, `bluez`, `wireplumber` + `pipewire`, and
  `power-profiles-daemon`.
- **Shared apps:** Package selections follow the
  [CachyOS installer profiles](https://github.com/CachyOS/New-Cli-Installer/blob/master/net-profiles.toml)
  for ARM64-available defaults, including Firefox, Alacritty, Meld, Fastfetch,
  Fish, Zsh, development tools, media codecs, fonts, and networking utilities.
  GNU coreutils supplies `ls`, `bind` supplies `dig`/`nslookup`, `iptables`
  supplies the nftables backend, `rate-mirrors` is included, and the Raspberry
  Pi `wpa_supplicant` build handles Wi-Fi. CachyOS branding, repositories,
  settings, PC hardware tools, `paru`, `octopi`, `hwinfo`, and `char-white` are
  excluded.
- **Mepo:** Built from upstream ARM64-compatible source (`1.3.4`) with `gpsd`
  set as primary location source (waiting for a 2D/3D `TPV` fix, falling back
  to GeoClue), plus a **Mepo (AIO V2 GPS)** launcher that powers the GPS rail
  with `aio-run`.
- **SDR toolkit & AIO V2:** Complete [SDR toolkit](sdr-toolkit.md) (`gqrx`,
  `sdrpp`, `gnuradio-companion`, `sigdigger`, `urh`, `inspectrum`, `rtl_433`,
  `multimon-ng`, `dump1090_rs`, `direwolf`, `gpredict`, `chirp`, `satdump`,
  `meshtastic`/`meshtasticd`, `pygpsclient`, `viking`, `gpsd`/`gpsbabel`,
  SoapySDR backends), `aiov2_ctl`, `aio-run`/`sdr-launch`, AIO V2 desktop
  launchers, and `chrony` + `gpsd` time sync.
- **SteamOS aarch64 repos:** `steam-core` and `steam-extra` configured and
  refreshed daily via `steamos-repos.timer` (see
  [SteamOS aarch64 repositories](steamos-aarch64.md)).

### KDE Plasma Bigscreen (`plasma-bigscreen`)

- Installs `plasma-meta`, `kde-applications-meta` (Dolphin, Konsole, Kate,
  Okular, Ark, Spectacle, etc.), Haruna, `breeze-plymouth`, `plymouth-kcm`,
  `fwupd`, `cups` + `cups-browsed`, `kwayland-integration`, `phonon-qt6-vlc`,
  `tesseract-data-eng`, and `xsettingsd`.
- Configures `plasmalogin` with `plasma-bigscreen-wayland.desktop`
  preselected, plus `/etc/xdg/autostart/uconsole-rotate-panel.desktop` to rotate
  `DSI-1` right via `kscreen-doctor`.

### Niri + Dux (`niri-dux`)

- Follows portable theme and desktop dependencies from the
  [CachyOS Niri profile](https://github.com/CachyOS/Cachyos-pkgbuilds/blob/master/cachyos-niri-noctalia/PKGBUILD)
  using Niri + Dux Shell (`dux-shell`) and Dux Greeter (`dms-greeter`), without
  GNOME Shell, GNOME Control Center, or `xdg-desktop-portal-gnome`.
- Includes XWayland (`xorg-xwayland`, `xwayland-satellite`),
  `xdg-desktop-portal-gtk`, `gnome-keyring` (wired through systemd via
  [`config/keyring/org.freedesktop.secrets.service`](../config/keyring/org.freedesktop.secrets.service)
  so D-Bus does not spawn a duplicate daemon), Matugen theming, `cava`, `cups` +
  `cups-browsed`, and `ddcutil` for external monitors.
- Installs checksum-pinned ARM64 releases for Dux companions (`dsearch`,
  `dcal`, `dfiles`, `dgop`). `dsearch` starts with the graphical session to
  index the new user's home; calendar sync requires configuring an account in Dux
  Calendar.
- Configures `greetd` + `dms-greeter` with `DSI-1` rotated `270` degrees.

### Preconfigured system services

- **Enabled across Core and Desktop images:** `NetworkManager.service`,
  `keyd.service`, `chronyd.service`, `gpsd.socket`, `gpsd.service`,
  `aio-rtc-fix.service`, `bt-set-address.service`, `bluetooth.service`,
  `power-profiles-daemon.service`, `steamos-repos.timer`, and global user
  `aio-reap.timer`.
- **Enabled on Desktop images:** `cups.socket` (both), `plasmalogin.service`
  (`plasma-bigscreen`), `greetd.service` + user `dsearch.service` +
  `niri.service.wants/dms.service` (`niri-dux`).
- **Disabled by default:** `sshd.service`, `systemd-networkd*` (avoiding the
  NTP offline-state bug), and `systemd-timesyncd.service` (replaced by
  `chronyd`).

---

## First boot

All three images already include the VideoCore boot firmware, the CM4 kernel
and `zstd` initramfs, the `clockworkpi-uconsole-cm4` display overlay, and the
AIO V2 overlays (`dtparam=i2c_arm=on`, `i2c-rtc,pcf85063a`, `spi1-1cs`, and
speaker amplifier `gpio=11=op,dh`). The root filesystem fills the 28 GiB image.

1. **Verify and flash** to a `>= 32 GB` microSD card (flashing overwrites the
   selected card; on macOS use `/dev/rdiskN` and `bs=4m`):

   ```bash
   sha256sum -c uconsole-cm4-<profile>.img.zst.sha256
   zstd -dc uconsole-cm4-<profile>.img.zst | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
   ```

2. *(Optional, 64 GB+ cards)* If you want the remaining card space for offline
   maps or package caches,
   [expand the root partition and filesystem](manual-install.md#step-4-expand-the-filesystem)
   after first boot.

3. **Complete first-boot setup:** All three images show the native systemd
   language/region, timezone and hostname prompts, then ask for your chosen
   username, password and optional Wi-Fi connection. No keyboard-layout
   selection, default username or password. The new account inherits the
   original shell, groups, sudo/hardware permissions and desktop defaults.
   See [first-boot setup](first-boot-setup.md).

4. **Network, SSH, and time:**
   - If you skipped Wi-Fi setup, connect from the desktop or with
     `nmcli device wifi connect "SSID" --ask`.
   - The first connection automatically refreshes repository databases and
     keyrings. Use `sudo pacman -Syu` before installing additional packages.
   - SSH is disabled by default; enable it after account setup if
     needed with `sudo systemctl enable --now sshd`.
   - `chronyd` syncs time automatically over NTP when online and falls back to
     `gpsd` shared memory (`SHM 0`) when offline.
   - `steam-core` and `steam-extra` are pre-enabled for qualified installs such
     as `sudo pacman -S steam-extra/gamescope` (see
     [SteamOS aarch64 repositories](steamos-aarch64.md)).

---

## Niri + Dux keybindings

With `keyd` ([`config/keyd-default.conf`](../config/keyd-default.conf)), **Left
Alt acts as Super (`Mod`)** and **Right Alt stays Alt**. Bindings from
[`scripts/images/niri.kdl`](../scripts/images/niri.kdl):

| Binding | Action |
| --- | --- |
| `Super+Return` | Open Foot terminal |
| `Super+D` | Open Fuzzel application launcher |
| `Super+Space` | Toggle Dux launcher and file search |
| `Super+V` | Toggle clipboard history |
| `Super+H` | Show Niri's built-in shortcut help |
| `Super+B` | Open Firefox |
| `Super+E` | Open Thunar file manager |
| `Super+Alt+L` | Lock screen |
| `Super+Q` | Close focused window |
| `Super+Arrow keys` | Focus left/right column or up/down window |
| `Super+F` | Maximize column |
| `Super+Tab` | Toggle Niri overview |
| `Print` | Take screenshot |
| `Super+Shift+E` | Exit Niri session |
| Volume / Play / Prev / Next / Brightness keys | Adjust audio, MPRIS playback, and backlight (works on lock screen) |

---

## Shared desktop application shortcuts

Left Alt is mapped to Super/Meta by keyd; Right Alt remains available. Both desktop images provide these defaults (user-overridable):

| Shortcut | Niri + Dux | Plasma Bigscreen |
|---|---|---|
| Super+Return | Foot terminal | Konsole |
| Super+B | Firefox | Firefox |
| Super+E | Thunar | Dolphin |
| Super+Shift+R | SDR++ (AIO V2) | SDR++ (AIO V2) |
| Super+Shift+G | Gqrx (AIO V2) | Gqrx (AIO V2) |
| Super+Shift+M | Mepo (AIO V2 GPS) | Mepo (AIO V2 GPS) |
| Super+Shift+P | PyGPSClient | PyGPSClient |

Niri uses the existing desktop files with `gio launch`; Plasma registers the same radio/GPS launchers through their native `X-KDE-Shortcuts` defaults and uses the existing KDE Dolphin shortcut, preserves Konsole's Ctrl+Alt+T while adding Super+Return, and registers Firefox through KDE's native global-accelerator desktop-file directory. User settings remain overridable; new accounts inherit the shortcut template in `/etc/skel`. Existing AIO launch wrappers acquire the required rail and release it when the app exits. Close the focused app with Super+Q (Niri) or Right Alt+F4 (Plasma). PyGPSClient retains its normal external-device behavior; do not force a GPS rail for it. No raw GPIO off shortcut: it could cut power to another active app. See #6 for physical qualification of shared rail ownership and cleanup. Niri's native Super+H overlay and Plasma's System Settings > Shortcuts provide customization/discovery.

---

## Build locally

Run [`scripts/build-desktop-images.sh`](../scripts/build-desktop-images.sh) on
a Linux host:

```bash
./scripts/build-desktop-images.sh [OPTIONS] [core|plasma-bigscreen|niri-dux ...]
```

For an experimental CM5 build, set `UCONSOLE_MODULE=cm5` (default `cm4`). The upstream base image, kernel, boot configuration, checkpoints and output names are selected explicitly; CM5 images are not yet hardware-qualified. Use separate build directories for independent repository snapshots. When no profile is given, it builds all three (`core`, `plasma-bigscreen`,
`niri-dux`). Allow at least **60 GB** of free space for all three profiles.
Built images and `.sha256` files go to `images/`, while logs, downloads, and
reusable checkpoints (`cm4-common.img`, `cm4-core.img`) live in `.image-build/`.

### Host prerequisites

- **Required host tools:** `qemu-system-aarch64`, `curl`, `cpio`, `dosfstools`,
  `e2fsprogs`, `mtools`, `zstd`, `util-linux`, `libarchive` (`bsdtar`),
  `python3` (with `pip` for the host wheelhouse), and `systemctl` (for
  host-staged enablement symlinks).
- **Optional host ARM64 compilation:** native GCC/binutils on ARM64 or
  target-prefixed cross-GCC/binutils (`aarch64-linux-gnu-gcc`,
  `aarch64-linux-gnu-g++`, `aarch64-linux-gnu-ar`, `aarch64-linux-gnu-ranlib`)
  and `qemu-aarch64` on x86_64. Both hosts require `cmake`, `make`,
  `pkg-config`, `fakeroot`, `python3`, GNU gettext and Perl XML::Parser
  (e.g. Ubuntu packages `gettext` and `libxml-parser-perl`). With these on `PATH` (unless `UCONSOLE_SKIP_HOST_CROSS` is set), `host-build-packages`
  cross-compiles or repackages `yaml-cpp08-compat`, `meshtasticd-bin`,
  `libglycin-warmup.so`, `direwolf`, `gpredict`, `sdrpp-git`, and `mepo`
  natively on the host instead of inside QEMU.

### Automated releases

Each release includes six images (Core, Plasma Bigscreen and Niri + Dux for CM4 and CM5). CM5 is explicitly hardware-unverified in release notes and asset labels. Filenames and checksums retain the module name, including split downloads. Publication requires all six image builds to pass.

The [release workflow](../.github/workflows/build-release.yml) runs on
`ubuntu-26.04-arm` exclusively. Local Linux hosts retain support for both
ARM64 (native GCC/binutils) and x86_64 (ARM64 cross-GCC/binutils).
Both use the Arch Linux ARM sysroot, not Ubuntu target libraries.
Pull requests changing build inputs run the image pipeline without publishing.
Manual dispatch on a branch also builds artifacts without publishing;
publication requires a `v*` tag reachable from main.

Jobs and their artifact dependencies:

1. **Packages:** snapshot pacman databases, build the custom ARM64 packages,
   Mepo, the glycin helper and Python wheels; archive and checksum the bundle.
   CI reuses a verified cached bundle only for identical recipe, toolchain and
   repository snapshot inputs. A bounded 1 GiB compiler cache helps when
   the snapshot changes. No cross-run raw image caching.
2. **Core:** verify the bundle and database snapshot, assemble one Core
   image and upload the compressed image/checksum.
3. **Desktops (parallel matrix):** verify and sparsely decompress the same
   Core artifact and input key; independently install the Plasma or Niri profile using
   the same database snapshot. Ordinary repository packages are downloaded
   on demand for the relevant stage; missing snapshot packages fail rather
   than silently switching to a newer ABI.
4. **Release:** download each verified profile in turn, create a draft
   release, upload all assets, then publish. Existing releases are never
   overwritten. Failed uploads leave a draft for inspection.

The CI jobs use disposable build directories: base, common and Core raw
checkpoints are consumed instead of copied, downloaded package archives
are pruned after staging, and raw images are removed after compression.
Local Base/Core checkpoints carry input keys. Core is tied to the cached
repository snapshot; a reused Core freezes that snapshot for desktop builds.
Missing or stale keys rebuild automatically unless explicit --reuse-core
requests reuse of a stale existing image, which fails with a rebuild hint.
--rebuild-base also rebuilds Core. Failed work images are isolated in the
temporary workspace rather than replacing completed checkpoints.
Actual standard-runner disk usage still needs to be measured; the affected phase must be optimized further if it exhausts available disk. Native
ARM64 builds use the existing isolated QEMU provisioning path, choosing
KVM when accessible and otherwise TCG. No nested virtualization is assumed.
Guest success is recorded on the temporary staging filesystem after the target
root and boot filesystems are unmounted; the host checks the record and staging
filesystem rather than trusting a serial-console line alone.

GitHub limits individual release assets to less than 2 GiB. Larger compressed
images are split into numbered parts (at most 1,900 MiB each), with per-part
and original-image checksums. Download all assets for your chosen profile.
For example, to reconstruct a split Niri image:

```sh
sha256sum -c uconsole-cm4-niri-dux.img.zst.parts.sha256
cat uconsole-cm4-niri-dux.img.zst.part-* > uconsole-cm4-niri-dux.img.zst
sha256sum -c uconsole-cm4-niri-dux.img.zst.sha256
zstd -t uconsole-cm4-niri-dux.img.zst
```

For an unsplit image, skip the first two commands. Follow the usual flashing
instructions after validation. These are flashable ARM disk images, not ISOs.

### How the host-first pipeline works

1. **Package prefetch (`host-prefetch-packages`):** syncs Arch Linux ARM
   databases and downloads profile `.pkg.tar.*` archives on the host into a
   read-only ext4 staging disk (`uconsole-stage`), avoiding VM downloads and
   `.image-build/cache.img`.
2. **Host cross-builds & wheelhouse (`host-build-packages`,
   `host-build-wheels`):** builds ARM64 SDR/Mepo binaries and Python wheels
   (`meshtastic`, `PyGPSClient`, `yattag`, `chirp`) on the host so the VM
   installs `/opt/uconsole-sdr/python` offline.
3. **Rootfs & boot staging:** downloads/verifies SatDump, Dux companions,
   SteamOS databases, and `aiov2_ctl`, patches boot firmware and `config.txt`,
   copies `config/image/` overlays, and creates systemd symlinks on the host.
4. **Minimal offline VM (`qemu-system-aarch64`):** boots Alpine's ARM64 virt
   kernel with multi-threaded TCG (`-accel tcg,thread=multi,tb-size=512`),
   adaptive vCPUs (`min(host_cpus, 4)`), and RAM (`clamp(host_mem / 4, 2048, 4096)` MiB)
   to run offline `pacman`, `mkinitcpio`, and final session configuration.
5. **Checkpoints & pipelined output:** reuses `.image-build/cm4-common.img` and
   `.image-build/cm4-core.img` when inputs match, and writes `.img.zst` +
   `.img.zst.sha256` in a single `zstd | tee | sha256sum` pass.

### CLI options

| Option | Effect |
| --- | --- |
| `--host-only`, `--stage-only` | Run host staging (`prepare_host_stage` + `e2fsck -fn`) only; do not boot QEMU or write `images/` |
| `--dry-run` | Print resolved profiles, checkpoint hit/miss plan, adaptive VM sizing, parallel mode, and compression mode without locking or downloading |
| `--parallel` | Build `plasma-bigscreen` and `niri-dux` concurrently once `cm4-core.img` is ready (requires host prefetch active) |
| `--reuse-core` | Reuse a matching Core checkpoint; reject an existing checkpoint with stale/missing input key or changed snapshot |
| `--rebuild-base` | Force rebuilding `.image-build/cm4-common.img` |
| `--rebuild-core` | Force rebuilding `.image-build/cm4-core.img` |
| `--fast-compress` | Pass `-1` to `zstd` for faster compression |
| `--no-compress` | Write only raw `.img` files in `images/` (skip `.img.zst` and `.sha256`) |
| `--no-raw` | Write only `.img.zst` and `.sha256` in `images/` (skip raw `.img`) |
| `-h`, `--help` | Show CLI usage and environment overrides |

### Environment overrides

| Variable | Default / behavior |
| --- | --- |
| `UCONSOLE_BUILD_DIR` | Intermediate/checkpoint directory (default: `.image-build`) |
| `UCONSOLE_IMAGE_DIR` | Output image directory (default: `images`) |
| `UCONSOLE_IMAGE_SIZE` | Target disk image size (default: `28G`) |
| `UCONSOLE_MODULE` | `cm4` (default) or experimental `cm5`; module-specific checkpoints and outputs |
| `UCONSOLE_VM_CPUS` | Override adaptive QEMU vCPU count (`min(host_cpus, 4)`) |
| `UCONSOLE_VM_MEMORY` | Override adaptive QEMU RAM in MiB (`clamp(host_mem / 4, 2048, 4096)`) |
| `UCONSOLE_VM_TIMEOUT` | QEMU guest timeout (default: `240m`) |
| `UCONSOLE_ZSTD_THREADS` | `zstd` compression threads (default: `4`) |
| `UCONSOLE_SKIP_HOST_PREFETCH` | Non-empty skips host pacman prefetch and falls back to VM downloads with `cache.img` |
| `UCONSOLE_SKIP_HOST_WHEELS` | Non-empty skips host wheelhouse and stages raw `chirp-src` for VM `pip` |
| `UCONSOLE_SKIP_HOST_CROSS` | Non-empty skips host ARM64 compilation |
| `UCONSOLE_PREBUILT_DIR` | Prebuilt custom packages and wheel-stage bundle used instead of building them for Core |
| `UCONSOLE_FROZEN_SYNC` | Require existing repository databases; never refresh them during a build |
| `UCONSOLE_DISPOSABLE_BUILD` | Consume checkpoints and prune package caches (one profile, disposable workspace only) |
| `UCONSOLE_VM_ACCEL` | auto, tcg or kvm; auto selects accessible KVM on ARM64, otherwise TCG |

Every PR that triggers image CI qualifies both CM4 and experimental CM5 using the same package bundle and independent Core/desktop image jobs. Documentation-only PRs do not trigger image builds. Release tags build and publish all three profiles for both modules; a manual workflow dispatch can select either module without publishing. Artifact and download filenames include the module. Release notes and individual CM5 asset labels explicitly say **hardware-unverified**. Successful image provisioning does not establish CM5 hardware compatibility.

### Python wheel dependency updates

The Python 3.14 ARM64 wheel set is version-locked in `scripts/images/python-wheels-py3.14.txt`, initialized from the successful clean build in Actions run 47429161003. The host verifies the resolved wheel names and versions before dropping packages provided by ALARM, and verifies exact staged manifest membership and SHA256 checksums. Guest provisioning verifies the manifest and runs `pip check` against the installed environment. The explicit guest-side fallback uses the same pinned requirements. A change of lock invalidates the Core checkpoint and CI wheel/package bundle. A new Python minor version requires a new qualified lock. Update direct and transitive requirements together. This is a version lock, not a committed upstream artifact hash lock; source-hash locking and reproducible locally built wheel bytes remain follow-up work in #5.

The wheel build also emits the SHA256 of resolved upstream downloads (including the yattag source archive) and retained wheel outputs for review. Local yattag and CHIRP builds use fixed `SOURCE_DATE_EPOCH` and `PYTHONHASHSEED`; byte-identical clean builds must still be demonstrated before declaring them reproducible.
