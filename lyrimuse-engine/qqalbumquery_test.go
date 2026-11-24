package main

import (
	"net/http"
	"strings"
	"testing"
)

const qqTestEmptySmartbox = `{"code":0,"data":{"song":{"itemlist":[]},"album":{"itemlist":[]},"singer":{"itemlist":[]}}}`

// 专辑路线的检索词去掉 Apple 的「 - Single」「 - EP」(smartbox 对带后缀的查询一条都不回,见 raw「A-Lin 删了一百遍 - Single」);
// 去掉后跟歌名相同(单曲)整条不走。
func TestResolveQQMatchViaAlbumTrimsSingleSuffix(t *testing.T) {
	for _, c := range []struct {
		name, title, album string
		wantKeys           []string
	}{
		{"单曲:整条不走", "删了一百遍", "删了一百遍 - Single", nil},
		{"单曲、歌名带括号:整条不走", "ライラック (Live)", "ライラック - Single", nil},
		{"EP:去掉后缀再拼", "Song", "Night Drive - EP", []string{"A-Lin Night Drive", "A-Lin night drive", "night drive"}},
		{"普通专辑原样", "Song", "Night Drive", []string{"A-Lin Night Drive", "A-Lin night drive", "night drive"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetQQParityState(t)
			var keys []string
			withQQFakeReq(t, func(r *http.Request, target string) (int, string) {
				if strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg") {
					keys = append(keys, r.URL.Query().Get("key"))
					return http.StatusOK, qqTestEmptySmartbox
				}
				return http.StatusNotFound, ""
			})
			m, degraded := resolveQQMatchViaAlbum(qqRoundCtx(), "A-Lin", c.title, c.album)
			if m.url != "" || degraded {
				t.Fatalf("该空手而归、不算没问成:%+v degraded=%v", m, degraded)
			}
			if strings.Join(keys, "|") != strings.Join(c.wantKeys, "|") {
				t.Fatalf("检索词 %q,期望 %q", keys, c.wantKeys)
			}
		})
	}
}

// 搜索一条结果都没有时不问歌手联想(后备闸没有条目可比);有结果、两档歌手闸都不放行时照旧问。
func TestQQGateCandidatesSkipsAliasWhenNoResults(t *testing.T) {
	resetQQParityState(t)
	f := withQQFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg") {
			return http.StatusOK, qqTestEmptySmartbox
		}
		return http.StatusNotFound, ""
	})
	const box = "c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg"
	if cands := qqGateCandidates(qqRoundCtx(), nil, "Utada Hikaru", "First Love", "First Love", 260); cands != nil {
		t.Fatalf("没有结果就没有候选:%+v", cands)
	}
	if n := f.count(box); n != 0 {
		t.Fatalf("没有结果不该问歌手联想,问了 %d 次", n)
	}
	other := []qqSearchItem{{Mid: "x", Name: "First Love", Singer: "别人", Album: "别的", Interval: 100}}
	qqGateCandidates(qqRoundCtx(), other, "Utada Hikaru", "First Love", "First Love", 260)
	if n := f.count(box); n != 1 {
		t.Fatalf("有结果、歌手闸都不放行时该问一次歌手联想,问了 %d 次", n)
	}
}

// 整行歌词接口的应答超过原来的 64 KB 照常收(这里是一份 100 KB 的 trans 字段撑大的应答,64 KB 截断后 JSON 解不开);
// 超过 qqResponseMaxBytes 的按没问成处理、换下一个主机。
func TestQQLineLyricAnswerSizeLimit(t *testing.T) {
	lyric := strings.ReplaceAll(qqTestLRC, "\n", `\n`)
	big := `{"retcode":0,"code":0,"lyric":"` + lyric + `","trans":"` + strings.Repeat("译", 100*1024/3) + `"}`
	tooBig := `{"retcode":0,"code":0,"lyric":"` + lyric + `","trans":"` + strings.Repeat("x", qqResponseMaxBytes) + `"}`
	resetQQParityState(t)
	f := withQQFake(t, func(target string) (int, string) {
		switch target {
		case "c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg":
			return http.StatusOK, tooBig
		case "shc.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg":
			return http.StatusOK, big
		}
		return http.StatusNotFound, ""
	})
	res, answered := resolveQQLyric(qqRoundCtx(), "m1")
	if !answered || res.lrc != qqTestLRC {
		t.Fatalf("超长的那个主机按没问成换下一个,下一个的 100 KB 应答照收:answered=%v lrc=%q", answered, res.lrc)
	}
	if f.count("shc.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg") != 1 {
		t.Fatal("该换到第二个主机")
	}
}

// 应答体正好比 qqResponseMaxBytes 多一个字节:哪怕是一份完整的 JSON 也按超长处理,不收。
func TestQQLineLyricAnswerOneByteOverLimit(t *testing.T) {
	lyric := strings.ReplaceAll(qqTestLRC, "\n", `\n`)
	head := `{"retcode":0,"code":0,"lyric":"` + lyric + `","trans":"`
	body := head + strings.Repeat("x", qqResponseMaxBytes+1-len(head)-2) + `"}`
	if len(body) != qqResponseMaxBytes+1 {
		t.Fatalf("用例前提:应答体 %d 字节", len(body))
	}
	resetQQParityState(t)
	withQQFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg") {
			return http.StatusOK, body
		}
		return http.StatusNotFound, ""
	})
	if res, answered := resolveQQLyric(qqRoundCtx(), "m1"); answered || res.lrc != "" {
		t.Fatalf("超长一个字节也不收:answered=%v lrc=%q", answered, res.lrc)
	}
}
