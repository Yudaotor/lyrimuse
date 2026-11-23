// Package pluginhost 是歌词源插件的宿主:一个进程装一个插件,套上 seatbelt 沙箱之后用 goja 跑插件脚本,
// 在 stdin / stdout 上跟引擎说歌词源插件协议。它不读写文件、不连网络,脚本要的一切都经协议向引擎要。
// 见 09 章决策 404。
package pluginhost

import (
	"fmt"
	"io"
	"os"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/seatbelt"
)

// version 由构建脚本用 -ldflags -X 注入,只出现在握手的 hostInfo.version 里。
var version = "dev"

// bootEnv 是启动时碰到的进程外的东西。Main 给的是真的那一份,没有别的入口能换掉它。
type bootEnv struct {
	applySandbox func() error
	// sandboxLeaks 在套上沙箱之后试一件沙箱该拒的事,做成了返回 true。
	sandboxLeaks func() bool
	getenv       func(string) string
	stdin        io.Reader
	stdout       io.Writer
	stderr       io.Writer
	exit         func(int)
}

// Main 是 plugin-host 进程的全部。
func Main() {
	os.Exit(boot(bootEnv{
		applySandbox: seatbelt.Apply,
		sandboxLeaks: canOpenPasswd,
		getenv:       os.Getenv,
		stdin:        os.Stdin,
		stdout:       os.Stdout,
		stderr:       os.Stderr,
		exit:         os.Exit,
	}))
}

func canOpenPasswd() bool {
	f, err := os.Open("/etc/passwd")
	if err != nil {
		return false
	}
	f.Close()
	return true
}

// boot 的顺序不许调换:预读时区 → 套沙箱 → 自检 → 之后才读环境变量、读 stdin、建 runtime。
// 沙箱没套上或者自检没过就退出,不读 stdin:插件脚本只能从 stdin 进来,所以它不可能先于沙箱执行。
func boot(env bootEnv) int {
	// 套上沙箱之后读不到 /etc/localtime,时区要先读进来,否则脚本里的本地时间静默变成 UTC。
	time.Now().Zone()
	if err := env.applySandbox(); err != nil {
		fmt.Fprintln(env.stderr, hostName+": the sandbox could not be applied, refusing to run:", err)
		return exitSandboxNotApplied
	}
	if env.sandboxLeaks() {
		fmt.Fprintln(env.stderr, hostName+": the sandbox is not in effect (a file could still be opened), refusing to run")
		return exitSandboxLeaks
	}
	applyProcessLimits(productionLimits)
	return newServer(serverOptions{
		in: env.stdin, out: env.stdout, stderr: env.stderr,
		limits:  productionLimits,
		config:  parseHostConfig(env.getenv("LYRIMUSE_PLUGIN_HOST_CONFIG")),
		sandbox: "seatbelt",
		version: version,
		exit:    env.exit,
	}).serve()
}
