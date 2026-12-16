#!/bin/bash
# 编本机翻译 helper(lyrics-translate-bergamot)的一个架构切片。
#
#   build-helper.sh <arm64|x86_64> <输出文件>      命中缓存直接拷,没命中就拉源码编一遍再存进缓存
#   build-helper.sh --cached <arch> <输出文件>     只认缓存,没有就退出码 3
#   build-helper.sh --key                          打印缓存键(CI 的缓存也用它)
#
# 上游源码不进仓库:按下面钉死的 commit 现拉(git 按内容寻址,拉到的就是那一份),pcre2 和 cmake / ninja 按 sha256 核。
# 对上游的改动全在 patches/(MPL-2.0 要求公开改过的文件)。键由本目录全部输入算出,改任何一个文件都会重编。
#
#   LYRIMUSE_BERGAMOT_CACHE  成品缓存目录,默认 ~/Library/Caches/lyrimuse-bergamot
#   LYRIMUSE_BERGAMOT_WORK   编译中间目录的父目录(约 1.5 GB,编完即删),默认同上
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TRANSLATIONS_COMMIT=69c16b73f5e907466799d79e14b8df2241479c41
SSPLIT_COMMIT=a311f9865ade34db1e8e080e6cc146f55dafb067
INTGEMM_COMMIT=f7401513da71758dacce52fed1c7855549abee59
RUY_COMMIT=2d950b3bfa7ebfbe7a97ecb44b1cc4da5ac1d6f0
SENTENCEPIECE_COMMIT=ae41b7740d7006596bb9257e83340b2620db9d00
SIMD_UTILS_COMMIT=d0793d86aea9036a5bc77b9ca7791dff024168ca
ZSTD_COMMIT=f8745da6ff1ad1e7bab384bd1f9d742439278e99
PCRE2_VERSION=10.39
PCRE2_SHA256=0781bd2536ef5279b1943471fdcdbd9961a2845e1d2c9ad849b9bd98ba1a9bd4
MIN_MACOS=14.0
PRODUCT=lyrics-translate-bergamot

cache_key() {
    (cd "$HERE" && cat build-helper.sh app.cmake "$PRODUCT.mm" requirements.txt patches/*.patch) | shasum -a 256 | cut -c1-16
}

CACHED_ONLY=0
case "${1:-}" in
    --key) cache_key; exit 0 ;;
    --cached) CACHED_ONLY=1; shift ;;
esac
ARCH="${1:-}"; OUT="${2:-}"
if [[ "$ARCH" != arm64 && "$ARCH" != x86_64 ]] || [[ -z "$OUT" ]]; then
    echo "用法: build-helper.sh [--cached] <arm64|x86_64> <输出文件>" >&2
    exit 64
fi

CACHE="${LYRIMUSE_BERGAMOT_CACHE:-$HOME/Library/Caches/lyrimuse-bergamot}"
PREBUILT="$CACHE/$(cache_key)-$ARCH/$PRODUCT"
if [[ -x "$PREBUILT" ]]; then
    cp "$PREBUILT" "$OUT"
    exit 0
fi
if [[ "$CACHED_ONLY" == 1 ]]; then exit 3; fi

mkdir -p "$CACHE" "${LYRIMUSE_BERGAMOT_WORK:-$CACHE}"
WORK="$(mktemp -d "${LYRIMUSE_BERGAMOT_WORK:-$CACHE}/work.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# fetch <仓库> <commit> <目录> [稀疏检出的子目录]
fetch() {
    git init -q "$3"
    git -C "$3" remote add origin "$1"
    if [[ -n "${4:-}" ]]; then
        git -C "$3" sparse-checkout set "$4"
        git -C "$3" fetch -q --depth 1 --filter=blob:none origin "$2"
    else
        git -C "$3" fetch -q --depth 1 origin "$2"
    fi
    git -C "$3" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

echo "拉上游源码"
fetch https://github.com/mozilla/translations "$TRANSLATIONS_COMMIT" "$WORK/src" inference
# marian 的 CMakeLists 配置时自己跑一遍 git submodule update --init --recursive,会把训练用的几 GB 子模块也拉下来。
# 用到的几个下面单独拉,这里让它一个都不认。
git -C "$WORK/src" config submodule.active none
SRC="$WORK/src/inference"
DEPS="$SRC/marian-fork/src/3rd_party"
fetch https://github.com/browsermt/ssplit-cpp "$SSPLIT_COMMIT" "$SRC/3rd_party/ssplit-cpp"
fetch https://github.com/browsermt/sentencepiece "$SENTENCEPIECE_COMMIT" "$DEPS/sentencepiece"
if [[ "$ARCH" == arm64 ]]; then
    fetch https://github.com/google/ruy "$RUY_COMMIT" "$DEPS/ruy"
    git -C "$DEPS/ruy" submodule update -q --init --depth 1 third_party/cpuinfo
    fetch https://github.com/browsermt/simd_utils "$SIMD_UTILS_COMMIT" "$DEPS/simd_utils"
else
    fetch https://github.com/kpu/intgemm "$INTGEMM_COMMIT" "$DEPS/intgemm"
fi
fetch https://github.com/facebook/zstd "$ZSTD_COMMIT" "$WORK/zstd" lib

PCRE2="pcre2-$PCRE2_VERSION"
curl -fsSL --retry 3 -o "$WORK/$PCRE2.tar.gz" "https://github.com/PCRE2Project/pcre2/releases/download/$PCRE2/$PCRE2.tar.gz"
echo "$PCRE2_SHA256  $WORK/$PCRE2.tar.gz" | shasum -a 256 -c - >/dev/null
# ssplit 在这个位置找到展开好的 pcre2 就不自己下载。
mkdir -p "$SRC/3rd_party/ssplit-cpp/src/3rd-party"
tar -xzf "$WORK/$PCRE2.tar.gz" -C "$SRC/3rd_party/ssplit-cpp/src/3rd-party"

for p in "$HERE"/patches/*.patch; do
    patch -s -p2 -d "$SRC" <"$p"
done
cp "$HERE/app.cmake" "$SRC/src/app/CMakeLists.txt"
cp "$HERE/$PRODUCT.mm" "$SRC/src/app/"

echo "装 cmake / ninja"
/usr/bin/python3 -m venv "$WORK/venv"
"$WORK/venv/bin/pip" install -q --disable-pip-version-check --only-binary :all: --require-hashes -r "$HERE/requirements.txt"

export PATH="$WORK/venv/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS"
# 上游几个依赖声明的 cmake 最低版本早于 cmake 4 还支持的;pcre2 是独立的子构建,只认环境变量。
export CMAKE_POLICY_VERSION_MINIMUM=3.5
FLAGS=(
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN_MACOS" -DGIT_SUBMODULE=OFF
    -DUSE_DOXYGEN=OFF -DUSE_MKL=OFF -DUSE_STATIC_LIBS=ON -DSSPLIT_USE_INTERNAL_PCRE2=ON
    -DCOMPILE_TESTS=OFF -DCOMPILE_UNIT_TESTS=OFF -DCOMPILE_LIBRARY_ONLY=ON
    "-DCMAKE_CXX_FLAGS=-Wno-vla-cxx-extension" "-DZSTD_SOURCE=$WORK/zstd"
)
if [[ "$ARCH" == arm64 ]]; then
    if [[ "$(uname -m)" == arm64 ]]; then
        # 别在这里传 CMAKE_OSX_ARCHITECTURES:marian 据它判架构时把 arm64 认成 x86。
        FLAGS+=(-DBUILD_ARCH=armv8.4-a)
    else
        echo "arm64 切片只能在 Apple 芯片的机器上编" >&2
        exit 1
    fi
else
    # x86-64-v3 = AVX2,能装 macOS 14 的 Intel Mac 都有。
    export CMAKE_OSX_ARCHITECTURES=x86_64
    FLAGS+=(-DCMAKE_OSX_ARCHITECTURES=x86_64 -DBUILD_ARCH=x86-64-v3)
fi

echo "编译 $ARCH"
cmake -S "$SRC" -B "$WORK/build" -G Ninja "${FLAGS[@]}" >"$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log" >&2; exit 1; }
cmake --build "$WORK/build" --target "$PRODUCT" >"$WORK/build.log" 2>&1 || { /usr/bin/grep -A20 -m3 "error:\|FAILED" "$WORK/build.log" >&2; tail -20 "$WORK/build.log" >&2; exit 1; }

BUILT="$(find "$WORK/build" -type f -name "$PRODUCT" -perm +111 | head -1)"
strip -x "$BUILT"
if otool -L "$BUILT" | tail -n +2 | /usr/bin/grep -v '^[[:space:]]*\(/usr/lib/\|/System/Library/\)'; then
    echo "helper 链到了系统以外的库(上面那几行)" >&2
    exit 1
fi
mkdir -p "$(dirname "$PREBUILT")"
cp "$BUILT" "$PREBUILT.$$"
mv "$PREBUILT.$$" "$PREBUILT"
cp "$PREBUILT" "$OUT"
