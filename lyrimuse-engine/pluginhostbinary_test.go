package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os/exec"
	"strings"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

// 真的 plugin-host(cmd/plugin-host 编出来的那个可执行文件,进程里套着沙箱)对着一致性用例跑。
// 引擎主包不 import 它的代码,只在这里把它编出来当外部进程测。

// ppHostSubjectCases 是用例目录里 subject 为 host 或 both 的用例数。
const ppHostSubjectCases = 155

// ppRealHost 拉起 plugin-host 的方式跟引擎该用的一样:只给三个管道,环境变量除了用例要的握手上限之外是空的。
type ppRealHost struct {
	binary string
}

func (p ppRealHost) Play(ctx context.Context, c *ppCase, role string, conn *ppConn, clock *ppClock) error {
	if role != ppHost {
		return fmt.Errorf("plugin-host 只能演 plugin-host 那一头")
	}
	config, err := json.Marshal(c.Fixture.Config[ppHost])
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, p.binary)
	cmd.Env = []string{"LYRIMUSE_PLUGIN_HOST_CONFIG=" + string(config)}
	cmd.Stdout = conn.out
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	go func() {
		_, _ = io.Copy(stdin, conn.in)
		stdin.Close()
	}()
	waitErr := cmd.Wait()
	conn.closeWrite()
	wantExit := -1
	for _, s := range c.Steps {
		if s.Close && s.From == ppHost && s.ExitCode != nil {
			wantExit = *s.ExitCode
		}
	}
	if got := cmd.ProcessState.ExitCode(); wantExit >= 0 && got != wantExit && ctx.Err() == nil {
		return fmt.Errorf("plugin-host 的退出码是 %d,用例要 %d(%v);stderr: %s", got, wantExit, waitErr, stderr.String())
	}
	return nil
}

func TestPluginHostBinaryPassesProtocolConformance(t *testing.T) {
	binary, err := testbin.Build(t.TempDir(), "./cmd/plugin-host")
	if err != nil {
		t.Fatal(err)
	}
	ran := 0
	t.Run("cases", func(t *testing.T) {
		for _, c := range ppLoadCases(t) {
			if !c.subjectIncludes(ppHost) {
				continue
			}
			ran++
			t.Run(c.ID, func(t *testing.T) {
				t.Parallel()
				engineErr, hostErr, _ := ppRunWithin(30*time.Second, c, ppScripted{}, ppRealHost{binary: binary}, &ppClock{realTime: true})
				if err := ppFirstCause(engineErr, hostErr); err != nil {
					t.Fatal(err)
				}
			})
		}
	})
	// 被测为 plugin-host 的用例数写死在这里:用例目录被改动、筛选条件写坏时,不会悄悄只跑一部分。
	if ran != ppHostSubjectCases {
		t.Fatalf("跑了 %d 个被测为 plugin-host 的用例,应该是 %d 个", ran, ppHostSubjectCases)
	}
}

// 引擎主包不带脚本运行时:它的依赖只来自标准库、本模块和 zstd 解压库(见 spotifytranscript.go),没有 goja 和 goja 带进来的模块,也没有 plugin-host
// 自己的包。插件脚本只在 plugin-host 进程里执行;不用插件的人,引擎里一行解释器的代码都没有。本模块里引擎只许用
// internal/seatbelt(从外面问子进程在不在沙箱里、占多少内存)和 internal/spawn(起子进程)两个包,它们自己只依赖标准库。
func TestEngineDoesNotLinkTheScriptRuntime(t *testing.T) {
	const self = "github.com/Yudaotor/lyrimuse/lyrimuse-engine"
	const seatbeltPkg = self + "/internal/seatbelt"
	const spawnPkg = self + "/internal/spawn"
	const zstdModule = "github.com/klauspost/compress"
	for _, tags := range []string{"", "devtools"} {
		cmd, err := testbin.GoCommand("list", "-deps", "-tags", tags, "-f", "{{.ImportPath}} {{if .Module}}{{.Module.Path}}{{else}}std{{end}}", ".")
		if err != nil {
			t.Fatal(err)
		}
		output, err := cmd.Output()
		if err != nil {
			t.Fatalf("go list -deps -tags %q: %v", tags, err)
		}
		lines := strings.Split(strings.TrimSpace(string(output)), "\n")
		if len(lines) < 50 {
			t.Fatalf("go list 只列出 %d 个包", len(lines))
		}
		seatbeltLinked := false
		for _, line := range lines {
			pkg, module, _ := strings.Cut(line, " ")
			if module != "std" && module != self && module != zstdModule {
				t.Errorf("引擎主包(tags=%q)依赖了第三方模块 %s 的 %s", tags, module, pkg)
			}
			if pkg != self && pkg != seatbeltPkg && pkg != spawnPkg && module == self {
				t.Errorf("引擎主包(tags=%q)依赖了 %s:本模块里别的包(plugin-host 那一侧、测试辅助)不许进引擎", tags, pkg)
			}
			seatbeltLinked = seatbeltLinked || pkg == seatbeltPkg
		}
		if !seatbeltLinked {
			t.Errorf("引擎主包(tags=%q)没有依赖 %s:沙箱复核和内存硬杀线靠它", tags, seatbeltPkg)
		}
	}
}
