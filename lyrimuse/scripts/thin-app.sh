#!/bin/bash
# 从两种架构都有的 Lyrimuse.app 切出只含一种架构的那一份,重新签名。
#
#     lyrimuse/scripts/thin-app.sh <universal 的 Lyrimuse.app> <arm64|x86_64> <输出的 Lyrimuse.app>
#
# package.sh 只编一次(两种架构各一遍),三个安装包从同一批切片来:兼容包就是 build.sh 装配好的那份,Apple 芯片包和
# Intel 包由这里切。切完机器码跟兼容包里对应那一半逐字节相同,崩溃符号两份(arm64 / intel)就够三个包用。
# 源包一个字节不动;输出路径已存在就拒绝。
#
# 签名身份照源包来:LYRIMUSE_SIGN_ID 有值用它(跟 build.sh 同一个变量),没有就读源包签名里的证书名,ad-hoc 的仍是 ad-hoc。
# 每个代码对象沿用原来的 identifier、entitlements、flags(--preserve-metadata),由内到外签:framework 的资源清单里记着
# 内层组件的 cdhash,先签外层会对不上。系统授权按签名要求认,切完的要求必须跟源包一样,这里核对。见 15 章决策 190。
set -euo pipefail

usage="用法: thin-app.sh <universal 的 Lyrimuse.app> <arm64|x86_64> <输出的 Lyrimuse.app>"
src="${1:?$usage}"
arch="${2:?$usage}"
out="${3:?$usage}"
here="$(cd "$(dirname "$0")" && pwd)"

case "$arch" in
  arm64|x86_64) ;;
  *) echo "!! 不认识的架构:$arch(只认 arm64 / x86_64)" >&2; exit 2 ;;
esac
[ -d "$src/Contents" ] || { echo "!! $src 不是 .app" >&2; exit 2; }
[ ! -e "$out" ] || { echo "!! $out 已存在" >&2; exit 2; }

sign_id="${LYRIMUSE_SIGN_ID:-}"
if [ -z "$sign_id" ]; then
  signature="$(codesign -dvv "$src" 2>&1)"
  if grep -q '^Signature=adhoc$' <<< "$signature"; then
    sign_id="-"
  else
    sign_id="$(sed -n 's/^Authority=//p' <<< "$signature" | head -1)"
  fi
  [ -n "$sign_id" ] || { echo "!! 读不出 $src 的签名身份" >&2; exit 1; }
fi

mkdir -p "$(dirname "$out")"
# ditto:framework 里的符号链接按链接原样留着,拆成实体就破坏签名。
ditto "$src" "$out"

# 实时活动要 macOS 27.3,Intel Mac 装不上那个系统,Intel 包里不放它的附加件。
if [ "$arch" = x86_64 ]; then
  rm -rf "$out/Contents/PlugIns/LyricsActivity.appex" "$out/Contents/Frameworks/LyrimuseLiveActivity.bundle"
  if [ -d "$out/Contents/PlugIns" ]; then rmdir "$out/Contents/PlugIns"; fi
fi

machos="$(/usr/bin/python3 "$here/macho-files.py" "$out")"
[ -n "$machos" ] || { echo "!! $out 里一个 Mach-O 都没找到" >&2; exit 1; }
while IFS= read -r f; do
  archs="$(lipo -archs "$f")"
  [ "$archs" != "$arch" ] || continue
  case " $archs " in
    *" $arch "*) ;;
    *) echo "!! ${f#"$out"/} 里没有 $arch(只有 $archs)" >&2; exit 1 ;;
  esac
  mode="$(stat -f %Lp "$f")"
  lipo -thin "$arch" "$f" -output "$f.thin"
  chmod "$mode" "$f.thin"
  mv "$f.thin" "$f"
done <<< "$machos"

# 要重签的代码对象:每个 .app / .xpc / .framework / .appex 和 Frameworks/ 下的 .bundle(不含最外层),加上不是某个包主执行文件的 Mach-O(主执行文件跟着包一起签)。
# 路径深的先签。下面 case 的模式带左括号:macOS 自带的 bash 3.2 在 $( ) 里认不出不成对的右括号。
objects="$(
  {
    find "$out/Contents" -type d \( -name "*.app" -o -name "*.xpc" -o -name "*.framework" -o -name "*.appex" \)
    find "$out/Contents/Frameworks" -type d -name "*.bundle"
    while IFS= read -r f; do
      case "$f" in
        (*/Contents/MacOS/*) continue ;;
      esac
      name="$(basename "$f")"
      case "$f" in
        (*/"$name".framework/Versions/*/"$name") continue ;;
      esac
      printf '%s\n' "$f"
    done <<< "$machos"
  } | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-
)"
while IFS= read -r object; do
  codesign --force --sign "$sign_id" --preserve-metadata=identifier,entitlements,flags "$object" 2>/dev/null || {
    echo "!! 重签失败:${object#"$out"/}" >&2
    exit 1
  }
done <<< "$objects"
codesign --force --sign "$sign_id" --preserve-metadata=identifier,entitlements,flags "$out"
codesign -v --deep --strict "$out"

# requirement <路径>:签名要求;ad-hoc 的要求是 cdhash,切完必然不同,只比证书签的。
requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^\(# \)\{0,1\}designated => //p'; }
if [ "$sign_id" != "-" ]; then
  for rel in "" "/Contents/Resources/lyrimuse-engine"; do
    want="$(requirement "$src$rel")"
    got="$(requirement "$out$rel")"
    if [ -z "$want" ] || [ "$want" != "$got" ]; then
      echo "!! 切完的签名要求变了(${rel:-App 本体}):「${got}」,源包是「${want}」" >&2
      exit 1
    fi
  done
fi
echo "    切出 $arch:$(wc -l <<< "$machos" | tr -d ' ') 个 Mach-O,重签 $(wc -l <<< "$objects" | tr -d ' ') 个代码对象加 App 本体"
