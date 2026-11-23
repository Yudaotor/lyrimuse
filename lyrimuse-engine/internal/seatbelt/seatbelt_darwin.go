//go:build darwin

// Package seatbelt 给当前进程套 macOS 的 seatbelt 沙箱,并从外面核对别的进程套没套上。
//
// 不开 cgo:用 //go:cgo_import_dynamic 让链接器从 libSystem 动态导入符号,汇编里一条 JMP 的跳板,
// 经 syscall.syscall 在系统栈上按 C 调用约定调(golang.org/x/sys/unix 在 darwin 上同样的做法)。
// 这两个文件只许标 darwin,不许带 cgo 构建标签,也不许 import "C":产物必须保持内部链接。
package seatbelt

import (
	"errors"
	"fmt"
	"runtime"
	"syscall"
	"unsafe"
)

// Profile 是套给 plugin-host 的配置:一条放行都没有,只剩套之前已经打开的文件描述符能用。
// 用配置字符串(flags 为 0),不用内置的命名配置。
const Profile = "(version 1)\n(deny default)\n"

//go:linkname libcCall syscall.syscall
func libcCall(fn, a1, a2, a3 uintptr) (r1, r2 uintptr, err syscall.Errno)

//go:cgo_import_dynamic seatbelt_libc_sandbox_init sandbox_init "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic seatbelt_libc_sandbox_free_error sandbox_free_error "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic seatbelt_libc_sandbox_check sandbox_check "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic seatbelt_libc_proc_pid_rusage proc_pid_rusage "/usr/lib/libSystem.B.dylib"

var (
	sandboxInitAddr      uintptr
	sandboxFreeErrorAddr uintptr
	sandboxCheckAddr     uintptr
	procPidRusageAddr    uintptr
)

func cString(p uintptr) string {
	if p == 0 {
		return ""
	}
	ptr := *(*unsafe.Pointer)(unsafe.Pointer(&p))
	var b []byte
	for i := 0; i < 8192; i++ {
		c := *(*byte)(unsafe.Add(ptr, i))
		if c == 0 {
			break
		}
		b = append(b, c)
	}
	return string(b)
}

// Apply 给当前进程套上 Profile。套上之后收不回、放不宽,子进程也起不了。
// 已经在别的沙箱里的进程再套会失败(EPERM)。
func Apply() error {
	return applyProfile(Profile)
}

func applyProfile(profile string) error {
	p := append([]byte(profile), 0)
	errp := new(uintptr)
	r, _, e := libcCall(sandboxInitAddr, uintptr(unsafe.Pointer(&p[0])), 0, uintptr(unsafe.Pointer(errp)))
	runtime.KeepAlive(p)
	if int32(r) == 0 {
		return nil
	}
	msg := cString(*errp)
	if *errp != 0 {
		libcCall(sandboxFreeErrorAddr, *errp, 0, 0)
	}
	return fmt.Errorf("sandbox_init returned %d (errno %d %v): %s", int32(r), int(e), e, msg)
}

// Check 问内核 pid 这个进程在不在沙箱里(sandbox_check(pid, NULL, 0) 返回 1 是在)。
// 父进程用它核对子进程,不靠子进程自报。sandbox_check 对不存在的 pid 也返回 1,所以先确认进程还在;
// 进程在别人的沙箱里(比如被 sandbox-exec 套了一份什么都放行的配置)同样是 1,它说明不了套的是哪一份配置。
func Check(pid int) bool {
	if err := syscall.Kill(pid, 0); err != nil && err != syscall.EPERM {
		return false
	}
	r, _, _ := libcCall(sandboxCheckAddr, uintptr(pid), 0, 0)
	return int32(r) == 1
}

// Footprint 读 pid 的 phys_footprint(字节):proc_pid_rusage(pid, RUSAGE_INFO_V2) 的 ri_phys_footprint,
// 在结构体偏移 72。Go 把内存还给系统之后 RSS 不降,判进程实际占多少内存看这个数。
func Footprint(pid int) (uint64, error) {
	buf := make([]uint64, 64)
	r, _, e := libcCall(procPidRusageAddr, uintptr(pid), 2, uintptr(unsafe.Pointer(&buf[0])))
	if int32(r) != 0 {
		return 0, errors.New("proc_pid_rusage: " + e.Error())
	}
	return buf[9], nil
}
