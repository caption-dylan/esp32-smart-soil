#!/usr/bin/env bash
set -euo pipefail
ROOT="${SMART_SOIL_SDK_ROOT:-$HOME/.smart-soil-sdk34}"
PYTHON="${PYTHON:-python3}"
SDK_COMMIT=89a3f254b63819035f65d9c5dcdae8864f1a6a8a
MBEDTLS_COMMIT=9ef92c551eb8d92677034c3ec8078a8076febf41
mkdir -p "$ROOT"
case "$(uname -s):$(uname -m)" in
    Darwin:arm64)
        if ! arch -x86_64 /usr/bin/true 2>/dev/null; then
            echo "The official LX106 compiler is Intel-only. Install Rosetta first: softwareupdate --install-rosetta --agree-to-license" >&2
            exit 1
        fi
        platform=macos
        sha=7823c5fdf3cea2b588cf0c5bd962774ab60a30b8d9c19ae0056a0ef3697537db ;;
    Darwin:x86_64)
        platform=macos
        sha=7823c5fdf3cea2b588cf0c5bd962774ab60a30b8d9c19ae0056a0ef3697537db ;;
    Linux:x86_64)
        platform=linux-amd64
        sha=0a1804b5e2231c6db8b72af6bc2a0f9a5b6994cfba29956d412651109f13fe7e ;;
    *) echo "Unsupported host for the official SDK v3.4 compiler" >&2; exit 1 ;;
esac
"$PYTHON" -c 'import sys; assert (3,8) <= sys.version_info[:2] <= (3,11), "Use Python 3.8–3.11 (recommended 3.10)"'
if [[ ! -d "$ROOT/ESP8266_RTOS_SDK/.git" ]]; then
    git clone --branch v3.4 https://github.com/espressif/ESP8266_RTOS_SDK.git "$ROOT/ESP8266_RTOS_SDK"
fi
sdk="$ROOT/ESP8266_RTOS_SDK"
[[ "$(git -C "$sdk" rev-parse HEAD)" == "$SDK_COMMIT" ]] || { echo "Unexpected SDK revision; refusing to overwrite" >&2; exit 1; }
# libcoap's pinned tinydtls submodule still uses the retired Eclipse Git URL.
# Scope the rewrite to this command (including nested git processes), not global config.
git -C "$sdk" -c url.https://github.com/eclipse-tinydtls/tinydtls.git.insteadOf=https://git.eclipse.org/r/tinydtls/org.eclipse.tinydtls submodule update --init --recursive
[[ "$(git -C "$sdk/components/coap/libcoap/ext/tinydtls" rev-parse HEAD)" == 3b24a701ed5b0785306aa732e739ecb1eb3d03f8 ]] || { echo "Wrong tinydtls revision" >&2; exit 1; }
[[ "$(git -C "$sdk/components/mbedtls/mbedtls" rev-parse HEAD)" == "$MBEDTLS_COMMIT" ]]
if [[ ! -x "$ROOT/xtensa-lx106-elf/bin/xtensa-lx106-elf-gcc" ]]; then
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    archive="$tmp/toolchain.tar.gz"
    curl --fail --location --retry 3 "https://dl.espressif.com/dl/xtensa-lx106-elf-gcc8_4_0-esp-2020r3-$platform.tar.gz" -o "$archive"
    "$PYTHON" - "$archive" "$sha" <<'PY'
import hashlib, sys
with open(sys.argv[1], 'rb') as f:
    digest = hashlib.sha256(f.read()).hexdigest()
if digest != sys.argv[2]:
    raise SystemExit("Toolchain SHA-256 mismatch")
PY
    tar -xzf "$archive" -C "$ROOT"
fi
"$ROOT/xtensa-lx106-elf/bin/xtensa-lx106-elf-gcc" --version
if [[ ! -x "$ROOT/venv/bin/python" ]]; then "$PYTHON" -m venv "$ROOT/venv"; fi
"$ROOT/venv/bin/python" -m pip install 'setuptools<70' 'click<8' 'pyelftools<0.30' 'cmake==3.24.3' 'ninja==1.11.1.1' -r "$sdk/requirements.txt"
"$ROOT/venv/bin/cmake" --version
"$ROOT/venv/bin/ninja" --version
echo "SDK v3.4 and pinned toolchain installed in $ROOT"
