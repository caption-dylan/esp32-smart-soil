#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -Iinclude src/soil_control.c test/host/test_soil_control.c -o "$tmp/test"
"$tmp/test"
