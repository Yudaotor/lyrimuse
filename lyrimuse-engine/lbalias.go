package main

import (
	"context"
	"encoding/json"
	neturl "net/url"
	"strings"
)

// mbAliasCredit:MusicBrainz 上「这位歌手的这首歌」署名怎么写。按录音检索 `recording:"曲名" AND artistname:"歌手"`
// (artistname 连歌手别名一起比,「邓紫棋」比得上 G.E.M. 的别名;artist 只比署名串,比不上),取曲名对得上(繁简、大小写、
// 标点不算差别)、得分不低于 musicbrainzMinScore 的那些录音的署名;都是同一个署名才算数,署名各不相同的不猜。
// 排 musicbrainzThrottle,一次请求。ListenBrainz 的 metadata/lookup 只认署名写法,见 12 章决策 147。
func mbAliasCredit(ctx context.Context, artist, title string) (string, bool) {
	artist, title = strings.TrimSpace(artist), strings.TrimSpace(title)
	if artist == "" || title == "" {
		return "", false
	}
	if err := musicbrainzThrottle(ctx); err != nil {
		return "", false
	}
	query := `recording:"` + mbLuceneEscape(title) + `" AND artistname:"` + mbLuceneEscape(artist) + `"`
	body, err := mbFetchBody(ctx, "https://musicbrainz.org/ws/2/recording?query="+neturl.QueryEscape(query)+"&limit=10&fmt=json")
	if err != nil {
		return "", false
	}
	return mbAliasCreditFrom(body, title)
}

// mbAliasCreditFrom 从录音检索的回包里挑署名,判据见 mbAliasCredit。
func mbAliasCreditFrom(body []byte, title string) (string, bool) {
	var resp struct {
		Recordings []struct {
			Title        string `json:"title"`
			Score        int    `json:"score"`
			ArtistCredit []struct {
				Name       string `json:"name"`
				JoinPhrase string `json:"joinphrase"`
			} `json:"artist-credit"`
		} `json:"recordings"`
	}
	if json.Unmarshal(body, &resp) != nil {
		return "", false
	}
	want := normLoose(title)
	credit := ""
	for _, r := range resp.Recordings {
		if r.Score < musicbrainzMinScore || normLoose(r.Title) != want {
			continue
		}
		var b strings.Builder
		for _, c := range r.ArtistCredit {
			b.WriteString(c.Name)
			b.WriteString(c.JoinPhrase)
		}
		name := strings.TrimSpace(b.String())
		if name == "" {
			continue
		}
		if credit != "" && credit != name {
			return "", false
		}
		credit = name
	}
	return credit, credit != ""
}
