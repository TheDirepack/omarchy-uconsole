# AIO V2 expansion board on Arch

Setup for the HackerGadgets / OpenSourceSDRLab uConsole AIO V2 (RTL-SDR, LoRa,
GPS, RTC, USB hub) on Arch Linux ARM, verified on a CM4.

> [!NOTE]
> The CM4 Core, Plasma Bigscreen, and Niri + Dux images already configure the
> `/boot/config.txt` AIO V2 overlays, `aiov2_ctl`, non-root `gpio`/`uucp`/`rtlsdr`
> access, `aio-rtc-fix.service`, `bt-set-address.service`, `gpsd`, `chrony`, and
> `aio-run`/`sdr-launch` with `aio-reap.timer`. On a prebuilt image, you only
> need to [set the RTC](#set-the-clock) once (or let `chrony` `rtcsync` write it
> after acquiring network or GPS time) and optionally adjust boot rail defaults.

---

## What works, and what does not

| Function | CM4 status |
| --- | --- |
| RTL-SDR | Works; enumerates as `RTL2838`, R820T tuner, zero sample loss |
| GPS | Works; NMEA on `/dev/ttyS0` at 9600 baud |
| LoRa (SX1262) | Rail powers; SPI1 exposed at `/dev/spidev1.0` |
| RTC (PCF85063A) | Works; keeps time with no network |
| USB hub | Works |
| RJ45 Ethernet | **Does not work** on CM4; requires the separate CM5 upgrade kit |
| USB 3.0 speeds | **Not available** on CM4; falls back to USB 2.0 |

The Ethernet limitation is hardware, not driver, and applies on every distro.

---

## GPIO power rails

All four radios/hub rails are GPIO-gated and unpowered at boot unless enabled:

| Feature | GPIO |
| --- | --- |
| `SDR` | 7 |
| `LORA` | 16 |
| `USB` | 23 |
| `GPS` | 27 |

On CM5, the SDR pin is driven high at boot; on CM4, you raise it in software.

> [!NOTE]
> GPIO7 is `SPI4_SCLK` under the uConsole overlay before `aiov2_ctl` reclaims it
> as an output. Nothing broke in testing, but keep this in mind if you use
> `/dev/spidev4.0`.

---

## Boot overlays

Add to the `[cm4]` section of `/boot/config.txt` (matching
[`config/config.txt.reference`](../config/config.txt.reference)). Back up
`config.txt` first — a malformed config prevents boot.

```ini
# --- AIO V2 expansion board ---
dtparam=i2c_arm=on
dtoverlay=i2c-rtc,pcf85063a
dtoverlay=spi1-1cs
```

`spi1-1cs` puts chip select on GPIO18, leaving GPIO16 free for the LoRa
power-enable line. After rebooting, confirm `/dev/i2c-1`, `/dev/rtc0`, and
`/dev/spidev1.0` exist.

---

## Tools

```bash
sudo pacman -S --needed rtl-sdr soapysdr soapyrtlsdr gpsd i2c-tools \
  libgpiod raspberrypi-utils python-pyserial minicom usbutils
```

`raspberrypi-utils` provides `pinctrl`, which `aiov2_ctl` calls under the hood.

---

## Control tool (`aiov2_ctl`)

For manual installs:

```bash
git clone https://github.com/hackergadgets/aiov2_ctl.git
cd aiov2_ctl
sudo mkdir -p /etc/bash_completion.d      # Arch lacks this directory; the installer hard-codes it
sudo python3 ./aiov2_ctl.py --install
```

Without creating `/etc/bash_completion.d` first, the installer exits partway
through with `FileNotFoundError` after placing the binary, leaving the systemd
boot service uninstalled.

Feature names must be **uppercase** (`GPS`, `LORA`, `SDR`, `USB`). Lowercase
names are accepted silently and do nothing, and the upstream `--help` prints an
unformatted placeholder.

```bash
sudo aiov2_ctl SDR on
sudo aiov2_ctl --status          # needs root or gpio group access to read pin state
```

Without GPIO device access, `--status` reports boot defaults rather than the
live pin state.

---

## Boot defaults

Leaving all four rails powered consumes noticeable battery. A sensible default
is USB on and the radios off (or controlled per app via
[`aio-run`](../scripts/sdr/aio-run)):

```bash
sudo aiov2_ctl --boot-rail USB on
for f in GPS LORA SDR; do sudo aiov2_ctl --boot-rail "$f" off; done
```

---

## Set the clock

Initialize `/dev/rtc0` once so the clock remains valid across offline boots:

```bash
sudo hwclock -w --rtc=/dev/rtc0
sudo hwclock -r --rtc=/dev/rtc0
```

A first read before writing reports `Power loss detected, invalid time`, which
is normal on a fresh RTC. If `/dev/rtc0` is intermittently missing at boot due to
probe timing, install [`aio-rtc-fix`](aio-sdr-fixes.md#rtc-probe-race-at-boot).

---

## GPSD and chrony time sync

The fork's images configure `gpsd` ([`config/aio-v2/gpsd`](../config/aio-v2/gpsd))
and `chrony` ([`config/aio-v2/chrony.conf`](../config/aio-v2/chrony.conf)) to
replace `systemd-timesyncd`:

- `gpsd` runs with `DEVICES="/dev/ttyS0"`, `USBAUTO="true"`, and
  `GPSD_OPTIONS="-n"` so it polls GPS immediately without waiting for a client.
- `chrony` uses online NTP pools (`pool.ntp.org iburst`) when connected, falls
  back to offline GPS time via `refclock SHM 0 refid GPS` when disconnected,
  steps large offsets (`makestep 1.0 -1`), and syncs `/dev/rtc0` via `rtcsync`.

---

## Verifying hardware

```bash
rtl_test                                   # SDR (with SDR rail on)
sudo stty -F /dev/ttyS0 9600 raw -echo     # GPS (with GPS rail on)
sudo timeout 5 cat /dev/ttyS0
```

The GPS streams NMEA immediately and reports satellites in view before getting a
3D fix (`$GNGGA` with empty coordinates plus `$GPGSV` satellite lines means the
receiver is working and just needs clear sky).

---

## Non-root access

Add your user to `uucp` (serial ports) and `rtlsdr` (RTL-SDR USB):

```bash
sudo usermod -aG uucp,rtlsdr "$USER"
```

Arch Linux ARM does not ship a `gpio` group by default, so `pinctrl` and
`aiov2_ctl` need `sudo` unless you create the `gpio` group and install
[`config/aio-v2/60-gpio.rules`](../config/aio-v2/60-gpio.rules) (see
[GPIO access without root](aio-sdr-fixes.md#2-gpio-access-without-root)).

## CM5 experimental profile

The [HackerGadgets hardware guide](https://hackergadgets.com/pages/hackergadgets-uconsole-rtl-sdr-lora-gps-rtc-usb-hub-all-in-one-extension-board-setup-guide) specifies different RTC and GPS routing on CM5. The explicit CM5 image profile uses the upstream CM5 kernel, external RTC on the remapped I2C bus, UART0 (/dev/ttyAMA0), and SPI1 for LoRa. CM4 retains its existing RTC, /dev/ttyS0 and SPI1 configuration. Do not enable SPI0 on CM5 for the AIO board. The RTC recovery helper identifies the actual PCF85063 device rather than assuming bus 1 or rtc0. CM5 configuration is experimental pending physical boot, RTC, GPS and LoRa validation. USB3/Ethernet require the separate hardware upgrade kit.

## Hardware diagnostics

`aio-doctor` reports the installed compute-module profile, GPIO access and rail state, shared ownership and pending restoration, external RTC detection, configured GPS serial devices, GPSD, RTL2838 USB enumeration, SPI access, Meshtastic, chrony and Bluetooth service status. Use `aio-doctor --json` for machine-readable results. It never changes rails, acquires application leases, starts services, opens raw radio/serial devices or transmits. `--gps-sample` optionally samples an already-running GPSD for up to four seconds; no data and no fix are separate results. Detection is not proof of working hardware. An absent optional or powered-off device is not automatically a failure. Exit 1 indicates a diagnostic attention condition (unknown profile/ownership, busy ownership snapshot, unreadable/non-output rails, pending restoration or failed service), not an assertion that all optional hardware is broken. `aio-run --inspect` reads existing ownership without creating a lock or deleting stale leases. GPIO levels are sampled separately from the lease snapshot and may change.
