#!/usr/bin/env bash
# 提交前的整套检查,在要提交的那棵树的根目录里跑:git-private-commit.py verify 默认就跑它,
# 也可以在任何一棵完整的树(工作区、导出的快照)根目录下手动跑。任何一步失败就停,退出码非零。
#
# 引擎测试和 vet 跟 CI 同口径带 -tags devtools:带这个标签的那套包含不带标签的全部测试,vet 两种都跑。
# 引擎那两道 CI 同款检查(go vet、死代码不得新增)只在要提交的路径里有 lyrimuse-engine/ 时跑:
# verify 把要提交的路径写进 $PRIVATE_COMMIT_CHANGED 指向的文件(每行一个);没有这份清单时两道都跑。
# go test 读到的模块外文件变了时怎么重跑,见下面 go test 那段。
# verify 还给:$PRIVATE_COMMIT_TREE(这棵树的 id)、$PRIVATE_COMMIT_REPO(仓库根目录)、$PRIVATE_COMMIT_COMPILED_MARK
# (编译走完就把树的 id 写进去,校验工具据此知道这个目录接着增量编译靠得住)、$PRIVATE_COMMIT_COMPILING_MARK(编译中
# 标记,见 swift build 那段)、$PRIVATE_COMMIT_LABEL(这次提交的状态目录,写进重活闸的说明里,排队的人看得到在等谁)。
# 手动跑时没有这些,go test 整套重跑。
# PRIVATE_COMMIT_LIGHT=1(轻校验:commit --retry 在 rebase 进来的提交跟这次的路径没有交集时给):只重新编译、做静态检查,
# 不跑 selftest、原生测试和 go test,也不更新 go test 通过的记录,下一次完整校验照样把这段改动算进去。见 15 章决策 80。
set -euo pipefail

if [ ! -d lyrimuse ] || [ ! -d lyrimuse-engine ]; then
  echo "!! 要在仓库那棵树的根目录里跑(这里没有 lyrimuse/ 和 lyrimuse-engine/):$(pwd)" >&2
  exit 2
fi

# Go 工具链只认引擎 go.mod 的 toolchain 行:下面的 go、go-test-shards.py 都用它;gofmt 也用那一版自带的,
# 不同版本的 gofmt 对齐结果不一样,PATH 上的旧版会跟 CI 判得不同。
GOTOOLCHAIN="$(sed -n 's/^toolchain //p' lyrimuse-engine/go.mod)"
[ -n "$GOTOOLCHAIN" ] || { echo "!! lyrimuse-engine/go.mod 里没有 toolchain 行" >&2; exit 2; }
export GOTOOLCHAIN
PATH="$(cd lyrimuse-engine && go env GOROOT)/bin:$PATH"
export PATH

# 全机重活闸(heavy-gate.sh):整套检查跟 build.sh 的编译共用,同一台机器同时最多两份(磁盘、负载紧时自动收到一份),
# 有装机在等时让它先。
# 闸在只读检查(功能清单、字符串、台账、死键、gofmt、注释卫生)之后、swift build 之前才排(15 章决策 121):那几步合计
# 几秒,漏跑功能清单、注释里写日期这类错不用先排队、编译、跑完测试才报。
. "$(dirname "$0")/heavy-gate.sh"
static_pid=""
# 退出时先等后台那份 vet / deadcode、同时跑的 go test 跑完再放闸:不等的话它会在下一个会话已经同步进来的目录里接着跑。
on_exit() {
  if [ -n "$static_pid" ]; then wait "$static_pid" 2>/dev/null || true; fi
  if [ -n "${go_pid:-}" ]; then wait "$go_pid" 2>/dev/null || true; fi
  heavy_gate_release
}
trap on_exit EXIT
# 没设 trap 时 bash 收到 SIGTERM / SIGHUP 当场退出(EXIT trap 照跑、令牌放回),前台那条编译 / 测试成了孤儿,不持令牌
# 接着跑,闸限不住份数。设成 exit:等前台命令结束再退出。
trap 'exit 143' TERM
trap 'exit 129' HUP

# 每一步打出用了几秒(下一步开始、或全部通过时打上一步的),排查「校验为什么慢」看这几行。
checks_t0="$(date +%s)"
step_name=""
step_t0="$checks_t0"
step() {
  local now
  now="$(date +%s)"
  if [ -n "$step_name" ]; then echo "    ($step_name:$((now - step_t0)) 秒)"; fi
  step_name="$1"
  step_t0="$now"
  echo "==> $1"
}

engine_changed=1
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ]; then
  if ! /usr/bin/grep -q '^lyrimuse-engine/' "$PRIVATE_COMMIT_CHANGED"; then
    engine_changed=0
  fi
fi

# 只读源码和数据文件、不依赖编译产物的几步排在 swift build 前面,几秒内就报错(见 15 章决策 85)。
if [ -f scripts/gen-feature-list.py ]; then
  step "功能清单与数据一致"
  /usr/bin/python3 scripts/gen-feature-list.py --check
fi

if [ -f scripts/gen-player-versions.py ]; then
  step "播放器实测版本登记与生成物一致"
  /usr/bin/python3 scripts/gen-player-versions.py --check
fi

step "Localizable.xcstrings 能解析"
/usr/bin/python3 -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' \
  lyrimuse/Localization/Localizable.xcstrings

step "generate-strings.py 自检"
/usr/bin/python3 -B lyrimuse/Localization/generate-strings.py --selftest

# 跟 CI 同一份:三份 .strings 的键对齐、英文译文用弯撇号。只读、不到一秒,放在 swift build 前面。
step "Localizable.strings 一致性"
/usr/bin/python3 -B lyrimuse/scripts/check_strings_parity.py

# 新加的设置要写明菜单栏面板、灵动岛的按钮要不要跟着加或改(shared/quick-controls-ledger.json,14 章决策 184)。只读、不到一秒。
step "面板 / 灵动岛按钮台账"
/usr/bin/python3 -B scripts/check-quick-controls.py

# 可选数组用 + 连成三段以上的长链、同一层里六个以上 ?? 的长链,本机编得过、CI 上类型检查可能超时(本地 swift build
# 拦不住)。只读、不到一秒。
step "Swift 可选数组 + 链、?? 长链"
/usr/bin/python3 -B scripts/check-swift-plus-chains.py

# selftest 和 LyrimuseCore 的函数体里不许声明局部类型 / typealias:有了它 emit-module 就跳不过那个函数体(15 章决策 149)。
# 只读、两三秒 CPU。
step "函数体里的局部类型"
/usr/bin/python3 -B scripts/check-swift-local-types.py

# selftest 里拿实际耗时做上限的断言(`Date().timeIntervalSince(t0) < 2` 这类),机器忙时误红(15 章决策 152)。
# 只读、不到一秒,先跑脚本自检。校验的树早于这个脚本时跳过。
if [ -f scripts/check-selftest-wallclock.py ]; then
  step "selftest 的墙钟上限断言"
  /usr/bin/python3 -B scripts/check-selftest-wallclock.py
fi

step "补丁版发布说明合并脚本自测"
/usr/bin/python3 -B .github/scripts/compose_release_notes.py --self-test

step "R2 镜像脚本自测"
/usr/bin/python3 -B .github/scripts/test_mirror_to_r2.py

# 校验的树早于这个脚本时跳过。
if [ -f .github/scripts/test_check_appcast.py ]; then
  step "appcast 自检脚本自测"
  /usr/bin/python3 -B .github/scripts/test_check_appcast.py
fi

# 校验的树早于这个脚本时跳过。
if [ -f .github/scripts/test_push_to_itch.py ]; then
  step "itch.io 推送脚本自测"
  /usr/bin/python3 -B .github/scripts/test_push_to_itch.py
fi

# 校验的树早于这个脚本时跳过。
if [ -f .github/scripts/test_wait_for_slice.py ]; then
  step "等 x86_64 切片的脚本自测、发版与缓存两份工作流的约定"
  /usr/bin/python3 -B .github/scripts/test_wait_for_slice.py
fi

# 校验的树早于这个脚本时跳过。
if [ -f .github/scripts/test_prebuilt.py ]; then
  step "选用预编安装包的自测、发版流水线各作业跑不跑"
  /usr/bin/python3 -B .github/scripts/test_prebuilt.py
fi

# 校验的树早于这个脚本时跳过。
if [ -f .github/scripts/test_asset_names.py ]; then
  step "安装包文件名:打包、发版、增量包对得上,上一版的旧名认得出"
  /usr/bin/python3 -B .github/scripts/test_asset_names.py
fi

if [ -f lyrimuse/scripts/runner-gpu_test.sh ]; then
  step "Intel 启动自检的显卡判断自测"
  bash lyrimuse/scripts/runner-gpu_test.sh
fi

step "发布版写过的偏好键删掉后登记成死键"
/usr/bin/python3 -B scripts/check-retired-defaults.py --repo "${PRIVATE_COMMIT_REPO:-.}"

step "gofmt"
unformatted="$(cd lyrimuse-engine && gofmt -l .)"
if [ -n "$unformatted" ]; then
  echo "!! 这些文件没过 gofmt:" >&2
  echo "$unformatted" >&2
  exit 1
fi

# 只扫这次提交改到的文件(没改的提交时都扫过);改的是检查脚本自己、或者没有改动清单(手动跑)时扫全仓,
# 不带参数时脚本还会先自检。
step "注释卫生"
hygiene_files=()
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && ! /usr/bin/grep -qx 'scripts/check-comment-hygiene.py' "$PRIVATE_COMMIT_CHANGED"; then
  while IFS= read -r f; do
    if [ -f "$f" ]; then hygiene_files+=("$f"); fi
  done < "$PRIVATE_COMMIT_CHANGED"
  if [ "${#hygiene_files[@]}" -gt 0 ]; then
    echo "    只扫这次改到的 ${#hygiene_files[@]} 个文件"
    /usr/bin/python3 -B scripts/check-comment-hygiene.py "${hygiene_files[@]}"
  else
    echo "    这次没有要扫的文件"
  fi
else
  /usr/bin/python3 -B scripts/check-comment-hygiene.py
fi

# 没填号的决策占位(两个问号)和「已知坑」写法的指针:跟 pre-commit 闸 3 同一道检查,verify 时就报,别等提交时才被拦、
# 改完再整轮重跑。校验目录里没有 docs/features 时脚本只查这两样,指针指没指对留给 pre-commit。
step "决策号占位"
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ]; then
  decision_files=()
  while IFS= read -r f; do
    if [ -f "$f" ]; then decision_files+=("$f"); fi
  done < "$PRIVATE_COMMIT_CHANGED"
  if [ "${#decision_files[@]}" -gt 0 ]; then
    /usr/bin/python3 -B scripts/decision-number.py check "${decision_files[@]}"
  fi
else
  /usr/bin/python3 -B scripts/decision-number.py check
fi

# 新声明插进原有文档注释和它的声明之间(注释挂到新声明上):只看这次新增的行,规则见脚本头注。
step "文档注释挂错声明"
/usr/bin/python3 -B scripts/check-doc-orphans.py

# 改到全机重活闸(heavy-gate.sh / heavy-run.sh / 它的自测)时跑一遍它的自测:十来秒、不编译、只用临时闸目录,
# 排在排闸之前,闸本身写坏了也不会卡在下面那一步(15 章决策 121)。没有改动清单(手动跑)时不跑。
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && /usr/bin/grep -qxE 'scripts/(heavy-gate|heavy-run|test-heavy-gate)\.sh' "$PRIVATE_COMMIT_CHANGED"; then
  step "全机重活闸自测"
  bash scripts/test-heavy-gate.sh scripts
fi

# 改到 build.sh、它 source 的 heavy-gate.sh 或排队锁接管闸的自测时跑一遍那份自测:不编译、只用临时目录和临时 HOME,
# 同样排在排闸之前(15 章决策 144)。没有改动清单(手动跑)时不跑。
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && /usr/bin/grep -qxE '(lyrimuse/build|scripts/heavy-gate|scripts/test-build-lock-takeover)\.sh' "$PRIVATE_COMMIT_CHANGED"; then
  step "build.sh 排队锁接管闸自测"
  bash scripts/test-build-lock-takeover.sh .
fi

# 改到提交校验自己、它 source 的 heavy-gate.sh 或并行流程的桩测试时跑一遍桩测试:半分钟内、不编译、只用临时目录,
# 同样排在排闸之前(15 章决策 143)。没有改动清单(手动跑)时不跑。
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && /usr/bin/grep -qxE 'scripts/(commit-checks|heavy-gate|test-commit-checks-parallel)\.sh' "$PRIVATE_COMMIT_CHANGED"; then
  step "提交校验并行流程桩测试"
  bash scripts/test-commit-checks-parallel.sh .
fi

# 改到装机 dSYM 留存脚本或它的自测时跑一遍自测:几秒、只用临时目录(15 章决策 133)。
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && /usr/bin/grep -qxE 'lyrimuse/scripts/dsym-archive(_test)?\.sh' "$PRIVATE_COMMIT_CHANGED"; then
  step "dSYM 留存自测"
  bash lyrimuse/scripts/dsym-archive_test.sh
fi

# 改到装机 / 打包架构检查用的 Mach-O 清单脚本或它的自测时跑一遍自测:几秒、只用临时目录(15 章决策 156)。
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && /usr/bin/grep -qxE 'lyrimuse/scripts/macho-files(\.py|_test\.sh)' "$PRIVATE_COMMIT_CHANGED"; then
  step "Mach-O 清单自测"
  bash lyrimuse/scripts/macho-files_test.sh
fi

# 改到单架构切片的交接(build.sh --slices)时跑一遍自测:几秒、只用临时目录(15 章决策 212)。
if [ -n "${PRIVATE_COMMIT_CHANGED:-}" ] && [ -f "$PRIVATE_COMMIT_CHANGED" ] \
    && /usr/bin/grep -qxE 'lyrimuse/(build|scripts/slices(_test)?)\.sh' "$PRIVATE_COMMIT_CHANGED"; then
  step "单架构切片交接的自测"
  bash lyrimuse/scripts/slices_test.sh
fi

step "等全机重活闸"
heavy_gate_acquire "提交校验 $(basename "$(pwd)")${PRIVATE_COMMIT_LABEL:+ $PRIVATE_COMMIT_LABEL}" check

step "swift build"
# 编译开始前留「编译中」标记,编完才删:校验工具据此分辨「上一次在编译中途被打断」(要整体重编)和「上一次还没开始编
# 就停了」(排队超时、排队时被停掉,目录里的编译状态还是完整的,接着增量编)。
if [ -n "${PRIVATE_COMMIT_COMPILING_MARK:-}" ]; then
  mkdir -p "$(dirname "$PRIVATE_COMMIT_COMPILING_MARK")"
  : > "$PRIVATE_COMMIT_COMPILING_MARK"
fi
(cd lyrimuse && swift build)
if [ -n "${PRIVATE_COMMIT_COMPILED_MARK:-}" ] && [ -n "${PRIVATE_COMMIT_TREE:-}" ]; then
  mkdir -p "$(dirname "$PRIVATE_COMMIT_COMPILED_MARK")"
  printf '%s\n' "$PRIVATE_COMMIT_TREE" > "$PRIVATE_COMMIT_COMPILED_MARK"
fi
if [ -n "${PRIVATE_COMMIT_COMPILING_MARK:-}" ]; then rm -f "$PRIVATE_COMMIT_COMPILING_MARK"; fi

# 发版闸的第 1 道(弱导入白名单)只在打包时跑的话,新用一个高版本系统 API 要到发版才被拦;这里对刚编出的主程序先查一遍。
step "主程序弱导入白名单"
scripts/check-release-binaries.sh --weak-imports "$(cd lyrimuse && swift build --show-bin-path)/lyrimuse"

light="${PRIVATE_COMMIT_LIGHT:-}"

# 引擎测试由同目录的 go-test-shards.py 分几个进程并行跑(见它的头注),不走 go 自己的测试缓存:那份缓存只核对模块
# 目录(lyrimuse-engine/)里的文件,引擎测试还读 Swift 源码、README、shared/ 这些模块外的文件。要不要跑、跑哪几个在
# 这里按改动定:这个目录上一次 go test 通过时的树记在 .build/go-tested-tree,从那棵树到这一棵 lyrimuse-engine/ 下
# 有改动就整套跑;只改了模块外的文件,交给 go-test-plan.py(分析的是这棵树里的测试):none 跳过,一串测试名就只跑
# 这几个,all 整套跑。没有那份记录(头一次、上一次没通过、手动跑、那棵树已经找不到)也整套跑。
# go vet 和 deadcode(不得比 deadcode-baseline.txt 多出新的)跟 go test 互不依赖:改了引擎时在测试之前放到后台跑,
# 后面到它那一步再等结果。
engine_static_checks() {
  # -trimpath 跟 go-test-shards.py 一样:各校验目录共用 go 的编译缓存。
  (cd lyrimuse-engine && go vet -trimpath ./... \
    && go vet -trimpath -tags devtools ./...) || return 1
  local dc_now dc_base added rc=0
  dc_now="$(mktemp)"
  dc_base="$(mktemp)"
  if ! (cd lyrimuse-engine && go run golang.org/x/tools/cmd/deadcode@v0.30.0 -test ./...) \
      | sed 's/.*unreachable func: //' | sort -u > "$dc_now"; then
    echo "!! deadcode 没跑成" >&2
    rc=1
  else
    /usr/bin/grep -vE '^\s*(#|$)' lyrimuse-engine/deadcode-baseline.txt | sort -u > "$dc_base"
    added="$(comm -23 "$dc_now" "$dc_base")"
    if [ -n "$added" ]; then
      echo "!! 新增了死代码(删掉最后一个调用方时把函数一起删):" >&2
      echo "$added" >&2
      rc=1
    fi
  fi
  rm -f "$dc_now" "$dc_base"
  return $rc
}
static_log=".build/engine-static.log"
if [ "$engine_changed" = 1 ]; then
  mkdir -p .build
  engine_static_checks > "$static_log" 2>&1 &
  static_pid=$!
fi

# 下面两个函数在 `||` 后面调用,函数体里 set -e 不生效,每条要判成败的命令自己带 `|| return 1`。
# selftest 用 --skip-build:上面那步 swift build 已经编好全部产品,swift run 再隐式编一遍只多一轮规划(15 章决策 156)。
swift_tests() {
  (cd lyrimuse && swift run --skip-build lyrimuse-selftest -q) || return 1
  sh scripts/test-nowplaying-clients.sh || return 1
}

go_tests() {
  local go_tested=".build/go-tested-tree" go_rerun="all" go_rerun_why="这个目录没有上一次 go test 通过的记录"
  local last_tree since plan go_shards
  if [ -n "${PRIVATE_COMMIT_TREE:-}" ] && [ -n "${PRIVATE_COMMIT_REPO:-}" ] && [ -s "$go_tested" ]; then
    last_tree=""
    read -r last_tree _ < "$go_tested" || true
    since="$(mktemp)"
    if [ -n "$last_tree" ] \
        && git -C "$PRIVATE_COMMIT_REPO" diff --name-only "$last_tree" "$PRIVATE_COMMIT_TREE" > "$since" 2>/dev/null; then
      if /usr/bin/grep -q '^lyrimuse-engine/' "$since"; then
        go_rerun_why="引擎代码在上一次通过之后改过"
      elif plan="$(/usr/bin/python3 "$(dirname "${BASH_SOURCE[0]}")/go-test-plan.py" --engine lyrimuse-engine "$since")"; then
        go_rerun="$plan"
        go_rerun_why="读到的模块外文件在上一次通过之后改过"
      fi
    fi
    rm -f "$since"
  fi
  rm -f "$go_tested"
  go_shards="$(dirname "${BASH_SOURCE[0]}")/go-test-shards.py"
  case "$go_rerun" in
    none)
      echo "    跳过(这个目录上一次通过之后,引擎和它读的模块外文件都没改)"
      ;;
    all)
      echo "    整套跑($go_rerun_why)"
      /usr/bin/python3 -B "$go_shards" lyrimuse-engine || return 1
      ;;
    *)
      echo "    只跑这几个($go_rerun_why):$go_rerun"
      /usr/bin/python3 -B "$go_shards" lyrimuse-engine --run "$go_rerun" || return 1
      ;;
  esac
  if [ -n "${PRIVATE_COMMIT_TREE:-}" ]; then
    mkdir -p .build
    printf '%s\n' "$PRIVATE_COMMIT_TREE" > "$go_tested"
  fi
}

# selftest(连 nowplaying-clients 原生测试)跟 go test 互不依赖,默认同时跑(15 章决策 142)。内存紧时退回串行:
# 内存压力到「严重」(kern.memorystatus_vm_pressure_level ≥ 4)或系统报的可用内存比例(kern.memorystatus_level)
# 低于 LYRIMUSE_CHECKS_PARALLEL_MIN_FREE(默认 20)%;「警告」(2)不算紧。LYRIMUSE_CHECKS_PARALLEL=0 / 1 强制串行 / 并行;
# 自测用 LYRIMUSE_CHECKS_FAKE_MEM="<压力级别> <可用%>" 代替实测值,流程的桩测试是 scripts/test-commit-checks-parallel.sh。
# 并行时 go test 的输出先写进 .build/go-test.log,selftest 那段跑完、go test 也结束后整段打出来;两边都等跑完再判,
# 哪边没过都报、退出码非零。
tests_serial_why=""
tests_in_parallel() {
  local level free min="${LYRIMUSE_CHECKS_PARALLEL_MIN_FREE:-20}"
  case "${LYRIMUSE_CHECKS_PARALLEL:-auto}" in
    0) tests_serial_why="LYRIMUSE_CHECKS_PARALLEL=0"; return 1 ;;
    1) return 0 ;;
  esac
  if [ -n "${LYRIMUSE_CHECKS_FAKE_MEM:-}" ]; then
    read -r level free _ <<EOF_MEM
$LYRIMUSE_CHECKS_FAKE_MEM
EOF_MEM
  else
    level="$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null || echo 1)"
    free="$(sysctl -n kern.memorystatus_level 2>/dev/null || echo 100)"
  fi
  case "$level" in ''|*[!0-9]*) level=1 ;; esac
  case "$free" in ''|*[!0-9]*) free=100 ;; esac
  if [ "$level" -ge 4 ]; then tests_serial_why="内存压力到了严重(级别 $level)"; return 1; fi
  if [ "$free" -lt "$min" ]; then tests_serial_why="可用内存 $free% < $min%"; return 1; fi
  return 0
}
go_pid=""

if [ -n "$light" ]; then
  step "selftest、nowplaying-clients 原生测试:轻校验,跳过"
  if [ "$engine_changed" = 1 ]; then
    step "go test:轻校验,跳过(引擎的编译和类型检查由后台的 go vet 做)"
  else
    step "go vet:轻校验,只编译、类型检查引擎和它的测试"
    (cd lyrimuse-engine && go vet -trimpath -tags devtools ./...)
  fi
elif tests_in_parallel; then
  step "selftest、nowplaying-clients 原生测试与 go test 同时跑"
  go_log=".build/go-test.log"
  mkdir -p .build
  par_t0="$(date +%s)"
  go_tests > "$go_log" 2>&1 &
  go_pid=$!
  swift_rc=0
  swift_tests || swift_rc=$?
  echo "    (selftest + nowplaying-clients 原生测试:$(( $(date +%s) - par_t0 )) 秒)"
  go_rc=0
  wait "$go_pid" || go_rc=$?
  go_pid=""
  echo "==> go test(同时跑的那一份,输出如下)"
  cat "$go_log"
  echo "    (go test:$(( $(date +%s) - par_t0 )) 秒,跟上面那段同时跑)"
  if [ "$swift_rc" != 0 ]; then echo "!! selftest / nowplaying-clients 原生测试没过(退出码 $swift_rc),见上面" >&2; fi
  if [ "$go_rc" != 0 ]; then echo "!! go test 没过(退出码 $go_rc),见上面" >&2; fi
  if [ "$swift_rc" != 0 ] || [ "$go_rc" != 0 ]; then exit 1; fi
else
  step "selftest"
  echo "    跟 go test 一个接一个跑:$tests_serial_why"
  (cd lyrimuse && swift run --skip-build lyrimuse-selftest -q)

  step "nowplaying-clients 原生测试"
  sh scripts/test-nowplaying-clients.sh

  step "go test"
  go_tests || exit 1
fi

if [ "$engine_changed" = 1 ]; then
  step "go vet / deadcode(跟测试一起在后台跑,这里只等结果)"
  static_rc=0
  wait "$static_pid" || static_rc=$?
  static_pid=""
  cat "$static_log"
  if [ "$static_rc" != 0 ]; then exit 1; fi
else
  step "go vet / deadcode:这次没改 lyrimuse-engine/,跳过"
fi

step "全部通过"
echo "    (合计 $(( $(date +%s) - checks_t0 )) 秒)"
