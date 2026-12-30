#!/bin/bash
# 单架构切片的交接:一台机器用 `build.sh --slices <架构> <目录>` 编好一种架构,另一台打包时经 LYRIMUSE_SLICES_DIR 拿来用,
# 不再编那一半(release.yml 的 slice-x86_64 → build)。只有函数,由 build.sh source;自测 slices_test.sh。见 15 章决策 212。
#
# 切片目录:五个程序(sdk 字段已写好、还没剥符号)、dsym/<程序>.dSYM、有的话再加 Bergamot helper;identity 记它是用什么编的,
# SHA256SUMS 记每个文件的哈希。两台机器的 Xcode、SDK、源码、版本号只要有一样不同就不用这份、在本机重编:两半用不同编译器编的包
# 照样装得上、跑得起来,事后看不出来。

SLICE_SWIFT_PROGRAMS=(lyrimuse lyrics-translate lyrics-romanize)
SLICE_GO_PROGRAMS=(lyrimuse-engine lyrimuse-plugin-host)

# slice_source_id <仓库里 lyrimuse/ 的路径>:提交号加上没提交的改动。读不出来时每次都不同,当成对不上。
slice_source_id() {
  local dir="$1" head dirty
  if ! head="$(git -C "$dir" rev-parse HEAD 2>/dev/null)"; then echo "unknown-$$-$(date +%s)"; return 0; fi
  dirty="$(cd "$dir" && {
    git diff HEAD -- . ../lyrimuse-engine
    git ls-files -z -o --exclude-standard -- . ../lyrimuse-engine | xargs -0 shasum -a 256
  } | shasum -a 256 | cut -c1-16)"
  echo "$head-$dirty"
}

# slice_identity <架构> <源码标识> <版本号> <编译配置> <写进 sdk 字段的版本>
slice_identity() {
  printf 'arch=%s\nsource=%s\nversion=%s\nconfig=%s\nsdk=%s\n' "$@"
  printf 'sdk_build=%s\n' "$(xcrun --show-sdk-build-version 2>/dev/null)"
  printf 'swift=%s\n' "$(swift --version 2>/dev/null | sed -n 1p)"
}

# slice_seal <切片目录> <identity 文本>:写 identity 和 SHA256SUMS。
slice_seal() {
  local dir="$1"
  printf '%s\n' "$2" > "$dir/identity"
  rm -f "$dir/SHA256SUMS"
  (cd "$dir" && find . -type f ! -name SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256) > "$dir.sums"
  mv "$dir.sums" "$dir/SHA256SUMS"
}

# slice_take <切片目录> <identity 文本> <架构> <拷到哪>:对得上就拷过去、返回 0;对不上打一行原因、返回 1。
slice_take() {
  local dir="$1" want="$2" arch="$3" out="$4" name
  if [ ! -f "$dir/identity" ] || [ ! -f "$dir/SHA256SUMS" ]; then
    echo "    切片 $arch:没有编好的,在这里编"
    return 1
  fi
  if [ "$(cat "$dir/identity")" != "$want" ]; then
    echo "    切片 $arch:编它的环境或源码跟这里不同,在这里重编(< 编好的那份,> 这里):"
    diff "$dir/identity" <(printf '%s\n' "$want") | sed -n 's/^[<>]/      &/p'
    return 1
  fi
  if ! (cd "$dir" && shasum -a 256 -c --status SHA256SUMS); then
    echo "    切片 $arch:文件跟 SHA256SUMS 对不上,在这里重编"
    return 1
  fi
  for name in "${SLICE_SWIFT_PROGRAMS[@]}" "${SLICE_GO_PROGRAMS[@]}"; do
    if [ "$(lipo -archs "$dir/$name" 2>/dev/null)" != "$arch" ]; then
      echo "    切片 $arch:$name 缺了或者架构不对,在这里重编"
      return 1
    fi
  done
  for name in "${SLICE_SWIFT_PROGRAMS[@]}"; do
    if [ ! -f "$dir/dsym/$name.dSYM/Contents/Resources/DWARF/$name" ]; then
      echo "    切片 $arch:缺 $name 的 dSYM,在这里重编"
      return 1
    fi
  done
  rm -rf "$out"
  mkdir -p "$out"
  if ! ditto "$dir" "$out"; then
    rm -rf "$out"
    echo "    切片 $arch:拷不过来,在这里重编"
    return 1
  fi
  echo "    切片 $arch:用编好的那份($dir)"
}

# merge_dsyms <输出 .dSYM> <单架构 .dSYM>…:合成一份,跟对两种架构都有的程序跑 dsymutil 的结果同一个布局。
# dSYM 只能在编它的那台机器上从 .o 里取,所以先各自生成、再合。
merge_dsyms() {
  local out="$1" name dsym dwarfs=()
  shift
  name="$(basename "$out" .dSYM)"
  rm -rf "$out"
  ditto "$1" "$out"
  if [ "$#" -eq 1 ]; then return 0; fi
  for dsym in "$@"; do
    dwarfs+=("$dsym/Contents/Resources/DWARF/$name")
    if [ -d "$dsym/Contents/Resources/Relocations" ]; then
      ditto "$dsym/Contents/Resources/Relocations" "$out/Contents/Resources/Relocations"
    fi
  done
  lipo -create "${dwarfs[@]}" -output "$out/Contents/Resources/DWARF/$name"
}
