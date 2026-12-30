#!/bin/bash
# 编「实时活动」的两个附加件:扩展 LyricsActivity(系统拿它画菜单栏胶囊和卡片)和桥 LyrimuseLiveActivity(主程序运行时
# 加载、由它调用 ActivityKit)。只有它们用 macOS 27.3 的 SDK,主程序的 SDK 不受影响,所以不进 Package.swift。
#
#     lyrimuse/LiveActivity/build.sh <"arm64" | "arm64 x86_64"> <输出目录>   编出两个未签名的 Mach-O
#     lyrimuse/LiveActivity/build.sh --embed <产物目录> <App> <bundle id> <版本号> <构建号> <签名身份>
#
# 第一种按源码和编译器版本缓存在 ~/Library/Caches/lyrimuse-live-activity/,没改过就直接拷。
# 退出码 3:找不到 27.3 以上的 SDK,没编。
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
core="$here/../Sources/LyrimuseCore/Integrations"
views="$here/../Sources/lyrimuse/LiveActivity"
min_os=27.3
widget=LyricsActivity
bridge=LyrimuseLiveActivity

embed() {
  local products="$1" app="$2" id="$3" version="$4" build="$5" sign_id="$6"
  local appex="$app/Contents/PlugIns/$widget.appex" bundle="$app/Contents/Frameworks/$bridge.bundle"
  rm -rf "$appex" "$bundle"
  mkdir -p "$appex/Contents/MacOS" "$bundle/Contents/MacOS"
  cp "$products/$widget" "$appex/Contents/MacOS/$widget"
  cp "$products/$bridge" "$bundle/Contents/MacOS/$bridge"
  mkdir "$appex/Contents/Resources"
  cp "$here"/fonts/*.ttf "$appex/Contents/Resources/"
  # 上传成 CI 产物时会丢执行位。
  chmod 755 "$appex/Contents/MacOS/$widget" "$bundle/Contents/MacOS/$bridge"
  plist "$appex/Contents/Info.plist" "$id.live-activity" "$widget" 'XPC!' "$version" "$build" \
    '<key>NSExtension</key><dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict><key>ATSApplicationFontsPath</key><string>.</string><key>UIAppFonts</key><array><string>LyrimuseWave.ttf</string><string>LyrimuseWaveSoft.ttf</string></array>'
  plist "$bundle/Contents/Info.plist" "$id.live-activity-bridge" "$bridge" BNDL "$version" "$build" \
    '<key>NSPrincipalClass</key><string>LyrimuseLiveActivityBridge</string>'
  codesign --force --sign "$sign_id" --entitlements "$here/widget.entitlements" "$appex"
  codesign --force --sign "$sign_id" "$bundle"
}

plist() {
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$2</string>
    <key>CFBundleExecutable</key><string>$3</string>
    <key>CFBundleName</key><string>Lyrimuse</string>
    <key>CFBundleDisplayName</key><string>Lyrimuse</string>
    <key>CFBundlePackageType</key><string>$4</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$5</string>
    <key>CFBundleVersion</key><string>$6</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key><string>$min_os</string>
    $7
</dict>
</plist>
PLIST
  plutil -lint -s "$1"
}

if [ "${1:-}" = "--embed" ]; then
  shift
  [ "$#" = 6 ] || { echo "用法: build.sh --embed <产物目录> <App> <bundle id> <版本号> <构建号> <签名身份>" >&2; exit 2; }
  embed "$@"
  exit 0
fi

archs="${1:?用法: build.sh <架构> <输出目录>}"
out="${2:?用法: build.sh <架构> <输出目录>}"

# 先看当前选中的开发者目录,再看 /Applications 里别的 Xcode。
new_enough() { [ "$(printf '%s\n%s\n' "$min_os" "$1" | sort -V | head -1)" = "$min_os" ]; }
developer=""
for candidate in "${DEVELOPER_DIR:-}" "$(xcode-select -p 2>/dev/null || true)" /Applications/Xcode*.app/Contents/Developer; do
  [ -d "$candidate" ] || continue
  version="$(DEVELOPER_DIR="$candidate" xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
  if [ -n "$version" ] && new_enough "$version"; then developer="$candidate"; break; fi
done
if [ -z "$developer" ]; then
  echo "    没有 macOS $min_os 以上的 SDK,编不了实时活动的附加件" >&2
  exit 3
fi
export DEVELOPER_DIR="$developer"
unset SDKROOT

shared=("$core/LiveActivityState.swift" "$core/../Lyrics/LiveActivityStyle.swift" "$core/../Lyrics/LiveActivityPillSides.swift" "$here/Attributes.swift")
bridge_sources=("${shared[@]}" "$core/LiveActivityBridging.swift" "$here/Bridge.swift")
widget_sources=("${shared[@]}" "$views/LiveActivityPillViews.swift" "$views/LiveActivityPillSlots.swift" "$views/LiveActivityCardViews.swift" "$here/Widget.swift")
key="$({ cat "$0" "${bridge_sources[@]}" "${widget_sources[@]}"; xcrun swiftc --version 2>&1; xcrun --sdk macosx --show-sdk-build-version; } | shasum -a 256 | cut -c1-16)"
cache="$HOME/Library/Caches/lyrimuse-live-activity"

compile() {
  local arch="$1" dir="$2"
  # 桥要能被 Bundle 加载,编成 -bundle;不带扩展标志,它跑在主程序里。
  local flags=(-swift-version 5 -parse-as-library -Osize -wmo -target "$arch-apple-macos$min_os" -Xlinker -dead_strip)
  nice xcrun --sdk macosx swiftc "${flags[@]}" -emit-library -Xlinker -bundle -module-name "$bridge" \
    "${bridge_sources[@]}" -o "$dir/$bridge" &
  local bridge_pid=$!
  nice xcrun --sdk macosx swiftc "${flags[@]}" -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
    -module-name "$widget" "${widget_sources[@]}" -o "$dir/$widget"
  wait "$bridge_pid"
  strip -x "$dir/$bridge" "$dir/$widget"
}

for arch in $archs; do
  [ -d "$cache/$key-$arch" ] && continue
  mkdir -p "$cache"
  work="$(mktemp -d "$cache/work.XXXXXX")"
  compile "$arch" "$work"
  if [ -d "$cache/$key-$arch" ]; then rm -rf "$work"; else mv "$work" "$cache/$key-$arch"; fi
done
mkdir -p "$out"
for name in "$widget" "$bridge"; do
  slices=()
  for arch in $archs; do slices+=("$cache/$key-$arch/$name"); done
  lipo -create "${slices[@]}" -output "$out/$name"
done
