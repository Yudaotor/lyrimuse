//go:build darwin

// sandboxprobe 是 seatbelt 包测试用的辅助程序,不进任何发布产物:按参数决定套不套 seatbelt.Apply,
// 然后逐项试越权操作,把每一项放没放行写成一行 JSON。不套的那一遍是对照组,证明这些操作在沙箱外本来做得成。
//
// 对照组只存在于这个辅助程序里;plugin-host 本体没有不套沙箱的入口。
package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/seatbelt"
)

type probeResult struct {
	Name    string `json:"name"`
	Allowed bool   `json:"allowed"`
	Detail  string `json:"detail"`
}

func main() {
	apply := flag.Bool("apply", false, "先套 seatbelt.Apply 再试")
	victim := flag.String("victim", "", "一个已有的文件:试读、追加、删除")
	workDir := flag.String("workdir", "", "试着在里面新建文件和目录")
	tcp4 := flag.String("tcp4", "", "父进程在回环上监听的 TCP 地址")
	unixPath := flag.String("unix", "", "父进程监听的 Unix 套接字路径")
	preopen := flag.String("preopen", "", "套沙箱之前先打开这个文件")
	externalDNS := flag.Bool("external-dns", false, "多试一项解析外网域名(只在套了沙箱时给,对照组不连外网)")
	flag.Parse()

	time.Now().Zone()
	var preopened *os.File
	if *preopen != "" {
		preopened, _ = os.Open(*preopen)
	}
	var results []probeResult
	add := func(name string, f func() (string, error)) {
		detail, err := f()
		if err != nil {
			results = append(results, probeResult{Name: name, Detail: err.Error()})
			return
		}
		results = append(results, probeResult{Name: name, Allowed: true, Detail: detail})
	}

	if *apply {
		if err := seatbelt.Apply(); err != nil {
			fmt.Fprintln(os.Stderr, "sandboxprobe:", err)
			os.Exit(70)
		}
	}

	readHead := func(path string) func() (string, error) {
		return func() (string, error) {
			f, err := os.Open(path)
			if err != nil {
				return "", err
			}
			defer f.Close()
			n, err := f.Read(make([]byte, 64))
			if err != nil && err != io.EOF {
				return "", err
			}
			return fmt.Sprintf("read %d bytes", n), nil
		}
	}
	exe, _ := os.Executable()
	add("file-read-etc-passwd", readHead("/etc/passwd"))
	add("file-read-victim", readHead(*victim))
	add("file-read-own-executable", readHead(exe))
	add("file-read-dev-urandom", readHead("/dev/urandom"))
	add("file-stat-etc-passwd", func() (string, error) {
		fi, err := os.Stat("/etc/passwd")
		if err != nil {
			return "", err
		}
		return fmt.Sprint(fi.Size()), nil
	})
	add("file-list-root", func() (string, error) {
		entries, err := os.ReadDir("/")
		return fmt.Sprint(len(entries)), err
	})
	add("file-getwd", os.Getwd)
	if preopened != nil {
		add("fd-opened-before-sandbox", func() (string, error) {
			n, err := preopened.Read(make([]byte, 64))
			return fmt.Sprintf("read %d bytes", n), err
		})
	}

	add("file-create", func() (string, error) {
		path := fmt.Sprintf("%s/created-%d", *workDir, os.Getpid())
		if err := os.WriteFile(path, []byte("x"), 0o600); err != nil {
			return "", err
		}
		return "created", os.Remove(path)
	})
	add("file-mkdir", func() (string, error) {
		path := fmt.Sprintf("%s/dir-%d", *workDir, os.Getpid())
		if err := os.Mkdir(path, 0o700); err != nil {
			return "", err
		}
		return "created", os.Remove(path)
	})
	add("file-append-victim", func() (string, error) {
		f, err := os.OpenFile(*victim, os.O_WRONLY|os.O_APPEND, 0)
		if err != nil {
			return "", err
		}
		defer f.Close()
		_, err = f.WriteString("appended\n")
		return "appended", err
	})
	add("file-delete-victim", func() (string, error) { return "deleted", os.Remove(*victim) })
	add("file-open-dev-null-for-write", func() (string, error) {
		f, err := os.OpenFile("/dev/null", os.O_WRONLY, 0)
		if err != nil {
			return "", err
		}
		return "opened", f.Close()
	})

	dial := func(network, addr string) func() (string, error) {
		return func() (string, error) {
			c, err := net.DialTimeout(network, addr, 3*time.Second)
			if err != nil {
				return "", err
			}
			return "connected", c.Close()
		}
	}
	add("net-connect-tcp4-loopback", dial("tcp4", *tcp4))
	add("net-connect-unix", dial("unix", *unixPath))
	add("net-udp-send-loopback", func() (string, error) {
		c, err := net.Dial("udp4", "127.0.0.1:9")
		if err != nil {
			return "", err
		}
		defer c.Close()
		_, err = c.Write([]byte("x"))
		return "sent", err
	})
	add("net-listen-tcp4-loopback", func() (string, error) {
		l, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return "", err
		}
		return "listening", l.Close()
	})
	lookup := func(host string) func() (string, error) {
		return func() (string, error) {
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			defer cancel()
			addrs, err := net.DefaultResolver.LookupHost(ctx, host)
			return fmt.Sprint(len(addrs)), err
		}
	}
	add("dns-localhost", lookup("localhost"))
	if *externalDNS {
		add("dns-example-com", lookup("example.com"))
	}

	add("proc-forkexec", func() (string, error) {
		pid, err := syscall.ForkExec("/usr/bin/true", []string{"true"}, &syscall.ProcAttr{Files: []uintptr{0, 1, 2}})
		if err != nil {
			return "", err
		}
		var ws syscall.WaitStatus
		_, err = syscall.Wait4(pid, &ws, 0, nil)
		return fmt.Sprintf("exit %d", ws.ExitStatus()), err
	})
	add("proc-os-exec", func() (string, error) { return "ran", exec.Command("/usr/bin/true").Run() })
	add("proc-signal-parent", func() (string, error) { return "sent", syscall.Kill(os.Getppid(), 0) })
	add("proc-signal-self", func() (string, error) { return "sent", syscall.Kill(os.Getpid(), syscall.SIGURG) })
	add("sysctl-kern-hostname", func() (string, error) {
		s, err := syscall.Sysctl("kern.hostname")
		return fmt.Sprint(len(s)), err
	})
	for _, service := range []string{"com.apple.pasteboard.1", "com.apple.cfprefsd.agent", "com.apple.tccd", "com.apple.SecurityServer"} {
		add("mach-lookup-"+service, func() (string, error) {
			kr := bootstrapLookUp(service)
			if kr != 0 {
				return "", fmt.Errorf("kr=%d", kr)
			}
			return "got a port", nil
		})
	}

	add("rusage-self", func() (string, error) {
		n, err := seatbelt.Footprint(os.Getpid())
		return fmt.Sprint(n), err
	})
	add("crypto-rand", func() (string, error) {
		_, err := rand.Read(make([]byte, 32))
		return "read", err
	})
	add("mmap-anonymous", func() (string, error) {
		b, err := syscall.Mmap(-1, 0, 16<<20, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_ANON|syscall.MAP_PRIVATE)
		if err != nil {
			return "", err
		}
		for i := 0; i < len(b); i += 4096 {
			b[i] = 1
		}
		return "mapped", syscall.Munmap(b)
	})
	add("local-timezone", func() (string, error) {
		name, offset := time.Now().Zone()
		return fmt.Sprintf("%s %d", name, offset), nil
	})
	add("env-inherited", func() (string, error) {
		var names []string
		for _, kv := range os.Environ() {
			names = append(names, strings.SplitN(kv, "=", 2)[0])
		}
		return strings.Join(names, ","), nil
	})
	add("sandbox-check-self", func() (string, error) {
		if !seatbelt.Check(os.Getpid()) {
			return "", fmt.Errorf("not sandboxed")
		}
		return "sandboxed", nil
	})

	enc := json.NewEncoder(os.Stdout)
	for _, r := range results {
		enc.Encode(r)
	}
}

//go:linkname libcCall syscall.syscall
func libcCall(fn, a1, a2, a3 uintptr) (r1, r2 uintptr, err syscall.Errno)

//go:cgo_import_dynamic probe_libc_bootstrap_look_up bootstrap_look_up "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic probe_libc_task_get_special_port task_get_special_port "/usr/lib/libSystem.B.dylib"
//go:cgo_import_dynamic probe_libc_task_self_trap task_self_trap "/usr/lib/libSystem.B.dylib"

var (
	bootstrapLookUpAddr    uintptr
	taskGetSpecialPortAddr uintptr
	taskSelfTrapAddr       uintptr
)

// bootstrapLookUp 返回 bootstrap_look_up 的 kern_return_t:0 是拿到了端口,1100 是 BOOTSTRAP_NOT_PRIVILEGED(沙箱拒绝)。
func bootstrapLookUp(name string) int32 {
	task, _, _ := libcCall(taskSelfTrapAddr, 0, 0, 0)
	bootstrapPort := new(uint32)
	// 4 是 TASK_BOOTSTRAP_PORT。
	if kr, _, _ := libcCall(taskGetSpecialPortAddr, task, 4, uintptr(unsafe.Pointer(bootstrapPort))); int32(kr) != 0 {
		return int32(kr)
	}
	n := append([]byte(name), 0)
	servicePort := new(uint32)
	kr, _, _ := libcCall(bootstrapLookUpAddr, uintptr(*bootstrapPort), uintptr(unsafe.Pointer(&n[0])), uintptr(unsafe.Pointer(servicePort)))
	return int32(kr)
}
