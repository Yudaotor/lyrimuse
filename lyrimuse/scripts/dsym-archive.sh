#!/bin/bash
# 装机 dSYM 留存:build.sh 每次把包换进 /Applications 后,把这次剥符号前存下的 dSYM 另存一份,按主程序 UUID 找得到;
# .build/dsym/<架构>/ 那份仍只留最近一次。见 15 章决策 133。
#
#   dsym-archive.sh add <dSYM 目录> [备注]   另存 <dSYM 目录> 下的 *.dSYM,写 uuids.txt 和 info.txt,再按份数删旧的
#   dsym-archive.sh find <UUID> […]           列出含这个 UUID 的留存 dSYM:<UUID> <架构> <dSYM 路径>;找不到的退出码 1
#   dsym-archive.sh prune                     只按份数删旧的
#
# 留存目录 $LYRIMUSE_DSYM_ARCHIVE(默认 ~/Library/Caches/lyrimuse-dsym),每份一个子目录
# <yyyyMMdd-HHmmss>-<主程序第一个架构的 UUID>,dSYM 用 ditto --hfsCompression 存(APFS 透明压缩,atos / dwarfdump
# 照常读,三份合计约 60 MB)。留最近 $LYRIMUSE_DSYM_KEEP 份(默认 20)。删只认这个名字格式和本脚本自己的
# .incoming.<pid> 临时目录,别的文件不碰。build.sh 的排队锁保证同一时刻只有一个 add。
set -euo pipefail

ARCHIVE="${LYRIMUSE_DSYM_ARCHIVE:-$HOME/Library/Caches/lyrimuse-dsym}"
KEEP="${LYRIMUSE_DSYM_KEEP:-20}"
ENTRY_RE='^[0-9]{8}-[0-9]{6}-[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'
INCOMING_RE='^\.incoming\.[0-9]+$'

usage() {
  sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

# 认得出的留存子目录名,按名字(= 时刻)从旧到新。
entries() {
  [ -d "$ARCHIVE" ] || return 0
  ls -1 "$ARCHIVE" | /usr/bin/grep -E "$ENTRY_RE" | sort || true
}

prune() {
  case "$KEEP" in ''|*[!0-9]*) echo "!! LYRIMUSE_DSYM_KEEP 要是非负整数:${KEEP}" >&2; return 2 ;; esac
  local all=() name n drop
  while IFS= read -r name; do all+=("$name"); done < <(entries)
  n="${#all[@]}"
  drop=$((n > KEEP ? n - KEEP : 0))
  for ((i = 0; i < drop; i++)); do
    rm -rf "${ARCHIVE:?}/${all[$i]}"
  done
  # 上一次 add 被 SIGKILL 打断留下的临时目录:pid 已经不在才删。
  [ -d "$ARCHIVE" ] || return 0
  while IFS= read -r name; do
    kill -0 "${name##*.}" 2>/dev/null || rm -rf "${ARCHIVE:?}/${name}"
  done < <(ls -1A "$ARCHIVE" | /usr/bin/grep -E "$INCOMING_RE" || true)
}

add() {
  local src="$1" note="${2:-}" uuid tmp dest d existing
  [ -d "$src/lyrimuse.dSYM" ] || { echo "!! $src 下没有 lyrimuse.dSYM" >&2; return 1; }
  uuid="$(dwarfdump --uuid "$src/lyrimuse.dSYM" | awk 'NR == 1 { print $2 }')"
  [[ "$uuid" =~ ^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$ ]] \
    || { echo "!! 读不到 $src/lyrimuse.dSYM 的 UUID" >&2; return 1; }
  mkdir -p "$ARCHIVE"
  existing="$(entries | /usr/bin/grep -E -- "-${uuid}\$" | tail -1 || true)"
  if [ -n "$existing" ]; then
    echo "==> dSYM 已留存过(同一 UUID): $ARCHIVE/$existing"
    prune
    return 0
  fi
  tmp="$ARCHIVE/.incoming.$$"
  rm -rf "$tmp"
  mkdir -p "$tmp"
  for d in "$src"/*.dSYM; do
    ditto --noclone --hfsCompression "$d" "$tmp/$(basename "$d")"
  done
  (cd "$tmp" && dwarfdump --uuid ./*.dSYM | sed 's| \./| |') > "$tmp/uuids.txt"
  {
    echo "archived_at=$(date '+%Y-%m-%d %H:%M:%S %z')"
    [ -z "$note" ] || echo "$note"
  } > "$tmp/info.txt"
  dest="$ARCHIVE/$(date +%Y%m%d-%H%M%S)-${uuid}"
  mv "$tmp" "$dest"
  echo "==> dSYM 留存: $dest ($(du -sh "$dest" | awk '{ print $1 }'))"
  prune
}

find_uuid() {
  local missing=0 want name hit
  for want in "$@"; do
    want="$(printf '%s' "$want" | tr '[:lower:]' '[:upper:]')"
    hit=""
    while IFS= read -r name; do
      [ -f "$ARCHIVE/$name/uuids.txt" ] || continue
      while read -r _ u arch rel; do
        if [ "$u" = "$want" ]; then
          echo "$u ${arch//[()]/} $ARCHIVE/$name/${rel%%.dSYM/*}.dSYM"
          hit=1
        fi
      done < "$ARCHIVE/$name/uuids.txt"
    done < <(entries)
    [ -n "$hit" ] || { echo "$want 没有留存的 dSYM($ARCHIVE)" >&2; missing=1; }
  done
  return "$missing"
}

[ "$#" -ge 1 ] || usage
cmd="$1"
shift
case "$cmd" in
  add) [ "$#" -ge 1 ] || usage; add "$@" ;;
  find) [ "$#" -ge 1 ] || usage; find_uuid "$@" ;;
  prune) [ "$#" -eq 0 ] || usage; prune ;;
  *) usage ;;
esac
