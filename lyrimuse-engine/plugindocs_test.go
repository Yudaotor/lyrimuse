package main

import (
	"encoding/json"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"unicode"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/tsdecl"
)

// docs/plugins 下的类型声明(lyrimuse-plugin.d.ts)和几份文档跟引擎对得上:声明里清单、查询、条目、歌词结果、错误码的
// 名字跟引擎实际读写的一一对应,引擎多一个、声明多一个都红;文档里的站内链接都指得到东西。ctx 那一半分两步:
// internal/pluginhost 的 TestScriptAPISurfaceMatchesTheRecordedList 拿真的运行时核一份记录(它的 testdata/script-api.json),
// 这里的 TestPluginTypeDeclarationMatchesTheScriptAPI 拿同一份记录核声明。声明在模块目录之外,只有主包的测试读它:
// 提交校验按「哪些测试读了改过的模块外文件」挑测试时只看主包(scripts/go-test-plan.py)。

const (
	pluginDocsDir      = "../docs/plugins"
	pluginTypeDeclFile = "lyrimuse-plugin.d.ts"
)

func pluginTypeDecl(t *testing.T) string {
	t.Helper()
	return readSource(t, filepath.Join(pluginDocsDir, pluginTypeDeclFile))
}

// pluginDeclFields:声明里一个接口有名字的成员,排好序。
func pluginDeclFields(t *testing.T, decl, name string) []string {
	t.Helper()
	names, ok := tsdecl.FieldNames(decl, name)
	if !ok {
		t.Fatalf("类型声明里没有 export interface %s", name)
	}
	return names
}

// pluginDeclMember:声明里一个接口的一个成员。
func pluginDeclMember(t *testing.T, decl, name, member string) tsdecl.Member {
	t.Helper()
	members, _ := tsdecl.Interface(decl, name)
	for _, m := range members {
		if m.Name == member {
			return m
		}
	}
	t.Fatalf("类型声明的 %s 里没有 %s", name, member)
	return tsdecl.Member{}
}

// pluginDeclOptional:声明里一个接口标成可选的成员,排好序。
func pluginDeclOptional(t *testing.T, decl, name string) []string {
	t.Helper()
	var out []string
	for _, field := range pluginDeclFields(t, decl, name) {
		if pluginDeclMember(t, decl, name, field).Optional {
			out = append(out, field)
		}
	}
	return out
}

// pluginDeclLiterals:声明里一个类型别名(字面量的联合)的取值。
func pluginDeclLiterals(t *testing.T, decl, name string) []string {
	t.Helper()
	alias, ok := tsdecl.Alias(decl, name)
	if !ok {
		t.Fatalf("类型声明里没有 export type %s", name)
	}
	return tsdecl.StringLiterals(alias)
}

// pluginGoFunc 取 src 里以 signature 开头的那个顶层函数的全文。
func pluginGoFunc(t *testing.T, src, signature string) string {
	t.Helper()
	start := strings.Index(src, "\n"+signature)
	if start < 0 {
		t.Fatalf("源码里没有 %s", signature)
	}
	end := strings.Index(src[start:], "\n}\n")
	if end < 0 {
		t.Fatalf("%s 没有收尾", signature)
	}
	return src[start : start+end]
}

// pluginSourceKeys:body 里匹配 pattern 的第一个分组,去重。
func pluginSourceKeys(body, pattern string) []string {
	var out []string
	for _, m := range regexp.MustCompile(pattern).FindAllStringSubmatch(body, -1) {
		if !slices.Contains(out, m[1]) {
			out = append(out, m[1])
		}
	}
	return out
}

// wantSameNames:两边的名字是同一批(不看先后)。
func wantSameNames(t *testing.T, what string, declared, actual []string) {
	t.Helper()
	declared, actual = slices.Sorted(slices.Values(declared)), slices.Sorted(slices.Values(actual))
	if len(actual) == 0 {
		t.Errorf("%s:引擎这一侧一个名字都没取到,取法要跟着源码改", what)
		return
	}
	if !slices.Equal(declared, actual) {
		t.Errorf("%s 对不上:\n类型声明:%v\n引擎:    %v", what, declared, actual)
	}
}

func pluginUnion(lists ...[]string) []string {
	var out []string
	for _, list := range lists {
		for _, s := range list {
			if !slices.Contains(out, s) {
				out = append(out, s)
			}
		}
	}
	return out
}

// 声明里的清单:字段、provides 的取值、limits 和 probe 的键、rounds / requery 的取值、apiVersion 跟清单校验认的一样;
// 每个字段写上合法的值,整份过校验、没有警告;声明里没标可选的字段恰好是去掉就被拒的那几个。
func TestPluginTypeDeclarationMatchesTheManifestRules(t *testing.T) {
	decl := pluginTypeDecl(t)
	src := readSource(t, "pluginmanifest.go")
	wantSameNames(t, "Manifest 的字段", pluginDeclFields(t, decl, "Manifest"), pluginManifestFields)
	wantSameNames(t, "Provides 的取值", pluginDeclLiterals(t, decl, "Provides"), pluginProvides)
	wantSameNames(t, "ExternalIdKey 的取值", pluginDeclLiterals(t, decl, "ExternalIdKey"), pluginExternalIDKeys)
	wantSameNames(t, "PeerIdKey 的取值", pluginDeclLiterals(t, decl, "PeerIdKey"), pluginPeerIDKeys)
	for field, want := range map[string]string{"Manifest": "PeerIdKey[]", "Query": "Partial<Record<PeerIdKey, string>>"} {
		if got := pluginDeclMember(t, decl, field, "peerIds").Type; got != want {
			t.Errorf("%s.peerIds 的类型是 %q,该用 PeerIdKey 写成 %q", field, got, want)
		}
	}
	for field, want := range map[string]string{"Manifest": "ExternalIdKey[]", "Query": "Partial<Record<ExternalIdKey, string>>"} {
		if got := pluginDeclMember(t, decl, field, "externalIds").Type; got != want {
			t.Errorf("%s.externalIds 的类型是 %q,该用 ExternalIdKey 写成 %q", field, got, want)
		}
	}
	limits := pluginGoFunc(t, src, "func (v *pluginManifestValidator) limits(")
	wantSameNames(t, "ManifestLimits 的字段", pluginDeclFields(t, decl, "ManifestLimits"), pluginSourceKeys(limits, `(?:whole\(|given\[)"(\w+)"`))
	probe := pluginGoFunc(t, src, "func (v *pluginManifestValidator) probe(")
	wantSameNames(t, "ManifestProbe 的字段", pluginDeclFields(t, decl, "ManifestProbe"), pluginSourceKeys(probe, "`json:\"(\\w+)\"`"))
	settings := pluginGoFunc(t, src, "func (v *pluginManifestValidator) settings(")
	wantSameNames(t, "ManifestSetting 的字段", pluginDeclFields(t, decl, "ManifestSetting"), pluginSourceKeys(settings, `(?:text\(|item\[)"(\w+)"`))
	folder := pluginGoFunc(t, src, "func (v *pluginManifestValidator) folder(")
	wantSameNames(t, "ManifestFolder 的字段", pluginDeclFields(t, decl, "ManifestFolder"), pluginSourceKeys(folder, `given\["(\w+)"\]`))
	wantSameNames(t, "ManifestSetting.type 的取值", tsdecl.StringLiterals(pluginDeclMember(t, decl, "ManifestSetting", "type").Type), []string{pluginSettingText, pluginSettingSecret})
	modes := pluginGoFunc(t, src, "func (v *pluginManifestValidator) modes(")
	for _, field := range []string{"rounds", "requery"} {
		declared := tsdecl.StringLiterals(pluginDeclMember(t, decl, "Manifest", field).Type)
		wantSameNames(t, "Manifest."+field+" 的取值", declared, pluginSourceKeys(modes, field+` != "(\w+)"`))
	}
	wantSameNames(t, "Manifest.apiVersion", tsdecl.StringLiterals(pluginDeclMember(t, decl, "Manifest", "apiVersion").Type), []string{pluginAPIVersion})
	if !strings.Contains(decl, "Script interface version "+pluginAPIVersion+".") {
		t.Errorf("类型声明的头注要写明接口版本 %s", pluginAPIVersion)
	}

	limitValues := map[string]any{}
	for _, key := range pluginDeclFields(t, decl, "ManifestLimits") {
		limitValues[key] = 1
	}
	full := map[string]any{
		"id": "com.example.typed", "name": "Typed", "version": "1.0.0", "apiVersion": pluginAPIVersion, "minLyrimuse": "1.0.0",
		"author": "Someone", "description": "Lyrics from a server I run myself", "homepage": "https://lyrics.example.com",
		"hosts": []string{"lyrics.example.com"}, "provides": pluginDeclLiterals(t, decl, "Provides"), "rounds": "onDemand", "requery": "self",
		"isrcLookup": true, "lyricsRevision": 2, "limits": limitValues, "probe": map[string]any{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 214},
		"externalIds": pluginDeclLiterals(t, decl, "ExternalIdKey"), "peerIds": pluginDeclLiterals(t, decl, "PeerIdKey"),
		"updateURL": "https://lyrics.example.com/source.js", "publicKey": pluginTestPublicKey(pluginTestSigningKey("docs")),
		"settings": []any{map[string]any{"name": "token", "type": "secret", "label": "Access token", "description": "From the admin page", "placeholder": "abc", "required": true}},
		"folder":   map[string]any{"description": "The folder with your .lrc files", "required": true},
	}
	wantSameNames(t, "这条测试写全的清单", pluginDeclFields(t, decl, "Manifest"), slices.Collect(maps.Keys(full)))
	if _, warnings, err := parsePluginManifest(mustJSON(full), pluginManifestOptions{}); err != nil || len(warnings) != 0 {
		t.Fatalf("声明里的字段都写上,清单该过校验、没有警告:%v %+v", err, warnings)
	}
	for _, field := range pluginDeclFields(t, decl, "Manifest") {
		without := maps.Clone(full)
		delete(without, field)
		_, _, err := parsePluginManifest(mustJSON(without), pluginManifestOptions{})
		if optional := pluginDeclMember(t, decl, "Manifest", field).Optional; optional != (err == nil) {
			t.Errorf("Manifest.%s:声明里可选=%v,去掉它之后清单校验的结果是 %v", field, optional, err)
		}
	}
}

// 声明里的查询、条目、歌词结果跟引擎发出去、读进来的键一样:查询对着 pluginWireQuery 实际写出的键,可选的恰好是引擎
// 不知道就不带的那几个;条目和歌词结果对着解码器读的键,必填的恰好是缺了就丢掉这一条的那几个。
func TestPluginTypeDeclarationMatchesTheWireShapes(t *testing.T) {
	decl := pluginTypeDecl(t)
	wire := pluginWireQuery(&TwoStageQuery{
		Title: "t", Artist: "a", Album: "b", DurationSecs: 1, CleanTitle: "t", PrimaryArtist: "a", Artists: []string{"a"},
		SearchTitle: "t", SearchArtist: "a", Attempt: SearchAttempt{Index: 1, Count: 1, Variant: searchVariantPrimary},
		ISRC: "USRC17607839", ExternalIDs: map[string]string{"k": "v"}, PeerIDs: map[string]string{"k": "v"}, Language: songLanguageCantonese, TranslationTarget: "y", UILanguage: "en",
		Round: twoStageRoundPlaying,
	})
	keys := func(m map[string]any) []string { return slices.Collect(maps.Keys(m)) }
	// 接口里留了位置、这一版引擎不发的键。
	reserved := []string{}
	for _, key := range reserved {
		if _, sent := wire[key]; sent {
			t.Errorf("引擎已经在发 query.%s,类型声明里它不该再标成没发", key)
		}
	}
	wantSameNames(t, "Query 的字段", pluginDeclFields(t, decl, "Query"), pluginUnion(keys(wire), reserved))
	bare := pluginWireQuery(&TwoStageQuery{})
	var omitted []string
	for key := range wire {
		if _, always := bare[key]; !always {
			omitted = append(omitted, key)
		}
	}
	wantSameNames(t, "Query 里可选的字段", pluginDeclOptional(t, decl, "Query"), pluginUnion(omitted, reserved))
	wantSameNames(t, "SearchWords 的字段", pluginDeclFields(t, decl, "SearchWords"), keys(wire["search"].(map[string]any)))
	wantSameNames(t, "SearchAttempt 的字段", pluginDeclFields(t, decl, "SearchAttempt"), keys(wire["attempt"].(map[string]any)))
	wantSameNames(t, "SearchVariant 的取值", pluginDeclLiterals(t, decl, "SearchVariant"),
		[]string{searchVariantPrimary, searchVariantTitleOnly, searchVariantRawTitle, searchVariantNormalized})
	wantSameNames(t, "Round 的取值", pluginDeclLiterals(t, decl, "Round"),
		[]string{twoStageRoundPlaying, twoStageRoundQueue, twoStageRoundManual, twoStageRoundBackground})

	src := readSource(t, "pluginlyrics.go")
	item := pluginGoFunc(t, src, "func (d pluginLyricsDecoder) item(")
	payload := pluginGoFunc(t, src, "func (d pluginLyricsDecoder) payload(")
	timeline := pluginGoFunc(t, src, "func pluginTimelineTTML(")
	span := pluginSourceKeys(pluginGoFunc(t, src, "func pluginTimelineSpan("), `fields\["(\w+)"\]`)
	segment := pluginGoFunc(t, src, "func pluginTimelineSegments(")
	wantSameNames(t, "Item 的字段", pluginDeclFields(t, decl, "Item"), pluginSourceKeys(item, `fields\["(\w+)"\]`))
	wantSameNames(t, "LyricsResult 的字段", pluginDeclFields(t, decl, "LyricsResult"), pluginSourceKeys(payload, `fields\["(\w+)"\]`))
	wantSameNames(t, "Translation 的字段", pluginDeclFields(t, decl, "Translation"), pluginSourceKeys(payload, `tr\["(\w+)"\]`))
	wantSameNames(t, "Romanization 的字段", pluginDeclFields(t, decl, "Romanization"), pluginSourceKeys(payload, `roma\["(\w+)"\]`))
	var wordFields, wordFormats []string
	for _, name := range []string{"TimelineWords", "TtmlWords", "EnhancedLrcWords"} {
		wordFields = pluginUnion(wordFields, pluginDeclFields(t, decl, name))
		wordFormats = pluginUnion(wordFormats, tsdecl.StringLiterals(pluginDeclMember(t, decl, name, "format").Type))
	}
	wantSameNames(t, "逐字歌词三种格式的字段", wordFields, pluginUnion(pluginSourceKeys(payload, `words\["(\w+)"\]`), pluginSourceKeys(timeline, `words\["(\w+)"\]`)))
	wantSameNames(t, "words.format 的取值", wordFormats, pluginWordFormats)
	wantSameNames(t, "TimelineLine 的字段", pluginDeclFields(t, decl, "TimelineLine"), pluginUnion(pluginSourceKeys(timeline, `fields\["(\w+)"\]`), span))
	wantSameNames(t, "TimelineSegment 的字段", pluginDeclFields(t, decl, "TimelineSegment"), pluginUnion(pluginSourceKeys(segment, `fields\["(\w+)"\]`), span))
	if optional := pluginDeclOptional(t, decl, "LyricsResult"); len(optional) != len(pluginDeclFields(t, decl, "LyricsResult")) {
		t.Errorf("LyricsResult 的字段都是可选的,声明里可选的只有 %v", optional)
	}

	fullItem := map[string]any{
		"id": "1", "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 214, "isrc": "QZ0000000001",
		"language": "cmn", "hasSynced": true, "lyrics": map[string]any{"plain": "Paper lanterns in the rain"},
	}
	wantSameNames(t, "这条测试写全的条目", pluginDeclFields(t, decl, "Item"), keys(fullItem))
	for _, field := range pluginDeclFields(t, decl, "Item") {
		without := maps.Clone(fullItem)
		delete(without, field)
		items, _ := pluginLyricsDecoder{}.items(mustJSON(map[string]any{"items": []any{without}}))
		if optional := pluginDeclMember(t, decl, "Item", field).Optional; optional != (len(items) == 1) {
			t.Errorf("Item.%s:声明里可选=%v,去掉它之后引擎收下 %d 条", field, optional, len(items))
		}
	}

	if !containsCode(readSource(t, "pluginhostapi.go"), `reason := "invalid"`) {
		t.Error("host/match 对不合规条目的判词不再是 invalid,类型声明的 MatchReason 要跟着改")
	}
	wantSameNames(t, "MatchReason 的取值", pluginDeclLiterals(t, decl, "MatchReason"),
		[]string{gateReasonTitle, gateReasonArtist, gateReasonVersion, gateReasonLanguage, gateReasonDuration, "invalid"})
}

// 声明里 ctx 那一半(ctx 的成员、它交回的各个对象、几组选项)跟运行时的记录一样。记录由 internal/pluginhost 的测试对着
// 真的运行时守着。
func TestPluginTypeDeclarationMatchesTheScriptAPI(t *testing.T) {
	decl := pluginTypeDecl(t)
	var recorded map[string][]string
	if err := json.Unmarshal([]byte(readSource(t, "internal/pluginhost/testdata/script-api.json")), &recorded); err != nil {
		t.Fatal(err)
	}
	if len(recorded) == 0 {
		t.Fatal("运行时的记录是空的")
	}
	for name, names := range recorded {
		wantSameNames(t, name+" 的成员", pluginDeclFields(t, decl, name), names)
	}
}

// 声明里的错误码跟协议目录(protocol.json)和 plugin-host 认的一样:ctx.error 的代码、host/* 被拒时的 reason、limit。
func TestPluginTypeDeclarationMatchesTheErrorCatalog(t *testing.T) {
	decl := pluginTypeDecl(t)
	cat := ppLoadCatalog(t)
	values := func(code int) []string {
		for _, e := range cat.Errors {
			if e.Code == code {
				return e.Values
			}
		}
		t.Fatalf("protocol.json 里没有错误码 %d", code)
		return nil
	}
	// plugin-host 自己造、脚本抛不出来的两个调用阶段代码。
	hostMade := []string{"SCRIPT_ERROR", "BAD_RESULT"}
	var thrown []string
	for _, code := range cat.PluginErrors.Call {
		if !slices.Contains(hostMade, code) {
			thrown = append(thrown, code)
		}
	}
	if len(thrown)+len(hostMade) != len(cat.PluginErrors.Call) {
		t.Fatalf("protocol.json 的调用阶段代码里少了 %v", hostMade)
	}
	wantSameNames(t, "ErrorCode 的取值", pluginDeclLiterals(t, decl, "ErrorCode"), thrown)
	prelude := readSource(t, "internal/pluginhost/prelude.js")
	callCodes := regexp.MustCompile(`CALL_CODES = new Set\(\[([^\]]*)\]\)`).FindStringSubmatch(prelude)
	if callCodes == nil {
		t.Fatal("prelude.js 里没找到 CALL_CODES")
	}
	wantSameNames(t, "ErrorCode 跟 plugin-host 认的代码", pluginDeclLiterals(t, decl, "ErrorCode"), tsdecl.StringLiterals(callCodes[1]))

	wantSameNames(t, "DeniedReason 的取值", pluginDeclLiterals(t, decl, "DeniedReason"), values(-32803))
	wantSameNames(t, "TransportReason 的取值", pluginDeclLiterals(t, decl, "TransportReason"), values(-32804))
	wantSameNames(t, "ThrottledReason 的取值", pluginDeclLiterals(t, decl, "ThrottledReason"), values(-32805))
	// 只出现在 lyrics/* 应答里、脚本看不到的几项上限。
	callOnly := []string{"resultBytes", "inFlightCalls", "jsTime", "memory"}
	seen := pluginDeclLiterals(t, decl, "ExceededLimit")
	for _, limit := range seen {
		if slices.Contains(callOnly, limit) {
			t.Errorf("ExceededLimit 里的 %s 是脚本看不到的上限", limit)
		}
	}
	wantSameNames(t, "ExceededLimit 加上脚本看不到的上限", pluginUnion(seen, callOnly), values(-32802))

	for _, m := range regexp.MustCompile(`-32\d{3}`).FindAllString(decl, -1) {
		code, _ := strconv.Atoi(m)
		if !slices.ContainsFunc(cat.Errors, func(e ppErrorCode) bool { return e.Code == code }) {
			t.Errorf("类型声明里写的 %s 不是协议的错误码", m)
		}
	}
}

// pluginDocAnchor 把一个 Markdown 标题变成 GitHub 给它的锚点:小写,去掉字母、数字、空格、连字符、下划线之外的字符,
// 空格换成连字符。
func pluginDocAnchor(heading string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(strings.TrimSpace(heading)) {
		switch {
		case r == ' ':
			b.WriteByte('-')
		case r == '-' || r == '_' || unicode.IsLetter(r) || unicode.IsDigit(r):
			b.WriteRune(r)
		}
	}
	return b.String()
}

func pluginDocAnchors(text string) []string {
	var anchors []string
	for _, m := range regexp.MustCompile(`(?m)^#{1,6} +(.+)$`).FindAllStringSubmatch(text, -1) {
		anchors = append(anchors, pluginDocAnchor(m[1]))
	}
	return anchors
}

// 《编写说明》两种语言都链到协议文档和类型声明;docs/plugins 下几份文档里的站内链接指向的文件都在、页内锚点都对得上
// 标题;《编写说明》和官方示例里引用类型声明的写法指向的类型都是声明导出的。
func TestPluginDocsLinksResolve(t *testing.T) {
	decl := pluginTypeDecl(t)
	exported := tsdecl.Exports(decl)
	docs := map[string]string{}
	for _, name := range []string{"README.md", "README.zh-CN.md", "protocol.md"} {
		docs[name] = readSource(t, filepath.Join(pluginDocsDir, name))
	}
	linkRe := regexp.MustCompile(`\]\(([^)\s]+)\)`)
	for name, text := range docs {
		for _, m := range linkRe.FindAllStringSubmatch(text, -1) {
			target := m[1]
			if strings.Contains(target, "://") {
				continue
			}
			file, anchor, _ := strings.Cut(target, "#")
			linked := text
			if file != "" {
				path := filepath.Join(pluginDocsDir, file)
				info, err := os.Stat(path)
				if err != nil {
					t.Errorf("%s 里的链接 %s 指向的文件不在", name, target)
					continue
				}
				if anchor == "" || info.IsDir() {
					continue
				}
				linked = readSource(t, path)
			}
			if anchor != "" && !slices.Contains(pluginDocAnchors(linked), anchor) {
				t.Errorf("%s 里的链接 %s 对不上任何标题", name, target)
			}
		}
	}
	for _, guide := range []string{"README.md", "README.zh-CN.md"} {
		for _, target := range []string{"(protocol.md)", "(" + pluginTypeDeclFile + ")"} {
			if !strings.Contains(docs[guide], target) {
				t.Errorf("%s 里没有指向 %s 的链接", guide, target)
			}
		}
	}

	importRe := regexp.MustCompile(`import\("([^"]+)"\)\.(\w+)`)
	checkImports := func(where, dir, text string) int {
		found := importRe.FindAllStringSubmatch(text, -1)
		for _, m := range found {
			if resolved := filepath.Join(dir, m[1]+".d.ts"); filepath.Clean(resolved) != filepath.Join(pluginDocsDir, pluginTypeDeclFile) {
				t.Errorf("%s 里的 import(%q) 指不到类型声明", where, m[1])
			}
			if !slices.Contains(exported, m[2]) {
				t.Errorf("%s 引用的 %s 不是类型声明导出的名字", where, m[2])
			}
		}
		return len(found)
	}
	typed := func(guide string) []string {
		var out []string
		for _, m := range regexp.MustCompile("(?ms)^```js\n(.*?)^```$").FindAllStringSubmatch(docs[guide], -1) {
			if strings.HasPrefix(m[1], "// @ts-check") {
				out = append(out, m[1])
			}
		}
		return out
	}
	if en, zh := typed("README.md"), typed("README.zh-CN.md"); len(en) != 1 || !slices.Equal(en, zh) {
		t.Errorf("《编写说明》两种语言各有一个以 // @ts-check 开头的代码块,而且逐字相同:英文 %d 个、中文 %d 个", len(en), len(zh))
	}
	for name, text := range map[string]string{"README.md": docs["README.md"], "README.zh-CN.md": docs["README.zh-CN.md"], pluginTypeDeclFile: decl} {
		if checkImports(name, pluginDocsDir, text) == 0 {
			t.Errorf("%s 里没有引用类型声明的写法", name)
		}
	}
	for name, text := range officialExamplePlugins(t) {
		if checkImports(name, "../examples/lyric-plugins", text) == 0 {
			t.Errorf("官方示例 %s 没有引用类型声明", name)
		}
	}
}
