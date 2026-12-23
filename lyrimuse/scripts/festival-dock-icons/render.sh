#!/bin/zsh
# 重画节日里的程序坞图标,写进 Sources/lyrimuse/Resources/FestivalDockIcon-<节日>.png(14 章决策 361)。
#   ./render.sh          重画、压缩、写回 Resources
#   ./render.sh <目录>   只画到那个目录(不压缩),另有一张拼图 board.png 供人看
# 压成 256 色带透明的调色板 PNG(uv 临时装 imagequant,再过一遍 oxipng):八张共约 330 KB,原样无损压要约 980 KB,
# 512 像素并排放大看不出差别。
set -euo pipefail
here="${0:A:h}"
resources="$here/../../Sources/lyrimuse/Resources"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -O "$here"/{main,Draw,Icons,Accessories}.swift -o "$work/render"
if [[ $# -gt 0 ]]; then
  mkdir -p "$1"
  "$work/render" "$1"
  exit 0
fi
mkdir "$work/out"
"$work/render" "$work/out"
uv run -q --with pillow==13.0.0 --with imagequant==1.1.6 python - "$work"/out/FestivalDockIcon-*.png <<'PY'
import sys

import imagequant
from PIL import Image

for path in sys.argv[1:]:
    imagequant.quantize_pil_image(Image.open(path).convert("RGBA"), dithering_level=1.0, max_colors=256).save(path)
PY
oxipng -q -o 6 --strip safe "$work"/out/FestivalDockIcon-*.png
cp "$work"/out/FestivalDockIcon-*.png "$resources/"
