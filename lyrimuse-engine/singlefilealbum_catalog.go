package main

import (
	"context"
	"math"
	neturl "net/url"
	"sort"
	"strings"
)

const (
	singleFileAlbumModelMinConfidence = 0.95
	singleFileAlbumCatalogMaxLookups  = 5
)

var singleFileAlbumCatalogStorefronts = []string{"tw", "hk", "cn", "us"}

type singleFileAlbumCatalogCandidate struct {
	CollectionID int64
	Country      string
	Artist       string
	Album        string
	TrackCount   int
	Score        int
}

// recognizeSingleFileAlbumFromCatalog 先查确定性目录。播放器常把整张专辑报成文件标签，
// 但文件总时长、歌手和当前曲名足以定位到唯一的 Apple 目录专辑；官方逐曲时长才能安全地
// 切成子曲目时间表。模型只在这条可信路径查不到时兜底，不能反过来覆盖目录证据。
func recognizeSingleFileAlbumFromCatalog(ctx context.Context, in singleFileAlbumPromptInput) (singleFileAlbumPlan, bool) {
	artists, titles := singleFileAlbumCatalogNames(in)
	if len(artists) == 0 || len(titles) == 0 || in.Duration <= 0 {
		return singleFileAlbumPlan{}, false
	}
	hint := singleFileAlbumUsableAlbumHint(in.Album)
	terms := singleFileAlbumCatalogTerms(artists, titles, hint)
	if len(terms) == 0 {
		return singleFileAlbumPlan{}, false
	}

	for _, country := range singleFileAlbumCatalogStorefronts {
		if ctx.Err() != nil {
			return singleFileAlbumPlan{}, false
		}
		tried := map[int64]bool{}

		// entity=album 最直接：华语专辑通常一次搜索就命中唯一 collectionId。
		candidates := make([]singleFileAlbumCatalogCandidate, 0, len(terms))
		seen := map[int64]bool{}
		for _, term := range terms {
			results, _ := itunesSearchAlbums(ctx, neturl.QueryEscape(term), country)
			for _, result := range results {
				candidate, ok := singleFileAlbumCandidateFromAlbum(result, country, artists, titles, hint)
				if !ok || seen[candidate.CollectionID] {
					continue
				}
				seen[candidate.CollectionID] = true
				candidates = append(candidates, candidate)
			}
		}
		sortSingleFileAlbumCatalogCandidates(candidates)
		if plan, ok := trySingleFileAlbumCatalogCandidates(
			ctx, candidates, tried, in, titles, hint,
		); ok {
			return plan, true
		}

		// 有些版本在 album 实体里排名不好。退回歌曲实体，按“歌手 + 当前曲名”命中后
		// 再把它所属的整张专辑取回来，仍由完整曲目表和总时长做最终判断。
		candidates = candidates[:0]
		seen = map[int64]bool{}
		for _, term := range terms {
			results, _ := itunesSearch(ctx, neturl.QueryEscape(term), country)
			for _, result := range results {
				candidate, ok := singleFileAlbumCandidateFromSong(result, country, artists, titles, hint)
				if !ok || seen[candidate.CollectionID] {
					continue
				}
				seen[candidate.CollectionID] = true
				candidates = append(candidates, candidate)
			}
		}
		sortSingleFileAlbumCatalogCandidates(candidates)
		if plan, ok := trySingleFileAlbumCatalogCandidates(
			ctx, candidates, tried, in, titles, hint,
		); ok {
			return plan, true
		}
	}
	return singleFileAlbumPlan{}, false
}

func trySingleFileAlbumCatalogCandidates(
	ctx context.Context,
	candidates []singleFileAlbumCatalogCandidate,
	tried map[int64]bool,
	in singleFileAlbumPromptInput,
	titles []string,
	hint string,
) (singleFileAlbumPlan, bool) {
	lookedUp := 0
	for _, candidate := range candidates {
		if lookedUp >= singleFileAlbumCatalogMaxLookups || ctx.Err() != nil {
			break
		}
		if tried[candidate.CollectionID] {
			continue
		}
		tried[candidate.CollectionID] = true
		lookedUp++
		tracks := itunesLookupTracks(ctx, candidate.CollectionID, candidate.Country)
		if plan, ok := singleFileAlbumPlanFromCatalogTracks(candidate, tracks, in, titles, hint); ok {
			return plan, true
		}
	}
	return singleFileAlbumPlan{}, false
}

func singleFileAlbumCatalogNames(in singleFileAlbumPromptInput) (artists, titles []string) {
	add := func(dst *[]string, seen map[string]bool, value string) {
		value = cleanMediaTag(value)
		key := normLoose(value)
		if key == "" || seen[key] {
			return
		}
		seen[key] = true
		*dst = append(*dst, value)
	}

	artistSeen, titleSeen := map[string]bool{}, map[string]bool{}
	rawTitle := normEnrichTitle(cleanMediaTag(in.Title))
	if left, right, ok := singleFileAlbumSplitArtistTitle(rawTitle, in.Artist); ok {
		add(&artists, artistSeen, left)
		add(&titles, titleSeen, right)
	}
	add(&artists, artistSeen, in.Artist)
	add(&titles, titleSeen, rawTitle)
	return artists, titles
}

func singleFileAlbumSplitArtistTitle(title, artist string) (left, right string, ok bool) {
	for _, sep := range []string{" - ", " – ", " — ", "－", "-"} {
		i := strings.Index(title, sep)
		if i <= 0 {
			continue
		}
		left = strings.TrimSpace(title[:i])
		right = strings.TrimSpace(title[i+len(sep):])
		if left == "" || right == "" {
			continue
		}
		if strings.TrimSpace(artist) == "" || lyricSourceArtistMatches(left, artist) {
			return left, right, true
		}
	}
	return "", "", false
}

func singleFileAlbumUsableAlbumHint(album string) string {
	album = strings.Trim(cleanMediaTag(album), "[](){} ")
	switch normLoose(album) {
	case "", "unknown", "unknownalbum", "未知", "未知专辑", "无专辑", "未分类":
		return ""
	default:
		return album
	}
}

func singleFileAlbumCatalogTerms(artists, titles []string, hint string) []string {
	if len(artists) == 0 {
		return nil
	}
	seen := map[string]bool{}
	var terms []string
	add := func(artist, name string) {
		name = cleanMediaTag(name)
		if name == "" {
			return
		}
		term := cleanMediaTag(artist + " " + name)
		if term == "" || seen[normLoose(term)] {
			return
		}
		seen[normLoose(term)] = true
		terms = append(terms, term)
	}
	artist := artists[0]
	if hint != "" {
		add(artist, hint)
	}
	for i, title := range titles {
		if i >= 2 {
			break
		}
		add(artist, title)
	}
	return terms
}

func singleFileAlbumCandidateFromAlbum(
	result itunesResult,
	country string,
	artists, titles []string,
	hint string,
) (singleFileAlbumCatalogCandidate, bool) {
	if result.CollectionID <= 0 || result.CollectionType != "" && result.CollectionType != "Album" {
		return singleFileAlbumCatalogCandidate{}, false
	}
	if !singleFileAlbumAnyArtistMatches(artists, result.ArtistName) {
		return singleFileAlbumCatalogCandidate{}, false
	}
	if result.TrackCount > 0 && result.TrackCount < 2 {
		return singleFileAlbumCatalogCandidate{}, false
	}
	score := singleFileAlbumAlbumEvidence(result.CollectionName, titles, hint)
	if score == 0 {
		return singleFileAlbumCatalogCandidate{}, false
	}
	if singleFileAlbumTrackTitleMatches(titles, result.TrackName) {
		score += 200
	}
	return singleFileAlbumCatalogCandidate{
		CollectionID: result.CollectionID,
		Country:      country,
		Artist:       cleanMediaTag(result.ArtistName),
		Album:        cleanMediaTag(result.CollectionName),
		TrackCount:   result.TrackCount,
		Score:        score,
	}, true
}

func singleFileAlbumCandidateFromSong(
	result itunesResult,
	country string,
	artists, titles []string,
	hint string,
) (singleFileAlbumCatalogCandidate, bool) {
	if result.CollectionID <= 0 || !singleFileAlbumAnyArtistMatches(artists, result.ArtistName) {
		return singleFileAlbumCatalogCandidate{}, false
	}
	if !singleFileAlbumTrackTitleMatches(titles, result.TrackName) {
		return singleFileAlbumCatalogCandidate{}, false
	}
	if result.TrackCount > 0 && result.TrackCount < 2 {
		return singleFileAlbumCatalogCandidate{}, false
	}
	return singleFileAlbumCatalogCandidate{
		CollectionID: result.CollectionID,
		Country:      country,
		Artist:       cleanMediaTag(result.ArtistName),
		Album:        cleanMediaTag(result.CollectionName),
		TrackCount:   result.TrackCount,
		Score:        200 + singleFileAlbumAlbumEvidence(result.CollectionName, titles, hint),
	}, true
}

func singleFileAlbumAnyArtistMatches(local []string, candidate string) bool {
	for _, artist := range local {
		if lyricSourceArtistMatches(candidate, artist) {
			return true
		}
	}
	return false
}

func singleFileAlbumAlbumEvidence(album string, titles []string, hint string) int {
	best := 0
	if hint != "" {
		best = albumScore(album, hint)
	}
	for _, title := range titles {
		if score := albumScore(album, title); score > best {
			best = score
		}
	}
	return best
}

func singleFileAlbumTrackTitleMatches(titles []string, track string) bool {
	track = normLoose(normEnrichTitle(cleanMediaTag(track)))
	if track == "" {
		return false
	}
	for _, title := range titles {
		if normLoose(normEnrichTitle(cleanMediaTag(title))) == track {
			return true
		}
	}
	return false
}

func sortSingleFileAlbumCatalogCandidates(candidates []singleFileAlbumCatalogCandidate) {
	sort.SliceStable(candidates, func(i, j int) bool {
		if candidates[i].Score != candidates[j].Score {
			return candidates[i].Score > candidates[j].Score
		}
		if candidates[i].TrackCount != candidates[j].TrackCount {
			return candidates[i].TrackCount > candidates[j].TrackCount
		}
		return candidates[i].CollectionID < candidates[j].CollectionID
	})
}

type singleFileAlbumCatalogTrack struct {
	result itunesResult
	order  int
}

func singleFileAlbumPlanFromCatalogTracks(
	candidate singleFileAlbumCatalogCandidate,
	lookupTracks []itunesResult,
	in singleFileAlbumPromptInput,
	titles []string,
	hint string,
) (singleFileAlbumPlan, bool) {
	tracks := make([]singleFileAlbumCatalogTrack, 0, len(lookupTracks))
	for i, result := range lookupTracks {
		title := cleanMediaTag(result.TrackName)
		if title == "" || result.TrackTimeMillis <= 0 {
			continue
		}
		tracks = append(tracks, singleFileAlbumCatalogTrack{result: result, order: i})
	}
	if len(tracks) < 2 {
		return singleFileAlbumPlan{}, false
	}
	sort.SliceStable(tracks, func(i, j int) bool {
		di, dj := tracks[i].result.DiscNumber, tracks[j].result.DiscNumber
		if di == 0 {
			di = 1
		}
		if dj == 0 {
			dj = 1
		}
		if di != dj {
			return di < dj
		}
		ti, tj := tracks[i].result.TrackNumber, tracks[j].result.TrackNumber
		if ti > 0 && tj > 0 && ti != tj {
			return ti < tj
		}
		return tracks[i].order < tracks[j].order
	})

	discs := make([]int, 0, 2)
	seenDisc := map[int]bool{}
	for _, track := range tracks {
		disc := track.result.DiscNumber
		if disc <= 0 {
			disc = 1
		}
		if !seenDisc[disc] {
			seenDisc[disc] = true
			discs = append(discs, disc)
		}
	}
	sort.Ints(discs)

	// 单文件也可能包含整张多碟套装，所以先验证完整曲目表；总时长只等于其中一碟时，
	// 再按碟拆开验证，避免把另一碟误算进时间轴起点。
	groups := []struct {
		disc   int
		tracks []singleFileAlbumCatalogTrack
	}{{disc: 0, tracks: tracks}}
	if len(discs) > 1 {
		for _, disc := range discs {
			var group []singleFileAlbumCatalogTrack
			for _, track := range tracks {
				trackDisc := track.result.DiscNumber
				if trackDisc <= 0 {
					trackDisc = 1
				}
				if trackDisc == disc {
					group = append(group, track)
				}
			}
			groups = append(groups, struct {
				disc   int
				tracks []singleFileAlbumCatalogTrack
			}{disc: disc, tracks: group})
		}
	}

	for _, group := range groups {
		plan, ok := singleFileAlbumPlanForCatalogGroup(
			candidate, group.disc, group.tracks, in, titles, hint,
		)
		if ok {
			return plan, true
		}
	}
	return singleFileAlbumPlan{}, false
}

func singleFileAlbumPlanForCatalogGroup(
	candidate singleFileAlbumCatalogCandidate,
	disc int,
	group []singleFileAlbumCatalogTrack,
	in singleFileAlbumPromptInput,
	titles []string,
	hint string,
) (singleFileAlbumPlan, bool) {
	if len(group) < 2 {
		return singleFileAlbumPlan{}, false
	}
	sum := 0.0
	matchedTitle := false
	out := make([]singleFileAlbumTrack, 0, len(group))
	for i, track := range group {
		duration := track.result.TrackTimeMillis / 1000
		sum += duration
		title := cleanMediaTag(track.result.TrackName)
		if singleFileAlbumTrackTitleMatches(titles, title) {
			matchedTitle = true
		}
		out = append(out, singleFileAlbumTrack{
			Index:        i + 1,
			Title:        title,
			DurationSecs: duration,
		})
	}
	if math.Abs(sum-in.Duration) > singleFileAlbumDurationTolerance(max(sum, in.Duration)) {
		return singleFileAlbumPlan{}, false
	}
	if !matchedTitle && singleFileAlbumAlbumEvidence(candidate.Album, titles, hint) < 100 {
		return singleFileAlbumPlan{}, false
	}
	if hint != "" && albumScore(candidate.Album, hint) < 100 {
		return singleFileAlbumPlan{}, false
	}
	if disc <= 0 {
		disc = 1
	}
	return singleFileAlbumPlan{
		IsAlbum:           true,
		Artist:            candidate.Artist,
		Album:             candidate.Album,
		Disc:              disc,
		Tracks:            out,
		TotalDurationSecs: sum,
		Confidence:        1,
		Source:            "apple-catalog",
	}, true
}

// verifySingleFileAlbumModelPlan 给模型兜底加最后一道证据闸。模型把曲目数量、顺序和
// 时长硬凑到文件总长很容易，但总长吻合本身不证明任何一首真实存在：至少还要有歌手，
// 以及当前曲名或已知专辑名之一的直接证据；低置信度一律不切成曲目。
func verifySingleFileAlbumModelPlan(in singleFileAlbumPromptInput, plan singleFileAlbumPlan) bool {
	if !plan.IsAlbum || plan.Confidence < singleFileAlbumModelMinConfidence || len(plan.Tracks) < 2 {
		return false
	}
	artists, titles := singleFileAlbumCatalogNames(in)
	if len(artists) == 0 || !singleFileAlbumAnyArtistMatches(artists, plan.Artist) {
		return false
	}
	hint := singleFileAlbumUsableAlbumHint(in.Album)
	if hint != "" && albumScore(plan.Album, hint) < 100 {
		return false
	}
	trackEvidence := false
	for _, track := range plan.Tracks {
		if singleFileAlbumTrackTitleMatches(titles, track.Title) {
			trackEvidence = true
			break
		}
	}
	albumEvidence := singleFileAlbumAlbumEvidence(plan.Album, titles, hint) >= 100
	return trackEvidence || albumEvidence
}
