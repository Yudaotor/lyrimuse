package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"time"
)

// 正在播放的 App 自己经 MediaRemote 上送这首歌的封面(浏览器网页播放器也会给——例如 Arc 播
// Apple Music 网页版时能读到跟这首歌逐字节对应的封面)。App 换歌时把它写进当前封面文件,
// 引擎从那里取(见 appPlaybackArtwork)。
//
// 举例(Michael Jackson《Workin' Day and Night (Immortal Version)》,专辑《Immortal
// (Deluxe Edition) [Original Motion Picture Soundtrack]》):网易云自己搜到的封面本来是
// 对的(albumScore=100,"Immortal"是本地专辑名的前缀),但这个分数没到 200 那道"精确对版"
// 的门槛,代码因此又去问了一次 QQ 兜底——而 QQ 自己这张专辑的记录本身就挂错了封面(挂成
// 《Michael: Songs From The Motion Picture》那张,25 首曲目全部同一个挂错的封面 URL),
// 代码对 QQ 的答案是无条件采用,于是把本来对的封面换成了错的。这类"专辑名文字对得上、
// 封面图本身对不上"的第三方数据错误,单靠文字匹配分数分不出来(见 enrich.go
// betterEnrichEntry 附近关于 QQ 封面兜底的一系列注释)。
//
// 设备直送的这份不一样:它就是"正在播的这首歌,这一刻,这个 App 自己吐出来的封面",不需要
// 靠任何文字匹配去猜是不是同一张专辑/同一次发行——身份从"什么时候读到的"直接保证,不是
// 靠内容比对出来的。所以拿到就直接用,不再跟网易云/Apple/QQ 三个源的猜测结果比较。
//
// 这张图像不像封面(太小、不是方形、播放器的内置占位图)由 App 判,不像的 App 按没有封面发(LyrimuseCore 的
// CoverArtReplacementGate.isUsableDeviceArtwork、KnownPlaceholderArtwork),这里不再判一遍。

// deviceArtworkDir 是设备直送封面落盘的目录,main.go 里跟 enrichPath/lyricsDir() 同批设置,
// 空串表示这条功能关闭(不落盘就不能生成 file:// URL,退回原有的网易云/Apple/QQ 检索链路)。
var deviceArtworkDir string

// deviceCoverURLIfFresh 是 resolveEnrichAsync/applyDeviceCoverUpgrade(enrich.go)共用的
// 入口:只在 isNewTrack 时才去取封面(读 App 写的当前封面文件,理由见 trackEnrichment 参数注释),
// 取到之后落盘,任何一步没成都返回空串——调用方据此照常退回原有的封面检索链路(网易云/Apple/QQ),
// 这不是错误,是"这一刻没能拿到设备封面"的正常结果。
//
// 这里只核自己解不解得开(格式、像素上限,见 decodeCoverImage):取色和清晰度比较都要解码。
func deviceCoverURLIfFresh(ctx context.Context, isNewTrack bool, bundleID, artist, title string) string {
	if !isNewTrack {
		return ""
	}
	data, mimeType, ok := fetchNowPlayingArtwork(ctx, bundleID, artist, title)
	if !ok {
		return ""
	}
	if _, err := decodeCoverImage(data); err != nil {
		return ""
	}
	url, ok := saveDeviceArtwork(data, mimeType)
	if !ok {
		return ""
	}
	return url
}

// lateDeviceCoverKey:首次解析开头没取到设备封面时挂在 ctx 上的这一首(见 withLateDeviceCover)。
type lateDeviceCoverKey struct{}

// lateDeviceCoverTrack:挂上时的这一首;known 时 pid / playSeq 是 App 那时报的这一次起播(appPlaybackTrackPlay)。
type lateDeviceCoverTrack struct {
	bundleID, artist, title string
	pid                     int
	playSeq                 int64
	known                   bool
}

// withLateDeviceCover:首次解析开头没取到设备封面时挂上这一首,收尾挑封面那一步(finishTrackEnrichment)再取一次。
// 播放器常常先报曲目、几百毫秒后才报封面,开头那一次取早了;收尾时离换歌已经几秒到二十几秒。见 03 章决策 44。
// 顺带记下 App 这时报的是哪一次起播:收尾时换成了同歌手同歌名的另一首(别的专辑、重新起播)就不取。
func withLateDeviceCover(ctx context.Context, bundleID, artist, title string) context.Context {
	t := lateDeviceCoverTrack{bundleID: bundleID, artist: artist, title: title}
	t.pid, t.playSeq, t.known = appPlaybackTrackPlay(bundleID, artist, title)
	return context.WithValue(ctx, lateDeviceCoverKey{}, t)
}

// lateDeviceCover:ctx 上挂着的就是 artist / title 这一首时,再取一次它的设备封面;没挂、挂的是别的歌、App 现在报的
// 已经不是这一首、或已经不是挂上时那一次起播,返回空。比对 artist / title 是因为同一个 ctx 可能被拿去解析别的写法。
// 取图前后各核一次起播:play_seq 只增不减,取到的图属于取完时那一次起播之前的话,取完那一次核得出来。
func lateDeviceCover(ctx context.Context, artist, title string) string {
	t, ok := ctx.Value(lateDeviceCoverKey{}).(lateDeviceCoverTrack)
	if !ok || !t.is(artist, title) || !t.samePlay() {
		return ""
	}
	url := deviceCoverURLIfFresh(ctx, true, t.bundleID, t.artist, t.title)
	if url == "" || !t.samePlay() {
		return ""
	}
	return url
}

// is:artist / title 就是挂上的这一首。收尾那一步拿到的是转过简体、折过引号和全角的查询写法(searchQueryFields),
// 两种写法都认。
func (t lateDeviceCoverTrack) is(artist, title string) bool {
	if t.artist == artist && t.title == title {
		return true
	}
	qa, qt, _ := searchQueryFields(t.artist, t.title, "")
	return qa == artist && qt == title
}

// samePlay:App 此刻报的还是挂上时那一次起播。挂上时没认出是哪一次(App 状态还没跟上)的不核。
func (t lateDeviceCoverTrack) samePlay() bool {
	if !t.known {
		return true
	}
	pid, seq, ok := appPlaybackTrackPlay(t.bundleID, t.artist, t.title)
	return ok && pid == t.pid && seq == t.playSeq
}

// videoFrameURLIfFresh:App 交来的这一首的视频帧落盘,返回 file:// 地址;没有、或者落不了盘返回空串。见 03 章决策 39。
func videoFrameURLIfFresh(bundleID, artist, title string) string {
	data, mimeType, ok := appPlaybackVideoFrame(bundleID, artist, title)
	if !ok {
		return ""
	}
	url, ok := saveDeviceArtwork(data, mimeType)
	if !ok {
		return ""
	}
	return url
}

// storeVideoFrame:把视频帧记进条目的 VideoFrameURL。条目还不在、还是提前提交的那份、已经是这张时不写。返回写没写。
func storeVideoFrame(key, url string) bool {
	enrichMu.Lock()
	e, ok := enrichCache.get(key)
	if !ok || enrichProvisional[key] || e.VideoFrameURL == url {
		enrichMu.Unlock()
		return false
	}
	e.VideoFrameURL = url
	enrichCache.set(key, e)
	enrichDirty = true
	enrichMu.Unlock()
	requestEnrichSaveFor(key)
	return true
}

// noteVideoFrame:取一次 App 交来的视频帧,记进条目。返回记没记。
func noteVideoFrame(key, bundleID, artist, title string) bool {
	url := videoFrameURLIfFresh(bundleID, artist, title)
	return url != "" && storeVideoFrame(key, url)
}

// settleVideoFrame:首次解析时条目还没落盘,按 deviceCoverSettleDelays 各取一次视频帧,记上就停。
func settleVideoFrame(ctx context.Context, key, bundleID, artist, title string) {
	for _, d := range deviceCoverSettleDelays {
		select {
		case <-ctx.Done():
			return
		case <-time.After(d):
		}
		if noteVideoFrame(key, bundleID, artist, title) {
			return
		}
	}
}

// saveDeviceArtwork 把设备封面字节写到本地,返回 Swift 侧能直接加载的
// file:// URL。文件名按内容 sha256 的前 8 字节命名——同一张封面图(哪怕来自不同曲目、
// 不同次播放)只落一份盘,而且天然幂等:同一张图重复保存不会重复写盘(先 Stat 一次)。
func saveDeviceArtwork(data []byte, mimeType string) (string, bool) {
	if deviceArtworkDir == "" {
		return "", false
	}
	ext := ".jpg"
	if mimeType == "image/png" {
		ext = ".png"
	}
	sum := sha256.Sum256(data)
	path := filepath.Join(deviceArtworkDir, hex.EncodeToString(sum[:8])+ext)
	if _, err := os.Stat(path); err == nil {
		// 刷新修改时间:清理按它判这张图多久没用过(deviceartworkprune.go)。
		now := time.Now()
		_ = os.Chtimes(path, now, now)
		return "file://" + path, true
	}
	if err := os.MkdirAll(deviceArtworkDir, 0o755); err != nil {
		noteFileErr("mkdir", deviceArtworkDir, err)
		return "", false
	}
	// 原子写:「文件已经在就直接复用」,写到一半被杀(引擎一天重启十几次)留下的半截文件之后会一直被当成
	// 这张图,App 显示残图、中继补传把残图按完整的 sha 传上去。
	if err := writeFileAtomic(path, data); err != nil {
		return "", false
	}
	return "file://" + path, true
}

// localDeviceArtworkURL:别的数据目录写下的设备封面地址(旧版本的 ~/.config/lyrimuse/artwork/、别的机器导出的备份),同名文件在本机
// deviceArtworkDir 里有就换成本机的地址;不是设备封面、本来就是本机的、本机没有那张图的原样返回(没有的交给 deviceArtworkMissing 那条路清)。
// 文件按内容 sha 命名,同名就是同一张图。
func localDeviceArtworkURL(url string) string {
	_, path, ok := deviceArtworkRef(url)
	if !ok || deviceArtworkDir == "" || filepath.Dir(path) == deviceArtworkDir {
		return url
	}
	local := filepath.Join(deviceArtworkDir, filepath.Base(path))
	if _, err := os.Stat(local); err != nil {
		return url
	}
	return deviceArtworkURLPrefix + local
}
