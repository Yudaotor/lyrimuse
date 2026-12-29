package main

import (
	"context"
	"fmt"
	"net/http"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

// langRule:识别的文字里含 marker 就报这个结果。
type langRule struct {
	marker string
	guess  songLangGuess
}

// useFakeSongLanguage 换上假的语种识别:按 rules 顺序找第一个 marker 命中的,都不中就报认不出来。返回调用次数和
// 每次收到的文字。
func useFakeSongLanguage(t *testing.T, rules ...langRule) (*int32, *[]string) {
	t.Helper()
	saved := songLanguageDetector
	resetSongLanguageCache()
	var calls int32
	var seen []string
	songLanguageDetector = func(_ context.Context, texts []string) ([]songLangGuess, error) {
		atomic.AddInt32(&calls, 1)
		out := make([]songLangGuess, len(texts))
		for i, text := range texts {
			seen = append(seen, text)
			for _, r := range rules {
				if strings.Contains(text, r.marker) {
					out[i] = r.guess
					break
				}
			}
		}
		return out, nil
	}
	t.Cleanup(func() {
		songLanguageDetector = saved
		resetSongLanguageCache()
	})
	return &calls, &seen
}

func sure(code string) songLangGuess {
	return songLangGuess{dominant: code, probs: map[string]float64{code: 0.99}}
}

// 识别之后选出的行(去重前的原文)。
func detectedWork(lyrics, target string) []string {
	detectTranslationLanguages(context.Background(), lyrics, target, "", "")
	return selectTranslationWork(lyrics, target, "", "", "").uniqueTexts
}

// verse 把几行歌词重复拼长到够识别(songLanguageMinLetters),每行不同。
func verse(lines ...string) string {
	out := slices.Clone(lines)
	for r := 2; !songLanguageDecidable(strings.Join(out, "\n")); r++ {
		for _, l := range lines {
			out = append(out, strings.TrimSpace(strings.Repeat(l+" ", r)))
		}
	}
	return timedLRC(out...)
}

func lineCount(lrc string) int { return len(parseLRCLines(lrc)) }

var (
	germanSong  = verse("Ich liebe dich so sehr", "Du bist mein ganzes Leben", "Wir tanzen durch die Nacht")
	turkishSong = verse("Seni seviyorum çok", "Gözlerin aklımda kaldı", "Bu gece sabaha kadar")
	spanishSong = verse("Te quiero con el alma", "Bailamos hasta el amanecer", "No me olvides nunca")
	englishSong = verse("I will always love you", "Dancing through the night", "Never let me go")
	finglish    = verse("Doostet daram azizam", "Delam baraat tang shode", "Bia pisham emshab")
	persianSong = verse("چشمان تو مثل گل پاییز", "دلم پیش تو مانده", "بیا پیش من امشب")
	arabicSong  = verse("الحياة جميلة معك", "يا حبيبي تعال", "الليلة طويلة")
	swahiliSong = verse("Nakupenda sana mpenzi wangu", "Moyo wangu unakuita kila siku", "Usiku na mchana nakuwaza wewe",
		"Bila wewe maisha yangu hayana maana")
)

var latinRules = []langRule{
	{"Ich liebe", sure("de")},
	{"Seni seviyorum", sure("tr")},
	{"Te quiero", sure("es")},
	// 英文歌词常见的样子:英语只有一半上下,第一名可能还是英语、也可能被别的语言抢走。
	{"I will always", songLangGuess{dominant: "en", probs: map[string]float64{"en": 0.41, "nl": 0.30, "vi": 0.10}}},
	{"Hold me", songLangGuess{dominant: "nl", probs: map[string]float64{"nl": 0.38, "en": 0.35}}},
	// 芬格利什(拉丁字母写的波斯语)识别器认成英语 / 印尼语。
	{"Doostet", songLangGuess{dominant: "en", probs: map[string]float64{"en": 0.50, "id": 0.41}}},
	// 口语英文歌被认成第一名不够高的别的语言、英语也很低:英文常用词多,不送。
	{"Im not a woman", songLangGuess{dominant: "hr", probs: map[string]float64{"hr": 0.55, "de": 0.08, "en": 0.05}}},
	// 斯瓦希里语识别器不认识,逐行报成不同的语言(装好的 helper 实测),英语几乎为零。
	{"Nakupenda", songLangGuess{dominant: "sk", probs: map[string]float64{"sk": 0.20, "pl": 0.18, "hr": 0.15, "en": 0.001}}},
	{"Moyo wangu", songLangGuess{dominant: "id", probs: map[string]float64{"id": 0.62, "ms": 0.20, "en": 0.002}}},
	{"Usiku na", songLangGuess{dominant: "pl", probs: map[string]float64{"pl": 0.77, "hr": 0.10}}},
	{"Bila wewe", songLangGuess{dominant: "id", probs: map[string]float64{"id": 0.93, "ms": 0.05}}},
	// 德语主歌配英文副歌:德语过半、英语不到目标门槛,整组送。
	{"Komm zurück", songLangGuess{dominant: "de", probs: map[string]float64{"de": 0.63, "en": 0.28}}},
}

// 歌词跟目标语言同一套文字:按识别出来的语种判(目标英语时德语、土耳其语、西班牙语歌整首送翻,英文歌不送)。
func TestTranslationSelectsSameScriptByLanguage(t *testing.T) {
	useFakeSongLanguage(t, latinRules...)
	cases := []struct {
		name, lyrics string
		send         bool
	}{
		{"de", germanSong, true},
		{"tr", turkishSong, true},
		{"es", spanishSong, true},
		{"fa", persianSong, true},
		{"en", englishSong, false},
		{"en-runner-up", verse("Hold me closer tonight", "Never let me go"), false},
		{"en-low-confidence", verse("Im not a woman", "Im not a man", "I would die 4 U"), false},
		{"de-en-chorus", verse("Komm zurück zu mir", "Baby come back to me"), true},
		{"sw-unrecognized", swahiliSong, true},
		// 已知局限:识别器认不出芬格利什,按英语算、不送翻(10 章决策 85)。
		{"fa-finglish", finglish, false},
	}
	for _, c := range cases {
		got := detectedWork(c.lyrics, "en")
		if c.send && len(got) != lineCount(c.lyrics) {
			t.Errorf("%s 配英语目标该整首送翻,选出 %q", c.name, got)
		}
		if !c.send && len(got) != 0 {
			t.Errorf("%s 配英语目标不该送翻,选出 %q", c.name, got)
		}
	}
}

// 词太少的组(中文歌里夹的「Oh baby」、拟声词)不识别、不送,跟只看文字系统时一样。
func TestTranslationShortSameScriptGroupNotDetected(t *testing.T) {
	calls, _ := useFakeSongLanguage(t, latinRules...)
	short := timedLRC("我爱你", "你是我的唯一", "Oh baby yeah", "Come on")
	if got := detectedWork(short, "en"); !slices.Equal(got, []string{"我爱你", "你是我的唯一"}) {
		t.Fatalf("选出 %q,要只有汉字那两行", got)
	}
	if *calls != 0 {
		t.Fatalf("词太少的组不该识别: 调了 %d 次", *calls)
	}
	if work := selectTranslationWork(short, "en", "", "", ""); work.undetected {
		t.Fatal("不识别的组不该算还没识别(不然触发判断一直当要翻)")
	}
}

// 逐行识别的假结果:英文行被认得很稳,外语段各自是那种语言,另有几类单行识别会认错的英文。
var mixedRules = []langRule{
	{"Je ne sais", sure("fr")},
	{"Mon cœur", sure("fr")},
	{"Viens danser", sure("fr")},
	{"Bienvenue mesdames", sure("fr")},
	{"Aku cinta", sure("id")},
	{"Baby baby", songLangGuess{dominant: "tr", probs: map[string]float64{"tr": 0.97, "en": 0.01}}},
	{"Sing na-na", songLangGuess{dominant: "hu", probs: map[string]float64{"hu": 0.95, "en": 0.02}}},
	{"mean 2 me", songLangGuess{dominant: "hr", probs: map[string]float64{"hr": 0.99}}},
	{"Ooh wah", songLangGuess{dominant: "id", probs: map[string]float64{"id": 0.99}}},
	{"Hasta la vista", songLangGuess{dominant: "es", probs: map[string]float64{"es": 0.95}}},
	{"forever and ever", sure("en")},
	{"I will love you", sure("en")},
	{"", sure("en")},
}

var englishVerse = []string{
	"We were dancing in the summer rain", "Every night I hear you call my name", "Hold me close and never let me go",
	"Walking down the empty road alone", "Shadows falling on the city lights", "Stay with me until the morning comes",
}

// 整组是目标语言的歌里,成段的外语(混唱、开头一句外语旁白)单独送,源语言记那一段的;英文行不送。
func TestTranslationSendsForeignRunsInTargetLanguageSong(t *testing.T) {
	useFakeSongLanguage(t, mixedRules...)
	song := timedLRC(slices.Concat([]string{"Bienvenue mesdames et messieurs ce soir"}, englishVerse[:3],
		[]string{"Je ne sais pas pourquoi tu pleures", "Mon cœur est toujours avec toi", "Viens danser avec moi ce soir"},
		englishVerse[3:])...)
	want := []string{"Bienvenue mesdames et messieurs ce soir", "Je ne sais pas pourquoi tu pleures",
		"Mon cœur est toujours avec toi", "Viens danser avec moi ce soir"}
	if got := detectedWork(song, "en"); !slices.Equal(got, want) {
		t.Fatalf("选出 %q,要 %q", got, want)
	}
	work := selectTranslationWork(song, "en", "", "", "")
	if src := work.sources.of("Mon cœur est toujours avec toi"); src != "fr" {
		t.Fatalf("法语段的源语言 = %q,要 fr", src)
	}
	if src := work.sources.of(englishVerse[0]); src != "en" {
		t.Fatalf("英文行的源语言 = %q,要整组的 en", src)
	}
}

// 单行识别认错的英文(叠词、拟声、Prince 式缩写、套话)不送。
func TestTranslationIgnoresMisdetectedEnglishLines(t *testing.T) {
	useFakeSongLanguage(t, mixedRules...)
	for _, noise := range []string{"Baby baby baby baby", "Sing na-na-na na-na-na", "U don't know what you're mean 2 me",
		"Ooh wah Baby", "Hasta la vista baby"} {
		song := timedLRC(slices.Concat(englishVerse[:3], []string{noise}, englishVerse[3:])...)
		if got := detectedWork(song, "en"); len(got) != 0 {
			t.Errorf("%q 不该送翻,选出 %q", noise, got)
		}
	}
}

// 字母不够整组判的组:有成段的外语也送(中文歌里夹的一句印尼语);目标西班牙语时中文歌里的英文句同样送。
func TestTranslationShortGroupForeignRun(t *testing.T) {
	calls, _ := useFakeSongLanguage(t, mixedRules...)
	song := timedLRC("我爱你", "Aku cinta kamu selamanya sayang", "你是我的唯一")
	if got := detectedWork(song, "en"); !slices.Equal(got, []string{"我爱你", "Aku cinta kamu selamanya sayang", "你是我的唯一"}) {
		t.Fatalf("选出 %q,印尼语那句也要送", got)
	}
	if *calls != 1 {
		t.Fatalf("短组要识别一次: 调了 %d 次", *calls)
	}
	song = timedLRC("我爱你", "I will love you till the end of time", "你是我的唯一")
	if got := detectedWork(song, "es"); !slices.Equal(got, []string{"我爱你", "I will love you till the end of time", "你是我的唯一"}) {
		t.Fatalf("目标西班牙语时英文句要送,选出 %q", got)
	}
	if got := detectedWork(song, "en"); !slices.Equal(got, []string{"我爱你", "你是我的唯一"}) {
		t.Fatalf("目标英语时英文句不送,选出 %q", got)
	}
}

func TestForeignRunShaped(t *testing.T) {
	cases := []struct {
		text, lang string
		want       bool
	}{
		{"Je ne sais pas pourquoi tu pleures", "fr", true},
		{"Hasta la vista", "es", false},
		{"U don't know what you're mean 2 me", "hr", false},
		{"Baby baby baby baby", "tr", false},
		{"Tick tick bang bang tick tick bang", "nl", false},
		{"I will love you till the end of time", "en", true},
		{"Oh oh oh yeah yeah", "en", false},
		{"Aku cinta kamu selamanya sayang", "id", true},
	}
	for _, c := range cases {
		if got := foreignRunShaped(c.text, c.lang); got != c.want {
			t.Errorf("foreignRunShaped(%q, %s) = %v,要 %v", c.text, c.lang, got, c.want)
		}
	}
	if got := lyricWords("L’amour, c'est don't-stop 2NITE"); !slices.Equal(got, []string{"l'amour", "c'est", "don't", "stop", "nite"}) {
		t.Fatalf("lyricWords = %q", got)
	}
}

func TestSongLanguageWorthDetecting(t *testing.T) {
	if songLanguageWorthDetecting(scriptLatin, "Oh baby yeah\nCome on") {
		t.Fatal("不同的词不到四个,不该识别")
	}
	if !songLanguageWorthDetecting(scriptLatin, "Aku cinta kamu selamanya") {
		t.Fatal("四个以上不同的词,该识别")
	}
	if songLanguageWorthDetecting(scriptHan, "我爱你我爱你我爱你我爱你") {
		t.Fatal("不用空格分词的文字字母不够时不识别")
	}
}

// 端上翻译按文字系统和源语言分批:同是拉丁字母,法语段跟英文行分开送。
func TestGroupTextsBySource(t *testing.T) {
	src := translationSources{lines: map[string]string{"Bonjour mon ami": "fr"}}
	got := groupTextsBySource([]string{"Hello there", "你好", "Bonjour mon ami", "Good night"}, src)
	if want := [][]int{{0, 3}, {2}, {1}}; !slices.EqualFunc(got, want, slices.Equal[[]int]) {
		t.Fatalf("分组 = %v,要 %v", got, want)
	}
}

// 目标中文:汉字行是中文、不识别,外文行照旧送翻。
func TestTranslationTargetChineseSkipsDetectionForHan(t *testing.T) {
	calls, seen := useFakeSongLanguage(t)
	got := detectedWork(timedLRC("我爱你", "你是我的唯一", "Baby I love you"), "zh-CN")
	if !slices.Equal(got, []string{"Baby I love you"}) {
		t.Fatalf("选出 %q,要只有英文那行", got)
	}
	if *calls != 0 || len(*seen) != 0 {
		t.Fatalf("目标中文时汉字和拉丁字母都不用识别: calls=%d seen=%q", *calls, *seen)
	}
}

// 目标俄语:乌克兰语歌送翻,俄语歌不送。
func TestTranslationTargetRussianSendsUkrainian(t *testing.T) {
	useFakeSongLanguage(t,
		langRule{"Я тебе кохаю", sure("uk")},
		langRule{"Я тебя люблю", sure("ru")},
	)
	uk := verse("Я тебе кохаю", "Ти моє життя")
	if got := detectedWork(uk, "ru"); len(got) != lineCount(uk) {
		t.Fatalf("乌克兰语歌配俄语目标该送翻,选出 %q", got)
	}
	if got := detectedWork(verse("Я тебя люблю", "Ты моя жизнь"), "ru"); len(got) != 0 {
		t.Fatalf("俄语歌配俄语目标不该送翻,选出 %q", got)
	}
}

// 目标阿拉伯语:识别器把波斯语报成阿拉伯语,按波斯语专用字母改判成波斯语、送翻;阿拉伯语歌不送。
func TestTranslationTargetArabicSendsPersian(t *testing.T) {
	useFakeSongLanguage(t, langRule{"", sure("ar")})
	if got := detectedWork(persianSong, "ar"); len(got) != lineCount(persianSong) {
		t.Fatalf("波斯语歌配阿拉伯语目标该送翻,选出 %q", got)
	}
	if got := detectedWork(arabicSong, "ar"); len(got) != 0 {
		t.Fatalf("阿拉伯语歌配阿拉伯语目标不该送翻,选出 %q", got)
	}
	work := selectTranslationWork(persianSong, "ar", "", "", "")
	if work.sources.scripts[scriptArabic] != "fa" {
		t.Fatalf("交给端上翻译的源语言 = %q,要 fa", work.sources.scripts[scriptArabic])
	}
}

// 目标日语:中文歌送翻;有假名的日文歌连只有汉字的行都不送、也不识别。
func TestTranslationTargetJapaneseSendsChinese(t *testing.T) {
	calls, _ := useFakeSongLanguage(t, langRule{"我爱你", sure("zh-Hans")})
	zh := verse("我爱你", "你是我的唯一")
	if got := detectedWork(zh, "ja"); len(got) != lineCount(zh) {
		t.Fatalf("中文歌配日语目标该送翻,选出 %q", got)
	}
	*calls = 0
	if got := detectedWork(verse("君が好きだよ", "永遠の愛", "桜舞う"), "ja"); len(got) != 0 {
		t.Fatalf("日文歌配日语目标不该送翻,选出 %q", got)
	}
	if *calls != 0 {
		t.Fatal("有假名的日文歌不用识别汉字行")
	}
}

// 识别不可用(系统太老、helper 不在)时同文字的行照旧不送,跟只看文字系统时一样;只问一次。
func TestTranslationDetectionUnavailableKeepsSameScriptLines(t *testing.T) {
	calls, _ := useFakeSongLanguage(t)
	saved := songLanguageDetector
	songLanguageDetector = func(ctx context.Context, texts []string) ([]songLangGuess, error) {
		_, _ = saved(ctx, texts)
		return nil, errOnDeviceUnavailable
	}
	for i := 0; i < 2; i++ {
		if got := detectedWork(germanSong, "en"); len(got) != 0 {
			t.Fatalf("认不出语种时不该送翻,选出 %q", got)
		}
	}
	if *calls != 1 {
		t.Fatalf("认不出来也要记住,不该每轮都问: 调了 %d 次", *calls)
	}
}

// 还没识别时触发判断先算要翻;识别出是英语之后,同一份歌词的判断要跟着变(memo 不能停在旧结论上)。
func TestTranslatableMemoFollowsDetection(t *testing.T) {
	useFakeSongLanguage(t, latinRules...)
	key := enrichKey("Someone", "Love Song", "Album")
	if !translatableMemoFor(key, englishSong, "en", "") {
		t.Fatal("还没识别时同文字的组先当要翻")
	}
	detectTranslationLanguages(context.Background(), englishSong, "en", "Someone", "Love Song")
	if translatableMemoFor(key, englishSong, "en", "") {
		t.Fatal("识别出英语之后同一份歌词该判不用翻")
	}
	if !translatableMemoFor(key, germanSong, "en", "") {
		t.Fatal("德语歌照旧要翻")
	}
}

// 英文歌配英语目标:识别完一行不剩,不打翻译接口、不记失败、不烧重试。
func TestBackfillSameLanguageSongBurnsNoRetry(t *testing.T) {
	useFakeSongLanguage(t, latinRules...)
	var requests int32
	srv := fakeMyMemory(t, func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&requests, 1)
		http.Error(w, "should not be called", http.StatusInternalServerError)
	})
	savedOnDevice := onDeviceTranslator
	onDeviceTranslator = func(context.Context, string, string, []string) ([]string, error) {
		atomic.AddInt32(&requests, 1)
		return nil, errOnDeviceUnavailable
	}
	savedFeatures, savedCache, savedPath, savedBase, savedDir, savedClient :=
		features(), enrichCache, enrichPath, translateBaseURL, lyricsDir(), translateClient
	t.Cleanup(func() {
		onDeviceTranslator = savedOnDevice
		setFeatures(savedFeatures)
		enrichCache, enrichPath, translateBaseURL, translateClient = savedCache, savedPath, savedBase, savedClient
		setLyricsDir(savedDir)
	})
	featuresRef().LyricsMachineTranslation = true
	featuresRef().LyricsTranslationLanguage = "en"
	translateBaseURL = srv.URL
	translateClient = srv.Client()
	setLyricsDir("")
	enrichPath = filepath.Join(t.TempDir(), "enrich-cache.json")

	key := enrichKey("Someone", "Love Song", "Album")
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(englishSong)}})
	if !needsTranslationBackfill(enrichCache.at(key), key) {
		t.Fatal("还没识别时先当要翻,才会起这一轮")
	}
	translationInflight = map[string]bool{key: true}
	backfillTranslation(key)

	e := enrichCache.at(key)
	if e.TranslationRetryCount != 0 || e.TranslationTS != 0 || !e.LyricsTr.IsZero() {
		t.Fatalf("没东西可翻不该记尝试: retry=%d ts=%d tr=%q", e.TranslationRetryCount, e.TranslationTS, e.LyricsTr.String())
	}
	if n := atomic.LoadInt32(&requests); n != 0 {
		t.Fatalf("英文歌配英语目标打了 %d 次翻译", n)
	}
	if needsTranslationBackfill(e, key) {
		t.Fatal("识别过之后触发判断不该再起翻译")
	}
}

// 送翻用的文字系统把希腊、希伯来、天城文从拉丁字母里分出来:目标印地语时英文歌要翻,印地语歌不用。
func TestTranslationScriptSeparatesNonLatinAlphabets(t *testing.T) {
	cases := map[string]lyricScript{
		"Σ' αγαπώ πολύ": scriptGreek,
		"אני אוהב אותך": scriptHebrew,
		"मैं तुमसे प्यार करता हूँ": scriptDevanagari,
		"আমি তোমাকে ভালোবাসি":      scriptOtherLetters,
		"I love you": scriptLatin,
	}
	for text, want := range cases {
		if got := translationScript(text); got != want {
			t.Errorf("translationScript(%q) = %d,要 %d", text, got, want)
		}
	}
	useFakeSongLanguage(t, latinRules...)
	if got := detectedWork(englishSong, "hi"); len(got) != lineCount(englishSong) {
		t.Fatalf("英文歌配印地语目标该送翻,选出 %q", got)
	}
	if got := detectedWork(verse("मैं तुमसे प्यार करता हूँ", "तुम मेरी जान हो"), "hi"); len(got) != 0 {
		t.Fatalf("印地语歌配印地语目标不该送翻,选出 %q", got)
	}
	if got := detectedWork(timedLRC("Σ' αγαπώ πολύ"), "en"); len(got) != 1 {
		t.Fatalf("希腊语歌配英语目标该送翻,选出 %q", got)
	}
}

// Deezer 译文判文字跟 targetScripts 同一套分法:目标希腊语时希腊文译文收、退回的英文不收。
func TestDeezerTranslationFitsSeparatedScripts(t *testing.T) {
	cases := []struct {
		tr, target string
		want       bool
	}{
		{"Σ' αγαπώ πολύ\nΕίσαι η ζωή μου", "el", true},
		{"I love you so much\nYou are my life", "el", false},
		{"मैं तुमसे प्यार करता हूँ", "hi", true},
		{"I love you so much", "hi", false},
		{"我爱你\n你是我的一切", "zh-CN", true},
		{"I love you so much", "zh-CN", false},
		{"I love you so much", "de", true},
	}
	for _, c := range cases {
		if got := deezerTranslationFitsLanguage(c.tr, c.target); got != c.want {
			t.Errorf("deezerTranslationFitsLanguage(%q, %s) = %v,要 %v", c.tr, c.target, got, c.want)
		}
	}
}

// helper detect 模式的输出(lyrics-translate/main.swift 的 DetectOutput)解析:字段名是跨进程契约。
func TestParseDetectOutput(t *testing.T) {
	out := []byte(`{"ok":true,"languages":[{"dominant":"de","hypotheses":{"de":0.99,"nl":0.01}},{"dominant":"","hypotheses":{}}]}`)
	got, err := parseDetectOutput(out, nil, 2)
	if err != nil {
		t.Fatal(err)
	}
	if got[0].dominant != "de" || got[0].probs["de"] != 0.99 || got[1].dominant != "" {
		t.Fatalf("解析结果 %+v", got)
	}
	if _, err := parseDetectOutput(out, nil, 3); err == nil {
		t.Fatal("条数对不上要报错,不能错位")
	}
	if _, err := parseDetectOutput([]byte(`{"ok":false,"reason":"bad-input"}`), nil, 1); err == nil {
		t.Fatal("ok=false 要报错")
	}
}

// 波斯语改判只看阿拉伯语那一项,别的语种原样。
// 逐行结果按字母数加权:开头一句外语旁白压不过整首英文;认不出来的行不计。
func TestMergeLineGuesses(t *testing.T) {
	lines := []string{"Nuestra presentacion especial comenzara en breve", "Good morning ladies and gentlemen", "And I am here to rock your world", "Ay"}
	guesses := []songLangGuess{sure("es"), sure("en"), sure("en"), {}}
	g := mergeLineGuesses(lines, guesses)
	if g.dominant != "en" || g.probs["en"] < 0.5 || g.probs["es"] > 0.5 {
		t.Fatalf("英文为主的歌该合计成英语: %+v", g)
	}
	if g := mergeLineGuesses([]string{"Ay"}, []songLangGuess{{}}); g.dominant != "" {
		t.Fatalf("全都认不出来该是空结果: %+v", g)
	}
}

func TestPersianFromArabicGuess(t *testing.T) {
	ar := songLangGuess{dominant: "ar", probs: map[string]float64{"ar": 1}}
	if g := persianFromArabicGuess("چشمان تو مثل گل پاییز", ar); g.dominant != "fa" || g.probs["fa"] != 1 {
		t.Fatalf("波斯语专用字母多,该改判成波斯语: %+v", g)
	}
	if g := persianFromArabicGuess("الحياة جميلة معك", ar); g.dominant != "ar" {
		t.Fatalf("阿拉伯语歌不该改判: %+v", g)
	}
	ur := songLangGuess{dominant: "ur", probs: map[string]float64{"ur": 0.9998, "ar": 0.0002}}
	if g := persianFromArabicGuess("چشمان تو مثل گل پاییز\nدلم پیش تو مانده", ur); g.dominant != "fa" || g.probs["fa"] != 1 || g.probs["ur"] != 0 {
		t.Fatalf("没有乌尔都语专用字母的波斯语歌该改判成波斯语: %+v", g)
	}
	if g := persianFromArabicGuess("میں تم سے پیار کرتا ہوں، دل کی دھڑکن", ur); g.dominant != "ur" {
		t.Fatalf("乌尔都语歌不该改判: %+v", g)
	}
}

// 阿拉伯字母的组跟目标文字不同时照样整组送,识别器把波斯语报成乌尔都语,按字母改判成波斯语、源语言交 fa;阿拉伯语、
// 乌尔都语、普什图语歌不交源语言,照旧由 helper 自己认。
func TestTranslationPersianSourceWhenScriptDiffers(t *testing.T) {
	urduSong := verse("میں تم سے پیار کرتا ہوں", "دل کی دھڑکن تیرے نام", "یہ رات بہت لمبی ہے")
	pashtoSong := verse("زه تا سره مینه لرم", "ستا سترګې ډېرې ښکلې دي", "راشه چې ګډ شو")
	cases := []struct {
		name, lyrics, guess, source string
	}{
		{"fa", persianSong, "ur", "fa"},
		{"fa-as-ar", persianSong, "ar", "fa"},
		{"ar", arabicSong, "ar", ""},
		{"ur", urduSong, "ur", ""},
		{"ps", pashtoSong, "ur", ""},
	}
	for _, target := range []string{"en", "zh-CN"} {
		for _, c := range cases {
			useFakeSongLanguage(t, langRule{"", sure(c.guess)})
			if got := detectedWork(c.lyrics, target); len(got) != lineCount(c.lyrics) {
				t.Errorf("%s 配 %s 目标该整首送翻,选出 %q", c.name, target, got)
			}
			work := selectTranslationWork(c.lyrics, target, "", "", "")
			if got := work.sources.of(work.uniqueTexts[0]); got != c.source {
				t.Errorf("%s 配 %s 目标交给端上翻译的源语言 = %q,要 %q", c.name, target, got, c.source)
			}
			if work.undetected {
				t.Errorf("%s 配 %s 目标:文字跟目标不同的组不该算没识别过", c.name, target)
			}
		}
	}
}

// 认不出来(helper 不在、超时)、还没识别时,阿拉伯字母的组照旧整组送、不交源语言。
func TestTranslationPersianSourceNeedsDetection(t *testing.T) {
	calls, _ := useFakeSongLanguage(t)
	if work := selectTranslationWork(persianSong, "en", "", "", ""); len(work.uniqueTexts) != lineCount(persianSong) ||
		work.sources.of(work.uniqueTexts[0]) != "" || work.undetected {
		t.Fatalf("还没识别时该整首送、不交源语言: %+v", work.sources)
	}
	if got := detectedWork(persianSong, "en"); len(got) != lineCount(persianSong) {
		t.Fatalf("认不出来也该整首送翻,选出 %q", got)
	}
	if *calls != 1 {
		t.Fatalf("该识别一次: 调了 %d 次", *calls)
	}
	if work := selectTranslationWork(persianSong, "en", "", "", ""); work.sources.of(work.uniqueTexts[0]) != "" {
		t.Fatalf("认不出来时不该交源语言: %+v", work.sources)
	}
}

// 波斯语歌配英语目标、只开本机两级:端上翻译收到 fa(不支持,交给下一级),Bergamot 收到 fa、用波斯语模型翻出来。
// helper 自己认会认成乌尔都语、去找没装的乌尔都语模型。
func TestPersianSongReachesBergamotAsPersian(t *testing.T) {
	useFakeSongLanguage(t, langRule{"", sure("ur")})
	var mu sync.Mutex
	var onDeviceSources, bergamotSources []string
	useFakeOnDevice(t, func(_ context.Context, source, _ string, _ []string) ([]string, error) {
		mu.Lock()
		defer mu.Unlock()
		onDeviceSources = append(onDeviceSources, source)
		return nil, withMissingSource(errOnDevicePackMissing, "ur")
	})
	useFakeBergamot(t, func(_ context.Context, source, _ string, lines []string) ([]string, error) {
		mu.Lock()
		defer mu.Unlock()
		bergamotSources = append(bergamotSources, source)
		if source != "fa" {
			return nil, withMissingSource(errBergamotModelMissing, "ur")
		}
		return translateAll("伯", lines), nil
	})
	setOnDeviceOnly(true)
	res, err := machineTranslateLRCWithBase(context.Background(), http.DefaultClient, "http://127.0.0.1:1", persianSong, "en", "", "")
	if err != nil || len(parseLRCLines(res.lrc)) != lineCount(persianSong) {
		t.Fatalf("err=%v lrc=%q engines=%q", err, res.lrc, res.engines)
	}
	if !slices.Equal(onDeviceSources, []string{"fa"}) || !slices.Equal(bergamotSources, []string{"fa"}) {
		t.Fatalf("源语言: 端上 %q, Bergamot %q,都要 fa", onDeviceSources, bergamotSources)
	}
}

// 识别器不认识的语言(第一名不够把握、目标语言几乎为零):整组送,源语言记认不准。本机几级不碰这些行,留给 Google
// 自己认;只开本机几级时不翻,也不当本机接不住(不会每次播放都再试)。
func TestUnrecognizedLanguageSkipsLocalEngines(t *testing.T) {
	useFakeSongLanguage(t, latinRules...)
	detectTranslationLanguages(context.Background(), swahiliSong, "en", "", "")
	work := selectTranslationWork(swahiliSong, "en", "", "", "")
	if len(work.uniqueTexts) != lineCount(swahiliSong) {
		t.Fatalf("斯瓦希里语配英语目标该整首送翻,选出 %q", work.uniqueTexts)
	}
	if src := work.sources.of("Moyo wangu unakuita kila siku"); src != translationSourceUnknown {
		t.Fatalf("源语言 = %q,要 %q", src, translationSourceUnknown)
	}
	if got := detectedWork(swahiliSong, "es"); len(got) != lineCount(swahiliSong) {
		t.Fatalf("配西语目标同样该整首送翻,选出 %q", got)
	}

	var local atomic.Int32
	useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		local.Add(1)
		return translateAll("端", lines), nil
	})
	useFakeBergamot(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		local.Add(1)
		return translateAll("伯", lines), nil
	})
	var google int32
	setupTranslateStart(t)
	googleServer(t, "ok", &google)
	setTranslationEngineOrder(translationEngineApple, translationEngineBergamot, translationEngineGoogle)
	res, err := machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, swahiliSong, "en", "", "")
	if err != nil || lineCount(res.lrc) != lineCount(swahiliSong) || res.engines != fmt.Sprintf("google=%d", lineCount(swahiliSong)) {
		t.Fatalf("err=%v engines=%q lrc=%q", err, res.engines, res.lrc)
	}
	if n := local.Load(); n != 0 || google != 1 {
		t.Fatalf("本机几级被调了 %d 次(要 0),Google %d 次(要 1)", n, google)
	}

	setOnDeviceOnly(true)
	res, err = machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, swahiliSong, "en", "", "")
	if err != nil || res.lrc != "" || local.Load() != 0 {
		t.Fatalf("只开本机几级:err=%v lrc=%q 本机调用 %d 次", err, res.lrc, local.Load())
	}
}

func TestOtherArabicScriptLettersBlockPersian(t *testing.T) {
	ur := songLangGuess{dominant: "ur", probs: map[string]float64{"ur": 0.99}}
	for _, text := range []string{"ستا سترګې ډېرې ښکلې دي", "من تۆم خۆش دەوێت"} {
		if g := persianFromArabicGuess(text, ur); g.dominant != "ur" {
			t.Errorf("%q 有波斯语不用的字母,不该改判成波斯语: %+v", text, g)
		}
	}
}
