# 全机重活闸:build.sh(装机、打包)和 commit-checks.sh(提交校验)source 它,同一台机器上同时最多
# LYRIMUSE_HEAVY_SLOTS(默认 2)份 Swift / Go 整套编译和测试在跑,后到的原地排队。
#
# 为什么要有:多个会话共用这台机器,build.sh 只管装机之间互斥,提交校验另有几个常驻目录各跑各的,两边互不知道;
# 每份 swift build 都按核数开满并行,四五份挤在一起时内存压进交换区、安全扫描跟着吃满一个核,每份都更慢、
# 界面也卡。限住份数,单份反而跑得快。
#
# 令牌是 $LYRIMUSE_HEAVY_GATE_DIR(默认 ~/Library/Caches/lyrimuse-heavy-gate)下的 token-<n> 目录(mkdir 原子),
# 里面 owner 文件三行:pid、说明、开始时刻。持有进程已经不在的令牌直接回收,不用等超时。装机优先:有装机在等
# (want-install.<pid>,排队时每轮刷新修改时间,30 秒没刷新的不算)时,校验不去抢空出来的令牌。
# 排队(15 章决策 121):
# - 先来先到:排队的登记 wait.<pid>(开始时刻、优先级、说明,排队时每轮刷新修改时间),同优先级里有更早来、还在排的,
#   就不去拿空出来的令牌。
# - 变异测试让路(15 章决策 189):有别的排队者(装机、校验、普通探针)在等时,变异测试不拿新令牌,已经在跑的不打断;让够
#   LYRIMUSE_HEAVY_MUT_YIELD_MAX 秒(默认 1200,0 = 不让;不超过排队上限的一半)就改按普通任务排,先后仍按开始排队的时刻算。
#   怎么认:LYRIMUSE_HEAVY_PRIORITY=mutation / normal(heavy-run.sh 的 --mutation / --normal 设的就是它)说了算;没设时看说明里有没有
#   mut 这类词(heavy_gate_label_is_mut)。wait.<pid> 第一行的优先级写 mut,第二行写 class=…;没有第二行的是旧版脚本登记的,
#   优先级一律是 check,只能看说明认。旧版只跟同优先级的比先后,看到 mut 会略过,所以两版混着排也不会互相等。
# - 有上限:排了 LYRIMUSE_HEAVY_WAIT_MAX 秒(默认 3600,0 = 不限)还没轮到就报错退出(返回 75),打出谁占着、各跑了
#   多久;每 60 秒打一行还在排、前面几个、谁占着,跑过 LYRIMUSE_HEAVY_HOLD_WARN 秒(默认 1800)的持有者标出来。
# - 可重入:拿到令牌后导出 LYRIMUSE_HEAVY_GATE_TOKEN=<令牌>:<pid>,子进程里再来排(heavy-run.sh 里的脚本又调
#   commit-checks.sh、build.sh)时,令牌在当前闸目录下、还在这个 pid 手里就直接用,不再占第二个。跟 GNU make jobserver
#   把令牌传给子 make 一个道理。
# - 留痕:拿到、放回、超时各记一行到 events.log(超过 1MB 换到 events.log.1),排查「时间都去哪了」看它。
# - 机器紧时自动收紧(15 章决策 141、143):数据卷空闲 < LYRIMUSE_HEAVY_TIGHT_FREE_GB(默认 10)G、或 1 分钟和 5 分钟负载
#   都 > LYRIMUSE_HEAVY_TIGHT_LOAD(默认 40)时只放 1 份;收紧之后要空闲 > LYRIMUSE_HEAVY_RELAX_FREE_GB(默认 12)G、
#   1 分钟负载 < LYRIMUSE_HEAVY_RELAX_LOAD(默认 30)才算松了,恢复 LYRIMUSE_HEAVY_SLOTS 份。收紧和恢复是两个阈值(回差),
#   别并成一个。LYRIMUSE_HEAVY_TIGHTEN=0 关掉。只管新发放:已经拿着的不收回,收紧时第 2 份等它自己放回。
#   数还在跑的、跟发令牌在发放闸($HEAVY_GATE_DIR/issue,mkdir 原子)里一起做,两个排队者不会都看到「只有 0 份」各拿一份;
#   收紧状态也只在发放闸里改(存在 $HEAVY_GATE_DIR/limit),份数变了记一行 limit 到 events.log(写明原因),拿到令牌那行
#   也带当时的上限。陈旧令牌照旧交给接管闸回收,不算在跑。
# - 发放闸、接管闸里跟令牌一样写 owner(pid、说明、开始时刻),持有进程不在了(或 pid 已被复用)才算陈旧,活着的照等;
#   拿着发放闸、接管闸时被 TERM / INT,EXIT trap 里的 heavy_gate_release 连这两把闸一起放回(只放 owner 是自己的)。
# 不生效的情况:LYRIMUSE_HEAVY_GATE=0、建不了令牌目录。
# 用法:heavy_gate_acquire <说明> install|check || exit $?;退出前 heavy_gate_release(放进调用方自己的 EXIT trap)。

HEAVY_GATE_DIR="${LYRIMUSE_HEAVY_GATE_DIR:-$HOME/Library/Caches/lyrimuse-heavy-gate}"
HEAVY_GATE_SLOTS="${LYRIMUSE_HEAVY_SLOTS:-2}"
HEAVY_GATE_WAIT_MAX="${LYRIMUSE_HEAVY_WAIT_MAX:-3600}"
HEAVY_GATE_HOLD_WARN="${LYRIMUSE_HEAVY_HOLD_WARN:-1800}"
HEAVY_GATE_POLL="${LYRIMUSE_HEAVY_POLL:-2}"
HEAVY_GATE_MUT_YIELD_MAX="${LYRIMUSE_HEAVY_MUT_YIELD_MAX:-1200}"
HEAVY_GATE_TIGHT_FREE_GB="${LYRIMUSE_HEAVY_TIGHT_FREE_GB:-10}"
HEAVY_GATE_TIGHT_LOAD="${LYRIMUSE_HEAVY_TIGHT_LOAD:-40}"
HEAVY_GATE_RELAX_FREE_GB="${LYRIMUSE_HEAVY_RELAX_FREE_GB:-12}"
HEAVY_GATE_RELAX_LOAD="${LYRIMUSE_HEAVY_RELAX_LOAD:-30}"
HEAVY_GATE_LIMIT="$HEAVY_GATE_SLOTS"
HEAVY_GATE_LIMIT_WHY=""
HEAVY_GATE_HELD=""
HEAVY_GATE_WANT=""
HEAVY_GATE_WAITFILE=""
HEAVY_GATE_T0=""
HEAVY_GATE_ISSUE_HELD=""
HEAVY_GATE_TAKEOVER_HELD=""

# 取不到(owner 还没写、目录已经没了)时输出空串、返回 0:调用方开着 set -e,赋值里的非零会让整个脚本退出。
heavy_gate_owner_pid() { sed -n 1p "$1/owner" 2>/dev/null || true; }

heavy_gate_log() {
  local log="$HEAVY_GATE_DIR/events.log" size
  [ -d "$HEAVY_GATE_DIR" ] || return 0
  size="$(stat -f %z "$log" 2>/dev/null || echo 0)"
  if [ "${size:-0}" -gt 1048576 ] 2>/dev/null; then mv -f "$log" "$log.1" 2>/dev/null || true; fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$$" "$2" "${3:-}" >> "$log" 2>/dev/null || true
}

# heavy_gate_started_by <pid> <时刻>:pid 还在,且在 <时刻>(秒)之前(留 2 秒余量)就起来了;没给时刻只看在不在。
# 只看 kill -0 不够:SIGKILL 留下的令牌,pid 被后起的别的进程复用后会一直当成有人拿着。见 15 章决策 123。
heavy_gate_started_by() {
  local pid="$1" since="$2" etime days=0 h=0 m=0 s=0 a b c
  etime="$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
  [ -n "$etime" ] || return 1
  [ -n "$since" ] || return 0
  case "$etime" in *-*) days="${etime%%-*}"; etime="${etime#*-}" ;; esac
  IFS=: read -r a b c <<EOF_ETIME
$etime
EOF_ETIME
  if [ -n "$c" ]; then h="$a"; m="$b"; s="$c"; else m="$a"; s="${b:-0}"; fi
  [ $(( $(date +%s) - (10#$days * 86400 + 10#$h * 3600 + 10#$m * 60 + 10#$s) )) -le $((since + 2)) ]
}

# heavy_gate_stale <令牌目录> <读到的 pid>:持有进程不在了(或 pid 已被后起的进程复用);或者 owner 一直没写上(建了目录就被杀)、
# 目录超过一分钟。
heavy_gate_stale() {
  local pid="$2"
  if [ -n "$pid" ]; then
    ! heavy_gate_started_by "$pid" "$(sed -n 3p "$1/owner" 2>/dev/null || true)"
  else
    [ -n "$(find "$1" -maxdepth 0 -mmin +1 2>/dev/null)" ]
  fi
}

# heavy_gate_drop_stale_lock <闸目录>:发放闸、接管闸的持有者已经不在了(heavy_gate_stale)就删掉这把闸,活着的不动。
heavy_gate_drop_stale_lock() {
  local pid
  pid="$(heavy_gate_owner_pid "$1")"
  heavy_gate_stale "$1" "$pid" || return 0
  rm -f "$1/owner"
  rmdir "$1" 2>/dev/null || true
}

# heavy_gate_take_over_stale <令牌目录> <判陈旧时读到的 pid>:删陈旧令牌(发放闸也用它)。先进接管闸($HEAVY_GATE_DIR/takeover,
# mkdir 原子),闸里再读一遍 owner,还是判定时那一个才删(没写 pid 的,目录仍是一分钟前建的);别的排队者刚回收重建过的
# pid 变了或还没写上,不删。闸被占着时返回 1。同 build.sh 的接管闸,见 15 章决策 120。
# 拿着闸时被 TERM / INT,调用方 EXIT trap 里的 heavy_gate_release 放回(HEAVY_GATE_TAKEOVER_HELD 记着),同 build.sh 的
# release_build_takeover_gate,见 15 章决策 148。
heavy_gate_take_over_stale() {
  local tok="$1" holder="$2" gate="$HEAVY_GATE_DIR/takeover" now
  if ! mkdir "$gate" 2>/dev/null; then
    heavy_gate_drop_stale_lock "$gate"
    return 1
  fi
  HEAVY_GATE_TAKEOVER_HELD=1
  printf '%s\ntakeover\n%s\n' "$$" "$(date +%s)" > "$gate/owner" 2>/dev/null || true
  now="$(heavy_gate_owner_pid "$tok")"
  if [ "$now" = "$holder" ] && heavy_gate_stale "$tok" "$now"; then
    rm -rf "$tok"
  fi
  heavy_gate_takeover_unlock
}
# 只放自己拿着的接管闸(heavy_gate_release 在 EXIT trap 里也调它,没拿着时什么都不做):owner 不是自己的不删,
# 这时 rmdir 也删不掉非空目录。
heavy_gate_takeover_unlock() {
  local gate="$HEAVY_GATE_DIR/takeover"
  [ "$HEAVY_GATE_TAKEOVER_HELD" = 1 ] || return 0
  HEAVY_GATE_TAKEOVER_HELD=""
  if [ "$(heavy_gate_owner_pid "$gate")" = "$$" ]; then rm -f "$gate/owner"; fi
  rmdir "$gate" 2>/dev/null || true
}

# heavy_gate_install_waiting:有还活着、还在排的装机(顺手清掉进程已经不在的登记)。30 秒没刷新的(进程被停住)不算,
# 同 heavy_gate_ahead。
heavy_gate_install_waiting() {
  local f pid found=1 now mtime
  now="$(date +%s)"
  for f in "$HEAVY_GATE_DIR"/want-install.*; do
    [ -e "$f" ] || continue
    pid="${f##*.}"
    if ! kill -0 "$pid" 2>/dev/null; then rm -f "$f"; continue; fi
    mtime="$(stat -f %m "$f" 2>/dev/null || echo 0)"
    if [ $((now - ${mtime:-0})) -le 30 ]; then found=0; fi
  done
  return $found
}

# heavy_gate_label_is_mut <说明>:说明里有 mut、appmut、mut2、mutate、mutants、mutation、mutrun、变异 这类词;mute、mutex、
# permutation 不算。提交校验的说明里带着状态目录的路径,一律不算。
heavy_gate_label_is_mut() {
  local re='[Mm]ut[0-9]*([^A-Za-z0-9]|$)|(^|[^A-Za-z])[Mm]ut(ate|ation|ant|run)|变异'
  case "$1" in 提交校验*) return 1 ;; esac
  [[ "$1" =~ $re ]]
}

# heavy_gate_is_mutation <说明>:这一次排队算不算变异测试(见头注「变异测试让路」)。
heavy_gate_is_mutation() {
  case "${LYRIMUSE_HEAVY_PRIORITY:-}" in
    mutation) return 0 ;;
    normal) return 1 ;;
  esac
  heavy_gate_label_is_mut "$1"
}

# heavy_gate_register <开始时刻> <优先级> <说明>:写排队登记。先写临时文件再换上去,别人不会读到半行。
heavy_gate_register() {
  local tmp="$HEAVY_GATE_DIR/.wait.$$" cls=normal
  if [ "$2" = mut ]; then cls=mut; fi
  HEAVY_GATE_WAITFILE="$HEAVY_GATE_DIR/wait.$$"
  if ! { printf '%s %s %s\nclass=%s\n' "$1" "$2" "$3" "$cls" > "$tmp" && mv -f "$tmp" "$HEAVY_GATE_WAITFILE"; } 2>/dev/null; then
    rm -f "$tmp" "$HEAVY_GATE_WAITFILE" 2>/dev/null || true
    HEAVY_GATE_WAITFILE=""
  fi
}

# heavy_gate_ahead <自己的开始时刻> <优先级>:输出排在自己前面的个数,顺手清掉进程已经不在的登记。install、check 只数同优先级里
# 比自己先来的;mut 数所有不是变异测试的(不管先后),加上比自己先来的变异测试。30 秒没刷新的(进程被停住)不算,免得一个
# 挂起的排队者堵住后面所有人。
heavy_gate_ahead() {
  local me_t="$1" me_prio="$2" f pid t prio label cls now n=0 mtime
  now="$(date +%s)"
  for f in "$HEAVY_GATE_DIR"/wait.*; do
    [ -e "$f" ] || continue
    pid="${f##*.}"
    [ "$pid" = "$$" ] && continue
    if ! kill -0 "$pid" 2>/dev/null; then rm -f "$f"; continue; fi
    mtime="$(stat -f %m "$f" 2>/dev/null || echo 0)"
    [ $((now - ${mtime:-0})) -le 30 ] || continue
    t=""; prio=""; label=""; cls=""
    { { read -r t prio label; read -r cls; } < "$f"; } 2>/dev/null || true
    case "$t" in ''|*[!0-9]*) continue ;; esac
    if [ "$prio" = check ] && [ -z "$cls" ] && heavy_gate_label_is_mut "$label"; then prio=mut; fi
    if [ "$me_prio" = mut ] && [ "$prio" != mut ]; then n=$((n + 1)); continue; fi
    [ "$prio" = "$me_prio" ] || continue
    if [ "$t" -lt "$me_t" ] || { [ "$t" = "$me_t" ] && [ "$pid" -lt "$$" ]; }; then n=$((n + 1)); fi
  done
  echo "$n"
}

# 正在跑的:说明(pid、已跑多久),超过 HOLD_WARN 的标出来。
heavy_gate_holders() {
  local tok out="" now pid label t0 age mark
  now="$(date +%s)"
  for tok in "$HEAVY_GATE_DIR"/token-*; do
    [ -d "$tok" ] || continue
    pid="$(heavy_gate_owner_pid "$tok")"
    label="$(sed -n 2p "$tok/owner" 2>/dev/null || true)"
    t0="$(sed -n 3p "$tok/owner" 2>/dev/null || true)"
    case "$t0" in ''|*[!0-9]*) t0="$now" ;; esac
    age=$((now - t0))
    mark=""
    if [ "$age" -ge "$HEAVY_GATE_HOLD_WARN" ]; then mark=",超过 $((HEAVY_GATE_HOLD_WARN / 60)) 分钟,可能卡住"; fi
    out="$out ${label:-?}(pid ${pid:-?},已跑 $((age / 60)) 分 $((age % 60)) 秒$mark)"
  done
  echo "${out:- 无}"
}

# 祖先进程已经拿着令牌(见头注「可重入」):令牌在当前的闸目录下、还在记下的那个 pid 手里、它也还活着。
# 别的闸目录(闸自测的临时目录、另设 LYRIMUSE_HEAVY_GATE_DIR 的)里的令牌不算,不然在那边排的全被直接放行。
heavy_gate_inherited() {
  local v="${LYRIMUSE_HEAVY_GATE_TOKEN:-}" tok pid
  [ -n "$v" ] || return 1
  tok="${v%:*}"
  pid="${v##*:}"
  case "$tok" in "$HEAVY_GATE_DIR"/*) ;; *) return 1 ;; esac
  [ -n "$pid" ] && [ "$(heavy_gate_owner_pid "$tok")" = "$pid" ] && kill -0 "$pid" 2>/dev/null
}

# heavy_gate_measure_limit [commit]:按机器现状和上一次的收紧状态($HEAVY_GATE_DIR/limit 一行:份数、空闲紧 0/1、负载紧 0/1、
# 原因)定这一轮最多放几份,设 HEAVY_GATE_LIMIT、HEAVY_GATE_LIMIT_WHY(收紧时写原因)。阈值和回差见头注「自动收紧」。
# 带 commit 时(只在发放闸里调)把新状态写回,份数变了记一行 limit;不带只读,给排队提示用。量不出来(df、sysctl 失败)的那一项不算紧。
# 自测用 LYRIMUSE_HEAVY_FAKE_FILE 指向一个文件(一行「空闲G 1分钟负载 [5分钟负载]」,5 分钟缺省同 1 分钟,每轮重读)代替实测值。
heavy_gate_measure_limit() {
  local free="" l1="" l5="" r="" prev_lim="" prev_disk="" prev_load="" disk="" load=""
  HEAVY_GATE_LIMIT="$HEAVY_GATE_SLOTS"
  HEAVY_GATE_LIMIT_WHY=""
  if [ "${LYRIMUSE_HEAVY_TIGHTEN:-1}" = 0 ] || ! [ "$HEAVY_GATE_SLOTS" -gt 1 ] 2>/dev/null; then return 0; fi
  if [ -n "${LYRIMUSE_HEAVY_FAKE_FILE:-}" ]; then
    { read -r free l1 l5 _ < "$LYRIMUSE_HEAVY_FAKE_FILE"; } 2>/dev/null || true
  else
    free="$(df -k -P "$HOME" 2>/dev/null | awk 'NR == 2 { printf "%.1f", $4 / 1048576 }' || true)"
    r="$(sysctl -n vm.loadavg 2>/dev/null | awk '{ print $2, $3 }' || true)"
    read -r l1 l5 _ <<EOF_LOAD
$r
EOF_LOAD
  fi
  l5="${l5:-$l1}"
  { read -r prev_lim prev_disk prev_load _ < "$HEAVY_GATE_DIR/limit"; } 2>/dev/null || true
  r="$(awk -v f="$free" -v a="$l1" -v b="$l5" -v F="$HEAVY_GATE_TIGHT_FREE_GB" -v FR="$HEAVY_GATE_RELAX_FREE_GB" \
    -v L="$HEAVY_GATE_TIGHT_LOAD" -v LR="$HEAVY_GATE_RELAX_LOAD" -v pd="$prev_disk" -v pl="$prev_load" 'BEGIN {
    d = 0; l = 0; why = ""
    if (f != "") d = (pd == "1") ? (f + 0 <= FR + 0) : (f + 0 < F + 0)
    if (a != "") l = (pl == "1") ? (a + 0 >= LR + 0) : (a + 0 > L + 0 && b + 0 > L + 0)
    if (d) why = (f + 0 < F + 0) ? "空闲 " f "G < " F "G" : "空闲 " f "G,回到 " FR "G 以上才恢复"
    if (l) why = (why == "" ? "" : why "、") ((a + 0 > L + 0 && b + 0 > L + 0) ? "1 / 5 分钟负载 " a " / " b " > " L : "1 分钟负载 " a ",降到 " LR " 以下才恢复")
    print d, l, why }' 2>/dev/null || true)"
  read -r disk load HEAVY_GATE_LIMIT_WHY <<EOF_STATE
$r
EOF_STATE
  [ "$disk" = 1 ] || disk=0
  [ "$load" = 1 ] || load=0
  if [ "$disk" = 1 ] || [ "$load" = 1 ]; then HEAVY_GATE_LIMIT=1; fi
  [ "${1:-}" = commit ] || return 0
  case "$prev_lim" in ''|*[!0-9]*) prev_lim="$HEAVY_GATE_SLOTS" ;; esac
  [ "$prev_lim $prev_disk $prev_load" = "$HEAVY_GATE_LIMIT $disk $load" ] && return 0
  printf '%s %s %s %s\n' "$HEAVY_GATE_LIMIT" "$disk" "$load" "${HEAVY_GATE_LIMIT_WHY:-正常}" > "$HEAVY_GATE_DIR/limit" 2>/dev/null || true
  if [ "$prev_lim" != "$HEAVY_GATE_LIMIT" ]; then
    heavy_gate_log limit "上限 $HEAVY_GATE_LIMIT" "${HEAVY_GATE_LIMIT_WHY:-空闲 ${free:-?}G、1 / 5 分钟负载 ${l1:-?} / ${l5:-?},恢复 $HEAVY_GATE_SLOTS 份}"
  fi
}

# heavy_gate_issue_lock / heavy_gate_issue_unlock:发放闸,数在跑的份数和建令牌放在一起做(见头注「自动收紧」)。
# 拿到时写 owner;拿不到时持有者已经不在了就回收(下一轮再拿),活着的不动,返回 1。
heavy_gate_issue_lock() {
  local lock="$HEAVY_GATE_DIR/issue" pid
  if mkdir "$lock" 2>/dev/null; then
    HEAVY_GATE_ISSUE_HELD=1
    printf '%s\nissue\n%s\n' "$$" "$(date +%s)" > "$lock/owner" 2>/dev/null || true
    return 0
  fi
  pid="$(heavy_gate_owner_pid "$lock")"
  if heavy_gate_stale "$lock" "$pid"; then heavy_gate_take_over_stale "$lock" "$pid" || true; fi
  return 1
}
# 只放自己拿着的(heavy_gate_release 在 EXIT trap 里也调它,没拿着时什么都不做)。
heavy_gate_issue_unlock() {
  local lock="$HEAVY_GATE_DIR/issue"
  [ "$HEAVY_GATE_ISSUE_HELD" = 1 ] || return 0
  HEAVY_GATE_ISSUE_HELD=""
  if [ "$(heavy_gate_owner_pid "$lock")" = "$$" ]; then rm -f "$lock/owner"; fi
  rmdir "$lock" 2>/dev/null || true
}

heavy_gate_acquire() {
  local label="$1" prio="$2" waited=0 start now i tok pid ahead last_note live free_tok measured busy_retry=0 yield_max=0 mut="" yield_note=""
  if [ "${LYRIMUSE_HEAVY_GATE:-1}" = 0 ] || [ -n "$HEAVY_GATE_HELD" ]; then
    return 0
  fi
  if heavy_gate_inherited; then
    heavy_gate_log inherit "$label" "$LYRIMUSE_HEAVY_GATE_TOKEN"
    return 0
  fi
  mkdir -p "$HEAVY_GATE_DIR" 2>/dev/null || return 0
  start="$(date +%s)"
  last_note="$start"
  if [ "$prio" = install ]; then
    HEAVY_GATE_WANT="$HEAVY_GATE_DIR/want-install.$$"
    : > "$HEAVY_GATE_WANT" 2>/dev/null || HEAVY_GATE_WANT=""
  fi
  if [ "$prio" = check ] && heavy_gate_is_mutation "$label"; then
    case "$HEAVY_GATE_MUT_YIELD_MAX" in ''|*[!0-9]*) yield_max=1200 ;; *) yield_max="$HEAVY_GATE_MUT_YIELD_MAX" ;; esac
    if [ "$HEAVY_GATE_WAIT_MAX" -gt 0 ] 2>/dev/null && [ "$yield_max" -gt $((HEAVY_GATE_WAIT_MAX / 2)) ]; then
      yield_max=$((HEAVY_GATE_WAIT_MAX / 2))
    fi
    prio=mut
    mut=" class=mut"
    yield_note=";变异测试,给普通任务让路,最多让 $yield_max 秒"
  fi
  heavy_gate_register "$start" "$prio" "$label"
  while :; do
    if [ "$prio" = mut ] && [ $(( $(date +%s) - start )) -ge "$yield_max" ]; then
      prio=check
      mut=" class=mut,promoted"
      yield_note=";变异测试,已经让了 $yield_max 秒,改按普通任务排"
      heavy_gate_register "$start" "$prio" "$label"
      heavy_gate_log promote "$label" "yielded=$(( $(date +%s) - start ))"
    fi
    if [ -n "$HEAVY_GATE_WAITFILE" ]; then touch "$HEAVY_GATE_WAITFILE" 2>/dev/null || true; fi
    if [ -n "$HEAVY_GATE_WANT" ]; then touch "$HEAVY_GATE_WANT" 2>/dev/null || true; fi
    measured=0
    ahead="$(heavy_gate_ahead "$start" "$prio")"
    if [ "$ahead" = 0 ] && { [ "$prio" = install ] || ! heavy_gate_install_waiting; }; then
      if heavy_gate_issue_lock; then
        busy_retry=0
        heavy_gate_measure_limit commit
        measured=1
      elif [ "$busy_retry" = 0 ]; then
        # 发放闸平时只拿几毫秒:隔 0.1 秒再试一次,还被占着就跟排队一样每 HEAVY_GATE_POLL 秒试一次,别在这里空转。
        busy_retry=1
        sleep 0.1
        continue
      fi
    fi
    if [ "$measured" = 1 ]; then
      # 发放闸里:数还在跑的(陈旧的先回收、不算),记下第一个空位;在跑的不到上限才建令牌。回收不掉的(接管闸被占、删不掉)
      # 这一轮当在跑算,放闸回外层下一轮再试,不在闸里等。
      i=1
      live=0
      free_tok=""
      while [ "$i" -le "$HEAVY_GATE_SLOTS" ]; do
        tok="$HEAVY_GATE_DIR/token-$i"
        if [ -d "$tok" ]; then
          # 陈旧令牌交给接管函数删,这里不直接删:几个排队者同时判定同一个令牌陈旧时,不加闸会后一个把前一个刚重建的令牌删掉。
          pid="$(heavy_gate_owner_pid "$tok")"
          if heavy_gate_stale "$tok" "$pid"; then heavy_gate_take_over_stale "$tok" "$pid" || true; fi
        fi
        if [ -d "$tok" ]; then
          live=$((live + 1))
        elif [ -z "$free_tok" ]; then
          free_tok="$tok"
        fi
        i=$((i + 1))
      done
      if [ "$live" -lt "$HEAVY_GATE_LIMIT" ] && [ -n "$free_tok" ] && mkdir "$free_tok" 2>/dev/null; then
        tok="$free_tok"
        printf '%s\n%s\n%s\n' "$$" "$label" "$(date +%s)" > "$tok/owner"
        HEAVY_GATE_HELD="$tok"
        heavy_gate_issue_unlock
        HEAVY_GATE_T0="$(date +%s)"
        export LYRIMUSE_HEAVY_GATE_TOKEN="$tok:$$"
        heavy_gate_drop_wait
        heavy_gate_log acquire "$label" "waited=$((HEAVY_GATE_T0 - start)) limit=$HEAVY_GATE_LIMIT${HEAVY_GATE_LIMIT_WHY:+($HEAVY_GATE_LIMIT_WHY)}$mut"
        if [ "$waited" = 1 ]; then
          echo "==> 全机重活闸:排了 $((HEAVY_GATE_T0 - start)) 秒,轮到 $label"
        fi
        return 0
      fi
      heavy_gate_issue_unlock
    fi
    now="$(date +%s)"
    # 这一轮没进发放闸(前面有人排、让装机、闸被占)就没量过,提示里的上限要现量一次(只读,不改收紧状态)。
    if [ "$measured" = 0 ] && { [ "$waited" = 0 ] || [ $((now - last_note)) -ge 60 ]; }; then heavy_gate_measure_limit; fi
    if [ "$waited" = 0 ]; then
      echo "==> 全机重活闸满了(同时最多 $HEAVY_GATE_LIMIT 份${HEAVY_GATE_LIMIT_WHY:+,机器紧时收紧:$HEAVY_GATE_LIMIT_WHY}),$label 排队(前面还有 $ahead 个$yield_note)。正在跑:$(heavy_gate_holders)"
      waited=1
    elif [ $((now - last_note)) -ge 60 ]; then
      echo "==> 全机重活闸还在排(已等 $((now - start)) 秒,前面还有 $ahead 个$yield_note,同时最多 $HEAVY_GATE_LIMIT 份${HEAVY_GATE_LIMIT_WHY:+,机器紧时收紧:$HEAVY_GATE_LIMIT_WHY})。正在跑:$(heavy_gate_holders)"
      last_note="$now"
    fi
    if [ "$HEAVY_GATE_WAIT_MAX" -gt 0 ] 2>/dev/null && [ $((now - start)) -ge "$HEAVY_GATE_WAIT_MAX" ]; then
      echo "!! 全机重活闸排了 $((now - start)) 秒还没轮到 $label(上限 LYRIMUSE_HEAVY_WAIT_MAX=$HEAVY_GATE_WAIT_MAX 秒),不等了。" \
        "正在跑:$(heavy_gate_holders)。持有者跑了很久、CPU 时间不涨(ps -o pid,etime,time,command -p <pid>)多半是卡住了;" \
        "等得起就调大上限重跑" >&2
      heavy_gate_log timeout "$label" "waited=$((now - start))"
      heavy_gate_drop_wait
      return 75
    fi
    sleep "$HEAVY_GATE_POLL"
  done
}

heavy_gate_drop_wait() {
  if [ -n "$HEAVY_GATE_WANT" ]; then rm -f "$HEAVY_GATE_WANT"; HEAVY_GATE_WANT=""; fi
  if [ -n "$HEAVY_GATE_WAITFILE" ]; then rm -f "$HEAVY_GATE_WAITFILE" "$HEAVY_GATE_DIR/.wait.$$"; HEAVY_GATE_WAITFILE=""; fi
}

heavy_gate_release() {
  heavy_gate_drop_wait
  heavy_gate_takeover_unlock
  heavy_gate_issue_unlock
  if [ -n "$HEAVY_GATE_HELD" ] && [ "$(heavy_gate_owner_pid "$HEAVY_GATE_HELD")" = "$$" ]; then
    heavy_gate_log release "$(sed -n 2p "$HEAVY_GATE_HELD/owner" 2>/dev/null || true)" "held=$(( $(date +%s) - ${HEAVY_GATE_T0:-0} ))"
    rm -rf "$HEAVY_GATE_HELD"
  fi
  if [ "${LYRIMUSE_HEAVY_GATE_TOKEN:-}" = "$HEAVY_GATE_HELD:$$" ]; then unset LYRIMUSE_HEAVY_GATE_TOKEN; fi
  HEAVY_GATE_HELD=""
}
