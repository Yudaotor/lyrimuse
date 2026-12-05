#!/bin/bash
# macho-files.py 自测:临时目录里放 fat / 单架构 / 静态库 / 资源文件 / 软链接,它列出的必须跟「find -type f 逐个跑 lipo -archs、
# 读得出架构的」完全一致。几秒跑完、只用临时目录。每项打 ok / FAIL,最后一行 all ok 或 N failure(s),退出码对应。
#   bash lyrimuse/scripts/macho-files_test.sh
set -u
SCRIPT="$(cd "$(dirname "$0")" && pwd)/macho-files.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/macho-files-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1${2:+
     $2}"; fails=$((fails + 1)); }

B="$T/Bundle.app/Contents"
mkdir -p "$B/MacOS" "$B/Resources/zh-Hans.lproj" "$B/Frameworks/X.framework/Versions/A"
printf 'int main(void) { return 0; }\n' > "$T/m.c"
printf 'int f(void) { return 1; }\n' > "$T/f.c"
clang -arch arm64 -arch x86_64 -o "$B/MacOS/fat" "$T/m.c"
clang -arch arm64 -o "$B/MacOS/thin" "$T/m.c"
clang -arch arm64 -dynamiclib -o "$B/Frameworks/X.framework/Versions/A/X" "$T/f.c"
clang -arch arm64 -c -o "$T/f.o" "$T/f.c" && cp "$T/f.o" "$B/Resources/obj.o"
ar rcs "$B/Resources/libf.a" "$T/f.o"
chmod -x "$B/Resources/obj.o"
printf '"k" = "v";\n' > "$B/Resources/zh-Hans.lproj/Localizable.strings"
printf '#!/bin/sh\nexit 0\n' > "$B/Resources/script.sh"
printf '\xca\xfe' > "$B/Resources/short.bin"
: > "$B/Resources/empty"
ln -s ../MacOS/fat "$B/Resources/link-to-fat"
ln -s Versions/A/X "$B/Frameworks/X.framework/X"

want="$(find "$T/Bundle.app" -type f | while IFS= read -r f; do
  a="$(lipo -archs "$f" 2>/dev/null || true)"
  [ -n "$a" ] && echo "$f"
done | sort)"
got="$(/usr/bin/python3 "$SCRIPT" "$T/Bundle.app" | sort)"
if [ "$got" = "$want" ]; then ok "跟逐个跑 lipo 读得出架构的文件一致($(printf '%s\n' "$want" | wc -l | tr -d ' ') 个)"; else fail "跟 lipo 不一致" "want [$want] got [$got]"; fi
case "$want" in *libf.a*) ok "lipo 认静态库,清单里有它" ;; *) fail "lipo 没认出静态库,这条用例没测到" ;; esac
case "$got" in *link-to-fat*) fail "列出了软链接" ;; *) ok "不列软链接" ;; esac

/usr/bin/python3 "$SCRIPT" "$T/nope" > /dev/null 2>&1
rc=$?
if [ "$rc" = 2 ]; then ok "目录不存在退出码 2"; else fail "目录不存在退出码 $rc"; fi

if [ "$fails" = 0 ]; then echo "all ok"; else echo "$fails failure(s)"; fi
[ "$fails" = 0 ]
