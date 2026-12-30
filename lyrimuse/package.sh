#!/usr/bin/env bash
# 打发布资产。自己调 build.sh 编一次(两种架构各一遍),组装出三个安装包,输出到 lyrimuse/dist/:
#
#   Lyrimuse-v<版本>-macos-apple-silicon.zip         只含 arm64 —— **主包**,给 Apple 芯片
#   Lyrimuse-v<版本>-macos-apple-silicon.zip.sha256
#   Lyrimuse-v<版本>-macos-apple-silicon.tar.xz      同上,Sparkle 自动更新用
#   Lyrimuse-v<版本>-macos-apple-silicon.dmg         同上,给手动下载的人
#   Lyrimuse-v<版本>-macos-intel.*                   只含 x86_64,给 Intel;同样四个文件
#   Lyrimuse-v<版本>-macos-universal.dmg             两种架构都有,只给手动下载(一份装到不同芯片的多台 Mac 上)
#   symbols-for-crash-reports-v<版本>-arm64.zip   三个 Swift 可执行文件的 dSYM,还原用户崩溃报告用,一种架构一份
#   symbols-for-crash-reports-v<版本>-intel.zip   只传 R2 的 lyrimuse/symbols/,不挂 GitHub Release(release.yml)
#
# 用法:
#   LYRIMUSE_VERSION=1.2.1 ./package.sh
#
# 发版时 x86_64 那一半由另一台机器先编好,release.yml 设 LYRIMUSE_SLICES_DIR 交给 build.sh;没有或对不上时 build.sh 照旧
# 在这里编(scripts/slices.sh)。
#
# 三个包来自同一批切片:build.sh 装配出两种架构都有的那份(就是兼容包),scripts/thin-app.sh 从它切出另外两份再重签。
# 所以崩溃符号两份就够三个包用,也不用为每个包各编一遍。
#
# 为什么不只发一个兼容包:包里一旦含 x86_64 代码,macOS 27 会弹"需要更新 App —— 此版本包含的一个组件无法在下个主要版本
# macOS 28 中打开"(macOS 28 移除 Rosetta),这条告警会打在**多数用户**(Apple 芯片)脸上,而 App 本身没有任何问题;
# 体积也大一倍。Intel 包不带 arm64,Intel 用户同样不用多下一半用不上的代码。见 15 章决策 190。
#
# 为什么同一个包出三种格式:appcast.xml 的 <enclosure> 指向 tar.xz(Sparkle 下载并解开它完成自我升级;LZMA 比 zip 的
# deflate 小三成多,见 15 章决策 34);Homebrew cask 从 zip 安装,它的 sha256 取 zip 的 .sha256 资产,所以 zip 照出、
# 文件名不能动;dmg 给"去 Releases 页面手动下载"的人。兼容包没有自动更新和 Homebrew 这两路(装了它的人更新时由
# Sparkle 按芯片换成上面两个包之一),所以只出 dmg。
#
# appcast(两个 item,主包那条带 <sparkle:hardwareRequirements>arm64</...> 子元素)由 release.yml 生成,
# 形状由 .github/scripts/check_appcast.py 校验,见 docs/releasing.md「流水线的硬约束」。
#
# 不塞进 build.sh:build.sh 每次本地迭代都跑、职责是装了就重启;这里要组装三份、压缩、跑 hdiutil,
# 只在发布时需要。
#
# 这个脚本**不做** EdDSA 签名 / 上传:Sparkle 私钥和 GitHub 凭据都不该被打包脚本碰,那两步在 release.yml。
set -euo pipefail

cd "$(dirname "$0")" # lyrimuse/
ROOT="$PWD"
DIST="dist"
STAGE="$(mktemp -d)"
# 自带的 bash 3.2 因变量没定义退出时,EXIT trap 里最后一条命令的结果会盖掉退出码、变成 0,发版流水线会当打包成功:
# 没走到最后一行一律按失败退出。
FINISHED=0
trap 'rm -rf "$STAGE"; if [ "$FINISHED" != 1 ]; then exit 1; fi' EXIT

# DMG 美化用得到的两样东西。PYTHON_BIN 可以从外面覆盖 —— dmgbuild 常见的装法是装进
# 某个虚拟环境,而不是系统 Python。
PYTHON_BIN="${PYTHON_BIN:-python3}"
DMG_BACKGROUND="$STAGE/dmg-background.tiff"

# 每个包:文件名后缀 | 架构集 | 出哪些格式 | dmg 卷名
# GitHub 的附件列表按文件名字母序排,后缀要让它排成 Apple 芯片、Intel、两者兼容。改名连同 release.yml、prebuilt.py、
# cask、官网一起改(docs/releasing.md「附件文件名」,见 15 章决策 217)。
# 主包放前面 —— 它是绝大多数人要下的那个,日志里先出现更顺眼;兼容包放最后。
VARIANTS=(
  "-apple-silicon|arm64|zip tar.xz dmg|Lyrimuse"
  "-intel|x86_64|zip tar.xz dmg|Lyrimuse (Intel)"
  "-universal|arm64 x86_64|dmg|Lyrimuse (Universal)"
)
# LYRIMUSE_PACKAGE_VARIANTS=arm 只编、只打主包(arm64),给另一台 Apple Silicon 测试用;发版不设,三个都打。
case "${LYRIMUSE_PACKAGE_VARIANTS:-}" in
  "") ;;
  arm) VARIANTS=("${VARIANTS[0]}") ;;
  *) echo "LYRIMUSE_PACKAGE_VARIANTS 只认 arm,收到: $LYRIMUSE_PACKAGE_VARIANTS" >&2; exit 1 ;;
esac
# tar.xz 用 xz 命令行压(系统不带,Homebrew 的 xz;release.yml 缺了会先装)。先查,别等构建完才发现。
XZ_BIN="$(command -v xz || true)"
if [ -z "$XZ_BIN" ] || ! "$XZ_BIN" --version >/dev/null 2>&1; then
  echo "!! 找不到 xz(tar.xz 要用):brew install xz" >&2
  exit 1
fi

# 发布包里必须有的组件,路径相对 Lyrimuse.app/Contents/。下面的架构闸和签名校验只看包里**已有**的文件,
# 整件没打进包时一道都不会响;media-control 在 build.sh 里找不到只警告、照常出包(给本地构建用),缺了它
# 只剩 Apple Music 和 Spotify 读得到。build.sh 往包里加新的必备组件时,这里一起加。
REQUIRED_EXECUTABLES=(
  "Resources/lyrimuse-engine"
  "Resources/lyrimuse-plugin-host"
  "Resources/lyrics-translate"
  "Resources/lyrics-romanize"
  "Resources/lyrics-translate-bergamot"
  "Resources/player-reader"
  "Resources/media-control/bin/media-control"
)
REQUIRED_CONTENTS=(
  "Resources/media-control/lib/media-control/mediaremote-adapter.pl"
  "Resources/media-control/Frameworks/MediaRemoteAdapter.framework"
  "Resources/nowplaying-clients/libnowplaying-clients.dylib"
  "Resources/nowplaying-clients/nowplaying-clients.pl"
  "Resources/zh-hans.lproj/Localizable.strings"
  "Resources/zh-hant.lproj/Localizable.strings"
  "Resources/en.lproj/Localizable.strings"
  "Resources/zh-hans.lproj/InfoPlist.strings"
  "Resources/zh-hant.lproj/InfoPlist.strings"
  "Resources/en.lproj/InfoPlist.strings"
  "Resources/THIRD_PARTY_LICENSES"
  "Resources/CHANGELOG.md"
  "Resources/release-notes/ja.json"
  "Resources/FestivalDockIcon-christmas.png"
  "Resources/FestivalDockIcon-newyear.png"
  "Resources/FestivalDockIcon-springfestival.png"
  "Resources/FestivalDockIcon-valentine.png"
  "Resources/FestivalDockIcon-halloween.png"
  "Resources/FestivalDockIcon-aprilfools.png"
  "Resources/FestivalDockIcon-midautumn.png"
  "Resources/FestivalDockIcon-worldmusicday.png"
  "Frameworks/Sparkle.framework"
)

# 实时活动的附加件(LiveActivity/build.sh)。本机没有 27.3 的 SDK 时包里没有它们,只提醒;release.yml 设 LYRIMUSE_LIVE_ACTIVITY=require,
# 缺了就拒绝打包。Intel 包不放,多出来也算错。
LIVE_ACTIVITY_CONTENTS=(
  "PlugIns/LyricsActivity.appex/Contents/MacOS/LyricsActivity"
  "PlugIns/LyricsActivity.appex/Contents/Resources/LyrimuseWave.ttf"
  "PlugIns/LyricsActivity.appex/Contents/Resources/LyrimuseWaveSoft.ttf"
  "Frameworks/LyrimuseLiveActivity.bundle/Contents/MacOS/LyrimuseLiveActivity"
)
# live_activity_problems <app> <期望架构>:一行一个打印不对的地方。
live_activity_problems() {
  local app="$1" want="$2" rel present=0
  for rel in "${LIVE_ACTIVITY_CONTENTS[@]}"; do
    if [ -s "$app/Contents/$rel" ]; then present=$((present + 1)); fi
  done
  case " $want " in
    *" arm64 "*)
      if [ "$present" = "${#LIVE_ACTIVITY_CONTENTS[@]}" ]; then return 0; fi
      if [ "$present" = 0 ] && [ "${LYRIMUSE_LIVE_ACTIVITY:-}" != require ]; then
        echo "    ⚠ 包里没有实时活动附加件" >&2
        return 0
      fi
      echo "实时活动附加件不齐(${present}/${#LIVE_ACTIVITY_CONTENTS[@]})" ;;
    *)
      if [ "$present" != 0 ]; then echo "Intel 包里不该有实时活动附加件"; fi ;;
  esac
}

# missing_contents <app>:一行一个打印缺的必备组件,齐全时什么都不打印。
missing_contents() {
  local app="$1" rel
  for rel in "${REQUIRED_EXECUTABLES[@]}"; do
    { [ -f "$app/Contents/$rel" ] && [ -x "$app/Contents/$rel" ]; } || echo "$rel(缺或不可执行)"
  done
  for rel in "${REQUIRED_CONTENTS[@]}"; do
    [ -e "$app/Contents/$rel" ] || echo "$rel"
  done
}

# media-control 照 CI 取钉住的 arm64_sonoma bottle(minos 14.0),不用本机 brew 那份:brew 按本机系统挑 bottle,macOS 26 起是
# arm64_tahoe(minos 26.0),旧系统上 QQ 音乐那一路起不来。x86_64 那半边由 build.sh 用同一个脚本取 sonoma。
# 外面已经设了 LYRIMUSE_MEDIA_CONTROL_PREFIX(release.yml)就用它,下面的发版闸照样查 minos。见 15 章决策 111。
if [ -z "${LYRIMUSE_MEDIA_CONTROL_PREFIX:-}" ]; then
  LYRIMUSE_MEDIA_CONTROL_PREFIX="$(./scripts/fetch-media-control.sh arm64_sonoma "$STAGE/media-control")"
  export LYRIMUSE_MEDIA_CONTROL_PREFIX
fi

# arch_problems <app> <期望架构集>:一行一个打印架构不对的 Mach-O,全对时什么都不打印。两个方向都查:缺一种、多一种都算。
# 清单按文件头认 Mach-O(scripts/macho-files.py,跟 lipo 认得的同一批),不看执行位。
arch_problems() {
  local app="$1" want="$2" machos f archs a
  machos="$(/usr/bin/python3 scripts/macho-files.py "$app")"
  if [ -z "$machos" ]; then echo "一个 Mach-O 都没找到"; return 0; fi
  while IFS= read -r f; do
    archs="$(lipo -archs "$f" 2>/dev/null || true)"
    if [ -z "$archs" ]; then echo "${f#"$app"/}(读不出架构)"; continue; fi
    for a in $want; do
      case " $archs " in *" $a "*) ;; *) echo "${f#"$app"/}(缺 $a)" ;; esac
    done
    for a in $archs; do
      case " $want " in *" $a "*) ;; *) echo "${f#"$app"/}(多余 $a)" ;; esac
    done
  done <<< "$machos"
}

# app_of <后缀>:这个包的 .app 在暂存目录里的位置。
app_of() { echo "$STAGE/$1/Lyrimuse.app"; }

# 只编一次。三个都打时编两种架构都有的那份,它就是兼容包;另外两份从它切。
echo "==> building"
if [ "${#VARIANTS[@]}" -gt 1 ]; then
  built="$(app_of -universal)"
  build_args=(--universal --dest "$built")
  DSYM_BUILT="$ROOT/.build/dsym/dest/arm64-x86_64"
else
  built="$(app_of -apple-silicon)"
  build_args=(--dest "$built")
  DSYM_BUILT="$ROOT/.build/dsym/dest/arm64"
fi
./build.sh "${build_args[@]}" > "$STAGE/build.log" 2>&1 || {
  echo "!! build.sh 失败,日志尾部:" >&2; tail -20 "$STAGE/build.log" >&2; exit 1
}
# 切片是拿来的还是现编的、各段编了多久;完整日志随暂存目录删掉。
/usr/bin/grep -E '^    (切片|用时|  [<>]) ' "$STAGE/build.log" || true

echo "==> checking variants"
VERSION=""
for v in "${VARIANTS[@]}"; do
  IFS='|' read -r suffix want _formats _volname <<< "$v"
  label="$suffix"
  echo "--> $label [$want]"
  app="$(app_of "$suffix")"
  if [ ! -d "$app" ]; then ./scripts/thin-app.sh "$built" "$want" "$app"; fi
  # 版本号从**构建产物自己的 Info.plist** 里读,不从参数拿 —— 打的就是这个包,它自称什么
  # 版本就是什么版本。顺带能抓住"忘了设 LYRIMUSE_VERSION":那样会照实打出 v1.0.0,一眼看得
  # 出不对,而不是发一个标错版本的包。
  ver="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
  [ -n "$ver" ] || { echo "!! 读不出 CFBundleShortVersionString" >&2; exit 1; }
  if [ -z "$VERSION" ]; then VERSION="$ver"; elif [ "$VERSION" != "$ver" ]; then
    echo "!! 几个包的版本号不一致($VERSION vs $ver)" >&2; exit 1
  fi

  # 发布闸门:必备组件一件不少(清单见 REQUIRED_EXECUTABLES / REQUIRED_CONTENTS)。排在架构闸前面:缺了整件,
  # 架构闸不会响。
  missing="$(missing_contents "$app"; live_activity_problems "$app" "$want")"
  if [ -n "$missing" ]; then
    echo "!! $label 包里缺必备组件,拒绝打包:" >&2
    sed 's/^/     /' <<< "$missing" >&2
    exit 1
  fi

  # 发布闸门:架构不符是**硬失败**,不像 build.sh 那样只打警告 —— 发布不可撤回,唯一可靠的拦法
  # 是"打包这步过不去"。两个方向都查:主包多带一份 x86_64 就会触发那条 macOS 告警;Intel 包混进 arm64 是白占体积,
  # 混成只有 arm64 就打不开;兼容包少一半,在另一种芯片上要么打不开、要么少功能。
  bad="$(arch_problems "$app" "$want")"
  if [ -n "$bad" ]; then
    echo "!! $label 架构与期望[$want]不符,拒绝打包:" >&2
    sed 's/^/     /' <<< "$bad" >&2
    exit 1
  fi
  # 发布闸门:主执行文件 LC_BUILD_VERSION 里的 sdk 必须 >= 26。macOS 26 起系统按这个字段
  # 决定给不给 App 上液态玻璃,写小了整个 App 被按改版前的外观渲染,**而且不报任何错** ——
  # `#available(macOS 26.0, *)` 照样为真、`.glassEffect` 照样调用,只是系统不给画。
  #
  # 它跟部署目标是两回事:minos 仍然是 14.0,所以 macOS 14/15 上 #available 为假、自然
  # 退回改版前的外观。这道闸管的是"新系统上该有玻璃",不会把旧系统挡在门外。
  #
  # 为什么需要闸:SwiftPM 的新构建系统往这个字段写的是部署目标而不是真实 SDK 版本
  # (见 build.sh 的 stamp_sdk_version),一次工具链升级就能让它悄悄变回去 —— 而发布不可
  # 撤回,跟上面那条架构闸是同一个道理。
  sdk_field="$(vtool -show-build "$app/Contents/MacOS/lyrimuse" | awk '/^ *sdk /{print $2; exit}')"
  sdk_major="${sdk_field%%.*}"
  case "$sdk_major" in
    ''|*[!0-9]*) echo "!! $label 读不出 sdk 字段(拿到「${sdk_field}」),拒绝打包" >&2; exit 1 ;;
  esac
  if [ "$sdk_major" -lt 26 ]; then
    echo "!! $label 的 sdk 字段是 $sdk_field(<26)——这样发出去在 macOS 26+ 上没有液态玻璃,拒绝打包" >&2
    exit 1
  fi
  # 发布闸门:主程序弱导入的系统符号只许白名单里那几个,自己编的 Mach-O 和随包 media-control 的 minos 不高于
  # LSMinimumSystemVersion(脚本头注写了为什么)。
  ../scripts/check-release-binaries.sh "$app"
  # 发布闸门:包里的引擎拉得起包里的 plugin-host,握手、沙箱复核、加载脚本都过。build.sh 那一遍只警告;签名方式让它
  # 套不上沙箱时只有这里拦得住。三个包都真跑,Intel 包经 Rosetta 跑;机器上没装 Rosetta 时(退出码 3)打 tag 照样拦,
  # 本机打包只警告。
  plugin_host_check=0
  ./scripts/check-plugin-host.sh "$app" || plugin_host_check=$?
  if [ "$plugin_host_check" = 3 ] && [ "${LYRIMUSE_REQUIRE_STABLE_SIGNATURE:-}" != 1 ]; then
    echo "    ⚠ $label 在这台机器上跑不起来(没装 Rosetta?),plugin-host 没验" >&2
  elif [ "$plugin_host_check" != 0 ]; then
    exit 1
  fi
  # 签名也验一遍 —— 签名一坏,用户那边表现成"打开就闪退",发出去才发现代价太大。
  codesign -v --deep --strict "$app"
  # 发布闸门:签名要求必须是「identifier + 证书根」,不能是 cdhash。ad-hoc 签名的要求是一条 cdhash,
  # 用户每次更新后 TCC 里的辅助功能 / 自动化 / 完全磁盘访问授权都对不上、勾亮着却失效;而证书那头
  # 缺了(Secret 过期、导入失败)build.sh 会静默退回 ad-hoc,所以只能在这里拦。
  # LYRIMUSE_REQUIRE_STABLE_SIGNATURE=1 时硬失败(release.yml 打 tag 时设),否则只警告。
  # App 本体和引擎都查,两者的签名要求保持一致:引擎读播放器容器用的完全磁盘访问记在 App 名下
  # (系统按它所在的 App 包认)。
  for signed in "$app" "$app/Contents/Resources/lyrimuse-engine"; do
    req="$(codesign -d -r- "$signed" 2>&1 | awk '/designated =>/{sub(/.*designated => /,""); print; exit}')"
    case "$req" in
      *"certificate root"*) ;;
      *)
        if [ "${LYRIMUSE_REQUIRE_STABLE_SIGNATURE:-}" = 1 ]; then
          echo "!! $label ${signed#"$STAGE"/} 的签名要求不是固定证书(拿到「${req}」),拒绝打包" >&2
          exit 1
        fi
        echo "    ⚠ ${signed#"$STAGE"/} 是 ad-hoc 签名:用户更新后系统授权会失效(发布构建会在这里失败)" >&2
        ;;
    esac
  done
  echo "    架构与签名校验通过"
done

rm -rf "$DIST"
mkdir -p "$DIST"

human_size() {
  /usr/bin/python3 -c "import sys;n=int(sys.argv[1]);print(f'{n/1048576:.2f} MB' if n>=1048576 else (f'{n/1024:.1f} KB' if n>=1024 else f'{n} B'))" "$(stat -f %z "$1")"
}

# verify_archive <label> <归档> <期望架构集>:把刚打好的归档解到临时目录,对解出来的那份重新验一遍签名、每个 Mach-O 的
# 架构和旧名 collector 符号链接。上面的闸验的是打包前的 .app,归档这一步把符号链接拆成实体或丢了文件时,解出来的
# 包签名封不上、Sparkle 装上就打不开 —— 这一步之后再没有别的闸。按扩展名选解包方式:.tar.xz 跟 Sparkle 一样把数据
# 从标准输入灌进 /usr/bin/tar -zxC,.zip 用 ditto(Homebrew cask 装的是它),.dmg 只读挂载后拷出来(跟用户拖进
# 应用程序一样)。
verify_archive() {
  local label="$1" archive="$2" want="$3" out bad
  out="$(mktemp -d "$STAGE/verify.XXXXXX")"
  case "$archive" in
    *.tar.xz) /usr/bin/tar -zxC "$out" < "$archive" ;;
    *.zip) ditto -x -k "$archive" "$out" ;;
    *.dmg) copy_from_dmg "$archive" "$out" || return 1 ;;
    *) echo "!! verify_archive 不认识的归档格式:$archive" >&2; return 1 ;;
  esac
  if [ ! -d "$out/Lyrimuse.app" ]; then
    echo "!! $label $(basename "$archive") 解开后没有 Lyrimuse.app" >&2; return 1
  fi
  if ! codesign -v --deep --strict "$out/Lyrimuse.app"; then
    echo "!! $label $(basename "$archive") 解开后签名校验不过" >&2; return 1
  fi
  bad="$(arch_problems "$out/Lyrimuse.app" "$want")"
  if [ -n "$bad" ]; then
    echo "!! $label $(basename "$archive") 解开后架构与期望[$want]不符:" >&2
    sed 's/^/     /' <<< "$bad" >&2
    return 1
  fi
  if [ ! -L "$out/Lyrimuse.app/Contents/Resources/collector" ]; then
    echo "!! $label $(basename "$archive") 解开后 Resources/collector 不是符号链接" >&2; return 1
  fi
  rm -rf "$out"
}

# copy_from_dmg <dmg> <目录>:挂到临时目录(不在 Finder 里露面)、拷出 Lyrimuse.app、卸载。刚打好的镜像偶尔被 Spotlight
# 占着,挂载和卸载都多试几次。
copy_from_dmg() {
  local dmg="$1" out="$2" mount attached="" try
  mount="$(mktemp -d "$STAGE/mount.XXXXXX")"
  for try in 1 2 3 4 5; do
    if hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet; then attached=1; break; fi
    sleep "$((try * 2))"
  done
  if [ -z "$attached" ]; then echo "!! $(basename "$dmg") 挂载不上" >&2; return 1; fi
  if [ -d "$mount/Lyrimuse.app" ]; then ditto "$mount/Lyrimuse.app" "$out/Lyrimuse.app"; fi
  for try in 1 2 3 4 5; do
    if hdiutil detach "$mount" -quiet; then rmdir "$mount"; return 0; fi
    sleep "$((try * 2))"
  done
  hdiutil detach "$mount" -force -quiet
}

# pack_dsyms <架构> <输出 zip>:build.sh --dest 剥符号前存下的 dSYM(.build/dsym/dest/<架构集>/)里这一种架构的那一半打成
# 一个 zip,里面是 <架构>/<可执行文件>.dSYM。用户发来的崩溃报告要靠同一次构建的 dSYM 还原,事后重编出来的 UUID 对不上;
# 所以先核对它跟每个含这种架构的包里那三个可执行文件 UUID 一致,对不上就不出包。见 15 章决策 33、42。
pack_dsyms() {
  local arch="$1" out="$2" dir rel name dwarf dsym_uuid bin_uuid v suffix want _rest app reloc
  dir="$STAGE/dsym/$arch"
  rm -rf "$dir"; mkdir -p "$dir"
  for rel in MacOS/lyrimuse Resources/lyrics-translate Resources/lyrics-romanize; do
    name="$(basename "$rel")"
    ditto "$DSYM_BUILT/$name.dSYM" "$dir/$name.dSYM"
    dwarf="$dir/$name.dSYM/Contents/Resources/DWARF/$name"
    if [ "$(lipo -archs "$dwarf")" != "$arch" ]; then
      lipo -thin "$arch" "$dwarf" -output "$dwarf.thin"
      mv "$dwarf.thin" "$dwarf"
    fi
    # dsymutil 按架构存的重定位表,只留这一种(目录名 arm64 写作 aarch64)。
    for reloc in "$dir/$name.dSYM/Contents/Resources/Relocations"/*; do
      case "$arch/$(basename "$reloc")" in
        arm64/aarch64|x86_64/x86_64|*/\*) ;;
        *) rm -rf "$reloc" ;;
      esac
    done
    dsym_uuid="$(dwarfdump --uuid "$dir/$name.dSYM" 2>/dev/null | awk '{print $2, $3}')"
    for v in "${VARIANTS[@]}"; do
      IFS='|' read -r suffix want _rest <<< "$v"
      case " $want " in *" $arch "*) ;; *) continue ;; esac
      app="$(app_of "$suffix")"
      bin_uuid="$(dwarfdump --uuid --arch "$arch" "$app/Contents/$rel" | awk '{print $2, $3}')"
      if [ -z "$bin_uuid" ] || [ "$bin_uuid" != "$dsym_uuid" ]; then
        echo "!! $suffix 里 $name 的 $arch 跟 dSYM 的 UUID 对不上(包里「${bin_uuid}」,dSYM「${dsym_uuid}」,目录 $DSYM_BUILT)" >&2
        return 1
      fi
    done
  done
  ditto -c -k --keepParent "$dir" "$out"
  rm -rf "$dir"
}

# show_size <dist 里的文件名>
show_size() { printf "    %-48s %s\n" "$1" "$(human_size "$DIST/$1")"; }

# pack_update_archive <架构> <app> <输出 tar.xz>:Sparkle 用的更新包。--no-mac-metadata:不带扩展属性和 ._ 文件,代码签名
# 不依赖它们;包内的符号链接(Sparkle.framework 的 Versions/Current、Resources/collector)按链接原样保留。
# 不出 .sha256:Sparkle 验的是 EdDSA 签名,没有别的消费者。见 15 章决策 34。
# 用 xz 命令行接管道:bsdtar 的 xz 选项设不了字典。一个包解开 110 MB 上下,超过 -9 的 64 MiB 窗口,主程序和罗马音助手里各链
# 一份的 LyrimuseCore 就压不到一起;字典给到 256 MiB,包再长一倍也装得下,解包内存只按包的实际大小占(约 110 MB)。
# x86_64 加 x86 BCJ 滤镜,arm64 用 lc=0,lp=2,pb=2(指令都是 4 字节对齐)。arm64 不用 ARM64 BCJ:要 liblzma 5.4,
# macOS 14 / 15 的系统 tar 未必解得开。各组参数的实测见 15 章决策 190。
pack_update_archive() {
  local arch="$1" app="$2" out="$3" filters
  case "$arch" in
    arm64) filters=(--lzma2=preset=9e,dict=256MiB,lc=0,lp=2,pb=2) ;;
    x86_64) filters=(--x86 --lzma2=preset=9e,dict=256MiB) ;;
    *) echo "!! 更新包只有单架构的,收到:$arch" >&2; return 1 ;;
  esac
  /usr/bin/tar --no-mac-metadata -cf - -C "$(dirname "$app")" Lyrimuse.app | "$XZ_BIN" -T1 "${filters[@]}" > "$out"
}

HAVE_DMGBUILD=""
if "$PYTHON_BIN" -c "import dmgbuild" >/dev/null 2>&1; then HAVE_DMGBUILD=1; fi

# make_dmg <卷名> <放着 Lyrimuse.app 的目录> <输出 dmg>:一次做三个镜像,Spotlight 抢着读刚挂上的卷时 hdiutil 偶尔报「资源忙」,
# 所以失败了重来,最多三次;每次的原因都打出来,三次都不行才让打包失败。
make_dmg() {
  local volname="$1" stage="$2" out="$3" try
  for try in 1 2 3; do
    rm -f "$out"
    if [ -n "$HAVE_DMGBUILD" ]; then
      if LYRIMUSE_DMG_APP="$stage/Lyrimuse.app" LYRIMUSE_DMG_VOLNAME="$volname" LYRIMUSE_DMG_BACKGROUND="$DMG_BACKGROUND" \
        "$PYTHON_BIN" -m dmgbuild -s "$ROOT/scripts/dmg_settings.py" "$volname" "$out" > "$STAGE/dmg.log" 2>&1; then return 0; fi
    elif hdiutil create -volname "$volname" -srcfolder "$stage" -fs HFS+ -format ULMO -ov "$out" > "$STAGE/dmg.log" 2>&1; then
      return 0
    fi
    echo "!! 第 $try 次做 $(basename "$out") 没成:$(tail -3 "$STAGE/dmg.log" | tr '\n' ' ')" >&2
    sleep "$((try * 10))"
  done
  return 1
}

echo "==> packaging"
for v in "${VARIANTS[@]}"; do
  IFS='|' read -r suffix want formats volname <<< "$v"
  label="$suffix"
  app="$(app_of "$suffix")"
  base="Lyrimuse-v$VERSION-macos$suffix"

  case " $formats " in *" zip "*)
    # zip 用 ditto 而不是 zip(1) —— Sparkle 的文档和它自己的打包脚本都用 ditto,因为它保留
    # 资源分叉、扩展属性和符号链接;zip(1) 会把 framework 里的符号链接拆成实体拷贝,进而破坏
    # 代码签名(build.sh 里嵌 Sparkle 时踩的是同一个坑)。--keepParent 让解压出来是
    # Lyrimuse.app 而不是散落的 Contents/。
    ditto -c -k --sequesterRsrc --keepParent "$app" "$DIST/$base.zip"
    # sha256 文件里只放基名不放绝对路径,跟已发布的那几个资产格式保持一致
    # (`shasum -a 256 <basename>` 的原样输出),这样用户在同一目录里 `shasum -c` 能直接过。
    (cd "$DIST" && shasum -a 256 "$base.zip" > "$base.zip.sha256")
    verify_archive "$label" "$DIST/$base.zip" "$want"
    show_size "$base.zip"
    show_size "$base.zip.sha256"
    ;;
  esac

  case " $formats " in *" tar.xz "*)
    pack_update_archive "$want" "$app" "$DIST/$base.tar.xz"
    verify_archive "$label" "$DIST/$base.tar.xz" "$want"
    show_size "$base.tar.xz"
    ;;
  esac

  # dmg:优先用 dmgbuild 出"带背景图、图标摆好位置"的窗口,拿不到 dmgbuild 就退回
  # 纯 hdiutil。
  #
  # 之前这里写的是"美化窗口需要挂可写镜像再用 AppleScript 让 Finder 设窗口
  # bounds 和图标坐标,那是有副作用的 GUI 自动化,故意不做"。这个前提对 dmgbuild 不成立:
  # 它自己实现了 .DS_Store 的格式、直接写进镜像,全程不启动 Finder。所以"不驱动 Finder"
  # 这条底线保住了,美化也能做。
  #
  # 退回路径保留而不是硬性要求装 dmgbuild:出 DMG 这件事本身不该因为少一个 Python 包
  # 就整个失败,而且两条路径的产物在功能上完全等价(同样的 HFS+/ULMO、同样的 app +
  # Applications 替身),差的只是观感。
  #
  # -format ULMO = 只读 + LZMA 压缩,比 UDZO(zlib)小约三成,macOS 10.15 起能挂(部署目标 14,见 15 章
  # 决策 33);-fs HFS+ 而不是 APFS,HFS+ 的
  # 只读压缩镜像兼容面最宽,对一份只用来拖一次的镜像没理由挑 APFS。
  #
  # dmg 本身不签名:这个项目通篇 ad-hoc 签名、没有公证(见 README),给镜像盖一个 ad-hoc 签名
  # 不会改变用户那边任何行为 —— 下载下来照样带 com.apple.quarantine,拖进 /Applications 的
  # app 会继承这个标记,还是要做 README 里那一次 xattr。与其造成"这个 dmg 是签过的"的错觉,
  # 不如保持跟 zip 一致的诚实状态。
  # 卷名区分开(VARIANTS 最后一列):几份镜像同名时,同时挂载会被系统加后缀成 "Lyrimuse 1",看不出哪份是哪份。
  dmgstage="$STAGE/dmg$suffix"
  rm -rf "$dmgstage"; mkdir -p "$dmgstage"
  ditto "$app" "$dmgstage/Lyrimuse.app"

  if [ -n "$HAVE_DMGBUILD" ]; then
    if [ ! -f "$DMG_BACKGROUND" ]; then
      # 背景图现生成(见那个脚本开头:图形用代码描述比塞一张二进制设计稿进仓库更好审阅)。
      swift "$ROOT/scripts/make_dmg_background.swift" "$DMG_BACKGROUND"
    fi
  else
    echo "    (没装 dmgbuild,退回纯 hdiutil:产物功能一样,只是没有背景图和图标摆位)"
    ln -s /Applications "$dmgstage/Applications"
  fi
  make_dmg "$volname" "$dmgstage" "$DIST/$base.dmg"

  rm -rf "$dmgstage"
  verify_archive "$label" "$DIST/$base.dmg" "$want"
  show_size "$base.dmg"
done

# 崩溃符号一种架构一份,三个包共用(同一批切片,UUID 在 pack_dsyms 里逐个包核对)。
for arch in arm64 x86_64; do
  if [ "$arch" = arm64 ]; then name="symbols-for-crash-reports-v$VERSION-arm64.zip"; else name="symbols-for-crash-reports-v$VERSION-intel.zip"; fi
  if [ "$arch" = x86_64 ] && [ "${#VARIANTS[@]}" -eq 1 ]; then continue; fi
  pack_dsyms "$arch" "$DIST/$name"
  show_size "$name"
done

echo
echo "==> 资产已就绪。appcast、签名与发布由 release.yml 在打 tag 时完成;Homebrew cask 用 CI 发布的"
echo "    .sha256 资产更新(本地包的哈希跟 CI 的不同)。完整步骤见 docs/releasing.md。"
FINISHED=1
