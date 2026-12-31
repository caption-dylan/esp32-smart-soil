#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -Iinclude src/soil_control.c test/host/test_soil_control.c -o "$tmp/test"
"$tmp/test"
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -Iinclude test/host/test_control_schedule.c -o "$tmp/test-schedule"
"$tmp/test-schedule"
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -Iinclude test/host/test_network_policy.c -o "$tmp/test-network"
"$tmp/test-network"
"${CC:-cc}" -std=c99 -O2 -Wall -Wextra -Ilib/monocypher lib/monocypher/monocypher.c lib/monocypher/monocypher-ed25519.c test/host/test_ed25519.c -o "$tmp/test-ed25519"
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -Iinclude src/device_trust_san.c test/host/test_trust_san.c -o "$tmp/test-trust-san"
"$tmp/test-trust-san"
"${CC:-cc}" -std=c99 -Wall -Wextra -Werror -Iinclude src/ota_url.c test/host/test_ota_url.c -o "$tmp/test-ota-url"
"$tmp/test-ota-url"
"$tmp/test-ed25519"
