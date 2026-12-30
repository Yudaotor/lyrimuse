#!/usr/bin/env bash
# 重建桌面歌词悬浮窗 App，打包成 .app 装进 /Applications。LSUIElement 让它运行期间不占 Dock/Cmd-Tab，
# 图标可以从 Finder 双击启动、拖进 Dock 当启动器用。这是用户随时可能
# 主动 Cmd-Q 退出的前台 GUI 工具，不是 KeepAlive 常驻服务——"重启"这一步只是"如果当前有
# 实例在跑就杀掉旧的、拉起新构建的"，不碰开机启动的 LaunchAgent 配置(那是用户在 App 菜单
# 里自己控制的开关，见 Settings/LoginItemManager.swift)。
#
# 用法:
#   ./build.sh                构建本机架构 + 装到 /Applications + 重启(如果当前有实例在跑)
#   ./build.sh --universal    构建 arm64 + x86_64 两种架构都有的包
#   ./build.sh --no-restart   只构建,不重启
#   ./build.sh --dest <路径>  组装到指定路径而不是 /Applications(隐含 --no-restart),给 package.sh 用
#   ./build.sh --ci-sdk       按正式版的编法装机:release 配置,sdk 字段写成最新正式版里的值
#                             (scripts/ci-sdk-version.sh 读),复现只在正式版出现的 linked-on-or-after 行为
#   ./build.sh --ci-sdk=26.5  同上,sdk 版本直接给定
#   ./build.sh --slices <架构> <绝对路径>   只把这一种架构的程序和 dSYM 编进这个目录,不组装、不签名、不装。发布时另一台机器先编好一半,
#                             打包那台设 LYRIMUSE_SLICES_DIR=<上一层目录> 拿来用(scripts/slices.sh,15 章决策 212)
#
# 不带参数的普通装机,编译段先送另一台机器($LYRIMUSE_REMOTE_BUILD,默认 ~/.claude/bin/mbp-run,没有这个文件就不送),取回来的
# 五个程序在本机组装、签名、安装;没编成就照旧在本机编。这次要在本机编:LYRIMUSE_MBP=0 ./build.sh。见 15 章决策 194。
#
# --ci-sdk 装上的包会在输出和 .build/build.sh.last-install(kind=ci-sdk)里标明,排队中的普通装机不会合并到它上面;
# 换回日常的包再跑一次不带参数的 ./build.sh。见 14 章决策 192「本机验发版行为」。
#
# 发布包分成三份(打包见 package.sh),都从 `--universal --dest` 编出来的这一份来:
#   - Apple 芯片包只含 arm64:包里一旦含 x86_64 代码,macOS 27 会弹"需要更新 App —— 此版本包含的一个组件无法在下个
#     主要版本 macOS 28 中打开"(macOS 28 移除 Rosetta)。这条告警会打在**多数用户**(Apple 芯片)脸上,而
#     App 本身没有问题 —— 对一个开源项目来说,看着像已废弃比少支持一批老机器更伤。
#   - Intel 包只含 x86_64:cask 只写 `depends_on macos: :sonoma`、appcast 只写 minimumSystemVersion,两个都不管架构,
#     只发 arm64 的话 Intel Mac 上装得上、打开直接失败。
#   - 兼容包两种都有:只给手动下载,不进 appcast。
# appcast 里主包那条 item 带子元素 <sparkle:hardwareRequirements>arm64</...> —— Sparkle 在 Intel 客户端上会判定该条
# 不适用而跳过(见 SPUAppcastItemStateResolver.isArm64HardwareRequirementOK),接着取 Intel 那条;进程经 Rosetta 跑时
# 算 Apple 芯片,取主包那条。
# 默认只编本机架构;发布包由 package.sh 显式带 --universal,不依赖谁记得传参数。
set -euo pipefail

cd "$(dirname "$0")" # lyrimuse/

APP_NAME="Lyrimuse"

# 这次请求的时刻、是不是一次不带参数的普通装机:排队合并要用(见下面 coalesce_if_installed),必须在排队之前记。
BUILD_REQUESTED_AT="$(/usr/bin/python3 -c 'import time; print("%.3f" % time.time())')"
PLAIN_INSTALL=1
if [ "$#" -gt 0 ]; then PLAIN_INSTALL=0; fi
for v in LYRIMUSE_SIGN_ID LYRIMUSE_VERSION LYRIMUSE_NO_SOURCE_SNAPSHOT LYRIMUSE_SLICES_DIR LYRIMUSE_MEDIA_CONTROL_PREFIX LYRIMUSE_RELEASE_BUILD LYRIMUSE_LIVE_ACTIVITY LYRIMUSE_LIVE_ACTIVITY_DIR; do
  if [ -n "${!v:-}" ]; then PLAIN_INSTALL=0; fi
done
# Swift 编法:普通装机用调试配置加 -O(逐文件优化、增量多核,改一个文件不再整个模块重编);带参数的(package.sh 打发布包)、
# 设了上面任一构建变量的(LYRIMUSE_RELEASE_BUILD=1 专为本机要发布编法时用)照旧 release 整模块优化。见 15 章决策 79。
SWIFT_CONFIG=release
SWIFT_OPT_ARGS=()
if [ "$PLAIN_INSTALL" = 1 ]; then
  SWIFT_CONFIG=debug
  SWIFT_OPT_ARGS=(-Xswiftc -O)
fi

# 同一时刻只跑一个 build.sh。多个会话共用这棵工作树,每次都会装进 /Applications 并重启 App;两次同时跑
# 会互相拆掉对方的暂存包、或者重启到对方装了一半的版本。后到的一次在这里原地排队,会话之间不用互相询问
# 「能不能装 / 装好没有」。mkdir 是原子的;锁里记着持有者 pid,持有者已经不在了(被 SIGKILL,EXIT trap
# 没跑)就接管。锁放在全机共用的 ~/Library/Caches 下,不放工作树的 .build:同一个仓库另开的工作树(git worktree)
# 各有自己的 .build,锁跟着工作树走的话两边能同时装机。建不了那个目录时仍放 .build。
BUILD_LOCK="$PWD/.build/build.sh.lock"
if mkdir -p "$HOME/Library/Caches" 2>/dev/null; then
  BUILD_LOCK="$HOME/Library/Caches/lyrimuse-build.sh.lock"
fi
# 上一次全部成功的普通装机:源码快照拍下的时刻、装进 /Applications 的那个包(inode)。排队合并用。
LAST_INSTALL="$PWD/.build/build.sh.last-install"
# 剥符号之前存下的 dSYM(见下面合并 Swift 切片之后那段)。在工作树里,不在源码快照里。
DSYM_ROOT="$PWD/.build/dsym"
# 工作树当前提交,记进 dSYM 留存的 info.txt;编译在源码快照里,那里不是 git 仓库,要在这里先取。
SOURCE_HEAD="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
SOURCE_ROOT="$(cd .. && pwd)"
mkdir -p "$PWD/.build"

# 排队合并:上一次普通装机的源码快照如果拍在这次请求之后,这次请求之前写好的改动它都编进去了;那个包还在
# /Applications(inode 没变)、App 也在跑,就直接用它,打一行「不再编」和正在跑的 pid、退出 0。排队时每轮都看
# (排在前面的那次一装好就走,不用等抢到锁),拿到锁之后再看一次。只认两边都是普通装机;LYRIMUSE_BUILD_NO_COALESCE=1 关掉。
# 记录在下一次装机开编时不删:换包之后 inode 对不上,旧记录自然不再算数;中途失败没换包,旧记录说的仍是正在跑的那一版。
coalesce_if_installed() {
  if [ "$PLAIN_INSTALL" != 1 ] || [ -n "${LYRIMUSE_BUILD_NO_COALESCE:-}" ] || [ ! -f "$LAST_INSTALL" ]; then
    return 0
  fi
  # 记录里的 kind 缺省按普通装机算;--ci-sdk 装的包不能顶替普通装机。
  case "$(sed -n 's/^kind=//p' "$LAST_INSTALL" 2>/dev/null || true)" in
    ""|plain) ;;
    *) return 0 ;;
  esac
  local app="/Applications/${APP_NAME}.app" last_snapshot_at last_pid last_bundle_ino current_bundle_ino running_pid
  last_snapshot_at="$(sed -n 's/^snapshot_at=//p' "$LAST_INSTALL" 2>/dev/null || true)"
  last_pid="$(sed -n 's/^pid=//p' "$LAST_INSTALL" 2>/dev/null || true)"
  last_bundle_ino="$(sed -n 's/^bundle_ino=//p' "$LAST_INSTALL" 2>/dev/null || true)"
  current_bundle_ino="$(stat -f %i "$app" 2>/dev/null || true)"
  running_pid="$(pgrep -f "^$app/Contents/MacOS/lyrimuse" 2>/dev/null | tr '\n' ' ' || true)"
  if [ -n "$last_snapshot_at" ] && [ -n "$running_pid" ] && [ -n "$last_bundle_ino" ] \
      && [ "$last_bundle_ino" = "$current_bundle_ino" ] \
      && awk -v a="$last_snapshot_at" -v b="$BUILD_REQUESTED_AT" 'BEGIN { exit !(a > b) }'; then
    echo "==> 不再编:排队期间 build.sh(pid ${last_pid:-?})已经装好一版,它的源码快照拍在这次请求之后,这次请求之前写好的改动都在里面"
    echo "==> 正在跑的 $APP_NAME 就是那一版,pid ${running_pid% }"
    CMUX_BUILD_RESULT="不再编,App pid ${running_pid% }"
    exit 0
  fi
}

# cmux 侧边栏:在 cmux 里跑时把当前阶段写成状态标签和进度条,结束时清掉并留一条结果日志。
# 不在 cmux 里、或 cmux 命令失败,都不影响构建。
cmux_ui() {
  if [ -n "${CMUX_WORKSPACE_ID:-}" ] && command -v cmux >/dev/null 2>&1; then
    cmux "$@" >/dev/null 2>&1 || true
  fi
}
cmux_stage() {
  cmux_ui set-status build "$2" --icon hammer --color "#A04000" --priority 80
  cmux_ui set-progress "$1" --label "$2"
}
CMUX_BUILD_RESULT=""
# 结果日志放后台:cmux log 一次要等两三秒,同步写会拖住退出,排队锁也要等它写完才放(EXIT trap 里它排在放锁前面)。
# 见 15 章决策 156。
cmux_build_done() {
  cmux_ui clear-status build
  cmux_ui clear-progress
  if [ "$1" = 0 ]; then
    cmux_ui log --level success --source build -- "build.sh 完成${CMUX_BUILD_RESULT:+:$CMUX_BUILD_RESULT}" </dev/null >/dev/null 2>&1 &
  else
    cmux_ui log --level error --source build -- "build.sh 失败(退出码 $1)" </dev/null >/dev/null 2>&1 &
  fi
}
trap 'cmux_build_done $?' EXIT
# 没设 trap 时 bash 收到 SIGTERM / SIGHUP 当场退出(EXIT trap 照跑、锁放掉),前台那条 swift build 成了孤儿,不持锁
# 接着往快照的 .build 里写,下一个排队的已经拿到锁开编。设成 exit:bash 等前台命令结束再退出、走 EXIT trap。见 15 章决策 119。
trap 'exit 143' TERM
trap 'exit 129' HUP
cmux_stage 0 "排队"

# 全机重活闸(../scripts/heavy-gate.sh):下面编译那一段跟提交校验共用,同一台机器同时最多两份;接管闸判陈旧也用它的
# heavy_gate_drop_stale_lock。只拿到 lyrimuse/ 这一层的源码树(没有 ../scripts)时不设闸,接管闸按持有者在不在判,
# 没写上持有者的(建了闸、还没写 owner 就被杀)跟完整版一样按建了一分钟判(见 15 章决策 159)。
if [ -f ../scripts/heavy-gate.sh ]; then
  . ../scripts/heavy-gate.sh
else
  heavy_gate_acquire() { :; }
  heavy_gate_release() { :; }
  heavy_gate_owner_pid() { sed -n 1p "$1/owner" 2>/dev/null || true; }
  heavy_gate_drop_stale_lock() {
    local pid
    pid="$(heavy_gate_owner_pid "$1")"
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -f "$1/owner"; rmdir "$1" 2>/dev/null || true; fi
    if [ -z "$pid" ] && [ -n "$(find "$1" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then rm -f "$1/owner"; rmdir "$1" 2>/dev/null || true; fi
  }
fi

# 接管陈旧锁:几个排队者同时判定陈旧时只能有一个去删。删之前在接管闸(另一个 mkdir 目录)里再读一遍锁,还是判定时
# 那一把才删:pid 没变;没写 pid 的,目录仍是一分钟前建的。不加闸时,后一个排队者会把前一个刚接管、刚建好的锁当成
# 陈旧锁删掉,两次装机同时拿着锁。闸被占着时返回 1。见 15 章决策 119。
# 闸里跟重活闸的令牌一样写 owner(pid、说明、开始时刻),持有者不在了(或 pid 已被复用)才算陈旧,活着的照等,不按闸建了
# 多久判;拿着闸时被 TERM / INT,EXIT trap 里放回。见 15 章决策 144。
BUILD_TAKEOVER_HELD=""
take_over_stale_build_lock() {
  local holder="$1" gate="$BUILD_LOCK.takeover" now
  if ! mkdir "$gate" 2>/dev/null; then
    heavy_gate_drop_stale_lock "$gate"
    return 1
  fi
  BUILD_TAKEOVER_HELD=1
  printf '%s\ntakeover\n%s\n' "$$" "$(date +%s)" > "$gate/owner" 2>/dev/null || true
  now="$(cat "$BUILD_LOCK/pid" 2>/dev/null || true)"
  if [ "$now" = "$holder" ] && { [ -n "$holder" ] || [ -n "$(find "$BUILD_LOCK" -maxdepth 0 -mmin +1 2>/dev/null)" ]; }; then
    rm -rf "$BUILD_LOCK"
  fi
  release_build_takeover_gate
}
# 只放自己拿着的接管闸(EXIT trap 里也调它,没拿着时什么都不做)。
release_build_takeover_gate() {
  local gate="$BUILD_LOCK.takeover"
  [ "$BUILD_TAKEOVER_HELD" = 1 ] || return 0
  BUILD_TAKEOVER_HELD=""
  if [ "$(heavy_gate_owner_pid "$gate")" = "$$" ]; then rm -f "$gate/owner"; fi
  rmdir "$gate" 2>/dev/null || true
}
trap 'cmux_build_done $?; release_build_takeover_gate' EXIT

# 排队有上限(15 章决策 121):等了 LYRIMUSE_BUILD_WAIT_MAX 秒(默认 3600,0 = 不限)还没轮到就报错退出(75),打出前面那次
# 跑了多久;每 60 秒打一行还在等。
# 一次性的排队提示按「在等什么」打:另一个 build.sh 在跑,或排队锁的持有者已经不在、接管闸被占着。等的东西变了
# (接管闸的持有者接管后自己拿到了锁、排着的接着等它装完;或前面那次被杀、接管闸正被占着)再打一次,不然只剩每 60 秒
# 那行,见 15 章决策 148。
BUILD_WAIT_MAX="${LYRIMUSE_BUILD_WAIT_MAX:-3600}"
build_wait_note() {
  local what="$1" holder="$2" since="$3" now age
  now="$(date +%s)"
  age=$((now - since))
  if [ "$BUILD_WAIT_MAX" -gt 0 ] 2>/dev/null && [ "$age" -ge "$BUILD_WAIT_MAX" ]; then
    echo "!! 等${what}等了 $age 秒(上限 LYRIMUSE_BUILD_WAIT_MAX=$BUILD_WAIT_MAX 秒),不等了。前面那次:pid ${holder:-?}" \
      "$(ps -o etime=,time=,command= -p "${holder:-0}" 2>/dev/null | cut -c1-120 || true)。它跑了很久、CPU 时间不涨多半是卡住了;" \
      "等得起就调大上限重跑" >&2
    exit 75
  fi
  if [ $((now - ${BUILD_WAIT_NOTED:-$since})) -ge 60 ]; then
    echo "==> 还在等$what(已等 $age 秒,前面那次 pid ${holder:-?})"
    BUILD_WAIT_NOTED="$now"
  fi
}
build_lock_noted=""
build_lock_since="$(date +%s)"
takeover_retry=0
while ! mkdir "$BUILD_LOCK" 2>/dev/null; do
  coalesce_if_installed
  holder="$(cat "$BUILD_LOCK/pid" 2>/dev/null || true)"
  stale=0
  if [ -n "$holder" ]; then
    # 只看 kill -0 不够:SIGKILL 留下的锁,pid 被别的进程复用后会一直当成有人拿着。见 15 章决策 123。
    case "$(ps -p "$holder" -o command= 2>/dev/null || true)" in
      *build.sh*) ;;
      *) stale=1 ;;
    esac
  elif [ -n "$(find "$BUILD_LOCK" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
    stale=1 # 建了目录、还没写进 pid 就被杀
  fi
  if [ "$stale" = 1 ]; then
    if take_over_stale_build_lock "$holder"; then
      takeover_retry=0
      continue
    fi
    # 接管闸平时只拿几毫秒:隔 0.1 秒再试一次,还被占着就跟排队一样每 2 秒试一次、看排队上限,别在这里空转。
    if [ "$takeover_retry" = 0 ]; then
      takeover_retry=1
      sleep 0.1
      continue
    fi
  fi
  if [ "$build_lock_noted" != "$stale" ]; then
    if [ "$stale" = 1 ]; then
      takeover_pid="$(heavy_gate_owner_pid "$BUILD_LOCK.takeover")"
      echo "==> 排队锁的持有者(pid ${holder:-?})已经不在,接管闸被 pid ${takeover_pid:-?} 占着,等它放回…"
    else
      echo "==> 另一个 build.sh 正在跑(pid ${holder:-?}),排队等它结束…"
    fi
    build_lock_noted="$stale"
  fi
  build_wait_note "另一个 build.sh 结束" "$holder" "$build_lock_since"
  sleep 2
done
echo $$ > "$BUILD_LOCK/pid"
# 只删自己的锁:锁里记的已经不是自己时,删掉的是别人正拿着的锁,下一个排队的会跟它同时装机。
release_build_lock() {
  heavy_gate_release
  if [ "$(cat "$BUILD_LOCK/pid" 2>/dev/null || true)" = "$$" ]; then rm -rf "$BUILD_LOCK"; fi
}
# 确认排队锁还在自己手里。锁目录没了(不核对持有者就删锁的旧版 build.sh 退出时删的)就重新拿回;已经被别的 build.sh
# 拿走就停下,别跟它同时用源码快照和 /Applications。参数是当前阶段,写进提示里。
ensure_build_lock() {
  local now
  now="$(cat "$BUILD_LOCK/pid" 2>/dev/null || true)"
  [ "$now" = "$$" ] && return 0
  if [ -z "$now" ] && mkdir "$BUILD_LOCK" 2>/dev/null; then
    echo $$ > "$BUILD_LOCK/pid"
    echo "==> 排队锁被删掉了,已重新拿回($1)"
    return 0
  fi
  echo "!! 排队锁已经不在这次 build.sh(pid $$)手里,现在记的是 pid ${now:-?}($1)。不装,等它结束后重跑 ./build.sh" >&2
  exit 1
}
trap 'cmux_build_done $?; release_build_lock' EXIT

NO_RESTART=0
UNIVERSAL=0
DEST=""
CI_SDK=0
CI_SDK_ARG=""
SLICES_ARCH=""
SLICES_OUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --no-restart) NO_RESTART=1 ;;
    --universal) UNIVERSAL=1 ;;
    --ci-sdk) CI_SDK=1 ;;
    --ci-sdk=*)
      CI_SDK=1
      CI_SDK_ARG="${1#--ci-sdk=}"
      ;;
    --dest)
      shift
      DEST="${1:-}"
      [ -n "$DEST" ] || { echo "!! --dest 需要一个路径" >&2; exit 2; }
      ;;
    --slices)
      SLICES_ARCH="${2:-}"
      SLICES_OUT="${3:-}"
      case "$SLICES_ARCH $SLICES_OUT" in
        "arm64 /"*|"x86_64 /"*) ;;
        *) echo "!! --slices 要写成 --slices <arm64|x86_64> <绝对路径>" >&2; exit 2 ;;
      esac
      [ ! -e "$SLICES_OUT" ] || { echo "!! $SLICES_OUT 已存在" >&2; exit 2; }
      shift 2
      ;;
    *) echo "!! 未知参数:$1(可用:--universal / --no-restart / --dest <路径> / --ci-sdk[=<版本>] / --slices <架构> <绝对路径>)" >&2; exit 2 ;;
  esac
  shift
done
if [ -n "$SLICES_ARCH" ] && { [ "$UNIVERSAL" = 1 ] || [ -n "$DEST" ] || [ "$CI_SDK" = 1 ]; }; then
  echo "!! --slices 不跟 --universal / --dest / --ci-sdk 一起用" >&2
  exit 2
fi
# 写进 Swift 二进制 sdk 字段的版本:默认本机 SDK;--ci-sdk 时取正式版的值。
STAMP_SDK="$(xcrun --show-sdk-version)"
CI_SDK_SOURCE=""
if [ "$CI_SDK" = 1 ]; then
  ci_sdk_line="$(./scripts/ci-sdk-version.sh ${CI_SDK_ARG:+"$CI_SDK_ARG"})" || {
    echo "!! --ci-sdk:取不到正式版的 sdk 版本" >&2
    exit 2
  }
  read -r STAMP_SDK CI_SDK_SOURCE <<< "$ci_sdk_line"
  echo "==> --ci-sdk:Swift 二进制的 sdk 字段写成 $STAMP_SDK(来源 $CI_SDK_SOURCE,本机 SDK $(xcrun --show-sdk-version)),release 配置编"
fi
if [ -n "$SLICES_ARCH" ]; then
  ARCHES="$SLICES_ARCH"
elif [ "$UNIVERSAL" = 1 ]; then
  ARCHES="arm64 x86_64"
else
  ARCHES="$(uname -m)"
fi

# 拿什么身份签。默认是 ad-hoc(`-`);发布构建由 release.yml 从 Secret 导入发布证书、经 LYRIMUSE_SIGN_ID 指定,
# package.sh 在打 tag 时拒收 ad-hoc 签名的包。
#
# 为什么要这个:ad-hoc 签名的「指定要求」就是一条光秃秃的 cdhash
# (`codesign -d -r-` → `designated => cdhash H"..."`),而 TCC 授权(辅助功能/自动化)存的正是这条要求。
# 二进制一重编 cdhash 就变,存的那条再也对不上 —— 用户看到的是「设置里的勾还亮着,App 却说没授权」,
# 每次 build.sh 之后都要手动把勾取消再勾上一遍(用户第 N 次撞上:「为什么我明明已经有授权了,
# 每次点击跳过广告还是会说让我去授权?」)。换成一张固定的自签名证书之后,要求变成
# `identifier "..." and certificate root = H"<证书>"` —— **跟二进制内容无关**,重编多少次授权都还在。
#
# 身份怎么来:本机 login 钥匙串里一张自签名的 Code Signing 证书(CN 见 DEV_SIGN_NAME),不入库、不进 CI、
# 不需要 sudo、不改系统信任设置(实测:不受信任的自签名证书照样能用来 codesign,`codesign -v` 也过 ——
# Gatekeeper 那一关本来就不靠它,这个 App 从来就没公证过)。没有这张证书(CI、别人的机器、证书被删)时
# 自动退回 `-`,行为跟改动前逐字相同。`LYRIMUSE_SIGN_ID=-` 可以显式强制 ad-hoc。
#
# 代价说清楚:换成证书之后,**任何**用这张证书签、且 identifier 相同的二进制都会继承已有的 TCC 授权
# (ad-hoc 那条是钉死到某一个二进制的)。这张私钥待在 login 钥匙串里、由系统按 ACL 管,只有 codesign
# 用得到;要更严格就把证书删掉,下次构建自动退回 ad-hoc。
DEV_SIGN_NAME="Lyrimuse Dev Signing"
SIGN_ID="${LYRIMUSE_SIGN_ID:-}"
if [ -z "$SIGN_ID" ]; then
  if security find-identity -p codesigning 2>/dev/null | grep -q "$DEV_SIGN_NAME"; then
    SIGN_ID="$DEV_SIGN_NAME"
  else
    SIGN_ID="-"
  fi
fi
if [ "$SIGN_ID" = "-" ]; then
  echo "==> codesign identity: ad-hoc(授权会在每次重装后失效,见脚本里这一段注释)"
else
  echo "==> codesign identity: $SIGN_ID"
fi
# --dest 是给打包用的:组装到别处就不该去碰用户正在跑的那个实例。
[ -n "$DEST" ] && NO_RESTART=1
# 单架构时直接拷,不套一层只含一个架构的 fat 文件(那种文件能跑,但没必要)。
# LC_BUILD_VERSION 的 sdk 字段必须是**真实的 SDK 版本**,不是部署目标。
#
# 这一步不能省,漏了不会报错,只会让整个 App 变回改版前的外观:macOS 26 起系统按这个
# 字段决定给不给 App 上液态玻璃,写成部署目标(14.0)就等于声明"我是按 macOS 14 SDK 编的",
# 于是设置页的玻璃卡片、玻璃按钮、GlassEffectContainer 全部按兼容模式渲染成普通控件 ——
# 代码里的 `#available(macOS 26.0, *)` 仍然为真、`.glassEffect` 照样调用,只是画不出来。
#
# 成因:SwiftPM 从 Swift 6.4 起默认换成 swiftbuild 构建系统,它往 sdk 字段写的是部署目标
# (旧的 native 构建系统写的是真实 SDK 版本)。最小复现:同一个 platforms: [.macOS(.v14)]
# 的包,swiftbuild 产出 `sdk 14.0`、native 产出 `sdk 27.0`。链接器的 -sdk_version 被新
# 构建系统忽略,所以只能构建后改写。
#
# 排在 codesign 之前:改写 Mach-O 会让已有签名失效。
stamp_sdk_version() {
  local sdkv minos tmp
  sdkv="$STAMP_SDK"
  for bin in "$@"; do
    [ -f "$bin" ] || continue
    minos="$(vtool -show-build "$bin" | awk '/minos/{print $2; exit}')"
    tmp="$(mktemp)"
    vtool -set-build-version macos "$minos" "$sdkv" -replace -output "$tmp" "$bin" >/dev/null
    chmod +x "$tmp"
    mv "$tmp" "$bin"
    # 写进去没有必须当场验:vtool 换了行为、或者 awk 取错字段,这里静默跳过的后果是
    # 发出去的包在新系统上一点玻璃都没有,而构建日志一片绿。
    got="$(vtool -show-build "$bin" | awk '/^ *sdk /{print $2; exit}')"
    [ "$got" = "$sdkv" ] || {
      echo "!! sdk 版本改写失败:$bin 现在是 ${got:-读不出},期望 $sdkv" >&2
      return 1
    }
  done
}

. ./scripts/slices.sh

merge_slices() {
  local out="$1"; shift
  if [ "$#" -eq 1 ]; then cp "$1" "$out"; else lipo -create "$@" -output "$out"; fi
}

# bundle id(同时是 App 自己那个 LaunchAgent 的 label)与引擎的 job label。三个名字跟
# LyrimuseCore/Util/LyrimuseIdentity.swift 里那一套逐字一致。
LABEL="me.yudaotor.lyrimuse"
ENGINE_LABEL="com.lyrimuse.collector"
# 歌词引擎在包里的可执行文件名(= 进程名),跟 LyrimuseIdentity.engineExecutableName 逐字一致。换包时正在跑的
# 旧进程可能还叫 collector:等旧进程退出、记旧 pid 这两处按 ENGINE_PATH_PATTERN 两个名字都认。
ENGINE_NAME="lyrimuse-engine"
# 跑歌词源插件脚本的宿主进程,跟引擎同一个 Go 模块(cmd/plugin-host)。引擎只认自己可执行文件同目录下这个名字
# (pluginHostExecutablePath),所以它跟引擎并排放在 Contents/Resources/。
PLUGIN_HOST_NAME="lyrimuse-plugin-host"
PLUGIN_HOST_VERSION_VAR="github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/pluginhost.version"
ENGINE_PATH_PATTERN="Contents/Resources/(collector|$ENGINE_NAME)"
# Bergamot 本机翻译 helper,跟引擎并排放在 Contents/Resources/:引擎(bergamotHelperName)和 App 都按这个名字找它。
BERGAMOT_NAME="lyrics-translate-bergamot"
LOG_FILE="$HOME/Library/Logs/Lyrimuse/lyrimuse.log"
# 展示版本(CFBundleShortVersionString)= tag 去掉 v:X.Y.Z 或 X.Y.Z-alpha|beta|rc.N。更新检查走 Sparkle
# (SparkleUpdaterManager.swift;旧的 UpdateChecker.swift 已删),它比大小用的是 CFBundleVersion,由下面的
# scripts/build-version.sh 另算成四段纯数字(原因见那个脚本头注)。CI(release.yml)在真正打 tag 触发时会
# 传入 LYRIMUSE_VERSION 环境变量(从 tag 解析出的真实版本号);本地手动跑不设这个变量。
#
# 默认值别硬编码成一个固定版本号:日常用的就是本地 `./build.sh`(见 repo CLAUDE.md),写死的值会让诊断导出的
# 「App version」常年停在它上面,跟同一份报告里引擎侧日志打出的真实版本当场打架。所以默认取最近一个 git tag
# (去掉 v 前缀)—— 不追新 commit、不带 hash 后缀,保持"干净三段数字"这条硬约束;真拿不到 tag(比如浅克隆、
# 不是 git 仓库)才退到 0.0.0 这个一眼假的占位值,不会看着像一个正常但过时的版本号。
APP_VERSION="${LYRIMUSE_VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
[ -z "$APP_VERSION" ] && APP_VERSION="0.0.0"
# CFBundleVersion(Sparkle 比大小用的构建号)由 scripts/build-version.sh 从展示版本算出 —— 映射只有那一份,
# release.yml 生成 appcast 时从这里写进 Info.plist 的值回读、selftest 拿它跟 Core 的 ReleaseVersion 交叉校验。
# 形态不对(既不是 X.Y.Z 也不是 X.Y.Z-alpha|beta|rc.N)在这里就失败,别让一个奇形怪状的版本号进包。
BUILD_VERSION="$(./scripts/build-version.sh "$APP_VERSION")" || {
  echo "!! 版本号形态不合法: $APP_VERSION(要 X.Y.Z 或 X.Y.Z-alpha|beta|rc.N,见 scripts/build-version.sh)" >&2
  exit 1
}
# 装到 /Applications/ 而不是仓库自己的 bin/ 里(改的——一开始装在 bin/
# 下,用户把它拖/拷到了 /Applications/ 自己启动,导致真正在跑的是一份没同步过后续几次
# 修复的旧拷贝,重新构建/重启了好几次都没反映到用户实际在看的那个进程上,排查了很久才
# 发现。/Applications/ 才是这个 App 实际使用的位置,以后 build.sh 直接装到这里，不再
# 留一份 bin/ 下的拷贝，避免"到底哪份是真的在跑"这种混乱再发生一次)。
# 默认装到 /Applications;--dest 让 package.sh 把包组装到暂存目录,好一次产出多种架构。
# 不再**就地**组装 /Applications 里那个包。
#
# 起因是多会话协作时反复撞车:两个会话同时跑 build.sh,一个正往 /Applications/Lyrimuse.app
# 里增删改签、另一个同时在改同一个包,实测撞出过两种表现——
#   * `install_name_tool: cannot rename .../Contents/MacOS/lyrimuse (No such file or directory)`
#     (文件在 rename 之前被对方删掉了)
#   * `Bootstrap failed: 5: Input/output error`(launchd 拿到一个写到一半的 bundle,
#     App 起来了、引擎没起来)
# 根因不是"安装那一步"没做互斥,而是从这一行往下近 340 行**全部**在原地增删改签同一个包
# (mkdir/cp/rm -rf/lipo+mv/codesign --force),整段都是不安全窗口。
#
# 改法:装配全程在一个**同目录兄弟路径**的暂存包里做,最后一次性换进去(见下面 swap 那段)。
# 暂存目录刻意不用 `mktemp -d`:TMPDIR 可以被指到别的卷,而跨卷 rename 会 EXDEV;
# 放在 $APP_DIR 的同级目录,同卷由构造保证。
#
# --dest(package.sh 用)**不套暂存**:它本来就装到自己的 mktemp 暂存目录、随后自己打包,
# 不存在"替换一个正在被使用的安装"这回事,再套一层只会绕。package.sh 的行为逐字不变。
FINAL_APP_DIR="${DEST:-/Applications/${APP_NAME}.app}"
if [ -n "$DEST" ] || [ -n "$SLICES_ARCH" ]; then
  APP_DIR="$FINAL_APP_DIR"
  STAGE=""
else
  # 上一次被 SIGKILL 打断时 trap 不会执行,会留下暂存包。开头按**精确前缀**逐个清掉,
  # 不用通配 rm(前缀写死、只删自己这个脚本造的东西)。
  for stale in "$(dirname "$FINAL_APP_DIR")/.${APP_NAME}.app.stage."*; do
    [ -e "$stale" ] && rm -rf "$stale"
  done
  STAGE="$(dirname "$FINAL_APP_DIR")/.${APP_NAME}.app.stage.$$"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  # 这个脚本原来一个 trap 都没有(package.sh 有)。装配中途失败/被 Ctrl-C 时必须把暂存包
  # 收走,否则 /Applications 下会慢慢攒垃圾。 swap 之后 $STAGE 指向的是**旧包**,
  # 这个 trap 同时也就是"装完把旧包删掉"那一步,不用另写。
  trap 'rm -rf "$STAGE"; release_build_lock' EXIT
  APP_DIR="$STAGE"
fi
BIN="$APP_DIR/Contents/MacOS/lyrimuse"
# App 正式改名 Lyrimuse 这次,把 LABEL(codesign --identifier / launchd
# Label,TCC 自动化权限按这个认)和 Info.plist 的 CFBundleIdentifier(UserDefaults
# 偏好域按这个认)一起统一改成同一个反向域名式字符串——早先(打包成 .app
# 那次)特意把这两者分开,是因为那次只是"裸可执行文件→.app 包"的格式迁移,需要
# CFBundleIdentifier 继续等于旧的裸可执行文件隐式落的偏好域名"desktop-lyrics"、才能
# 无缝接上已有设置;这次是主动做一次完整改名+一次性数据迁移(见下方 UserDefaults
# 迁移步骤),不再需要保留那个历史包袱,直接统一成标准写法更清爽。副作用:改这两个
# 字符串意味着 TCC 会认成一个新 App,自动化权限(控制 Music.app 播放)会重新弹一次
# 系统授权对话框——这是改名一次性的代价,同意一次之后往后都不会再弹。
# LABEL 在上面跟 APP_NAME 一起定义。
# 合并后的二进制放这里。**不要**用 .build/release —— 那是个指向"最后一次构建的那个
# 架构"的符号链接,多架构循环里它会在中途被改指向,拿它取产物必然错(实测:
# 跑完一次 `swift build --arch x86_64` 之后 .build/release 就指向
# x86_64-apple-macosx/release 了)。
# 从固定的 ".build/fat" 改成 per-run 临时目录。原来是所有会话共用同一个
# 路径,而下面这句 `rm -rf` 会把**另一个会话刚 lipo 出来的切片**一起删掉,那边随后 cp 到
# 空气(或者拷到一个只写了一半的文件)。SwiftPM 的 .build/.lock 只锁 `swift build` 本身,
# 管不到这里。跟上面的暂存包是同一族问题(共享可写路径),顺手一并修掉。
FAT_DIR="$(mktemp -d)"
# 退出时连同暂存包一起收走,两个分支(装机 / --dest)都要删 FAT_DIR —— 不删的话每跑一次在 $TMPDIR
# 留一份各架构的编译产物(约 110MB)。
cleanup_build() {
  rm -rf "$FAT_DIR"
  if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
  release_source_snapshot
  release_build_lock
}
# 源码快照的持有者标记(快照根目录下的 .build-owner,内容是 pid):拍快照之前写上,拍完再写一次当基准时刻,退出时删
# (只删自己的)。快照只该由拿着排队锁的那一次装机读写,标记是锁被弄丢时的第二道:拍之前标记里是另一个还在跑的
# build.sh 就等它结束;用完快照之前核对标记还是自己、源码没有比基准新的文件,否则这次编进去的不全是自己拍的源码,
# 不装。见 15 章决策 119。
SNAPSHOT_OWNER=""
claim_source_snapshot() {
  local owner owner_cmd waited=0 since
  since="$(date +%s)"
  BUILD_WAIT_NOTED=""
  while :; do
    owner="$(cat "$SNAPSHOT_OWNER" 2>/dev/null || true)"
    owner_cmd=""
    if [ -n "$owner" ] && [ "$owner" != "$$" ]; then owner_cmd="$(ps -p "$owner" -o command= 2>/dev/null || true)"; fi
    case "$owner_cmd" in
      *build.sh*) ;;
      *) break ;;
    esac
    if [ "$waited" = 0 ]; then
      echo "==> 源码快照还在被 build.sh(pid $owner)用着,等它结束…"
      waited=1
    fi
    build_wait_note "源码快照空出来" "$owner" "$since"
    sleep 2
  done
  echo $$ > "$SNAPSHOT_OWNER"
}
release_source_snapshot() {
  if [ -n "$SNAPSHOT_OWNER" ] && [ "$(cat "$SNAPSHOT_OWNER" 2>/dev/null || true)" = "$$" ]; then
    rm -f "$SNAPSHOT_OWNER"
  fi
}
# 参数是当前阶段。快照里 .build 之外的东西构建本身不写;有比基准新的,就是别人在这期间往快照里同步过。
verify_source_snapshot() {
  ensure_build_lock "$1"
  [ -n "$SNAPSHOT_OWNER" ] || return 0
  local owner changed
  owner="$(cat "$SNAPSHOT_OWNER" 2>/dev/null || true)"
  changed="$(find "$SNAPSHOT_ROOT/lyrimuse" "$SNAPSHOT_ROOT/lyrimuse-engine" -path "$SNAPSHOT_ROOT/lyrimuse/.build" -prune \
    -o -newer "$SNAPSHOT_OWNER" -print 2>/dev/null | head -3 | tr '\n' ' ' || true)"
  if [ "$owner" != "$$" ] || [ -n "$changed" ]; then
    echo "!! 源码快照在这次构建期间被改写过($1;标记 pid ${owner:-空},比拍快照晚的:${changed:-无})。编出来的不全是这次拍的源码,不装,重跑 ./build.sh" >&2
    exit 1
  fi
}
trap 'cmux_build_done $?; cleanup_build' EXIT

coalesce_if_installed

# 编译读的是源码快照(普通装机在全机共用的 ~/Library/Caches/lyrimuse-build-snapshot,其余在 .build/source-snapshot),不是工作树。多个会话共用这棵工作树,一次构建
# 要十几分钟,期间别的会话写源码会被编进这次构建(半截改动,或者 App 和引擎取到不同时刻的源码)。
# 快照在拿到上面的排队锁之后一次拍完(rsync,几秒),之后工作树怎么改都不影响这次构建。
# - 快照目录固定、rsync 保留 mtime,SwiftPM 与 go 的增量编译照常生效;快照有自己的 .build。
# - 快照的 .build 第一次建时,从工作树 .build 克隆已下载的依赖(checkouts / repositories /
#   artifacts),不用联网重拉。workspace-state.json 不复制:它记着工作树 .build 的绝对路径。
# - LYRIMUSE_NO_SOURCE_SNAPSHOT=1 直接编工作树(排查用)。
SNAPSHOT_AT=""
# 在 cd 进快照之前取:快照不是 git 仓库。
SLICE_SOURCE=""
if [ -n "$SLICES_ARCH" ] || [ -n "${LYRIMUSE_SLICES_DIR:-}" ]; then SLICE_SOURCE="$(slice_source_id "$PWD")"; fi
if [ -z "${LYRIMUSE_NO_SOURCE_SNAPSHOT:-}" ]; then
  # 拍快照之前记时刻:排队合并拿它跟后面那几次的请求时刻比。
  SNAPSHOT_AT="$(/usr/bin/python3 -c 'import time; print("%.3f" % time.time())')"
  # 普通装机全机共用一个快照目录(排队锁全机共用,同一时刻只有一次装机在用它):换一棵工作树装机只同步内容不同的文件,
  # 照样增量编译,不用每棵新工作树冷编一次。按内容比对(-c)、不保留修改时间(不带 -t):两棵树的修改时间互不相干,按
  # 「大小 + 时间」判会漏同步;变了的文件取当前时间,编译器一定看得到。锁退回各树自己的 .build 时不共用。见 15 章决策 81。
  if [ "$PLAIN_INSTALL" = 1 ] && [ "$BUILD_LOCK" = "$HOME/Library/Caches/lyrimuse-build.sh.lock" ]; then
    SNAPSHOT_ROOT="$HOME/Library/Caches/lyrimuse-build-snapshot"
    SNAPSHOT_RSYNC=(-rlpgoD -c)
  else
    SNAPSHOT_ROOT="$PWD/.build/source-snapshot"
    SNAPSHOT_RSYNC=(-a)
  fi
  ensure_build_lock "拍源码快照之前"
  mkdir -p "$SNAPSHOT_ROOT/lyrimuse" "$SNAPSHOT_ROOT/lyrimuse-engine"
  SNAPSHOT_OWNER="$SNAPSHOT_ROOT/.build-owner"
  claim_source_snapshot
  echo "==> snapshotting sources into $SNAPSHOT_ROOT"
  cmux_stage 0.05 "拍源码快照"
  rsync "${SNAPSHOT_RSYNC[@]}" --delete --exclude=/.build/ --exclude=/dist/ --exclude=.DS_Store ./ "$SNAPSHOT_ROOT/lyrimuse/"
  rsync "${SNAPSHOT_RSYNC[@]}" --delete --exclude=/collector --exclude=/lyrimuse-engine --exclude=.DS_Store \
    ../lyrimuse-engine/ "$SNAPSHOT_ROOT/lyrimuse-engine/"
  cp -p ../THIRD_PARTY_LICENSES "$SNAPSHOT_ROOT/THIRD_PARTY_LICENSES"
  cp -p ../CHANGELOG.md "$SNAPSHOT_ROOT/CHANGELOG.md"
  rsync "${SNAPSHOT_RSYNC[@]}" --delete ../release-notes/ "$SNAPSHOT_ROOT/release-notes/"
  if [ ! -d "$SNAPSHOT_ROOT/lyrimuse/.build" ]; then
    mkdir -p "$SNAPSHOT_ROOT/lyrimuse/.build"
    for dep in checkouts repositories artifacts; do
      if [ -d ".build/$dep" ]; then cp -cR ".build/$dep" "$SNAPSHOT_ROOT/lyrimuse/.build/"; fi
    done
  fi
  echo $$ > "$SNAPSHOT_OWNER"
  cd "$SNAPSHOT_ROOT/lyrimuse"
fi

# 编译段先送另一台机器(15 章决策 194)。编的就是上面那份快照,对方核对源码树、这边核对每个程序的 sha256、架构和 sdk 字段;
# 只有五个程序都取回来、用这次的身份试签得上才算数,别的情形(连不上、断线、没编过、没空、关掉了)返回 1,下面照旧在本机编。
# 不占全机重活闸。Bergamot helper 没缓存时要在本机编几分钟,也走本机那条路。只在 if 里调,set -e 在里面不生效,每步自己判。
REMOTE_BUILD="${LYRIMUSE_REMOTE_BUILD:-$HOME/.claude/bin/mbp-run}"
REMOTE_DIR="$FAT_DIR/remote"
compile_remotely() {
  [ "$PLAIN_INSTALL" = 1 ] && [ "$ARCHES" = arm64 ] && [ -n "$SNAPSHOT_AT" ] && [ -x "$REMOTE_BUILD" ] || return 1
  native/bergamot/build-helper.sh --cached "$ARCHES" "$FAT_DIR/$BERGAMOT_NAME.cached" || return 1
  cmux_stage 0.1 "送家里 MBP 编译"
  "$REMOTE_BUILD" --kind install --from "$SOURCE_ROOT" --snapshot "$SNAPSHOT_ROOT" --sdk "$STAMP_SDK" \
    --app-version "$APP_VERSION" --out "$REMOTE_DIR" || return 1
  local name
  for name in lyrimuse lyrics-translate lyrics-romanize "$ENGINE_NAME" "$PLUGIN_HOST_NAME"; do
    cp "$REMOTE_DIR/$name" "$FAT_DIR/$name" || return 1
    codesign --force --sign "$SIGN_ID" "$REMOTE_DIR/$name" 2>/dev/null && codesign -v "$REMOTE_DIR/$name" || {
      echo "!! 取回来的 $name 签不上名,改在本机编" >&2
      return 1
    }
  done
}
REMOTE_BUILT=0
if compile_remotely; then REMOTE_BUILT=1; fi

if [ "$REMOTE_BUILT" = 0 ]; then
  cmux_stage 0.08 "等编译名额"
  heavy_gate_acquire "build.sh${DEST:+ --dest}" install
  verify_source_snapshot "编译之前"
  echo "==> building ($SWIFT_CONFIG${SWIFT_OPT_ARGS[@]+ ${SWIFT_OPT_ARGS[*]}}) [$ARCHES]"
  cmux_stage 0.1 "编译 App"
  # 每个架构单独编一次再 lipo 合并,而不是 `swift build --arch arm64 --arch x86_64` 一步
  # 出 universal —— 后者要走 xcbuild
  # (/Library/Developer/SharedFrameworks/XCBuild.framework/.../xcbuild),那是**完整 Xcode**
  # 才有的组件,只装 Command Line Tools 的机器上直接报 "xcbuild executable ... does not
  # exist or is not executable"。单 --arch 交叉编译不经过 xcbuild,可用。
  SWIFT_SLICES=()
  TRANSLATE_SLICES=()
  ROMANIZE_SLICES=()
  for arch in $ARCHES; do
    SLICE_DIR="$FAT_DIR/slices/$arch"
    slice_began="$SECONDS"
    if [ -z "${LYRIMUSE_SLICES_DIR:-}" ] || ! slice_take "$LYRIMUSE_SLICES_DIR/$arch" \
        "$(slice_identity "$arch" "$SLICE_SOURCE" "$APP_VERSION" "$SWIFT_CONFIG" "$STAMP_SDK")" "$arch" "$SLICE_DIR"; then
      # 只编装进包的三个产品。不带 --product 会把 lyrimuse-selftest 也按 release 整模块编一遍,包里用不到它。
      for product in lyrimuse lyrics-translate lyrics-romanize; do
        swift build -c "$SWIFT_CONFIG" --arch "$arch" --product "$product" \
          ${SWIFT_OPT_ARGS[@]+"${SWIFT_OPT_ARGS[@]}"}
      done
      # 产物目录问 --show-bin-path,不硬编码 ".build/<arch>-apple-macosx/release"。
      # 这里必须带上同一组路径参数,否则问到的是默认 .build 而不是上面真正用的那棵。
      BIN_PATH="$(swift build -c "$SWIFT_CONFIG" --arch "$arch" --show-bin-path)"
      stamp_sdk_version "$BIN_PATH/lyrimuse" "$BIN_PATH/lyrics-translate" "$BIN_PATH/lyrics-romanize"
      # **把这一轮的切片拷走再编下一个架构**,别把 $BIN_PATH 直接攒进 *_SLICES。
      #
      # SwiftPM 从 Swift 6.4 起默认走 swiftbuild 构建系统,它对**不同 --arch 返回同一个**
      # --show-bin-path(.build/out/Products/Release),于是后一个架构原地覆盖前一个,两个
      # 切片路径指向同一个文件。表现是 universal 构建在 lipo 那步失败:
      #   lipo: same architectures (x86_64) found in '…/Release/lyrimuse' and '…/Release/lyrimuse'
      # 旧的 native 构建系统给的是 .build/<arch>-apple-macosx/release,两者天然分开。
      # 拷一份对两种构建系统都成立,不去赌 --show-bin-path 分不分架构。
      #
      # 拷贝排在 stamp_sdk_version 之后:戳的是 Mach-O 自身的 LC_BUILD_VERSION,拷贝会带上。
      mkdir -p "$SLICE_DIR"
      cp "$BIN_PATH/lyrimuse" "$BIN_PATH/lyrics-translate" "$BIN_PATH/lyrics-romanize" "$SLICE_DIR/"
      # dSYM 在编它的机器上当场取,只有这里有 .o。
      for product in "${SLICE_SWIFT_PROGRAMS[@]}"; do
        dsymutil "$SLICE_DIR/$product" -o "$SLICE_DIR/dsym/$product.dSYM"
      done
      echo "    用时 Swift $arch:$((SECONDS - slice_began)) 秒"
    fi
    SWIFT_SLICES+=("$SLICE_DIR/lyrimuse")
    TRANSLATE_SLICES+=("$SLICE_DIR/lyrics-translate")
    ROMANIZE_SLICES+=("$SLICE_DIR/lyrics-romanize")
  done
  # 每种架构都用了编好的切片时这里一次都没编过,Sparkle 还没下载。
  if [ ! -d .build/artifacts ]; then swift package resolve; fi
  merge_slices "$FAT_DIR/lyrimuse" "${SWIFT_SLICES[@]}"
  merge_slices "$FAT_DIR/lyrics-translate" "${TRANSLATE_SLICES[@]}"
  merge_slices "$FAT_DIR/lyrics-romanize" "${ROMANIZE_SLICES[@]}"

  # 剥符号:swift build release 不剥,符号表和调试映射占主程序一大半(54 MB 里 36 MB)。上面先用 dsymutil 把调试信息存成了
  # dSYM,这里各架构合成一份放 $DSYM_ROOT/<架构>/(整目录覆盖,只留最近一次),崩溃报告里的地址拿它用 atos 还原;换进 /Applications 之后
  # 再由 scripts/dsym-archive.sh 按主程序 UUID 另存一份、留最近几份(见换包那段)。dSYM 必须在 strip 之前
  # 生成,剥完就没有调试映射了。去签名再剥:链接器盖的签名会让 strip 每个文件打一句警告,三个文件后面都会重签。
  # 别对 dylib 用不带参数的 strip:那会剥掉导出符号。见 15 章决策 33。
  # --dest(package.sh 打包)放 $DSYM_ROOT/dest/<架构>/:跟装进 /Applications 那份分开,打一次包不会把正在用的那份
  # App 对应的 dSYM 盖掉。
  if [ -n "$DEST" ]; then
    DSYM_DIR="$DSYM_ROOT/dest/${ARCHES// /-}"
  elif [ -n "$SLICES_ARCH" ]; then
    # 切片目录里已经带着一份,别盖掉装进 /Applications 那份 App 的。
    DSYM_DIR="$FAT_DIR/dsym"
  else
    DSYM_DIR="$DSYM_ROOT/${ARCHES// /-}"
  fi
  rm -rf "$DSYM_DIR"
  mkdir -p "$DSYM_DIR"
  for bin in "$FAT_DIR/lyrimuse" "$FAT_DIR/lyrics-translate" "$FAT_DIR/lyrics-romanize"; do
    dsyms=()
    for arch in $ARCHES; do dsyms+=("$FAT_DIR/slices/$arch/dsym/$(basename "$bin").dSYM"); done
    merge_dsyms "$DSYM_DIR/$(basename "$bin").dSYM" "${dsyms[@]}"
    codesign --remove-signature "$bin"
    strip "$bin"
  done

  # 引擎打包进 .app 里(Contents/Resources/$ENGINE_NAME),不要求
  # 用户手动单独构建它——EngineServiceManager.swift 靠 Bundle.main.bundleURL 精确知道
  # 它在哪，跟 LoginItemManager 认自己的方式一样。跟 lyrimuse-engine/build.sh 同款，
  # GOTOOLCHAIN 取引擎 go.mod 的 toolchain 行(系统 Go 1.21 产出的二进制缺 LC_UUID，AMFI 拒签，见那份脚本的
  # 注释)。
  echo "==> building $ENGINE_NAME [$ARCHES]"
  cmux_stage 0.55 "编译引擎"
  # 引擎是纯 Go(没有 import "C",核实过),所以 GOARCH 交叉编译不需要交叉
  # 工具链,直接编两份再 lipo 合并即可。GOARCH 的写法跟 uname -m 不一样:x86_64 在 Go 里
  # 叫 amd64。
  ENGINE_GOTOOLCHAIN="$(sed -n 's/^toolchain //p' ../lyrimuse-engine/go.mod)"
  [ -n "$ENGINE_GOTOOLCHAIN" ] || { echo "!! lyrimuse-engine/go.mod 里没有 toolchain 行" >&2; exit 1; }
  ENGINE_SLICES=()
  PLUGIN_HOST_SLICES=()
  for arch in $ARCHES; do
    case "$arch" in
      arm64) goarch=arm64 ;;
      x86_64) goarch=amd64 ;;
      *) echo "!! 不认识的架构:$arch" >&2; exit 2 ;;
    esac
    # 下一行进了子 shell(`cd ../lyrimuse-engine`),所以 -o 的落点必须是绝对路径。FAT_DIR 是 `mktemp -d`
    # 给的绝对路径(理由见它声明处),直接用;别再加 "$PWD/" 前缀:"$PWD" + "/var/folders/…" 会造出
    # `lyrimuse/var/folders/…/lyrimuse-engine-arm64`,每次构建往仓库里丢一份几十 MB 的产物。
    out="$FAT_DIR/slices/$arch/$ENGINE_NAME"
    host_out="$FAT_DIR/slices/$arch/$PLUGIN_HOST_NAME"
    ENGINE_SLICES+=("$out")
    PLUGIN_HOST_SLICES+=("$host_out")
    # 拿来的切片里已经有这两个程序。
    if [ -f "$out" ] && [ -f "$host_out" ]; then continue; fi
    slice_began="$SECONDS"
    # -ldflags -X:把版本号注入引擎,让它跟 App 的 CFBundleShortVersionString
    # **同源**($APP_VERSION 就是上面写进 Info.plist 的那个值),两个版本号由构造保证一致。别改回 main.go 里
    # 手写字面量:那要靠人在发版时记得改,漏一次设置页就报「App 1.5.0 · 采集服务 1.4.0」这种对不上的版本。
    #
    # 注入的目标必须是 **var**(main.go 里 clientVersion 就是 var,那里有详细注释)。
    # -X 对 const **静默失败**:构建照样成功、不报错,值原封不动——所以这条注入
    # "看起来生效了"是靠不住的,真正的把关在 versioninjection_test.go 和下面装配完
    # 之后那道引擎/App 版本一致性校验。
    # GOTOOLCHAIN 用 go.mod 的 toolchain 行那一版:系统 1.21 的产物缺 LC_UUID,AMFI 拒签。
    # -s -w:不带符号表和 DWARF(约 4.7 MB);pclntab 还在,panic 栈照样有函数名和行号。见 15 章决策 33。
    # -trimpath:不带源码快照的本机路径(panic 栈写模块路径),跟提交校验、各工作树共用 go 的编译缓存。
    (cd ../lyrimuse-engine && GOTOOLCHAIN="$ENGINE_GOTOOLCHAIN" GOOS=darwin GOARCH="$goarch" \
      go build -trimpath -ldflags "-s -w -X main.clientVersion=$APP_VERSION" -o "$out" .)
    # plugin-host:同一个模块里的另一个可执行文件,版本号注入它自己的变量(握手时报给引擎)。必须保持内部链接:
    # 不带 -linkmode=external,依赖里也没有 cgo(internal/pluginhost 的单测钉着);外部链接会把最低系统版本写成构建机的。
    (cd ../lyrimuse-engine && GOTOOLCHAIN="$ENGINE_GOTOOLCHAIN" GOOS=darwin GOARCH="$goarch" \
      go build -trimpath -ldflags "-s -w -X $PLUGIN_HOST_VERSION_VAR=$APP_VERSION" -o "$host_out" ./cmd/plugin-host)
    echo "    用时 Go $arch:$((SECONDS - slice_began)) 秒"
  done
  merge_slices "$FAT_DIR/$ENGINE_NAME" "${ENGINE_SLICES[@]}"
  merge_slices "$FAT_DIR/$PLUGIN_HOST_NAME" "${PLUGIN_HOST_SLICES[@]}"
fi

# Bergamot 本机翻译 helper:C++,跟 Swift / Go 都不是一条工具链。成品按 native/bergamot 的内容缓存在 ~/Library/Caches,
# 平时只是拷一份;没缓存才拉源码编一遍(要联网,几分钟)。编不出来时照常出包、只打警告:App 找不到它就不显示那一段设置,
# 引擎跳过那一级;发版由 package.sh 的必备组件清单拦。见 15 章决策 179。
BERGAMOT_SLICES=()
for arch in $ARCHES; do
  bergamot_out="$FAT_DIR/slices/$arch/$BERGAMOT_NAME"
  mkdir -p "$FAT_DIR/slices/$arch"
  slice_began="$SECONDS"
  if [ -f "$bergamot_out" ] || native/bergamot/build-helper.sh "$arch" "$bergamot_out"; then
    BERGAMOT_SLICES+=("$bergamot_out")
    echo "    用时 Bergamot $arch:$((SECONDS - slice_began)) 秒"
  else
    echo "!! $BERGAMOT_NAME 的 $arch 切片没编出来,这次的包里不带 Bergamot 翻译" >&2
    BERGAMOT_SLICES=()
    break
  fi
done
if [ "${#BERGAMOT_SLICES[@]}" -gt 0 ]; then merge_slices "$FAT_DIR/$BERGAMOT_NAME" "${BERGAMOT_SLICES[@]}"; fi

verify_source_snapshot "编译之后"
# 编译到这里就完了,后面组装、签名、重启都轻,把全机重活闸让给排队的人。
heavy_gate_release
if [ -n "$SLICES_ARCH" ]; then
  mkdir -p "$(dirname "$SLICES_OUT")"
  ditto "$FAT_DIR/slices/$SLICES_ARCH" "$SLICES_OUT"
  slice_seal "$SLICES_OUT" "$(slice_identity "$SLICES_ARCH" "$SLICE_SOURCE" "$APP_VERSION" "$SWIFT_CONFIG" "$STAMP_SDK")"
  echo "==> $SLICES_ARCH 切片已就绪 → $SLICES_OUT"
  sed 's/^/    /' "$SLICES_OUT/identity"
  CMUX_BUILD_RESULT="$SLICES_ARCH 切片"
  exit 0
fi
echo "==> assembling .app bundle"
cmux_stage 0.7 "打包签名"
# CFBundleIdentifier 这次(改名 Lyrimuse)跟上面的 $LABEL 统一成同一个
# 字符串——早先(打包成 .app 那次)故意让两者不同,是因为 CFBundleIdentifier
# 需要继续等于裸可执行文件时代 UserDefaults.standard 隐式落的偏好域名"desktop-lyrics"、
# 才能让新打包的 .app 无缝接上旧设置。这次是主动做一次完整改名,旧的 UserDefaults 数据
# 已经用一次性脚本从"desktop-lyrics"域迁移到新域,不再需要靠"保持 CFBundleIdentifier
# 不变"这个手段来保护旧设置,直接统一成标准的反向域名写法。
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$FAT_DIR/lyrimuse" "$BIN"
cp AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
# 引擎装在 Resources/ 而不是 MacOS/——那里是 CFBundleExecutable 指向的主执行文件，
# 引擎是被 launchd 单独拉起的后台辅助二进制，不是这个 App 自己的入口。
#
# 实测坐实一个严重问题：反复在同一路径上 `cp`(不删旧文件、复用同一个
# inode)覆盖这个可执行文件很多次之后，内核的代码签名信任判定会失效——表现是这个
# 二进制不管谁来起(不只是 launchd 管的常驻服务，"歌词管理"窗口"搜索候选歌词"那种
# 一次性子进程调用同样中招)全部被 SIGKILL，诊断报告(~/Library/Logs/
# DiagnosticReports/lyrimuse-engine-*.ips)里能看到明确原因："SIGKILL (Code Signature
# Invalid)" / namespace CODESIGNING / indicator "Taskgated Invalid Signature"——
# 即使当时用 `codesign -v` 单独验证这个文件本身完全通过。跟主执行文件($BIN)的处境
# 不同:那个在下面会被 `codesign --force` 显式重新签名一次，这里引擎从
# `go build` 产物原样拷过来，从没有在 build.sh 里被重新签过，长期反复覆盖同一个
# inode 更容易踩中这个内核侧缓存陈旧的坑。先删再拷，让每次构建都是一个全新的
# inode，从根源避开这个问题(跟上面这次会话另外给 media-control 加的 rm -f 是
# 同一类修法，那边最初是为了绕开只读权限，这里主要是为了这个签名信任缓存问题)。
# 旧名 collector 也一起删(下面重新建成指向引擎的符号链接):--dest 重复装进同一个目录时,留下的旧文件会被最外层签名
# 一起封进包里。
rm -f "$APP_DIR/Contents/Resources/collector" "$APP_DIR/Contents/Resources/$ENGINE_NAME"
cp "$FAT_DIR/$ENGINE_NAME" "$APP_DIR/Contents/Resources/$ENGINE_NAME"
# 引擎必须在这里显式补签:universal 产物经过 lipo,lipo 会让 `go build` 自带的 ad-hoc 签名失效
# (合并后的文件 `codesign -v` 直接不通过),只验证会被 set -e 拦腰打断。签名必须在 lipo 之后做,顺序不能反。
codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/$ENGINE_NAME"
# 旧名 collector 留一个指向引擎的相对符号链接,跟引擎一起被最外层签名封进包里。装过旧版本的机器上,launchd 的
# plist 还写着 …/Resources/collector:更新装好、App 还没重新打开、对账还没改写 plist 的那段时间,launchd 靠它照常
# 拉起引擎。删掉它之前要确认已经没人停在旧 plist 上(见 docs/features 15 章「歌词引擎的可执行文件改名」)。
ln -s "$ENGINE_NAME" "$APP_DIR/Contents/Resources/collector"

# plugin-host 跟引擎并排。先删再拷再补签的三步跟引擎一样(lipo 会让 go build 自带的签名失效、覆盖同一个 inode 会踩
# 内核的签名缓存)。别给它 entitlements:带 App Sandbox 的 entitlement 时它一启动就被系统结束,引擎那头握手不成、
# 插件全部用不了。见 15 章决策 134。
rm -f "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"
cp "$FAT_DIR/$PLUGIN_HOST_NAME" "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"
codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"

# 端上歌词翻译小助手。引擎(Go)调不了 Apple 的 Translation 框架,所以拆成这个独立的
# Swift 可执行文件,由引擎按自身可执行文件的相对路径调起 —— 跟 media-control 同一
# 个形态。先删再拷再补签的三步跟上面引擎一模一样,理由见那段注释(lipo 会让签名
# 失效 + 覆盖同 inode 容易踩内核签名缓存)。
rm -f "$APP_DIR/Contents/Resources/lyrics-translate"
cp "$FAT_DIR/lyrics-translate" "$APP_DIR/Contents/Resources/lyrics-translate"
codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/lyrics-translate"

# 罗马音预生成小助手。同上:引擎算不了 CFStringTokenizer/ICU 那一步。
# 三步(先删再拷再补签)与上面逐字对称,理由见引擎那段注释。
rm -f "$APP_DIR/Contents/Resources/lyrics-romanize"
cp "$FAT_DIR/lyrics-romanize" "$APP_DIR/Contents/Resources/lyrics-romanize"
codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/lyrics-romanize"

# Bergamot 本机翻译 helper,三步理由同引擎那段注释。
rm -f "$APP_DIR/Contents/Resources/$BERGAMOT_NAME"
if [ -f "$FAT_DIR/$BERGAMOT_NAME" ]; then
  cp "$FAT_DIR/$BERGAMOT_NAME" "$APP_DIR/Contents/Resources/$BERGAMOT_NAME"
  codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/$BERGAMOT_NAME"
fi

# 播放器读数小程序:App 常驻它读 Apple Music / Spotify 等的播放状态,缺了会退回 osascript(每个多占约 25MB)。
# 最低系统版本和先合并再签的理由同下面 nowplaying-clients 那段。
READER_SLICES=()
for arch in $ARCHES; do
  reader_out="$FAT_DIR/player-reader-$arch"
  clang -Os -arch "$arch" -mmacosx-version-min=14.0 -Wno-multichar -Wno-four-char-constants -framework CoreServices \
    -o "$reader_out" native/player-reader/player-reader.c
  READER_SLICES+=("$reader_out")
done
rm -f "$APP_DIR/Contents/Resources/player-reader"
merge_slices "$APP_DIR/Contents/Resources/player-reader" "${READER_SLICES[@]}"
codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/player-reader"

# 「按 bundle id 直接问某个播放器在放什么」的小 helper(焦点被别的 App 占走时用)。
#
# 形态跟别处都不一样,是被逼的:这些 MediaRemote 私有接口只对 **Apple 平台二进制**回话——
# App 自己调 `MRMediaRemoteGetNowPlayingApplicationPID` 拿到的是 0,同样的调用放进
# `/usr/bin/perl` 用 DynaLoader 加载的 dylib 里就是真值(media-control 自己也得绕这一层,
# 它那个 adapter 的 `test` 子命令原话就是 "Tests if the adapter is entitled to use the
# MediaRemote framework")。所以这里产出的是 **dylib + 一个 perl 加载器**,不是可执行文件。
# 源码与两个接口的签名见 native/nowplaying-clients/nowplaying-clients.m。
NPC_SRC="native/nowplaying-clients"
NPC_DST="$APP_DIR/Contents/Resources/nowplaying-clients"
rm -rf "$NPC_DST"
mkdir -p "$NPC_DST"
NPC_SLICES=()
# 最低系统版本跟 App 一样写 14.0(Package.swift 的 .macOS(.v14)、Info.plist 的 LSMinimumSystemVersion):不写时 clang
# 按编译机的系统版本写 minos(发版包里就是 26.0 / 27.0),新系统才有的符号随之写成强引用,旧系统上 perl 加载时找不到就失败。
for arch in $ARCHES; do
  npc_out="$FAT_DIR/libnowplaying-clients-$arch.dylib"
  clang -dynamiclib -fobjc-arc -O2 -arch "$arch" -mmacosx-version-min=14.0 -framework Foundation \
    -o "$npc_out" "$NPC_SRC/nowplaying-clients.m"
  NPC_SLICES+=("$npc_out")
done
# lipo 之后再签,顺序不能反(理由同引擎那段)。
merge_slices "$NPC_DST/libnowplaying-clients.dylib" "${NPC_SLICES[@]}"
cp "$NPC_SRC/nowplaying-clients.pl" "$NPC_DST/nowplaying-clients.pl"
codesign --force --sign "$SIGN_ID" "$NPC_DST/libnowplaying-clients.dylib"

# QQ 音乐支持——QQ音乐.app 没有 AppleScript 支持(sdef/NSAppleScriptEnabled
# 都核实过没有),读它的播放状态改走系统级 MediaRemote,经 ungive/media-control
# (BSD-3-Clause 开源,https://github.com/ungive/media-control)读。这个工具不是单个
# 独立二进制——`media-control` 可执行文件靠相对路径(`../lib/media-control/
# mediaremote-adapter.pl`)找同一次 Homebrew 安装里的 Perl 适配脚本,脚本再调同一棵树下
# 的 MediaRemoteAdapter.framework 去访问私有框架(实测坐实:只拷可执行文件本身,运行时
# 会报 "Can't open perl script ... No such file or directory")。因此这里把 Homebrew
# Cellar 里 bin/+lib/+Frameworks/ 这一整棵相对路径子树原样搬进
# Contents/Resources/media-control/(排除 INSTALL_RECEIPT.json 等安装元数据),保持它
# 内部的相对路径结构不变——App 走 Bundle.main.resourcePath 拼 media-control/bin/media-control
# 这条路径,不需要用户自己额外 brew install 任何东西。
#
# 本地开发机上不要求提前手动 `brew install media-control`——下面检测到没装会自动装一次
# (CI 见 release.yml,跑在 GitHub Actions 的 macOS runner 上,提前显式装过,这里的自动
# 安装对 CI 是无操作的冗余检查,不影响什么)。`brew install` 失败(网络问题/没装 Homebrew
# 本身等)不阻断本地构建,跳过这一步、打个警告:这样出来的包只剩 Apple Music 和 Spotify 读得到(走
# AppleScript),其余播放器都靠 media-control。发布构建缺了它,package.sh 的必备组件闸拒绝打包。
# 本机 brew 装的 bottle 按本机系统挑(macOS 26 起是 arm64_tahoe,两个 Mach-O 的 minos 26.0,其中 TestClient 强引用
# macOS 15 才有的符号),只能给本机装机用;package.sh 和 CI 用 scripts/fetch-media-control.sh 钉的 arm64_sonoma(minos 14.0),
# scripts/check-release-binaries.sh 查。
# LYRIMUSE_MEDIA_CONTROL_PREFIX(package.sh / CI 取钉住的 bottle 后传进来):从指定前缀取 media-control、
# 并且**不再**尝试 brew 自动安装。设了但路径下没有可执行文件时,按下面既有的"没装"警告路径走,
# 不回落到 brew。
if [ -n "${LYRIMUSE_MEDIA_CONTROL_PREFIX:-}" ]; then
  MEDIA_CONTROL_PREFIX="$LYRIMUSE_MEDIA_CONTROL_PREFIX"
else
  # `|| true`:没装 Homebrew 时 brew 返回 127,set -e 下这一行会让脚本无声退出。
  MEDIA_CONTROL_PREFIX="$(brew --prefix media-control 2>/dev/null || true)"
  if [ ! -x "$MEDIA_CONTROL_PREFIX/bin/media-control" ] && command -v brew >/dev/null 2>&1; then
    echo "==> media-control not found, installing via Homebrew (QQ 音乐支持)"
    brew install media-control || echo "!! brew install media-control 失败——继续构建,这次的包只剩 Apple Music / Spotify 读得到" >&2
    MEDIA_CONTROL_PREFIX="$(brew --prefix media-control 2>/dev/null || true)"
  fi
fi
if [ -x "$MEDIA_CONTROL_PREFIX/bin/media-control" ]; then
  # 先删再拷贝(跟引擎/.lproj 同款先例):Homebrew Cellar 里这些文件很多是只读的
  # (-r-xr-xr-x),`cp -R` 会原样带过来只读位——第二次往后重新构建时,已存在的只读文件/
  # 目录会让 `cp`/`codesign` 直接 "Permission denied"(实测坐实)。
  # 只拷 media-control 自己的那几件,不是整个 bin//lib//Frameworks/ 目录:前缀不一定是它独占的,
  # 整目录拷会把同一前缀下别的包一起塞进 .app。
  rm -rf "$APP_DIR/Contents/Resources/media-control"
  mkdir -p "$APP_DIR/Contents/Resources/media-control/bin" \
           "$APP_DIR/Contents/Resources/media-control/lib" \
           "$APP_DIR/Contents/Resources/media-control/Frameworks"
  cp "$MEDIA_CONTROL_PREFIX/bin/media-control" "$APP_DIR/Contents/Resources/media-control/bin/"
  cp -R "$MEDIA_CONTROL_PREFIX/lib/media-control" "$APP_DIR/Contents/Resources/media-control/lib/media-control"
  MC_FW_SRC="$MEDIA_CONTROL_PREFIX/Frameworks/MediaRemoteAdapter.framework"
  # ditto 而不是 cp -R:framework 内部有 Versions/Current 这类符号链接,cp -R 会把它们
  # 拆成实体拷贝、进而破坏代码签名(跟下面 Sparkle 那处同一个理由)。
  ditto "$MC_FW_SRC" "$APP_DIR/Contents/Resources/media-control/Frameworks/MediaRemoteAdapter.framework"
  chmod -R u+w "$APP_DIR/Contents/Resources/media-control"
  # media-control 这个可执行文件本身完全没签名(实测 `codesign -dv` 报 "code object is
  # not signed at all")——跟引擎(go build 的产物自带签名)不一样,这里需要主动
  # 补签,不然可能被 Gatekeeper 拦下来。MediaRemoteAdapter.framework 内部那个 Mach-O
  # 已经带着 Homebrew 自己的 ad-hoc 签名,不需要(也不应该)重复处理;
  # mediaremote-adapter.pl 是纯文本 Perl 脚本,同样不需要签名。
  codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/media-control/bin/media-control"
  # universal 构建时把 x86_64 那半也 lipo 进来。
  #
  # Homebrew 在 Apple Silicon 上只会装 arm64 那份,而且不让你拉异架构 bottle
  # (`brew fetch --bottle-tag=sonoma media-control` 直接回 "Bottle for tag :sonoma is
  # unavailable",实测)。所以 Intel 那半由 scripts/fetch-media-control.sh 取:按 homebrew-core
  # formula 里的 sha256 从 ghcr 直取 sonoma bottle,先校验 sha256 再解包。
  #
  # 只有两个 Mach-O 需要合并(逐文件核实过):框架里的 MediaRemoteAdapter 和 lib/ 下的
  # MediaRemoteAdapterTestClient。bin/media-control 本身是 Perl 脚本(`file` 报
  # "Perl script text executable"),没有架构这回事。
  #
  # 版本必须两边完全一致才合并 —— 把 0.7.6 的 arm64 切片和别的版本的 x86_64 切片拼进
  # 同一个文件,属于"看着能跑、两个架构行为却不一定一样"的坑,宁可不合并、只报警告。
  #
  # 合并完必须重签框架:lipo 会让原签名失效(实测合并后 codesign -v 不通过)。签的是整个
  # .framework 包而不是里面那个 Mach-O —— 包里有 _CodeSignature/CodeResources,只重签
  # 内层二进制会留下一份对不上的资源清单。
  #
  # 这一步失败不阻断构建,跟上面"没装 media-control 就跳过"同一个策略(QQ 音乐支持是可选
  # 功能,不该让不需要它的人连 Apple Music 都构建不出来)。代价是那次产物在 Intel 上没有
  # QQ 音乐支持,所以下面的架构自检会把还是单架构的文件列出来。
  if [ "$UNIVERSAL" = 1 ]; then
    MC_FW="$APP_DIR/Contents/Resources/media-control/Frameworks/MediaRemoteAdapter.framework"
    # 前缀由 LYRIMUSE_MEDIA_CONTROL_PREFIX 指定时(package.sh / CI 取钉住的 bottle),
    # 机器上可能压根没有 brew、或者 brew 里装着另一个版本,版本号只能从前缀自己读——
    # bottle 解出来就是 media-control/<版本>/ 这层结构,末段即版本号。
    if [ -n "${LYRIMUSE_MEDIA_CONTROL_PREFIX:-}" ]; then
      MC_VER="$(basename "$MEDIA_CONTROL_PREFIX")"
    else
      MC_VER="$(brew list --versions media-control | awk '{print $2}')"
    fi
    # Intel 切片钉死在 0.7.6:media-control 0.7.7 起 homebrew-core 不再产任何 Intel bottle
    # (Homebrew 弃养 x86_64 macOS)。0.7.6 的 sonoma bottle blob 在 ghcr 按内容寻址、老版本长期可取。
    # 版本和 arm / Intel 两个 bottle 的 sha256 只钉在 scripts/fetch-media-control.sh(release.yml、
    # package.sh 取 arm 半边也走它)。要升级钉版:先确认新版有没有恢复 Intel bottle;没有的话要么
    # 继续用 0.7.6 的 x86 半边(版本不一致,下面的守卫会拒绝合并),要么在仓里 vendor 一对
    # universal 二进制。
    MC_PIN_VER="$(./scripts/fetch-media-control.sh --version)"
    MC_TAG="sonoma"
    if [ "$MC_VER" != "$MC_PIN_VER" ]; then
      echo "!! media-control 本机版本 $MC_VER 与钉住的 $MC_PIN_VER 不一致,跳过 lipo——x86_64 上 QQ 音乐支持不可用(重新钉版见本段注释)" >&2
    else
      if MC_X86_ROOT="$(./scripts/fetch-media-control.sh "$MC_TAG" "$FAT_DIR/media-control-x86_64")"; then
        merged=0
        for rel in "Frameworks/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter" \
                   "lib/media-control/MediaRemoteAdapterTestClient"; do
          dst="$APP_DIR/Contents/Resources/media-control/$rel"
          src="$MC_X86_ROOT/$rel"
          if [ -f "$dst" ] && [ -f "$src" ]; then
            lipo -create "$dst" "$src" -output "$dst.fat" && mv "$dst.fat" "$dst"
            merged=$((merged + 1))
          fi
        done
        if [ "$merged" -gt 0 ]; then
          codesign --force --sign "$SIGN_ID" "$MC_FW"
          codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Resources/media-control/lib/media-control/MediaRemoteAdapterTestClient" 2>/dev/null || true
          echo "    media-control x86_64 切片已合入($merged 个 Mach-O, bottle tag=$MC_TAG)"
        else
          echo "!! media-control x86_64 bottle 里没找到预期的 Mach-O,跳过 lipo" >&2
        fi
      else
        echo "!! media-control x86_64 bottle 下载或校验失败,跳过 lipo——x86_64 上 QQ 音乐支持不可用" >&2
      fi
    fi
  fi
  echo "    media-control bundled (QQ 音乐支持)"
else
  # 暂存化连带出来的一个坑,不补会**静默降级用户已经装好的包**:
  # 就地组装的年代,brew 里找不到 media-control 时上面那句 `rm -rf` 在 if 内、不会执行,
  # 旧的 media-control 原样留在包里,这次构建等于"没动它"。换成暂存包之后,整个
  # Contents/Resources/media-control 子树压根不存在,swap 就会拿一个**丢了 QQ 音乐支持的
  # 包**覆盖掉本来完好的安装,而且只有一句 warning、退出码还是 0。
  # 所以这里显式从现装包继承一份,把那层隐性兜底补回来。
  # 必须在下面 codesign 之前做 —— 签完再往包里塞文件会破坏签名封印。
  if [ -n "$STAGE" ] && [ -d "$FINAL_APP_DIR/Contents/Resources/media-control" ]; then
    ditto "$FINAL_APP_DIR/Contents/Resources/media-control" "$APP_DIR/Contents/Resources/media-control"
    echo "    media-control 从现装包继承(brew 里没找到,保持已装版本不被降级)"
  fi
  echo "!! media-control not found (brew install media-control) — 这次的包只剩 Apple Music / Spotify 读得到" >&2
fi

# 检查更新改接 Sparkle(见 UpdateChecker.swift 的替代——那份手写的
# "查 GitHub API+弹 Alert"逻辑已删,改用这个 macOS 生态里事实标准的自动更新框架)。
# `swift build` 不会自动把这个 SPM 二进制依赖(binaryTarget,一个预编译的
# Sparkle.xcframework)嵌入 .app bundle,要手动完成三件事,踩坑记录见几个真实项目的
# Sparkle 集成笔记(比如 DanieliusIsiunas/drobu 的 sparkle-macos-gotchas.md):
# 1) 用 ditto 而不是 cp -R 拷贝——Sparkle.framework 内部用了符号链接
#    (Versions/Current -> B),cp -R 会把符号链接拆开变成实体拷贝,进而破坏代码签名。
# 2) 给主执行文件加 @executable_path/../Frameworks 这个 rpath,不然运行时 dyld
#    找不到这个 framework。
# 3) inside-out 签名:framework 内部的 Autoupdate/Updater.app/两个 XPC service 各自
#    先签,再签 framework 整体本身——不能用 --deep,也不要给这些子组件传
#    --entitlements(只有最外层 .app 才需要)。下面这行的最终 `codesign -s - --force
#    --identifier "$LABEL" "$APP_DIR"` 本来就没加 --deep,不会覆盖这里已经各自
#    签过的 Sparkle 组件。
#
# 用 find 动态定位 xcframework 里的 slice 路径(而不是硬编码 macos-arm64_x86_64
# 这个字符串)——SPM/Sparkle 版本更新时这层目录名可能变,find 对这类改动更稳。
SPM_SCRATCH=.build
# 目录不在时 find 返回 1,pipefail + set -e 会让脚本在下面那句报错之前就无声退出:先判目录。
SPARKLE_FW_SRC=""
if [ -d "$SPM_SCRATCH/artifacts" ]; then
  SPARKLE_FW_SRC="$(find "$SPM_SCRATCH/artifacts" -type d -name "Sparkle.framework" -path "*/Sparkle.xcframework/*" 2>/dev/null | head -1 || true)"
fi
if [ ! -d "$SPARKLE_FW_SRC" ]; then
  echo "!! Sparkle.framework not found under $SPM_SCRATCH/artifacts — did 'swift package resolve' run?" >&2
  exit 1
fi
mkdir -p "$APP_DIR/Contents/Frameworks"
rm -rf "$APP_DIR/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE_FW_SRC" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
# 目标不是 universal 时,Sparkle 也要瘦到目标架构。它是预编译的 universal xcframework
# (macos-arm64_x86_64),不瘦的话主包里照样躺着 x86_64 代码 —— 而"包里含 Intel 代码"正是
# 那条 macOS 告警的触发条件,主包 arm64-only 的意义就没了。瘦完签名必然失效,所以放在下面
# 本来就有的 inside-out 签名之前,由那几行一并重签。
if [ "$UNIVERSAL" = 0 ]; then
  # 只对 Mach-O 跑 lipo(scripts/macho-files.py,15 章决策 156);清单先取进变量,脚本出错时 set -e 当场停。
  SPARKLE_MACHOS="$(/usr/bin/python3 scripts/macho-files.py "$APP_DIR/Contents/Frameworks/Sparkle.framework")"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    archs="$(lipo -archs "$f" 2>/dev/null || true)"
    case "$archs" in
      *" "*) lipo -thin "$ARCHES" "$f" -output "$f.thin" && mv "$f.thin" "$f" ;;
    esac
  done <<< "$SPARKLE_MACHOS"
  echo "    Sparkle.framework thinned to $ARCHES"
fi
# -add_rpath 在这个 rpath 已经存在时会报错退出(比如第二次跑这个脚本)——用
# otool -l 先查一遍,已经有了就跳过,保持这一步幂等。
if ! otool -l "$BIN" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$BIN"
fi
find "$APP_DIR/Contents/Frameworks/Sparkle.framework" \
    \( -name "*.xpc" -o -name "*.app" -o -name "Autoupdate" \) \
    -exec codesign --force --sign "$SIGN_ID" {} \;
codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
echo "    Sparkle.framework embedded + signed"
# 「实时活动」的扩展和桥(LiveActivity/build.sh):只有它们用 27.3 的 SDK,不进上面的 Swift 编译。
# LYRIMUSE_LIVE_ACTIVITY:不设 = 有 SDK 就编、没有就跳过,App 里那一段自己隐藏;require = 放不进去就失败(发布构建);off = 不放。
# LYRIMUSE_LIVE_ACTIVITY_DIR:用别处编好的产物,发布机上没有 27.3 的 SDK。
if [ "${LYRIMUSE_LIVE_ACTIVITY:-}" = off ]; then
  echo "    实时活动:按 LYRIMUSE_LIVE_ACTIVITY=off 不放进包"
else
  live_activity_dir="${LYRIMUSE_LIVE_ACTIVITY_DIR:-}"
  live_activity_status=0
  if [ -z "$live_activity_dir" ]; then
    live_activity_dir="$FAT_DIR/live-activity"
    LiveActivity/build.sh "$ARCHES" "$live_activity_dir" || live_activity_status=$?
  fi
  if [ "$live_activity_status" = 0 ]; then
    LiveActivity/build.sh --embed "$live_activity_dir" "$APP_DIR" "$LABEL" "$APP_VERSION" "$BUILD_VERSION" "$SIGN_ID"
    echo "    实时活动附加件 embedded + signed"
  elif [ "$live_activity_status" = 3 ] && [ "${LYRIMUSE_LIVE_ACTIVITY:-}" != require ]; then
    echo "    跳过实时活动附加件,这个包里没有「实时活动」"
  else
    echo "!! 实时活动附加件没编出来" >&2
    exit 1
  fi
fi
# 本地化文案 + 状态栏图标直接从源码拷进 Contents/Resources/，不再依赖
# SwiftPM 的 Bundle.module 访问器——原因见下面这段注释和 L10n.swift/MenuBarMenu.swift
# 顶部注释。AppIcon.icns 已经证明 Contents/Resources/ 这个位置对 codesign 完全安全。
#
# 另一次实测坐实的坑:`cp -R src dst` 在 dst 已经存在时会把 src 整个
# 拷成 dst 下面的一个子目录(dst/src),而不是拿 src 的内容去覆盖 dst 本身——第一次
# build.sh 跑的时候 en.lproj/zh-hans.lproj 还不存在,拷贝行为正常;从第二次往后,
# Contents/Resources/{en,zh-hans}.lproj 已经是已存在的目录,每次重新构建都会在它
# 下面多嵌一层 en.lproj/en.lproj、越嵌越深,而真正被读取的还是最外层那份第一次构建
# 时的旧文案——新加的翻译永远生效不了,且不会有任何报错(App 里表现成"这个字符串一直
# 显示中文原文",很容易被误判成 L10n 查找逻辑或者 SwiftUI 刷新的问题,实际上是这里)。
# 先删再拷贝,保证每次都是干净覆盖,不会残留/嵌套旧内容。
# 语言包按目录遍历,加语言不用改这里(漏拷的表现是那种语言整个退回简体原文,不报错)。
for lproj in Sources/lyrimuse/Resources/*.lproj; do
  name="$(basename "$lproj")"
  rm -rf "$APP_DIR/Contents/Resources/$name"
  cp -R "$lproj" "$APP_DIR/Contents/Resources/$name"
done
# **遍历,不要再逐个文件写 cp**。这里原来是一行一个图标的 cp 清单,
# 而 `Bundle.main.path(forResource:)` 找不到资源时各调用点都有 SF Symbol 兜底 —— 于是
# "加了一张图 → 忘了往这个清单里补一行"的表现是**图标悄悄变成一个通用符号**,不报错、
# 不崩溃,极难发现(当天新增 Spotify 平台图标时当场踩到)。遍历之后这类漏拷不可能再发生。
# Resources/ 下的 PNG 全都是要随包分发的,没有"只用于开发"的例外;.lproj 目录和
# THIRD_PARTY_LICENSES、CHANGELOG.md、release-notes/ 各有各的拷贝方式,不走这里。
# 新加的 PNG 入库前先无损压一遍:`oxipng -o max --strip safe -Z --nx <文件>`(`--nx` 不改颜色格式,
# 去掉它会被换成调色板 / 灰度、色彩空间跟着变),见 15 章决策 71。
# 例外:FestivalDockIcon-*.png 由 scripts/festival-dock-icons/render.sh 压成调色板(量过颜色没偏)。
for png in Sources/lyrimuse/Resources/*.png; do
  cp "$png" "$APP_DIR/Contents/Resources/$(basename "$png")"
done
# 第三方许可证全文随 .app 一起分发。这不是可选的礼貌:打进来的 media-control /
# mediaremote-adapter 是 BSD-3-Clause,Sparkle 和 KeyboardShortcuts 是 MIT,静态链接进 plugin-host 的几个 Go 模块是
# MIT / BSD / Apache-2.0,它们的二进制分发条款都要求随附版权声明与许可证文本。仓库根那份是唯一来源,这里只拷。
cp ../THIRD_PARTY_LICENSES "$APP_DIR/Contents/Resources/THIRD_PARTY_LICENSES"
# 「本次更新」卡片读包里这份取当前版本那一节(WhatsNewCenter.currentNotes),仓库根那份是唯一来源;
# 简体、英文以外的界面语言读 release-notes/<语言包>.json 的译文,整个目录照搬。
cp ../CHANGELOG.md "$APP_DIR/Contents/Resources/CHANGELOG.md"
rm -rf "$APP_DIR/Contents/Resources/release-notes"
cp -R ../release-notes "$APP_DIR/Contents/Resources/release-notes"
# 内置的 Last.fm API key(新用户一键登录用):CI 从仓库 secrets 的环境变量取,本机从 ~/.config/lyrimuse-secrets/ 取,
# 都没有就不放这份文件、只能用用户自己的 key。要在签名之前写进包。见 12 章决策 104。
lastfm_builtin="$(python3 scripts/lastfm-app-blob.py "$APP_DIR/Contents/Resources/lastfm-app.dat")" || {
  echo "!! 写内置 Last.fm key 失败" >&2
  exit 1
}
echo "==> built-in Last.fm key: ${lastfm_builtin}"
if [ "$lastfm_builtin" = absent ] && [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "::warning::LYRIMUSE_LASTFM_API_KEY / LYRIMUSE_LASTFM_SHARED_SECRET are not set; this build has no built-in Last.fm key"
fi
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"
cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>lyrimuse</string>
    <key>CFBundleIdentifier</key>
    <string>${LABEL}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <!-- 关掉 libmalloc 的大块缓存:释放的大块(重解歌词缓存索引留下的几十 MB 缓冲)当场还给系统,
         不在进程里攒着算进占用。MallocSpaceEfficient 让小块按省内存的方式排,碎片少一截。只在经 LaunchServices 启动时生效(open、登录项、更新后重启),
         不认这两个变量的系统上没有效果。见 15 章决策 22、222。 -->
    <key>LSEnvironment</key>
    <dict>
        <key>MallocLargeCache</key>
        <string>0</string>
        <key>MallocSpaceEfficient</key>
        <string>1</string>
    </dict>
    <!-- 「发现新播放器」那条通知带两个按钮(加入信任列表/忽略),而默认的 banner 样式
         5 秒就自动消失、按钮要悬停才露出来。alert 样式常驻不走、按钮直接可见。
         这是 legacy NSUserNotification 时代的键、只决定该 App 通知样式的**初始默认值**
         (用户在系统设置里改过就以他的为准);对现代 UNUserNotificationCenter 是否仍生效
         没有实测坐实,成本近乎零所以加上 —— 最坏情况是个 no-op。
         本地通知不需要任何其它 Info.plist 键,也不需要 entitlements。 -->
    <key>NSUserNotificationAlertStyle</key>
    <string>alert</string>
    <!-- 这个 key 缺失时,OnboardingView 第一步"请求权限"按钮调
         MusicAutomationPermission.check(askIfNeeded: true),在全新安装的机器上
         (TCC 数据库对这个 App 完全没有历史记录)系统直接静默拒绝弹出授权对话框、
         点了没反应。TCC 里攒着历史授权记录的机器上看不出这个缺陷,只有全新机器上
         才会暴露,所以别因为"本机没它也正常"就删掉。Apple 官方要求任何
         要发 Apple Event 控制别的 App 的进程,必须在 Info.plist 里声明这个 key
         说明用途。这里是英文原文,没有对应语言包时系统弹窗显示它;各语言的译文在
         <语言包>/InfoPlist.strings,由 Localization/generate-strings.py 从 catalog 生成。
         改这句要连 catalog 里那一条的英文一起改,selftest 本地化守卫对着查。 -->
    <key>NSAppleEventsUsageDescription</key>
    <string>Lyrimuse needs to send Apple Events to media players and browsers to read the currently playing track and show synced lyrics.</string>
    <!-- 灵动岛音浪「跟随音乐跳动」读播放器声音(进程级 tap)时系统弹「仅系统录音」授权框的用途说明;缺了这个 key
         系统不弹框、tap 只读到静音。英文原文,译文同上一条走 InfoPlist.strings。 -->
    <key>NSAudioCaptureUsageDescription</key>
    <string>Lyrimuse listens to the player to move the notch audio wave and time lyrics and podcast transcripts. No audio is saved</string>
    <!-- 系统弹「本地网络」授权框时的用途说明:Serato DJ 开着时 SeratoRemote 在本机发布 _SeratoIOSRemote._tcp、
         只听回环,系统照样按本地网络操作弹框(02 章决策 302)。英文原文,译文同上走 InfoPlist.strings。
         NSBonjourServices 列出注册或浏览的 Bonjour 服务类型(Apple TN3179 把注册和浏览同列),跟
         SeratoRemote.serviceType 必须一致。 -->
    <key>NSLocalNetworkUsageDescription</key>
    <string>Used to connect to Serato DJ on this Mac and read the playing track and its position</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_SeratoIOSRemote._tcp</string>
    </array>
    <!-- 系统弹「文件与文件夹」授权框(桌面、文稿、下载、可移除宗卷、网络宗卷、云盘)时的用途说明,六个键共用一句。
         读写这些位置的是 App 和包里的 lyrimuse-engine(授权记在 App 名下):正在播放的本机歌曲和它旁边的歌词、封面文件,
         往歌曲文件里写歌词,自定义歌词来源声明的文件夹。缺了这些键系统照样弹框,只是框里没有这句说明。
         英文原文,译文同上走 InfoPlist.strings。 -->
    <key>NSDesktopFolderUsageDescription</key>
    <string>Used to read the local songs you play and the lyrics and artwork files beside them, to write lyrics into song files, and to read the folder you choose for a custom lyrics source</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Used to read the local songs you play and the lyrics and artwork files beside them, to write lyrics into song files, and to read the folder you choose for a custom lyrics source</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Used to read the local songs you play and the lyrics and artwork files beside them, to write lyrics into song files, and to read the folder you choose for a custom lyrics source</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Used to read the local songs you play and the lyrics and artwork files beside them, to write lyrics into song files, and to read the folder you choose for a custom lyrics source</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>Used to read the local songs you play and the lyrics and artwork files beside them, to write lyrics into song files, and to read the folder you choose for a custom lyrics source</string>
    <key>NSFileProviderDomainUsageDescription</key>
    <string>Used to read the local songs you play and the lyrics and artwork files beside them, to write lyrics into song files, and to read the folder you choose for a custom lyrics source</string>
    <!-- 给"连接 Last.fm 账号"这一步的浏览器授权做自动回跳用
         (见 LastfmAuthFlow.authorizeURL 的 cb= 参数 + AppDelegate 的 GetURL 事件
         处理)——注册这个 scheme 之后,授权页跳转到 lyrimuse://lastfm-auth-callback
         会被系统路由回这个 App,不需要用户自己回来点"我已完成授权,继续"。 -->
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>${LABEL}</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>lyrimuse</string>
            </array>
        </dict>
    </array>
    <key>SUFeedURL</key>
    <string>https://github.com/Yudaotor/lyrimuse/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>xTGKkA2z7gn42F0oyb6Qe4YyL+G/RTsKu5jvvsfytTE=</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <!-- "自动检查更新"开着才有意义的下一档:自动下载并安装,不用每次弹窗等用户点"安装"。
         默认开启。这两个键都只是**默认值**——跟 SUEnableAutomaticChecks
         同一个道理,用户在设置页手动改过之后,Sparkle 自己持久化在 UserDefaults 里的那份
         (SUAutomaticallyUpdate)说了算,不会被这里的默认值覆盖回去,见
         SparkleUpdaterManager.swift 的注释。 -->
    <key>SUAutomaticallyUpdate</key>
    <true/>
    <key>NSSupportsLiveActivities</key>
    <true/>
</dict>
</plist>
PLIST

# 曾经实测坐实过：SwiftPM 给每个声明了 resources 的 target 生成的
# Bundle.module 访问器，查找资源包时走的是
# Bundle.main.bundleURL.appendingPathComponent("<target>_<target>.bundle")——对一个
# 真正的 .app 来说 Bundle.main.bundleURL 是这个 .app 包本身的根目录(跟 Contents/ 同
# 级)，把资源包原样搬到这个位置会导致 codesign 直接拒签("unsealed contents present
# in the bundle root")。当时的应对是"干脆不搬，让 Bundle.module 走它自己那条写死
# 指向这台开发机 .build/.../release/ 的兜底路径"——但这意味着别的机器打开这个 App
# (不管是自己 clone 源码构建，还是以后下载预编译包)几乎必然在第一次访问 Bundle.module
# 时 fatalError 崩溃(fatalError 不可捕获，这个坑当时被记录下来但没有真的解决)。
#
# 正确修复：Contents/Resources/ 才是 codesign 认可的标准资源位置(跟
# AppIcon.icns 用的是同一个目录，从来没出过问题)，不是 bundle 根目录——上面几行已经
# 把 .lproj/图标直接拷到这里，L10n.swift/MenuBarMenu.swift 也已经改成用 Bundle.main
# 查找，不再触碰 Bundle.module，从根源上消除了这个崩溃风险。

# 主动 ad-hoc 签名(而不是只验证):Apple Silicon 上 AMFI 强制签名，工具链链接时已经
# 自动盖过章，这一步是幂等的空操作；Intel Mac 上没有这层强制，工具链历史上不会自动
# 签，若只做 `codesign -v` 验证会在这里直接报"未签名"、被 set -e 拦腰打断整个脚本
# (审计发现。这台机器没有物理 Intel Mac，但交叉编译了一份
# `swift build --arch x86_64` 产物直接验证过：codesign -v 确实报
# "code object is not signed at all"，补签 `codesign -s - --force` 后签名有效，
# 用 Rosetta 也能正常跑起来——不是纯理论推测，不管哪种架构都能过关)。
#
# --identifier 固定成这个 launchd label 同款字符串，不让 codesign 自己按内容生成
# identifier——加自动化权限(Automation)功能时实测坐实：不传 --identifier，
# codesign 会按二进制编译出的内容自动生成一串"desktop-lyrics-<hash>"式 identifier，
# 内容真的变了(哪怕只是加一行代码)hash 就跟着变，而 TCC 的自动化权限授权记录是按
# 这个 identifier 认的——意味着不固定的话，每次有实质代码改动的正式发布都会让系统
# 认成一个"新 App"，之前用户点过的"允许"授权会失效、下次用到时又要重新弹一次系统
# 授权对话框。显式传 --identifier 之后实测验证过：哪怕改代码重新构建，identifier 也
# 保持不变(只跟这个参数本身有关，不再按内容重算)。签的是整个 .app 包(而不是
# 只签裸可执行文件)——TCC 认的是这份签名，真机实测坐实：即使 identifier
# 字符串不变，从裸可执行文件迁移到 .app 包这次代码结构本身发生了变化，系统确实没有认成
# 同一个 App，自动化权限(控制 Music.app 播放)重新弹了一次系统授权对话框——那是那次
# 迁移唯一一次性的代价，同意一次之后往后重新构建/重启都不会再弹。
codesign -s "$SIGN_ID" --force --identifier "$LABEL" "$APP_DIR"
# 单独一行:写成 `codesign -v … && echo` 时 set -e 不管 && 左边的失败,验不过照样往下换包。
codesign -v "$APP_DIR"
echo "    signature valid"
# 引擎已经在上面 lipo 之后显式 ad-hoc 签过一次(见那一步的注释:lipo 会让 go build
# 产物自带的那份签名失效,所以不能再像以前那样只验证不签)——最外层这行 codesign 没加
# --deep，只签 .app 这一个代码对象，不会动内层这个独立二进制自己的签名；这里显式验证
# 一遍，而不是假设。
codesign -v "$APP_DIR/Contents/Resources/$ENGINE_NAME"
echo "    $ENGINE_NAME signature valid"
codesign -v "$APP_DIR/Contents/Resources/$PLUGIN_HOST_NAME"
echo "    $PLUGIN_HOST_NAME signature valid"
# 签完跑一次真的:包里的引擎拉起包里的 plugin-host,握手、复核沙箱、加载一个示例脚本。这里只警告(发布构建由
# package.sh 硬拦):构建本身跑在别的沙箱里时它套不上自己的沙箱,不等于包坏了。退出码 3 是包里不含本机架构、没验。
plugin_host_check=0
./scripts/check-plugin-host.sh "$APP_DIR" || plugin_host_check=$?
case "$plugin_host_check" in
  0 | 3) ;;
  *) echo "!! 包里的 $PLUGIN_HOST_NAME 没跑起来:歌词源插件在这个包里用不了(发布构建会在 package.sh 这一步失败)" >&2 ;;
esac

# 架构自检:把包里每个 Mach-O 的架构列出来,并在"要求 universal 却有文件只剩一个架构"时
# 明确报出来。加这一步的直接原因是 v1.0.0~v1.2.0 三个版本都在没人察觉的情况下发成了
# arm64-only —— 光靠"记得传参数"不够,产物本身要能自证。
# 架构自检:两个方向都查。缺目标架构要报(universal 包少一半就白做了);多出目标之外的架构
# 同样要报 —— 主包多带一份 x86_64 就会踩那条 macOS 告警。加这一步的直接原因是
# v1.0.0~v1.2.0 三个版本都在没人察觉的情况下发成了 arm64-only:光靠"记得传参数"不够,
# 产物本身要能自证。清单按文件头认 Mach-O(scripts/macho-files.py),不看执行位,没有执行位的 Mach-O 也在里面;
# 资源文件不再逐个起 lipo(15 章决策 156)。
echo "==> architecture check [$ARCHES]"
cmux_stage 0.85 "检查架构"
ARCH_BAD=""
APP_MACHOS="$(/usr/bin/python3 scripts/macho-files.py "$APP_DIR")"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  archs="$(lipo -archs "$f" 2>/dev/null || true)"
  [ -z "$archs" ] && continue # 脚本/资源文件,没有架构这回事
  printf "    %-56s %s\n" "${f#$APP_DIR/}" "$archs"
  for want in $ARCHES; do
    case " $archs " in *" $want "*) ;; *) ARCH_BAD="$ARCH_BAD ${f#$APP_DIR/}(缺$want)" ;; esac
  done
  for got in $archs; do
    case " $ARCHES " in *" $got "*) ;; *) ARCH_BAD="$ARCH_BAD ${f#$APP_DIR/}(多余$got)" ;; esac
  done
done <<< "$APP_MACHOS"
if [ -n "$ARCH_BAD" ]; then
  echo "!! 架构与目标[$ARCHES]不符:" >&2
  for f in $ARCH_BAD; do echo "     $f" >&2; done
  echo "!! 要发布的构建先解决上面这些(package.sh 会硬拦)" >&2
fi

# ==> 引擎 / App 版本一致性。
#
# 这道闸验的是**真实产物**,不是源码推断:直接运行刚打进包里的那个引擎问它
# `version`,跟写进 Info.plist 的 $APP_VERSION 比。放在 swap **之前** —— 不一致就
# 别把这个包换进 /Applications。
#
# 起因:引擎的版本号长期是 main.go 里的手写字面量,靠人在发版时记得改。v1.3.0
# 漏过一次,v1.5.0 又漏一次——用户在另一台机器装了 1.5.0 的 dmg,设置页报「App 1.5.0 ·
# 采集服务 1.4.0」。同上面 -ldflags 注入那段注释:注入本身**不会**在失败时报错
# (-X 对 const 静默失效),所以光有注入不够,必须有一道验产物的闸。
#
# 这道闸和 App 内设置页那张卡(EngineServiceManager.bundledEngineVersion)
# 问的是同一个问题,区别只在时机:那张卡是装到用户机器上之后才告警——它确实抓到了
# v1.5.0 这次,但那时 dmg 已经发出去了。这道闸把同一个检查提前到构建期。
VERSION_CHECK_BIN="$APP_DIR/Contents/Resources/$ENGINE_NAME"
# 交叉编译出的包可能不含本机架构(比如在 arm64 上只构 x86_64),那样跑不起来,
# 只能跳过 —— 但要说清楚是"没验",不能让人误以为验过了。
HOST_ARCH="$(uname -m)"
if ! lipo -archs "$VERSION_CHECK_BIN" 2>/dev/null | grep -qw "$HOST_ARCH"; then
  echo "    ⚠️ 引擎不含本机架构($HOST_ARCH),跳过版本一致性校验" >&2
elif ! BUNDLED_VER="$("$VERSION_CHECK_BIN" version 2>/dev/null)"; then
  echo "!! 引擎跑不起来,无法校验版本(这本身就不正常)" >&2
  exit 1
elif [ "$BUNDLED_VER" != "$APP_VERSION" ]; then
  echo "!! App 与引擎版本不一致:App=$APP_VERSION 引擎=$BUNDLED_VER" >&2
  echo "!! 版本号由 -ldflags 注入(见上面 go build 引擎那段);若引擎报 'dev'," >&2
  echo "!! 多半是 main.go 里 clientVersion 被改回 const 了——-X 对 const 静默失效。" >&2
  exit 1
else
  echo "    版本一致 App=$APP_VERSION 引擎=$BUNDLED_VER"
fi

# ==> 把暂存包一次性换进 /Applications(见文件上方 FINAL_APP_DIR 那段注释)。
#
# 用 APFS 的 renamex_np(RENAME_SWAP) 而不是 `mv`,两个原因:
#   1. **`mv 新 旧` 在旧目录已存在时不是覆盖、是塞进去**,而且退出码 0、没有任何输出 ——
#      实测:`mv new old` 之后 old/Contents 一个字节没变,只是多出一个 old/new 子目录。
#      套到这里就是 /Applications/Lyrimuse.app/Lyrimuse.app,旧包原封不动、脚本报成功,
#      表现是"装完了但行为没变",比直接报错难查得多。`set -euo pipefail` 拦不住。
#   2. RENAME_SWAP 是**单次原子 vfs 操作**,没有"App 短暂不存在"的窗口 —— 并发的 launchd /
#      Finder / 正在跑的进程任一时刻看到的要么是完整旧包、要么是完整新包。两步 mv
#      (旧挪走→新挪上)做不到这点,中间那一瞬 /Applications 下没有这个 App。
# 换完之后 $STAGE 指向的是**旧包**,交给上面那个 EXIT trap 删 —— 顺带等于装完才删旧包,
# 老进程在被重启之前一直有完整的一份可用。
# 首装(目标还不存在)时 renamex_np 返回 ENOENT,回退 mv;那条路径上目标不存在,没有嵌套风险。
verify_source_snapshot "换包之前"
if [ -n "$STAGE" ]; then
  # 换包之前先卸掉引擎的 job,等老进程退出。引擎是裸可执行文件,TCC 按**路径**认它;
  # 换完之后老进程的可执行文件落在 $STAGE(带 pid 的临时路径)里,在被重装之前它还会照常问 Spotify,
  # TCC 当它是个新程序、弹「"lyrimuse-engine"想要控制"Spotify"」,每次构建都弹一次,点了也白点;弹窗挂着时
  # App 发给 Spotify 的 AppleEvent 也跟着卡住(见 02 章决策 63)。卸掉之后由下面的重装段或 App 的
  # reconcileAfterLaunch(看到没在跑就重装)拉起,那两条路本来就会 bootout 一次,这里提前不冲突。
  # 不重启(--no-restart)时没人拉起它,不卸。
  if [ "$NO_RESTART" != 1 ] && [ -e "$FINAL_APP_DIR" ] && launchctl list "$ENGINE_LABEL" >/dev/null 2>&1; then
    launchctl bootout "gui/$(id -u)/$ENGINE_LABEL" 2>/dev/null || true
    ENGINE_BOOTED_OUT=1
    for _ in $(seq 1 20); do
      pgrep -f "^$FINAL_APP_DIR/$ENGINE_PATH_PATTERN" >/dev/null 2>&1 || break
      sleep 0.5
    done
  fi
  if [ -e "$FINAL_APP_DIR" ]; then
    /usr/bin/python3 - "$STAGE" "$FINAL_APP_DIR" <<'SWAP'
import ctypes, sys
libc = ctypes.CDLL("/usr/lib/libSystem.dylib", use_errno=True)
libc.renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
RENAME_SWAP = 0x00000002
if libc.renamex_np(sys.argv[1].encode(), sys.argv[2].encode(), RENAME_SWAP) != 0:
    import os
    sys.exit(f"renamex_np(RENAME_SWAP) failed: {os.strerror(ctypes.get_errno())}")
SWAP
  else
    mv "$STAGE" "$FINAL_APP_DIR"
  fi
  # 必须重指回真实路径。下面 restart 段的 `pgrep -f "^$BIN"`(三处)和
  # `pgrep -f "^$APP_DIR/$ENGINE_PATH_PATTERN"` 匹配的是进程命令行,那是
  # /Applications/... —— 忘了这两行就会永远判定"没起来"然后 exit 1。
  # `open "$APP_DIR"` 同理,不重指就会去打开那个暂存包。
  APP_DIR="$FINAL_APP_DIR"
  BIN="$APP_DIR/Contents/MacOS/lyrimuse"
  echo "==> installed → $FINAL_APP_DIR"
  # 换包前起来的扩展进程还在跑旧代码,系统不会自己换掉它;结束后系统按新包重新拉起。
  pkill -f "^$FINAL_APP_DIR/Contents/PlugIns/LyricsActivity.appex/" || true
  # 换包一完成就记:哪怕后面重启失败,/Applications 里的也已经是这个包,别的会话读记录要看得出来。
  if [ "$CI_SDK" = 1 ]; then
    printf 'kind=ci-sdk\nsdk=%s\nsdk_source=%s\nsnapshot_at=%s\npid=%s\nbundle_ino=%s\n' \
      "$STAMP_SDK" "$CI_SDK_SOURCE" "$SNAPSHOT_AT" "$$" "$(stat -f %i "$FINAL_APP_DIR")" > "$LAST_INSTALL.$$"
    mv "$LAST_INSTALL.$$" "$LAST_INSTALL"
    echo "==> 装的是 --ci-sdk 包(sdk $STAMP_SDK,release 配置),不是普通 dev 包;换回跑一次不带参数的 ./build.sh"
  fi
  # 装上的这一版的 dSYM 按主程序 UUID 另存,后面几次装机覆盖 $DSYM_DIR 之后,遥测和卡顿采样里这一版的偏移照样还原得了
  # (scripts/dsym-archive.sh find <UUID>)。存不成只告警,不影响装机。见 15 章决策 133。
  # 另一台机器编的,调试符号有二十多 MB,不挡装机:后台取回来再存进同一个留存目录,没取成的下一次装机接着取。
  if [ "$REMOTE_BUILT" = 1 ]; then
    rm -rf "$DSYM_ROOT/${ARCHES// /-}"
    "$REMOTE_BUILD" dsym "$REMOTE_DIR/install.json" \
      "head=$SOURCE_HEAD snapshot_at=${SNAPSHOT_AT:-} arches=$ARCHES version=$BUILD_VERSION built_on=mbp" \
      || echo "!! dSYM 没能安排取回(装机不受影响)" >&2
  else
    ./scripts/dsym-archive.sh add "$DSYM_DIR" "head=$SOURCE_HEAD snapshot_at=${SNAPSHOT_AT:-} arches=$ARCHES version=$BUILD_VERSION" \
      || echo "!! dSYM 没能留存(装机不受影响)" >&2
  fi
fi

if [ "$NO_RESTART" = 1 ]; then
  echo "==> built (restart skipped)"
  CMUX_BUILD_RESULT="已构建,未重启"
  exit 0
fi

# 重启方式:**一律 kill 旧实例 + `open -g` 经 LaunchServices 起**。
#
# 之前这里分两支:「开机启动」开着时 job 归 launchd 管、用 `launchctl kickstart -k`
# 重启受管进程(再加一套 LWCR 陈旧签名约束失败时 bootout+bootstrap 的自愈)。那条路的代价当天
# 才量出来 —— launchd 直接 exec 二进制拉起的 App 是 `spawn type = daemon`,launchd 对没写
# ProcessType 的 job "apply light resource limits":主线程 97% 的时间跑在调度优先级 20(utility
# 档),正常 App(Music / Finder)是 46;灵动岛动画专项的 System Trace 就是这么看出来的(05 章
# 决策 #25)。「开机启动」因此改成系统登录项(SMAppService.mainApp,LoginItemManager),登录时由
# LaunchServices 按 App 身份起;开发重启也走同一条 LaunchServices 路,装完的进程跟用户登录时
# 拿到的是同一种进程(优先级、单实例、App Nap 策略全一样),不再有"launchd 那份 vs open 那份"
# 两种形态。`open -g` 不把 App 激活到前台(它是 .accessory,激活也没窗口可给,但少一次抢焦点)。
#
# 旧方案的 LaunchAgent job 若在这台机器的本次登录里还挂着(升级前登录时 launchd 加载的,plist
# 文件本身 App 启动时已经删掉),先 bootout 它:它的进程就是旧实例,bootout 顺带把它停掉,而且
# 不 bootout 的话它留在 launchd 里也没有害处(没有 KeepAlive、plist 已删,下次登录不再加载),
# 只是 `launchctl list` 还查得到会让人误判「开机启动还是老方式」。
if launchctl list "$LABEL" >/dev/null 2>&1; then
  echo "==> legacy LaunchAgent job $LABEL is still loaded in this login session; booting it out"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  sleep 1
fi
# 旧实例的 pid **必须**记下来给最后那道校验用 —— 见下面 "pid 没变" 那一段。
# 按命令行匹配时一律锚在开头(`^$BIN`):命令行中间带这个路径的别的进程(会话里跑 `./build.sh …; strings $BIN` 的那层
# shell)也会匹配上,会被当成旧实例杀掉。见 15 章决策 119。
OLD_PIDS="$(pgrep -f "^$BIN" 2>/dev/null | tr '\n' ' ' || true)"
if [ -n "$OLD_PIDS" ]; then
  echo "==> stopping running instance (pid ${OLD_PIDS% })"
  kill $OLD_PIDS 2>/dev/null || true
  # 等它真的退出:旧进程还在时 `open` 只会把它激活、不会起新二进制(LaunchServices 单实例)。
  for _ in 1 2 3 4 5; do
    pgrep -f "^$BIN" >/dev/null 2>&1 || break
    sleep 1
  done
fi
# 记下旧引擎的 pid,给末尾「新引擎起来了没有」那道确认用。必须在 open 之前取:
# App 一起来就会自己重装引擎(见末尾那段)。
ENGINE_BIN="$APP_DIR/Contents/Resources/$ENGINE_NAME"
OLD_ENGINE_PIDS="$(pgrep -f "^$APP_DIR/$ENGINE_PATH_PATTERN" 2>/dev/null | tr '\n' ' ' || true)"
echo "==> launching via LaunchServices (open -g)"
cmux_stage 0.92 "重启 App"
open -g "$APP_DIR"
# 最多等 10 秒而不是固定 sleep 2:首次 open 一个新 bundle(换过 bundle id、或刚装到新路径)LaunchServices 要先注册,
# 2 秒经常不够 —— 实测被误判成「没起来」(进程其实起了)。
pid=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  pid="$(pgrep -f "^$BIN" 2>/dev/null | tr '\n' ' ' || true)"
  [ -n "$pid" ] && break
  sleep 1
done
# 换包前卸过引擎(见上面换包那段),又走不到下面的重装段时(App 没起来、旧实例没退)把它装回去:
# App 的对账只在它自己启动时跑,不装回去的话歌词、推送一直停着,比装机之前还糟。
restore_engine_job() {
  [ "${ENGINE_BOOTED_OUT:-0}" = 1 ] || return 0
  local plist="$HOME/Library/LaunchAgents/$ENGINE_LABEL.plist"
  [ -f "$plist" ] || return 0
  launchctl bootstrap "gui/$(id -u)" "$plist" 2>/dev/null || true
  echo "!! 歌词引擎换包前卸掉过,已重新装回;App 这次没换上,重跑 build.sh。" >&2
}
if [ -z "$pid" ]; then
  echo "!! $APP_NAME not running — check $LOG_FILE" >&2
  restore_engine_job
  exit 1
fi
# pid 没变 = 上面那次 kill 没能把旧实例送走,`open -g` 撞上 LaunchServices 单实例只是把它
# **激活**了一下 —— 磁盘上已经是新二进制,内存里跑的还是旧的。此前这里只判 `[ -n "$pid" ]`,
# 于是这种情况照样打印 "running, pid N" 并 EXIT=0:**假成功**,而后面一切"真机验证"都在验
# 旧代码,查起来极难(看起来一切正常,只是改动"没生效")。
#
# 实测踩到。当时 App 拒绝退出,系统日志三行写得很直白:
#   [AppKit:Application] terminate:
#   [AppKit:Application] App termination blocked by modal sheet
#   [AppKit:Application] Termination aborted
# 开着的是「解析决策」那张 sheet。**AppKit 在有 modal sheet 时会把 terminate 整个取消掉**,
# 所以这不是"等久一点"能解决的(实测 SIGTERM 之后再等 10 秒仍然活着),只能如实报错、
# 把该关的东西告诉人。
if [ -n "$OLD_PIDS" ] && [ "$pid" = "$OLD_PIDS" ]; then
  echo "!! $APP_NAME 旧实例没有退出(pid 仍是 ${pid% })。磁盘上已是新二进制,但内存里跑的还是旧的。" >&2
  echo "!! 最常见的原因:App 有 modal sheet 开着(设置 / 解析决策 / 搜索候选歌词 等弹窗)," >&2
  echo "!! AppKit 会把 terminate 整个取消掉,等多久都没用 —— 关掉那张面板再跑一次就行。" >&2
  echo "!! 想确认是不是这个原因:/usr/bin/log show --last 5m --predicate 'process == \"lyrimuse\"' | grep 'blocked by'" >&2
  restore_engine_job
  exit 1
fi
echo "==> $APP_NAME running, pid ${pid% }${CI_SDK_SOURCE:+(--ci-sdk 包,sdk $STAMP_SDK)}"
CMUX_BUILD_RESULT="App pid ${pid% }${CI_SDK_SOURCE:+,--ci-sdk 包 sdk $STAMP_SDK}"
cmux_stage 0.96 "等引擎起来"

# 引擎是独立的一份 launchd job(com.lyrimuse.collector),上面那一整套 kickstart/
# bootout 只管 $LABEL 这个 App job，从来没管过它 —— 而这个脚本每跑一次，都会把
# 包里的引擎删掉重拷、再 `codesign --force --sign -` 重签一遍(见上面那一步)，
# cdhash 必然变。于是:
#
#   1. 正在跑的老引擎因为二进制被换掉，下次缺页时被 SIGKILL;
#   2. launchd(KeepAlive=true)想拉起新的，但它给这个 job 缓存的 LWCR
#      (Lightweight Code Requirement)还绑在旧 cdhash 上 —— 新二进制被内核直接拒绝，
#      崩溃报告里写得很明白:CODESIGNING / "Launch Constraint Violation" +
#      SIGKILL (Code Signature Invalid)，launchctl 那边则是 exit 78 EX_CONFIG、
#      job state = spawn failed;
#   3. KeepAlive 会一直重试一直失败(实测抓到时 runs 已经 127 次)，
#      引擎就此永久躺平 —— 歌词解析、scrobble、relay 全停，而 App 本身活得好好的，
#      表现成"这首歌一直没歌词、歌词管理也没条目"，极难联想到是构建脚本干的。
#
# 所以引擎的 job 每次构建都必须完整卸载重装(bootout + bootstrap)。
#
# 谁来做:用户开着后台服务(np:collectorServiceEnabled = 1)时,**交给 App**。App 一启动就跑
# EngineServiceManager.reconcileAfterLaunch,看到引擎二进制的指纹变了,会自己
# bootout → 写 plist → bootstrap,并记下新指纹。这里再动一遍就是两边同时对同一个 label
# 停止 / 装回,互相把对方刚拉起的进程杀掉(刚起的引擎还在加载缓存、没装信号处理,
# 被杀连退出日志都没有),脚本这边 sleep 两秒再看自然常常是「没在跑」。
# 服务开关不是 1(plist 是手动装的)时 App 不管它,才由这里重装。两条路都**不**跟
# `kickstart -k`:bootstrap 按 RunAtLoad 已经拉起了进程,-k 杀的正是它,还要白等 10 秒宽限。
#
# 最后确认新引擎起来了:pid 不在 open 之前记下的那组里。等 60 秒:App 的对账排在它启动
# 流程之后,引擎自己加载缓存也要十几秒。
# ENGINE_LABEL 在上面跟 APP_NAME 一起定义。
ENGINE_PLIST="$HOME/Library/LaunchAgents/$ENGINE_LABEL.plist"
if [ -f "$ENGINE_PLIST" ]; then
  if [ "$(defaults read "$LABEL" np:collectorServiceEnabled 2>/dev/null || true)" = 1 ]; then
    echo "==> waiting for the app to reinstall the engine job"
  else
    echo "==> reloading engine job (refreshing its launch constraint)"
    launchctl bootout "gui/$(id -u)/$ENGINE_LABEL" 2>/dev/null || true
    sleep 1
    launchctl bootstrap "gui/$(id -u)" "$ENGINE_PLIST" 2>/dev/null || true
  fi
  # 认 launchd 记下的这个 job 的 pid,不按命令行 pgrep:App 这期间起的引擎子命令(version、歌词搜索、统计)也匹配得上,
  # 手动装的旧 plist 指着别的路径时又匹配不上。
  cpid=""
  for _ in $(seq 1 60); do
    p="$(launchctl print "gui/$(id -u)/$ENGINE_LABEL" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }' || true)"
    if [ -n "$p" ]; then
      case " $OLD_ENGINE_PIDS " in
        *" $p "*) ;;
        *) cpid="$p" ;;
      esac
    fi
    [ -n "$cpid" ] && break
    sleep 1
  done
  if [ -n "$cpid" ]; then
    echo "==> $ENGINE_NAME running, pid $cpid"
  else
    # 不 exit 1:App 本身已经起来了，引擎没起来是个独立故障，值得刺眼但不该让
    # 整个构建被判失败(而且这条分支真出现时，多半要人去看崩溃报告)。
    echo "!! $ENGINE_NAME not running (no new process within 60s) — launchctl print gui/$(id -u)/$ENGINE_LABEL" >&2
  fi
fi

# 普通装机全部成功(App 起来了、要等的引擎也起来了)才记下来,给排队在后面的合并用,见 coalesce_if_installed。
if [ "$PLAIN_INSTALL" = 1 ] && [ -n "$SNAPSHOT_AT" ] && { [ ! -f "$ENGINE_PLIST" ] || [ -n "${cpid:-}" ]; }; then
  printf 'kind=plain\nbuilt_on=%s\nsdk=%s\nsnapshot_at=%s\npid=%s\nbundle_ino=%s\n' \
    "$([ "$REMOTE_BUILT" = 1 ] && echo mbp || echo local)" "$STAMP_SDK" "$SNAPSHOT_AT" "$$" "$(stat -f %i "$FINAL_APP_DIR")" > "$LAST_INSTALL.$$"
  mv "$LAST_INSTALL.$$" "$LAST_INSTALL"
fi
