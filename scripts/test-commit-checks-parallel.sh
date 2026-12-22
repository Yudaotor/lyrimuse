#!/bin/bash
# commit-checks.sh「selftest 与 go test 同时跑」(15 章决策 142)的桩测试:swift / go / 各检查脚本全换成桩,不编译任何东西、
# 不碰真的闸目录,半分钟内。只测流程:并行、任一侧失败都报失败、内存紧退回串行、强制开关、go 没过不记通过树、
# 被 TERM 时等 go 跑完再放闸。改了 commit-checks.sh、heavy-gate.sh 或本脚本时提交校验会跑它。
# 不看墙上时间(同 test-heavy-gate.sh,15 章决策 148 补记):「确实同时跑」看两段桩开始时有没有互相等到对方开始,不比总秒数;
# 「被 TERM」等两段都开始了再发,go 那段等收到 TERM 之后才结束。等待最多 30 秒,只在真卡死时才用得上。
# commit-checks.sh 新加一步要读的脚本时,在下面的桩清单里补一个,不然第一项就红。
# 用法:scripts/test-commit-checks-parallel.sh [仓库或工作树根,默认本脚本上一级]
# 每项打 ok / FAIL,最后一行 all ok 或 N failure(s),退出码对应。
set -u
# 从外面带进来的校验 / 闸设置一律清掉:在 verify 里跑时,改动清单、轻校验、强制并行这些会改掉每一项的结果。
unset PRIVATE_COMMIT_CHANGED PRIVATE_COMMIT_TREE PRIVATE_COMMIT_REPO PRIVATE_COMMIT_COMPILED_MARK PRIVATE_COMMIT_COMPILING_MARK \
  PRIVATE_COMMIT_LABEL PRIVATE_COMMIT_LIGHT LYRIMUSE_CHECKS_PARALLEL LYRIMUSE_CHECKS_PARALLEL_MIN_FREE LYRIMUSE_CHECKS_FAKE_MEM \
  LYRIMUSE_HEAVY_GATE_TOKEN LYRIMUSE_HEAVY_GATE LYRIMUSE_HEAVY_SLOTS LYRIMUSE_HEAVY_WAIT_MAX LYRIMUSE_HEAVY_TIGHTEN
SRC="$(cd "${1:-$(dirname "$0")/..}" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/cc-par-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1${2:+
     $2}"; fails=$((fails + 1)); }

R="$T/tree"
mkdir -p "$R/scripts" "$R/.github/scripts" "$R/lyrimuse/Localization" "$R/lyrimuse/scripts" "$R/lyrimuse-engine" "$T/goroot/bin" "$T/bin" "$T/binpath"
cp "$SRC/scripts/commit-checks.sh" "$SRC/scripts/heavy-gate.sh" "$R/scripts/"
printf 'module x\n\ngo 1.25\n\ntoolchain go1.25.0\n' > "$R/lyrimuse-engine/go.mod"
echo 'x.go:1:1: dummy' > "$R/lyrimuse-engine/deadcode-baseline.txt"
echo '{}' > "$R/lyrimuse/Localization/Localizable.xcstrings"
for f in scripts/gen-feature-list.py scripts/check-quick-controls.py scripts/check-swift-plus-chains.py scripts/check-swift-local-types.py \
    scripts/check-retired-defaults.py scripts/check-comment-hygiene.py scripts/check-doc-orphans.py scripts/decision-number.py \
    lyrimuse/Localization/generate-strings.py .github/scripts/compose_release_notes.py .github/scripts/test_mirror_to_r2.py \
    lyrimuse/scripts/check_strings_parity.py; do
  echo 'import sys; sys.exit(0)' > "$R/$f"
done
# go 测试桩:开始时留 go-start;FAKE_RENDEZVOUS=1 时等 selftest 桩也开始了(最多 30 秒,等到了留 go-saw-swift);
# 有 FAKE_GO_WAIT_FILE 时等那个文件出现(最多 30 秒);再睡 FAKE_GO_SECS 秒,FAKE_GO_FAIL=1 时失败;结束时留 go-done。
cat > "$R/scripts/go-test-shards.py" <<'PY'
import os, sys, time
d = os.environ["FAKE_DIR"]
def wait_for(name):
    end = time.time() + 30
    while time.time() < end:
        if os.path.exists(os.path.join(d, name)):
            return True
        time.sleep(0.05)
    return False
open(os.path.join(d, "go-start"), "w").close()
if os.environ.get("FAKE_RENDEZVOUS") == "1" and wait_for("swift-start"):
    open(os.path.join(d, "go-saw-swift"), "w").close()
if os.environ.get("FAKE_GO_WAIT_FILE"):
    wait_for(os.environ["FAKE_GO_WAIT_FILE"])
time.sleep(float(os.environ.get("FAKE_GO_SECS", "0.5")))
print("GO-STUB ran", " ".join(sys.argv[1:]))
open(os.path.join(os.environ["FAKE_DIR"], "go-done"), "w").close()
sys.exit(1 if os.environ.get("FAKE_GO_FAIL") == "1" else 0)
PY
printf '#!/bin/sh\nexit 0\n' > "$R/scripts/check-release-binaries.sh"
printf '#!/bin/sh\necho NATIVE-STUB\nexit 0\n' > "$R/scripts/test-nowplaying-clients.sh"
chmod +x "$R/scripts/"*.sh
cat > "$T/goroot/bin/go" <<EOF2
#!/bin/sh
case "\$1" in env) echo "$T/goroot" ;; esac
exit 0
EOF2
printf '#!/bin/sh\nexit 0\n' > "$T/goroot/bin/gofmt"
# selftest 桩:开始时留 swift-start;FAKE_RENDEZVOUS=1 时等 go 桩也开始了(最多 30 秒,等到了留 swift-saw-go);
# 再睡 FAKE_SWIFT_SECS 秒,FAKE_SWIFT_FAIL=1 时失败。
cat > "$T/bin/swift" <<EOF2
#!/bin/sh
case "\$*" in
  *show-bin-path*) echo "$T/binpath" ;;
  "run --skip-build lyrimuse-selftest"*)
    touch "$T/swift-start"
    if [ "\${FAKE_RENDEZVOUS:-}" = 1 ]; then
      end=\$(( \$(date +%s) + 30 ))
      while [ ! -e "$T/go-start" ] && [ "\$(date +%s)" -lt "\$end" ]; do sleep 0.05; done
      [ -e "$T/go-start" ] && touch "$T/swift-saw-go"
    fi
    sleep "\${FAKE_SWIFT_SECS:-0.5}"; echo SWIFT-STUB ran; [ "\${FAKE_SWIFT_FAIL:-}" = 1 ] && exit 1; exit 0 ;;
esac
exit 0
EOF2
chmod +x "$T/goroot/bin/"* "$T/bin/swift"

clear_marks() { rm -f "$T/go-done" "$T/go-start" "$T/swift-start" "$T/go-saw-swift" "$T/swift-saw-go" "$T/term-sent"; }
# wait_until <秒> <命令…>:等到命令成功,最多 <秒> 秒(按墙上时间);到点还不成立返回 1。
wait_until() {
  local end=$(( $(date +%s) + $1 ))
  shift
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep 0.05
  done
}
run_cc() {  # 环境变量写在前面;输出写 $T/out,返回退出码
  clear_marks
  (cd "$R" && env PATH="$T/bin:$T/goroot/bin:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_DIR="$T" \
    LYRIMUSE_HEAVY_GATE_DIR="$T/gate" LYRIMUSE_HEAVY_FAKE_FILE=/dev/null "$@" bash scripts/commit-checks.sh) > "$T/out" 2>&1
}

# 1. 都过、并行:退出码 0,两段都跑了,两段确实同时在跑。原来比「go 3 秒 + selftest 3 秒,这一步 < 5 秒」,负载高时
#    光起进程就拖过 5 秒;现在两个桩开始后各自等对方开始,两边都等到了 = 各自结束前对方已经开始 = 有重叠,不看秒数。
#    改成先后跑时先跑的那个等满 30 秒也等不到,这一项照样红。
run_cc LYRIMUSE_CHECKS_PARALLEL=1 FAKE_RENDEZVOUS=1; rc=$?
if [ "$rc" = 0 ] && grep -q '同时跑' "$T/out" && grep -q SWIFT-STUB "$T/out" && grep -q NATIVE-STUB "$T/out" \
    && grep -q GO-STUB "$T/out" && grep -q '全部通过' "$T/out"; then ok "并行都过:退出码 0,三段都跑了"; else fail "并行都过" "rc=$rc $(tail -5 "$T/out")"; fi
if [ -e "$T/go-saw-swift" ] && [ -e "$T/swift-saw-go" ]; then ok "并行:go 与 selftest 各自结束前都等到了对方开始"
else fail "并行确实重叠" "go 等到 selftest 开始:$([ -e "$T/go-saw-swift" ] && echo 是 || echo 否),selftest 等到 go 开始:$([ -e "$T/swift-saw-go" ] && echo 是 || echo 否)"; fi
if grep -qE '^    \(selftest \+ nowplaying-clients 原生测试:[0-9]+ 秒\)' "$T/out" && grep -qE '^    \(go test:[0-9]+ 秒' "$T/out"; then
  ok "并行时两段各打用时行"; else fail "并行时两段各打用时行" "$(grep '秒' "$T/out")"; fi

# 2. 并行、go 没过:退出码 1,selftest 照样跑完,报 go test 没过
run_cc LYRIMUSE_CHECKS_PARALLEL=1 FAKE_GO_FAIL=1; rc=$?
if [ "$rc" = 1 ] && grep -q '!! go test 没过' "$T/out" && grep -q SWIFT-STUB "$T/out" && ! grep -q '全部通过' "$T/out"; then
  ok "并行 go 没过:退出码 1、报 go test 没过"; else fail "并行 go 没过" "rc=$rc $(tail -5 "$T/out")"; fi

# 3. 并行、selftest 没过:退出码 1,等 go 跑完、打出它的输出,报 selftest 没过
run_cc LYRIMUSE_CHECKS_PARALLEL=1 FAKE_SWIFT_FAIL=1 FAKE_GO_SECS=2.5 FAKE_SWIFT_SECS=0.2; rc=$?
if [ "$rc" = 1 ] && grep -q '!! selftest / nowplaying-clients 原生测试没过' "$T/out" && grep -q GO-STUB "$T/out" \
    && [ -e "$T/go-done" ] && ! grep -q '!! go test 没过' "$T/out"; then
  ok "并行 selftest 没过:退出码 1、等 go 跑完再报"; else fail "并行 selftest 没过" "rc=$rc $(tail -5 "$T/out")"; fi

# 4. 两边都没过:两条都报
run_cc LYRIMUSE_CHECKS_PARALLEL=1 FAKE_SWIFT_FAIL=1 FAKE_GO_FAIL=1; rc=$?
if [ "$rc" = 1 ] && grep -q '!! go test 没过' "$T/out" && grep -q '!! selftest' "$T/out"; then ok "两边都没过:两条都报"; else fail "两边都没过" "rc=$rc"; fi

# 5. go 没过不记通过树;过了才记
run_cc LYRIMUSE_CHECKS_PARALLEL=1 FAKE_GO_FAIL=1 PRIVATE_COMMIT_TREE=t1; rc=$?
if [ ! -e "$R/.build/go-tested-tree" ]; then ok "go 没过不记 go-tested-tree"; else fail "go 没过不记 go-tested-tree"; fi
run_cc LYRIMUSE_CHECKS_PARALLEL=1 PRIVATE_COMMIT_TREE=t2; rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$R/.build/go-tested-tree" 2>/dev/null)" = t2 ]; then ok "go 过了记 go-tested-tree"; else fail "go 过了记 go-tested-tree" "rc=$rc"; fi
rm -f "$R/.build/go-tested-tree"

# 6. 强制串行:分三步、go 没过照样退出码 1
run_cc LYRIMUSE_CHECKS_PARALLEL=0 FAKE_GO_FAIL=1; rc=$?
if [ "$rc" = 1 ] && grep -q '一个接一个跑:LYRIMUSE_CHECKS_PARALLEL=0' "$T/out" && grep -q '^==> go test$' "$T/out"; then
  ok "LYRIMUSE_CHECKS_PARALLEL=0 串行、go 没过退出码 1"; else fail "强制串行" "rc=$rc $(tail -5 "$T/out")"; fi
run_cc LYRIMUSE_CHECKS_PARALLEL=0 FAKE_SWIFT_FAIL=1; rc=$?
if [ "$rc" != 0 ] && ! grep -q GO-STUB "$T/out"; then ok "串行 selftest 没过:当场停、不跑 go"; else fail "串行 selftest 没过" "rc=$rc"; fi

# 7. 内存紧自动退回串行,警告级别、内存够时照样并行(内存读数用假数据)
run_cc LYRIMUSE_CHECKS_FAKE_MEM="1 12"; rc=$?
if [ "$rc" = 0 ] && grep -q '一个接一个跑:可用内存 12% < 20%' "$T/out"; then ok "可用内存 12% < 20%:自动串行"; else fail "可用内存低自动串行" "rc=$rc $(grep -E '一个接一个|同时跑' "$T/out")"; fi
run_cc LYRIMUSE_CHECKS_FAKE_MEM="4 60"; rc=$?
if [ "$rc" = 0 ] && grep -q '一个接一个跑:内存压力到了严重(级别 4)' "$T/out"; then ok "内存压力严重:自动串行"; else fail "内存压力严重自动串行" "rc=$rc $(grep -E '一个接一个|同时跑' "$T/out")"; fi
run_cc LYRIMUSE_CHECKS_FAKE_MEM="2 40"; rc=$?
if [ "$rc" = 0 ] && grep -q '同时跑' "$T/out"; then ok "内存压力警告(这台机器的常态)、可用 40%:照样并行"; else fail "压力警告照样并行" "rc=$rc $(grep -E '一个接一个|同时跑' "$T/out")"; fi
run_cc LYRIMUSE_CHECKS_FAKE_MEM="1 45"; rc=$?
if [ "$rc" = 0 ] && grep -q '同时跑' "$T/out"; then ok "内存够(级别 1、45%):自动并行"; else fail "内存够自动并行" "rc=$rc $(grep -E '一个接一个|同时跑' "$T/out")"; fi

# 8. 并行时被 TERM:等 go 跑完再放闸(go-done 在、令牌放回)。等两个桩都开始了才发 TERM(原来看到「同时跑」那行最多
#    等 10 秒就发,负载高时 go 还没起来就发出去了);go 桩等到 TERM 发出(term-sent)之后才结束,收到 TERM 时它一定还在跑。
clear_marks
(cd "$R" && exec env PATH="$T/bin:$T/goroot/bin:/usr/bin:/bin:/usr/sbin:/sbin" FAKE_DIR="$T" LYRIMUSE_HEAVY_GATE_DIR="$T/gate" \
  LYRIMUSE_HEAVY_FAKE_FILE=/dev/null LYRIMUSE_CHECKS_PARALLEL=1 FAKE_GO_WAIT_FILE=term-sent FAKE_GO_SECS=0.5 FAKE_SWIFT_SECS=1 \
  bash scripts/commit-checks.sh) > "$T/out" 2>&1 &
cc=$!
both_started() { [ -e "$T/go-start" ] && [ -e "$T/swift-start" ]; }
wait_until 30 both_started; started=$?
kill -TERM "$cc"; touch "$T/term-sent"; wait "$cc"; rc=$?
if [ "$started" = 0 ] && [ "$rc" != 0 ] && [ -e "$T/go-done" ] && [ -z "$(ls "$T/gate" | grep token-)" ]; then
  ok "并行时被 TERM:等 go 跑完再放闸(退出码 $rc)"
else fail "并行时被 TERM" "两段都开始了:$([ "$started" = 0 ] && echo 是 || echo 否) rc=$rc go-done=$([ -e "$T/go-done" ] && echo 有 || echo 无) gate=$(ls "$T/gate")"; fi

if [ "$fails" = 0 ]; then echo "all ok"; else echo "$fails failure(s)"; fi
[ "$fails" = 0 ]
