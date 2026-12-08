#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${PORT:-/dev/cu.usbserial-120}"
CA_PEM="${1:-}"
if [[ -z "$CA_PEM" || ! -f "$CA_PEM" ]]; then
  echo "Usage: PORT=/dev/cu.usbserial-120 $0 /path/to/dedicated-root-ca.pem" >&2
  exit 2
fi
OUT="$ROOT/esp_ca_cert.bin"
python3 "$ROOT/tools/build_ca_cert.py" --input "$CA_PEM" --output "$OUT"
if command -v esptool.py >/dev/null 2>&1; then
  ESPTOOL=(esptool.py)
elif [[ -x "$HOME/.platformio/penv/bin/python" ]]; then
  ESPTOOL=("$HOME/.platformio/penv/bin/python" -m esptool)
else
  echo "esptool.py not found. Install it with: python3 -m pip install esptool" >&2
  exit 1
fi
"${ESPTOOL[@]}" --chip esp8266 --port "$PORT" write_flash 0x3F7000 "$OUT"
echo "CA certificate flashed to sector 0x3F7. Keep the same 4 MB flash layout."
