#!/bin/bash
# 把安装包解开、真的把 App 启动起来,看它活不活得住。release.yml 的 intel-launch 作业在 Intel 机器上跑它,过不了就不发布。
#
#     lyrimuse/scripts/check-app-launch.sh <.tar.xz | .zip | .dmg | Lyrimuse.app> <arm64|x86_64>
#
# 第二个参数是这台机器该是的架构:对不上就报错,免得 runner 换了机型、Intel 包其实是经 Rosetta 跑的还算通过。
# 查这几样:① App 起来之后一直活着(默认盯 40 秒);② 引擎被它拉起来(launchd job 注册得上);③ 深链 debug/state 写得出
# 状态文件(主线程在转、界面那一层装配完了);④ 没有新的崩溃报告。
#
# 只给一次性的 CI 机器用:它会写这个 App 的偏好(跳过引导、开后台服务和调试深链、关匿名统计、关自动检查更新)、注册引擎的 launchd job。
# 不在 GitHub Actions 里、包又是正式的 bundle id 时拒绝跑,别碰到人正在用的那份。本机验脚本自己用改过 bundle id 的隔离副本,
# 环境变量 LYRIMUSE_LAUNCH_CHECK_SEND_URL=<程序>(收「pid 网址」两个参数)换掉送深链的办法,
# LYRIMUSE_LAUNCH_CHECK_STATE=<路径> 指出状态文件在哪。见 15 章决策 190。
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/runner-gpu.sh"

usage="用法: check-app-launch.sh <.tar.xz|.zip|.dmg|Lyrimuse.app> <arm64|x86_64>"
package="${1:?$usage}"
want_arch="${2:?$usage}"
soak="${LYRIMUSE_LAUNCH_CHECK_SECONDS:-40}"

[ -e "$package" ] || { echo "!! 找不到 $package" >&2; exit 2; }
host_arch="$(uname -m)"
if [ "$host_arch" != "$want_arch" ]; then
  echo "!! 这台机器是 $host_arch,要在 $want_arch 上验" >&2
  exit 1
fi

work="$(cd "$(mktemp -d)" && pwd -P)"
app_pid=""
engine_label=""
passed=0
# 自带的 bash 3.2 因变量没定义退出时,EXIT trap 里最后一条命令的结果会盖掉退出码、变成 0:没走到最后一行一律按没过退出。
cleanup() {
  if [ -n "$engine_label" ]; then launchctl bootout "gui/$(id -u)/$engine_label" 2>/dev/null || true; fi
  if [ -n "$app_pid" ]; then
    kill "$app_pid" 2>/dev/null || true
    # 卡死的 App 不理 SIGTERM,直接 wait 会一直等到作业超时:最多等 5 秒,还在就强杀。
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$app_pid" 2>/dev/null || break
      sleep 0.5
    done
    kill -9 "$app_pid" 2>/dev/null || true
    wait "$app_pid" 2>/dev/null || true
  fi
  if [ -d "$work/mount" ]; then hdiutil detach "$work/mount" -force -quiet 2>/dev/null || true; fi
  rm -rf "$work"
  if [ "$passed" != 1 ]; then exit 1; fi
}
trap cleanup EXIT

mkdir "$work/app"
case "$package" in
  *.tar.xz) /usr/bin/tar -zxC "$work/app" < "$package" ;;
  *.zip) ditto -x -k "$package" "$work/app" ;;
  *.dmg)
    mkdir "$work/mount"
    hdiutil attach "$package" -readonly -nobrowse -noautoopen -mountpoint "$work/mount" -quiet
    ditto "$work/mount/Lyrimuse.app" "$work/app/Lyrimuse.app"
    hdiutil detach "$work/mount" -quiet || hdiutil detach "$work/mount" -force -quiet
    rmdir "$work/mount"
    ;;
  *.app|*.app/) ditto "${package%/}" "$work/app/Lyrimuse.app" ;;
  *) echo "!! 不认识的格式:$package" >&2; exit 2 ;;
esac
app="$work/app/Lyrimuse.app"
main="$app/Contents/MacOS/lyrimuse"
[ -x "$main" ] || { echo "!! $package 里没有 Lyrimuse.app 的主程序" >&2; exit 1; }
bundle_id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
if [ "${GITHUB_ACTIONS:-}" != true ] && [ "$bundle_id" = me.yudaotor.lyrimuse ]; then
  echo "!! 不在 GitHub Actions 里,不启动正式 bundle id 的包(会动到这台机器上正在用的那份)" >&2
  exit 2
fi
echo "==> $(basename "$package"):$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"),主程序 $(lipo -archs "$main"),这台机器 ${host_arch}、macOS $(sw_vers -productVersion)"
codesign -v --deep --strict "$app"

for pair in np:hasCompletedOnboarding=YES np:collectorServiceEnabled=YES debug:deepLinks=YES np:telemetryEnabled=NO \
    np:launchAtLoginEnabled=NO     SUEnableAutomaticChecks=NO SUAutomaticallyUpdate=NO; do
  defaults write "$bundle_id" "${pair%%=*}" -bool "${pair#*=}"
done

state="${LYRIMUSE_LAUNCH_CHECK_STATE:-$HOME/Library/Caches/$bundle_id/debug/state.json}"
reports="$HOME/Library/Logs/DiagnosticReports"
rm -f "$state"
touch "$work/started"

fail() {
  echo "!! $1" >&2
  echo "---- App 的输出(末尾)----" >&2
  app_output | tail -40 >&2 || true
  # 系统写崩溃报告要几秒:App 已经没了就等它,最多 90 秒(刚开机的测试机上要将近一分钟)。
  local report=""
  for _ in $(seq 90); do
    report="$(new_crash_reports | head -1)"
    if [ -n "$report" ] || app_alive; then break; fi
    sleep 1
  done
  if [ -n "$report" ]; then
    echo "---- $report ----" >&2
    crash_summary "$report" >&2 || head -c 6000 "$report" >&2 || true
  fi
  exit 1
}
# 只打定位用得上的几段:.ips 开头几千字节全是机器信息,崩溃的那条线程在后面。
crash_summary() {
  /usr/bin/python3 -I -c '
import json, sys
body = json.loads(open(sys.argv[1], encoding="utf-8").read().split("\n", 1)[1])
for key in ("exception", "termination", "asi", "lastExceptionBacktrace"):
    if key != "lastExceptionBacktrace" and body.get(key):
        print(key, json.dumps(body[key], ensure_ascii=False))
images = body.get("usedImages", [])
def frames(title, items):
    print(title)
    for f in items[:60]:
        name = images[f["imageIndex"]].get("name", "?") if f.get("imageIndex", -1) < len(images) else "?"
        print("  %s  %s + %s" % (name, f.get("symbol", "?"), f.get("symbolLocation", f.get("imageOffset"))), "imageOffset=%s" % f.get("imageOffset"))
if body.get("lastExceptionBacktrace"):
    frames("lastExceptionBacktrace", body["lastExceptionBacktrace"])
thread = body["threads"][body.get("faultingThread", 0)]
frames("崩溃的线程 %s" % (thread.get("queue") or thread.get("name") or body.get("faultingThread")), thread["frames"])
' "$1"
}
# App 启动第一步就把标准输出和标准错误改接到自己的日志(StandardStreamRedirect),之后的输出都在那一份里,app.log 只有改接之前的。
own_log="$HOME/Library/Logs/Lyrimuse/lyrimuse-app.log"
own_log_start="$(( $(stat -f %z "$own_log" 2>/dev/null || echo 0) + 1 ))"
app_output() {
  cat "$work/app.log"
  if [ -f "$own_log" ]; then tail -c "+$own_log_start" "$own_log"; fi
}
new_crash_reports() { find "$reports" -maxdepth 1 -name "lyrimuse*.ips" -newer "$work/started" 2>/dev/null || true; }
app_alive() { kill -0 "$app_pid" 2>/dev/null; }
engine_pid() { pgrep -f "^$app/Contents/Resources/lyrimuse-engine" 2>/dev/null | head -1 || true; }
send_url() {
  if [ -n "${LYRIMUSE_LAUNCH_CHECK_SEND_URL:-}" ]; then
    "$LYRIMUSE_LAUNCH_CHECK_SEND_URL" "$app_pid" "$1" >/dev/null
  else
    open -g -a "$app" "$1"
  fi
}

# 测试机的虚拟显卡会让系统断言失败、把 App 带倒(见 runner-gpu.sh):只在那种机器上让 Metal 断言改成只打印,别的机器照系统默认终止。
# 只传给这一次启动的主程序;引擎由 launchd 拉起,拿不到它。改成只打印之后别的 Metal 断言也不再终止 App,所以最后要翻 App 的输出把它们找出来。
metal_env=()
if [ "${GITHUB_ACTIONS:-}" = true ] && metal_archive_quirk "$host_arch" "$(sw_vers -productVersion)" \
    "$(sysctl -n kern.hv_vmm_present 2>/dev/null || true)" "$(system_profiler SPDisplaysDataType 2>/dev/null || true)"; then
  metal_env=(METAL_ERROR_MODE=3)
  echo "::notice title=虚拟显卡::这台测试机的虚拟显卡会让系统的 RenderBox 断言失败,这次启动让 Metal 断言只打印、不终止 App。App 能不能起来照查,画面画得对不对没有验到"
fi
/usr/bin/env ${metal_env[@]+"${metal_env[@]}"} "$main" > "$work/app.log" 2>&1 &
app_pid=$!
begin="$SECONDS"
engine=""
while [ "$((SECONDS - begin))" -lt "$soak" ]; do
  app_alive || fail "App 启动 $((SECONDS - begin)) 秒后退出了"
  if [ -z "$engine" ]; then
    engine="$(engine_pid)"
    if [ -n "$engine" ]; then
      engine_label="$(launchctl list | awk -v pid="$engine" '$1 == pid { print $3 }')"
      echo "    引擎起来了:pid $engine,launchd job ${engine_label:-(没查到)}($((SECONDS - begin)) 秒)"
    fi
  fi
  sleep 1
done
echo "    App 活过 $soak 秒:pid $app_pid"
[ -n "$engine" ] || fail "App 起来了,引擎没有被拉起来"
[ -n "$(engine_pid)" ] || fail "引擎起来过,又没了"

for try in 1 2 3 4 5; do
  send_url "lyrimuse://debug/state" || true
  for _ in 1 2 3 4 5; do
    if [ -s "$state" ]; then break 2; fi
    sleep 1
  done
done
[ -s "$state" ] || fail "深链 debug/state 发了 $try 次,没写出 $state"
/usr/bin/python3 -I -c '
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
assert isinstance(state, dict) and "windows" in state, "状态文件里没有 windows"
print("    debug/state 写得出:%d 项,%d 扇窗口" % (len(state), len(state["windows"])))
' "$state" || fail "状态文件读不了"
app_alive || fail "发过深链之后 App 没了"
[ -z "$(new_crash_reports)" ] || fail "启动期间有新的崩溃报告"
if [ "${#metal_env[@]}" != 0 ]; then
  [ -f "$own_log" ] || fail "没有 $own_log,没法确认有没有别的 Metal 断言失败"
  app_output > "$work/output.log"
  unexpected="$(unexpected_metal_failures < "$work/output.log")"
  [ -z "$unexpected" ] || fail "启动期间有别的 Metal 断言失败:$unexpected"
  known="$(/usr/bin/grep -cF 'sliceIDForDevice:' "$work/output.log" || true)"
  echo "    App 的输出里没有别的 Metal 断言失败(认得的那一种 $known 次)"
  if [ "$known" = 0 ]; then
    echo "::warning title=虚拟显卡::这台测试机上没再出现认得的那种断言失败,runner-gpu.sh 的特殊处理可能可以撤了"
  fi
fi
passed=1
echo "    启动自检通过"
