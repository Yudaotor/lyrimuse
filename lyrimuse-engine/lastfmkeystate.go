package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"log/slog"
	"os"
	"sync"
	"time"
)

// ---- 每把 key 的状态:自带的优先,被拒了只读请求改用内置的 ----
//
// 用户自己填了 key 的,只读请求(不签名、不要 session)先用自己的;它被拒(classifyLastfmError 判成 key 被拒)之后
// lastfmKeyRecheck 之内改用内置 key,不对同一个请求先撞一次再重试。到点再让一次真实请求用回自己的 key,还被拒就再歇一轮。
// 写入签名用 session 换来时那把 key(config.lastfmWriterCreds),不在这里换。
// 这里只记只读请求的结论,写入的不记:scrobble 那组方法免 Pro、统计类接口要 Pro,一把 key 可以写得进、读不通
// (写入那条线看状态文件,见 lastfmkey.go)。结论落盘到 lyrimuse-lastfm-keys.json:引擎重启不再撞一遍;App 读它挑自己
// 统计请求用哪把、在统计类功能处说明要 Pro。见 12 章决策 104、110。

const (
	lastfmKeyRoleOwn     = "own"
	lastfmKeyRoleBuiltin = "builtin"

	lastfmKeyStateOK       = "ok"
	lastfmKeyStateRejected = "rejected"
)

// lastfmKeyRecheck:一把 key 被拒后多久再拿真实请求试它。
var lastfmKeyRecheck = time.Hour

// lastfmKeysPersistEvery:状态没变时多久把 checked 刷一次盘(桥接每 15 秒读一次,不能每次都写)。
const lastfmKeysPersistEvery = 10 * time.Minute

// lastfmKeyHealth 是 lyrimuse-lastfm-keys.json 里一把 key 的结论,App 侧 LastfmKeyHealthFile 读。
type lastfmKeyHealth struct {
	State   string `json:"state"`
	At      int64  `json:"at"`      // 结论最近一次变的时刻
	Checked int64  `json:"checked"` // 最近一次拿到结论的时刻
	Error   int    `json:"error,omitempty"`
	Status  int    `json:"status,omitempty"`
	// FP:key 的 SHA-256 前 8 位十六进制。用户换了自己的 key,旧结论不认。
	FP string `json:"fp,omitempty"`
}

var (
	lastfmKeysPath  string
	lastfmKeysClock = time.Now

	lastfmKeysMu     sync.Mutex
	lastfmKeysLoaded bool
	lastfmKeysState  map[string]lastfmKeyHealth
	lastfmKeysSaved  map[string]int64 // 各角色上次落盘的 checked
)

func lastfmKeyFP(key string) string {
	sum := sha256.Sum256([]byte(key))
	return hex.EncodeToString(sum[:4])
}

// lastfmKeyRole:这把 key 是内置的还是用户自己的。
func lastfmKeyRole(key string) string {
	if b, ok := lastfmBuiltin(); ok && key == b.key {
		return lastfmKeyRoleBuiltin
	}
	return lastfmKeyRoleOwn
}

func loadLastfmKeysLocked() {
	if lastfmKeysLoaded {
		return
	}
	lastfmKeysLoaded = true
	lastfmKeysState = map[string]lastfmKeyHealth{}
	lastfmKeysSaved = map[string]int64{}
	if lastfmKeysPath == "" {
		return
	}
	data, err := os.ReadFile(lastfmKeysPath)
	if err != nil {
		noteFileErr("read", lastfmKeysPath, err)
		return
	}
	var st map[string]lastfmKeyHealth
	if json.Unmarshal(data, &st) != nil {
		return
	}
	for role, h := range st {
		lastfmKeysState[role] = h
		lastfmKeysSaved[role] = h.Checked
	}
}

// lastfmKeyHealthOf:这把 key 现在的结论;没有、或记的是另一把 key 时 ok = false。
func lastfmKeyHealthOf(key string) (lastfmKeyHealth, bool) {
	if key == "" {
		return lastfmKeyHealth{}, false
	}
	lastfmKeysMu.Lock()
	defer lastfmKeysMu.Unlock()
	loadLastfmKeysLocked()
	h, ok := lastfmKeysState[lastfmKeyRole(key)]
	if !ok || h.FP != lastfmKeyFP(key) {
		return lastfmKeyHealth{}, false
	}
	return h, true
}

// lastfmKeyBenched:这把 key 最近被拒过、还没到再试它的时候。
func lastfmKeyBenched(key string) bool {
	_, _, benched := lastfmKeyBenchedUntil(key)
	return benched
}

// lastfmKeyBenchedUntil:这把 key 的结论,以及它在歇着时再试它的时刻(最近一次被拒 + lastfmKeyRecheck)。
func lastfmKeyBenchedUntil(key string) (lastfmKeyHealth, time.Time, bool) {
	h, ok := lastfmKeyHealthOf(key)
	if !ok || h.State != lastfmKeyStateRejected {
		return h, time.Time{}, false
	}
	until := time.Unix(h.Checked, 0).Add(lastfmKeyRecheck)
	return h, until, lastfmKeysClock().Before(until)
}

// lastfmReadsPausedUntil:只读请求已经没有能用的 key(这把在歇着,也没有另一把可换)时返回再试的时刻。
// 定时拉取(桥接)、lastfmAPIGetTimeout、编目查询在这段时间里不发请求;到点由下一次真实请求探一次,还被拒再歇一轮,
// 探通就回到原来的节奏。只看结论、不记结论:跳过的请求要是刷新了 checked,就永远到不了点。见 12 章决策 112。
func lastfmReadsPausedUntil(key string) (time.Time, bool) {
	_, until, benched := lastfmKeyBenchedUntil(key)
	if !benched || lastfmKeyHasFallback(key) {
		return time.Time{}, false
	}
	return until, true
}

// lastfmReadsPausedError:只读请求歇着时代替真实应答的错误,码和 HTTP 状态取自最近一次被拒,调用方照真的被拒处理。
// 没在歇着返回 nil。
func lastfmReadsPausedError(method, key string) error {
	h, until, benched := lastfmKeyBenchedUntil(key)
	if !benched || lastfmKeyHasFallback(key) {
		return nil
	}
	return &lastfmAPIError{Code: h.Error, Status: h.Status, Method: method,
		Message: "API key rejected (Last.fm Pro required), read requests paused until " + until.UTC().Format(time.RFC3339)}
}

// noteLastfmKeyVerdict 记一次结论:rejected 为真时 apiErr 带着码和 HTTP 状态。结论变了立刻落盘,没变的隔 lastfmKeysPersistEvery 刷一次 checked。
func noteLastfmKeyVerdict(key string, rejected bool, apiErr *lastfmAPIError) {
	if key == "" {
		return
	}
	role, fp := lastfmKeyRole(key), lastfmKeyFP(key)
	now := lastfmKeysClock().Unix()
	state := lastfmKeyStateOK
	if rejected {
		state = lastfmKeyStateRejected
	}
	lastfmKeysMu.Lock()
	loadLastfmKeysLocked()
	prev, had := lastfmKeysState[role]
	h := lastfmKeyHealth{State: state, At: now, Checked: now, FP: fp}
	if had && prev.FP == fp && prev.State == state {
		h.At = prev.At
	}
	if rejected && apiErr != nil {
		h.Error, h.Status = apiErr.Code, apiErr.Status
	}
	lastfmKeysState[role] = h
	changed := !had || prev.FP != fp || prev.State != state
	persist := changed || now-lastfmKeysSaved[role] >= int64(lastfmKeysPersistEvery/time.Second)
	var data []byte
	if persist {
		lastfmKeysSaved[role] = now
		mergeLastfmKeysFromDiskLocked(role)
		data, _ = json.Marshal(lastfmKeysState)
	}
	lastfmKeysMu.Unlock()
	if changed && role == lastfmKeyRoleOwn && rejected && lastfmKeyHasFallback(key) {
		warnf("lastfm: own API key rejected (http %d), read requests use the built-in key for now", h.Status)
	}
	if data != nil && lastfmKeysPath != "" {
		if err := writeFileAtomicUnlogged(lastfmKeysPath, data); err != nil {
			slog.Warn("lastfm: write key state failed", "err", err)
		}
	}
}

// mergeLastfmKeysFromDiskLocked:落盘前重读一遍文件,除 role 以外的角色取 checked 更新的那份(连同进程内存)。
// 常驻引擎和一次性子命令(backfill-lastfm)各自只在开头读一次、写的是整份,不合并就会把对方之后写的结论盖回旧值。
// 见 12 章决策 124。调用方持有 lastfmKeysMu。
func mergeLastfmKeysFromDiskLocked(role string) {
	if lastfmKeysPath == "" {
		return
	}
	data, err := os.ReadFile(lastfmKeysPath)
	if err != nil {
		noteFileErr("read", lastfmKeysPath, err)
		return
	}
	var st map[string]lastfmKeyHealth
	if json.Unmarshal(data, &st) != nil {
		return
	}
	for r, h := range st {
		if r == role {
			continue
		}
		if cur, ok := lastfmKeysState[r]; !ok || h.Checked > cur.Checked {
			lastfmKeysState[r] = h
			lastfmKeysSaved[r] = h.Checked
		}
	}
}

// lastfmKeyHasFallback:这把 key 被拒时只读请求有没有另一把可用:它是用户自己的、构建里有内置 key、内置的没在歇着。
func lastfmKeyHasFallback(key string) bool {
	b, ok := lastfmBuiltin()
	return ok && key != b.key && !lastfmKeyBenched(b.key)
}

// lastfmReadKey 挑只读请求用哪把:primary 是用户自己的 key(空 = 没填),它没在歇着就用它;
// 没填、或它在歇着而内置的没有,就用内置的。构建里没有内置 key 时原样返回 primary。
func lastfmReadKey(primary string) string {
	b, ok := lastfmBuiltin()
	if !ok {
		return primary
	}
	if primary == "" || primary == b.key {
		return b.key
	}
	if lastfmKeyBenched(primary) && !lastfmKeyBenched(b.key) {
		return b.key
	}
	return primary
}

// reloadLastfmKeyVerdicts 清掉内存里的结论,下次按 lastfmKeysPath 重读。一次性子命令跑得久时用它看常驻进程这期间
// 记下的新结论(runBackfillUnverifiable)。
func reloadLastfmKeyVerdicts() {
	lastfmKeysMu.Lock()
	lastfmKeysLoaded = false
	lastfmKeysState = nil
	lastfmKeysSaved = nil
	lastfmKeysMu.Unlock()
}
