# SDR toolkit

A software-defined radio and GPS toolkit for the uConsole, tuned for a 4 GB
CM4 and paired with the AIO V2 expansion board (see [AIO V2 setup](aio-v2.md)).

> [!NOTE]
> CM4 and hardware-unverified CM5 Core, Plasma Bigscreen, and Niri + Dux images preinstall everything
> below: all Arch ARM packages from [`scripts/images/sdr-packages.txt`](../scripts/images/sdr-packages.txt),
> the custom aarch64 builds from [`scripts/sdr/pkgs/`](../scripts/sdr/pkgs),
> Python tools (`meshtastic`, `pygpsclient`, `chirp`) in `/opt/uconsole-sdr/python`
> (symlinked into `/usr/local/bin/`), SatDump in `/opt/uconsole-satdump` (with
> `/usr/local/bin/{satdump,satdump-ui,satdump_sdr_server}`), and the AIO V2
> rail-switching desktop launchers (`Gqrx (AIO V2)`, `SDR++ (AIO V2)`,
> `SatDump (AIO V2)`, and `Mepo (AIO V2 GPS)`).

### Radio and satellite launchers

Use the explicitly marked AIO launchers for the built-in radio/GPS. Ordinary SatDump is for offline decoding and external receivers, without acquiring an internal rail. Gpredict is a tracking application and does not acquire rails. CHIRP and PyGPSClient retain external-device access; Dire Wolf uses the native terminal launcher and the user's configuration if present, otherwise the packaged configuration at `/etc/direwolf/direwolf.conf`. Configure the audio and radio settings before use. No radio service is automatically started by a launcher check. Image provisioning verifies installed launcher syntax and executable paths in Core and both desktops.

---

## Manual package installation

On a manual Arch Linux ARM install, install the repository packages:

```bash
sudo pacman -S --needed $(tr '\n' ' ' < scripts/images/sdr-packages.txt)
```

Then install the Python tools (`meshtastic`, `PyGPSClient`, `chirp`), build the
custom PKGBUILDs under `scripts/sdr/pkgs/`, and apply the CM4 fixes documented in
[AIO V2 and ARM SDR fixes](aio-sdr-fixes.md).

---

## What each tool does

| Tool | Purpose |
| --- | --- |
| `gqrx` | Graphical waterfall, demodulation, and listening |
| `sdrpp` (`sdrpp-git`) | Cross-platform SDR receiver patched with PortAudio sink and `fftSize = 8192` for the CM4 |
| `gnuradio-companion` | GNU Radio flowgraph designer and DSP toolkit (with `gnuradio-osmosdr` and UHD) |
| `sigdigger` | Graphical digital signal analyzer and demodulator |
| `urh` | Universal Radio Hacker — capture, demodulate, and reverse-engineer unknown RF protocols to bits |
| `inspectrum` | Offline visual analysis of IQ capture files |
| `rtl_433` | Decode 433 MHz ISM sensors (weather stations, TPMS, door sensors) |
| `multimon-ng` | Decode POCSAG pagers, APRS, DTMF, and AFSK |
| `dump1090_rs` | ADS-B aircraft decoder and server |
| `direwolf` | Software TNC / APRS modem and digipeater |
| `gpredict` | Real-time satellite tracking and pass prediction |
| `chirp` | Program handheld transceivers and scanners |
| `satdump` / `satdump-ui` | Weather/telemetry satellite decoder (RTL-SDR and supported backends) |
| `meshtastic` / `meshtasticd` | Meshtastic LoRa CLI and Linux daemon for SX1262 |
| `pygpsclient` (`PyGPSClient`) | GPS diagnostics — sky view, position, satellites, NMEA |
| `viking` / `gpsd` / `gpsbabel` | GPS track viewer, daemon, and GPX/NMEA conversion (`viking` wrapped with `libglycin-warmup.so`) |
| `hamlib` / `kismet` / `wireshark-qt` | Rig control, wireless/RF wardriving, and protocol inspection |
| `sox` | Audio piping and format conversion between tools |
| `picocom` / `minicom` / `lrzsz` | Serial terminal emulators and X/Y/ZMODEM file transfer |
| SoapySDR + backends | Hardware abstraction for RTL-SDR, Airspy, Audio, BladeRF, HackRF, LimeSDR, PlutoSDR, UHD, and SoapyRemote |

---

## SDR++ and ARM SDR fixes

The image builder uses the [`scripts/sdr/pkgs/sdrpp-git/PKGBUILD`](../scripts/sdr/pkgs/sdrpp-git/PKGBUILD)
recipe, which defaults to the PortAudio sink (avoiding PipeWire ALSA deadlock)
and reduces `fftSize` to `8192` for the CM4.

See:
- [Broken or tricky aarch64 packages](aio-sdr-fixes.md#5-broken-or-tricky-aarch64-packages)
  for `LimeSuite` `SIGILL`, `SoapyRTLSDR` SONAME mismatch, `Viking` glycin
  deadlock, `SDR++` PipeWire hang, and smaller runtime fixes.
- [SDR package recipes in this repository](aio-sdr-fixes.md#6-sdr-package-recipes-in-this-repository)
  for source builds, `CHIRP`, and `SatDump`.

---

## Packaging status on aarch64

- **Built and included by this repository** (not in official ALARM binaries):
  `sdrpp-git`, `direwolf`, `gpredict`, `meshtasticd-bin` (with
  `yaml-cpp08-compat`), `chirp`, and `satdump`.
- **Available in official ALARM repos:** `gqrx`, `gnuradio`, `urh`,
  `inspectrum`, `sigdigger`, `rtl_433`, `multimon-ng`, `dump1090_rs`, `hamlib`,
  `kismet`, `wireshark-qt`, `viking`, `gpsd`.
- **Not packaged here or in ALARM:** `fldigi`, `wsjtx`, `js8call`, `welle.io`,
  `csdr`, and `sdrangel` (some have AUR recipes that can be built manually).

---

## Powering the AIO V2 rails

The AIO V2 radios are off at boot. Either:

- Use the desktop launchers (**Gqrx (AIO V2)**, **SDR++ (AIO V2)**, **Mepo
  (AIO V2 GPS)**) or [`sdr-launch`](../scripts/sdr/sdr-launch) /
  [`aio-run`](../scripts/sdr/aio-run) to power the needed rail automatically
  while the app runs, **or**
- Toggle a rail manually (`sudo` is unnecessary once `gpio` udev rules are
  installed):

  ```bash
  aiov2_ctl SDR on
  rtl_test -t
  ```

### Optional Dire Wolf services

Configure `/etc/direwolf/direwolf.conf` for your audio/radio hardware before starting either `direwolf.service` or `direwolf-kiss.service` (KISS pseudo-terminal mode). Both explicitly use this configuration and systemd creates `/var/log/direwolf`. The services conflict so only one can run at a time; neither is enabled by image provisioning. The package preserves local edits to the configuration on upgrade. These services do not automatically power the AIO radio: configure your hardware separately before use.
