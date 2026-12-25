#!/bin/bash
# runner-gpu.sh 自测:样本取自 GitHub 的 macos-15-intel 机器,逐个改掉一个条件,看它还认不认。不连网,一秒内跑完。
# 每项打 ok / FAIL,最后一行 all ok 或 N failure(s),退出码对应。
#   bash lyrimuse/scripts/runner-gpu_test.sh
set -u
. "$(cd "$(dirname "$0")" && pwd)/runner-gpu.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$3] got [$2]"; fails=$((fails + 1)); fi; }
quirk() { if metal_archive_quirk "$@"; then echo yes; else echo no; fi; }

virtual='Graphics/Displays:

    Display:

      Chipset Model: Apple Paravirtualized Graphics Device
      Type: GPU
      VRAM (Total): 64 MB
      Vendor: Apple (0x106b)'
real='      Chipset Model: Intel Iris Plus Graphics 655
      Type: GPU'
check "macos-15-intel 测试机:认" "$(quirk x86_64 15.8.3 1 "$virtual")" yes
check "arm64:不认" "$(quirk arm64 15.8.3 1 "$virtual")" no
check "macOS 26:不认" "$(quirk x86_64 26.7.3 1 "$virtual")" no
check "macOS 14:不认" "$(quirk x86_64 14.8 1 "$virtual")" no
check "不是虚拟机:不认" "$(quirk x86_64 15.8.3 0 "$virtual")" no
check "真显卡:不认" "$(quirk x86_64 15.8.3 1 "$real")" no
check "虚拟显卡之外还有真显卡:不认" "$(quirk x86_64 15.8.3 1 "$virtual
$real")" no
check "读不到显卡:不认" "$(quirk x86_64 15.8.3 1 "")" no

known="2026-12-25 01:27:47.430 E  lyrimuse[1420:1bdd] (Metal) +[MTLLoader sliceIDForDevice:legacyDriverVersion:airntDriverVersion:], line 685: error '<private>'"
other="2026-12-25 01:27:47.430 E  lyrimuse[1420:1bdd] (Metal) -[MTLTextureDescriptorInternal validateWithDevice:], line 1405: error '<private>'"
noise='2026-12-25 01:27:28.227 E  lyrimuse[1349:1b56] [com.apple.AppKit:WarnOnce] not legal to call -layoutSubtreeIfNeeded, line 3: error
2026-12-25 01:27:28.300 E  lyrimuse[1349:1b56] (Metal) fopen failed for data file: errno = 2 (No such file or directory)'
check "只有认得的那一种:放过" "$(printf '%s\n%s\n' "$known" "$noise" | unexpected_metal_failures)" ""
check "别的 Metal 断言:拦" "$(printf '%s\n%s\n' "$known" "$other" | unexpected_metal_failures)" "$other"
check "日志是空的:没有" "$(printf '' | unexpected_metal_failures)" ""

if [ "$fails" = 0 ]; then echo "all ok"; else echo "$fails failure(s)"; exit 1; fi
