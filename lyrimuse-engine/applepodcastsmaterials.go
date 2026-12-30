package main

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	neturl "net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 给「播客」单集的文字稿对时用的两份材料:Apple 给原版音频做的指纹(`.shazamsignature`),和这一次放的整份音频。
// 文字稿的时间轴是原版音频的,动态插播广告的单集放出来的声音跟它差几十秒;App 拿这两份在本机比出播放位置的哪一段差多少
// (`PodcastTimeline`)。
//
//   - 指纹跟文字稿一起落在资源目录 `Library/Cache/Assets/ShazamSignatures/…/transcript_<id>.ttml-<id>.shazamsignature`,
//     磁盘紧时系统几分钟内就清掉,所以跟文字稿一起拷走;
//   - 音频:在线放的是 `Library/Cache/Assets/StreamedMedia/<媒体地址的 md5>.<扩展名>`,下载过的由资料库的 ZLOCALURL 指到。
//     App 请求里带 `align` 才拷。
//
// 都用 `cp -c` 克隆到缓存目录的 podcastAlignDirName 下,只留当前这一集。音频 App 算完就删;指纹留到换集,
// 中途重启时「播客」那边多半已经清掉、没处再拷。只读「播客」的文件。见 02 章决策 453。

const (
	podcastAlignDirName       = "podcast-align"
	podcastSignatureExtension = ".shazamsignature"
)

var (
	applePodcastsCacheDirOverride   string
	applePodcastsLibraryDirOverride string
	podcastAlignDir                 string
)

// applePodcastsCacheDir 是「播客」Group Container 里的缓存目录;没授权时为 ""。
func applePodcastsCacheDir() string {
	if applePodcastsCacheDirOverride != "" {
		return applePodcastsCacheDirOverride
	}
	return otherAppContainer(homeSubdir("Library/Group Containers/" + applePodcastsGroupContainerID + "/Library/Cache"))
}

// applePodcastsLibraryDir 是放资料库 MTLibrary.sqlite 的目录;没授权时为 ""。
func applePodcastsLibraryDir() string {
	if applePodcastsLibraryDirOverride != "" {
		return applePodcastsLibraryDirOverride
	}
	return otherAppContainer(homeSubdir("Library/Group Containers/" + applePodcastsGroupContainerID + "/Documents"))
}

// podcastMaterials 是一集的两份材料:podcastAlignDir 里的文件名,还没有的为 ""。
type podcastMaterials struct {
	signature  string
	audio      string
	audioBytes int64
	// audioExact:这份音频确实是这一集的(媒体地址或下载路径对得上);false 是猜的「最近落下的那份」。
	audioExact bool
}

// podcastMaterialsFinder 只管一集:查过的音频位置记着,不重复查资料库。
type podcastMaterialsFinder struct {
	episode  string
	lookedUp bool
	media    podcastMediaLocation
}

// find 把还缺的材料克隆过来。找不到的留空,调用方过一会儿再来。
func (f *podcastMaterialsFinder) find(have podcastMaterials, withAudio bool) podcastMaterials {
	cache := applePodcastsCacheDir()
	if cache == "" || podcastAlignDir == "" {
		return have
	}
	// 音频 App 算完会删,删掉的重新拷。
	if !podcastMaterialExists(have.signature) {
		have.signature = ""
	}
	if !podcastMaterialExists(have.audio) {
		have.audio, have.audioBytes, have.audioExact = "", 0, false
	}
	if name := f.episode + podcastSignatureExtension; have.signature == "" && podcastMaterialExists(name) {
		have.signature = name
	}
	if have.signature == "" {
		src := findPodcastFile(filepath.Join(cache, "Assets", "ShazamSignatures"), func(name string) bool {
			return isPodcastSignatureName(name, f.episode)
		})
		if src != "" {
			have.signature, _ = clonePodcastMaterial(src, f.episode+podcastSignatureExtension)
		}
	}
	if withAudio && have.audio == "" {
		if !f.lookedUp {
			f.media, f.lookedUp = lookUpPodcastMedia(applePodcastsLibraryDir(), f.episode), true
		}
		src, exact := f.media.file(cache)
		// 猜的那份让给手里开着的:这一集的音频被「播客」删掉了,目录里最近的一份是别的单集。
		var name string
		var size int64
		held := false
		if !exact {
			name, size, held = podcastStream.audio(f.episode)
		}
		if held {
			have.audio, have.audioBytes, have.audioExact = name, size, name != ""
		} else if src != "" {
			have.audio, have.audioBytes = clonePodcastMaterial(src, f.episode+podcastAudioExt(src))
			have.audioExact = exact && have.audio != ""
		}
	}
	return have
}

// isPodcastSignatureName:这个文件名是不是这一集的指纹。写法跟文字稿一样有两种。
func isPodcastSignatureName(name, episode string) bool {
	base, ok := strings.CutSuffix(name, podcastSignatureExtension)
	return ok && (base == episode || base == "transcript_"+episode || base == "transcript_"+episode+".ttml" ||
		base == "transcript_"+episode+".ttml-"+episode)
}

func podcastMaterialExists(name string) bool {
	if name == "" {
		return false
	}
	_, err := os.Stat(filepath.Join(podcastAlignDir, name))
	return err == nil
}

// podcastMediaLocation 是资料库里这一集的媒体地址和本机文件(下载过才有)。两个都空:从节目页直接点开的单集,资料库可能只有一行空壳。
type podcastMediaLocation struct {
	remote string
	local  string
}

// file 是这一集此刻在本机的整份音频,没有为 "";exact 是能不能确定就是这一集的。下载过的优先:放的就是它。没有媒体地址时给最近落下的那份,是不是这一集由 App
// 按长度核。边下边放时的半份在「播客」自己的临时目录里,下全了才挪进 StreamedMedia,所以这里拿到的都是整份。
func (m podcastMediaLocation) file(cache string) (path string, exact bool) {
	if u, err := neturl.Parse(m.local); err == nil && u.Scheme == "file" {
		if info, err := os.Stat(u.Path); err == nil && info.Mode().IsRegular() && containerDataRoot(u.Path) == containerDataRoot(cache) {
			return u.Path, true
		}
	}
	dir := filepath.Join(cache, "Assets", "StreamedMedia")
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", false
	}
	sum := md5.Sum([]byte(m.remote))
	stem := hex.EncodeToString(sum[:])
	var newest string
	var newestAt time.Time
	for _, e := range entries {
		if !e.Type().IsRegular() || filepath.Ext(e.Name()) == "" {
			continue
		}
		if m.remote != "" {
			if strings.TrimSuffix(e.Name(), filepath.Ext(e.Name())) == stem {
				return filepath.Join(dir, e.Name()), true
			}
			continue
		}
		if info, err := e.Info(); err == nil && info.ModTime().After(newestAt) {
			newest, newestAt = filepath.Join(dir, e.Name()), info.ModTime()
		}
	}
	return newest, false
}

// lookUpPodcastMedia 查资料库里这一集的媒体地址。库连同 -wal 克隆到临时目录再查,不在「播客」的目录里开连接。
func lookUpPodcastMedia(dir, episode string) (media podcastMediaLocation) {
	if dir == "" {
		return media
	}
	tmp, err := os.MkdirTemp("", "lyrimuse-podcast-library-")
	if err != nil {
		return media
	}
	defer os.RemoveAll(tmp)
	const name = "MTLibrary.sqlite"
	for _, suffix := range []string{"", "-wal"} {
		src := filepath.Join(dir, name+suffix)
		if _, err := os.Stat(src); err != nil {
			if suffix == "" {
				return media
			}
			continue
		}
		if clonePodcastFile(src, filepath.Join(tmp, name+suffix)) != nil {
			return media
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), podcastTranscriptQueryTimeout)
	defer cancel()
	sql := "SELECT IFNULL(m.ZREMOTEURL, '') AS remote, IFNULL(m.ZLOCALURL, '') AS local FROM ZMTEPISODE e " +
		"JOIN ZMTMEDIAENCLOSURE m ON m.ZEPISODE = e.Z_PK WHERE e.ZSTORETRACKID = " + episode +
		" ORDER BY m.ZLOCALURL IS NULL, m.Z_PK = e.ZCURRENTMEDIAENCLOSURE DESC LIMIT 1"
	uri := (&neturl.URL{Scheme: "file", Path: filepath.Join(tmp, name), RawQuery: "mode=rw"}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, sql).Output()
	if err != nil {
		return media
	}
	var rows []struct {
		Remote string `json:"remote"`
		Local  string `json:"local"`
	}
	if json.Unmarshal(out, &rows) != nil || len(rows) == 0 {
		return media
	}
	return podcastMediaLocation{remote: rows[0].Remote, local: rows[0].Local}
}

// findPodcastFile 在目录里往下找第一个名字对得上的文件。
func findPodcastFile(dir string, match func(name string) bool) string {
	var found string
	_ = filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if errors.Is(err, fs.ErrPermission) {
				noteFileErr("read", p, err)
			}
			return nil
		}
		if !d.IsDir() && match(d.Name()) {
			found = p
			return fs.SkipAll
		}
		return nil
	})
	return found
}

// clonePodcastMaterial 把一份材料克隆进 podcastAlignDir,返回文件名和大小;失败为 ""。先写临时名再改名,App 看不到半份。
func clonePodcastMaterial(src, name string) (string, int64) {
	return storePodcastMaterial(name, func(tmp string) error { return clonePodcastFile(src, tmp) })
}

func podcastAudioExt(path string) string { return strings.ToLower(filepath.Ext(path)) }

func storePodcastMaterial(name string, clone func(tmp string) error) (string, int64) {
	if err := os.MkdirAll(podcastAlignDir, 0o700); err != nil {
		noteFileErr("write", podcastAlignDir, err)
		return "", 0
	}
	tmp, dst := filepath.Join(podcastAlignDir, name+".part"), filepath.Join(podcastAlignDir, name)
	defer os.Remove(tmp)
	if clone(tmp) != nil {
		return "", 0
	}
	info, err := os.Stat(tmp)
	if err != nil || info.Size() == 0 {
		return "", 0
	}
	if err := os.Rename(tmp, dst); err != nil {
		noteFileErr("write", dst, err)
		return "", 0
	}
	return name, info.Size()
}

// clonePodcastFile:APFS 上是 clonefile,不占空间;别的卷退回整份复制。
func clonePodcastFile(src, dst string) error {
	if spawn.Command("/bin/cp", "-c", src, dst).Run() == nil {
		return nil
	}
	return copyPodcastCacheFile(src, dst)
}

// clearPodcastMaterials 删掉不是这一集的材料;episode 为 "" 时是启动,只清上一个进程留下的音频。
func clearPodcastMaterials(episode string) {
	if podcastAlignDir == "" {
		return
	}
	entries, err := os.ReadDir(podcastAlignDir)
	if err != nil {
		return
	}
	for _, e := range entries {
		id, _, _ := strings.Cut(e.Name(), ".")
		if episode == "" && filepath.Ext(e.Name()) == podcastSignatureExtension {
			continue
		}
		if !e.Type().IsRegular() || id == episode || !podcastEpisodeIDPattern.MatchString(id) {
			continue
		}
		path := filepath.Join(podcastAlignDir, e.Name())
		if err := os.Remove(path); err != nil {
			noteFileErr("remove", path, err)
		}
	}
}
