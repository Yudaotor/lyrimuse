// Package spawn 用 posix_spawn 起子进程,用法照 os/exec 的 Cmd。
//
// 引擎不用 os/exec 起子进程:它走 fork,fork 过的内存映射里,已经被系统压缩的页归还之后占用不扣账,
// 常驻进程的占用因此只涨不落(见 15 章决策 229)。
//
// 跟 os/exec 的差别:没有 Dir、ExtraFiles、SysProcAttr、StdinPipe 这几样;子进程继承的打开文件数上限是引擎调高之后的。
package spawn

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"sync"
	"syscall"
	"time"
)

// Cmd 的各字段、方法跟 exec.Cmd 的同名那个一个意思。
type Cmd struct {
	Path           string
	Args           []string
	Env            []string // nil = 继承引擎的环境;空清单 = 空环境
	Stdin          io.Reader
	Stdout, Stderr io.Writer
	WaitDelay      time.Duration
	Process        *os.Process
	ProcessState   *os.ProcessState

	err    error
	ctx    context.Context
	copies chan error // 每个搬运协程收工时交一个结果
	copyN  int
	pipes  []*os.File // 父进程这一头
	exited chan struct{}
	watch  chan error // ctx 到期时杀没杀,Wait 取走
}

// Command 对应 exec.Command。
func Command(name string, arg ...string) *Cmd {
	c := &Cmd{Path: name, Args: append([]string{name}, arg...)}
	if path, err := exec.LookPath(name); err != nil {
		c.err = err
	} else {
		c.Path = path
	}
	return c
}

// CommandContext 对应 exec.CommandContext:ctx 到期就杀掉子进程。
func CommandContext(ctx context.Context, name string, arg ...string) *Cmd {
	c := Command(name, arg...)
	c.ctx = ctx
	return c
}

// Start 对应 exec.Cmd.Start。
func (c *Cmd) Start() error {
	if c.Process != nil {
		return errors.New("spawn: already started")
	}
	if c.err != nil {
		return c.err
	}
	if c.ctx != nil && c.ctx.Err() != nil {
		return c.ctx.Err()
	}
	var files [3]*os.File
	var ours []*os.File // 子进程那一头里由这里打开的,起完就关
	var copies []func() error
	started := false
	defer func() {
		closeAll(ours)
		if !started {
			closeAll(c.pipes)
			c.pipes = nil
		}
	}()
	devNull := func(flag int) (*os.File, error) {
		f, err := os.OpenFile(os.DevNull, flag, 0)
		if err == nil {
			ours = append(ours, f)
		}
		return f, err
	}

	var err error
	switch in := c.Stdin.(type) {
	case nil:
		files[0], err = devNull(os.O_RDONLY)
	case *os.File:
		files[0] = in
	default:
		var r, w *os.File
		if r, w, err = os.Pipe(); err == nil {
			files[0], ours, c.pipes = r, append(ours, r), append(c.pipes, w)
			copies = append(copies, func() error {
				_, err := io.Copy(w, in)
				if errors.Is(err, syscall.EPIPE) {
					err = nil // 子进程不读完就退出,不算错
				}
				if closeErr := w.Close(); err == nil {
					err = closeErr
				}
				return err
			})
		}
	}
	if err != nil {
		return err
	}
	output := func(out io.Writer) (*os.File, error) {
		switch out := out.(type) {
		case nil:
			return devNull(os.O_WRONLY)
		case *os.File:
			return out, nil
		}
		r, w, err := os.Pipe()
		if err != nil {
			return nil, err
		}
		ours, c.pipes = append(ours, w), append(c.pipes, r)
		copies = append(copies, func() error {
			_, err := io.Copy(out, r)
			r.Close()
			return err
		})
		return w, nil
	}
	if files[1], err = output(c.Stdout); err != nil {
		return err
	}
	if sameBuffer(c.Stdout, c.Stderr) {
		files[2] = files[1]
	} else if files[2], err = output(c.Stderr); err != nil {
		return err
	}

	env := c.Env
	if env == nil {
		env = os.Environ()
	}
	if c.Process, err = startProcess(c.Path, c.Args, env, files); err != nil {
		return &os.PathError{Op: "posix_spawn", Path: c.Path, Err: err}
	}
	started = true
	c.copies, c.copyN = make(chan error, len(copies)), len(copies)
	for _, f := range copies {
		go func() { c.copies <- f() }()
	}
	if c.ctx != nil && c.ctx.Done() != nil {
		c.exited, c.watch = make(chan struct{}), make(chan error, 1)
		go func() {
			select {
			case <-c.exited:
				c.watch <- nil
			case <-c.ctx.Done():
				if c.Process.Kill() == nil {
					c.watch <- c.ctx.Err()
				} else {
					c.watch <- nil
				}
			}
		}()
	}
	return nil
}

// Wait 对应 exec.Cmd.Wait。WaitDelay 从子进程退出算起:还有别的进程占着输出管道时,到时关掉管道、报 exec.ErrWaitDelay。
func (c *Cmd) Wait() error {
	if c.Process == nil {
		return errors.New("spawn: not started")
	}
	if c.ProcessState != nil {
		return errors.New("spawn: Wait was already called")
	}
	state, err := c.Process.Wait()
	if err == nil && !state.Success() {
		err = &exec.ExitError{ProcessState: state}
	}
	c.ProcessState = state
	if c.watch != nil {
		close(c.exited)
		if watchErr := <-c.watch; err == nil {
			err = watchErr
		}
	}
	if copyErr := c.awaitCopies(); err == nil {
		err = copyErr
	}
	closeAll(c.pipes)
	c.pipes = nil
	return err
}

func (c *Cmd) awaitCopies() error {
	var first error
	var late <-chan time.Time
	if c.WaitDelay > 0 {
		timer := time.NewTimer(c.WaitDelay)
		defer timer.Stop()
		late = timer.C
	}
	expired := false
	for range c.copyN {
		var err error
		select {
		case err = <-c.copies:
		case <-late:
			expired, late = true, nil
			closeAll(c.pipes)
			err = <-c.copies
		}
		if first == nil {
			first = err
		}
	}
	if expired {
		return exec.ErrWaitDelay
	}
	return first
}

// Run 对应 exec.Cmd.Run。
func (c *Cmd) Run() error {
	if err := c.Start(); err != nil {
		return err
	}
	return c.Wait()
}

// Output 对应 exec.Cmd.Output:没指定 Stderr 时,它的开头一段放进 exec.ExitError 的 Stderr。
func (c *Cmd) Output() ([]byte, error) {
	if c.Stdout != nil {
		return nil, errors.New("spawn: Stdout already set")
	}
	var stdout bytes.Buffer
	c.Stdout = &stdout
	var stderr *headWriter
	if c.Stderr == nil {
		stderr = &headWriter{}
		c.Stderr = stderr
	}
	err := c.Run()
	var exit *exec.ExitError
	if stderr != nil && errors.As(err, &exit) {
		exit.Stderr = stderr.buf
	}
	return stdout.Bytes(), err
}

// CombinedOutput 对应 exec.Cmd.CombinedOutput。
func (c *Cmd) CombinedOutput() ([]byte, error) {
	if c.Stdout != nil || c.Stderr != nil {
		return nil, errors.New("spawn: Stdout or Stderr already set")
	}
	var out bytes.Buffer
	c.Stdout, c.Stderr = &out, &out
	err := c.Run()
	return out.Bytes(), err
}

// sameBuffer:两路输出是同一个缓冲时共用一根管道,不然两个协程会同时写它。
func sameBuffer(a, b io.Writer) bool {
	x, ok := a.(*bytes.Buffer)
	y, ok2 := b.(*bytes.Buffer)
	return ok && ok2 && x == y
}

const headWriterMaxBytes = 64 << 10

// headWriter 只留开头 headWriterMaxBytes 字节,后面的照收不留。
type headWriter struct {
	mu  sync.Mutex
	buf []byte
}

func (w *headWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.buf = append(w.buf, p[:min(len(p), headWriterMaxBytes-len(w.buf))]...)
	return len(p), nil
}

func closeAll(files []*os.File) {
	for _, f := range files {
		f.Close()
	}
}
