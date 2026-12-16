package main

import (
	"slices"
	"strings"
)

// 翻译来源:设置里那张能开关、能排序的列表(features.json 的 lyrics_translation_engines)。机翻链按它的顺序跑开着的那几级,
// 歌词源自带的译文(第 0 级)不在列表里,照旧排最前。规则见 machineTranslateLRCWithBase 和 10 章决策 96。

// 列表里的来源 id。自填密钥的三家和大模型(llm)跟 userKeyService* 同名。App 侧 TranslationEngine 的 rawValue 跟这里逐字一致。
const (
	translationEngineApple    = "apple"
	translationEngineBergamot = "bergamot"
	translationEngineGoogle   = "google"
	translationEngineMyMemory = "mymemory"
)

// translationEngineDefaultOrder:新装时的顺序,也是旧设置推导出来的顺序。App 侧 TranslationEngine.allCases 跟它同序。
var translationEngineDefaultOrder = []string{
	translationEngineApple, userKeyServiceMicrosoft, userKeyServiceDeepL, userKeyServiceNiutrans, userKeyServiceLLM,
	translationEngineGoogle, translationEngineBergamot, translationEngineMyMemory,
}

// translationEngineLocal:歌词一定不出这台机器的两级。大模型那一级看地址(llmEndpointLocal),不在这里。
func translationEngineLocal(id string) bool {
	return id == translationEngineApple || id == translationEngineBergamot
}

// translationEngineEntry 是列表里的一行。
type translationEngineEntry struct {
	ID string `json:"id"`
	On bool   `json:"on"`
}

// resolveTranslationEngines 返回开着的来源,按列表顺序。不认识的 id 和重复的跳过;列表里没写到的已知来源按关。
// 新键缺失时按旧的三个键推导(legacyTranslationEngines)。
func resolveTranslationEngines(f featureFlagsFile) []string {
	entries := f.LyricsTranslationEngines
	if entries == nil {
		entries = legacyTranslationEngines(boolOr(f.LyricsBergamotTranslation, false),
			boolOr(f.LyricsTranslationOnDeviceOnly, false), resolveTranslationService(f.LyricsTranslationService))
	}
	seen := map[string]bool{}
	out := []string{}
	for _, e := range entries {
		id := strings.ToLower(strings.TrimSpace(e.ID))
		if seen[id] || !slices.Contains(translationEngineDefaultOrder, id) {
			continue
		}
		seen[id] = true
		if e.On {
			out = append(out, id)
		}
	}
	return out
}

// legacyTranslationEngines 把旧设置换成列表,跟 App 的迁移(Core TranslationEngineList.migrated)同一套规则:
// 端上翻译开;Bergamot 照旧开关;Google、MyMemory 在没开「只用本机翻译」时开;自填密钥只开旧下拉选中的那家,
// 开了「只用本机翻译」时也关。顺序是默认顺序,跟旧的链一致。
func legacyTranslationEngines(bergamot, onDeviceOnly bool, service string) []translationEngineEntry {
	out := make([]translationEngineEntry, 0, len(translationEngineDefaultOrder))
	for _, id := range translationEngineDefaultOrder {
		var on bool
		switch id {
		case translationEngineApple:
			on = true
		case translationEngineBergamot:
			on = bergamot
		case translationEngineGoogle, translationEngineMyMemory:
			on = !onDeviceOnly
		default:
			on = !onDeviceOnly && id == service
		}
		out = append(out, translationEngineEntry{ID: id, On: on})
	}
	return out
}

// translationEngines:开着的来源,按顺序。LyricsTranslationEngines 为 nil(没经过 buildFeatureFlags 的零值)时按旧设置的缺省
// 推导;全关是非 nil 的空切片。
func (f featureFlags) translationEngines() []string {
	if f.LyricsTranslationEngines == nil {
		return resolveTranslationEngines(featureFlagsFile{})
	}
	return f.LyricsTranslationEngines
}

// translationEngineOn:这一级此刻还开着。链在每一级开跑前现读,翻到一半关掉的那一级不再发。
func (f featureFlags) translationEngineOn(id string) bool {
	return slices.Contains(f.translationEngines(), id)
}

// machineTranslationOn:「无译文时自动翻译」开着,且列表里至少开着一级。全关等于不机翻。
func (f featureFlags) machineTranslationOn() bool {
	return f.LyricsMachineTranslation && len(f.translationEngines()) > 0
}
