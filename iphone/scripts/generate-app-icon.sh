#!/usr/bin/env bash
set -euo pipefail

# The original user-selected artwork is committed as a small, square PNG.
# macOS sips supplies the required 1024px opaque App Store / iOS icon.
root="$(cd "$(dirname "$0")/.." && pwd)"
source="$root/resources/app-icon-source.png"
destination="$root/SmartHome/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"

command -v sips >/dev/null || { echo "错误：需要 macOS sips 来生成 App 图标。" >&2; exit 1; }
[[ -f "$source" ]] || { echo "错误：未找到 App 图标源图。"; exit 1; }
mkdir -p "$(dirname "$destination")"

# Only regenerate if the artwork has changed or output does not exist.
if [[ ! -f "$destination" || "$source" -nt "$destination" ]]; then
  sips -s format png --resampleHeightWidth 1024 1024 "$source" --out "$destination" >/dev/null
fi
