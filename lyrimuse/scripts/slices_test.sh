#!/bin/bash
# slices.sh 的自测:用 clang 现编几个小程序当切片,只写临时目录,几秒。
#   bash lyrimuse/scripts/slices_test.sh
set -euo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/slices.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0
check() { # check <说明> <期望> <实际>
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1:期望「$2」,实际「$3」"; failed=1; fi
}
taken() { # taken <切片目录> <identity> <架构>:yes / no
  if slice_take "$1" "$2" "$3" "$tmp/out" > "$tmp/said"; then echo yes; else echo no; fi
}

# .o 分开留着,dsymutil 要从里面取调试信息。
make_slice() { # make_slice <架构> <目录>
  local arch="$1" dir="$2" name
  mkdir -p "$dir/dsym"
  for name in "${SLICE_SWIFT_PROGRAMS[@]}" "${SLICE_GO_PROGRAMS[@]}"; do
    printf 'int helper(int x) { return x + 1; }\nint main(void) { return helper(-1); }\n' > "$tmp/$name.c"
    clang -g -arch "$arch" -mmacosx-version-min=14.0 -c "$tmp/$name.c" -o "$tmp/$name-$arch.o"
    clang -arch "$arch" -mmacosx-version-min=14.0 "$tmp/$name-$arch.o" -o "$dir/$name"
  done
  for name in "${SLICE_SWIFT_PROGRAMS[@]}"; do dsymutil "$dir/$name" -o "$dir/dsym/$name.dSYM"; done
}
make_slice x86_64 "$tmp/x"
make_slice arm64 "$tmp/a"
id="$(slice_identity x86_64 abc-1 1.2.3 release 26.5)"
slice_seal "$tmp/x" "$id"

check "对得上就拿来用" yes "$(taken "$tmp/x" "$id" x86_64)"
check "拷过来的一个字节不差" "" "$(diff -r "$tmp/x" "$tmp/out")"
check "执行位还在" yes "$([ -x "$tmp/out/lyrimuse" ] && echo yes)"
check "目录不存在时不用" no "$(taken "$tmp/none" "$id" x86_64)"
for change in "s/^source=.*/source=abc-2/" "s/^version=.*/version=1.2.4/" "s/^sdk=.*/sdk=26.4/" "s/^sdk_build=.*/sdk_build=0/" \
  "s/^swift=.*/swift=other/" "s/^config=.*/config=debug/"; do
  check "这里跟编它的不同时不用($change)" no "$(taken "$tmp/x" "$(sed "$change" <<< "$id")" x86_64)"
done
check "说得出差在哪" 1 "$(taken "$tmp/x" "$(sed 's/^sdk=.*/sdk=26.4/' <<< "$id")" x86_64 > /dev/null; /usr/bin/grep -c '> sdk=26.4' "$tmp/said")"

cp -R "$tmp/x" "$tmp/bad"
printf 'x' >> "$tmp/bad/lyrimuse-engine"
check "文件坏了不用" no "$(taken "$tmp/bad" "$id" x86_64)"
rm -rf "$tmp/bad"; cp -R "$tmp/x" "$tmp/bad"
rm "$tmp/bad/lyrimuse-plugin-host"; slice_seal "$tmp/bad" "$id"
check "少一个程序不用" no "$(taken "$tmp/bad" "$id" x86_64)"
rm -rf "$tmp/bad"; cp -R "$tmp/x" "$tmp/bad"
rm -rf "$tmp/bad/dsym/lyrics-romanize.dSYM"; slice_seal "$tmp/bad" "$id"
check "少一个 dSYM 不用" no "$(taken "$tmp/bad" "$id" x86_64)"
rm -rf "$tmp/bad"; cp -R "$tmp/x" "$tmp/bad"
cp "$tmp/a/lyrimuse" "$tmp/bad/lyrimuse"; slice_seal "$tmp/bad" "$id"
check "混进别的架构不用" no "$(taken "$tmp/bad" "$id" x86_64)"
check "没用上时不留半份" no "$([ -e "$tmp/out/lyrimuse" ] && [ "$(lipo -archs "$tmp/out/lyrimuse")" != x86_64 ] && echo yes || echo no)"

# 各自生成再合的 dSYM,跟对合好的程序直接跑 dsymutil 的一样。
lipo -create "$tmp/a/lyrimuse" "$tmp/x/lyrimuse" -output "$tmp/lyrimuse"
dsymutil "$tmp/lyrimuse" -o "$tmp/direct/lyrimuse.dSYM"
mkdir -p "$tmp/merged"
merge_dsyms "$tmp/merged/lyrimuse.dSYM" "$tmp/a/dsym/lyrimuse.dSYM" "$tmp/x/dsym/lyrimuse.dSYM"
uuids() { dwarfdump --uuid "$1" | awk '{print $2, $3}' | sort; }
files() { (cd "$1" && find . -type f | LC_ALL=C sort); }
check "合出来的 dSYM:UUID 一样" "$(uuids "$tmp/direct/lyrimuse.dSYM")" "$(uuids "$tmp/merged/lyrimuse.dSYM")"
check "合出来的 dSYM:文件清单一样" "$(files "$tmp/direct/lyrimuse.dSYM")" "$(files "$tmp/merged/lyrimuse.dSYM")"
merge_dsyms "$tmp/merged/lyrimuse.dSYM" "$tmp/a/dsym/lyrimuse.dSYM"
check "只有一种架构时原样拷" "" "$(diff -r "$tmp/a/dsym/lyrimuse.dSYM" "$tmp/merged/lyrimuse.dSYM")"

# 源码标识:提交号之外,没提交的改动、没跟踪的文件都算进去;不是 git 仓库时对不上任何一份。
git init -q "$tmp/repo"
mkdir -p "$tmp/repo/lyrimuse" "$tmp/repo/lyrimuse-engine"
echo one > "$tmp/repo/lyrimuse/a"; echo one > "$tmp/repo/lyrimuse-engine/b"
git -C "$tmp/repo" add -A
git -C "$tmp/repo" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm t
clean="$(slice_source_id "$tmp/repo/lyrimuse")"
check "源码标识:同一份源码两次一样" "$clean" "$(slice_source_id "$tmp/repo/lyrimuse")"
echo two > "$tmp/repo/lyrimuse-engine/b"
check "源码标识:引擎有没提交的改动就变" yes "$([ "$(slice_source_id "$tmp/repo/lyrimuse")" != "$clean" ] && echo yes)"
echo one > "$tmp/repo/lyrimuse-engine/b"; echo new > "$tmp/repo/lyrimuse/c"
check "源码标识:多一个没跟踪的文件就变" yes "$([ "$(slice_source_id "$tmp/repo/lyrimuse")" != "$clean" ] && echo yes)"
mkdir "$tmp/plain"
check "源码标识:不是仓库时标成 unknown" unknown "$(GIT_CEILING_DIRECTORIES="$tmp" slice_source_id "$tmp/plain" | cut -d- -f1)"
exit "$failed"
