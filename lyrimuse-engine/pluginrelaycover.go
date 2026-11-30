package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// 自定义歌词来源交的封面推给网页时不发那个地址:引擎经交它的来源的出口取下(pluginCoverBytes,跟 App 显示它时同一条路,
// 取到的字节写进同一份 `lyrimuse-plugin-covers/<插件 id>/<键>.img`,那里已有就不再取),传到中继的 `/artwork/<sha>`
// (跟设备封面同一套内容寻址的托管,artworkrelay.go),网页拿中继上的地址。传上去之前推空串,网页走它自己的兜底。
// 交给 ListenBrainz 的那份不带这张封面(lb.go)。见 09 章决策 502。

// pluginRelayRef:一张插件封面在中继上的身份(内容 sha256 前 8 字节)和地址后缀。
type pluginRelayRef struct {
	sha, ext string
}

var pluginRelayCovers = struct {
	mu sync.Mutex
	// refs:封面地址 → 取下来的那份图的身份。中继上有没有这张看 artworkUploaded[sha]。
	refs      map[string]pluginRelayRef
	inflight  map[string]bool
	nextRetry map[string]time.Time
}{refs: map[string]pluginRelayRef{}, inflight: map[string]bool{}, nextRetry: map[string]time.Time{}}

// errPluginRelayCoverUnusable:取到的不是 jpg / png(中继和网页只认这两种),换一次不会变。
var errPluginRelayCoverUnusable = errors.New("plugin cover is not a jpeg or png")

// relayPluginCoverURL:source 交的封面 coverURL 推给网页时用的地址。中继上已经有这张时是中继上的地址;还没有时排一次
// 取图加上传、这一拍返回空串;没配中继、来源名不合规时一直是空串。不会返回 coverURL 本身。
func relayPluginCoverURL(coverURL, source string) string {
	if !artworkRelayConfigured() || pluginCoverSourceDir(source) == "" {
		return ""
	}
	pluginRelayCovers.mu.Lock()
	ref, known := pluginRelayCovers.refs[coverURL]
	pluginRelayCovers.mu.Unlock()
	if known {
		artworkMu.Lock()
		uploaded := artworkUploaded[ref.sha]
		artworkMu.Unlock()
		if uploaded {
			return artworkPublicURL(ref.sha, ref.ext)
		}
	}
	schedulePluginRelayCover(coverURL, source)
	return ""
}

// schedulePluginRelayCover 起一个后台的取图加上传。调用方每次推送都会走到,这里同一个地址同时只有一个在飞,失败的进冷却。
func schedulePluginRelayCover(coverURL, source string) {
	now := time.Now()
	if relayQuotaPaused(now) {
		return
	}
	pluginRelayCovers.mu.Lock()
	if pluginRelayCovers.inflight[coverURL] || now.Before(pluginRelayCovers.nextRetry[coverURL]) {
		pluginRelayCovers.mu.Unlock()
		return
	}
	pluginRelayCovers.inflight[coverURL] = true
	pluginRelayCovers.mu.Unlock()
	artworkMu.Lock()
	ctx := artworkUploadCtx
	artworkMu.Unlock()
	base, token, gen := artworkRelayTargetGen()

	artworkUploads.Add(1)
	go func() {
		defer artworkUploads.Done()
		ref, err := uploadPluginRelayCover(ctx, base, token, coverURL, source)
		current := artworkRelayGenNow() == gen
		pluginRelayCovers.mu.Lock()
		delete(pluginRelayCovers.inflight, coverURL)
		switch {
		case !current:
		case err == nil:
			pluginRelayCovers.refs[coverURL] = ref
		case errors.Is(err, errPluginRelayCoverUnusable), errors.Is(err, errArtworkTooLarge):
			pluginRelayCovers.nextRetry[coverURL] = time.Now().Add(artworkTooLargeRetryAfter)
		default:
			pluginRelayCovers.nextRetry[coverURL] = time.Now().Add(artworkUploadRetryAfter)
		}
		pluginRelayCovers.mu.Unlock()
		if !current {
			return
		}
		if err != nil {
			slog.Info("artwork relay: plugin cover not hosted", "source", source, "key", pluginCoverKey(coverURL), "err", err)
			return
		}
		artworkMu.Lock()
		artworkUploaded[ref.sha] = true
		artworkMu.Unlock()
		markArtworkConfirmedGen(ref.sha, gen)
	}()
}

// uploadPluginRelayCover 取到这张图(先看封面目录里已有的那份,没有再经来源的出口取、写进去),传到 base 那份中继。
func uploadPluginRelayCover(ctx context.Context, base, token, coverURL, source string) (pluginRelayRef, error) {
	data, err := pluginCoverForRelay(ctx, coverURL, source)
	if err != nil {
		return pluginRelayRef{}, err
	}
	var ext string
	switch http.DetectContentType(data) {
	case "image/jpeg":
		ext = ".jpg"
	case "image/png":
		ext = ".png"
	default:
		return pluginRelayRef{}, errPluginRelayCoverUnusable
	}
	sum := sha256.Sum256(data)
	ref := pluginRelayRef{sha: hex.EncodeToString(sum[:8]), ext: ext}
	artworkMu.Lock()
	uploaded := artworkUploaded[ref.sha]
	artworkMu.Unlock()
	if uploaded {
		return ref, nil
	}
	return ref, ensureArtworkUploadedWith(ctx, base, token, ref.sha, ref.ext, func() ([]byte, error) { return data, nil })
}

// pluginCoverForRelay:这张封面的字节。封面目录里已有就读它;没有就照 App 显示它时的规矩经来源的出口取(pluginCoverForApp,
// 标成后台:没人在看),取到写进封面目录,App 显示它时直接读这份。来源没登记着、地址不在它清单里、被冷却或额度挡下、
// 对方没答 200 时报错。
func pluginCoverForRelay(ctx context.Context, coverURL, source string) ([]byte, error) {
	dir := pluginCoverSourceDir(source)
	img := filepath.Join(dir, pluginCoverKey(coverURL)+".img")
	if data, err := os.ReadFile(img); err == nil && len(data) > 0 {
		return data, nil
	}
	data := pluginCoverForApp(withBackgroundOutbound(ctx), coverURL, source)
	if data == nil {
		return nil, errors.New("plugin cover not fetched")
	}
	noteFileErr("mkdir", dir, os.MkdirAll(dir, 0o700))
	noteFileErr("write", img, writeFileAtomicUnlogged(img, data))
	return data, nil
}
