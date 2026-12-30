package main

// 缓存条目(enrichEntry)每个字段归哪一级、实体同步时跟不跟着走(18 章「字段归属」)。加字段时必须在这里登记:
// TestSongEntityFieldsRegistered 枚举全部 JSON 键,没登记的、登记了却已经没有的都红。

// songFieldClass:一个字段的归属。
type songFieldClass string

const (
	// songFieldLyricsChoice:歌曲 · 歌词选择。跟着实体的歌词选择走。
	songFieldLyricsChoice songFieldClass = "song.lyrics"
	// songFieldUserJudgment:歌曲 · 用户判断。留在用户操作的那条写法上,不以实体 id 为键。
	songFieldUserJudgment songFieldClass = "song.user"
	// songFieldRecording:歌曲 · 附属与录音属性。译文那几项跟着正文走。
	songFieldRecording songFieldClass = "song.recording"
	// songFieldBookkeeping:歌曲 · 记账(重试、补空、重评、机翻的次数与时刻)。
	songFieldBookkeeping songFieldClass = "song.bookkeeping"
	// songFieldTrackID:发行曲目 · 平台 id。留在写法上,并进实体的 ids。
	songFieldTrackID songFieldClass = "release_track.id"
	// songFieldAlbum:专辑(封面、动态封面、各平台专辑 id)。
	songFieldAlbum songFieldClass = "album"
	// songFieldArtist:歌手。
	songFieldArtist songFieldClass = "artist"
	// songFieldVariant:写法自己的(这一版的时长、播放器封面、检索用的登记专辑……),不同步。
	songFieldVariant songFieldClass = "variant"
	// songFieldDecision:写法 · 解析决策留痕,不同步。
	songFieldDecision songFieldClass = "variant.decision"
)

// songEntityFieldClasses:enrichEntry 的 JSON 键 → 归属。
var songEntityFieldClasses = map[string]songFieldClass{
	"lyrics": songFieldLyricsChoice, "lyrics_tr": songFieldLyricsChoice, "lyrics_roma": songFieldLyricsChoice,
	"lyrics_yrc": songFieldLyricsChoice, "lyrics_bg": songFieldLyricsChoice, "lyrics_bg_checked": songFieldLyricsChoice,
	"body_crc": songFieldLyricsChoice, "body_fields": songFieldLyricsChoice, "lyrics_source": songFieldLyricsChoice, "lyrics_source_url": songFieldLyricsChoice, "lyrics_refetch": songFieldLyricsChoice, "lyrics_credit": songFieldLyricsChoice, "plain_lyrics_credit": songFieldLyricsChoice, "lyrics_origin": songFieldLyricsChoice,
	"lyrics_score": songFieldLyricsChoice, "lyrics_scoring_version": songFieldLyricsChoice,
	"lyrics_scoring_revision": songFieldLyricsChoice,
	"resolved_duration_secs":  songFieldLyricsChoice,
	// 按播放器的那份绑着这条写法自己的主歌词指纹,各条写法在播放器里放到时各自比,不跟着实体同步。
	"player_lyrics": songFieldVariant,
	// 导出读音按写法键算指纹、带的是同曲其它写法的抬头,各写法各算(exportroma.go)。
	"lyrics_roma_export": songFieldVariant, "lyrics_roma_export_src": songFieldVariant, "lyrics_roma_export_rules": songFieldVariant,
	"plain_lyrics":        songFieldLyricsChoice,
	"plain_lyrics_source": songFieldLyricsChoice, "lyrics_kana": songFieldLyricsChoice,
	"lyrics_kana_checked": songFieldLyricsChoice, "lyrics_kana_roma_for": songFieldLyricsChoice, "lyrics_word_lookup": songFieldLyricsChoice,
	"lyrics_kana_user": songFieldLyricsChoice, "lyrics_roma_user": songFieldLyricsChoice,

	"manual_lyrics": songFieldUserJudgment, "manual_pick_sha": songFieldUserJudgment,
	// 认可只记在用户点的那条写法上,不跟着同步;同步换了正文就跟指纹对不上、自动作废。
	"lyrics_confirmed_sha": songFieldUserJudgment,
	"lyrics_source_choice": songFieldUserJudgment, "instrumental": songFieldUserJudgment,
	"lyrics_entity_origin": songFieldUserJudgment,
	"instrumental_cleared": songFieldUserJudgment, "instrumental_lrclib_only": songFieldUserJudgment,

	"lyrics_songwriters": songFieldRecording, "song_language": songFieldRecording, "lyrics_tr_source": songFieldRecording,
	"lyrics_tr_lang": songFieldRecording, "translation_lang": songFieldRecording, "isrcs": songFieldRecording, "isrc_levels": songFieldRecording,

	"lyrics_retry_ts": songFieldBookkeeping, "lyrics_retry_count": songFieldBookkeeping, "lyrics_fill_ts": songFieldBookkeeping,
	"lyrics_fill_count": songFieldBookkeeping, "lyrics_rescore_count": songFieldBookkeeping,
	"lyrics_rescore_ts": songFieldBookkeeping, "lyrics_rescore_version": songFieldBookkeeping,
	"lyrics_rescore_revision": songFieldBookkeeping,
	"translation_retry_count": songFieldBookkeeping, "translation_ts": songFieldBookkeeping,
	"instrumental_recheck_count": songFieldBookkeeping,

	"apple_music_url": songFieldTrackID, "netease_url": songFieldTrackID, "qq_music_url": songFieldTrackID,
	"spotify_url": songFieldTrackID, "spotify_track_id": songFieldTrackID, "kkbox_url": songFieldTrackID,
	"amazon_url": songFieldTrackID, "youtube_music_url": songFieldTrackID, "youtube_music_link_only": songFieldTrackID, "soda_url": songFieldTrackID,
	"kugou_url": songFieldTrackID, "kuwo_url": songFieldTrackID, "streetvoice_url": songFieldTrackID, "spotify_canvas_url": songFieldTrackID,
	"isrc_lookup": songFieldTrackID, "player_song_ids": songFieldTrackID,

	"cover_url": songFieldAlbum, "cover_source": songFieldAlbum, "cover_album": songFieldAlbum, "accent_color": songFieldAlbum,
	"motion_cover_url": songFieldAlbum, "motion_preview_url": songFieldAlbum, "motion_cover_checked": songFieldAlbum,
	"motion_cover_identity_verified": songFieldAlbum, "motion_cover_for": songFieldAlbum, "motion_cover_sources": songFieldAlbum,
	"qq_album_mid": songFieldAlbum, "spotify_album_id": songFieldAlbum,
	"kkbox_album_id": songFieldAlbum, "amazon_album_asin": songFieldAlbum, "soda_album_id": songFieldAlbum, "player_album_ids": songFieldAlbum,
	"youtube_music_album": songFieldAlbum, "youtube_music_album_id": songFieldAlbum,
	"youtube_music_album_lang": songFieldAlbum, "youtube_music_album_rev": songFieldAlbum,
	"cover_upgrade_check_ts": songFieldAlbum, "cover_upgrade_check_rules": songFieldAlbum,
	"cover_missing_retry_rules": songFieldAlbum, "cover_apple_album_check_ts": songFieldAlbum, "inferred_album": songFieldAlbum, "cover_settled": songFieldAlbum,
	"cover_settle_check_ts": songFieldAlbum, "cover_settle_check_for": songFieldAlbum,

	"canonical_artist": songFieldArtist, "canonical_artist_source": songFieldArtist, "inferred_artist": songFieldArtist, "qq_singer_mid": songFieldArtist,
	"spotify_artist_id": songFieldArtist, "kkbox_artist_id": songFieldArtist, "amazon_artist_asin": songFieldArtist,
	"soda_artist_id": songFieldArtist, "youtube_music_artist_id": songFieldArtist,

	"duration_secs": songFieldVariant, "player_covers": songFieldVariant, "public_cover_url": songFieldVariant,
	"public_cover_for": songFieldVariant, "video_frame_url": songFieldVariant, "youtube_music_mv": songFieldVariant, "player_spoken": songFieldVariant,
	"lyrics_native_video_id": songFieldVariant, "lyrics_listed_album": songFieldVariant,
	"lyrics_search_title": songFieldVariant, "ts": songFieldVariant, "peripheral_ts": songFieldVariant,
	"peripheral_retry_count": songFieldVariant, "peripheral_pending": songFieldVariant, "song": songFieldVariant, "song_share": songFieldVariant, "players": songFieldVariant,
	"reported": songFieldVariant,
	// 收起来的别的语言的机翻各写法各留各的,按自己正文的指纹认(translationshelf.go),不跟着同步。
	"lyrics_tr_shelf": songFieldVariant,

	"lyrics_decision": songFieldDecision, "lyrics_decision_applied": songFieldDecision,
	"lyrics_sources_seen": songFieldDecision, "lyrics_sources_responded": songFieldDecision,
	"lyrics_sources_skipped": songFieldDecision, "lyrics_sources_enabled": songFieldDecision,
	"lyrics_plugin_majors": songFieldDecision, "lyrics_decision_applied_same": songFieldDecision, "netease_rejected": songFieldDecision,
}
