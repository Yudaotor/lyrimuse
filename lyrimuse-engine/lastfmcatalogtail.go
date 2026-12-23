package main

import (
	"context"
	"regexp"
	"strings"
)

// 曲名结尾的再版 / 分级尾巴:「First Love (Remastered 2014)」「When Doves Cry (2015 Paisley Park Remaster)」
// 「Linger - Remastered 2026」「Bad - 2012 Remaster」「烦 (Explicit)」。同一份录音在 Last.fm 上会因为这条尾巴
// 拆成两个条目,两边都可能是编目正规条目(带尾巴的那条常常也有 mbid),所以折叠比对和「原样有 mbid 就不动」
// 都挡不住拆分。编目判定遇到这种曲名时先按去掉尾巴的写法整个判一遍(decideReleaseTail),判出编目条目就发它。
//
// 比 lastfmcatalogkey.go 的折叠宽:那边只认括号里恰好是「Remastered 2014」这种完整写法,这里还认夹着
// 厂牌 / 地名的写法和破折号式。宽出来的部分靠两道门兜住:带 Live / Remix / Mono 这类版本词的不剥
// (那是另一份录音或另一版混音),去掉尾巴后的写法还要自己在编目里判得出来(时长闸照旧)。决策见 12 章 §4。
// 影视出处(「(From "Top Gun")」)也是这种尾巴,判据在 filmsourcetail.go,见 12 章决策 215。

// lastfmCatalogTailVersion 是尾巴判定的口径版本。缓存里带尾巴的曲名、结论早于这个版本的要重判(见 lookup);
// 不带尾巴的结论不受影响。
const lastfmCatalogTailVersion = 3

// 从哪个口径起影视出处也算尾巴:英文的「(From "Top Gun")」、中文的「(電影《…》主題曲)」。更早的结论里只有带这种尾巴的要重判,
// 别的照用。
const (
	lastfmCatalogFilmTailVersion    = 2
	lastfmCatalogCJKFilmTailVersion = 3
)

var (
	releaseTailRemasterRe = regexp.MustCompile(`(?i)\bre-?master(ed)?\b`)
	releaseTailVersionRe  = regexp.MustCompile(`(?i)\b(live|remix|mix|demo|acoustic|instrumental|edit|mono|stereo|karaoke|unplugged|session|take|single|radio|extended)\b`)
	// 最后一个破折号之后的那一段。
	releaseTailDashRe = regexp.MustCompile(`\s+[-–—]\s+([^-–—]+)$`)
)

// 尾巴最多几个词。再长就不像发行标记了(「2015 Paisley Park Remaster」是 4 个)。
const releaseTailMaxWords = 6

func isReleaseTail(s string) bool {
	s = strings.ToLower(strings.TrimSpace(cleanMediaTag(s)))
	if s == "" {
		return false
	}
	if catalogNoiseExplicitRe.MatchString(s) {
		return true
	}
	return releaseTailRemasterRe.MatchString(s) && !releaseTailVersionRe.MatchString(s) &&
		len(strings.Fields(s)) <= releaseTailMaxWords
}

// cutReleaseTail 剥掉结尾的一处再版 / 分级尾巴(括号式、破折号式都认);没有、或者剥完什么都不剩时返回 false。
func cutReleaseTail(t string) (string, bool) {
	var m []int
	if m = catalogSubtitleTrailingRe.FindStringSubmatchIndex(t); m == nil || !isReleaseTail(t[m[2]:m[3]]) {
		if m = releaseTailDashRe.FindStringSubmatchIndex(t); m == nil || !isReleaseTail(t[m[2]:m[3]]) {
			return "", false
		}
	}
	rest := strings.TrimSpace(t[:m[0]])
	return rest, rest != ""
}

// stripReleaseTail 反复剥掉结尾的再版 / 分级尾巴和影视出处(cutFilmSourceTail)。第二个返回值 = 确实剥掉了东西。
func stripReleaseTail(title string) (string, bool) {
	t, version := cutTailsWithVersion(title)
	return t, version > 0
}

// cutTailsWithVersion:去掉全部尾巴之后的写法,和这些尾巴从哪一版口径起才全认得(lastfmCatalogTailVersion 的取值,
// 不带尾巴是 0)。
func cutTailsWithVersion(title string) (string, int) {
	t, version := cleanMediaTag(title), 0
	for {
		if rest, ok := cutReleaseTail(t); ok {
			t, version = rest, max(version, 1)
		} else if rest, v := cutFilmSourceTail(t); v > 0 {
			t, version = rest, max(version, v)
		} else {
			return t, version
		}
	}
}

// catalogKeyTailVersion:缓存键("歌手\n曲名")的结论至少要是哪一版尾巴口径判的才能用;曲名不带尾巴的是 0。
func catalogKeyTailVersion(key string) int {
	_, track, _ := strings.Cut(key, "\n")
	_, version := cutTailsWithVersion(track)
	return version
}

// decideReleaseTail:曲名带尾巴、而且允许改曲名时,按去掉尾巴的写法整个判一遍。判出 keep / match 就改写成它
// (done == true),原样那条有 mbid 也不用;判不出返回 done == false,调用方按原样照常判。
// 这一遍只跑基础判定、不跑扩展搜索(withCatalogBaseOnly):扩展搜索要查 MusicBrainz 别名,两遍都跑会把
// 一次判定的预算吃掉一半,而原样那一遍的扩展搜索照样会跑。
func (c *lastfmCatalogMatcher) decideReleaseTail(ctx context.Context, artist, track string, durationSecs float64,
	scope matchScope, own lastfmCatalogProbe) (lastfmCatalogDecision, bool, error) {
	if !scope.track {
		return lastfmCatalogDecision{}, false, nil
	}
	clean, ok := stripReleaseTail(track)
	if !ok || clean == track {
		return lastfmCatalogDecision{}, false, nil
	}
	td, err := c.decide(withCatalogBaseOnly(ctx), artist, clean, durationSecs, scope)
	if err != nil {
		return lastfmCatalogDecision{}, false, err
	}
	if td.Verdict != verdictKeep && td.Verdict != verdictMatch {
		return lastfmCatalogDecision{}, false, nil
	}
	chosen := td.Chosen
	if td.Verdict == verdictKeep {
		chosen = td.Own
	}
	return lastfmCatalogDecision{
		Verdict: verdictMatch, Artist: td.Artist, Track: orDefault(td.Track, clean),
		Own: &own, Chosen: chosen, Scope: scope.id(), Via: strings.TrimSuffix("tail+"+td.Via, "+"),
	}, true, nil
}

type catalogBaseOnlyKey struct{}

// withCatalogBaseOnly 让这次判定跳过扩展搜索(decideExtended 直接判 defer)。
func withCatalogBaseOnly(ctx context.Context) context.Context {
	return context.WithValue(ctx, catalogBaseOnlyKey{}, true)
}

func catalogBaseOnly(ctx context.Context) bool {
	v, _ := ctx.Value(catalogBaseOnlyKey{}).(bool)
	return v
}
