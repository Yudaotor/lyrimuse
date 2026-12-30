package spawn

import (
	"os"
	"runtime"
	"syscall"
	"unsafe"
)

//go:cgo_import_dynamic libc_posix_spawn posix_spawn "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic libc_posix_spawnattr_init posix_spawnattr_init "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic libc_posix_spawnattr_setflags posix_spawnattr_setflags "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic libc_posix_spawnattr_destroy posix_spawnattr_destroy "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic libc_posix_spawn_file_actions_init posix_spawn_file_actions_init "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic libc_posix_spawn_file_actions_adddup2 posix_spawn_file_actions_adddup2 "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic libc_posix_spawn_file_actions_destroy posix_spawn_file_actions_destroy "/usr/lib/libSystem.B.dylib"

// 各函数的跳板地址,在 libc_darwin.s 里填。
var (
	posixSpawnAddr     uintptr
	attrInitAddr       uintptr
	attrSetFlagsAddr   uintptr
	attrDestroyAddr    uintptr
	actionsInitAddr    uintptr
	actionsAddDup2Addr uintptr
	actionsDestroyAddr uintptr
)

//go:linkname syscall6 syscall.syscall6
func syscall6(fn, a1, a2, a3, a4, a5, a6 uintptr) (r1, r2 uintptr, err syscall.Errno)

// cloexecDefault 是 POSIX_SPAWN_CLOEXEC_DEFAULT:只有 file actions 里列出的描述符传给子进程。
const cloexecDefault = 0x4000

// posix_spawn 这一族的错误号在返回值里,不在 errno 里。
func call(fn, a1, a2, a3, a4, a5, a6 uintptr) error {
	r, _, _ := syscall6(fn, a1, a2, a3, a4, a5, a6)
	if e := syscall.Errno(int32(r)); e != 0 {
		return e
	}
	return nil
}

// startProcess 起 path,files 依次当它的 0、1、2 号描述符。files 里的描述符号都得大于 2。
func startProcess(path string, args, env []string, files [3]*os.File) (*os.Process, error) {
	pathp, err := syscall.BytePtrFromString(path)
	if err != nil {
		return nil, err
	}
	argv, err := syscall.SlicePtrFromStrings(args)
	if err != nil {
		return nil, err
	}
	envv, err := syscall.SlicePtrFromStrings(env)
	if err != nil {
		return nil, err
	}
	// posix_spawnattr_t 和 posix_spawn_file_actions_t 在 macOS 上都是一个指针。
	state := new(struct {
		attr, actions uintptr
		pid           int32
	})
	attr, actions := uintptr(unsafe.Pointer(&state.attr)), uintptr(unsafe.Pointer(&state.actions))
	defer runtime.KeepAlive(state)
	if err := call(attrInitAddr, attr, 0, 0, 0, 0, 0); err != nil {
		return nil, err
	}
	defer call(attrDestroyAddr, attr, 0, 0, 0, 0, 0)
	if err := call(attrSetFlagsAddr, attr, cloexecDefault, 0, 0, 0, 0); err != nil {
		return nil, err
	}
	if err := call(actionsInitAddr, actions, 0, 0, 0, 0, 0); err != nil {
		return nil, err
	}
	defer call(actionsDestroyAddr, actions, 0, 0, 0, 0, 0)
	for i, f := range files {
		if err := call(actionsAddDup2Addr, actions, f.Fd(), uintptr(i), 0, 0, 0); err != nil {
			return nil, err
		}
	}
	err = call(posixSpawnAddr, uintptr(unsafe.Pointer(&state.pid)), uintptr(unsafe.Pointer(pathp)), actions, attr,
		uintptr(unsafe.Pointer(&argv[0])), uintptr(unsafe.Pointer(&envv[0])))
	runtime.KeepAlive(pathp)
	runtime.KeepAlive(argv)
	runtime.KeepAlive(envv)
	runtime.KeepAlive(files)
	if err != nil {
		return nil, err
	}
	return os.FindProcess(int(state.pid))
}
