#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(id -u)" != "0" ]]; then
  echo "Run with sudo on Linux" >&2
  exit 1
fi
[[ -f bin/smart-home ]] || { echo "Build bin/smart-home first" >&2; exit 1; }
id smart-home >/dev/null 2>&1 || useradd --system --home-dir /var/lib/smart-home --shell /usr/sbin/nologin smart-home
install -d -m 0750 -o smart-home -g smart-home /var/lib/smart-home
install -d -m 0750 -o root -g smart-home /etc/smart-home
install -m 0755 bin/smart-home /usr/local/bin/smart-home
install -m 0644 deploy/smart-home.service /etc/systemd/system/smart-home.service
if [[ ! -f /etc/smart-home/server.env ]]; then
  install -m 0640 -o root -g smart-home configs/server.env.example /etc/smart-home/server.env
fi
systemctl daemon-reload
echo "Configure /etc/smart-home/server.env and enrollment.json; then systemctl enable --now smart-home."
