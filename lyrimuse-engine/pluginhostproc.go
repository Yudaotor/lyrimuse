package main

import (
	"bufio"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// plugin-host 进程本身:引擎怎么找到那个可执行文件、怎么拉起它、怎么读它的三个标准流、怎么回收它。监管(沙箱复核、
// 内存线、心跳看门狗、闲置退出、退避)在 pluginhostsupervisor.go。见 09 章决策 408。

const (
	// pluginHostBinaryName:plugin-host 可执行文件的名字。
	pluginHostBinaryName = "lyrimuse-plugin-host"
	// pluginHostStderrMaxLines / pluginHostStderrMaxLineBytes:一个进程的 stderr 最多留几行进日志、每行留多长。运行时
	// fatal 时它会一口气写几百行的栈。
	pluginHostStderrMaxLines     = 40
	pluginHostStderrMaxLineBytes = 512
)

// pluginHostReapWait:连接正常结束之后等进程自己退出多久,到点杀掉。
const pluginHostReapWait = 2 * time.Second

// plugin-host 自己定的退出码(internal/pluginhost 的 exit*),引擎靠它分辨死因。0 和 1 是协议定的正常退出。
const (
	pluginHostExitSandboxNotApplied = 70
	pluginHostExitSandboxLeaks      = 71
	pluginHostExitMemory            = 86
	pluginHostExitUnresponsive      = 87
	pluginHostExitRuntimeFatal      = 2
)

// errPluginHostMissing:引擎旁边没有可用的 plugin-host 可执行文件。
var errPluginHostMissing = errors.New("plugin host executable not found next to the engine")

// pluginHostExecutablePath 找 plugin-host 可执行文件:只认引擎自己的可执行文件(解析完符号链接)所在目录下的那一个,
// 而且得是带执行位的普通文件。不看 PATH,不看环境变量和命令行参数。写成变量只为单测可换。
var pluginHostExecutablePath = func() (string, error) {
	self, err := os.Executable()
	if err != nil {
		return "", err
	}
	if self, err = filepath.EvalSymlinks(self); err != nil {
		return "", err
	}
	return pluginHostExecutableIn(filepath.Dir(self))
}

// pluginHostExecutableIn:dir 下的 plugin-host 可执行文件;不在、不是普通文件、没有执行位都返回 errPluginHostMissing。
func pluginHostExecutableIn(dir string) (string, error) {
	path := filepath.Join(dir, pluginHostBinaryName)
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0o111 == 0 {
		return "", errPluginHostMissing
	}
	return path, nil
}

// pluginHostCommand 拼出拉起 plugin-host 的那条命令:不给参数;环境是空的(Env 是非 nil 的空切片,nil 会继承引擎的
// 环境);不给多余的文件描述符。三个标准流由 launchPluginHost 接上。沙箱里环境变量原样继承、套沙箱之前打开的文件
// 描述符之后照样能用,所以这三样都不许多给。
func pluginHostCommand(path string) *spawn.Cmd {
	return &spawn.Cmd{Path: path, Args: []string{path}, Env: []string{}}
}

// pluginHostExit 是一个 plugin-host 进程怎么结束的。
type pluginHostExit struct {
	// Code:退出码;被信号结束时是 -1。
	Code int
	// Signal:结束它的信号,0 = 不是被信号结束的。
	Signal syscall.Signal
}

// pluginHostHandle 是一个拉起来的 plugin-host:跟它的连接,加上监管要问的几样。
type pluginHostHandle interface {
	pluginTransport
	Pid() int
	// Done 在进程退出并回收完之后关闭,之后 Exit 才有意义。
	Done() <-chan struct{}
	Exit() pluginHostExit
}

// pluginHostProcess 是真的那一个进程。三个标准流各是一根管道,父进程这头只留 stdin 的写端、stdout 和 stderr 的读端。
type pluginHostProcess struct {
	cmd    *spawn.Cmd
	stdin  *os.File
	stdout *os.File

	done chan struct{}
	// exit:done 关闭之后才读。
	exit pluginHostExit
	// reapWait:连接正常结束之后等它自己退出多久。
	reapWait time.Duration

	closeOnce sync.Once
	killOnce  sync.Once
}

// launchPluginHost 拉起 path 这个 plugin-host。stderr 的每一行(截短、限行数)交给 stderrLine。
func launchPluginHost(path string, stderrLine func(string)) (pluginHostHandle, error) {
	return startPluginHost(path, stderrLine, pluginHostReapWait)
}

func startPluginHost(path string, stderrLine func(string), reapWait time.Duration) (pluginHostHandle, error) {
	var files []*os.File
	closeAll := func() {
		for _, f := range files {
			f.Close()
		}
	}
	pipe := func() (r, w *os.File, err error) {
		if r, w, err = os.Pipe(); err == nil {
			files = append(files, r, w)
		}
		return r, w, err
	}
	inRead, inWrite, err := pipe()
	if err != nil {
		return nil, err
	}
	outRead, outWrite, err := pipe()
	if err != nil {
		closeAll()
		return nil, err
	}
	errRead, errWrite, err := pipe()
	if err != nil {
		closeAll()
		return nil, err
	}
	cmd := pluginHostCommand(path)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = inRead, outWrite, errWrite
	if err := cmd.Start(); err != nil {
		closeAll()
		return nil, err
	}
	// 子进程那一头的三个描述符父进程不留:留着的话对面退出之后这边读不到头。
	inRead.Close()
	outWrite.Close()
	errWrite.Close()
	p := &pluginHostProcess{cmd: cmd, stdin: inWrite, stdout: outRead, done: make(chan struct{}), reapWait: reapWait}
	drained := make(chan struct{})
	go func() {
		defer close(drained)
		defer errRead.Close()
		drainPluginHostStderr(errRead, stderrLine)
	}()
	go func() {
		_ = cmd.Wait()
		<-drained
		p.exit = pluginHostExitOf(cmd.ProcessState)
		close(p.done)
	}()
	return p, nil
}

func pluginHostExitOf(state *os.ProcessState) pluginHostExit {
	exit := pluginHostExit{Code: state.ExitCode()}
	if status, ok := state.Sys().(syscall.WaitStatus); ok && status.Signaled() {
		exit.Signal = status.Signal()
	}
	return exit
}

// drainPluginHostStderr 把 r 读到头:前 pluginHostStderrMaxLines 行各截到 pluginHostStderrMaxLineBytes 字节交给 line,
// 之后的只数不留,读到头时补一行丢了多少。读不能停:管道满了对面会卡在写上。
func drainPluginHostStderr(r *os.File, line func(string)) {
	reader := bufio.NewReaderSize(r, 4096)
	kept, dropped := 0, 0
	for {
		text, err := readPluginHostStderrLine(reader)
		if text != "" {
			if kept < pluginHostStderrMaxLines {
				kept++
				line(text)
			} else {
				dropped++
			}
		}
		if err != nil {
			break
		}
	}
	if dropped > 0 {
		line("... " + strconv.Itoa(dropped) + " more lines dropped")
	}
}

// readPluginHostStderrLine 读一行,留前 pluginHostStderrMaxLineBytes 字节,这一行剩下的读掉不要。
func readPluginHostStderrLine(r *bufio.Reader) (string, error) {
	var kept []byte
	for {
		chunk, err := r.ReadSlice('\n')
		if room := pluginHostStderrMaxLineBytes - len(kept); room > 0 {
			kept = append(kept, chunk[:min(len(chunk), room)]...)
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		for len(kept) > 0 && (kept[len(kept)-1] == '\n' || kept[len(kept)-1] == '\r') {
			kept = kept[:len(kept)-1]
		}
		return string(kept), err
	}
}

func (p *pluginHostProcess) Read(b []byte) (int, error)  { return p.stdout.Read(b) }
func (p *pluginHostProcess) Write(b []byte) (int, error) { return p.stdin.Write(b) }

func (p *pluginHostProcess) Pid() int { return p.cmd.Process.Pid }

func (p *pluginHostProcess) Done() <-chan struct{} { return p.done }

func (p *pluginHostProcess) Exit() pluginHostExit { return p.exit }

// Close:连接正常结束。关掉它的 stdin(对面读到头自己退出)和这边的读端,进程由等它的那个 goroutine 回收;
// reapWait 之后还没退就杀掉。
func (p *pluginHostProcess) Close() error {
	p.closeOnce.Do(func() {
		p.stdin.Close()
		p.stdout.Close()
		go func() {
			timer := time.NewTimer(p.reapWait)
			defer timer.Stop()
			select {
			case <-p.done:
			case <-timer.C:
				_ = p.Kill()
			}
		}()
	})
	return nil
}

// Kill:立刻结束进程,两根管道这边的一头都关掉,卡在 Read / Write 上的调用随即返回。
func (p *pluginHostProcess) Kill() error {
	p.killOnce.Do(func() {
		_ = p.cmd.Process.Kill()
		p.stdin.Close()
		p.stdout.Close()
	})
	return nil
}
