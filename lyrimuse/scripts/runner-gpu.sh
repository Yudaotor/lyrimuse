#!/bin/bash
# check-app-launch.sh 用的两个判断:这台 CI 机器的虚拟显卡会不会让系统自己断言失败,以及启动期间有没有别的 Metal 断言失败。
# 只定义函数,被 source;自测是 runner-gpu_test.sh。
#
# macOS 15 的 Intel 测试机是虚拟机,显卡是 Apple Paravirtual device。系统的 RenderBox 在它上面加载自带的 Metal 归档时认不出显卡架构,
# 断言失败、进程被终止,任何用到 RenderBox 的 SwiftUI App 都起不来,跟包的内容无关;真机上没有见过。见 15 章决策 201。

# metal_archive_quirk <uname -m> <sw_vers -productVersion> <kern.hv_vmm_present> <system_profiler SPDisplaysDataType 的输出>
# 四样都对上才算。
metal_archive_quirk() {
  [ "$1" = x86_64 ] || return 1
  case "$2" in 15|15.*) ;; *) return 1 ;; esac
  [ "$3" = 1 ] || return 1
  # 有一块不是虚拟的显卡、或者一块都没读到(空行)就不算。
  local models
  models="$(printf '%s\n' "$4" | sed -n 's/^ *Chipset Model: *//p')"
  ! printf '%s\n' "$models" | /usr/bin/grep -qv '^Apple Paravirtual'
}

# 从标准输入的 App 输出里挑 Metal 断言失败,认得的那一种(上面说的)除外。有就原样打出来。
# METAL_ERROR_MODE=3 时断言只打到进程自己的标准错误,系统日志里没有,别改成翻系统日志。
unexpected_metal_failures() {
  /usr/bin/grep -E ", line [0-9]+: error '|:[0-9]+: failed assertion" \
    | /usr/bin/grep -vF '+[MTLLoader sliceIDForDevice:legacyDriverVersion:airntDriverVersion:], line ' || true
}
