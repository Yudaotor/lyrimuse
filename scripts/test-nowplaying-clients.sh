#!/bin/sh
# 两个原生小程序的测试:nowplaying-clients 的归一化和同 client 查询,player-reader 的各家读数(替身播放器)。
# 不操作真实播放器、不依赖私有接口权限。
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lyrimuse-nowplaying-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
clang -fobjc-arc -O2 -Wl,-export_dynamic -framework Foundation \
    "$root/lyrimuse/native/nowplaying-clients/nowplaying-clients-test.m" \
    -o "$tmp/nowplaying-clients-test"
"$tmp/nowplaying-clients-test"
clang -g -fsanitize=address,undefined -Wno-multichar -Wno-four-char-constants -framework CoreServices \
    "$root/lyrimuse/native/player-reader/player-reader-test.c" \
    -o "$tmp/player-reader-test"
"$tmp/player-reader-test"
