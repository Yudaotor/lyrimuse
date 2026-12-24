package main

import (
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// 新版 Spotify 客户端(1.3.14 实测)的「接下来会播的几首」。它不写 context_player_state_restore(spotifyqueue.go),
// 改写账号目录里的一组 list_player_*,都是没有时间戳前缀的 protobuf。只取用得上的几份:
//
//   - list_player_play_request:换歌后一两秒内重写。1 = 播放请求:
//     1.1 列表地址;1.2 列表的查询条件(排序、筛选);1.4 播放选项(1 = 从哪一首放起:1 uid、2 曲目地址、4 来源;
//     5 随机;6 列表循环;7 单曲循环);1.8.1 随机状态(1 类型、4 种子)。
//   - list_player_playback_settings:3 单曲循环、5 列表循环(4 是从搜索结果放起的列表用的那一份)。
//   - list_player_queue_operations:手动加进队列的歌。1 = 每首一项(1 uid、2 曲目地址);2 = 队列接在哪一首后面;
//     3 = 快照(1 列表地址、2 对列表做过的改动)。正在放的那首队列歌还留在最前面,到下一首开播才去掉。
//   - list_player_play_history:播放历史,新的在前。1 = 每次播放(1 曲目地址、2 列表地址、3 uid、4 时间、6 播放请求编号)。
//
// 里面没有列表的曲目表,那一份在 primary.ldb 的 `!pl#slc#<长度><列表地址>#`:5 号字段 {1 起点, 2 截断, 3 = 每首一项
// {1 曲目地址, 2 = 属性(12 = item_id)}}。请求和历史里的 uid 就是 item_id 的十六进制,同一首歌在列表里出现两次也分得开。
//
// 顺序拼不出来的一律放弃,退回同专辑预取,不拿列表顺序冒充:
//   - 开着随机:落盘的只有种子,没有打乱后的顺序;
//   - 自动续播、电台:选中的歌只在放过之后才进历史;
//   - 列表带排序或筛选(查询条件不是默认的)、在待播列表里拖动或删过列表里的歌;
//   - Spotify 生成的歌单换过内容:item_id 跟着歌走,放到一半列表被刷新,uid 照样对得上、位置却变了,拿播放历史核对
//     (spotifyListOrderChanged);
//   - 曲目表只存了一段,在放的这首不在那一段里。
//
// 字段号来自客户端程序里带的 protobuf 描述。见 09 章决策 543。

const (
	spotifyPlaybackSettingsFileName = "list_player_playback_settings"
	spotifyQueueOperationsFileName  = "list_player_queue_operations"
	spotifyPlayHistoryFileName      = "list_player_play_history"
	// spotifyListPlayerParserName 是这一组文件加曲目表在解析漂移(parserdrift.go)里的名字。
	spotifyListPlayerParserName = "spotify-list-player"
)

// spotifyListPlayerAbandonedAfter:播放请求换歌后没跟上、又这么久没改写过,就当客户端又换了写法,记进解析漂移。
// 平时没跟上不记:别的设备在放、这台只遥控时,这台的文件不一定改写。
const spotifyListPlayerAbandonedAfter = 7 * 24 * time.Hour

// spotifyListPlayerOutcome 是读一次的结论。
type spotifyListPlayerOutcome int

const (
	spotifyListPlayerReady     spotifyListPlayerOutcome = iota
	spotifyListPlayerBehind                             // 播放请求还停在别的歌上,等一会儿再读
	spotifyListPlayerBroken                             // 读不到、认不出:可能正写到一半,等一会儿再读;一直这样就记进解析漂移
	spotifyListPlayerUnknown                            // 认得出来,但顺序不在文件里
	spotifyListPlayerRepeatOne                          // 单曲循环,后面没有别的歌
)

type spotifyListPlayerRead struct {
	outcome spotifyListPlayerOutcome
	ids     []string // 接下来的曲目 id,按播放顺序
	reason  string   // outcome 不是 Ready 时的原因,进日志
}

// spotifyListItem 是列表曲目表里的一项。id 为空的不是曲目(播客单集、本地文件),只占位置。
type spotifyListItem struct {
	uid, uri, id string
}

// spotifyPlayRequest 是播放请求里用得上的几样。
type spotifyPlayRequest struct {
	list                   string // 列表地址
	uid, uri, provider     string // 正在放的这首,来源是 context / queue / autoplay …
	shuffled               bool
	customOrder            string // 列表带着的排序或筛选,空 = 默认顺序
	repeatList, repeatItem bool
}

// spotifyReadListPlayer 读一次,给出接下来的曲目。shuffled 是 Spotify 自己报的随机开关。
func spotifyReadListPlayer(userDir, artist, title string, shuffled bool) spotifyListPlayerRead {
	broken := func(err error) spotifyListPlayerRead {
		return spotifyListPlayerRead{outcome: spotifyListPlayerBroken, reason: err.Error()}
	}
	unknown := func(format string, args ...any) spotifyListPlayerRead {
		return spotifyListPlayerRead{outcome: spotifyListPlayerUnknown, reason: fmt.Sprintf(format, args...)}
	}
	root, err := spotifyListPlayerFile(userDir, spotifyPlayRequestFileName)
	if err != nil {
		return broken(err)
	}
	req, err := spotifyParsePlayRequest(root)
	if err != nil {
		return broken(err)
	}
	// 先核对是不是在播的这首:文件没跟上时,里面的随机、来源、位置说的都是上一首的事。
	if !spotifyIsPlayingID(userDir, spotifyTrackIDFromURI(req.uri), artist, title) {
		return spotifyListPlayerRead{outcome: spotifyListPlayerBehind, reason: spotifyPlayRequestFileName + " is still on another track"}
	}
	settings, err := spotifyListPlayerFile(userDir, spotifyPlaybackSettingsFileName)
	switch {
	case err == nil:
		req.repeatItem, req.repeatList = pbUint(settings, 3) != 0, pbUint(settings, 5) != 0
	case !errors.Is(err, fs.ErrNotExist):
		return broken(err)
	}
	switch {
	case req.repeatItem:
		return spotifyListPlayerRead{outcome: spotifyListPlayerRepeatOne}
	case req.provider != "context" && req.provider != "queue":
		return unknown("the current track comes from %q, not from a list", req.provider)
	case shuffled || req.shuffled:
		return unknown("shuffle is on and the client saves no shuffled order")
	case req.customOrder != "":
		return unknown("the list is sorted or filtered (%s)", req.customOrder)
	case !spotifyListHasFixedOrder(req.list):
		return unknown("a %s has no saved order", spotifyURIKind(req.list))
	}
	queue, err := spotifyReadUserQueue(userDir)
	if err != nil {
		return broken(err)
	}
	if queue.rearranged {
		return unknown("the list was rearranged in the queue view")
	}
	if len(queue.items) > 0 && queue.list != "" && queue.list != req.list {
		return spotifyListPlayerRead{outcome: spotifyListPlayerBehind, reason: spotifyQueueOperationsFileName + " is still on another list"}
	}
	items, whole, err := spotifyListItems(userDir, req.list)
	if err != nil {
		return broken(err)
	}
	pos, queued := -1, queue.items
	if req.provider == "queue" {
		queued = spotifyQueueAfter(queue.items, req)
	} else if pos = spotifyIndexListUID(items, req.uid); pos < 0 && !whole {
		return unknown("the client cached only part of this track list and the current track is outside it")
	} else if pos < 0 || items[pos].uri != req.uri {
		return broken(errors.New("current track not in the cached track list"))
	}
	// 历史只在两种时候用得上:正在放队列里的歌,要找列表放到哪;Spotify 生成的歌单,要核对顺序。
	if pos < 0 || spotifyUIDFollowsTrack(items[pos].uid) {
		history, err := spotifyReadPlayHistory(userDir, req.list)
		if err != nil {
			return broken(err)
		}
		if pos < 0 {
			pos = spotifyListResumePos(items, history, queue.anchor)
		}
		if pos >= 0 && spotifyUIDFollowsTrack(items[pos].uid) && spotifyListOrderChanged(items, history, pos) {
			if req.provider != "queue" {
				return unknown("the cached order of this playlist is not the one being played")
			}
			pos = -1
		}
	}
	res := spotifyListPlayerRead{outcome: spotifyListPlayerReady}
	add := func(list []spotifyListItem) {
		for _, it := range list {
			if it.id != "" {
				res.ids = append(res.ids, it.id)
			}
		}
	}
	add(queued)
	if pos >= 0 {
		add(items[pos+1:])
		if req.repeatList && whole {
			add(items[:pos])
		}
	}
	return res
}

// spotifyListPlayerFile 读账号目录里的一份 list_player_* 并拆成字段。空文件是没有字段的消息,不算坏。
func spotifyListPlayerFile(userDir, name string) ([]pbField, error) {
	raw, err := ldbReadFile(filepath.Join(userDir, name))
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil, fmt.Errorf("%s: %w", name, fs.ErrNotExist)
		}
		return nil, fmt.Errorf("%s cannot be read", name)
	}
	fields, err := pbParse(raw)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", name, err)
	}
	return fields, nil
}

func spotifyParsePlayRequest(root []pbField) (spotifyPlayRequest, error) {
	var req spotifyPlayRequest
	bad := func(what string) (spotifyPlayRequest, error) {
		return spotifyPlayRequest{}, fmt.Errorf("%s: %s", spotifyPlayRequestFileName, what)
	}
	play, err := pbSub(root, 1)
	if err != nil {
		return bad("play request does not decode")
	}
	options, err := pbSub(play, 4)
	if err != nil {
		return bad("play options do not decode")
	}
	skipTo, err := pbSub(options, 1)
	if err != nil {
		return bad("current track does not decode")
	}
	req.list = pbText(play, 1)
	req.uid, req.uri, req.provider = pbText(skipTo, 1), pbText(skipTo, 2), pbText(skipTo, 4)
	if !strings.HasPrefix(req.list, "spotify:") || !strings.HasPrefix(req.uri, "spotify:") || req.provider == "" {
		return bad("list or current track missing")
	}
	state, err := pbSub(play, 8)
	if err != nil {
		return bad("play state does not decode")
	}
	shuffle, err := pbSub(state, 1)
	if err != nil {
		return bad("shuffle state does not decode")
	}
	req.shuffled = pbUint(options, 5) != 0 || pbUint(shuffle, 1) != 0 || pbText(shuffle, 4) != ""
	req.repeatList, req.repeatItem = pbUint(options, 6) != 0, pbUint(options, 7) != 0
	query, err := pbSub(play, 2)
	if err != nil {
		return bad("list query does not decode")
	}
	req.customOrder = spotifyListQueryOrder(query)
	return req, nil
}

// spotifyListQueryOrder:列表的查询条件里有没有会改变顺序或挑掉歌的,有就给出是哪个字段,没有返回 ""。
// 只放行确知不影响顺序的,别的字段有值就不认。
func spotifyListQueryOrder(query []pbField) string {
	for _, f := range query {
		custom := false
		switch f.num {
		case 1: // 逐首筛选:不可播、不喜欢的歌和单集本来就不会放,顺序不变
			for _, p := range pbUints(f) {
				custom = custom || (p != 0 && p != 1 && p != 3 && p != 4 && p != 6)
			}
		case 4: // 范围 {1 起点, 2 长度}
			sub, err := pbParse(f.b)
			custom = err != nil || pbUint(sub, 1) != 0 || pbUint(sub, 2) != 0
		case 5, 8, 9, 11, 15, 17: // 刷新间隔、要不要带上不可播 / 付费 / 占位的条目、要不要元数据
		default:
			custom = f.v != 0 || len(f.b) > 0
		}
		if custom {
			return fmt.Sprintf("query field %d", f.num)
		}
	}
	return ""
}

// spotifyURIKind 是地址的种类,只用在日志里;不带编号和账号。
func spotifyURIKind(uri string) string {
	parts := strings.Split(uri, ":")
	if len(parts) >= 4 && parts[1] == "user" {
		return parts[3]
	}
	if len(parts) < 2 {
		return "unknown list"
	}
	return parts[1]
}

// spotifyListHasFixedOrder:专辑、歌单、已点赞的歌曲才有固定顺序。
func spotifyListHasFixedOrder(uri string) bool {
	switch spotifyURIKind(uri) {
	case "album", "playlist", "collection":
		return true
	}
	return false
}

// spotifyListItems 从 primary.ldb 取列表的曲目表。whole=false 表示客户端只存了一段,接不回开头。
func spotifyListItems(userDir, uri string) (items []spotifyListItem, whole bool, err error) {
	key := append([]byte("!pl#slc#"), byte(len(uri)))
	key = append(append(key, uri...), '#')
	value, found := ldbGet(filepath.Join(userDir, "primary.ldb"), [][]byte{key})[string(key)]
	if !found {
		return nil, false, fmt.Errorf("no cached track list for this %s", spotifyURIKind(uri))
	}
	bad := errors.New("cached track list not recognized")
	root, err := pbParse(value)
	if err != nil {
		return nil, false, bad
	}
	contents, err := pbSub(root, 5)
	if err != nil {
		return nil, false, bad
	}
	for _, f := range contents {
		if f.num != 3 {
			continue
		}
		item, err := pbParse(f.b)
		if err != nil {
			return nil, false, bad
		}
		attrs, err := pbSub(item, 2)
		if err != nil {
			return nil, false, bad
		}
		uri := pbText(item, 1)
		if !strings.HasPrefix(uri, "spotify:") {
			return nil, false, bad
		}
		items = append(items, spotifyListItem{uid: hex.EncodeToString([]byte(pbText(attrs, 12))), uri: uri, id: spotifyTrackIDFromURI(uri)})
	}
	if len(items) == 0 {
		return nil, false, bad
	}
	return items, pbUint(contents, 1) == 0 && pbUint(contents, 2) == 0, nil
}

func spotifyIndexListUID(items []spotifyListItem, uid string) int {
	if uid == "" {
		return -1
	}
	for i, it := range items {
		if it.uid == uid {
			return i
		}
	}
	return -1
}

// ---- 手动加进队列的歌 ----

type spotifyUserQueue struct {
	items      []spotifyListItem
	anchor     string // 队列接在列表里哪一首(uid)后面
	list       string // 这份队列对应的列表地址
	rearranged bool   // 在待播列表里动过列表本身的歌
}

// spotifyIsUserQueueUID:手动入队的 uid 是 q 加一串十六进制(旧版状态文件里是 q0、q1,见 spotifyIsQueueUID);列表里的歌是纯十六进制。
func spotifyIsUserQueueUID(uid string) bool { return strings.HasPrefix(uid, "q") }

// spotifyReadUserQueue 读手动加进队列的歌。没有这份文件就是没有队列。
func spotifyReadUserQueue(userDir string) (spotifyUserQueue, error) {
	var q spotifyUserQueue
	root, err := spotifyListPlayerFile(userDir, spotifyQueueOperationsFileName)
	if errors.Is(err, fs.ErrNotExist) {
		return q, nil
	}
	if err != nil {
		return q, err
	}
	bad := fmt.Errorf("%s: not recognized", spotifyQueueOperationsFileName)
	for _, f := range root {
		if f.num != 1 {
			continue
		}
		item, err := pbParse(f.b)
		if err != nil {
			return spotifyUserQueue{}, bad
		}
		it := spotifyListItem{uid: pbText(item, 1), uri: pbText(item, 2)}
		if !strings.HasPrefix(it.uri, "spotify:") {
			return spotifyUserQueue{}, bad
		}
		if pbUint(item, 7) != 0 {
			continue // 待播列表里不显示的条目,不是用户加的歌
		}
		it.id = spotifyTrackIDFromURI(it.uri)
		q.items = append(q.items, it)
	}
	q.anchor = pbText(root, 2)
	snapshot, err := pbSub(root, 3)
	if err != nil {
		return spotifyUserQueue{}, bad
	}
	q.list = pbText(snapshot, 1)
	// 改动 {1 添加{1 = 条目}, 2 删除{1 uid}, 3 移动{1 uid}}:只涉及队列里的歌时,上面那份条目已经是改动之后的样子。
	for _, f := range snapshot {
		if f.num != 2 {
			continue
		}
		op, err := pbParse(f.b)
		if err != nil {
			return spotifyUserQueue{}, bad
		}
		for _, change := range op {
			sub, err := pbParse(change.b)
			if err == nil && change.num == 1 {
				sub, err = pbSub(sub, 1)
			}
			if err != nil {
				return spotifyUserQueue{}, bad
			}
			if uid := pbText(sub, 1); !spotifyIsUserQueueUID(uid) {
				q.rearranged = true
			}
		}
	}
	return q, nil
}

// spotifyQueueAfter:正在放队列里的歌时,排在它后面的那些。它已经不在队列里时整份都是后面的。
func spotifyQueueAfter(items []spotifyListItem, req spotifyPlayRequest) []spotifyListItem {
	if i := spotifyIndexListUID(items, req.uid); i >= 0 {
		return items[i+1:]
	}
	for i, it := range items {
		if it.uri == req.uri {
			return items[i+1:]
		}
	}
	return items
}

// ---- 播放历史 ----

type spotifyPlayed struct {
	uid, request string
}

// spotifyReadPlayHistory 取从 list 这个列表放过的歌,新的在前;手动加进队列的不算。没有这份文件就是没放过。
func spotifyReadPlayHistory(userDir, list string) ([]spotifyPlayed, error) {
	root, err := spotifyListPlayerFile(userDir, spotifyPlayHistoryFileName)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []spotifyPlayed
	for _, f := range root {
		if f.num != 1 {
			continue
		}
		item, err := pbParse(f.b)
		if err != nil {
			return nil, fmt.Errorf("%s: not recognized", spotifyPlayHistoryFileName)
		}
		if uid := pbText(item, 3); uid != "" && !spotifyIsUserQueueUID(uid) && pbText(item, 2) == list {
			out = append(out, spotifyPlayed{uid: uid, request: pbText(item, 6)})
		}
	}
	return out, nil
}

// spotifyListResumePos:正在放队列里的歌时,列表停在哪一首(放完队列从它的下一首接着放),拿不准返回 -1。
// 看历史里最近一首从这个列表放的;队列文件记的位置跟它不是同一首时两边都不信。
func spotifyListResumePos(items []spotifyListItem, history []spotifyPlayed, anchor string) int {
	if len(history) == 0 {
		return -1
	}
	pos := spotifyIndexListUID(items, history[0].uid)
	if at := spotifyIndexListUID(items, anchor); at >= 0 && at != pos {
		return -1
	}
	return pos
}

// spotifyUIDFollowsTrack:Spotify 生成的歌单(每日推荐、混音、部分官方歌单)的 item_id 有 16 字节,跟着歌走、不跟着位置走。
func spotifyUIDFollowsTrack(uid string) bool { return len(uid) == 32 }

// spotifyListOrderChanged:缓存里这份顺序跟同一次播放里刚放过的对不上 —— 上一首不是紧挨在 pos 前面的那首。
// 用户自己跳着点也会这样,那时少预取一首的后续,换到下一首就恢复。起播时客户端刚取过列表,历史里没有同一次播放的上一首时
// 不算变过。广告不进历史。
func spotifyListOrderChanged(items []spotifyListItem, history []spotifyPlayed, pos int) bool {
	request := ""
	for len(history) > 0 && history[0].uid == items[pos].uid {
		request, history = history[0].request, history[1:]
	}
	if len(history) == 0 || (request != "" && history[0].request != request) {
		return false
	}
	prev := spotifyIndexListUID(items, history[0].uid)
	return prev < 0 || (prev+1)%len(items) != pos
}

// ---- 选文件、记结果 ----

// spotifyQueueSource 是这一刻从哪个账号目录、按哪种写法读待播。
type spotifyQueueSource struct {
	dir        string
	listPlayer bool
}

// spotifyLocateQueueSource:状态文件还在写就读它,否则读最近改写过播放请求的那个账号的 list_player_*。两样都没有时 ok=false。
// 每次都重新判断:升级、降级之后换过第一首歌,就跟着换到对的那种。
func spotifyLocateQueueSource() (spotifyQueueSource, bool) {
	dir, state := spotifyLocateUserDir()
	src := spotifyQueueSource{dir: dir}
	if state != spotifyStateLive {
		src = spotifyQueueSource{dir: spotifyScanUserDirs().listPlayerDir(), listPlayer: true}
	}
	noteSpotifyStateStatus(state, src.listPlayer && src.dir != "")
	return src, src.dir != ""
}

// noteSpotifyListPlayerFailure 记这一首为什么没取到。只有认不出、或者很久没改写过的才算解析漂移。
func noteSpotifyListPlayerFailure(userDir string, r spotifyListPlayerRead) {
	log.Printf("spotify upcoming: %s, falling back to album prefetch", r.reason)
	switch r.outcome {
	case spotifyListPlayerBroken:
		noteParserUnrecognized(spotifyListPlayerParserName, r.reason)
	case spotifyListPlayerBehind:
		if st, err := os.Stat(filepath.Join(userDir, spotifyPlayRequestFileName)); err == nil && time.Since(st.ModTime()) > spotifyListPlayerAbandonedAfter {
			noteParserUnrecognized(spotifyListPlayerParserName, spotifyPlayRequestFileName+" is no longer rewritten on track changes")
		}
	}
}

// spotifyQueueStamp 是手动队列此刻的内容(upcomingQueueStamp):放到一半加进队列的歌,客户端几秒内就写进文件,变了就重读。
// 没有队列、旧版客户端返回 ""(旧版的状态文件换歌时才改写,重读也读不到新的)。
func spotifyQueueStamp() string {
	dir := spotifyScanUserDirs().listPlayerDir()
	if dir == "" {
		return ""
	}
	q, err := spotifyReadUserQueue(dir)
	if err != nil {
		return ""
	}
	var b strings.Builder
	for _, it := range q.items {
		b.WriteString(it.uid + "/" + it.uri + "\n")
	}
	return b.String()
}

// ---- protobuf 取字段 ----

// pbSub 取第一个编号是 num 的子消息;没有这个字段返回空的,类型不对或解不开返回错误。
func pbSub(fields []pbField, num int) ([]pbField, error) {
	for _, f := range fields {
		if f.num == num {
			if f.wire != 2 {
				return nil, errors.New("pb: not a message")
			}
			return pbParse(f.b)
		}
	}
	return nil, nil
}

func pbText(fields []pbField, num int) string {
	for _, f := range fields {
		if f.num == num && f.wire == 2 {
			return string(f.b)
		}
	}
	return ""
}

func pbUint(fields []pbField, num int) uint64 {
	for _, f := range fields {
		if f.num == num && f.wire == 0 {
			return f.v
		}
	}
	return 0
}

// pbUints 取一个重复的整数字段里的值:逐个写的一次一个,打包写的一次一串。
func pbUints(f pbField) []uint64 {
	if f.wire == 0 {
		return []uint64{f.v}
	}
	var out []uint64
	for b := f.b; len(b) > 0; {
		v, n := binary.Uvarint(b)
		if n <= 0 {
			return append(out, ^uint64(0)) // 解不开:给一个谁都不认的值
		}
		out, b = append(out, v), b[n:]
	}
	return out
}
