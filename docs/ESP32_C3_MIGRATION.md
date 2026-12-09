# ESP32-C3 migration

## Target and scope

ESP32-C3-DevKitM-1, 4 MB flash, PlatformIO espressif32@6.10.0 / ESP-IDF 5.4.
The exact board variant is not known; confirm its schematic and pin labels
before powering it. The original ESP8266 firmware remains recoverable at
a933f9d963ddaa9d6d355b9c627c7a78d0e7a37a. Do not flash the new binary to
ESP8266. The Go service, iOS/iPadOS app, protocol version 1, Ed25519 identity,
REST endpoints, WSS, local AP HTTPS and manual/automatic pump safety logic
are retained. No database schema change.

## Wiring

| Signal | ESP32-C3 | Notes |
|---|---|---|
| Soil AOUT | GPIO0 / ADC1_CH0 | 12-bit hardware, normalized to 0..1023 |
| Soil GND | GND | Common reference |
| Soil VCC | 3V3 if sensor supports it | Check sensor requirements, no 5 V to ADC |
| Pump driver IA | GPIO5 | Logic signal only |
| Pump driver IB | GPIO4 | Held low |
| Physical reset | BOOT/GPIO9 | Hold 5 s after boot, then release |
| Power | USB on development board | External correctly rated pump supply/driver |

Do not power a pump from a GPIO or board 3.3 V rail. Keep a suitable
independent cutoff, external pull-downs on driver inputs, and the pump
physically disconnected during bring-up. Verify low output during reset and
boot; software alone cannot ensure pre-boot GPIO state. GPIO9 is a boot strap;
do not hold it at power-on except to enter flashing mode. ADC attenuation is
12 dB; check the board's actual ADC range (C3 nominal measurement range
at this attenuation is about 0..2.5 V), and divide the sensor voltage if
needed; never exceed the GPIO electrical limits. The normalized range
preserves existing server and app protocol validation, not the old analog
calibration. Record new dry and wet values; auto mode starts disabled and
requires calibration. No inherited ESP8266 calibration is imported.

## Build on macOS

Existing PlatformIO installation can be reused. The platform downloads the
RISC-V toolchain and ESP-IDF on first use. The source list and provision flag
are controlled by CMake; the obsolete ESP8266 linker script is removed.
Do not reuse a manually generated SDK config from a different target.
The default partition table has 4 MB flash, a 24 KiB NVS partition,
PHY data and a single 4032 KiB factory app (no OTA).

```bash
pio device list
pio run -e debug
pio run -e release
pio run -e debug -t upload --upload-port /dev/cu.YOUR_PORT
pio device monitor -b 115200 --port /dev/cu.YOUR_PORT
```

If a board uses native USB rather than USB-UART, consult its board
documentation for USB console routing and bootloader entry. Do not assume
the ESP8266 serial device name or 74880 baud. Missing device_secrets.h
builds a safe non-networking firmware. When adding/changing the header,
run a clean build. Never distribute firmware binaries containing credentials.

## Provisioning and migration

For a dedicated replacement of the same *unbound* device, securely retire
and erase the ESP8266 first, cancel any unfinished session in the iPhone
device-management UI, and reuse the same existing private header/QR and
server enrollment only if the old board cannot operate with those credentials.
No duplicate hardware identity. If the old device is bound, explicitly
unbind it on the server and retire it before replacement. For a new device,
generate a different ID, key and ownership proof with server/cmd/enroll,
merge the public enrollment safely, and generate a new header and QR with
scripts/create-device-header.py. Optional `--local-key-algorithm p256`
selects P-256 + SHA-256 for new C3 devices. Existing RSA-2048 headers remain
supported, and the generator defaults to RSA for compatibility. Do not
regenerate credentials merely because the board is changed. The cloud
certificate pin still needs trusted rotation when Caddy renews its leaf.

The new board uses ESP-IDF NVS with a versioned CRC-protected blob and
committed writes before changing output. It cannot import old ESP8266 raw
flash sectors. It never automatically erases NVS on initialization failure.
NVS is not encrypted by default; hardware secure boot/flash encryption
remain production hardening tasks. Physical reset clears local binding,
not the server binding; never erase the whole server database.

AP uses WPA2, 192.168.4.1:8443 and a five-minute window. Wi-Fi
configuration is held in RAM by the driver and persisted by the app in NVS.
Scan is a bounded synchronous operation on the network task; control
sampling stays in the independent higher-priority task. No 5 GHz support.

## TLS

ESP-IDF builds modern mbedTLS from source with TLS 1.2, full 16 KiB
receive/transmit records, ECDHE-RSA/ECDHE-ECDSA and AES-GCM. The configured
suite list uses AES-128/256-GCM only; no static RSA, CBC, plaintext fallback,
trust-all, or legacy max_content_len. Local QR leaf fingerprint verification
and public cloud leaf pin remain required. The actual peer leaf must match
before application data is transmitted. The prior iOS AP-specific ATS
exception and custom trust anchor remain unchanged. LAN trust and server
certificate renewal are still actual integration gates, not proven fixes.

## Acceptance checklist

- [ ] CI host safety and RFC8032 tests.
- [ ] Configured ESP32-C3 Debug (RSA) and Release (P-256) builds.
- [ ] Verify real board boot, reset and output pins with pump disconnected.
- [ ] Verify ADC dry/wet measurements and calibration; retain 0..1023 wire range.
- [ ] Mac on AP: `python3 scripts/check-local-https.py`, exact leaf pin and HTTP 200.
- [ ] iPhone scan QR, info/challenge/verify, Wi-Fi scan, bad password, success.
- [ ] Registration on existing HTTPS /soil server, authenticated WSS HELLO.
- [ ] NVS across restart, cancel, revocation and physical reset.
- [ ] LAN discovery, pin mismatch rejection, no replay, WAN loss and reconnect.
- [ ] Check actual task stack/heap, watchdog, current draw and peak TLS usage.
- [ ] Only after gates pass: supervised pump tests, independent cutoff,
  duration/cooldown limits, sensor failure and power loss behavior.

Migration source is implemented; no physical C3 verification is claimed.
