package main

import (
	"context"
	"testing"
)

func TestAppleStorefrontAlbumScoreSameReleaseSuffix(t *testing.T) {
	cases := []struct {
		candidate, local string
		want             int
	}{
		{"クスシキ - Single", "KUSUSHIKI - Single", 1},
		{"ベルベットの詩 - EP", "Velvet - EP", 1},
		{"クスシキ - single", "KUSUSHIKI - Single", 1},
		{"クスシキ  - Single", "KUSUSHIKI - Single", 1},
		{"クスシキ - EP", "KUSUSHIKI - Single", 0},
		{"クスシキ", "KUSUSHIKI - Single", 0},
		{"クスシキ - Single", "KUSUSHIKI", 0},
		{" - Single", "KUSUSHIKI - Single", 0},
		{"Lilac - Single", "Lilac - Single", 200},
		{"Lilac", "Lilac - Single", 100},
		{"Halo - Single", "Single Ladies", 0},
	}
	for _, c := range cases {
		if got := appleStorefrontAlbumScore(c.candidate, c.local); got != c.want {
			t.Errorf("appleStorefrontAlbumScore(%q, %q) = %d, want %d", c.candidate, c.local, got, c.want)
		}
	}
}

// 本地标签是罗马字、原产地商店里同一张单曲写成日文:两边只共享「 - Single」后缀,仍要定位到这张单曲、按时长取回日文曲名。
func TestAppleStorefrontLocatesCrossScriptSingleBySuffix(t *testing.T) {
	const jpSearch = `{"results":[{"collectionName":"クスシキ - Single","collectionId":1804230382,"artistName":"Mrs. GREEN APPLE","trackName":"クスシキ"}]}`
	const jpTracks = `{"results":[{"wrapperType":"collection","collectionName":"クスシキ - Single"},` +
		`{"wrapperType":"track","trackName":"クスシキ","collectionName":"クスシキ - Single","artistName":"Mrs. GREEN APPLE","trackTimeMillis":188348}]}`
	withStorefrontFake(t,
		func(country string) (int, string) {
			if country == "JP" {
				return 200, jpSearch
			}
			return 200, `{"results":[]}`
		},
		func(country string) (int, string) {
			if country == "JP" {
				return 200, jpTracks
			}
			return 200, `{"results":[]}`
		})
	samples := []string{"摩訶不思議だ\u3000言霊は誠か"}
	_, got, complete := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, samples)
	if got != "クスシキ" || !complete {
		t.Fatalf("应从 JP 商店的同名后缀单曲取回日文曲名,实得 %q complete=%v", got, complete)
	}
}
