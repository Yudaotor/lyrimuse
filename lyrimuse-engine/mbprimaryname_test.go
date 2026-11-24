package main

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"
)

// mbAliasCandidatesForRetry 的判据(见其声明处头注)。
//
// 现实情况:Apple Music 有时把歌手标成本名(如 Abel Tesfaye),而歌词源按艺名
// (The Weeknd)索引 —— 原样查询 0 条候选,换成艺名五个源全有,MB 搜本名的首条
// 就是 score=100 / name="The Weeknd"。
//
// 下面这份别名列表是从 MusicBrainz 真实抓下来的(artist c8b03190-306c-4120-bb0b-
// 6f2ebfc06ea9,重新核对过 primary 字段的真实值)。 不能按 alias.Primary 过滤:
// "The Weeknd"这条本身 primary=false,反而是从没用过的日文别名 primary=true。
func TestMBAliasCandidatesForRetry(t *testing.T) {
	weeknd := []mbAlias{
		{Name: "Abel Makkonen Tesfaye", Type: "Legal name", Locale: "en"},
		{Name: "Abel Tesfaye", Type: "Artist name", Locale: "en"},
		{Name: "The Weekend", Type: "Search hint"},
		{Name: "The Weeknd", Type: "Artist name", Locale: "en"},
		{Name: "The Weeknd feat. Playboi Carti"},
		{Name: "አቤል መኮንን ተስፋዬ", Type: "Artist name", Locale: "am"},
		{Name: "ザ・ウィークエンド", Type: "Artist name", Locale: "ja"},
	}
	cases := []struct {
		name    string
		primary string
		aliases []mbAlias
		raw     string
		want    []string
	}{
		{
			name:    "本名标签 → 换成艺名主名+其它同类型别名",
			primary: "The Weeknd", aliases: weeknd, raw: "Abel Tesfaye",
			want: []string{"The Weeknd", "አቤል መኮንን ተስፋዬ", "ザ・ウィークエンド"},
		},
		{
			name:    "大小写/空格差异照样算命中(normLoose 口径)",
			primary: "The Weeknd", aliases: weeknd, raw: "abel  TESFAYE",
			want: []string{"The Weeknd", "አቤል መኮንን ተስፋዬ", "ザ・ウィークエンド"},
		},
		{
			// 命中判据认法定名(这里只问「MB 认不认识这个写法」,不是挑展示名),但
			// 候选列表本身跟"用哪个写法命中"无关——排除的只是 raw 自己,"Abel Tesfaye"
			// 这条 Artist name 跟 raw("Abel Makkonen Tesfaye")不是同一个字符串,照样在。
			name:    "法定名也算证据 —— 这里只问「MB 认不认识这个写法」,不是挑展示名",
			primary: "The Weeknd", aliases: weeknd, raw: "Abel Makkonen Tesfaye",
			want: []string{"The Weeknd", "Abel Tesfaye", "አቤል መኮንን ተስፋዬ", "ザ・ウィークエンド"},
		},
		{
			// 同理:命中判据认这条拼错的搜索提示别名(它正是为这种写法登记的),候选
			// 列表不受影响——raw 是 "The Weekend"(Search hint),不等于任何 Artist
			// name 候选,四条都在。
			name:    "拼错的搜索提示别名同样算命中(候选不受影响)",
			primary: "The Weeknd", aliases: weeknd, raw: "The Weekend",
			want: []string{"The Weeknd", "Abel Tesfaye", "አቤል መኮንን ተስፋዬ", "ザ・ウィークエンド"},
		},
		{
			name:    "本地标签已经是主名:主名本身被排除,只剩其它候选(不再整体返回空)",
			primary: "The Weeknd", aliases: weeknd, raw: "The Weeknd",
			want: []string{"Abel Tesfaye", "አቤል መኮንን ተስፋዬ", "ザ・ウィークエンド"},
		},
		{
			name:    "只是姓氏之类的部分命中:不认 —— 模糊搜到的人不能拿来当身份",
			primary: "The Weeknd", aliases: weeknd, raw: "Tesfaye", want: nil,
		},
		{
			name:    "本地标签压根不在这位艺人名下:不认",
			primary: "The Weeknd", aliases: weeknd, raw: "Drake", want: nil,
		},
		{
			name:    "主名为空:不认",
			primary: "", aliases: weeknd, raw: "Abel Tesfaye", want: nil,
		},
		{
			name:    "本地标签为空:不认",
			primary: "The Weeknd", aliases: weeknd, raw: "", want: nil,
		},
		{
			name:    "一条别名都没有、且主名跟本地标签不同:没有任何证据证明 raw 是这个人,不认",
			primary: "The Weeknd", aliases: nil, raw: "Abel Tesfaye", want: nil,
		},
	}
	for _, c := range cases {
		got := mbAliasCandidatesForRetry(c.primary, c.aliases, c.raw)
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: mbAliasCandidatesForRetry(%q, …, %q) = %v, want %v",
				c.name, c.primary, c.raw, got, c.want)
		}
	}
}

// MusicBrainz 上有些歌手的主名登记就是本地标签本身(如"方大同"),主名等于本地标签也
// 不该整体放弃(见 musicBrainzArtistAliases 头注)——这个测试锁定这条判据,防止回归。
func TestMBAliasCandidatesForRetryPrimaryEqualsRawStillReturnsOtherAliases(t *testing.T) {
	aliases := []mbAlias{
		{Name: "方大同", Type: "Artist name", Locale: "zh"},
		{Name: "Khalil Fong Tai Tung", Type: "Legal name", Locale: "en"},
		{Name: "Khalil Fong", Type: "Artist name", Locale: "en"},
	}
	got := mbAliasCandidatesForRetry("方大同", aliases, "方大同")
	want := []string{"Khalil Fong"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got %v, want %v", got, want)
	}
}

// 查空**不落盘**、查到才落盘。
//
// 这条不是洁癖:MusicBrainz 限速按 IP、1 req/s,而 musicbrainzThrottle 是进程内节流 ——
// 常驻引擎、手动搜索那个一次性 CLI、跑测试的进程各自计时,互相不知道。撞上 503
// 就返回空;要是把空也永久写进文件,一次偶发限速会把这位歌手永久钉死在"没有别名"上,
// 而这条兜底恰恰是"所有源一条候选都没有"时最后的救命绳。 artistAliasCache 当初就是
// 这么做的(空值永久落盘),那英《微笑着离去》真撞上了(MusicBrainz 503 →
// 语言闸误杀真候选),已改成跟这里一致的"只存非空"规则,见 musicbrainz.go 里
// saveArtistAliasCache 的注释。
func TestMBPrimaryNameCachePersistsOnlyHits(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/primary.json"

	savedCache, savedPath, savedDirty := mbPrimaryNameCache, mbPrimaryNamePath, mbPrimaryNameDirty
	defer func() {
		mbPrimaryNameCache, mbPrimaryNamePath, mbPrimaryNameDirty = savedCache, savedPath, savedDirty
	}()

	mbPrimaryNamePath = path
	mbPrimaryNameCache = map[string][]string{
		"Abel Tesfaye": {"The Weeknd"}, // 查到了
		"Nobody Here":  nil,            // 查空(可能只是被限速)
	}
	mbPrimaryNameDirty = true
	saveMBPrimaryNameCache()

	mbPrimaryNameCache = map[string][]string{}
	loadMBPrimaryNameCache(path)
	if got := mbPrimaryNameCache["Abel Tesfaye"]; !reflect.DeepEqual(got, []string{"The Weeknd"}) {
		t.Errorf("查到的那条没被持久化:got %v", got)
	}
	if _, ok := mbPrimaryNameCache["Nobody Here"]; ok {
		t.Error("查空的那条落盘了 —— 一次偶发限速会被永久钉死")
	}

	// 没有路径时(单测/一次性子命令)不写任何文件,也不该 panic。
	mbPrimaryNamePath = ""
	mbPrimaryNameDirty = true
	saveMBPrimaryNameCache()
}

// 磁盘上已有的旧格式缓存(值是裸字符串,之前的产物)不能因为这次格式升级就
// 整份作废——见 loadMBPrimaryNameCache 头注。
func TestMBPrimaryNameCacheLoadsLegacyFormat(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/primary.json"
	legacy := `{"Abel Tesfaye":"The Weeknd","Khalil Fong":"方大同"}`
	if err := os.WriteFile(path, []byte(legacy), 0o644); err != nil {
		t.Fatal(err)
	}

	savedCache, savedPath, savedDirty := mbPrimaryNameCache, mbPrimaryNamePath, mbPrimaryNameDirty
	defer func() {
		mbPrimaryNameCache, mbPrimaryNamePath, mbPrimaryNameDirty = savedCache, savedPath, savedDirty
	}()

	mbPrimaryNameCache = map[string][]string{}
	loadMBPrimaryNameCache(path)
	if got := mbPrimaryNameCache["Abel Tesfaye"]; !reflect.DeepEqual(got, []string{"The Weeknd"}) {
		t.Errorf("旧格式没有被正确迁移:got %v", got)
	}
	if got := mbPrimaryNameCache["Khalil Fong"]; !reflect.DeepEqual(got, []string{"方大同"}) {
		t.Errorf("旧格式没有被正确迁移:got %v", got)
	}
}

// MusicBrainz 详情接口给 Michael Jackson 的原样应答(只留引擎解码的字段):别名里有一条 type="Artist name" 的
// 「W.A. Mozart」(登记了起止年份的一次性化名)。从这份应答走到别名轮的名单,不该出现它。
const mbMichaelJacksonAliasesJSON = `{"id":"f27ec8db-af05-4f36-916e-3d57f91ecf5e","name":"Michael Jackson","country":"US","aliases":[
{"name":"JACKSON MICHAEL JOE","type":null,"locale":null},{"name":"MJ","type":null,"locale":null},
{"name":"Majkl Džekson","type":"Artist name","locale":"sr_Latn"},{"name":"Michael Jackson","type":"Artist name","locale":"en"},
{"name":"Michael Joe Jackson","type":null,"locale":null},{"name":"Michael Joseph Jackson","type":"Legal name","locale":null},
{"name":"Michaël Jackson","type":null,"locale":null},{"name":"Micheal","type":"Search hint","locale":null},
{"name":"Michel Jackson","type":null,"locale":null},{"name":"W.A. Mozart","type":"Artist name","locale":null,"begin":"1997","end":"1997","ended":true},
{"name":"Майкл Джексон","type":null,"locale":"ru"},{"name":"Мајкл Џексон","type":"Artist name","locale":"sr_Cyrl"},
{"name":"マイケル・ジャクソン","type":null,"locale":"ja"},{"name":"迈克尔·杰克逊","type":"Artist name","locale":"yue_Hans_CN"},
{"name":"迈克尔·杰克逊","type":null,"locale":"zh_Hans"},{"name":"마이클 잭슨","type":null,"locale":"ko"}]}`

func TestMBAliasReplayDropsUnrelatedPseudonym(t *testing.T) {
	var resp mbArtistWithAliases
	if err := json.Unmarshal([]byte(mbMichaelJacksonAliasesJSON), &resp); err != nil {
		t.Fatal(err)
	}
	cached := mbAliasCandidatesForRetry(resp.Name, resp.Aliases, "Michael Jackson")
	got := orderMBAliasesForRetry(cached, "Michael Jackson")
	want := []string{"Majkl Džekson", "迈克尔·杰克逊"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("别名轮名单 = %v, want %v(缓存里的列表 %v)", got, want, cached)
	}
}

// 本地署名只撞上 MusicBrainz 占位艺人的某个别名时,不当成这位歌手的写法;占位艺人名就是本地署名时照常。
func TestMBAliasCandidatesForRetryRejectsPlaceholderArtist(t *testing.T) {
	unknown := []mbAlias{
		{Name: "Soundtrack", Type: "Search hint"},
		{Name: "佚名", Type: "Artist name", Locale: "zh"},
		{Name: "Chorus", Type: "Artist name"},
	}
	if got := mbAliasCandidatesForRetry("[unknown]", unknown, "Soundtrack"); got != nil {
		t.Fatalf("占位艺人不该给出别名, got %v", got)
	}
	if got := mbAliasCandidatesForRetry("[dunkelbunt]", []mbAlias{{Name: "Ulf Lindemann", Type: "Artist name"}}, "[dunkelbunt]"); !reflect.DeepEqual(got, []string{"Ulf Lindemann"}) {
		t.Fatalf("方括号名就是本地署名时照常, got %v", got)
	}
}

// 已经落盘的缓存里存着占位艺人那一份时,读缓存的几处一样不认。
func TestCachedPlaceholderAliasesIgnored(t *testing.T) {
	withCachedAliases(t, map[string]string{"Soundtrack": ""})
	withCachedMBAliases(t, map[string][]string{"Soundtrack": {"[unknown]", "Chorus", "佚名", "未知"}})
	if got := songArtistCachedNames("Soundtrack"); len(got) != 0 {
		t.Errorf("songArtistCachedNames = %v", got)
	}
	if got := resolvedArtistCJKHint("Soundtrack"); got != "" {
		t.Errorf("resolvedArtistCJKHint = %q", got)
	}
}
