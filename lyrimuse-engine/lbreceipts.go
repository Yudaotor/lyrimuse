package main

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
	"sync"
	"time"
)

// ListenBrainz 回执:引擎 → App 的状态文件(lyrimuse-lb-receipts.json)。两样东西:
//   - now_playing:本机这一首最近一次 playing_now 的回执。提交带 `return_msid=true`,LB 回这一串原样标签的
//     `recording_msid`;上报时带了 `recording_mbid`(18 章决策 15 那条窄路径)也一并记下。App 在 ListenBrainz 上喜欢这一首时
//     先用它们。只记 Mac 本机的正在播放,桥接 iPhone 那一路不记。
//   - last_listen:最近一次交成功的完成收听(活路径、退出补交、待重发队列、桥接都算)。App 看到它变了,约 10 秒后提前拉一次统计。
//
// 形状两边一起改,App 侧在 Core ListenBrainzReceipts。见 12 章决策 127。

const lbReceiptsSchema = 1

type lbNowPlayingReceipt struct {
	Artist        string `json:"artist"`
	Title         string `json:"title"`
	Album         string `json:"album,omitempty"`
	RecordingMSID string `json:"recording_msid,omitempty"`
	RecordingMBID string `json:"recording_mbid,omitempty"`
	At            int64  `json:"at"`
}

type lbListenReceipt struct {
	Artist      string `json:"artist"`
	Title       string `json:"title"`
	ListenedAt  int64  `json:"listened_at"`
	SubmittedAt int64  `json:"submitted_at"`
}

type lbReceiptsFile struct {
	Schema     int                  `json:"schema"`
	NowPlaying *lbNowPlayingReceipt `json:"now_playing,omitempty"`
	LastListen *lbListenReceipt     `json:"last_listen,omitempty"`
}

var (
	lbReceiptsMu   sync.Mutex
	lbReceiptsPath string // 空 = 不落盘(单测、子命令)
	lbReceipts     lbReceiptsFile
	// lbAnnounceSeq:本机 playing_now 每发一次加一。回执晚到、这期间又发过下一首时按它丢掉,不拿旧歌盖新歌。
	lbAnnounceSeq uint64
)

// setLBReceiptsPath 登记回执文件的路径。上一次运行留下的那份照留:msid 只跟标签有关,跟进程无关。
func setLBReceiptsPath(path string) {
	lbReceiptsMu.Lock()
	defer lbReceiptsMu.Unlock()
	lbReceiptsPath = path
	lbReceipts = lbReceiptsFile{Schema: lbReceiptsSchema}
	if path == "" {
		return
	}
	b, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var f lbReceiptsFile
	if json.Unmarshal(b, &f) == nil && f.Schema == lbReceiptsSchema {
		lbReceipts = f
	}
}

// nextLBAnnounceSeq:本机发一条 playing_now 之前取号。
func nextLBAnnounceSeq() uint64 {
	lbReceiptsMu.Lock()
	defer lbReceiptsMu.Unlock()
	lbAnnounceSeq++
	return lbAnnounceSeq
}

// noteLBNowPlayingReceipt:序号 seq 那一次本机 playing_now 成功了。回执里没有 msid、上报时也没带 mbid 不写;seq 不是最新一次
// (晚到的旧回执)不写。返回写没写。
func noteLBNowPlayingReceipt(seq uint64, meta lbTrackMeta, msid string) bool {
	msid = strings.TrimSpace(msid)
	mbid, _ := meta.AdditionalInfo["recording_mbid"].(string)
	mbid = strings.TrimSpace(mbid)
	if msid == "" && mbid == "" {
		return false
	}
	lbReceiptsMu.Lock()
	defer lbReceiptsMu.Unlock()
	if seq != lbAnnounceSeq {
		return false
	}
	next := &lbNowPlayingReceipt{Artist: meta.ArtistName, Title: meta.TrackName, Album: meta.ReleaseName,
		RecordingMSID: msid, RecordingMBID: mbid, At: time.Now().Unix()}
	if cur := lbReceipts.NowPlaying; cur != nil && cur.Artist == next.Artist && cur.Title == next.Title &&
		cur.Album == next.Album && cur.RecordingMSID == next.RecordingMSID && cur.RecordingMBID == next.RecordingMBID {
		return false
	}
	lbReceipts.NowPlaying = next
	return writeLBReceiptsLocked()
}

// noteLBListenSubmitted:一条完成收听交成功了。
func noteLBListenSubmitted(meta lbTrackMeta, listenedAt int64) {
	lbReceiptsMu.Lock()
	defer lbReceiptsMu.Unlock()
	lbReceipts.LastListen = &lbListenReceipt{Artist: meta.ArtistName, Title: meta.TrackName, ListenedAt: listenedAt,
		SubmittedAt: time.Now().Unix()}
	writeLBReceiptsLocked()
}

func writeLBReceiptsLocked() bool {
	if lbReceiptsPath == "" {
		return false
	}
	lbReceipts.Schema = lbReceiptsSchema
	b, err := json.Marshal(lbReceipts)
	if err != nil {
		return false
	}
	return writeFileAtomic(lbReceiptsPath, b) == nil
}

// parseLBSubmitReceipt 取 submit-listens 回包里的 `recording_msid`(只有带 `return_msid=true` 的 playing_now 才有)。
func parseLBSubmitReceipt(body []byte) string {
	body = bytes.TrimSpace(body)
	if len(body) == 0 {
		return ""
	}
	var r struct {
		RecordingMSID string `json:"recording_msid"`
	}
	if json.Unmarshal(body, &r) != nil {
		return ""
	}
	return strings.TrimSpace(r.RecordingMSID)
}
