package main

import (
	"bytes"
	"context"
	"io"
	"log"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

// 「播客」一启动就接着加载上次那一集:一边清掉上次留在临时目录 `Data/tmp/StreamedMedia` 里的音频,一边新建这一次的,谁先谁后不一定。
// 新建的先落下时一起被清掉:「播客」照样往里下、照样放,但目录里已经没有它,下全了也进不了 StreamedMedia。所以盯着这个目录,
// 新文件一出现就打开;删掉的文件只要还有人开着就读得到,下全之后从这个描述符克隆一份。没被删的不留着:下全了自己会进 StreamedMedia。
// 只在目录有变化时醒。见 02 章决策 456。

const (
	// podcastStreamSettle:文件建好这么久还在目录里,就不会再被启动时的清理带走。归哪一集也只看这段时间里 App 来要的。
	podcastStreamSettle = 10 * time.Second
	// podcastStreamKeep:被删的那份最多留这么久。App 为一集要材料最多要十来分钟;一直开着,它占的磁盘就一直还不回去。
	podcastStreamKeep = 15 * time.Minute
	// podcastStreamQuiet:这么久没再写,才去看下没下全。从中间接着放时先下后半段,再回头补前面。
	podcastStreamQuiet = 5 * time.Second
)

// podcastStreamCatch 手里最多拿一份:「播客」同时只放一集,新的一份出现,之前那份就用不上了。
type podcastStreamCatch struct {
	settle, keep, quiet time.Duration

	mu    sync.Mutex
	file  *os.File
	born  time.Time
	timer *time.Timer
	// owner 是手里这份归哪一集;asked 是 App 最近来要的一集。
	owner, asked string
	askedAt      time.Time
}

var (
	podcastStream = &podcastStreamCatch{settle: podcastStreamSettle, keep: podcastStreamKeep, quiet: podcastStreamQuiet}
	// podcastStreamRetry:App 来要过「播客」的单集。目录还不存在、还没授权时盯不上,等它再试。
	podcastStreamRetry             = make(chan struct{}, 1)
	applePodcastsStreamDirOverride string
)

// applePodcastsStreamDir 是「播客」边下边放时放音频的临时目录;没授权时为 ""。
func applePodcastsStreamDir() string {
	if applePodcastsStreamDirOverride != "" {
		return applePodcastsStreamDirOverride
	}
	return otherAppContainer(homeSubdir("Library/Containers/com.apple.podcasts/Data/tmp/StreamedMedia"))
}

// startPodcastStreamWatcher 由 run() 单开一个 goroutine,ctx 取消时退出。
func startPodcastStreamWatcher(ctx context.Context) {
	defer podcastStream.drop()
	for {
		if dir := applePodcastsStreamDir(); dir != "" {
			changed := make(chan struct{}, 1)
			if stopped, ok := startDirWatch(ctx, dir, changed); ok {
				podcastStream.follow(dir, changed, stopped)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-podcastStreamRetry:
		}
	}
}

func (c *podcastStreamCatch) follow(dir string, changed, stopped <-chan struct{}) {
	c.look(dir)
	for {
		select {
		case <-stopped:
			return
		case <-changed:
			c.look(dir)
		}
	}
}

// look 打开目录里刚建的那份音频。
func (c *podcastStreamCatch) look(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		noteFileErr("read", dir, err)
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, e := range entries {
		if !e.Type().IsRegular() || filepath.Ext(e.Name()) == "" {
			continue
		}
		path := filepath.Join(dir, e.Name())
		f, err := os.Open(path)
		if err != nil {
			noteFileErr("read", path, err)
			continue
		}
		st, ok := podcastStreamStat(f)
		if !ok {
			f.Close()
			continue
		}
		born := time.Unix(st.Birthtimespec.Unix())
		if time.Since(born) >= c.settle || !born.After(c.born) {
			f.Close()
			continue
		}
		c.release()
		c.file, c.born = f, born
		if time.Since(c.askedAt) < c.settle {
			c.owner = c.asked
		}
		c.after(c.settle, c.settled)
	}
}

// settled 在打开 settle 之后跑:被删了、又归了某一集的接着拿着,别的放开。没主的也放开:claim 这时候已经不再认领,
// 留着只会白占磁盘。
func (c *podcastStreamCatch) settled() {
	if st, ok := podcastStreamStat(c.file); !ok || st.Nlink > 0 || c.owner == "" {
		c.release()
		return
	}
	log.Printf("podcast audio: the file being streamed was deleted at launch, keeping it open")
	c.after(c.keep, c.release)
}

// after 过一会儿在锁里跑 do;这期间换了一份就不跑。
func (c *podcastStreamCatch) after(d time.Duration, do func()) {
	held := c.file
	c.timer = time.AfterFunc(d, func() {
		c.mu.Lock()
		defer c.mu.Unlock()
		if held != nil && c.file == held {
			do()
		}
	})
}

func (c *podcastStreamCatch) release() {
	if c.timer != nil {
		c.timer.Stop()
	}
	if c.file != nil {
		c.file.Close()
	}
	c.file, c.timer, c.owner = nil, nil, ""
}

func (c *podcastStreamCatch) drop() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.release()
}

// claim:App 来要这一集。手里那份刚建不久、还没有主,就是它的:「播客」启动时加载的正是会话里这一集。App 来要和文件新建谁先谁后都有,
// 差在 settle 以内才算。从文件建好那一刻算起,截止不晚于 settled,认领了的不会被它放开。
func (c *podcastStreamCatch) claim(episode string) {
	c.mu.Lock()
	c.asked, c.askedAt = episode, time.Now()
	if c.file != nil && c.owner == "" && time.Since(c.born) < c.settle {
		c.owner = episode
	}
	c.mu.Unlock()
	select {
	case podcastStreamRetry <- struct{}{}:
	default:
	}
}

// audio 把这一集被删掉的那份音频存成 podcastAlignDir 里的材料。held 是手里有没有它的;有但还没下全时 name 为 ""。
func (c *podcastStreamCatch) audio(episode string) (name string, size int64, held bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.file == nil || c.owner != episode {
		return "", 0, false
	}
	st, ok := podcastStreamStat(c.file)
	if !ok || st.Nlink > 0 {
		return "", 0, false
	}
	if time.Since(time.Unix(st.Mtimespec.Unix())) < c.quiet || !podcastFileComplete(c.file, st) {
		return "", 0, true
	}
	name, size = storePodcastMaterial(episode+podcastAudioExt(c.file.Name()), func(tmp string) error { return clonePodcastDescriptor(c.file, tmp) })
	return name, size, true
}

func podcastStreamStat(f *os.File) (*syscall.Stat_t, bool) {
	info, err := f.Stat()
	if err != nil {
		return nil, false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	return st, ok
}

// podcastFileComplete:整份都写到了。「播客」一开始就按整份的长度占好磁盘,没写到的地方读出来全是零、不算空洞:占的比写到的多,
// 是结尾还没到;中间有整页的零,是那一段还没补。MP3 开头的标签自己会用零垫长,跳过。
func podcastFileComplete(f *os.File, st *syscall.Stat_t) bool {
	const page = 4096
	if st.Size == 0 || st.Blocks*512 >= st.Size+2*page {
		return false
	}
	zero, buf := make([]byte, page), make([]byte, 1<<20)
	tag := podcastTagLength(f)
	for at := (tag + page - 1) / page * page; at < st.Size; at += int64(len(buf)) {
		n, err := f.ReadAt(buf, at)
		if err != nil && err != io.EOF {
			return false
		}
		for i := 0; i+page <= n; i += page {
			if bytes.Equal(buf[i:i+page], zero) {
				return false
			}
		}
	}
	return true
}

// podcastTagLength 是文件开头 ID3v2 标签的长度,没有为 0。
func podcastTagLength(f *os.File) int64 {
	var h [10]byte
	if _, err := f.ReadAt(h[:], 0); err != nil || string(h[:3]) != "ID3" {
		return 0
	}
	return 10 + int64(h[6])<<21 + int64(h[7])<<14 + int64(h[8])<<7 + int64(h[9])
}

// clonePodcastDescriptor 从开着的描述符克隆一份:文件已经不在目录里,没有路径可以交给 cp。克隆不了(别的卷)就整份复制。
func clonePodcastDescriptor(f *os.File, dst string) error {
	if cloneDescriptor(f, dst) == nil {
		return nil
	}
	info, err := f.Stat()
	if err != nil {
		return err
	}
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, io.NewSectionReader(f, 0, info.Size())); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

// cloneDescriptor 是 fclonefileat(2),标准库没有。dst 要绝对路径:目录描述符给的是 0。
func cloneDescriptor(f *os.File, dst string) error {
	const sysFclonefileat = 517 // <sys/syscall.h> 的 SYS_fclonefileat
	p, err := syscall.BytePtrFromString(dst)
	if err != nil {
		return err
	}
	if _, _, errno := syscall.Syscall6(sysFclonefileat, f.Fd(), 0, uintptr(unsafe.Pointer(p)), 0, 0, 0); errno != 0 {
		return errno
	}
	return nil
}
