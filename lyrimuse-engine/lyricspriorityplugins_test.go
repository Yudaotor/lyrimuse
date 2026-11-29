package main

import (
	"slices"
	"testing"
)

// 「顺序优先」里的自定义歌词来源(运行时登记的来源):用户把它排进顺序表之后按表里的位置取用,没排的接在表后面;
// 表里写着、此刻没登记着的来源名不占名次。见 09 章决策 491。

// 顺序表留下写法合规的插件来源名(不管此刻登没登记),别的不认得的名字照旧丢掉。
func TestResolveLyricsSourceOrderKeepsPluginSourceNames(t *testing.T) {
	const a, b = "plugin:org.example.a", "plugin:org.example.b"
	got := resolveLyricsSourceOrder([]string{a, lyricSourceQQ, "plugin:Bad Id", "plugin:", "dyn:x", a, lyricsPriorityPlayerLocal, b, "nosuch"})
	want := []string{a, lyricSourceQQ, lyricsPriorityPlayerLocal, b}
	if len(got) != len(lyricSourceNames)+3 || !slices.Equal(got[:4], want) {
		t.Fatalf("顺序表开头该是 %v(共 %d 项),得到 %v", want, len(lyricSourceNames)+3, got)
	}
	for _, s := range got[4:] {
		if !slices.Contains(lyricSourceNames, s) || s == lyricSourceQQ {
			t.Errorf("补在末尾的只有没排进去的内置源,得到 %q", s)
		}
	}
	if got := resolveLyricsSourceOrder(nil); slices.ContainsFunc(got, purgeablePluginSource) {
		t.Errorf("默认顺序里没有插件来源:%v", got)
	}
}

// 登记着的来源按表里的位置各占一个名次;表里没有的登记着的来源接在表后面;表里有、没登记着的不占名次。挑选跟着名次走。
func TestPriorityTiersPlaceRuntimeSourcesByUserOrder(t *testing.T) {
	const first, last, unranked, gone = "plugin:org.example.first", "plugin:org.example.last", "plugin:org.example.unranked", "plugin:org.example.gone"
	withPriorityOrder(t, first, lyricSourceQQ, gone, lyricSourceNetease, lyricsPriorityPlayerLocal, last, first)
	if got := features().LyricsSourceOrder; !slices.Equal(got[:6], []string{first, lyricSourceQQ, gone, lyricSourceNetease, lyricsPriorityPlayerLocal, last}) {
		t.Fatalf("用例前提:顺序表开头 %v", got[:6])
	}
	rank := func(source string) int { return priorityRank(source) }
	if rank(first) != -1 || rank(last) != -1 || rank(gone) != -1 {
		t.Fatalf("没登记的时候表里的插件来源名不占名次:first=%d last=%d gone=%d", rank(first), rank(last), rank(gone))
	}
	before := priorityTiers()

	useDynamicLyricProviders(t, newDynamicStub(unranked, nil), newDynamicStub(last, nil), newDynamicStub(first, nil))
	tiers := priorityTiers()
	if len(tiers) != len(before)+3 {
		t.Fatalf("登记三个来源多三个名次(表里重复写的不多占),得到 %d 个、原来 %d 个:%v", len(tiers), len(before), tiers)
	}
	if rank(gone) != -1 {
		t.Errorf("表里有、没登记着的来源不占名次,得到第 %d", rank(gone))
	}
	if !(rank(first) < rank(lyricSourceQQ) && rank(lyricSourceQQ) < rank(lyricSourceNetease) && rank(lyricSourceNetease) < rank(spotifyLocalLyricsSource) &&
		rank(spotifyLocalLyricsSource) < rank(last) && rank(last) < rank(unranked)) {
		t.Errorf("照用户排的先后:first=%d qq=%d netease=%d 播放器自带=%d last=%d 没排的=%d", rank(first), rank(lyricSourceQQ), rank(lyricSourceNetease),
			rank(spotifyLocalLyricsSource), rank(last), rank(unranked))
	}
	if rank(first) != rank(localFileLyricsSource)+1 {
		t.Errorf("排在表里第一位的来源紧跟在歌曲文件自带的歌词后面:first=%d 文件自带=%d", rank(first), rank(localFileLyricsSource))
	}
	if rank(unranked) != len(tiers)-1 || !slices.Equal(tiers[len(tiers)-1], []string{unranked}) {
		t.Errorf("没排进表里的登记着的来源接在最后,得到第 %d(共 %d 个名次)", rank(unranked), len(tiers))
	}
	for _, name := range []string{first, last, unranked} {
		n := 0
		for _, tier := range tiers {
			if slices.Contains(tier, name) {
				n++
			}
		}
		if n != 1 {
			t.Errorf("%s 该恰好占一个名次,占了 %d 个", name, n)
		}
	}

	qq := scoredLyricCandidateResult{Source: lyricSourceQQ, Score: 900}
	pick := func(sources ...string) string {
		scored := []scoredLyricCandidateResult{qq}
		for _, s := range sources {
			scored = append(scored, scoredLyricCandidateResult{Source: s, Score: 300})
		}
		if got := pickLyricCandidate(scored); got != nil {
			return got.Source
		}
		return ""
	}
	if got := pick(first, last, unranked); got != first {
		t.Errorf("排在最前的来源有候选就用它,选了 %q", got)
	}
	if got := pick(last, unranked); got != lyricSourceQQ {
		t.Errorf("排在 QQ 后面的来源不顶掉 QQ,选了 %q", got)
	}
	if got := pickLyricCandidate([]scoredLyricCandidateResult{{Source: unranked, Score: 300}, {Source: last, Score: 200}}); got == nil || got.Source != last {
		t.Errorf("两个来源之间也照名次:排进表里的先于没排的,选了 %+v", got)
	}

	// 智能算法不看顺序表。
	featuresRef().LyricsSourceMode = lyricsModeSmart
	if got := pick(first); got != lyricSourceQQ {
		t.Errorf("智能算法按分数,选了 %q", got)
	}
	featuresRef().LyricsSourceMode = lyricsModePriority

	// 撤掉登记(停用、总开关关掉):名次没了,顺序表里的位置还在,再登记回来还在原位。
	if err := setDynamicLyricProviders(nil); err != nil {
		t.Fatal(err)
	}
	if got := priorityTiers(); len(got) != len(before) || rank(first) != -1 {
		t.Errorf("撤掉登记之后名次回到原样:%v", got)
	}
	if got := features().LyricsSourceOrder; got[0] != first || got[5] != last {
		t.Errorf("撤掉登记不动顺序表:%v", got[:6])
	}
	if err := setDynamicLyricProviders([]LyricProvider{newDynamicStub(first, nil)}); err != nil {
		t.Fatal(err)
	}
	if rank(first) != rank(localFileLyricsSource)+1 || rank(first) >= rank(lyricSourceQQ) {
		t.Errorf("再登记回来还在表里的位置,得到第 %d(QQ 第 %d)", rank(first), rank(lyricSourceQQ))
	}
}
