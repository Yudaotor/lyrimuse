#!/bin/bash
# 包里的 plugin-host 起不起得来:拿包里那份引擎对一个不联网的示例脚本跑一次 plugin-validate。
#
#     lyrimuse/scripts/check-plugin-host.sh <Lyrimuse.app>
#
# plugin-validate 会找引擎旁边的 lyrimuse-plugin-host、拉起它、握手、复核它确实在沙箱里、把脚本加载一遍(只加载、
# 不调用、不发请求)。签名之后才跑:签名方式不对(比如给它带了 App Sandbox 的 entitlement)时它起不来或套不上自己的
# 沙箱,这里就过不去。lyrimuse/build.sh 装配完调一次、只警告;lyrimuse/package.sh 打包前对每个变体调一次、不过就不打包。
# 见 15 章决策 134。
#
# 包里不含本机架构时(Apple 芯片机上的 Intel 包)经 Rosetta 照样跑。
#
# 退出码:0 通过;1 没过(原因打在 stderr);3 这台机器跑不了包里的架构(不含本机架构、又没有 Rosetta),没验。
set -euo pipefail

app="${1:?用法: check-plugin-host.sh <Lyrimuse.app>}"
engine="$app/Contents/Resources/lyrimuse-engine"
host="$app/Contents/Resources/lyrimuse-plugin-host"

for bin in "$engine" "$host"; do
  if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then
    echo "!! ${bin#"$app"/} 不在包里或不可执行" >&2
    exit 1
  fi
done
# 跑不了这种架构时 shell 报 126(Bad CPU type in executable);别的失败留给下面真跑那一次报。
runnable=0
"$engine" version >/dev/null 2>&1 || runnable=$?
if [ "$runnable" = 126 ]; then
  echo "    这台机器($(uname -m))跑不了包里的架构($(lipo -archs "$engine" 2>/dev/null)),plugin-host 握手没验" >&2
  exit 3
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/data" "$work/cache"
# 示例脚本:清单里的主机是保留给文档用的域名,加载时不会有请求发出去。lyrimuse-engine 的单测
# TestPackagingCheckPluginPassesTheManifestRules 拿同一段文本过清单校验,接口版本换了它先红。
cat > "$work/check.js" <<'PLUGIN'
/* @lyrimuse-plugin
{"id":"com.example.packaging-check","name":"Packaging check","version":"1.0.0","apiVersion":"0.1","hosts":["https://lyrics.example.com"],"provides":["line"]}
*/
module.exports = { lyrics: { async search(query, ctx) { return []; } } };
PLUGIN

status=0
LYRIMUSE_CONFIG_DIR="$work/data" LYRIMUSE_CACHE_DIR="$work/cache" LYRIMUSE_LOG_FILE="$work/engine.log" \
  "$engine" plugin-validate "$work/check.js" > "$work/out.json" 2> "$work/err.txt" || status=$?
if [ "$status" = 0 ] && grep -q '"performed": true' "$work/out.json"; then
  echo "    plugin-host 握手、沙箱复核、加载脚本通过"
  exit 0
fi
echo "!! 包里的 plugin-host 没跑起来(plugin-validate 退出码 $status):" >&2
sed 's/^/     /' "$work/out.json" >&2
tail -20 "$work/err.txt" | sed 's/^/     /' >&2
exit 1
