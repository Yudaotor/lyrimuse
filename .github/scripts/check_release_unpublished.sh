#!/bin/bash
# 发版 job 只许在这个 tag 的 GitHub Release 还没公开时跑:没有 Release,或只有上一次没跑完留下的草稿。
# 已公开的版本重跑,每个包都会重新构建出不同的字节,把公开的附件原地删掉重传,
# R2 上带一年 immutable 缓存的增量包和符号包也会被改写。见 docs/features 15 章决策 172。
#
# 用法: check_release_unpublished.sh <tag>   (GH_TOKEN、GH_REPO 由调用方给)
# 退出码: 0 = 没有 Release 或是草稿;1 = 已公开,或查不清(查不清按已公开处理)。
set -uo pipefail
TAG="$1"
ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT

if IS_DRAFT="$(gh release view "$TAG" --json isDraft --jq .isDraft 2>"$ERR")"; then
  if [ "$IS_DRAFT" = "true" ]; then
    echo "$TAG: an unpublished draft release exists (left by an earlier attempt); this run updates it"
    exit 0
  fi
  echo "::error title=${TAG} is already published::Re-running a published release rebuilds every asset with different bytes and replaces the public ones in place, and rewrites the R2 files that are cached as immutable. Do not rerun it: backfill what is missing (docs/releasing.md, 'R2 mirror') or ship a new tag." >&2
  exit 1
fi
if /usr/bin/grep -qx "release not found" "$ERR"; then
  echo "$TAG: no release yet"
  exit 0
fi
echo "::error::cannot tell whether release $TAG is published: $(cat "$ERR")" >&2
exit 1
