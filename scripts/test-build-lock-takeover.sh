#!/bin/bash
# build.sh 排队锁接管闸(<锁>.takeover)自测:改了 build.sh 或它 source 的 heavy-gate.sh 就跑一遍,不编译、
# 不碰真的排队锁。把 build.sh 和 heavy-gate.sh 拷进临时树,HOME 指到临时目录(排队锁跟着落进去),带一个不认识的参数跑:
# 拿到排队锁之后解析参数时退出 2,退出码 2 = 拿到了锁,75 = 排到了排队上限。
# 用法:scripts/test-build-lock-takeover.sh [仓库根,默认本脚本上一级](读 <仓库根>/lyrimuse/build.sh 和 <仓库根>/scripts/heavy-gate.sh)
# 每项打 ok / FAIL,最后一行 all ok 或 N failure(s),退出码对应。
# 测的是 15 章决策 119、144:排队锁的持有者不在了才接管;接管闸按持有者判陈旧(活着的不删、pid 复用照样回收、被 SIGKILL 的
# 马上回收、没写上 owner 的仍按一分钟),拿着接管闸时被 TERM 放回,接管闸被占时排队不空转、照样看排队上限;15 章决策 148:
# 一次性的排队提示在等的东西变了(接管闸被占 ↔ 另一个 build.sh 在跑)时再打一次。
# 不赌时序(同 test-heavy-gate.sh,15 章决策 148 补记):等 build.sh 停进接管闸、打出排队提示都按墙上时间等事件,最多 30 秒;
# 排队锁里的 pid 写临时文件再 mv(直接 > 会先清空,build.sh 恰好读到空行就当成没写 pid);假的 build.sh 换成自己的
# 命令行之后才写进锁里(不然 build.sh 读到的还是 fork 出来的测试脚本,当陈旧锁接管);占着的进程睡 300 秒,用完统一杀掉。
set -u
unset LYRIMUSE_BUILD_WAIT_MAX LYRIMUSE_SIGN_ID LYRIMUSE_VERSION LYRIMUSE_NO_SOURCE_SNAPSHOT LYRIMUSE_MEDIA_CONTROL_PREFIX \
  LYRIMUSE_RELEASE_BUILD LYRIMUSE_HEAVY_GATE_TOKEN LYRIMUSE_HEAVY_GATE_DIR CMUX_WORKSPACE_ID
export LYRIMUSE_BUILD_NO_COALESCE=1
ROOT="$(cd "${1:-$(dirname "$0")/..}" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/build-lock-takeover-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo/lyrimuse" "$T/repo/scripts"
cp "$ROOT/lyrimuse/build.sh" "$T/repo/lyrimuse/build.sh"
cp "$ROOT/scripts/heavy-gate.sh" "$T/repo/scripts/heavy-gate.sh"
B="$T/repo/lyrimuse/build.sh"
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1${2:+
     $2}"; fails=$((fails + 1)); }

# 后台跑一条命令,最多等 $1 秒;超时就杀掉并返回 124(macOS 没有 timeout 命令)。
bounded() {
  local secs="$1" pid i=0
  shift
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$i" -ge $((secs * 10)) ]; then
      pkill -TERM -P "$pid" 2>/dev/null; kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.1
    i=$((i + 1))
  done
  wait "$pid"
}
# wait_until <秒> <命令…>:等到命令成功,最多 <秒> 秒(按墙上时间,负载高时轮得少也等足);到点还不成立返回 1。
wait_until() {
  local end=$(( $(date +%s) + $1 ))
  shift
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep 0.05
  done
}
# set_lock_pid <pid>:整份替换排队锁里的 pid。
set_lock_pid() { echo "$1" > "$LOCK/pid.tmp" && mv -f "$LOCK/pid.tmp" "$LOCK/pid"; }

# setup <名>:一个独立的 HOME,里面的排队锁是被 SIGKILL 的 build.sh 留下的(pid 已经不在)。设 H、LOCK、GATE。
setup() {
  local dead
  H="$T/$1"
  LOCK="$H/Library/Caches/lyrimuse-build.sh.lock"
  GATE="$LOCK.takeover"
  mkdir -p "$LOCK"
  sleep 300 & dead=$!; kill -9 $dead; wait $dead 2>/dev/null
  echo "$dead" > "$LOCK/pid"
}
# run_build <HOME> [环境变量…]:跑一次 build.sh,输出写 $H/out。
run_build() {
  local home="$1"
  shift
  env HOME="$home" "$@" bash "$B" --takeover-selftest > "$home/out" 2>&1
}
two_minutes_ago() { date -v-120S +%Y%m%d%H%M.%S; }

# 1. 没有接管闸:陈旧锁马上接管,拿到锁,接管闸不留。
setup c1
bounded 30 run_build "$H"
rc=$?
if [ "$rc" = 2 ] && [ ! -e "$GATE" ]; then ok "排队锁的持有者不在了:接管、拿到锁,接管闸不留"; else fail "排队锁的持有者不在了:接管" "退出码 $rc,$(tail -2 "$H/out")"; fi

# 2. 接管闸持有者活着、闸目录建了两分钟:不删,排到排队上限退出 75,闸原样还在。
setup c2
sleep 300 & h2=$!
mkdir "$GATE"; printf '%s\ntakeover\n%s\n' "$h2" "$(date +%s)" > "$GATE/owner"
touch -t "$(two_minutes_ago)" "$GATE"
bounded 30 run_build "$H" LYRIMUSE_BUILD_WAIT_MAX=1
rc=$?
if [ "$rc" = 75 ] && [ "$(sed -n 1p "$GATE/owner" 2>/dev/null)" = "$h2" ] && [ -d "$LOCK" ]; then
  ok "接管闸持有者活着(建了两分钟)不当陈旧删"
else fail "接管闸持有者活着(建了两分钟)不当陈旧删" "退出码 $rc,闸 owner:$(sed -n 1p "$GATE/owner" 2>/dev/null)"; fi
if grep -q "接管闸被 pid $h2 占着" "$H/out" 2>/dev/null; then ok "排队提示写出接管闸被谁占着"; else fail "排队提示写出接管闸被谁占着" "$(head -3 "$H/out")"; fi

# 3. pid 被复用:owner 记的开始时刻在那个 pid 的进程起来之前十分钟,当作 SIGKILL 留下的闸回收,马上拿到锁。
setup c3
mkdir "$GATE"; printf '%s\ntakeover\n%s\n' "$h2" "$(( $(date +%s) - 600 ))" > "$GATE/owner"
bounded 30 run_build "$H"
rc=$?
if [ "$rc" = 2 ] && [ ! -e "$GATE" ]; then ok "pid 复用照样回收"; else fail "pid 复用照样回收" "退出码 $rc,$(tail -2 "$H/out")"; fi
kill "$h2" 2>/dev/null; wait "$h2" 2>/dev/null

# 4. 接管闸持有者被 SIGKILL(闸刚建):马上回收,不等一分钟。
setup c4
sleep 300 & dead=$!; kill -9 $dead; wait $dead 2>/dev/null
mkdir "$GATE"; printf '%s\ntakeover\n%s\n' "$dead" "$(date +%s)" > "$GATE/owner"
bounded 30 run_build "$H"
rc=$?
if [ "$rc" = 2 ] && [ ! -e "$GATE" ]; then ok "持有者被 SIGKILL 马上回收"; else fail "持有者被 SIGKILL 马上回收" "退出码 $rc,$(tail -2 "$H/out")"; fi

# 5. 没写上 owner 的闸(建了目录就被杀):刚建的不删、排到上限;一分钟前建的回收。
setup c5
mkdir "$GATE"
bounded 30 run_build "$H" LYRIMUSE_BUILD_WAIT_MAX=1
rc=$?
if [ "$rc" = 75 ] && [ -d "$GATE" ]; then ok "没写 owner、刚建的接管闸不删"; else fail "没写 owner、刚建的接管闸不删" "退出码 $rc"; fi
touch -t "$(two_minutes_ago)" "$GATE"
bounded 30 run_build "$H"
rc=$?
if [ "$rc" = 2 ] && [ ! -e "$GATE" ]; then ok "没写 owner、一分钟前建的接管闸回收"; else fail "没写 owner、一分钟前建的接管闸回收" "退出码 $rc"; fi

# 6. 拿着接管闸时被 TERM:EXIT trap 放回接管闸,排着的马上拿到锁。cat 换成桩:接管闸在时读排队锁的 pid 就停住
#    (记下自己的 pid、一直睡到被杀),build.sh 正好停在闸里。
setup c6
mkdir -p "$T/shim6"
cat > "$T/shim6/cat" <<EOF
#!/bin/sh
case "\$1" in
  "$LOCK/pid") if [ -d "$GATE" ] && [ ! -e "$T/cat.pid" ]; then echo \$\$ > "$T/cat.pid"; exec /bin/sleep 300; fi ;;
esac
exec /bin/cat "\$@"
EOF
chmod +x "$T/shim6/cat"
env HOME="$H" PATH="$T/shim6:$PATH" bash "$B" --takeover-selftest > "$H/out" 2>&1 &
b6=$!
wait_until 30 test -s "$T/cat.pid"
before="$(sed -n 1p "$GATE/owner" 2>/dev/null)"
kill -TERM "$b6"
kill "$(/bin/cat "$T/cat.pid" 2>/dev/null)" 2>/dev/null
wait "$b6" 2>/dev/null
rc=$?
if [ -s "$T/cat.pid" ] && [ "$before" = "$b6" ] && [ ! -e "$GATE" ]; then
  ok "拿着接管闸被 TERM 时放回(退出码 $rc)"
else fail "拿着接管闸被 TERM 时放回" "停住了:$([ -s "$T/cat.pid" ] && echo 是 || echo 否),闸 owner ${before:-?}(build.sh $b6),退出码 $rc,闸还在:$([ -e "$GATE" ] && echo 是 || echo 否)"; fi
bounded 30 run_build "$H"
rc=$?
if [ "$rc" = 2 ]; then ok "接管闸放回后排着的马上拿到锁"; else fail "接管闸放回后排着的马上拿到锁" "退出码 $rc"; fi

# 7. 被占时不空转:接管闸被活着的进程一直拿着,排着的先隔 0.1 秒再试一次,之后跟普通排队一样每 2 秒一轮,到排队上限
#    退出 75。sleep 换成记账的桩,数一共睡了几次、每次多久。
setup c7
mkdir -p "$T/shim7"
sleep 300 & h7=$!
mkdir "$GATE"; printf '%s\ntakeover\n%s\n' "$h7" "$(date +%s)" > "$GATE/owner"
printf '#!/bin/sh\necho "$1" >> "%s"\nexec /bin/sleep "$@"\n' "$T/sleeps" > "$T/shim7/sleep"
chmod +x "$T/shim7/sleep"
bounded 30 run_build "$H" PATH="$T/shim7:$PATH" LYRIMUSE_BUILD_WAIT_MAX=2
rc=$?
n="$(wc -l < "$T/sleeps" 2>/dev/null | tr -d ' ')"
if [ "$rc" = 75 ] && [ "${n:-99}" -le 4 ] && ! grep -qx '0.2' "$T/sleeps"; then
  ok "被占时不空转(睡了 $n 次:$(tr '\n' ' ' < "$T/sleeps"))"
else fail "被占时不空转" "退出码 $rc,睡了 ${n:-?} 次:$(sort "$T/sleeps" 2>/dev/null | uniq -c | tr '\n' ' ')"; fi
kill "$h7" 2>/dev/null; wait "$h7" 2>/dev/null

# 8～9. 排队提示跟着在等什么走:等的东西变了再打一次。假的 build.sh 是一个叫 build.sh 的 sh 脚本(命令行里有 build.sh,
#      排队锁当它活着),排队锁里写它的 pid。每次只睡 1 秒、睡满参数那么多次:杀掉它时留下的 sleep 最多再活 1 秒。
mkdir -p "$T/fake"
printf '#!/bin/sh\ni=0\nwhile [ "$i" -lt "$1" ]; do /bin/sleep 1; i=$((i + 1)); done\n' > "$T/fake/build.sh"
chmod +x "$T/fake/build.sh"
# start_fake <秒>:起一个假的 build.sh,等它的命令行换成 build.sh 再返回,pid 放 FAKE。负载高时 fork 出来还没 exec,
# 命令行还是测试脚本自己,build.sh 读到会当陈旧锁接管。
is_fake_running() { case "$(ps -p "$1" -o command= 2>/dev/null)" in *fake/build.sh*) return 0 ;; esac; return 1; }
start_fake() {
  "$T/fake/build.sh" "$1" 2>/dev/null &
  FAKE=$!
  wait_until 30 is_fake_running "$FAKE"
}
# wait_for <文件> <要出现的字串>:最多等 30 秒。
wait_for() { wait_until 30 grep -qF "$2" "$1" 2>/dev/null; }
# wait_exit <pid>:等它退出(最多 30 秒)、返回它的退出码;超时杀掉返回 124。
gone() { ! kill -0 "$1" 2>/dev/null; }
wait_exit() {
  if wait_until 30 gone "$1"; then wait "$1"; return; fi
  kill -TERM "$1" 2>/dev/null; wait "$1" 2>/dev/null
  return 124
}
stop_fake() { pkill -P "$1" 2>/dev/null; kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }

# 8. 先是陈旧锁、接管闸被占着(打「接管闸被占着」),闸的持有者接管后自己拿到了锁:排着的接着等它,要再打一次
#    「另一个 build.sh 正在跑(pid …)」。它结束后照常接管、拿到锁。
setup c8
sleep 300 & h8=$!
mkdir "$GATE"; printf '%s\ntakeover\n%s\n' "$h8" "$(date +%s)" > "$GATE/owner"
env HOME="$H" bash "$B" --takeover-selftest > "$H/out" 2>&1 &
b8=$!
wait_for "$H/out" "接管闸被 pid $h8 占着"; n1=$?
start_fake 300; f8=$FAKE
set_lock_pid "$f8"
rm -f "$GATE/owner"; rmdir "$GATE"; kill "$h8" 2>/dev/null; wait "$h8" 2>/dev/null
wait_for "$H/out" "另一个 build.sh 正在跑(pid $f8)"; n2=$?
stop_fake "$f8"
wait_exit "$b8"; rc=$?
if [ "$n1" = 0 ] && [ "$n2" = 0 ] && [ "$rc" = 2 ]; then
  ok "接管闸被占着之后换成等另一个 build.sh:再打一次排队提示"
else fail "接管闸被占着之后换成等另一个 build.sh:再打一次排队提示" "第一条:$n1,第二条:$n2,退出码 $rc;输出:$(grep '^==>' "$H/out" | tr '\n' ' ')"; fi

# 9. 反过来:先等另一个 build.sh(打「另一个 build.sh 正在跑」),它被杀了、接管闸正被别的活着的进程占着:
#    再打一次「接管闸被 pid … 占着」。闸的持有者也被杀后照常回收、接管、拿到锁。
setup c9
start_fake 300; f9=$FAKE
set_lock_pid "$f9"
env HOME="$H" bash "$B" --takeover-selftest > "$H/out" 2>&1 &
b9=$!
wait_for "$H/out" "另一个 build.sh 正在跑(pid $f9)"; n1=$?
sleep 300 & h9=$!
mkdir "$GATE"; printf '%s\ntakeover\n%s\n' "$h9" "$(date +%s)" > "$GATE/owner"
stop_fake "$f9"
wait_for "$H/out" "接管闸被 pid $h9 占着"; n2=$?
kill "$h9" 2>/dev/null; wait "$h9" 2>/dev/null
wait_exit "$b9"; rc=$?
if [ "$n1" = 0 ] && [ "$n2" = 0 ] && [ "$rc" = 2 ]; then
  ok "等另一个 build.sh 之后换成接管闸被占着:再打一次排队提示"
else fail "等另一个 build.sh 之后换成接管闸被占着:再打一次排队提示" "第一条:$n1,第二条:$n2,退出码 $rc;输出:$(grep '^==>' "$H/out" | tr '\n' ' ')"; fi

if [ "$fails" = 0 ]; then echo "all ok"; else echo "$fails failure(s)"; fi
[ "$fails" = 0 ]
