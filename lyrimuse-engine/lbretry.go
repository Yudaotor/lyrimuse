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
// 只是回执超时的那种,重发也不会多出一条——前提是载荷原样重发,时间戳和这几项一个字不动。写法是发送时才套的,所以发过、
// 结果不明的那份另存在 Sent 里,重发原样用它;确定没送达的没有 Sent,照当时的匹配模式重新改写(lbsentpayload.go)。
//
// 队列文件跟着收听一起写,不走 features 开关:它只在 LB 那一路失败时才有内容,常态为空。

const (
	lbRetryInterval = 5 * time.Minute // 两轮重发之间隔多久
	lbRetryMaxItems = 1000            // 保险丝:再多就把最老的挪进留档(keepUnsentLBListen;正常一年也攒不到这么多)
)

// lbRetryItem 是一条等着重发的完成收听。Meta 是没改写过的载荷;Sent 是真正发出去、结果不明的那份,没有时不写这个键。
type lbRetryItem struct {
	ListenedAt int64        `json:"listened_at"`
	Meta       lbTrackMeta  `json:"meta"`
	Sent       *lbTrackMeta `json:"sent,omitempty"`
	QueuedAt   int64        `json:"queued_at"`
}

// payload 是重发时交给 submit 的载荷:Meta 带上 Sent。这一轮新记下、撤掉的 Sent 当场写回队列文件,重发途中进程退出了,
// 下次启动照样认得。
func (it lbRetryItem) payload() lbTrackMeta {
	m := it.Meta
	m.sent = &lbSentPayload{listenedAt: it.ListenedAt, meta: it.Sent, persist: func(sent *lbTrackMeta) { setLBRetrySent(it.key(), sent) }}
	return m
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

// setLBRetrySent 改队列里一条的 Sent;这一条已经不在队列里时什么都不做。
func setLBRetrySent(key string, sent *lbTrackMeta) {
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	items := loadLBRetryLocked()
	for i := range items {
		if items[i].key() == key {
			items[i].Sent = sent
			saveLBRetryLocked(items)
			return
		}
	}
}

// lbSentOf:meta 上记着的、listenedAt 这次收听发过的那份载荷,没有时为 nil。
func lbSentOf(listenedAt int64, meta lbTrackMeta) *lbTrackMeta {
	sent, ok := meta.sent.load(listenedAt)
	if !ok {
		return nil
	}
	return &sent
}

// enqueueLBRetry 记下一条要重发的收听。同一时间戳同一首歌已经在队列里就不重复记。
func enqueueLBRetry(listenedAt int64, meta lbTrackMeta) {
	if listenedAt <= 0 {
		return
	}
	sent := lbSentOf(listenedAt, meta)
	meta = lbRetryMeta(meta)
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	items := loadLBRetryLocked()
	for _, it := range items {
		if it.key() == (lbRetryItem{ListenedAt: listenedAt, Meta: meta}).key() {
			return
		}
	}
	items = append(items, lbRetryItem{ListenedAt: listenedAt, Meta: meta, Sent: sent, QueuedAt: time.Now().Unix()})
	if len(items) > lbRetryMaxItems {
		for _, it := range items[:len(items)-lbRetryMaxItems] {
			keepUnsentLBListen(it.ListenedAt, it.payload(), "queue_full")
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
	var sentAt []int64
	for _, it := range items {
		if ctx.Err() != nil {
			break
		}
		if dismissed[it.ListenedAt] {
			done[it.key()] = true
			log.Printf("lb retry: dropping %q - %q, removed from the ListenBrainz backfill list", it.Meta.ArtistName, it.Meta.TrackName)
			continue
		}
		err := submit(ctx, it.ListenedAt, it.payload())
		if err == nil {
			done[it.key()] = true
			sent++
			sentAt = append(sentAt, it.ListenedAt)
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
	markLBRetryDelivered(sentAt)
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

// markLBRetryDelivered:重发送达的这几条,本地收听日志里记过、还没标 ListenBrainz 已有的,补一行 "b"
// (同 noteLBAccepted),不然它们出了重发队列还挂在 ListenBrainz 待补清单上,补交时再查一遍、交一遍。
func markLBRetryDelivered(sentAt []int64) {
	if len(sentAt) == 0 {
		return
	}
	f := foldListenLog(readListenLog())
	var mark []listenLogLine
	for _, uts := range sentAt {
		if _, ok := f.listens[uts]; ok && !f.lbDone[uts] {
			mark = append(mark, listenLogLine{UTS: uts})
		}
	}
	if len(mark) == 0 {
		return
	}
	if err := markLBBackfilled(mark, "b"); err != nil {
		warnf("lb retry: cannot mark delivered listens in the listen log: %v", err)
	}
}

// errLBNotSent:submit 没报错、却没真的交给 ListenBrainz(这一刻没有令牌,或 -dry-run 只打了日志)。
// 刻意**不**包 errListenRejected:调用方按瞬时失败处理,条目留着下一轮再交。
var errLBNotSent = errors.New("listenbrainz: not sent (no token or dry run)")

// lbSubmitDelivered 是给「后台补发」用的 submit:submit 在没令牌 / dry-run 时返回 nil(对实时那一路是「这条路不存在」),
// 补发队列、桥接转发却会把 nil 当成送达移出或记成已转发——一轮里第一条发出去之后用户在设置里断开账号,剩下的就全丢了。
// 这里把「没真交出去」改成瞬时错误 errLBNotSent。
func lbSubmitDelivered(ctx context.Context, lb *lbClient, listenedAt int64, meta lbTrackMeta) error {
	if err := lb.submit(ctx, "single", listenedAt, meta); err != nil {
		return err
	}
	if !lbTookIt(lb) {
		return errLBNotSent
	}
	return nil
}

// startLBRetryLoop 后台常驻:启动后先等一轮,之后每 lbRetryInterval 重发一次。LB 还在 429 冷却时
// submit 自己会直接跳过(返回瞬时错误),这里不用另外判断。
func startLBRetryLoop(ctx context.Context, lb *lbClient) {
	t := newCadence(lbRetryInterval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			// 这一刻没有令牌:整轮跳过、条目留着。submit 在没令牌时当「这条路不存在」直接返回 nil,
			// 交给它的话队列会把每条都当成送达移出去。
			// -dry-run 同样跳过:submit 只打日志,交给它会把真实队列清空(lbSubmitDelivered 也会把它当瞬时失败停下)。
			if lb.apiToken() == "" || lb.dryRun {
				continue
			}
			// 「提交收听到 ListenBrainz」关着:同样整轮跳过,打开后下一轮接着发。
			if lbSubmitPaused() {
				continue
			}
			processLBRetry(ctx, func(ctx context.Context, listenedAt int64, meta lbTrackMeta) error {
				return lbSubmitDelivered(ctx, lb, listenedAt, meta)
			})
			refillLBRetryFromUnsent(lbRetryRefillBatch)
		}
	}
}
