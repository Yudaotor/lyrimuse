package main

import "context"

type knownSongLanguageKey struct{}

// withKnownSongLanguage 给 ctx 挂上这首歌的语种(songLanguageMandarin / songLanguageCantonese / songLanguageHokkien),空串 = 不知道。
// 后挂的盖过先挂的,空串也盖。
func withKnownSongLanguage(ctx context.Context, language string) context.Context {
	return context.WithValue(ctx, knownSongLanguageKey{}, language)
}

// knownSongLanguageFrom:这一轮开查时引擎已经知道的语种,不知道为空。只有两段式适配器读它(TwoStageQuery.Language);
// 内置来源的检索、挑选、打分都不读,别在那些地方用它。
func knownSongLanguageFrom(ctx context.Context) string {
	language, _ := ctx.Value(knownSongLanguageKey{}).(string)
	return language
}

// withCachedSongLanguageLocked:这首在缓存里的条目记着语种(SongLanguage,跟歌词同写同清)时挂到 ctx 上。条目已经有歌词的
// 重查(重评、已有歌词的再查一轮、手动重新匹配、手动搜索、共享组重搜)才挂得上;首次解析没有条目、补空的条目没有歌词。
// 调用方持有 enrichMu。见 09 章决策 475。
func withCachedSongLanguageLocked(ctx context.Context, key string) context.Context {
	return withKnownSongLanguage(ctx, enrichCache.at(key).SongLanguage)
}
