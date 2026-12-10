#!/usr/bin/env bash
set -euo pipefail

# Vector PDF is 1024 × 1024 pt. sips rasterizes the PDF at native 72dpi
# to a crisp 1024 × 1024 PNG, never upscaling the old 208px screenshot.
root="$(cd "$(dirname "$0")/.." && pwd)"
source="$root/resources/app-icon-source.pdf"
destination="$root/SmartHome/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"

command -v sips >/dev/null || { echo "错误：需要 macOS sips 来生成 App 图标。" >&2; exit 1; }
[[ -f "$source" ]] || { echo "错误：缺少 1024pt 矢量图标源文件。"; exit 1; }
mkdir -p "$(dirname "$destination")"

if [[ ! -f "$destination" || "$source" -nt "$destination" ]]; then
  sips -s format png "$source" --out "$destination" >/dev/null
fi

# Do not silently scale a low-resolution icon: stop the build instead.
dimensions="$(sips -g pixelWidth -g pixelHeight "$destination")"
if [[ "$dimensions" != *"pixelWidth: 1024"* || "$dimensions" != *"pixelHeight: 1024"* ]]; then
  echo "错误：App 图标必须以原生 1024 × 1024 像素导出，禁止低分辨率放大。" >&2
  echo "$dimensions" >&2
  exit 1
fi
