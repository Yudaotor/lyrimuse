// Package testbin 给测试用:把本模块里的一个 main 包编成可执行文件。只有 _test.go 引用它。
//
// 起真实子进程的测试(沙箱、对抗脚本、协议一致性)要测的是产品那份可执行文件本身,不是测试二进制换个入口。
package testbin

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
)

// ModuleRoot 从当前目录往上找到 go.mod 所在的目录。
func ModuleRoot() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "go.mod")); err == nil {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", fmt.Errorf("no go.mod above the working directory")
		}
		dir = parent
	}
}

var toolchainLine = regexp.MustCompile(`(?m)^toolchain (go\S+)$`)

// homeAtStart 是进程启动时的 HOME。引擎主包的 TestMain 会把 HOME 换成临时目录;go 的编译缓存和模块缓存
// 默认都在 HOME 下,换过之后的 go 命令会从空缓存冷编、去网上重新拉依赖。
var homeAtStart = os.Getenv("HOME")

// GoCommand 返回在模块根目录里跑的一条 go 命令,工具链用 go.mod 的 toolchain 行那一版。
func GoCommand(args ...string) (*exec.Cmd, error) {
	root, err := ModuleRoot()
	if err != nil {
		return nil, err
	}
	mod, err := os.ReadFile(filepath.Join(root, "go.mod"))
	if err != nil {
		return nil, err
	}
	m := toolchainLine.FindSubmatch(mod)
	if m == nil {
		return nil, fmt.Errorf("go.mod has no toolchain line")
	}
	cmd := exec.Command("go", args...)
	cmd.Dir = root
	cmd.Env = append(os.Environ(), "GOTOOLCHAIN="+string(m[1]), "HOME="+homeAtStart)
	return cmd, nil
}

// Build 把 pkg(相对模块根目录,比如 "./cmd/plugin-host")编进 dir,返回可执行文件的路径。
// 链接参数跟构建脚本一致(-trimpath、-s -w)。
func Build(dir, pkg string) (string, error) {
	out := filepath.Join(dir, filepath.Base(pkg))
	cmd, err := GoCommand("build", "-trimpath", "-ldflags", "-s -w", "-o", out, pkg)
	if err != nil {
		return "", err
	}
	if output, err := cmd.CombinedOutput(); err != nil {
		return "", fmt.Errorf("go build %s: %v\n%s", pkg, err, output)
	}
	return out, nil
}
