#!/bin/bash
# dsym-archive.sh 自测:临时留存目录里用 clang 现编的小二进制跑 add / find / prune,不碰真的留存目录,几秒跑完。
# 每项打 ok / FAIL,最后一行 all ok 或 N failure(s),退出码对应。
#   bash lyrimuse/scripts/dsym-archive_test.sh
set -u
SCRIPT="$(cd "$(dirname "$0")" && pwd)/dsym-archive.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/dsym-archive-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
export LYRIMUSE_DSYM_ARCHIVE="$T/archive"
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1${2:+
     $2}"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "want [$3] got [$2]"; fi; }

# 编一个带调试信息的小程序,dSYM 存成 $T/src$1/lyrimuse.dSYM;不同的 $1 编出不同的 UUID。
make_dsym() {
  local dir="$T/src$1"
  mkdir -p "$dir"
  printf 'int marker%s(void) { return %s; }\nint main(void) { return marker%s(); }\n' "$1" "$1" "$1" > "$dir/m.c"
  clang -g -O0 -c -o "$dir/m.o" "$dir/m.c" && clang -o "$dir/lyrimuse" "$dir/m.o" && dsymutil "$dir/lyrimuse" -o "$dir/lyrimuse.dSYM" \
    && cp -R "$dir/lyrimuse.dSYM" "$dir/lyrics-romanize.dSYM"
  dwarfdump --uuid "$dir/lyrimuse.dSYM" | awk 'NR == 1 { print $2 }'
}

entries() {
  ls -1 "$LYRIMUSE_DSYM_ARCHIVE" | /usr/bin/grep -E '^[0-9]{8}-[0-9]{6}-[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$' | sort
}

u1="$(make_dsym 1)"
out="$(bash "$SCRIPT" add "$T/src1" "head=abc" 2>&1)" || fail "add 第一份" "$out"
e1="$(entries | tail -1)"
check "add: 子目录名是 时刻-UUID" "$(printf '%s' "$e1" | /usr/bin/grep -cE "^[0-9]{8}-[0-9]{6}-${u1}\$")" 1
check "add: 目录下的 dSYM 都存了" "$(ls "$LYRIMUSE_DSYM_ARCHIVE/$e1" | /usr/bin/grep -c '\.dSYM$')" 2
check "add: uuids.txt 记了 UUID 和相对路径" \
  "$(/usr/bin/grep -c "^UUID: ${u1} ([a-z0-9_]*) lyrimuse.dSYM/Contents/Resources/DWARF/lyrimuse\$" "$LYRIMUSE_DSYM_ARCHIVE/$e1/uuids.txt")" 1
check "add: info.txt 带备注" "$(/usr/bin/grep -c '^head=abc$' "$LYRIMUSE_DSYM_ARCHIVE/$e1/info.txt")" 1
check "add: 留存的 dSYM UUID 不变" "$(dwarfdump --uuid "$LYRIMUSE_DSYM_ARCHIVE/$e1/lyrimuse.dSYM" | awk 'NR == 1 { print $2 }')" "$u1"
addr="$(nm "$T/src1/lyrimuse" | awk '$3 == "_marker1" { print "0x" $1 }')"
check "add: atos 用留存的 dSYM 还原得出符号" \
  "$(atos -o "$LYRIMUSE_DSYM_ARCHIVE/$e1/lyrimuse.dSYM" -l 0x100000000 "$addr" 2>/dev/null | awk '{ print $1 }')" "marker1"

# 隔一秒再存:同一秒里时刻前缀相同,不判 UUID 也看不出多存了一份。
sleep 1
bash "$SCRIPT" add "$T/src1" >/dev/null 2>&1
check "add: 同一 UUID 不再存一份" "$(entries | wc -l | tr -d ' ')" 1

check "find: 找得到" "$(bash "$SCRIPT" find "$(printf '%s' "$u1" | tr '[:upper:]' '[:lower:]')" | awk '$3 ~ /\/lyrimuse\.dSYM$/ { print $1, $3 }')" \
  "$u1 $LYRIMUSE_DSYM_ARCHIVE/$e1/lyrimuse.dSYM"
bash "$SCRIPT" find 00000000-0000-0000-0000-000000000000 >/dev/null 2>&1
check "find: 找不到时退出码 1" "$?" 1

# prune:造 6 份认得出的、几样认不出的,留 3 份。
A="$LYRIMUSE_DSYM_ARCHIVE"
for i in 1 2 3 4 5; do mkdir -p "$A/2026010${i}-120000-0000000${i}-0000-0000-0000-000000000000"; done
: > "$A/notes.txt"
mkdir -p "$A/20260101-120000-bogus" "$A/keep-me" "$A/.incoming.$$"
sleep 0 & dead=$!; wait "$dead"
mkdir -p "$A/.incoming.$dead"
LYRIMUSE_DSYM_KEEP=3 bash "$SCRIPT" prune
check "prune: 只留最新 3 份" "$(entries | tr '\n' ' ')" \
  "20260104-120000-00000004-0000-0000-0000-000000000000 20260105-120000-00000005-0000-0000-0000-000000000000 $e1 "
check "prune: 认不出的名字不碰" "$(ls -d "$A/notes.txt" "$A/20260101-120000-bogus" "$A/keep-me" 2>/dev/null | wc -l | tr -d ' ')" 3
check "prune: 进程还在的临时目录不删" "$([ -d "$A/.incoming.$$" ] && echo kept)" kept
check "prune: 进程已不在的临时目录删掉" "$([ -e "$A/.incoming.$dead" ] && echo left || echo gone)" gone

u2="$(make_dsym 2)"
LYRIMUSE_DSYM_KEEP=3 bash "$SCRIPT" add "$T/src2" >/dev/null 2>&1
check "add 后按份数轮转:最旧那份删掉、新的在" "$(entries | sed 's/^[0-9]*-[0-9]*-//' | tr '\n' ' ')" \
  "00000005-0000-0000-0000-000000000000 $u1 $u2 "

bash "$SCRIPT" add "$T/nope" >/dev/null 2>&1
check "add: 目录下没有 lyrimuse.dSYM 时报错" "$?" 1

if [ "$fails" -eq 0 ]; then echo "all ok"; else echo "$fails failure(s)"; fi
[ "$fails" -eq 0 ]
