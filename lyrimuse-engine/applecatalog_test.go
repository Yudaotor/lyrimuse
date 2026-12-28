package main

import (
	"context"
	"fmt"
	"os"
	"reflect"
	"testing"
)

// 真实数据(实测 iTunes lookup):
//
//	id=1485220321 → 「枫+退后+搁浅 (Live)」/ artistName=「南拳妈妈弹头」/
//	                collectionArtistName=「周杰伦」/ 专辑「周杰伦地表最强世界巡回演唱会 (Live)」/ 119.213s
//	id=1485220325 → 「印地安老斑鸠 (Live)」/ artistName=「周杰伦」/ collectionArtistName 缺省 / 208.293s
const (
	anchorMedleyID = int64(1485220321)
	anchorNextID   = int64(1485220325)
	anchorAlbum    = "周杰伦地表最强世界巡回演唱会 (Live)"
)

func seedAnchorCache(t *testing.T) {
	t.Helper()
	appleCatalogMu.Lock()
	defer appleCatalogMu.Unlock()
	appleCatalogPath = "" // 确保测试永不落盘
	appleCatalogCache = map[string]appleCatalogTrack{
		fmt.Sprint(anchorMedleyID): {
			TrackName: "枫+退后+搁浅 (Live)", ArtistName: "南拳妈妈弹头",
			AlbumArtist: "周杰伦", AlbumName: "周杰伦地表最强世界巡回演唱会 (Live)",
			AlbumID: 1485220306, DurationSecs: 119.213,
		},
		fmt.Sprint(anchorNextID): {
			TrackName: "印地安老斑鸠 (Live)", ArtistName: "周杰伦",
			AlbumName: "周杰伦地表最强世界巡回演唱会 (Live)",
			AlbumID:   1485220306, DurationSecs: 208.293,
		},
	}
	appleCatalogByTrack = map[string]appleCatalogTrack{}
	appleCatalogInflight = map[int64]bool{}
	appleCatalogMisses = map[int64]int{}
}

// TestAppleCatalogPlausibleID 钉住"什么样的 uniqueIdentifier 才值得拿去 lookup"。
// 用的是实测值:本地导入曲目拿到的是负数(直接 lookup 是 HTTP 400),取绝对值是 0 results。
func TestAppleCatalogPlausibleID(t *testing.T) {
	cases := []struct {
		id   int64
		want bool
		why  string
	}{
		{1485220321, true, "真实目录 ID"},
		{1485220325, true, "真实目录 ID"},
		{-3446272063698972557, false, "本地导入曲目的持久 ID(实测负数,lookup 直接 400)"},
		{3446272063698972557, false, "上面那个取绝对值——防'顺手 abs 一下'的错误实现"},
		{2764576100379992737, false, "本地导入曲目的持久 ID 也可能是正数,远超目录 ID 量级"},
		{0, false, "字段缺省"},
		{-1, false, "负数"},
	}
	for _, c := range cases {
		if got := appleCatalogPlausibleID(c.id); got != c.want {
			t.Errorf("appleCatalogPlausibleID(%d) = %v, want %v —— %s", c.id, got, c.want, c.why)
		}
	}
}

func TestAppleCatalogAnchorGuards(t *testing.T) {
	seedAnchorCache(t)
	// 基准:bundle/ID/标题/专辑全对 → 拿到锚点,且时长是权威值
	got, ok := appleCatalogAnchor(appleMusicBundleID, anchorMedleyID, 0, "枫+退后+搁浅 (Live)", anchorAlbum)
	if !ok {
		t.Fatalf("基准情形应拿到锚点")
	}
	if got.DurationSecs != 119.213 {
		t.Errorf("权威时长 = %v, want 119.213", got.DurationSecs)
	}
	if got.AlbumArtist != "周杰伦" {
		t.Errorf("专辑署名 = %q, want 周杰伦", got.AlbumArtist)
	}

	// 别的播放器:即便 ID 恰好是个真实目录 ID 也不认
	for _, b := range []string{qqMusicBundleID, neteaseMusicBundleID, spotifyBundleID, kugouMusicBundleID, ""} {
		if _, ok := appleCatalogAnchor(b, anchorMedleyID, 0, "枫+退后+搁浅 (Live)", anchorAlbum); ok {
			t.Errorf("bundleID=%q 不该拿到 Apple 目录锚点", b)
		}
	}

	// 最重要的一条:media-control 的"脏快照"——标题是当前曲目、别的字段来自下一首。
	// 拿下一首的 ID 配当前曲目的标题,自校验必须挡住,不然会用错的时长去打分。
	if _, ok := appleCatalogAnchor(appleMusicBundleID, anchorNextID, 0, "枫+退后+搁浅 (Live)", anchorAlbum); ok {
		t.Errorf("曲目名对不上时不该拿到锚点(这正是脏快照的形态)")
	}

	// 专辑对不上
	if _, ok := appleCatalogAnchor(appleMusicBundleID, anchorMedleyID, 0, "枫+退后+搁浅 (Live)", "叶惠美"); ok {
		t.Errorf("专辑名对不上时不该拿到锚点")
	}
	// 本地没有专辑标签 → 只校曲目名,照样成立
	if _, ok := appleCatalogAnchor(appleMusicBundleID, anchorMedleyID, 0, "枫+退后+搁浅 (Live)", ""); !ok {
		t.Errorf("本地专辑标签为空时应只校曲目名并通过")
	}
	// 标题为空 / ID 不合理
	if _, ok := appleCatalogAnchor(appleMusicBundleID, anchorMedleyID, 0, "", anchorAlbum); ok {
		t.Errorf("本地标题为空时不该拿到锚点")
	}
	if _, ok := appleCatalogAnchor(appleMusicBundleID, -3446272063698972557, 0, "枫+退后+搁浅 (Live)", anchorAlbum); ok {
		t.Errorf("本地持久 ID(负数)不该拿到锚点")
	}
}

// TestAppleCatalogAnchorSeratoAppleMusicStream:Serato DJ 放 Apple Music 流媒体曲目时 App 写的 catalog_track_id 是
// `streaming://apple_music/<id>` 里的 id(夹具取自真机 asset 表那一条和同一个 id 的 iTunes lookup cn)。锚点照样逐字核
// 曲名、专辑,通过后给权威时长。
func TestAppleCatalogAnchorSeratoAppleMusicStream(t *testing.T) {
	seedAnchorCache(t)
	const streamID = int64(1178538974)
	appleCatalogMu.Lock()
	appleCatalogCache[fmt.Sprint(streamID)] = appleCatalogTrack{
		TrackName: "遇见", ArtistName: "蛋堡", AlbumName: "收敛水", AlbumID: 1178538439, TrackNumber: 7,
		DurationSecs: 233.053, TrackViewURL: "https://music.apple.com/cn/album/1178538439?i=1178538974",
	}
	appleCatalogMu.Unlock()
	got, ok := appleCatalogAnchor(seratoDJBundleID, streamID, 0, "遇见", "收敛水")
	if !ok || got.DurationSecs != 233.053 {
		t.Fatalf("Serato 的 Apple Music 流媒体曲目应拿到锚点和权威时长, got %+v ok=%v", got, ok)
	}
	if d, ok := liveAppCatalog(seratoDJBundleID, streamID, 0, "蛋堡", "遇见", "收敛水"); !ok || d != 233.053 {
		t.Errorf("liveAppCatalog(Serato) = %v, %v, 期望 233.053, true", d, ok)
	}
	if _, ok := appleCatalogAnchor(seratoDJBundleID, streamID, 0, "遇见 (Remix)", "收敛水"); ok {
		t.Errorf("Serato 报的曲名跟目录对不上时不该拿到锚点")
	}
	if _, ok := appleCatalogAnchor(seratoDJBundleID, streamID, 0, "遇见", "月光"); ok {
		t.Errorf("Serato 报的专辑跟目录对不上时不该拿到锚点")
	}
}

// TestAppleCatalogAnchorCacheMissDoesNotBlock:缓存没命中时当轮必须返回 false
// (poll 主循环不能等一次对外 HTTP)。把 miss 计数先顶满,避免这个测试真发请求。
func TestAppleCatalogAnchorCacheMissDoesNotBlock(t *testing.T) {
	seedAnchorCache(t)
	const unknown = int64(999999999)
	appleCatalogMu.Lock()
	appleCatalogMisses[unknown] = appleCatalogMaxMisses
	appleCatalogMu.Unlock()
	if _, ok := appleCatalogAnchor(appleMusicBundleID, unknown, 0, "某首歌", "某专辑"); ok {
		t.Errorf("缓存没命中时不该返回锚点")
	}
}

func TestAppleCatalogSearchIdentities(t *testing.T) {
	seedAnchorCache(t)
	// 索引由 appleCatalogAnchor 校验通过时填,所以先走一遍锚点
	if _, ok := appleCatalogAnchor(appleMusicBundleID, anchorMedleyID, 0, "枫+退后+搁浅 (Live)", anchorAlbum); !ok {
		t.Fatalf("准备阶段:锚点应成立")
	}
	// 本地署名是「南拳妈妈弹头」→ 专辑署名「周杰伦」是新身份;曲目署名跟本地一样,去掉
	got := appleCatalogSearchIdentities("南拳妈妈弹头", "枫+退后+搁浅 (Live)", anchorAlbum)
	if !reflect.DeepEqual(got, []string{"周杰伦"}) {
		t.Errorf("appleCatalogSearchIdentities = %#v, want [周杰伦]", got)
	}
	// 没有锚点的曲目 → 空
	if got := appleCatalogSearchIdentities("周杰伦", "根本没播过的歌", "某专辑"); got != nil {
		t.Errorf("没有锚点时应返回 nil,得到 %#v", got)
	}
	// 专辑署名缺省(曲目署名==专辑主人)的那条:本地署名一致 → 没有新身份可试
	if _, ok := appleCatalogAnchor(appleMusicBundleID, anchorNextID, 0, "印地安老斑鸠 (Live)", anchorAlbum); !ok {
		t.Fatalf("准备阶段:第二条锚点应成立")
	}
	if got := appleCatalogSearchIdentities("周杰伦", "印地安老斑鸠 (Live)", anchorAlbum); got != nil {
		t.Errorf("署名与本地一致时应返回 nil,得到 %#v", got)
	}
}

// withEmptyAppleStorefrontCaches:两份商店缓存换成空的,测完还原。真实网络那两条看的是这一次遍历自己的结论,
// 不能让之前留下的缓存顶掉。测试进程里缓存路径是空的,不落盘。
func withEmptyAppleStorefrontCaches(t *testing.T) {
	t.Helper()
	appleStorefrontArtistMu.Lock()
	savedNames := appleStorefrontArtistCache
	appleStorefrontArtistCache = map[string][]string{}
	appleStorefrontArtistMu.Unlock()
	appleStorefrontTitleMu.Lock()
	savedTitles := appleStorefrontTitleCache
	appleStorefrontTitleCache = map[string]string{}
	appleStorefrontTitleMu.Unlock()
	t.Cleanup(func() {
		appleStorefrontArtistMu.Lock()
		appleStorefrontArtistCache = savedNames
		appleStorefrontArtistMu.Unlock()
		appleStorefrontTitleMu.Lock()
		appleStorefrontTitleCache = savedTitles
		appleStorefrontTitleMu.Unlock()
	})
}

// skipUnlessStorefrontsAnswered:这一轮有商店没问成(iTunes 限流 / 超时 / 断连 / 5xx,或者还在上一条留下的冷却里)就跳过,
// 每个商店都问成了还拿不到期望值才判失败。判据取自这一次遍历本身(appleStorefrontIdentitiesAndTitle 的 complete),
// 别另发探针问 iTunes 答不答话:探针跟真查询是两条请求。
func skipUnlessStorefrontsAnswered(t *testing.T, complete bool) {
	t.Helper()
	if !complete {
		t.Skip("iTunes Search 这一轮有商店没问成(限流 / 超时 / 断连),拿不到结论,跳过 —— 这条测试按设计打真实网络")
	}
}

// skipLiveInShort:按设计打真实网络的测试在 -short 下跳过。提交校验(go-test-shards.py)和 CI 必过的那一步都带 -short,不等
// 第三方、不因对方限流时红时绿;CI 另有一步按名字(RealNetwork 结尾)单跑这几条,没过只标警告、不让检查变红。
func skipLiveInShort(t *testing.T) {
	t.Helper()
	if testing.Short() {
		t.Skip("按设计打真实网络,-short 下跳过")
	}
	allowRealNetwork(t)
}

// TestAppleStorefrontArtistIdentitiesRealNetwork 是真实网络集成测试(加,方大同
// 《Lovers Policy》案,见 appleStorefrontArtistIdentities 头注)——直接打真实 iTunes
// Search API,不 mock。跟同包内 TestRetryArtistIdentitiesGenericMusicBrainzReverseDirectionRealNetwork
// 同一个前提:这类"通用查询是否真的通用"的验证,意义就在于打真实的第三方服务,mock 掉
// 就只是在验证自己写的 mock 数据,证明不了任何事。iTunes 这一刻没答全时跳过,见 skipUnlessStorefrontsAnswered。
func TestAppleStorefrontArtistIdentitiesRealNetwork(t *testing.T) {
	skipLiveInShort(t)
	withEmptyAppleStorefrontCaches(t)
	// US 商店里这首叫「情勝策略」(243.3s):曲名跨文字系统 + 时长对上才放行,见 appleStorefrontTrackMatches。
	got, _, complete := appleStorefrontIdentitiesAndTitle(context.Background(), "方大同", "Lovers Policy", "15", 243.3, nil)
	found := false
	for _, s := range got {
		if normLoose(s) == normLoose("Khalil Fong") {
			found = true
		}
	}
	if !found {
		skipUnlessStorefrontsAnswered(t, complete)
		t.Fatalf("应该能从 US 商店拿到 Khalil Fong 这个身份, got %v", got)
	}
	if album := ""; appleStorefrontArtistIdentities(context.Background(), "方大同", "Lovers Policy", album, 243.3, nil) != nil {
		t.Errorf("没有专辑名时应返回 nil(这条技巧靠专辑名精确定位)")
	}
}

// TestAppleStorefrontCanonicalTitleRealNetwork 钉住这个案例的**确切形状**
// (Mrs. GREEN APPLE《クスシキ》):Apple Music 国际区把
// 这首日文歌的标签写成罗马字「KUSUSHIKI」,而 JP 商店里它叫「クスシキ」——三家中文源收录的
// 都是后者,拿罗马字问九个源只有 LRCLIB 答得上来。
//
// 这个案例的要害是**署名在每个商店都一样**(「Mrs. GREEN APPLE」到处都这么写)。提醒
// 署名重复不能让取曲名的循环也 continue 丢弃候选——两者是独立的两件事,所以下面
// 两条断言要一起看:拿不到任何新署名,却**必须**拿得到曲名。只断言曲名的话,一旦有人把取
// 曲名那几行挪回署名去重之后,这个测试照样绿。
//
// 跟上面 TestAppleStorefrontArtistIdentitiesRealNetwork 同一个前提:真打 iTunes,不 mock;这一刻没答全时跳过。
func TestAppleStorefrontCanonicalTitleRealNetwork(t *testing.T) {
	skipLiveInShort(t)
	withEmptyAppleStorefrontCaches(t)

	const wantTitle = "クスシキ"
	// lyricSamples 不能省。问哪些商店由 appleStorefrontsFor 按**文字系统**定,而这首歌
	// 三项标签全是罗马字 —— 只有首轮某个源给回来的日文正文能把 JP 商店带进来(真实调用点
	// enrich.go 传的就是 lyricSamplesForStorefront(results))。这也是这条修复的**前提**:
	// 九个源一条正文都没给出来时,手上没有任何日文信号,这个死结仍然解不开。
	samples := []string{"摩訶不思議だ\u3000言霊は誠か\n偽ってる彼奴は\u3000天に堕ちていった"}
	_, got, complete := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, samples)
	if normLoose(got) != normLoose(wantTitle) {
		skipUnlessStorefrontsAnswered(t, complete)
		t.Fatalf("应该能从 JP 商店拿回日文原名 %q, got %q", wantTitle, got)
	}
	// 署名这一路什么都拿不到 —— 这个形状下曲名仍然**必须**拿得到,不能被静默丢弃。
	names := appleStorefrontArtistIdentities(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, samples)
	for _, n := range names {
		if normLoose(n) != normLoose("Mrs. GREEN APPLE") {
			t.Fatalf("这首歌各商店署名应该一致,却多出了 %q(全部: %v)", n, names)
		}
	}
}

// 曲名缓存跟署名缓存**刻意不同**:连"查过了、本地写法就是规范的"这个空串结论也落盘,否则
// 绝大多数歌每次都要重新打两次 iTunes 请求。见 appleStorefrontTitleCache 头注。
func TestAppleStorefrontTitleCachePersistsEmptyResult(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/title-cache.json"
	savedCache, savedPath, savedDirty := appleStorefrontTitleCache, appleStorefrontTitlePath, appleStorefrontTitleDirty
	defer func() {
		appleStorefrontTitleCache, appleStorefrontTitlePath, appleStorefrontTitleDirty = savedCache, savedPath, savedDirty
	}()
	appleStorefrontTitlePath = path
	appleStorefrontTitleCache = map[string]string{
		"mrs green apple|kusushiki  single|kusushiki": "クスシキ",
		"某人|某专辑|本地写法就是规范的":                            "",
	}
	appleStorefrontTitleDirty = true
	saveAppleStorefrontTitleCache()

	appleStorefrontTitleCache = map[string]string{}
	loadAppleStorefrontTitleCache(path)
	if got := appleStorefrontTitleCache["mrs green apple|kusushiki  single|kusushiki"]; got != "クスシキ" {
		t.Errorf("日文原名应原样回来, got %q", got)
	}
	v, ok := appleStorefrontTitleCache["某人|某专辑|本地写法就是规范的"]
	if !ok || v != "" {
		t.Errorf("空串结论也要落盘(否则每首歌每次都重查), ok=%v v=%q", ok, v)
	}
}

// 查空**不落盘**、查到才落盘——跟 mbPrimaryNameCache 同一条设计取舍(见
// appleStorefrontArtistCache 声明处注释),这里镜像 TestMBPrimaryNameCachePersistsOnlyHits
// 的写法单独锁定一遍。
func TestAppleStorefrontArtistCachePersistsOnlyHits(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/storefront.json"

	savedCache, savedPath, savedDirty := appleStorefrontArtistCache, appleStorefrontArtistPath, appleStorefrontArtistDirty
	defer func() {
		appleStorefrontArtistCache, appleStorefrontArtistPath, appleStorefrontArtistDirty = savedCache, savedPath, savedDirty
	}()

	appleStorefrontArtistPath = path
	appleStorefrontArtistCache = map[string][]string{
		"方大同|15":    {"Khalil Fong"}, // 查到了
		"某个没查到的|专辑": nil,             // 查空(可能只是网络抖动)
	}
	appleStorefrontArtistDirty = true
	saveAppleStorefrontArtistCache()

	appleStorefrontArtistCache = map[string][]string{}
	loadAppleStorefrontArtistCache(path)
	if got := appleStorefrontArtistCache["方大同|15"]; !reflect.DeepEqual(got, []string{"Khalil Fong"}) {
		t.Errorf("查到的那条没被持久化:got %v", got)
	}
	if _, ok := appleStorefrontArtistCache["某个没查到的|专辑"]; ok {
		t.Error("查空的那条落盘了 —— 一次偶发网络抖动会被永久钉死")
	}

	// 没有路径时(单测/一次性子命令)不写任何文件,也不该 panic。
	appleStorefrontArtistPath = ""
	appleStorefrontArtistDirty = true
	saveAppleStorefrontArtistCache()
}

func TestDedupeArtistIdentities(t *testing.T) {
	got := dedupeArtistIdentities(
		identitiesFrom([]string{"周杰伦", ""}, lyricQueryOriginAppleCatalog),
		identitiesFrom([]string{"Jay Chou", "周杰伦", "  周杰伦  "}, lyricQueryOriginMBAlias), // 后两个 normLoose 后与第一组重复
		nil,
	)
	// 重复的名字留第一次出现的那个,出处跟着它走。
	want := []artistIdentity{{name: "周杰伦", origin: lyricQueryOriginAppleCatalog}, {name: "Jay Chou", origin: lyricQueryOriginMBAlias}}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("dedupeArtistIdentities = %#v, want %#v", got, want)
	}
	if got := dedupeArtistIdentities(nil, nil); got != nil {
		t.Errorf("全空应返回 nil,得到 %#v", got)
	}
}

// TestAppleCatalogAnchorRejectsSiblingTracks 是对抗性复核抓到的洞的回归测试。
//
// 原来的自校验用 lyricTitleAccepted,而它的**第二档**是「双方各自 stripParens 之后判相等」——
// 于是同一张专辑上的括号兄弟轨互相判等,专辑名又必然相同,锚点照样"成立",把差 40~47% 的
// 时长当成权威值喂给下游。这直接推翻了原注释里那句「曲目名对不上 → 锚点作废、不会更差」:
// 只要下一首是同专辑的括号兄弟轨,曲目名就是"对得上"的。
//
// 下面三组全部来自用户自己的资料库(AppleScript 读出来的真实曲目 + iTunes lookup 的真实时长)。
func TestAppleCatalogAnchorRejectsSiblingTracks(t *testing.T) {
	const albumXscape = "XSCAPE (Deluxe)"
	appleCatalogMu.Lock()
	appleCatalogPath = ""
	appleCatalogCache = map[string]appleCatalogTrack{
		// #16 括号兄弟轨
		"850697814": {TrackName: "Xscape (Original Version)", AlbumName: albumXscape, TrackNumber: 16, DurationSecs: 344.442},
		// #17 与 #1 **完全同名**(连括号都不用剥)
		"850697815": {TrackName: "Love Never Felt So Good", AlbumName: albumXscape, TrackNumber: 17, DurationSecs: 245.671},
		// #1 本尊
		"850697799": {TrackName: "Love Never Felt So Good", AlbumName: albumXscape, TrackNumber: 1, DurationSecs: 234.911},
	}
	appleCatalogByTrack = map[string]appleCatalogTrack{}
	appleCatalogInflight = map[int64]bool{}
	appleCatalogMisses = map[int64]int{}
	appleCatalogMu.Unlock()

	// ① 括号兄弟轨:本地在放 #8「Xscape」(244.915s),ID 指向 #16「Xscape (Original Version)」
	//    (344.442s)。逐字同名判定必须挡住 —— 否则会用 344.442 去覆盖 244.915(差 99.5s)。
	if _, ok := appleCatalogAnchor(appleMusicBundleID, 850697814, 8, "Xscape", albumXscape); ok {
		t.Errorf("「Xscape」不该被「Xscape (Original Version)」的锚点认领(差 99.5s)")
	}
	// ② 完全同名的兄弟轨:曲目名一模一样、专辑也一样,只有序号不同 → 靠音轨号挡住
	if _, ok := appleCatalogAnchor(appleMusicBundleID, 850697815, 1, "Love Never Felt So Good", albumXscape); ok {
		t.Errorf("本地是 #1、ID 指向 #17,序号对不上就该作废(234.911 vs 245.671)")
	}
	// ③ 正主:序号也对得上 → 成立
	got, ok := appleCatalogAnchor(appleMusicBundleID, 850697799, 1, "Love Never Felt So Good", albumXscape)
	if !ok || got.DurationSecs != 234.911 {
		t.Errorf("序号对得上的正主应成立,得到 ok=%v dur=%v", ok, got.DurationSecs)
	}
	// ④ 本地拿不到序号(0)时不把"缺证据"当"反证据":完全同名那一对退回放行
	//    ——这是刻意保留的残余风险,同名兄弟轨的时长差通常只有几个百分点(实测 4.6%),
	//    远小于括号兄弟轨那 40%+,而收紧成"必须有序号"会让没有序号的曲目整条失效。
	if _, ok := appleCatalogAnchor(appleMusicBundleID, 850697815, 0, "Love Never Felt So Good", albumXscape); !ok {
		t.Errorf("本地没有序号时应退回只校曲目名+专辑名")
	}
}

// 按曲名 + 时长从 iTunes 全文搜索结果里挑署名(王子《Why You Wanna Treat Me So Bad?》案:
// YT Music zh-HK 界面把 Prince 本地化成「王子」,九个源全空;iTunes 用「王子 Why You…」照样能搜到
// Prince 那条)。门都要钉住:曲名归一全等、时长 3%/4s 内(没时长时看专辑)、最多两个,只拿曲名搜出来的那批更严。
func TestPickAppleTitleSearchIdentities(t *testing.T) {
	results := []itunesResult{
		{TrackName: "Why You Wanna Treat Me So Bad?", ArtistName: "Prince", CollectionName: "The Hits/The B-Sides", TrackTimeMillis: 230121},
		{TrackName: "Why You Wanna Treat Me So Bad? (Live)", ArtistName: "Prince", TrackTimeMillis: 250000},     // 曲名不全等
		{TrackName: "Why You Wanna Treat Me So Bad?", ArtistName: "Some Tribute Band", TrackTimeMillis: 199000}, // 时长差 31s
		{TrackName: "Why You Wanna Treat Me So Bad?", ArtistName: "王子", TrackTimeMillis: 230000},                // 与本地写法相同
		{TrackName: "Why You Wanna Treat Me So Bad?", ArtistName: "prince", TrackTimeMillis: 230500},            // 大小写重复
		{TrackName: "Why You Wanna Treat Me So Bad?", ArtistName: "Prince & The Revolution", TrackTimeMillis: 231000},
		{TrackName: "Why You Wanna Treat Me So Bad?", ArtistName: "Third Artist", TrackTimeMillis: 229000}, // 超出上限 2
	}
	got := pickAppleTitleSearchIdentities(results, "王子", "Why You Wanna Treat Me So Bad?", "", 230.121, false)
	want := []string{"Prince", "Prince & The Revolution"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("pick = %v, want %v", got, want)
	}
	// 跨文字系统才采:本地是拉丁名时,同名同长的另一位拉丁名艺人**不采**(多半是别人的同名歌 ——
	// Outro / Intro 这类器乐段最容易撞),而本地化成中文的署名照采。
	sameScript := []itunesResult{
		{TrackName: "Outro", ArtistName: "Some Other Band", TrackTimeMillis: 184000},
		{TrackName: "Outro", ArtistName: "尾奏乐队", TrackTimeMillis: 184500},
	}
	if got := pickAppleTitleSearchIdentities(sameScript, "deca joins", "Outro", "", 184.16, false); !reflect.DeepEqual(got, []string{"尾奏乐队"}) {
		t.Errorf("同文字系统的同名艺人不该采、跨文字系统的才采, got %v", got)
	}
	if got := pickAppleTitleSearchIdentities([]itunesResult{{TrackName: "序曲", ArtistName: "某某", TrackTimeMillis: 94560}},
		"刘若英", "序曲", "", 94.56, false); len(got) != 0 {
		t.Errorf("中文本地署名对中文同名艺人不该采, got %v", got)
	}
	// 几十秒的器乐段不问(实测 陶喆《Doxology》47s 撞出拉丁名的 "A Covering",跨文字系统守卫挡不住它)。
	if got := pickAppleTitleSearchIdentities([]itunesResult{{TrackName: "Doxology", ArtistName: "A Covering", TrackTimeMillis: 47400}},
		"陶喆", "Doxology", "", 47.427, false); len(got) != 0 {
		t.Errorf("短于 %ds 的曲目不该采, got %v", appleTitleSearchMinDurationSecs, got)
	}
	// 时长未知(0)不受这条下限约束 —— 那时走"只信第一条同名"的老规矩。
	if got := pickAppleTitleSearchIdentities([]itunesResult{{TrackName: "两只恋人", ArtistName: "Gary Chaw"}},
		"曹格", "两只恋人", "", 0, false); !reflect.DeepEqual(got, []string{"Gary Chaw"}) {
		t.Errorf("无时长时不套下限, got %v", got)
	}
	if !artistScriptDiffers("王子", "Prince") || !artistScriptDiffers("Michael Jackson", "迈克尔·杰克逊") ||
		artistScriptDiffers("deca joins", "Some Band") || artistScriptDiffers("周杰伦", "周杰倫") ||
		!artistScriptDiffers("Prince", "プリンス") || !artistScriptDiffers("BTS", "방탄소년단") {
		t.Error("artistScriptDiffers 的 CJK/非 CJK 判定不对")
	}
	// 时长完全对不上的一律不采:同名不同歌是这条最大的风险。
	if got := pickAppleTitleSearchIdentities(results, "王子", "Why You Wanna Treat Me So Bad?", "", 180, false); len(got) != 0 {
		t.Errorf("时长 180s 时不该采任何署名, got %v", got)
	}
	// 没有时长:只信第一条同名的。
	if got := pickAppleTitleSearchIdentities(results, "王子", "Why You Wanna Treat Me So Bad?", "", 0, false); !reflect.DeepEqual(got, []string{"Prince"}) {
		t.Errorf("无时长时只信第一条, got %v", got)
	}
	// 没时长、本地有专辑名:只看专辑对得上的(翻唱合辑排在原唱前面时不被它带走)。
	tribute := []itunesResult{
		{TrackName: "小さな恋のうた", ArtistName: "WANIMA", CollectionName: "800TRIBUTE-champloo is the BEST!!2- - EP"},
		{TrackName: "小さな恋のうた", ArtistName: "MONGOL800", CollectionName: "MESSAGE"},
	}
	if got := pickAppleTitleSearchIdentities(tribute, "モンゴル800", "小さな恋のうた", "Message", 0, false); !reflect.DeepEqual(got, []string{"MONGOL800"}) {
		t.Errorf("无时长时只看专辑对得上的, got %v", got)
	}
	// 有时长时不看专辑:商店里的专辑名常是另一种语言(「沒有人在乎你在乎的事」在 iTunes 叫「Nobody Cares」)。
	igu := []itunesResult{{TrackName: "Yes I’m in Love", ArtistName: "Igu Band", CollectionName: "Nobody Cares", TrackTimeMillis: 273449}}
	if got := pickAppleTitleSearchIdentities(igu, "那我懂你意思了", "Yes I’m in Love", "沒有人在乎你在乎的事", 273.449, false); !reflect.DeepEqual(got, []string{"Igu Band"}) {
		t.Errorf("有时长时专辑名对不上也照采, got %v", got)
	}
	// 只拿曲名搜出来的那批:专辑名和时长都没有就不采;有专辑名时专辑必须对得上,时长碰巧也对上照样不采。
	wildflower := []itunesResult{{TrackName: "WILDFLOWER", ArtistName: "Billie Eilish", CollectionName: "HIT ME HARD AND SOFT"}}
	if got := pickAppleTitleSearchIdentities(wildflower, "RM和조유진", "Wild Flower", "", 0, true); len(got) != 0 {
		t.Errorf("只凭曲名不该采, got %v", got)
	}
	lastNight := []itunesResult{{TrackName: "Last Night", ArtistName: "Ricky Montgomery", CollectionName: "Montgomery Ricky", TrackTimeMillis: 243000}}
	if got := pickAppleTitleSearchIdentities(lastNight, "王璟琪 Jingqi", "Last Night", "Last Night", 243, true); len(got) != 0 {
		t.Errorf("只拿曲名搜出来、专辑对不上不该采, got %v", got)
	}
	teachme := []itunesResult{{TrackName: "teachme", ArtistName: "Musiq Soulchild", CollectionName: "Luvanmusiq"}}
	if got := pickAppleTitleSearchIdentities(teachme, "音樂頑童", "teachme", "Luvanmusiq", 0, true); !reflect.DeepEqual(got, []string{"Musiq Soulchild"}) {
		t.Errorf("只拿曲名搜出来、专辑对得上该采, got %v", got)
	}
	// 专辑名繁简不同、带「 - Single」尾巴都算对得上。
	crowd := []itunesResult{{TrackName: "PAZ", ArtistName: "卢广仲", CollectionName: "100种生活"}}
	if got := pickAppleTitleSearchIdentities(crowd, "Crowd Lu", "PAZ", "100種生活", 0, true); !reflect.DeepEqual(got, []string{"卢广仲"}) {
		t.Errorf("专辑名繁简不同也该对得上, got %v", got)
	}
	if !appleTitleSearchAlbumMatches("Jasmine - Single", "Jasmine") || appleTitleSearchAlbumMatches("Already Gone", "君の笑顔") {
		t.Error("appleTitleSearchAlbumMatches 的相等 / 包含判定不对")
	}
	// iTunes 那条没报时长而本地有时长 → 核不了,不采。
	noDur := []itunesResult{{TrackName: "Hello", ArtistName: "Adele"}}
	if got := pickAppleTitleSearchIdentities(noDur, "某人", "Hello", "", 295, false); len(got) != 0 {
		t.Errorf("iTunes 未报时长时不该采, got %v", got)
	}
	// 空曲名不干活。
	if got := pickAppleTitleSearchIdentities(results, "王子", "", "", 230, false); len(got) != 0 {
		t.Errorf("空曲名不该采, got %v", got)
	}
	// 容差:max(4s, 3%)。
	if tol := appleTitleSearchDurationTolerance(230.121); tol < 6.9 || tol > 6.91 {
		t.Errorf("230s 的容差应为 3%% ≈ 6.9s, got %v", tol)
	}
	if tol := appleTitleSearchDurationTolerance(60); tol != 4 {
		t.Errorf("60s 的容差应为下限 4s, got %v", tol)
	}
}

// back number《Happy End - EP》在 US 商店对上了韩国歌手 Rothy 的同名 EP —— 专辑名相等、曲名也相等
// (都叫 Happy End),只有时长(232s vs 314s)能分开;JP 商店里同一录音叫「ハッピーエンド」,曲名跨文字系统 + 时长相等才放行。
func TestAppleStorefrontTrackMatches(t *testing.T) {
	rothy := itunesResult{TrackName: "Happy End", ArtistName: "Rothy", TrackTimeMillis: 232400}
	jp := itunesResult{TrackName: "ハッピーエンド", ArtistName: "back number", TrackTimeMillis: 314100}
	other := itunesResult{TrackName: "Something Else", ArtistName: "back number", TrackTimeMillis: 314100}
	if appleStorefrontTrackMatches("Happy End", 314.279, rothy) {
		t.Error("同名不同歌:时长差 82s 必须挡住")
	}
	if !appleStorefrontTrackMatches("Happy End", 314.279, jp) {
		t.Error("同一录音的日文曲名 + 时长相等应放行")
	}
	if appleStorefrontTrackMatches("Happy End", 314.279, other) {
		t.Error("同文字系统、曲名不同、只是时长相等:不放行")
	}
	if !appleStorefrontTrackMatches("Lovers Policy", 243.3, itunesResult{TrackName: "情勝策略", TrackTimeMillis: 243300}) {
		t.Error("方大同《Lovers Policy》↔「情勝策略」:跨文字系统 + 时长相等应放行")
	}
	// 没有时长:只能要求曲名归一相等。
	if !appleStorefrontTrackMatches("Happy End", 0, rothy) {
		t.Error("无时长时曲名相等应放行(没有别的证据可用)")
	}
	if appleStorefrontTrackMatches("Happy End", 0, jp) {
		t.Error("无时长时跨文字系统的曲名不能放行")
	}
	if appleStorefrontTrackMatches("", 314, jp) {
		t.Error("本地曲名为空不放行")
	}
}

// liveAgainUSTracks:《Live Again: 陶喆小人物狂想曲》在 US 商店的完整曲目表(实抓,
// collectionId=1246658516,顺序与时长原样保留)。顺序是这个夹具的要害 —— 旧的"扫到第一条
// 过闸就 break"正是被排在第 1 位的《Run Away (Live)》坑死的。
var liveAgainUSTracks = []itunesResult{
	{TrackName: "Run Away (Live)", ArtistName: "David Tao", TrackTimeMillis: 321598},
	{TrackName: "What's Love? (Live)", ArtistName: "David Tao", TrackTimeMillis: 290700},
	{TrackName: "Rain (Live)", ArtistName: "David Tao", TrackTimeMillis: 348859},
	{TrackName: "Chinese Lady (Live)", ArtistName: "David Tao", TrackTimeMillis: 269499},
	{TrackName: "Let's Fall in Love (Live)", ArtistName: "David Tao", TrackTimeMillis: 209666},
	{TrackName: "Angeline (Live)", ArtistName: "David Tao", TrackTimeMillis: 181014},
	{TrackName: "Shanghaied (Live)", ArtistName: "David Tao", TrackTimeMillis: 442988},
	{TrackName: "Blink of the Heart (Live)", ArtistName: "David Tao", TrackTimeMillis: 275632},
	{TrackName: "Re: DT (Live)", ArtistName: "David Tao", TrackTimeMillis: 198758},
	{TrackName: "22 (Live)", ArtistName: "David Tao", TrackTimeMillis: 161245},
	{TrackName: "Yodeling (Live)", ArtistName: "David Tao", TrackTimeMillis: 152082},
	{TrackName: "My Anata (Live)", ArtistName: "David Tao", TrackTimeMillis: 189965},
	{TrackName: "Time to Say Goodbye (feat. Sharon Kwan) [Live]", ArtistName: "David Tao", TrackTimeMillis: 205787},
	{TrackName: "Marry Me Today (feat. Sharon Kwan) [Live]", ArtistName: "David Tao", TrackTimeMillis: 173541},
	{TrackName: "Season of Loneliness (Live)", ArtistName: "David Tao", TrackTimeMillis: 160787},
	{TrackName: "Moon Over My Heart (Live)", ArtistName: "David Tao", TrackTimeMillis: 145771},
	{TrackName: "Susan Said (Live)", ArtistName: "David Tao", TrackTimeMillis: 174271},
	{TrackName: "Regular Friends (Live)", ArtistName: "David Tao", TrackTimeMillis: 294091},
	{TrackName: "Ghost (Live)", ArtistName: "David Tao", TrackTimeMillis: 249781},
	{TrackName: "Black Tangerine (Live)", ArtistName: "David Tao", TrackTimeMillis: 248376},
	{TrackName: "Bastard (Live)", ArtistName: "David Tao", TrackTimeMillis: 187726},
	{TrackName: "Small Town Girl (Live)", ArtistName: "David Tao", TrackTimeMillis: 263446},
	{TrackName: "Airport In 10:30 (Live)", ArtistName: "David Tao", TrackTimeMillis: 336245},
	{TrackName: "Who Do You Love? (Live)", ArtistName: "David Tao", TrackTimeMillis: 304241},
	{TrackName: "Angel (Live)", ArtistName: "David Tao", TrackTimeMillis: 166752},
	{TrackName: "Too Beautiful (Live)", ArtistName: "David Tao", TrackTimeMillis: 259086},
	{TrackName: "I Love You (Live)", ArtistName: "David Tao", TrackTimeMillis: 404278},
	{TrackName: "Medley: Zero to Hero / Summer Love Triangle / Melody (Live)", ArtistName: "David Tao", TrackTimeMillis: 328993},
	{TrackName: "Blue Moon (Live)", ArtistName: "David Tao", TrackTimeMillis: 227454},
	{TrackName: "Medley: Everything's Gone / Close to You (Live)", ArtistName: "David Tao", TrackTimeMillis: 267683},
	{TrackName: "Love Can (Live)", ArtistName: "David Tao", TrackTimeMillis: 435404},
}

// TestAppleStorefrontPickTrackMedley 钉住这个案例的**确切形状**(陶喆
// 《组曲: 火鸟功 / 我太傻 / Melody (Live)》配了《Run Away (Live)》的歌词):本地标题带中文结构性
// 前缀、首轮召回为空 → 触发标题反查 → Apple 原产地商店这条路在同一张 31 首的现场专辑里
// 按时长认人。两首串烧的正确答案都在表里、时长几乎逐毫秒对得上,只是排在第 28 / 第 30 位。
func TestAppleStorefrontPickTrackMedley(t *testing.T) {
	cases := []struct {
		localTitle string
		dur        float64
		want       string
		why        string
	}{
		{
			"组曲: 火鸟功 / 我太傻 / Melody (Live)", 328.992,
			"Medley: Zero to Hero / Summer Love Triangle / Melody (Live)",
			"正确答案差 0.001s 排第 28;旧写法选了排第 1、差 7.39s 的《Run Away (Live)》",
		},
		{
			"组曲: 流沙 / 天天 (Live)", 267.683,
			"Medley: Everything's Gone / Close to You (Live)",
			"正确答案差 0.000s 排第 30;旧写法选了排第 4、差 1.82s 的《Chinese Lady (Live)》",
		},
	}
	for _, c := range cases {
		hit := appleStorefrontPickTrack(c.localTitle, c.dur, liveAgainUSTracks)
		if hit == nil {
			t.Errorf("appleStorefrontPickTrack(%q, %v) = nil, want %q —— %s", c.localTitle, c.dur, c.want, c.why)
			continue
		}
		if hit.TrackName != c.want {
			t.Errorf("appleStorefrontPickTrack(%q, %v) = %q, want %q —— %s", c.localTitle, c.dur, hit.TrackName, c.want, c.why)
		}
	}
	// 旧写法的实际行为当回归基线释出来:排在前面那两条**仍然各自是合法的候选**
	// (同一位歌手、同一张专辑、跨文字系统),只是不应该赢 —— 这条断言在提醒:修复靠的是
	// "取最近"而不是"把它们挡掉",哪天有人把取最近改回扫到就算,这个测试会红。
	if normLoose(liveAgainUSTracks[0].TrackName) == normLoose("组曲: 火鸟功 / 我太傻 / Melody (Live)") {
		t.Fatal("夹具前提坡了:第一条不该跟本地曲名归一相等")
	}
}

// TestAppleStorefrontPickTrackGuards:除了串烧那个正题,选优函数本身的四条边界。
func TestAppleStorefrontPickTrackGuards(t *testing.T) {
	// ① 曲名归一相等是铁证,排在多后面都赢 —— 时长只是除重用的。
	sameTitleLast := []itunesResult{
		{TrackName: "ハッピーエンド", TrackTimeMillis: 314100},
		{TrackName: "Happy End", TrackTimeMillis: 314279},
	}
	if hit := appleStorefrontPickTrack("Happy End", 314.279, sameTitleLast); hit == nil || hit.TrackName != "Happy End" {
		t.Errorf("曲名铁证应优先, got %v", hit)
	}

	// ② 只剩跨文字系统一档时:亚军咬得太紧 → 弃权(宁可不给也不猜)。
	ambiguous := []itunesResult{
		{TrackName: "Foo (Live)", TrackTimeMillis: 300000},
		{TrackName: "Bar (Live)", TrackTimeMillis: 300200},
	}
	if hit := appleStorefrontPickTrack("某首中文歌 (Live)", 300, ambiguous); hit != nil {
		t.Errorf("两条误差只差 0.2s、曲名又不同 → 应弃权, got %q", hit.TrackName)
	}
	// 拉开到 0.5s 以上就不再是歧义(跟 netease 那边同一个 margin)。
	clear := []itunesResult{
		{TrackName: "Foo (Live)", TrackTimeMillis: 300000},
		{TrackName: "Bar (Live)", TrackTimeMillis: 301000},
	}
	if hit := appleStorefrontPickTrack("某首中文歌 (Live)", 300, clear); hit == nil || hit.TrackName != "Foo (Live)" {
		t.Errorf("亚军差 1s、分得开 → 应取最近的, got %v", hit)
	}

	// ③ 跨文字系统那一档的容差是 4s。300s 的曲子差 6s:旧的 max(4s,3%)=9s 会放行,现在不。
	farOff := []itunesResult{{TrackName: "Foo (Live)", TrackTimeMillis: 306000}}
	if hit := appleStorefrontPickTrack("某首中文歌 (Live)", 300, farOff); hit != nil {
		t.Errorf("没有曲名证据、时长又差 6s → 不该认, got %q", hit.TrackName)
	}
	// 同样差 6s,但曲名归一相等 → 走它自己那档更宽的容差,行为跟改动前一样。
	sameFarOff := []itunesResult{{TrackName: "Foo (Live)", TrackTimeMillis: 306000}}
	if hit := appleStorefrontPickTrack("Foo (Live)", 300, sameFarOff); hit == nil {
		t.Error("曲名相等那一档的容差不该被改窄")
	}

	// ④ 退化情况。
	if hit := appleStorefrontPickTrack("", 300, liveAgainUSTracks); hit != nil {
		t.Error("本地曲名为空 → nil")
	}
	if hit := appleStorefrontPickTrack("Foo", 300, nil); hit != nil {
		t.Error("空曲目表 → nil")
	}
	// 没有本地时长时只能认曲名相等(跟 appleStorefrontTrackMatches 一致)。
	if hit := appleStorefrontPickTrack("某首中文歌", 0, []itunesResult{{TrackName: "Foo", TrackTimeMillis: 300000}}); hit != nil {
		t.Error("无时长时跨文字系统不该放行")
	}
}

func TestAppleStorefrontsFor(t *testing.T) {
	cases := []struct {
		name    string
		samples []string
		want    []string
	}{
		{"全拉丁字母", []string{"back number", "Happy End", "Happy End - EP"}, []string{"CN", "US"}},
		{"标签拉丁、歌词日文", []string{"back number", "Happy End", "Happy End - EP", "初めてのルーブルは なんてことはなかったわ"}, []string{"CN", "US", "JP"}},
		{"谚文", []string{"아이유", "밤편지"}, []string{"CN", "US", "KR"}},
		{"简体汉字不加", []string{"周杰伦", "七里香"}, []string{"CN", "US"}},
		{"繁体汉字加 TW", []string{"陶喆", "今天沒回家", "Soul Power 現場原音"}, []string{"CN", "US", "TW"}},
		{"西里尔 + 泰文各一个,最多加两个", []string{"Земфира", "ลูกทุ่ง", "アイドル"}, []string{"CN", "US", "RU", "TH"}},
		{"空样本", nil, []string{"CN", "US"}},
		// 德语(以及法/西/意/北欧等)全是拉丁字母,按文字系统无从跟英语区分 —— 这里**刻意**不扩展。
		// 记这条是因为 jolle《danke für nichts》那个案子的根子就在这:那张专辑只在德区上架,
		// CN/US 都查不到,而这套机制救不了它(挡住错配的是 apple.go 的 appleResultIdentityOK)。
		// 谁要把德区独占的覆盖补上,得换一条不靠文字系统的判据,别指望改这里。
		{"德语标签仍是拉丁字母,不扩展商店", []string{"jolle", "danke für nichts", "sunny side up/:down"}, []string{"CN", "US"}},
	}
	for _, c := range cases {
		if got := appleStorefrontsFor(c.samples...); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

// v1 裸 map 格式的缓存整份丢掉:里面的署名没经过曲目核对,已实测装进过错人。
func TestAppleStorefrontArtistCacheDiscardsV1(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/storefront-v1.json"
	if err := os.WriteFile(path, []byte(`{"backnumber|happyendep":["Rothy"]}`), 0o644); err != nil {
		t.Fatal(err)
	}
	savedCache, savedPath, savedDirty := appleStorefrontArtistCache, appleStorefrontArtistPath, appleStorefrontArtistDirty
	defer func() {
		appleStorefrontArtistCache, appleStorefrontArtistPath, appleStorefrontArtistDirty = savedCache, savedPath, savedDirty
	}()
	appleStorefrontArtistCache = map[string][]string{}
	loadAppleStorefrontArtistCache(path)
	if len(appleStorefrontArtistCache) != 0 {
		t.Fatalf("v1 条目不该被加载: %v", appleStorefrontArtistCache)
	}
	// 写回去就是 v2,再读得回来。
	appleStorefrontArtistCache = map[string][]string{"方大同|15": {"Khalil Fong"}}
	appleStorefrontArtistDirty = true
	saveAppleStorefrontArtistCache()
	appleStorefrontArtistCache = map[string][]string{}
	loadAppleStorefrontArtistCache(path)
	if got := appleStorefrontArtistCache["方大同|15"]; !reflect.DeepEqual(got, []string{"Khalil Fong"}) {
		t.Fatalf("v2 回读失败: %v", appleStorefrontArtistCache)
	}
}

// 带间隔号的译名用「和」连起来时,多一个把「和」换成空格的查询词;别的形状不加。
func TestAppleTitleSearchArtistVariant(t *testing.T) {
	for in, want := range map[string]string{
		"扎克·埃夫隆和赞达亚": "扎克·埃夫隆 赞达亚",
		"林隆璇和李聖傑":    "",
		"謝和弦":        "",
		"菲尔·科林斯":     "",
		"":           "",
	} {
		if got := appleTitleSearchArtistVariant(in); got != want {
			t.Errorf("appleTitleSearchArtistVariant(%q) = %q, 要 %q", in, got, want)
		}
	}
}
