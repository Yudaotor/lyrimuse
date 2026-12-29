package main

import (
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

// review 坐实的真实 bug:jyut6ping3.words.dict.yaml 里混了 696 条带逗号/
// 顿号/句号的完整谚语("笑左，笑埋右"这类),toJyutpingLine 按 rune 窗口整段命中、整段
// 输出读音,标点没有对应音节,会被读音字符串顶替、从输出里凭空消失(修前
// toJyutpingLine("笑左，笑埋右") 吐出 "siu3 zo2 siu3 maai4 jau6",逗号没了)。
// isAllHan 是挡这类条目的闸门,直接测这个纯函数,不依赖具体挑哪个真实词条(词典内容
// 以后可能变)。
func TestIsAllHan(t *testing.T) {
	cases := []struct {
		in   string
		want bool
	}{
		{"重要", true},
		{"這個", true},
		{"笑左，笑埋右", false},
		{"hee hee hur hur", false},
		{"重要3", false},
		{"", true}, // 空串没有反例字符,视为"全部满足"，跟 loadJyutpingWordDict 的
		// len<2 判断在它之前拦掉这种情况配合，isAllHan 自己不需要另外处理空串。
	}
	for _, c := range cases {
		if got := isAllHan(c.in); got != c.want {
			t.Errorf("isAllHan(%q) = %v, want %v", c.in, got, c.want)
		}
	}
}

// 数据完整性断言,不是逻辑断言:真实内嵌的 jyutpingWordMap(101000+ 词条)里不应该有
// 任何一个键带非汉字字符——不管是这次预处理脚本本身把关住了,还是 isAllHan 在加载时
// 兜住了,只要以后重新拉取上游数据换了这份 txt、又不小心把带标点的谚语条目带回来,
// 这条测试就会炸,而不是安安静静地在某首歌的歌词里吞掉一个逗号才被用户发现。
func TestJyutpingWordMapHasNoPunctuationKeys(t *testing.T) {
	d := jyutpingDicts()
	if len(d.words) == 0 {
		t.Fatal("词典没加载上")
	}
	for word := range d.words {
		if !isAllHan(word) {
			t.Fatalf("jyutpingWordMap contains a non-Han key %q — toJyutpingLine would silently drop its non-Han characters when this word matches", word)
		}
	}
}

// 粤语歌兼容支持③:粤拼罗马音生成。断言用的读音都是从真实字典
// (dictionary/JyutpingChars.txt,来自 rime-cantonese)反查出来的已知值,而不是编造的——
// 这里测的是"代码有没有正确应用词典+间距规则",词典本身的语言学准确性由上游项目负责。
func TestToJyutpingLine(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want string
	}{
		{"单字", "我", "ngo5"},
		{"多字连读", "我哋", "ngo5 dei6"},
		{"粤语虚词(HanVariants 里明确保留的那几个)", "唔該你", "m4 goi1 nei5"},
		{"拉丁词不该被拆开", "Baby 我爱你", "Baby ngo5 oi3 nei5"},
		{"标点前后都要有分隔", "你好，世界", "nei5 hou2 ， sai3 gaai3"},
		// 加:"這個"在 JyutpingWords.txt 里单独收了 ze3 go3,跟"這"单字表的
		// ze2、以及"這般/這兒/這樣/這裏/這麼/這些"这些其它"這X"复合词的 ze2 都不一样——
		// 这正是词级消歧要解决的问题,不是巧合或者笔误。
		{"简体字走 s2t 兜底 + 命中词级消歧(這個≠這单字)", "这个世界", "ze3 go3 sai3 gaai3"},
		{"查不到读音的字符原样穿透", "我😀你", "ngo5 😀 nei5"},
		{"空串", "", ""},
		// 加:词级多音字消歧(JyutpingWords.txt,同一个 rime-cantonese 项目)。
		// "重"单字表只给得出一个固定读音,"重要"该读 zung6 jiu3、"重量"该读
		// cung5 loeng6——这正是多音字消歧要处理的情况,不消歧两个词会被拼成同一个错的。
		{"多音字消歧: 重要", "重要", "zung6 jiu3"},
		{"多音字消歧: 重量(同一个字,不同词,不同读音)", "重量", "cung5 loeng6"},
		{"多音字消歧在整句里也生效", "呢件事好重要", "nei1 gin6 si6 hou2 zung6 jiu3"},
		// 加:碰撞覆盖表(JyutpingCollisionOverrides.txt)。"离"这个简体字
		// 本身在字表里还有一个独立的生僻字身份(读 ci1),不覆盖的话单独一个"离"字永远
		// 查到那个无关读音、轮不到"当簡體用時該讀 lei4"这层——即便词表命中"离开"这类
		// 词没问题,单独一个字仍会读错,这条专门测"单独一个字"这个词表管不到的场景。
		{"字表碰撞覆盖: 单独一个离字(不构成任何词)", "离", "lei4"},
		{"字表碰撞覆盖: 在句子里单独出现", "我要离", "ngo5 jiu3 lei4"},
		{"字表碰撞覆盖: 词表命中的离开不受影响(双重验证同一个字两条路径都对)", "离开", "lei4 hoi1"},
		// "唔該"(2 字,m4 goi1)和"唔該晒"(3 字,m4 goi1 saai3)都在词典里——贪心要选
		// 最长的那个,不能因为先找到 2 字的"唔該"就提前停手、把"晒"漏成单字。
		{"最长匹配优先: 唔該晒不能被短词唔該截断", "唔該晒", "m4 goi1 saai3"},
		// 修的真 bug:拉丁/数字**紧接**汉字(中间没有空格)时,读音会被粘在
		// 拉丁串尾巴上。上面那条 "Baby 我爱你" 因为输入自带空格,恰好绕开了这个洞。
		// 真实缓存里的原样输出:《从何唱起》"Do re mi当中找我道理" → "Do re midong1 …"。
		{"拉丁紧接汉字要分隔(修前粘成 babyngo5)", "baby我爱你", "baby ngo5 oi3 nei5"},
		{"大写同理(修前粘成 OKlaa1)", "OK啦", "OK laa1"},
		{"汉字—拉丁—汉字两侧都要分隔(修前粘成 lovenei5)", "我love你", "ngo5 love nei5"},
		{"拉丁串内部仍然不拆", "Do re mi当中", "Do re mi dong1 zung1"},
		{"数字紧接汉字", "3个", "3 go3"},
		// unicode.IsLetter 对汉字也返回 true,所以"查不到读音的汉字"以前会被当成拉丁串
		// 的一部分、吞掉后面音节前的空格。这里用一个字表里没有的生僻字钉住。
		{"查不到读音的汉字后面也要分隔", "𠮷我", "𠮷 ngo5"},
		// 不该回归:纯拉丁内容原样穿透,撇号不能把词劈开。
		{"纯英文原样穿透、撇号不劈词", "that’s all", "that’s all"},
	}
	for _, c := range cases {
		if got := toJyutpingLine(c.in); got != c.want {
			t.Errorf("%s: toJyutpingLine(%q) = %q, want %q", c.name, c.in, got, c.want)
		}
	}
}

func TestJyutpingLRC(t *testing.T) {
	lrc := "[00:01.00]我愛你\n[00:03.50]我哋今日好開心"
	got := jyutpingLRC(lrc)
	want := "[00:01.00]ngo5 oi3 nei5\n[00:03.50]ngo5 dei6 gam1 jat6 hou2 hoi1 sam1"
	if got != want {
		t.Errorf("jyutpingLRC(%q) = %q, want %q", lrc, got, want)
	}
}

// 英文行多的粤语歌:「转出来的够不够」只数带汉字的行,英文行不拖垮整份粤拼。
func TestJyutpingLRCMostlyEnglish(t *testing.T) {
	var lrc strings.Builder
	for i := 0; i < 8; i++ {
		fmt.Fprintf(&lrc, "%sOh baby baby tonight %d\n", formatLRCTime(1000+i*3000), i)
	}
	lrc.WriteString("[00:30.00]我愛你\n[00:33.00]我哋今日好開心")
	got := jyutpingLRC(lrc.String())
	if !strings.Contains(got, "[00:30.00]ngo5 oi3 nei5") {
		t.Fatalf("带汉字的两行都转出来了,整份粤拼不该作废,得到 %q", got)
	}
}

func TestJyutpingLRCEmpty(t *testing.T) {
	if got := jyutpingLRC(""); got != "" {
		t.Errorf("jyutpingLRC(\"\") = %q, want empty", got)
	}
	// 一整份都是查不到读音的内容(这里用没有时间戳的纯文本模拟"parseLRCLines 一行都
	// 解析不出来"的情况)时,同样应该返回空,不是拼出一份内容全部原样穿透的"伪粤拼"。
	if got := jyutpingLRC("没有时间戳的纯文本"); got != "" {
		t.Errorf("jyutpingLRC(no timestamps) = %q, want empty", got)
	}
}

// maybeGenerateJyutpingRoma 是 enrichEntry 的方法,只在语种是粤语、且这一轮没有任何源
// 给出罗马音时才补;已有值/非粤语/没歌词都不该被覆盖或触发。
func TestMaybeGenerateJyutpingRoma(t *testing.T) {
	cases := []struct {
		name     string
		entry    enrichEntry
		wantRoma string
	}{
		{
			name:     "粤语且罗马音为空 → 应该补上",
			entry:    enrichEntry{SongLanguage: songLanguageCantonese, Lyrics: bt("[00:01.00]我愛你")},
			wantRoma: "[00:01.00]ngo5 oi3 nei5",
		},
		{
			name:     "已有罗马音 → 不覆盖",
			entry:    enrichEntry{SongLanguage: songLanguageCantonese, Lyrics: bt("[00:01.00]我愛你"), LyricsRoma: bt("[00:01.00]existing")},
			wantRoma: "[00:01.00]existing",
		},
		{
			name:     "国语歌不该生成粤拼",
			entry:    enrichEntry{SongLanguage: songLanguageMandarin, Lyrics: bt("[00:01.00]我愛你")},
			wantRoma: "",
		},
		{
			name:     "语种未知不该生成粤拼",
			entry:    enrichEntry{SongLanguage: "", Lyrics: bt("[00:01.00]我愛你")},
			wantRoma: "",
		},
		{
			name:     "没有歌词正文不该生成",
			entry:    enrichEntry{SongLanguage: songLanguageCantonese, Lyrics: bodyText{}},
			wantRoma: "",
		},
	}
	for _, c := range cases {
		e := c.entry
		e.maybeGenerateJyutpingRoma()
		if !e.LyricsRoma.EqualString(c.wantRoma) {
			t.Errorf("%s: LyricsRoma = %q, want %q", c.name, e.LyricsRoma, c.wantRoma)
		}
	}
}

// 词典只在第一次查表时解析,不放进 init():每个引擎进程(含 App 每次搜歌词拉起的 search-lyrics
// 子进程)启动都要付那 16ms / 9.6MB,而只有粤语歌用得到。
func TestJyutpingDictsLoadLazily(t *testing.T) {
	src, err := os.ReadFile("jyutping.go")
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(src), "\nfunc init() {") {
		t.Fatal("jyutping.go 不该在 init() 里加载词典")
	}
	// 用多音词断言:词级读音(zung6 jiu3)只有词典整份加载好、最长词长也算好了才查得到,单字兜底给不出。
	// 单独跑这条(-run TestJyutpingDictsLoadLazily)才测得到"首次调用",同进程里别的用例可能已经加载过。
	if got := toJyutpingLine("重要"); got != "zung6 jiu3" {
		t.Fatalf("首次查表要自己把词典加载上: %q", got)
	}
}

// setJyutpingIdleRelease 在锁里换空闲释放时长,用例结束在锁里换回:定时器的回调持锁读它,别的用例排下的定时器可能
// 正好在这时到点。
func setJyutpingIdleRelease(t *testing.T, d time.Duration) {
	t.Helper()
	jyutpingDictsMu.Lock()
	old := jyutpingDictsIdleRelease
	jyutpingDictsIdleRelease = d
	jyutpingDictsMu.Unlock()
	t.Cleanup(func() {
		jyutpingDictsMu.Lock()
		jyutpingDictsIdleRelease = old
		jyutpingDictsMu.Unlock()
	})
}

// 词典空闲 jyutpingDictsIdleRelease 之后放掉,下次用到重新解析,结果照旧。
func TestJyutpingDictsReleaseWhenIdle(t *testing.T) {
	setJyutpingIdleRelease(t, 20*time.Millisecond)
	jyutpingDictsMu.Lock()
	if jyutpingDictsRelease != nil {
		jyutpingDictsRelease.Stop()
		jyutpingDictsRelease = nil
	}
	jyutpingDictsCur = nil
	loads := jyutpingDictsLoads
	jyutpingDictsMu.Unlock()

	if jyutpingDicts() == nil {
		t.Fatal("取不到词典")
	}
	released := func() bool {
		jyutpingDictsMu.Lock()
		defer jyutpingDictsMu.Unlock()
		return jyutpingDictsCur == nil
	}
	for deadline := time.Now().Add(2 * time.Second); !released(); {
		if time.Now().After(deadline) {
			t.Fatal("空闲之后词典没放掉")
		}
		time.Sleep(5 * time.Millisecond)
	}
	if got := toJyutpingLine("重要"); got != "zung6 jiu3" {
		t.Fatalf("放掉之后重新解析的结果不对: %q", got)
	}
	jyutpingDictsMu.Lock()
	reloaded := jyutpingDictsLoads - loads
	jyutpingDictsMu.Unlock()
	if reloaded != 2 {
		t.Fatalf("该解析两次(第一次用、放掉后再用),实际 %d 次", reloaded)
	}
}

// 刚用过时到点检查:还没空闲满 jyutpingDictsIdleRelease,不放掉,排到满的那一刻再看。
func TestJyutpingDictsKeptWhileRecentlyUsed(t *testing.T) {
	setJyutpingIdleRelease(t, time.Hour)
	if jyutpingDicts() == nil {
		t.Fatal("取不到词典")
	}
	releaseIdleJyutpingDicts()
	jyutpingDictsMu.Lock()
	kept, rescheduled := jyutpingDictsCur != nil, jyutpingDictsRelease != nil
	if jyutpingDictsRelease != nil {
		jyutpingDictsRelease.Stop()
		jyutpingDictsRelease = nil
	}
	jyutpingDictsMu.Unlock()
	if !kept || !rescheduled {
		t.Fatalf("刚用过就放掉了或没再排检查: kept=%v rescheduled=%v", kept, rescheduled)
	}
}

func TestJyutpingLRCStripsSpeakerLabels(t *testing.T) {
	got := jyutpingLRC(mixedLyrics)
	if strings.Contains(got, "v2") || strings.Contains(got, "v1") {
		t.Errorf("粤拼带着对唱署名:\n%s", got)
	}
	if !strings.Contains(got, "[00:03.00]ze2 ci3 gwai3 hau6 fung1") {
		t.Errorf("剥掉署名后的粤拼不对:\n%s", got)
	}
	if old := jyutpingLRCWith(mixedLyrics, nil); !strings.Contains(old, "v2：") {
		t.Errorf("不剥署名的那份应该带着署名:\n%s", old)
	}
}

func TestMigrateJyutpingSpeakerLabels(t *testing.T) {
	old := jyutpingLRCWith(mixedLyrics, nil)
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a|旧生成|":  {Lyrics: bt(mixedLyrics), LyricsRoma: bt(old), SongLanguage: songLanguageCantonese},
		"b|源给的|":  {Lyrics: bt(mixedLyrics), LyricsRoma: bt(mixedJyutping), SongLanguage: songLanguageCantonese},
		"c|手改|":   {Lyrics: bt(mixedLyrics), LyricsRoma: bt(old), SongLanguage: songLanguageCantonese, ManualLyrics: true},
		"d|不是粤语|": {Lyrics: bt(mixedLyrics), LyricsRoma: bt(old)},
	}))
	migrateJyutpingSpeakerLabels()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if e := enrichCache.at("a|旧生成|"); !e.LyricsRoma.EqualString(jyutpingLRC(mixedLyrics)) {
		t.Errorf("旧生成的换成剥掉署名的: %+v", e)
	}
	if e := enrichCache.at("b|源给的|"); !e.LyricsRoma.EqualString(mixedJyutping) {
		t.Errorf("源给的不动: %+v", e)
	}
	if e := enrichCache.at("c|手改|"); !e.LyricsRoma.EqualString(old) {
		t.Errorf("手改过的不动: %+v", e)
	}
	if e := enrichCache.at("d|不是粤语|"); !e.LyricsRoma.EqualString(old) {
		t.Errorf("不是粤语的不动: %+v", e)
	}
}

func TestJyutpingSpeakerLabelsIsWired(t *testing.T) {
	data, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), `startupStep("migrateJyutpingSpeakerLabels", migrateJyutpingSpeakerLabels)`) {
		t.Error("main.go 没接存量迁移")
	}
}
