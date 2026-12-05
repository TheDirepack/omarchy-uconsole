# AIO V2 and ARM SDR fixes

Runtime issues discovered on Arch Linux ARM (CM4) with the AIO V2 board and SDR
stack, and the fixes shipped in this repository.

> [!NOTE]
> All seven sections below are already applied automatically in the CM4 Core,
> Plasma Bigscreen, and Niri + Dux images built by this repository. Use the
> manual instructions below only when configuring a manual install.

---

## 1. Clock and time sync

Setting the RTC once ([Set the clock](aio-v2.md#set-the-clock)) is necessary,
but two separate issues can still leave the clock wrong at boot and break
HTTPS/pacman signatures.

### RTC probe race at boot

The `pcf85063` driver can probe before the chip responds:

```
rtc-pcf85063 1-0051: error -EREMOTEIO: RTC chip is not present
rtc-pcf85063 1-0051: probe with driver rtc-pcf85063 failed with error -121
```

When `/dev/rtc0` is missing, `i2cdetect -y 1` usually shows `0x51` responding a
few seconds later and manual binding works:

```bash
echo 1-0051 | sudo tee /sys/bus/i2c/drivers/rtc-pcf85063/bind
```

On an uninitialized chip, the first bind logs `POR issue detected, sending a SW
reset`, which is expected. [`config/aio-v2/aio-rtc-fix`](../config/aio-v2/aio-rtc-fix)
discovers the external PCF85063 RTC, retries binding and clock synchronization before `time-set.target`, and logs a diagnostic if unsuccessful. Missing AIO hardware does not block boot.

Its unit ([`config/aio-v2/aio-rtc-fix.service`](../config/aio-v2/aio-rtc-fix.service))
must keep `DefaultDependencies=no`; without it, an ordering cycle causes systemd
to drop time sync from the boot transaction.

```bash
sudo install -m755 config/aio-v2/aio-rtc-fix /usr/local/bin/
sudo install -m644 config/aio-v2/aio-rtc-fix.service /etc/systemd/system/
sudo systemctl enable aio-rtc-fix
```

### systemd-networkd blocking NTP

Stock `wdkdot/uconsole-arch` enables both `systemd-networkd` (for Ethernet) and
`NetworkManager` (Wi-Fi). Because `systemd-timesyncd` queries `systemd-networkd`
for online state and `networkd` does not manage `wlan0`, it reports
`ONLINE_STATE=offline` and never sends an NTP packet.

Disable `systemd-networkd` and its sockets (and on CM4 images, `chrony` replaces
`systemd-timesyncd` altogether):

```bash
sudo systemctl disable --now systemd-networkd.service systemd-networkd.socket \
  systemd-networkd-varlink.socket systemd-networkd-varlink-metrics.socket \
  systemd-networkd-resolve-hook.socket systemd-networkd-wait-online.service
sudo reboot
```

---

## 2. GPIO access without root

Without GPIO device permissions, `aiov2_ctl --status` cannot read pin state and
reports every rail as `OFF`. Create a `gpio` group and install
[`config/aio-v2/60-gpio.rules`](../config/aio-v2/60-gpio.rules):

```bash
sudo groupadd -r gpio
sudo usermod -aG gpio "$USER"
sudo install -m644 config/aio-v2/60-gpio.rules /etc/udev/rules.d/
sudo udevadm control --reload && sudo udevadm trigger
```

After logging back in, `aiov2_ctl` and [`aio-run`](../scripts/sdr/aio-run) work
without `sudo`.

---

## 3. Bluetooth address and headset (SCO) audio

The CM4 BCM4345 controller can boot with the placeholder address
`AA:AA:AA:AA:AA:AA` and route SCO call/headset audio to its PCM pins instead of
HCI (producing silent HFP audio). [`config/aio-v2/bt-set-address`](../config/aio-v2/bt-set-address)
derives a unique MAC from `wlan0` only when no real address is present, and
[`config/aio-v2/bt-sco-hci`](../config/aio-v2/bt-sco-hci) routes SCO over HCI.
Unblock Bluetooth first if `rfkill` reports a soft block.

```bash
sudo install -m755 config/aio-v2/bt-set-address config/aio-v2/bt-sco-hci /usr/local/bin/
sudo install -m644 config/aio-v2/bt-set-address.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now bt-set-address.service
```

---

## 4. Speaker amplifier and ALSA gain

The internal speaker amplifier is gated by **GPIO11**, which stock `config.txt`
leaves commented out. Audio enters PipeWire (`bcm2835` via `audremap` on
GPIO12/13) with no audible output until GPIO11 is raised (`GPIO10` is headphone
detect):

```bash
sudo pinctrl set 11 op dh                                                # enable now
sudo sed -i 's/^# gpio=11=op,dh$/gpio=11=op,dh/' /boot/config.txt       # enable at boot
```

Also raise the ALSA card 0 `PCM` control (which defaults near `-20 dB`) to
`0 dB`:

```bash
amixer -c 0 sset PCM 0dB && sudo alsactl store
```

---

## 5. Broken or tricky aarch64 packages

### LimeSuite SIGILL on Cortex-A72

Arch Linux ARM's `limesuite` package (`23.11.0-9`) contained `ldapr` (an
**ARMv8.3** instruction), while the CM4 Cortex-A72 is ARMv8.0. Because SoapySDR
loads all installed modules on device probe, Gqrx, SigDigger, GNU Radio,
`dump1090_rs`, and SDR++ all crashed with `SIGILL` even without a LimeSDR
attached.

Scan binaries for non-v8.0 `ldapr*` instructions (ignore `-moutline-atomics`
LSE helpers such as `cas`/`ldadd`/`swp` which runtime-dispatch):

```bash
for f in $(pacman -Qlq limesuite soapysdr gqrx sdrpp-git | grep -E '(/bin/|\.so)'); do
  [ -f "$f" ] && file -b "$f" | grep -q ELF &&
  n=$(objdump -d "$f" | grep -cwE 'ldapr|ldaprb|ldaprh|ldapur') && [ "$n" -gt 0 ] && echo "$f $n"
done
```

[`scripts/sdr/pkgs/limesuite/PKGBUILD`](../scripts/sdr/pkgs/limesuite/PKGBUILD)
rebuilds LimeSuite for `-march=armv8-a` with the GUI, Octave plugin, docs, and
LimeQuickTest disabled:

```bash
cd scripts/sdr/pkgs/limesuite && makepkg -si
LimeUtil --find
```

(In the image builder, [`scripts/images/build-sdr-packages`](../scripts/images/build-sdr-packages)
automatically inspects `/usr/lib/libLimeSuite.so` and rebuilds if `ldapr*`
instructions return in upstream ALARM.)

### SoapyRTLSDR SONAME mismatch

When ALARM's `soapyrtlsdr` links against an older `librtlsdr.so.2` while
`rtl-sdr` ships `librtlsdr.so.0`, SoapySDR silently fails to enumerate RTL-SDR
devices. Rebuild with [`scripts/sdr/pkgs/soapyrtlsdr/PKGBUILD`](../scripts/sdr/pkgs/soapyrtlsdr/PKGBUILD):

```bash
cd scripts/sdr/pkgs/soapyrtlsdr && makepkg -si
aiov2_ctl SDR on && SoapySDRUtil --find=driver=rtlsdr
```

### Viking startup deadlock with glycin

Viking 1.11 decodes a pixbuf inside `class_init`; with `gdk-pixbuf` 2.44+,
glycin's worker threads wait on GLib's type-init lock while the main thread holds
it, causing a hang before any window appears. [`scripts/sdr/glycin-warmup.c`](../scripts/sdr/glycin-warmup.c)
wraps `gtk_init*()` via `LD_PRELOAD` and decodes a 1x1 PNG immediately after
GTK initializes:

```bash
gcc -O2 -shared -fPIC -o libglycin-warmup.so scripts/sdr/glycin-warmup.c \
  $(pkg-config --cflags --libs gtk+-3.0) -ldl
sudo install -m755 libglycin-warmup.so /usr/local/lib/
printf '#!/bin/sh\nexec env LD_PRELOAD=/usr/local/lib/libglycin-warmup.so /usr/bin/viking "$@"\n' \
  | sudo install -m755 /dev/stdin /usr/local/bin/viking
```

### SDR++ PipeWire ALSA deadlock and CM4 defaults

SDR++'s upstream default `audio_sink` (RtAudio over ALSA) can deadlock at
startup on PipeWire's ALSA plugin (`snd_pcm_drain` on an unstarted stream).
Both [`scripts/sdr/pkgs/sdrpp-git/PKGBUILD`](../scripts/sdr/pkgs/sdrpp-git/PKGBUILD)
and `host-build-packages` patch `core.cpp` directly to default to
`new_portaudio_sink` and `fftSize = 8192`.

If you already have an existing `~/.config/sdrpp/`, apply CM4-friendly defaults
there too:

| File | Setting |
| --- | --- |
| `config.json` | `moduleInstances."Audio Sink".enabled = false`; enable `"New Audio Sink": {"enabled": true, "module": "new_portaudio_sink"}`; `streams.Radio.sink = "New Audio"` |
| `config.json` | `fftSize`: `65536` -> `8192`; `source = "RTL-SDR"`; disable unused source modules (~20) to speed up startup |
| `rtl_sdr_config.json` | `sampleRate`: `1024000`, fixed `gain` |
| `radio_config.json` | `selectedDemodId`: `1` (WFM), `WFM.deempMode`: `75us` in the Americas (`50us` in Europe) |

Launching a second instance of SDR++ blocks on `ConfigManager locked` and
fights over the dongle. Use [`sdr-launch`](../scripts/sdr/sdr-launch) (`--autostart`
optional) to enforce single-instance startup.

### Smaller fixes

| Symptom | Fix |
| --- | --- |
| PyGPSClient: `ImportError: libtk8.6.so` | `sudo pacman -S tk` |
| `modeslive` missing (`pyModeS` 3 removed it) | `pipx install "pyModeS<3"` |
| `direwolf` exits: *could not open direwolf.conf* | Provide a receive-only `direwolf.conf` with `ADEVICE stdin null` |
| `hamlibtcl` links missing `libtcl8.6.so` | Harmless unless using Hamlib from Tcl |

---

## 6. SDR package recipes in this repository

| App | Source | Notes |
| --- | --- | --- |
| `gqrx`, `gnuradio` + `gnuradio-osmosdr`, `urh`, `inspectrum`, `sigdigger`, `rtl_433`, `multimon-ng`, `dump1090_rs`, `hamlib`, `kismet`, `wireshark-qt`, `viking`, `gpsd` | ALARM repos | Install via `pacman` (then apply section 5 where needed) |
| `direwolf` | [`scripts/sdr/pkgs/direwolf`](../scripts/sdr/pkgs/direwolf/PKGBUILD) | Version `1.8.1`; includes systemd units and `icon-fix.patch` |
| `gpredict` | [`scripts/sdr/pkgs/gpredict`](../scripts/sdr/pkgs/gpredict/PKGBUILD) | Version `2.6`; drops `hamradio-menus` dependency |
| `limesuite` | [`scripts/sdr/pkgs/limesuite`](../scripts/sdr/pkgs/limesuite/PKGBUILD) | Rebuilt for `-march=armv8-a` without `ldapr*` |
| `soapyrtlsdr` | [`scripts/sdr/pkgs/soapyrtlsdr`](../scripts/sdr/pkgs/soapyrtlsdr/PKGBUILD) | Rebuilt against current `rtl-sdr` SONAME |
| `sdrpp-git` | [`scripts/sdr/pkgs/sdrpp-git`](../scripts/sdr/pkgs/sdrpp-git/PKGBUILD) | Pinned commit for aarch64; PortAudio default, `fftSize = 8192`, excludes unavailable `AIRSPYHF`/`SDRPLAY`/`DISCORD_PRESENCE`/`WEATHER_SAT_DECODER` |
| `meshtasticd-bin` | [`scripts/sdr/pkgs/meshtasticd-bin`](../scripts/sdr/pkgs/meshtasticd-bin/PKGBUILD) | Repackages upstream Debian 13 ARM64 `.deb` with `sysusers.d`/`tmpfiles.d` |
| `yaml-cpp08-compat` | [`scripts/sdr/pkgs/yaml-cpp08-compat`](../scripts/sdr/pkgs/yaml-cpp08-compat/PKGBUILD) | Versioned `libyaml-cpp.so.0.8` runtime library required by `meshtasticd-bin` |

### Building SDR++ manually on the uConsole

```bash
cd scripts/sdr/pkgs/sdrpp-git && MAKEFLAGS=-j3 makepkg -si
```

Use `-j3` on a 4 GB CM4 so the system stays responsive (takes roughly 30
minutes on-device, or seconds/minutes when cross-compiled on a host via
[`scripts/images/host-build-packages`](../scripts/images/host-build-packages)).

### CHIRP

Installed into `/opt/uconsole-sdr/python` on the CM4 images. For manual
installation from source or AUR:

```bash
for p in python-yattag chirp-next; do
  curl -fsSL "https://aur.archlinux.org/cgit/aur.git/snapshot/$p.tar.gz" | tar xz
  (cd "$p" && makepkg -si)
done
```

### SatDump on ARM

[`scripts/images/install-satdump`](../scripts/images/install-satdump) installs
the upstream SatDump `1.2.2` ARM64 `.deb` together with compatible Debian
runtime libraries (`libvolk2.5`, `libhdf5-103-1`, `libhdf5-hl-100`,
`libairspyhf1`) into `/opt/uconsole-satdump` and creates wrappers in
`/usr/local/bin/{satdump,satdump-ui,satdump_sdr_server}` (omitting the legacy
LimeSDR and USRP plugins; LimeSDR works through SoapySDR and UHD via GNU Radio).

If building SatDump `1.2.2` from source instead, apply the AUR `satdump.patch`
and pass `CPATH=/usr/include/lua5.4` so `sol2` does not pick up Lua 5.5
headers, then add `/usr/local/lib` and `/usr/local/lib/satdump/plugins` to
`ldconfig` and verify with `satdump sdr_probe`.

---

## 7. Automatic rail power and single-instance launchers

[`scripts/sdr/aio-run`](../scripts/sdr/aio-run) reference-counts AIO V2 rails
across local users and services (preserving rails that were already on) and
restores them after the last application session exits; [`scripts/sdr/sdr-launch`](../scripts/sdr/sdr-launch) reserves a single application instance atomically in the shared lease before powering hardware. Direct launches outside the wrapper are checked on a best-effort basis. `aio-reap.timer` cleans up orphaned rails if
an app is killed abruptly.

```bash
sudo install -m755 scripts/sdr/aio-run scripts/sdr/sdr-launch /usr/local/bin/
systemctl --user disable --now aio-reap.timer 2>/dev/null || true
sudo install -Dm644 config/aio-v2/aio-rails.conf /usr/lib/tmpfiles.d/uconsole-aio.conf
sudo systemd-tmpfiles --create /usr/lib/tmpfiles.d/uconsole-aio.conf
sudo install -m644 config/aio-v2/aio-reap.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now aio-reap.timer
sdr-launch sdrpp SDR -- sdrpp --autostart
```

The shared runtime directory is restricted to root and the existing `gpio` group. GPIO readback confirms output mode as well as the requested high/low level; failed restoration remains pending for retry. App descendants in the same Linux session retain their rail lease even after the original launcher exits. Applications that deliberately create a separate session must manage their own hardware lifetime. Direct manual GPIO changes bypass the lease mechanism. The global reaper runs even without a desktop login.

Hardware helper calls are bounded to three seconds. A timed-out helper's process group is terminated before the shared lock is released, and restoration remains pending if a transition cannot be verified. Malformed lease records are reported by filename and deliberately block automatic rail changes: unknown ownership is not evidence that a rail is unused. Inspect the affected lease and running radio applications before removing it, then run `sudo aio-run --reap`. Do not delete the entire runtime directory while applications are active.
