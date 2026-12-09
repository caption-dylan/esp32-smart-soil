#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="${SMART_SOIL_SDK_ROOT:-$HOME/.smart-soil-sdk34}"
export IDF_PATH="$ROOT/ESP8266_RTOS_SDK"
export PATH="$ROOT/venv/bin:$ROOT/xtensa-lx106-elf/bin:$PATH"
[[ -f "$IDF_PATH/tools/idf.py" && -x "$ROOT/venv/bin/python" ]] || { echo "Run bash scripts/sdk-install.sh first" >&2; exit 1; }
[[ "$(git -C "$IDF_PATH" rev-parse HEAD)" == 89a3f254b63819035f65d9c5dcdae8864f1a6a8a ]] || { echo "Wrong ESP8266 SDK revision" >&2; exit 1; }
[[ "$(git -C "$IDF_PATH/components/mbedtls/mbedtls" rev-parse HEAD)" == 9ef92c551eb8d92677034c3ec8078a8076febf41 ]] || { echo "Wrong mbedTLS source revision" >&2; exit 1; }
mode="${1:-debug}"
action="${2:-build}"
case "$mode" in
    debug) opt=DEBUG ;;
    release) opt=RELEASE ;;
    *) echo "Usage: $0 debug|release [build|clean|flash|monitor|backup|erase] [serial-port]" >&2; exit 2 ;;
esac
build="$PWD/.sdk-build/$mode"
mkdir -p "$build"
config="$build/sdkconfig"
defaults="$build/sdkconfig.defaults"
# SDK v3.4 requires the explicitly supplied SDKCONFIG file to exist.
# Rebuild from checked-in defaults on each build so TLS config cannot be stale.
if [[ "$action" == clean ]]; then rm -rf "$build"; exit 0; fi
if [[ "$action" == flash && ! -f include/device_secrets.h ]]; then
    echo "Missing smart-soil/include/device_secrets.h; refusing to flash. For an existing checkout run python3 smart-soil/scripts/migrate-local-files.py from repository root." >&2
    exit 1
fi
if [[ "$action" == build || "$action" == flash ]]; then
    cp sdkconfig.defaults "$defaults"
    printf '\nCONFIG_COMPILER_OPTIMIZATION_LEVEL_%s=y\n' "$opt" >> "$defaults"
    cp "$defaults" "$config"
    python "$IDF_PATH/tools/idf.py" -B "$build" -D "SDKCONFIG=$config" -D "SDKCONFIG_DEFAULTS=$defaults" build
    bash scripts/sdk-verify-tls.sh "$build"
fi
port="${3:-${SMART_SOIL_PORT:-/dev/cu.usbserial-110}}"
case "$action" in
    build) ;;
    flash)
        [[ -f include/device_secrets.h ]] || { echo "Missing device credentials; refusing to flash networking firmware" >&2; exit 1; }
        python "$IDF_PATH/tools/idf.py" -B "$build" -D "SDKCONFIG=$config" -D "SDKCONFIG_DEFAULTS=$defaults" -p "$port" flash ;;
    monitor)
        python "$IDF_PATH/tools/idf.py" -B "$build" -D "SDKCONFIG=$config" -D "SDKCONFIG_DEFAULTS=$defaults" -p "$port" monitor ;;
    backup)
        umask 077
        backup="$HOME/.smart-home/esp8266-flash-$(date +%Y%m%d-%H%M%S).bin"
        mkdir -p "$HOME/.smart-home"
        [[ ! -e "$backup" ]] || exit 1
        python "$IDF_PATH/components/esptool_py/esptool/esptool.py" --chip esp8266 --port "$port" read_flash 0 0x400000 "$backup"
        echo "Private flash backup: $backup" ;;
    erase)
        echo "WARNING: erases the entire ESP8266 flash, including old bindings. Disconnect pump power, cancel old server session and make a private flash backup first."
        read -r -p 'Type ERASE-ESP8266 to continue: ' confirm
        [[ "$confirm" == ERASE-ESP8266 ]] || exit 1
        python "$IDF_PATH/components/esptool_py/esptool/esptool.py" --chip esp8266 --port "$port" erase_flash ;;
    *) echo "Unknown action: $action" >&2; exit 2 ;;
esac
