#!/bin/bash
# 发版 job 只许在这个 tag 的 GitHub Release 还没公开时跑:没有 Release,或只有上一次没跑完留下的草稿。
# 已公开的版本重跑,每个包都会重新构建出不同的字节,把公开的附件原地删掉重传,
# R2 上带一年 immutable 缓存的增量包和符号包也会被改写。见 docs/features 15 章决策 172。
#
# 用法: check_release_unpublished.sh <tag>   (GH_TOKEN、GH_REPO 由调用方给)
# 退出码: 0 = 没有 Release 或是草稿;1 = 已公开,或重试完仍查不清(查不清按已公开处理)。
# gh 报的不是 release not found(网络抖动、5xx)时按 CHECK_UNPUBLISHED_RETRY_DELAYS 的秒数退避重试,
# 构建之后那次查不清就白跑了整个构建(15 章决策 174)。
set -uo pipefail
TAG="$1"
ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT
read -r -a DELAYS <<< "${CHECK_UNPUBLISHED_RETRY_DELAYS:-10 30 60}"

attempt=0
while :; do
  if IS_DRAFT="$(gh release view "$TAG" --json isDraft --jq .isDraft 2>"$ERR")"; then
    if [ "$IS_DRAFT" = "true" ]; then
      echo "$TAG: an unpublished draft release exists (left by an earlier attempt); this run updates it"
      exit 0
    fi
    if [ "$IS_DRAFT" = "false" ]; then
      echo "::error title=${TAG} is already published::Re-running a published release rebuilds every asset with different bytes and replaces the public ones in place, and rewrites the R2 files that are cached as immutable. Do not rerun it: backfill what is missing (docs/releasing.md, 'R2 mirror') or ship a new tag." >&2
      exit 1
    fi
    echo "gh returned isDraft='${IS_DRAFT}'" > "$ERR"
  elif /usr/bin/grep -qx "release not found" "$ERR"; then
    echo "$TAG: no release yet"
    exit 0
  fi
  if [ "$attempt" -ge "${#DELAYS[@]}" ]; then
    break
  fi
  echo "cannot tell whether release $TAG is published yet ($(tr '\n' ' ' < "$ERR")); retrying in ${DELAYS[$attempt]}s" >&2
  sleep "${DELAYS[$attempt]}"
  attempt=$((attempt + 1))
done
echo "::error::cannot tell whether release $TAG is published after $((attempt + 1)) tries: $(cat "$ERR")" >&2
exit 1
