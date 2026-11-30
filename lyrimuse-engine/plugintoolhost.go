package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strconv"
	"sync"
	"time"
)

// 一次性的插件工具(plugin-validate、plugin-test)怎么拉 plugin-host:跟常驻引擎同一套——只认引擎旁边的可执行文件、
// 空环境加三根管道、握手之后复核沙箱、同一个协议客户端——只是不经总管,用完就收。见 09 章决策 412。

// 这两个子命令的退出码。
const (
	// pluginToolExitOK:plugin-validate 是插件通过了;plugin-test 是这一遍问完了(问没问到歌词看输出里的 outcome)。
	pluginToolExitOK = 0
	// pluginToolExitRejected:插件自己的问题(清单不合规、把关没过、脚本加载不了)。
	pluginToolExitRejected = 1
	// pluginToolExitToolError:工具这一头出了错(用法不对、文件读不了、找不到 plugin-host、沙箱没套上、进程起不来)。
	pluginToolExitToolError = 2
)

// 输出里一条错误或警告出在哪一步(pluginToolIssue.Stage)。
const (
	pluginToolStageUsage    = "usage"    // 命令行写得不对
	pluginToolStageFile     = "file"     // 给的文件读不了
	pluginToolStageInstall  = "install"  // 已装的插件没过加载时的把关
	pluginToolStageManifest = "manifest" // 清单
	pluginToolStageHost     = "host"     // plugin-host 进程
	pluginToolStageLoad     = "load"     // 在 plugin-host 里加载脚本
	pluginToolStageBatch    = "batch"    // plugin-test --batch 给的那份曲目文件
)

// plugin-host 这一头出错时,错误代码里不是进程死因(pluginHostEnd*)的那一个。
const pluginToolCodeHostUnavailable = "host_unavailable" // 引擎旁边没有可用的 plugin-host 可执行文件

// pluginToolEndWait:握手或加载没成之后,等 plugin-host 自己退出多久再读它的死因。
const pluginToolEndWait = 3 * time.Second

// pluginToolIssue 是输出里的一条错误或警告。Code 是稳定的代码:清单的规则代码(pluginManifestRule* / pluginManifestWarn*)、
// 把关的原因代码(pluginNotLoaded*)、加载的错误码(SYNTAX_ERROR 这类,没有码时是 load_failed)、进程的死因(pluginHostEnd*)。
type pluginToolIssue struct {
	Stage string `json:"stage"`
	Code  string `json:"code"`
	// Field:清单里的哪个字段。
	Field string `json:"field,omitempty"`
	// Limit:加载时撞了哪条资源上限(jsTime、memory)。
	Limit  string `json:"limit,omitempty"`
	Detail string `json:"detail,omitempty"`
	// tool:这是工具这一头的错,不是插件的。
	tool bool
}

// pluginToolExit:有这些错误时的退出码。
func pluginToolExit(issues []pluginToolIssue) int {
	code := pluginToolExitOK
	for _, issue := range issues {
		if issue.tool {
			return pluginToolExitToolError
		}
		code = pluginToolExitRejected
	}
	return code
}

// pluginToolMain 跑一个插件工具子命令,拿它的返回值当进程的退出码。
func pluginToolMain(run func(args []string, stdout, stderr io.Writer) int, args []string) {
	os.Exit(run(args, os.Stdout, os.Stderr))
}

// pluginToolEnv 是这两个工具碰到的进程外的东西。生产用 defaultPluginToolEnv 那一份;写成一栏只为单测可换。
type pluginToolEnv struct {
	// hostPath / launch / kernel:找 plugin-host 可执行文件、拉起它、问内核它在不在沙箱里。
	hostPath func() (string, error)
	launch   func(path string, stderrLine func(string)) (pluginHostHandle, error)
	kernel   pluginHostKernel
	// pluginsDir:插件目录,plugin-test 给的是已装的插件 id 时从这里读。
	pluginsDir string
	// register:把这个进程登记表里运行时登记的来源整组换掉。
	register func([]LyricProvider) error
	// secrets:已装的插件的凭据从哪读(nil = 不读);settingValues / secretValues:plugin-test 命令行给的设置项和凭据,
	// 盖在已装的插件填的上面,给的是文件时就是全部。
	secrets                     func(pluginID string) pluginSecretReader
	settingValues, secretValues map[string]string
	// folderPath:plugin-test 命令行给的文件夹(--folder),盖在已装的插件选的上面。
	folderPath string
}

func defaultPluginToolEnv() pluginToolEnv {
	return pluginToolEnv{
		hostPath:   func() (string, error) { return pluginHostExecutablePath() },
		launch:     launchPluginHost,
		kernel:     realPluginHostKernel(),
		pluginsDir: configFilePath(pluginsDirName),
		register:   setDynamicLyricProviders,
		secrets:    pluginSecretReaderFor,
	}
}

// pluginToolHost 是给一个插件拉起来的那一套:进程监管加来源封装。
type pluginToolHost struct {
	supervisor *pluginHostSupervisor
	source     *pluginSource

	// ended:监管记完一次进程结束就往里放一个(容量 1,放不进去就算了),settle 等它。
	ended chan struct{}

	mu       sync.Mutex
	startErr error
	// lines:监管记的日志(进程的 stderr、它怎么结束的)。
	lines []string
}

// newPluginToolHost:services 里的 HTTP、Gate、Storage、Logf、OnFetch、OnMatch 由调用方给,其余接到监管上。不拉进程。
func newPluginToolHost(env pluginToolEnv, hostPath string, manifest *pluginManifest, text string, services pluginHostServices) *pluginToolHost {
	h := &pluginToolHost{ended: make(chan struct{}, 1)}
	h.supervisor = newPluginHostSupervisor(manifest.sourceName(), defaultPluginHostPolicy(), func(stderrLine func(string)) (pluginHostHandle, error) {
		return env.launch(hostPath, stderrLine)
	}, func(format string, args ...any) {
		h.mu.Lock()
		h.lines = append(h.lines, fmt.Sprintf(format, args...))
		h.mu.Unlock()
	})
	h.supervisor.kernel = env.kernel
	h.supervisor.onEnded = func() {
		select {
		case h.ended <- struct{}{}:
		default:
		}
	}
	wired := h.supervisor.services()
	wired.HTTP, wired.Gate, wired.Storage, wired.Logf = services.HTTP, services.Gate, services.Storage, services.Logf
	wired.Settings, wired.Secrets, wired.Folder = services.Settings, services.Secrets, services.Folder
	wired.OnFetch, wired.OnMatch = services.OnFetch, services.OnMatch
	noteStart := wired.OnStart
	wired.OnStart = func(err error) {
		h.mu.Lock()
		h.startErr = err
		h.mu.Unlock()
		noteStart(err)
	}
	h.source = newPluginSource(manifest, text, h.supervisor, wired, h.supervisor.engineLimits())
	h.supervisor.attach(h.source)
	return h
}

func (h *pluginToolHost) log() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]string{}, h.lines...)
}

// start 拉起进程、握手、复核沙箱、加载插件。成了返回 nil;没成返回该报的那条错误,这时进程已经结束。
func (h *pluginToolHost) start(ctx context.Context) (*pluginRPCClient, *pluginToolIssue) {
	client, err := h.source.session(ctx)
	if err == nil {
		return client, nil
	}
	session := h.supervisor.current.Load()
	if session == nil {
		return nil, &pluginToolIssue{Stage: pluginToolStageHost, Code: pluginHostEndLaunchFailed, Detail: err.Error(), tool: true}
	}
	// 握手或加载没成时协议客户端已经让它退出了;等它退完再读死因。retire 会把死因记成「引擎让它收尾」,所以先读。
	timer := time.NewTimer(pluginToolEndWait)
	select {
	case <-session.Done():
		timer.Stop()
	case <-timer.C:
		_ = session.Kill()
		<-session.Done()
	}
	h.mu.Lock()
	var failed *pluginStartError
	loadStage := errors.As(h.startErr, &failed) && failed.Stage == "load"
	h.mu.Unlock()
	// 握手成没成、加载成没成照这条连接自己报的记:进程先一步结束时,监管那头来不及把这两样记到它名下。
	end := session.end()
	end.Ready, end.LoadFailed = false, loadStage
	reason, _, sandbox := classifyPluginHostEnd(end)
	switch {
	case sandbox:
		return nil, &pluginToolIssue{Stage: pluginToolStageHost, Code: reason, Detail: err.Error(), tool: true}
	case reason == pluginHostEndMemoryExceeded || reason == pluginHostEndUnresponsive || reason == pluginHostEndRuntimeFatal:
		// 脚本的顶层代码把进程弄死了。
		return nil, &pluginToolIssue{Stage: pluginToolStageLoad, Code: reason, Detail: "exit code " + strconv.Itoa(session.Exit().Code)}
	case loadStage && reason == pluginHostEndLoadFailed:
		issue := &pluginToolIssue{Stage: pluginToolStageLoad, Code: failed.Code, Limit: failed.Limit, Detail: failed.Detail}
		if issue.Code == "" {
			issue.Code = pluginHostEndLoadFailed
		}
		return nil, issue
	}
	return nil, &pluginToolIssue{Stage: pluginToolStageHost, Code: reason, Detail: err.Error(), tool: true}
}

// settle:连接要是已经断了(进程自己死了,或者被引擎杀了),等监管把这次结束记完再返回(最多 pluginToolEndWait)。死因、
// 要不要退避是另一个 goroutine 等进程退完才记的;一首接一首问的时候,下一首该不该再拉进程、要不要就此停下,得等它
// 记完才有准数。连接还好着时立刻返回。
func (h *pluginToolHost) settle() {
	session := h.supervisor.current.Load()
	if session == nil || h.source.connected() {
		return
	}
	timer := time.NewTimer(pluginToolEndWait)
	defer timer.Stop()
	for h.supervisor.state().Running {
		select {
		case <-h.ended:
		case <-timer.C:
			return
		}
	}
}

// close 收掉进程。返回时它已经回收。可以重复调。
func (h *pluginToolHost) close() {
	h.supervisor.retire()
}

// pluginToolArgs 解析「位置参数和开关可以混着写」的命令行(Go 的 flag 包碰到第一个位置参数就停):返回位置参数。
func pluginToolArgs(fs *flag.FlagSet, args []string) ([]string, error) {
	var positional []string
	for {
		if err := fs.Parse(args); err != nil {
			return nil, err
		}
		if fs.NArg() == 0 {
			return positional, nil
		}
		positional = append(positional, fs.Arg(0))
		args = fs.Args()[1:]
	}
}
