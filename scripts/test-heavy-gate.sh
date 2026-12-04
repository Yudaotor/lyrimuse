#!/bin/bash
# 全机重活闸(heavy-gate.sh / heavy-run.sh)自测:改了这两个脚本就跑一遍,几十秒,不编译任何东西、不碰真的闸目录。
# 用法:scripts/test-heavy-gate.sh [放着 heavy-gate.sh 和 heavy-run.sh 的目录,默认本脚本所在目录]
# 每项打 ok / FAIL,最后一行 all ok 或 N failure(s),退出码对应。
# 测的是 15 章决策 43、120、121 的约定:同时持有不超过份数、持有者被 SIGKILL 后令牌回收、先来先到、装机优先、
# 排队上限退出码 75、套着排(heavy-run 里再 heavy-run)不死等、拿到 / 放回 / 超时留痕、别的闸目录的令牌不继承、
# 停住不刷新的装机登记不再让、持有者的 pid 被后起的进程复用时照样回收、命令里有 build.sh 的不拿令牌;
# 15 章决策 141 的机器紧时自动收紧:空闲低或负载高只放 1 份、都正常放 2 份、已经拿着的不收回、松了排着的接着拿、
# 收紧时陈旧令牌照样回收;15 章决策 143 的收紧回差(负载、空闲在阈值上下抖时不来回翻、只在份数变时记 limit)、
# 发放闸按持有者判陈旧(活着的不删、pid 复用照样回收、被 SIGKILL 的马上回收)、拿着发放闸 / 令牌时被 TERM 放回、
# 发放闸被占时排队不空转、前面有人排时提示里的上限照实写;15 章决策 148 的拿着接管闸时被 TERM 放回、只放 owner 是自己的。
set -u
# 从外面带进来的闸设置一律清掉:在拿着令牌的进程里跑(heavy-run 里起的校验)时,继承来的令牌、上限会改掉每一项的结果。
unset LYRIMUSE_HEAVY_GATE_TOKEN LYRIMUSE_HEAVY_GATE LYRIMUSE_HEAVY_GATE_DIR LYRIMUSE_HEAVY_SLOTS \
  LYRIMUSE_HEAVY_WAIT_MAX LYRIMUSE_HEAVY_HOLD_WARN LYRIMUSE_HEAVY_TIGHTEN LYRIMUSE_HEAVY_TIGHT_FREE_GB LYRIMUSE_HEAVY_TIGHT_LOAD \
  LYRIMUSE_HEAVY_RELAX_FREE_GB LYRIMUSE_HEAVY_RELAX_LOAD
SRC="$(cd "${1:-$(dirname "$0")}" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/heavy-gate-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
# 机器状态用假数据(「空闲G 1分钟负载 [5分钟负载]」),默认正常:不然这台机器真紧的时候前面几项会按 1 份跑。
printf '100 1\n' > "$T/fake-normal"
export LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-normal"
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1${2:+
     $2}"; fails=$((fails + 1)); }
export LYRIMUSE_HEAVY_POLL=0.05

# 后台跑一条命令,最多等 $1 秒;超时就杀掉并返回 124(macOS 没有 timeout 命令)。
bounded() {
  local secs="$1" pid i=0 rc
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
  rc=$?
  return $rc
}

# 1. 同时持有不超过份数:2 份,6 个排队者各持有 0.3 秒,在里面登记、出来注销,数最多同时几个。
G="$T/g1"; mkdir -p "$G/inside"
for k in 1 2 3 4 5 6; do
  LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 bash "$SRC/heavy-run.sh" "c$k" \
    "touch '$G/inside/$k'; ls '$G/inside' | wc -l >> '$G/counts'; sleep 0.3; rm -f '$G/inside/$k'" > /dev/null 2>&1 &
done
wait
max="$(sort -n "$G/counts" | tail -1 | tr -d ' ')"
if [ "${max:-9}" -le 2 ] && [ "$(wc -l < "$G/counts" | tr -d ' ')" = 6 ]; then ok "同时持有不超过份数(最多 $max 份)"; else fail "同时持有不超过份数" "最多 ${max:-?} 份"; fi

# 2. 持有者被 SIGKILL:令牌回收,下一个马上拿到。
G="$T/g2"; mkdir -p "$G"
sleep 300 & dead=$!; kill -9 $dead; wait $dead 2>/dev/null
mkdir "$G/token-1"; printf '%s\nx\n%s\n' "$dead" "$(date +%s)" > "$G/token-1/owner"
if bounded 5 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" t2 true > /dev/null 2>&1; then
  ok "持有者被 SIGKILL 后令牌回收"
else fail "持有者被 SIGKILL 后令牌回收"; fi

# 3. 排队上限:1 份被占着,上限 2 秒,退出码 75,报错里有持有者的说明。
G="$T/g3"; mkdir -p "$G"
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" "占着的那个" "sleep 8" > /dev/null 2>&1 &
holder=$!
for i in $(seq 50); do [ -d "$G/token-1" ] && break; sleep 0.1; done
out="$(LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=2 bounded 6 bash "$SRC/heavy-run.sh" t3 true 2>&1)"
rc=$?
if [ "$rc" = 75 ] && printf '%s' "$out" | grep -q '占着的那个'; then ok "排队超过上限退出码 75,说清谁占着"; else fail "排队超过上限退出码 75" "退出码 $rc:$out"; fi
if grep -q "	timeout	" "$G/events.log" 2>/dev/null; then ok "超时记进 events.log"; else fail "超时记进 events.log"; fi
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

# 4. 套着排:1 份,heavy-run 里再跑 heavy-run,内层用外层的令牌,不死等。
G="$T/g4"; mkdir -p "$G"
if bounded 8 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" outer \
    "bash '$SRC/heavy-run.sh' inner 'echo inner-ran' > '$G/inner.out'" > /dev/null 2>&1 \
    && grep -q inner-ran "$G/inner.out"; then
  ok "heavy-run 里再 heavy-run 用外层的令牌,不死等"
else fail "heavy-run 里再 heavy-run 用外层的令牌,不死等" "8 秒内没跑完"; fi
if [ -z "$(ls "$G" | grep token-)" ]; then ok "套着排跑完令牌放回"; else fail "套着排跑完令牌放回" "$(ls "$G")"; fi

# 5. 先来先到:1 份被占 1.5 秒,5 个校验每隔 0.45 秒来一个(第 5 个在令牌空出来之后才到,前面 4 个还在两轮轮询之间),
#    拿到的顺序跟来的顺序一样。不排先后的写法里第 5 个一到就拿走。
G="$T/g5"; mkdir -p "$G"
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" head "sleep 1.5" > /dev/null 2>&1 &
for i in $(seq 50); do [ -d "$G/token-1" ] && break; sleep 0.05; done
for k in 1 2 3 4 5; do
  LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" "w$k" "echo $k >> '$G/order'; sleep 0.2" > /dev/null 2>&1 &
  sleep 0.45
done
wait
order="$(tr '\n' ' ' < "$G/order")"
if [ "$order" = "1 2 3 4 5 " ]; then ok "先来先到(顺序 $order)"; else fail "先来先到" "拿到的顺序 $order"; fi

# 6. 装机优先:1 份被占,先来一个校验、后来一个装机,装机先拿到。
G="$T/g6"; mkdir -p "$G"
# 占着令牌的等两边都排上才放行,不按固定秒数:负载高时装机还没排上令牌就空出来了。
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" head "for i in \$(seq 200); do [ -e '$G/release' ] && break; sleep 0.05; done" > /dev/null 2>&1 &
for i in $(seq 50); do [ -d "$G/token-1" ] && break; sleep 0.05; done
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" check "echo check >> '$G/order'" > /dev/null 2>&1 &
c6=$!
for i in $(seq 100); do [ -e "$G/wait.$c6" ] && break; sleep 0.05; done
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash -c ". '$SRC/heavy-gate.sh'; trap heavy_gate_release EXIT; heavy_gate_acquire inst install && echo install >> '$G/order'" > /dev/null 2>&1 &
i6=$!
for i in $(seq 100); do [ -e "$G/want-install.$i6" ] && break; sleep 0.05; done
touch "$G/release"
wait
order="$(tr '\n' ' ' < "$G/order")"
if [ "$order" = "install check " ]; then ok "装机优先($order)"; else fail "装机优先" "顺序 $order"; fi

# 7. 留痕:拿到、放回各一行。
if grep -q "	acquire	" "$T/g6/events.log" 2>/dev/null && grep -q "	release	" "$T/g6/events.log" 2>/dev/null; then
  ok "拿到 / 放回记进 events.log"
else fail "拿到 / 放回记进 events.log"; fi

# 8. 别的闸目录的令牌不继承:令牌在另一个目录、持有者还活着,这边 1 份被占着、上限 1 秒,照样排队到 75。
G="$T/g8"; O="$T/g8-outer"; mkdir -p "$G" "$O/token-1"
printf '%s\nouter\n%s\n' "$$" "$(date +%s)" > "$O/token-1/owner"
sleep 30 & h8=$!
mkdir "$G/token-1"; printf '%s\nheld\n%s\n' "$h8" "$(date +%s)" > "$G/token-1/owner"
LYRIMUSE_HEAVY_GATE_TOKEN="$O/token-1:$$" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=1 \
  bounded 5 bash "$SRC/heavy-run.sh" t8 true > /dev/null 2>&1
rc=$?
if [ "$rc" = 75 ]; then ok "别的闸目录的令牌不继承"; else fail "别的闸目录的令牌不继承" "退出码 $rc(0 = 被当成祖先拿着令牌直接放行)"; fi
kill "$h8" 2>/dev/null; wait "$h8" 2>/dev/null

# 9. 装机登记要刷新:排着的装机每轮刷新 want-install.<pid>;进程还在、30 秒没刷新的(被 SIGSTOP 停住)校验不再让。
G="$T/g9"; mkdir -p "$G"
old="$(date -v-40S +%Y%m%d%H%M.%S)"
# 占着令牌的一直拿着,直到读完刷新时间放行:负载高时固定睡几秒会先放掉令牌,装机拿到令牌删了登记,下面的 touch 再建出一个旧文件。
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" head "for i in \$(seq 200); do [ -e '$G/release' ] && break; sleep 0.05; done" > /dev/null 2>&1 &
h9=$!
for i in $(seq 50); do [ -d "$G/token-1" ] && break; sleep 0.05; done
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash -c ". '$SRC/heavy-gate.sh'; trap heavy_gate_release EXIT; heavy_gate_acquire inst install" > /dev/null 2>&1 &
inst=$!
for i in $(seq 50); do [ -e "$G/want-install.$inst" ] && break; sleep 0.05; done
touch -c -t "$old" "$G/want-install.$inst" 2>/dev/null
for i in $(seq 60); do
  sleep 0.05
  age=$(( $(date +%s) - $(stat -f %m "$G/want-install.$inst" 2>/dev/null || echo 0) ))
  [ "$age" -le 5 ] && break
done
touch "$G/release"
if [ "$age" -le 5 ]; then ok "排着的装机每轮刷新 want-install"; else fail "排着的装机每轮刷新 want-install" "登记 $age 秒没刷新"; fi
wait "$h9" "$inst" 2>/dev/null
sleep 30 & stopped=$!
kill -STOP "$stopped"
touch "$G/want-install.$stopped"
out="$(LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=1 bounded 5 bash "$SRC/heavy-run.sh" fresh true 2>&1)"
rc=$?
if [ "$rc" = 75 ]; then ok "刚刷新过的装机登记照样让"; else fail "刚刷新过的装机登记照样让" "退出码 $rc:$out"; fi
touch -t "$old" "$G/want-install.$stopped"
out="$(LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=2 bounded 5 bash "$SRC/heavy-run.sh" stale true 2>&1)"
rc=$?
if [ "$rc" = 0 ]; then ok "停住 30 秒没刷新的装机登记不再让"; else fail "停住 30 秒没刷新的装机登记不再让" "退出码 $rc:$out"; fi
kill -CONT "$stopped" 2>/dev/null; kill "$stopped" 2>/dev/null; wait "$stopped" 2>/dev/null

# 10. pid 被复用:令牌记的开始时刻在那个 pid 的进程起来之前十分钟,当作 SIGKILL 留下的令牌回收;开始时刻在它起来之后的照样等。
G="$T/g10"; mkdir -p "$G"
sleep 30 & reused=$!
mkdir "$G/token-1"; printf '%s\nx\n%s\n' "$reused" "$(( $(date +%s) - 600 ))" > "$G/token-1/owner"
if bounded 5 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash "$SRC/heavy-run.sh" t10 true > /dev/null 2>&1; then
  ok "持有者 pid 被后起的进程复用时令牌回收"
else fail "持有者 pid 被后起的进程复用时令牌回收"; fi
rm -rf "$G/token-1"; mkdir "$G/token-1"; printf '%s\nx\n%s\n' "$reused" "$(date +%s)" > "$G/token-1/owner"
out="$(LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=1 bounded 5 bash "$SRC/heavy-run.sh" t10b true 2>&1)"
rc=$?
if [ "$rc" = 75 ]; then ok "持有者在开始时刻之前就起来了照样等"; else fail "持有者在开始时刻之前就起来了照样等" "退出码 $rc:$out"; fi

# 11. 命令里有 build.sh 的不拿令牌:1 份被占着,照样当场跑完。
rm -rf "$G/token-1"; mkdir "$G/token-1"; printf '%s\nx\n%s\n' "$reused" "$(date +%s)" > "$G/token-1/owner"
out="$(LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=1 bounded 5 bash "$SRC/heavy-run.sh" t11 "echo ./build.sh" 2>&1)"
rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q build.sh; then ok "命令里有 build.sh 的不拿令牌"; else fail "命令里有 build.sh 的不拿令牌" "退出码 $rc:$out"; fi
kill "$reused" 2>/dev/null; wait "$reused" 2>/dev/null

# 12～14. 自动收紧:份数 2,4 个排队者各持有 0.6 秒,数最多同时几个。
max_inside() {
  local G="$1" fake="$2" k
  mkdir -p "$G/inside"
  for k in 1 2 3 4; do
    LYRIMUSE_HEAVY_FAKE_FILE="$fake" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 bash "$SRC/heavy-run.sh" "c$k" \
      "touch '$G/inside/$k'; ls '$G/inside' | wc -l >> '$G/counts'; sleep 0.6; rm -f '$G/inside/$k'" > /dev/null 2>&1 &
  done
  wait
  echo "$(sort -n "$G/counts" | tail -1 | tr -d ' ') $(wc -l < "$G/counts" | tr -d ' ')"
}
printf '8 5\n' > "$T/fake-lowdisk"
printf '100 45.5\n' > "$T/fake-busy"
G="$T/g12"
r="$(max_inside "$G" "$T/fake-lowdisk")"
if [ "$r" = "1 4" ]; then ok "空闲 8G < 10G:只放 1 份(最多 ${r% *} 份,4 个都跑了)"; else fail "空闲 8G < 10G 只放 1 份" "最多 / 跑了:$r"; fi
if grep "	limit	" "$G/events.log" 2>/dev/null | grep -q '上限 1.*空闲 8G < 10G' \
    && grep "	acquire	" "$G/events.log" | grep -q 'limit=1(空闲 8G < 10G)'; then
  ok "收紧记进 events.log(limit 一行 + 拿到那行带上限和原因)"
else fail "收紧记进 events.log" "$(cat "$G/events.log" 2>/dev/null)"; fi
G="$T/g13"
r="$(max_inside "$G" "$T/fake-busy")"
if [ "$r" = "1 4" ]; then ok "1 / 5 分钟负载 45.5 > 40:只放 1 份(最多 ${r% *} 份)"; else fail "负载 45.5 > 40 只放 1 份" "最多 / 跑了:$r"; fi
G="$T/g14"
r="$(max_inside "$G" "$T/fake-normal")"
if [ "$r" = "2 4" ]; then ok "都正常:放 2 份(最多 ${r% *} 份)"; else fail "都正常放 2 份" "最多 / 跑了:$r"; fi
G="$T/g14b"
r="$(LYRIMUSE_HEAVY_TIGHTEN=0 max_inside "$G" "$T/fake-busy")"
if [ "$r" = "2 4" ]; then ok "LYRIMUSE_HEAVY_TIGHTEN=0 不收紧"; else fail "LYRIMUSE_HEAVY_TIGHTEN=0 不收紧" "最多 / 跑了:$r"; fi

# 15. 已经拿着的不收回:2 份都被活着的进程拿着,收紧后新来的排到超时,两份令牌原样还在。
G="$T/g15"; mkdir -p "$G"
sleep 30 & h15a=$!
sleep 30 & h15b=$!
mkdir "$G/token-1" "$G/token-2"
printf '%s\na\n%s\n' "$h15a" "$(date +%s)" > "$G/token-1/owner"
printf '%s\nb\n%s\n' "$h15b" "$(date +%s)" > "$G/token-2/owner"
out="$(LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-lowdisk" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=1 \
  bounded 5 bash "$SRC/heavy-run.sh" t15 true 2>&1)"
rc=$?
if [ "$rc" = 75 ] && [ "$(sed -n 1p "$G/token-1/owner")" = "$h15a" ] && [ "$(sed -n 1p "$G/token-2/owner")" = "$h15b" ]; then
  ok "收紧时已经拿着的 2 份不收回,新来的排队"
else fail "收紧时已经拿着的 2 份不收回" "退出码 $rc,令牌:$(ls "$G")"; fi
if printf '%s' "$out" | grep -q '同时最多 1 份,机器紧时收紧:空闲 8G < 10G'; then ok "排队提示写明收紧和原因"; else fail "排队提示写明收紧和原因" "$out"; fi
# 第 2 份放回后仍只剩 1 份在跑 = 已到上限 1,照样排。
kill "$h15b"; wait "$h15b" 2>/dev/null; rm -rf "$G/token-2"
LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-lowdisk" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=1 \
  bounded 5 bash "$SRC/heavy-run.sh" t15b true > /dev/null 2>&1
rc=$?
if [ "$rc" = 75 ]; then ok "收紧时 1 份在跑、空着 1 个令牌也不发"; else fail "收紧时 1 份在跑、空着 1 个令牌也不发" "退出码 $rc"; fi

# 16. 松了接着拿:还是那 1 份在跑,排着的等到机器松了(假数据改回正常)就拿到第 2 份,原来那份不动。
cp "$T/fake-lowdisk" "$T/fake-live"
LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-live" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=20 \
  bash "$SRC/heavy-run.sh" t16 "echo got > '$G/got16'" > /dev/null 2>&1 &
w16=$!
sleep 0.8
if [ ! -e "$G/got16" ]; then ok "收紧时排着(0.8 秒没拿到)"; else fail "收紧时排着" "已经拿到了"; fi
printf '30 5\n' > "$T/fake-live"
for i in $(seq 100); do [ -e "$G/got16" ] && break; sleep 0.05; done
if [ -e "$G/got16" ] && [ "$(sed -n 1p "$G/token-1/owner")" = "$h15a" ]; then ok "松了排着的接着拿到,原来那份不动"; else fail "松了排着的接着拿到" "$(ls "$G")"; fi
wait "$w16" 2>/dev/null
if grep "	limit	" "$G/events.log" | tail -1 | grep -q '上限 2'; then ok "恢复 2 份也记一行 limit"; else fail "恢复 2 份也记一行 limit" "$(grep limit "$G/events.log")"; fi
kill "$h15a" 2>/dev/null; wait "$h15a" 2>/dev/null

# 17. 收紧时陈旧令牌照样回收、不算在跑:token-1 的持有者已被 SIGKILL,马上拿到;
#     token-2 活着、token-1 陈旧时,token-1 被回收,新来的照样排(1 份在跑 = 上限)。
G="$T/g17"; mkdir -p "$G"
sleep 300 & dead=$!; kill -9 $dead; wait $dead 2>/dev/null
mkdir "$G/token-1"; printf '%s\nx\n%s\n' "$dead" "$(date +%s)" > "$G/token-1/owner"
if LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-busy" bounded 5 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 \
    bash "$SRC/heavy-run.sh" t17 true > /dev/null 2>&1; then
  ok "收紧时陈旧令牌照样回收"
else fail "收紧时陈旧令牌照样回收"; fi
sleep 30 & h17=$!
mkdir "$G/token-1" "$G/token-2"
printf '%s\nx\n%s\n' "$dead" "$(date +%s)" > "$G/token-1/owner"
printf '%s\nlive\n%s\n' "$h17" "$(date +%s)" > "$G/token-2/owner"
LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-busy" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=1 \
  bounded 5 bash "$SRC/heavy-run.sh" t17b true > /dev/null 2>&1
rc=$?
if [ "$rc" = 75 ] && [ ! -e "$G/token-1" ] && [ -d "$G/token-2" ]; then
  ok "陈旧的回收、活着的那份算上限,新来的排队"
else fail "陈旧的回收、活着的那份算上限" "退出码 $rc,令牌:$(ls "$G")"; fi
kill "$h17" 2>/dev/null; wait "$h17" 2>/dev/null
if [ ! -e "$G/issue" ] && [ ! -e "$T/g12/issue" ] && [ ! -e "$T/g15/issue" ]; then ok "发放闸都放回了"; else fail "发放闸都放回了"; fi

# 18. 收紧回差:2 份都被活着的进程拿着,排着的每轮都进发放闸量一次。负载、空闲在阈值上下抖时份数不来回翻,
#     limit 只在份数真的变时记一行。
G="$T/g18"; mkdir -p "$G"
sleep 60 & h18a=$!
sleep 60 & h18b=$!
mkdir "$G/token-1" "$G/token-2"
printf '%s\na\n%s\n' "$h18a" "$(date +%s)" > "$G/token-1/owner"
printf '%s\nb\n%s\n' "$h18b" "$(date +%s)" > "$G/token-2/owner"
printf '100 45 42\n' > "$T/fake-jitter"
limit_lines() { grep -c "	limit	" "$G/events.log" 2>/dev/null | tr -d ' '; }
# feed <每个值停几秒> <值…>:依次写进假数据,每个停一会儿,让排队者量到好几轮。
feed() { local d="$1" v; shift; for v in "$@"; do printf '%s\n' "$v" > "$T/fake-jitter"; sleep "$d"; done; }
LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-jitter" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=30 \
  bash "$SRC/heavy-run.sh" t18 true > /dev/null 2>&1 &
w18=$!
for i in $(seq 100); do [ "$(limit_lines)" = 1 ] && break; sleep 0.05; done
feed 0.15 "100 35 42" "100 45 42" "100 36 41" "100 44 43" "100 38 42" "100 42 41" "100 31 40" "100 39 41"
n="$(limit_lines)"
if [ "$n" = 1 ] && grep "	limit	" "$G/events.log" | grep -q '上限 1	1 / 5 分钟负载 45 / 42 > 40'; then
  ok "负载在 35～45 之间抖动时不来回翻转、只记一行收紧"
else fail "负载在 35～45 之间抖动时不来回翻转" "limit 行 $n:$(grep "	limit	" "$G/events.log")"; fi
printf '100 25 41\n' > "$T/fake-jitter"
for i in $(seq 100); do [ "$(limit_lines)" = 2 ] && break; sleep 0.05; done
if [ "$(limit_lines)" = 2 ] && grep "	limit	" "$G/events.log" | tail -1 | grep -q '上限 2'; then
  ok "1 分钟负载降到 30 以下才恢复,记一行"
else fail "1 分钟负载降到 30 以下才恢复" "$(grep "	limit	" "$G/events.log")"; fi
feed 0.15 "100 77 20" "100 60 25" "100 45 30"
if [ "$(limit_lines)" = 2 ]; then ok "1 分钟负载冲到 77、5 分钟负载没过 40:不收紧"; else fail "1 分钟尖峰不收紧" "$(grep "	limit	" "$G/events.log")"; fi
feed 0.15 "9.5 1"
feed 0.15 "11 1" "9.8 1" "11.5 1" "10.2 1" "12 1"
n="$(limit_lines)"
if [ "$n" = 3 ] && grep "	limit	" "$G/events.log" | tail -1 | grep -q '上限 1	空闲 9.5G < 10G'; then
  ok "空闲在 10～12G 之间抖动时不来回翻转"
else fail "空闲在 10～12G 之间抖动时不来回翻转" "limit 行 $n:$(grep "	limit	" "$G/events.log")"; fi
printf '12.5 1\n' > "$T/fake-jitter"
for i in $(seq 100); do [ "$(limit_lines)" = 4 ] && break; sleep 0.05; done
if [ "$(limit_lines)" = 4 ] && [ "$(sed -n 1p "$G/limit" 2>/dev/null | cut -d' ' -f1-3)" = "2 0 0" ]; then
  ok "空闲回到 12G 以上才恢复"
else fail "空闲回到 12G 以上才恢复" "$(grep "	limit	" "$G/events.log"),limit 文件:$(cat "$G/limit" 2>/dev/null)"; fi
kill "$w18" 2>/dev/null; wait "$w18" 2>/dev/null
kill "$h18a" "$h18b" 2>/dev/null; wait "$h18a" "$h18b" 2>/dev/null

# 19. 前面有人排时提示里的上限照实写:空闲 8G、1 份被活着的进程拿着,A 先排着,B 来了前面有 1 个,提示写「最多 1 份」。
G="$T/g19"; mkdir -p "$G"
sleep 60 & h19=$!
mkdir "$G/token-1"; printf '%s\nheld\n%s\n' "$h19" "$(date +%s)" > "$G/token-1/owner"
LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-lowdisk" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=20 \
  bash "$SRC/heavy-run.sh" a19 true > /dev/null 2>&1 &
a19=$!
for i in $(seq 100); do [ -e "$G/wait.$a19" ] && break; sleep 0.05; done
out="$(LYRIMUSE_HEAVY_FAKE_FILE="$T/fake-lowdisk" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=1 \
  bounded 5 bash "$SRC/heavy-run.sh" b19 true 2>&1)"
if printf '%s' "$out" | grep -q '同时最多 1 份,机器紧时收紧:空闲 8G < 10G),b19 排队(前面还有 1 个)'; then
  ok "前面有人排时排队提示照样写当前上限(最多 1 份)"
else fail "前面有人排时排队提示照样写当前上限" "$out"; fi
kill "$a19" 2>/dev/null; wait "$a19" 2>/dev/null
kill "$h19" 2>/dev/null; wait "$h19" 2>/dev/null

# 20. 发放闸按持有者判陈旧。
# a) 持有者活着、闸目录建了两分钟:不删,排着的排到超时,闸原样还在。
G="$T/g20a"; mkdir -p "$G/issue"
sleep 60 & h20=$!
printf '%s\nissue\n%s\n' "$h20" "$(date +%s)" > "$G/issue/owner"
touch -t "$(date -v-120S +%Y%m%d%H%M.%S)" "$G/issue"
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 LYRIMUSE_HEAVY_WAIT_MAX=1 bounded 5 bash "$SRC/heavy-run.sh" t20a true > /dev/null 2>&1
rc=$?
if [ "$rc" = 75 ] && [ "$(sed -n 1p "$G/issue/owner" 2>/dev/null)" = "$h20" ] && [ -z "$(ls "$G" | grep token-)" ]; then
  ok "发放闸的持有者活着(闸建了两分钟)不当陈旧删"
else fail "发放闸的持有者活着不当陈旧删" "退出码 $rc,目录:$(ls "$G")"; fi
# b) pid 被复用:记的开始时刻在那个 pid 的进程起来之前十分钟,回收,马上拿到。
G="$T/g20b"; mkdir -p "$G/issue"
printf '%s\nissue\n%s\n' "$h20" "$(( $(date +%s) - 600 ))" > "$G/issue/owner"
if bounded 3 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 bash "$SRC/heavy-run.sh" t20b true > /dev/null 2>&1; then
  ok "发放闸持有者的 pid 被复用:照样回收,马上拿到"
else fail "发放闸持有者的 pid 被复用:照样回收"; fi
kill "$h20" 2>/dev/null; wait "$h20" 2>/dev/null
# c) 持有者被 SIGKILL(闸刚建):马上回收,不等一分钟。
G="$T/g20c"; mkdir -p "$G/issue"
sleep 300 & dead=$!; kill -9 $dead; wait $dead 2>/dev/null
printf '%s\nissue\n%s\n' "$dead" "$(date +%s)" > "$G/issue/owner"
if bounded 3 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 bash "$SRC/heavy-run.sh" t20c true > /dev/null 2>&1; then
  ok "发放闸持有者被 SIGKILL:马上回收"
else fail "发放闸持有者被 SIGKILL:马上回收"; fi
# d) 拿着发放闸时被 TERM:EXIT trap 放回发放闸,排着的马上拿到。
G="$T/g20d"; mkdir -p "$G"
LYRIMUSE_HEAVY_GATE_DIR="$G" bash -c ". '$SRC/heavy-gate.sh'; trap heavy_gate_release EXIT; trap 'exit 143' TERM
  heavy_gate_issue_lock; sleep 60 & echo \$! > '$G/sleep.pid'; wait \$!" > /dev/null 2>&1 &
t20=$!
for i in $(seq 100); do [ -s "$G/sleep.pid" ] && break; sleep 0.05; done
before="$(sed -n 1p "$G/issue/owner" 2>/dev/null)"
kill -TERM "$t20"; wait "$t20" 2>/dev/null
kill "$(cat "$G/sleep.pid" 2>/dev/null)" 2>/dev/null
if [ "$before" = "$t20" ] && [ ! -e "$G/issue" ]; then ok "拿着发放闸时被 TERM:发放闸放回"; else fail "拿着发放闸时被 TERM:发放闸放回" "持有者 ${before:-?},目录:$(ls "$G")"; fi
if bounded 2 env LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 bash "$SRC/heavy-run.sh" t20d true > /dev/null 2>&1; then
  ok "发放闸放回后排着的马上拿到"
else fail "发放闸放回后排着的马上拿到"; fi
# e) 拿着令牌时被 TERM:令牌放回,排着的马上拿到。
G="$T/g20e"; mkdir -p "$G"
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash -c ". '$SRC/heavy-gate.sh'; trap heavy_gate_release EXIT; trap 'exit 143' TERM
  heavy_gate_acquire holder check; sleep 60 & echo \$! > '$G/sleep.pid'; wait \$!" > /dev/null 2>&1 &
t20=$!
for i in $(seq 100); do [ -s "$G/sleep.pid" ] && break; sleep 0.05; done
LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 LYRIMUSE_HEAVY_WAIT_MAX=10 bash "$SRC/heavy-run.sh" w20 "echo got > '$G/got'" > /dev/null 2>&1 &
w20=$!
for i in $(seq 100); do [ -e "$G/wait.$w20" ] && break; sleep 0.05; done
kill -TERM "$t20"; wait "$t20" 2>/dev/null
kill "$(cat "$G/sleep.pid" 2>/dev/null)" 2>/dev/null
for i in $(seq 20); do [ -e "$G/got" ] && break; sleep 0.05; done
if [ -e "$G/got" ]; then ok "拿着令牌时被 TERM:令牌放回,排着的 1 秒内拿到"; else fail "拿着令牌时被 TERM:令牌放回" "$(ls "$G")"; fi
kill "$w20" 2>/dev/null; wait "$w20" 2>/dev/null

# 21. 排队不空转:发放闸被活着的进程一直拿着,排着的每 HEAVY_GATE_POLL(这里 0.5)秒才试一次,到排队上限照常退出 75。
#     sleep 换成记账的桩,数一共睡了几次、每次多久。
G="$T/g21"; mkdir -p "$G/issue" "$T/shim"
sleep 60 & h21=$!
printf '%s\nissue\n%s\n' "$h21" "$(date +%s)" > "$G/issue/owner"
printf '#!/bin/sh\necho "$1" >> "%s"\nexec /bin/sleep "$@"\n' "$T/sleeps" > "$T/shim/sleep"
chmod +x "$T/shim/sleep"
bounded 6 env PATH="$T/shim:$PATH" LYRIMUSE_HEAVY_POLL=0.5 LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=2 \
  LYRIMUSE_HEAVY_WAIT_MAX=2 bash "$SRC/heavy-run.sh" t21 true > /dev/null 2>&1
rc=$?
n="$(wc -l < "$T/sleeps" 2>/dev/null | tr -d ' ')"
if [ "$rc" = 75 ] && [ "${n:-99}" -le 8 ] && ! grep -qx '0.2' "$T/sleeps"; then
  ok "发放闸被占时排队不空转(2 秒里睡了 $n 次:$(tr '\n' ' ' < "$T/sleeps"))"
else fail "发放闸被占时排队不空转" "退出码 $rc,睡了 ${n:-?} 次:$(sort "$T/sleeps" 2>/dev/null | uniq -c | tr '\n' ' ')"; fi
kill "$h21" 2>/dev/null; wait "$h21" 2>/dev/null

# 22. 拿着接管闸时被 TERM:EXIT trap 里的 heavy_gate_release 放回接管闸(连发放闸),只放 owner 是自己的。token-1 的持有者
#     已被 SIGKILL,排队者在发放闸里回收它、进接管闸重读时停住:ps 换成桩,接管闸在时第一次调用记下自己的 pid、睡 30 秒。
#     a) 闸里 owner 是自己:被 TERM 后接管闸、发放闸都不留。
#     b) 停住期间闸里的 owner 被换成别的活着的进程(模拟闸已被别人回收重建):被 TERM 后那把闸原样留着。
term_in_takeover() {
  local G="$1" swap="$2" dead i
  mkdir -p "$G" "$G.shim"
  sleep 300 & dead=$!; kill -9 $dead; wait $dead 2>/dev/null
  mkdir "$G/token-1"; printf '%s\nx\n%s\n' "$dead" "$(date +%s)" > "$G/token-1/owner"
  cat > "$G.shim/ps" <<EOF
#!/bin/sh
if [ -d "$G/takeover" ] && [ ! -e "$G.ps.pid" ]; then echo \$\$ > "$G.ps.pid"; exec /bin/sleep 30; fi
exec /bin/ps "\$@"
EOF
  chmod +x "$G.shim/ps"
  PATH="$G.shim:$PATH" LYRIMUSE_HEAVY_GATE_DIR="$G" LYRIMUSE_HEAVY_SLOTS=1 bash -c ". '$SRC/heavy-gate.sh'; trap heavy_gate_release EXIT
    trap 'exit 143' TERM; heavy_gate_acquire t22 check" > /dev/null 2>&1 &
  T22=$!
  for i in $(seq 100); do [ -s "$G.ps.pid" ] && break; sleep 0.05; done
  T22_BEFORE="$(sed -n 1p "$G/takeover/owner" 2>/dev/null)"
  if [ "$swap" = 1 ]; then printf '%s\ntakeover\n%s\n' "$h22" "$(date +%s)" > "$G/takeover/owner"; fi
  kill -TERM "$T22"
  kill "$(cat "$G.ps.pid" 2>/dev/null)" 2>/dev/null
  wait "$T22" 2>/dev/null
}
sleep 60 & h22=$!
G="$T/g22a"
term_in_takeover "$G" 0
if [ -s "$G.ps.pid" ] && [ "$T22_BEFORE" = "$T22" ] && [ ! -e "$G/takeover" ] && [ ! -e "$G/issue" ]; then
  ok "拿着接管闸时被 TERM:接管闸、发放闸都放回"
else fail "拿着接管闸时被 TERM:接管闸、发放闸都放回" "停住了:$([ -s "$G.ps.pid" ] && echo 是 || echo 否),闸 owner ${T22_BEFORE:-?}(排队者 $T22),目录:$(ls "$G" | tr '\n' ' ')"; fi
G="$T/g22b"
term_in_takeover "$G" 1
if [ -s "$G.ps.pid" ] && [ "$T22_BEFORE" = "$T22" ] && [ "$(sed -n 1p "$G/takeover/owner" 2>/dev/null)" = "$h22" ] && [ ! -e "$G/issue" ]; then
  ok "拿着接管闸时被 TERM:闸里 owner 已换成别人的不删"
else fail "拿着接管闸时被 TERM:闸里 owner 已换成别人的不删" "闸 owner $(sed -n 1p "$G/takeover/owner" 2>/dev/null || echo 无)(应为 $h22),目录:$(ls "$G" | tr '\n' ' ')"; fi
kill "$h22" 2>/dev/null; wait "$h22" 2>/dev/null

if [ "$fails" = 0 ]; then echo "all ok"; else echo "$fails failure(s)"; fi
[ "$fails" = 0 ]
