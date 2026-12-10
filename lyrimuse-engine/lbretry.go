package main

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"log/slog"
	"os"
	"strconv"
	"sync"
	"time"
)

// ---- ListenBrainz 待重发队列 ----
//
// Mac 本机的一次收听提交给 ListenBrainz 失败时,歌还在放就每拍重试;可一旦会话已经结束(换歌、放完),
// 就再没有人重试它了,这条收听从此只在 Last.fm 上有。这里把那种「会话已结束、又不是 LB 明确拒收」的
// 失败连同原样的载荷存下来,后台隔一阵重发,成功才移出。
//
// 重发安全:LB 的唯一索引是「用户 + 时间戳 + recording_msid」,msid 由曲名、歌手、专辑、音轨号、时长算出。所以上次其实已经送达、
// 只是回执超时的那种,重发也不会多出一条——前提是载荷原样重发,时间戳和这几项一个字不动。
//
// 队列文件跟着收听一起写,不走 features 开关:它只在 LB 那一路失败时才有内容,常态为空。

const (
	lbRetryInterval = 5 * time.Minute // 两轮重发之间隔多久
	lbRetryMaxItems = 1000            // 保险丝:再多就把最老的挪进留档(keepUnsentLBListen;正常一年也攒不到这么多)
)

// lbRetryItem 是一条等着重发的完成收听。Meta 就是当初 submit 的那份载荷。
type lbRetryItem struct {
	ListenedAt int64       `json:"listened_at"`
	Meta       lbTrackMeta `json:"meta"`
	QueuedAt   int64       `json:"queued_at"`
}

// key 是队列里的去重口径:时间戳 + 曲名(同一次收听不排两份;LB 服务端认的是时间戳 + msid)。
func (it lbRetryItem) key() string {
	return strconv.FormatInt(it.ListenedAt, 10) + "|" + it.Meta.TrackName
}

var (
	lbRetryPath string
	lbRetryMu   sync.Mutex
)

func loadLBRetryLocked() []lbRetryItem {
	if lbRetryPath == "" {
		return nil
	}
	data, err := os.ReadFile(lbRetryPath)
	if err != nil {
		noteFileErr("read", lbRetryPath, err)
		return nil
	}
	var items []lbRetryItem
	if json.Unmarshal(data, &items) != nil {
		// 挪开再当空:原地当空的话,下一次入队会整份覆盖它,里面那些收听就静默没了。
		aside := lbRetryPath + ".corrupt-" + time.Now().Format("20060102-150405")
		if err := os.Rename(lbRetryPath, aside); err == nil {
			slog.Warn("lb retry: queue file unreadable, moved aside", "path", aside)
		} else {
			slog.Warn("lb retry: queue file unreadable, ignoring", "path", lbRetryPath, "err", err)
		}
		return nil
	}
	return items
}

func saveLBRetryLocked(items []lbRetryItem) {
	if lbRetryPath == "" {
		return
	}
	if len(items) == 0 {
		_ = os.Remove(lbRetryPath)
		return
	}
	data, err := json.Marshal(items)
	if err != nil {
		return
	}
	if err := writeFileAtomic(lbRetryPath, data); err != nil {
		slog.Error("lb retry: save failed", "err", err)
	}
}

// enqueueLBRetry 记下一条要重发的收听。同一时间戳同一首歌已经在队列里就不重复记。
func enqueueLBRetry(listenedAt int64, meta lbTrackMeta) {
	if listenedAt <= 0 {
		return
	}
	meta = lbRetryMeta(meta)
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	items := loadLBRetryLocked()
	for _, it := range items {
		if it.key() == (lbRetryItem{ListenedAt: listenedAt, Meta: meta}).key() {
			return
		}
	}
	items = append(items, lbRetryItem{ListenedAt: listenedAt, Meta: meta, QueuedAt: time.Now().Unix()})
	if len(items) > lbRetryMaxItems {
		for _, it := range items[:len(items)-lbRetryMaxItems] {
			keepUnsentLBListen(it.ListenedAt, it.Meta, "queue_full")
		}
		items = items[len(items)-lbRetryMaxItems:]
	}
	saveLBRetryLocked(items)
	log.Printf("lb retry: queued %q - %q (listened_at=%d), %d waiting", meta.ArtistName, meta.TrackName, listenedAt, len(items))
}

// lbRetryMeta:进队列的那份载荷去掉歌词字段(完成收听本来就不带歌词,submit 发 single 时也会剥)。
// 不剥的话每条最多多带几 KB,上限 1000 条时队列文件几 MB、每次入队整份重写。拷一份,不动调用方的 map。
func lbRetryMeta(meta lbTrackMeta) lbTrackMeta {
	if len(meta.AdditionalInfo) == 0 {
		return meta
	}
	info := make(map[string]any, len(meta.AdditionalInfo))
	for k, v := range meta.AdditionalInfo {
		switch k {
		case "lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc":
			continue
		}
		info[k] = v
	}
	meta.AdditionalInfo = info
	return meta
}

// dropLBRetryTimestamps 把这些收听时刻从待重发队列里拿掉(dismiss-listen、delete-listen 用),返回拿掉几条。
// 常驻进程这一轮已经读进内存的那几条由 processLBRetry 交之前核对 "bd" 挡住。
func dropLBRetryTimestamps(drop map[int64]bool) int {
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	items := loadLBRetryLocked()
	kept := items[:0]
	for _, it := range items {
		if !drop[it.ListenedAt] {
			kept = append(kept, it)
		}
	}
	removed := len(items) - len(kept)
	if removed > 0 {
		saveLBRetryLocked(kept)
	}
	return removed
}

// lbRetrySubmitter 是重发时用的提交函数(生产是 lbClient.submit,测试注入假的)。
type lbRetrySubmitter func(ctx context.Context, listenedAt int64, meta lbTrackMeta) error

// processLBRetry 按入队顺序重发一轮:成功或被 LB 明确拒收(4xx,重发多少次都一样)就移出,
// 瞬时失败就停下、留到下一轮。用户在 ListenBrainz 待补清单里删掉的("bd")不交、移出。返回这一轮送达的条数。
func processLBRetry(ctx context.Context, submit lbRetrySubmitter) int {
	lbRetryMu.Lock()
	items := loadLBRetryLocked()
	lbRetryMu.Unlock()
	if len(items) == 0 {
		return 0
	}
	dismissed := foldListenLog(readListenLog()).lbDismissed
	done := map[string]bool{}
	sent := 0
	for _, it := range items {
		if ctx.Err() != nil {
			break
		}
		if dismissed[it.ListenedAt] {
			done[it.key()] = true
			log.Printf("lb retry: dropping %q - %q, removed from the ListenBrainz backfill list", it.Meta.ArtistName, it.Meta.TrackName)
			continue
		}
		err := submit(ctx, it.ListenedAt, it.Meta)
		if err == nil {
			done[it.key()] = true
			sent++
			log.Printf("lb retry: listen recorded %q - %q (listened_at=%d)", it.Meta.ArtistName, it.Meta.TrackName, it.ListenedAt)
			continue
		}
		if errors.Is(err, errListenRejected) {
			done[it.key()] = true
			keepUnsentLBListen(it.ListenedAt, it.Meta, "rejected")
			log.Printf("lb retry: dropping rejected listen %q - %q: %v", it.Meta.ArtistName, it.Meta.TrackName, err)
			continue
		}
		slog.Info("lb retry: still failing, will try again later", "err", err, "waiting", len(items)-len(done))
		break
	}
	if len(done) == 0 {
		return 0
	}
	// 重新读一遍再删:重发这段时间主循环可能又追加了新条目。
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	cur := loadLBRetryLocked()
	kept := cur[:0]
	for _, it := range cur {
		if !done[it.key()] {
			kept = append(kept, it)
		}
	}
	saveLBRetryLocked(kept)
	return sent
}

// startLBRetryLoop 后台常驻:启动后先等一轮,之后每 lbRetryInterval 重发一次。LB 还在 429 冷却时
// submit 自己会直接跳过(返回瞬时错误),这里不用另外判断。
func startLBRetryLoop(ctx context.Context, lb *lbClient) {
	t := time.NewTicker(lbRetryInterval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			// 这一刻没有令牌:整轮跳过、条目留着。submit 在没令牌时当「这条路不存在」直接返回 nil,
			// 交给它的话队列会把每条都当成送达移出去。
			if lb.apiToken() == "" && !lb.dryRun {
				continue
			}
			// 「提交收听到 ListenBrainz」关着:同样整轮跳过,打开后下一轮接着发。
			if lbSubmitPaused() {
				continue
			}
			processLBRetry(ctx, func(ctx context.Context, listenedAt int64, meta lbTrackMeta) error {
				return lb.submit(ctx, "single", listenedAt, meta)
			})
			refillLBRetryFromUnsent(lbRetryRefillBatch)
		}
	}
}
