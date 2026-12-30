package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"io"
	"log"
	neturl "net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// Apple Podcasts 单集的文字稿:「播客」App 放到有文字稿的单集时,自己把逐词时间轴的 TTML 下载到本机。这里只读它落在本机的
// 两份,按句拼成 LRC + 逐字交给 App 当字幕显示:
//
//   - Group Container 里的资源目录 `Library/Cache/Assets/TTML/<资料库里的文字稿标识>`,文件名是 `transcript_<单集商店 id>.ttml`,
//     或者后面再接一截 `-<单集商店 id>.ttml`;
//   - 它自己的 URL 缓存(`Cache.db` + `fsCachedData/`):资源目录那份被系统回收磁盘时清掉,这一份常还在。
//
// 不向 Apple 取文字稿,不写「播客」的任何文件:URL 缓存的库复制到临时目录再查。两处都在别的 App 的容器里,没「完全磁盘访问」
// 一律不碰(otherAppContainer)。App 按单集商店 id 发请求,结果写回复文件。见 02 章决策 350。
//
// Spotify 播客单集的文字稿走同一条请求 / 回复,取法在 spotifytranscript.go。

const (
	applePodcastsGroupContainerID = "243LU875E5.groups.com.apple.podcasts"
	// podcastTranscriptRetryWindow:收到请求后这么久之内没找到就接着找。「播客」开播一两秒后才把文字稿下载下来。
	podcastTranscriptRetryWindow   = 60 * time.Second
	podcastTranscriptRetryInterval = 3 * time.Second
	// podcastTranscriptRequestCheckInterval:盯不了目录时多久看一次请求文件。
	podcastTranscriptRequestCheckInterval = time.Second
	podcastTranscriptQueryTimeout         = 5 * time.Second
	podcastTranscriptSchema               = 3
)

// 回复里没找到的原因。
const (
	podcastTranscriptNoAccess   = "no-full-disk-access"
	podcastTranscriptNotCached  = "not-cached"
	podcastTranscriptUnparsable = "unparsable"
)

var (
	applePodcastsTranscriptDirOverride string
	applePodcastsURLCacheDirOverride   string
	podcastTranscriptRequestPath       string
	podcastTranscriptReplyPath         string
)

// podcastEpisodeIDPattern 是「播客」的单集商店 id;Spotify 的单集 ID 是 22 位(spotifyEpisodeIDPattern),两种长度不重叠。
var podcastEpisodeIDPattern = lazyRE(`^[0-9]{1,20}$`)

// applePodcastsTranscriptDir 是「播客」放文字稿资源的目录;没授权时为 ""。
func applePodcastsTranscriptDir() string {
	if applePodcastsTranscriptDirOverride != "" {
		return applePodcastsTranscriptDirOverride
	}
	return otherAppContainer(homeSubdir("Library/Group Containers/" + applePodcastsGroupContainerID + "/Library/Cache/Assets/TTML"))
}

// applePodcastsURLCacheDir 是「播客」的 URL 缓存目录(里面是 Cache.db 和 fsCachedData/);没授权时为 ""。
func applePodcastsURLCacheDir() string {
	if applePodcastsURLCacheDirOverride != "" {
		return applePodcastsURLCacheDirOverride
	}
	return otherAppContainer(homeSubdir("Library/Containers/com.apple.podcasts/Data/Library/Caches/com.apple.podcasts"))
}

type podcastTranscriptRequest struct {
	Episode string `json:"episode"`
	// Align:App 要给「播客」的这一集对时,连整份音频一起给(applepodcastsmaterials.go)。
	Align bool `json:"align,omitempty"`
}

type podcastTranscriptReply struct {
	Schema  int    `json:"schema"`
	Episode string `json:"episode"`
	Found   bool   `json:"found"`
	Source  string `json:"source,omitempty"`
	Reason  string `json:"reason,omitempty"`
	Lines   int    `json:"lines,omitempty"`
	LRC     string `json:"lrc,omitempty"`
	YRC     string `json:"yrc,omitempty"`
	// OriginalMs:单集原来的长度(毫秒),不含插播广告;EndMs:文字稿里最后一个词或最后一段音乐到哪。只有 Spotify 的单集给,
	// 读不到为 0。App 拿它们判断这一次放的声音里插没插广告。
	OriginalMs int `json:"original_ms,omitempty"`
	EndMs      int `json:"end_ms,omitempty"`
	// 下面几个只有「播客」的单集给。DurMs:文字稿对着的那份原版音频有多长(`<body dur>`),没写的为 0;Signature、Audio:
	// podcastAlignDir 里的文件名,还没有的为空;AudioBytes:那份音频的大小;AudioExact:确实是这一集的,不是猜的。
	DurMs      int    `json:"dur_ms,omitempty"`
	Signature  string `json:"signature,omitempty"`
	Audio      string `json:"audio,omitempty"`
	AudioBytes int64  `json:"audio_bytes,omitempty"`
	AudioExact bool   `json:"audio_exact,omitempty"`
}

// setPodcastTranscriptPaths 在 main() 启动时调一次。上一个进程留下的请求和回复都不删:回复 App 按单集 id 和版本对,
// 删了的话 App 手上那一集的文字稿跟着没了,整集当没在放音乐、歌词窗口收起,要等 App 重发请求才回来;
// 重启前后刚写下的请求照常接着找。
func setPodcastTranscriptPaths() {
	podcastTranscriptRequestPath = configFilePath(clientName + "-podcast-transcript-request.json")
	podcastTranscriptReplyPath = configFilePath(clientName + "-podcast-transcript.json")
	spotifyPageTranscriptPath = configFilePath(clientName + "-podcast-transcript-page.json")
	podcastAlignDir = cacheFilePath(podcastAlignDirName)
	clearPodcastMaterials("")
}

// startPodcastTranscriptWatcher 由 run() 单开一个 goroutine,ctx 取消时退出。只在读到新请求和到了重试点时找,
// 目录里别的文件变动叫醒它时不找。
func startPodcastTranscriptWatcher(ctx context.Context) {
	if podcastTranscriptRequestPath == "" {
		return
	}
	writes, poll := requestWakeups(ctx, filepath.Dir(podcastTranscriptRequestPath), podcastTranscriptRequestCheckInterval)
	defer poll.Stop()
	var (
		job   podcastTranscriptJob
		since time.Time
		retry <-chan time.Time
		last  []byte
	)
	attempt := func() {
		firstFound := !job.reply.Found
		done := job.step()
		if b, err := json.Marshal(job.reply); err == nil && !bytes.Equal(b, last) {
			if writeFileAtomic(podcastTranscriptReplyPath, b) == nil {
				last = b
			}
			if job.reply.Found && firstFound {
				log.Printf("podcast transcript: episode=%s source=%s lines=%d", job.reply.Episode, job.reply.Source, job.reply.Lines)
			}
			if job.reply.Audio != "" {
				log.Printf("podcast transcript: episode=%s audio ready bytes=%d signature=%t", job.reply.Episode, job.reply.AudioBytes, job.reply.Signature != "")
			}
		}
		if done || time.Since(since) >= podcastTranscriptRetryWindow {
			retry = nil
			return
		}
		retry = time.After(podcastTranscriptRetryInterval)
	}
	for {
		select {
		case <-ctx.Done():
			return
		case <-writes:
		case <-poll.C:
		case <-retry:
			attempt()
			continue
		}
		req, ok := readPodcastTranscriptRequest()
		if !ok {
			continue
		}
		job, since, last = job.next(req), time.Now(), nil
		attempt()
	}
}

// podcastTranscriptJob 是一次请求:先找文字稿,「播客」的单集接着等对时的材料。文字稿找到就不再重读。
type podcastTranscriptJob struct {
	align  bool
	finder podcastMaterialsFinder
	reply  podcastTranscriptReply
}

// next 是收到新请求后的那一次。「播客」的同一集再来要材料时沿用找到过的文字稿:原件这时可能已经被系统清掉了。
func (j podcastTranscriptJob) next(req podcastTranscriptRequest) podcastTranscriptJob {
	clearPodcastMaterials(req.Episode)
	if podcastEpisodeIDPattern.MatchString(req.Episode) {
		podcastStream.claim(req.Episode)
	}
	n := podcastTranscriptJob{align: req.Align, finder: podcastMaterialsFinder{episode: req.Episode}}
	if j.reply.Found && j.reply.Episode == req.Episode && podcastEpisodeIDPattern.MatchString(req.Episode) {
		n.reply = j.reply
	}
	return n
}

// step 往前走一步,返回还要不要再来。没要音频时指纹照样等着拷:它落得比文字稿晚一点,之后可能很快被系统清掉。
func (j *podcastTranscriptJob) step() (done bool) {
	episode := j.finder.episode
	if !j.reply.Found {
		j.reply = resolvePodcastTranscript(episode)
	}
	if !j.reply.Found {
		return j.reply.Reason == podcastTranscriptNoAccess
	}
	if !podcastEpisodeIDPattern.MatchString(episode) {
		return true
	}
	m := j.finder.find(podcastMaterials{j.reply.Signature, j.reply.Audio, j.reply.AudioBytes, j.reply.AudioExact}, j.align)
	j.reply.Signature, j.reply.Audio, j.reply.AudioBytes, j.reply.AudioExact = m.signature, m.audio, m.audioBytes, m.audioExact
	return m.signature != "" && (m.audio != "" || !j.align)
}

// readPodcastTranscriptRequest 读一次请求文件并消费掉。
func readPodcastTranscriptRequest() (podcastTranscriptRequest, bool) {
	data, err := claimRequestFile(podcastTranscriptRequestPath)
	if err != nil {
		return podcastTranscriptRequest{}, false
	}
	var req podcastTranscriptRequest
	if err := json.Unmarshal(data, &req); err != nil || !podcastEpisodeIDPattern.MatchString(req.Episode) && !spotifyEpisodeIDPattern.MatchString(req.Episode) {
		log.Printf("podcast transcript: ignoring malformed request: %v", err)
		return podcastTranscriptRequest{}, false
	}
	return req, true
}

// resolvePodcastTranscript 按单集 id 找文字稿:Spotify 的单集找 Spotify 的缓存,「播客」的先找资源目录,再找 URL 缓存。
func resolvePodcastTranscript(episode string) podcastTranscriptReply {
	if spotifyEpisodeIDPattern.MatchString(episode) {
		return resolveSpotifyTranscript(episode)
	}
	reply := podcastTranscriptReply{Schema: podcastTranscriptSchema, Episode: episode}
	assets, urlCache := applePodcastsTranscriptDir(), applePodcastsURLCacheDir()
	if assets == "" && urlCache == "" {
		reply.Reason = podcastTranscriptNoAccess
		return reply
	}
	reply.Reason = podcastTranscriptNotCached
	for _, c := range []struct {
		source string
		read   func(dir, episode string) []byte
		dir    string
	}{
		{"assets", readPodcastTranscriptAsset, assets},
		{"urlcache", readPodcastTranscriptURLCache, urlCache},
	} {
		if c.dir == "" {
			continue
		}
		raw := c.read(c.dir, episode)
		if len(raw) == 0 {
			continue
		}
		lrc, yrc, lines := parsePodcastTranscriptTTML(raw)
		if lines == 0 {
			reply.Reason = podcastTranscriptUnparsable
			continue
		}
		reply.Found, reply.Source, reply.Reason, reply.Lines, reply.LRC, reply.YRC = true, c.source, "", lines, lrc, yrc
		reply.DurMs = podcastTranscriptDurMs(raw)
		return reply
	}
	return reply
}

// isPodcastTranscriptAssetName:资源目录里这个文件名是不是这一集的文字稿。两种写法都有:`transcript_<id>.ttml` 和
// `transcript_<id>.ttml-<id>.ttml`,见 02 章决策 404。
func isPodcastTranscriptAssetName(name, episode string) bool {
	base := "transcript_" + episode + ".ttml"
	return name == base || name == base+"-"+episode+".ttml"
}

// readPodcastTranscriptAsset 在资源目录里找这一集的文字稿(上面几层目录是资料库里的文字稿标识,按文件名找不用查资料库)。
func readPodcastTranscriptAsset(dir, episode string) []byte {
	found := findPodcastFile(dir, func(name string) bool { return isPodcastTranscriptAssetName(name, episode) })
	if found == "" {
		return nil
	}
	b, err := os.ReadFile(found)
	if err != nil {
		noteFileErr("read", found, err)
		return nil
	}
	return b
}

// readPodcastTranscriptURLCache 在 URL 缓存里找这一集文字稿的响应体。库先连同 -wal 复制到临时目录再查,不在「播客」的目录里开连接。
// 上一次没找到时库和 -wal 的样子没变(同一集、修改时间和大小都一样)就不再复制、不再起 sqlite3:没有文字稿的单集,App 每分钟
// 重发一次请求、引擎每次连找一分钟,每 3 秒复制一遍几 MB 的库太费。
func readPodcastTranscriptURLCache(dir, episode string) []byte {
	db := filepath.Join(dir, "Cache.db")
	if _, err := os.Stat(db); err != nil {
		return nil
	}
	key := podcastURLCacheMissKey(dir, episode)
	if podcastURLCacheMiss.same(key) {
		return nil
	}
	body := queryPodcastTranscriptURLCache(dir, episode)
	if len(body) == 0 {
		podcastURLCacheMiss.set(key)
	}
	return body
}

// podcastURLCacheMissMemo 记上一次在 URL 缓存里没找到时的那一集和库文件的样子。
type podcastURLCacheMissMemo struct {
	mu  sync.Mutex
	key string
}

var podcastURLCacheMiss podcastURLCacheMissMemo

func (m *podcastURLCacheMissMemo) same(key string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	return key != "" && m.key == key
}

func (m *podcastURLCacheMissMemo) set(key string) {
	m.mu.Lock()
	m.key = key
	m.mu.Unlock()
}

// podcastURLCacheMissKey:目录 + 单集 + 库和 -wal 的修改时间、大小;读不到库的样子时为 ""(不记)。
func podcastURLCacheMissKey(dir, episode string) string {
	db := filepath.Join(dir, "Cache.db")
	info, err := os.Stat(db)
	if err != nil {
		return ""
	}
	key := fmt.Sprintf("%s|%s|%d|%d", dir, episode, info.ModTime().UnixNano(), info.Size())
	if wal, err := os.Stat(db + "-wal"); err == nil {
		key += fmt.Sprintf("|%d|%d", wal.ModTime().UnixNano(), wal.Size())
	}
	return key
}

// queryPodcastTranscriptURLCache 把库连同 -wal 复制到临时目录,查这一集文字稿的响应体。
func queryPodcastTranscriptURLCache(dir, episode string) []byte {
	db := filepath.Join(dir, "Cache.db")
	tmp, err := os.MkdirTemp("", "lyrimuse-podcast-urlcache-")
	if err != nil {
		return nil
	}
	defer os.RemoveAll(tmp)
	for _, suffix := range []string{"", "-wal"} {
		if err := copyPodcastCacheFile(db+suffix, filepath.Join(tmp, "Cache.db"+suffix)); err != nil && suffix == "" {
			return nil
		}
	}
	sql := "SELECT r.isDataOnFS AS fs, CASE r.isDataOnFS WHEN 1 THEN CAST(r.receiver_data AS TEXT) ELSE hex(r.receiver_data) END AS body " +
		"FROM cfurl_cache_response c JOIN cfurl_cache_receiver_data r ON r.entry_ID = c.entry_ID " +
		"WHERE c.request_key LIKE '%/transcript_" + episode + ".ttml%' ORDER BY c.time_stamp DESC LIMIT 1"
	ctx, cancel := context.WithTimeout(context.Background(), podcastTranscriptQueryTimeout)
	defer cancel()
	uri := (&neturl.URL{Scheme: "file", Path: filepath.Join(tmp, "Cache.db"), RawQuery: "mode=ro"}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, sql).Output()
	if err != nil || len(bytes.TrimSpace(out)) == 0 {
		return nil
	}
	var rows []struct {
		FS   int    `json:"fs"`
		Body string `json:"body"`
	}
	if json.Unmarshal(out, &rows) != nil || len(rows) == 0 {
		return nil
	}
	return podcastURLCacheBody(dir, rows[0].FS == 1, rows[0].Body)
}

// podcastURLCacheBody:响应体落在 fsCachedData/ 时库里存的是文件名,否则是正文本身(查询时转成十六进制)。
func podcastURLCacheBody(dir string, onFS bool, body string) []byte {
	if onFS {
		if body == "" || strings.ContainsAny(body, `/\`) || body == "." || body == ".." {
			return nil
		}
		path := filepath.Join(dir, "fsCachedData", body)
		b, err := os.ReadFile(path)
		if err != nil {
			noteFileErr("read", path, err)
			return nil
		}
		return b
	}
	b, err := hex.DecodeString(body)
	if err != nil {
		return nil
	}
	return b
}

func copyPodcastCacheFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

type podcastTranscriptLine struct {
	begin, end string
	words      []ttmlWord
	loose      strings.Builder
	sentences  int
}

// podcastTranscriptDurMs 是 `<body dur>`(毫秒):文字稿对着的那份原版音频有多长。没写、写成 "None" 的为 0。
func podcastTranscriptDurMs(raw []byte) int {
	dec := xml.NewDecoder(bytes.NewReader(raw))
	dec.Strict = false
	for {
		tok, err := dec.Token()
		if err != nil {
			return 0
		}
		se, ok := tok.(xml.StartElement)
		if !ok || se.Name.Local != "body" {
			continue
		}
		for _, a := range se.Attr {
			if a.Name.Local == "dur" {
				return max(0, parseTTMLTime(a.Value))
			}
		}
		return 0
	}
}

// parsePodcastTranscriptTTML 把播客文字稿 TTML 拼成 LRC + 逐字,一句(`podcasts:unit="sentence"`)一行;没分句的段落整段一行。
// 词自带前导空格(`podcasts:spaceBetweenWords="false"`),原样拼。返回行数,0 = 解析不了。
func parsePodcastTranscriptTTML(raw []byte) (lrc, yrc string, lines int) {
	dec := xml.NewDecoder(bytes.NewReader(raw))
	dec.Strict = false
	type span int
	const (
		spanOther span = iota
		spanSentence
		spanWord
	)
	type out struct {
		start int
		lrc   string
		yrc   string
	}
	var (
		results  []out
		para     *podcastTranscriptLine
		sentence *podcastTranscriptLine
		word     *ttmlWord
		stack    []span
	)
	attr := func(se xml.StartElement, local string) string {
		for _, a := range se.Attr {
			if a.Name.Local == local {
				return a.Value
			}
		}
		return ""
	}
	emit := func(l *podcastTranscriptLine) {
		words := trimTTMLWordEdges(l.words)
		text := strings.Join(strings.Fields(ttmlWordsText(words)), " ")
		if text == "" {
			text = strings.Join(strings.Fields(l.loose.String()), " ")
		}
		start, end := parseTTMLTime(l.begin), parseTTMLTime(l.end)
		if start < 0 && len(words) > 0 {
			start = parseTTMLTime(words[0].begin)
		}
		if text == "" || start < 0 {
			return
		}
		if end < start && len(words) > 0 {
			end = parseTTMLTime(words[len(words)-1].end)
		}
		o := out{start: start, lrc: formatLRCTime(start) + text}
		if len(words) > 0 {
			o.yrc = buildYRCLine(start, end, "", words)
		}
		results = append(results, o)
	}
	for {
		tok, err := dec.Token()
		if err != nil {
			break
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "p":
				para = &podcastTranscriptLine{begin: attr(t, "begin"), end: attr(t, "end")}
			case "span":
				switch {
				case attr(t, "unit") == "sentence":
					if para != nil {
						para.sentences++
					}
					sentence = &podcastTranscriptLine{begin: attr(t, "begin"), end: attr(t, "end")}
					stack = append(stack, spanSentence)
				case attr(t, "unit") == "word" && word == nil:
					word = &ttmlWord{begin: attr(t, "begin"), end: attr(t, "end")}
					stack = append(stack, spanWord)
				default:
					stack = append(stack, spanOther)
				}
			}
		case xml.CharData:
			switch {
			case word != nil:
				word.text += strings.NewReplacer("\r", " ", "\n", " ", "\t", " ").Replace(string(t))
			case sentence != nil:
				sentence.loose.Write(t)
			case para != nil:
				para.loose.Write(t)
			}
		case xml.EndElement:
			switch t.Name.Local {
			case "p":
				if para != nil && para.sentences == 0 && (len(para.words) > 0 || strings.TrimSpace(para.loose.String()) != "") {
					emit(para)
				}
				para = nil
			case "span":
				if len(stack) == 0 {
					continue
				}
				kind := stack[len(stack)-1]
				stack = stack[:len(stack)-1]
				switch kind {
				case spanWord:
					if word != nil {
						switch {
						case sentence != nil:
							sentence.words = append(sentence.words, *word)
						case para != nil:
							para.words = append(para.words, *word)
						}
					}
					word = nil
				case spanSentence:
					if sentence != nil {
						emit(sentence)
					}
					sentence = nil
				}
			}
		}
	}
	if len(results) == 0 {
		return "", "", 0
	}
	sort.SliceStable(results, func(i, j int) bool { return results[i].start < results[j].start })
	var lb, yb strings.Builder
	for _, r := range results {
		lb.WriteString(r.lrc)
		lb.WriteByte('\n')
		if r.yrc != "" {
			yb.WriteString(r.yrc)
			yb.WriteByte('\n')
		}
	}
	return lb.String(), yb.String(), len(results)
}
