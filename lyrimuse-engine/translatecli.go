package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// runTranslateLyricsCLI 是 `lyrimuse-engine translate-lyrics`:把一份歌词按机翻链翻一遍,译文印到标准输出,用了哪几级
// 和按什么顺序起的各级印到标准错误。不读也不写歌词缓存、不改设置,排查「这首为什么没译文」和验证某一级时用。
func runTranslateLyricsCLI(args []string) {
	fs := flag.NewFlagSet("translate-lyrics", flag.ExitOnError)
	file := fs.String("file", "-", "lyrics file (LRC), - for standard input")
	target := fs.String("target", "", "target language code (defaults to the one in Settings)")
	without := fs.String("without", "", "comma-separated engines to treat as down: ytmusic, on-device, user-key, google, bergamot, mymemory")
	order := fs.String("order", "", "comma-separated translation sources to use, in this order, instead of the list in Settings: "+
		strings.Join(translationEngineDefaultOrder, ", "))
	bergamot := fs.Bool("bergamot", false, "turn the Bergamot step on even if it is off in Settings")
	onDeviceOnly := fs.Bool("on-device-only", false, "never send lyrics to a network service")
	models := fs.String("models", "", "Bergamot model folder (defaults to the app's)")
	timeout := fs.Duration("timeout", 90*time.Second, "time limit for the whole song")
	keyFile := fs.String("key-file", "", "service=file, comma-separated: use the API key in that file for microsoft, deepl, niutrans, google or llm "+
		"instead of none (the key stays off the command line)")
	llmEndpoint := fs.String("llm-endpoint", "", "base URL of an OpenAI-compatible API for the llm source, e.g. http://localhost:11434/v1 "+
		"(a local address needs no key)")
	llmModel := fs.String("llm-model", "", "model name for the llm source")
	songLang := fs.String("song-language", "", "language the app has on record for the song (nan for Taiwanese Hokkien, yue for Cantonese); "+
		"defaults to what the lyrics look like")
	_ = fs.Parse(args)
	accounts := map[string]userKeyAccount{}
	if *keyFile != "" {
		var err error
		if accounts, err = readTranslateKeyFiles(*keyFile); err != nil {
			fmt.Fprintln(os.Stderr, "translate-lyrics:", err)
			os.Exit(2)
		}
	}
	if *llmEndpoint != "" || *llmModel != "" {
		a, ok := llmAccount(*llmEndpoint, *llmModel, accounts[userKeyServiceLLM].key)
		if !ok {
			fmt.Fprintln(os.Stderr, "translate-lyrics: -llm-endpoint wants an https or local http address, -llm-model a model name, "+
				"and a remote address a key (-key-file llm=file)")
			os.Exit(2)
		}
		accounts[userKeyServiceLLM] = a
	}
	if len(accounts) > 0 {
		userKeyTranslateAccount = func(service string) (userKeyAccount, bool) {
			a, ok := accounts[service]
			return a, ok
		}
	}

	if dir := configDir(); dir != "" {
		setFeatures(loadFeatureFlags(filepath.Join(dir, clientName+"-features.json")))
	}
	f := features()
	if *order != "" {
		var entries []translationEngineEntry
		for _, id := range strings.Split(*order, ",") {
			if id = strings.TrimSpace(id); !slices.Contains(translationEngineDefaultOrder, id) {
				fmt.Fprintf(os.Stderr, "translate-lyrics: unknown translation source %q\n", id)
				os.Exit(2)
			}
			entries = append(entries, translationEngineEntry{ID: id, On: true})
		}
		f.LyricsTranslationEngines = resolveTranslationEngines(featureFlagsFile{LyricsTranslationEngines: entries})
	}
	f.LyricsTranslationEngines = f.translationEngines()
	if *bergamot && !f.translationEngineOn(translationEngineBergamot) {
		// 照默认顺序插在 MyMemory 前面。
		at := slices.Index(f.LyricsTranslationEngines, translationEngineMyMemory)
		if at < 0 {
			at = len(f.LyricsTranslationEngines)
		}
		f.LyricsTranslationEngines = slices.Insert(slices.Clone(f.LyricsTranslationEngines), at, translationEngineBergamot)
	}
	if *onDeviceOnly {
		f.LyricsTranslationEngines = slices.DeleteFunc(slices.Clone(f.LyricsTranslationEngines), func(id string) bool {
			if id == userKeyServiceLLM {
				a, ok := userKeyTranslateAccount(id)
				return !ok || !llmEndpointLocal(a.endpoint)
			}
			return !translationEngineLocal(id)
		})
	}
	drop := func(ids ...string) {
		f.LyricsTranslationEngines = slices.DeleteFunc(slices.Clone(f.LyricsTranslationEngines), func(id string) bool { return slices.Contains(ids, id) })
	}
	if *models != "" {
		bergamotModelsDir = func() string { return *models }
	}
	// 当作连不上的服务:本机没人听的端口,走的是真断网那条路。
	const nowhere = "http://127.0.0.1:1"
	myMemory := ""
	for _, name := range strings.Split(*without, ",") {
		switch strings.TrimSpace(name) {
		case "":
		case "ytmusic":
			lyricsSourceTranslations = func(context.Context, string, string) map[string]string { return nil }
		case "on-device":
			onDeviceTranslator = func(context.Context, string, string, []string) ([]string, error) {
				return nil, errOnDeviceUnavailable
			}
		case "user-key":
			drop(userKeyServiceMicrosoft, userKeyServiceDeepL, userKeyServiceNiutrans, userKeyServiceLLM)
			userKeyTranslateEndpoints.google = ""
		case "google":
			googleTranslateEndpoint = nowhere
		case "bergamot":
			drop(translationEngineBergamot)
		case "mymemory":
			myMemory = nowhere
		default:
			fmt.Fprintf(os.Stderr, "translate-lyrics: unknown engine %q\n", name)
			os.Exit(2)
		}
	}
	setFeatures(f)

	in := os.Stdin
	if *file != "-" {
		opened, err := os.Open(*file)
		if err != nil {
			fmt.Fprintln(os.Stderr, "translate-lyrics:", err)
			os.Exit(2)
		}
		defer opened.Close()
		in = opened
	}
	lyrics, err := io.ReadAll(in)
	if err != nil {
		fmt.Fprintln(os.Stderr, "translate-lyrics:", err)
		os.Exit(2)
	}
	to := *target
	if to == "" {
		to = f.LyricsTranslationLanguage
	}
	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()
	started := time.Now()
	if *songLang == "" {
		*songLang = entrySongLanguage("", string(lyrics), "", nil)
	}
	ctx = withTranslationSongLanguage(ctx, *songLang)
	res, err := machineTranslateLRCWithBase(ctx, translateClient, myMemory, string(lyrics), myMemoryLangCode(to), "", "")
	took := time.Since(started).Seconds()
	switch {
	case err != nil:
		fmt.Fprintf(os.Stderr, "translate-lyrics: %v (%.1fs)\n", err, took)
		os.Exit(1)
	case res.lrc == "":
		fmt.Fprintf(os.Stderr, "translate-lyrics: no translation, nothing to translate=%t, daily quota reached=%t (%.1fs)\n",
			res.nothingToTranslate, res.quotaReached, took)
		os.Exit(1)
	}
	fmt.Println(res.lrc)
	fmt.Fprintf(os.Stderr, "engines: %s, order: %s (%.1fs)\n", res.engines, res.order, took)
}

// readTranslateKeyFiles 读 -key-file 给的 service=file 列表。密钥登记进日志脱敏,文件里首尾的空白去掉。
func readTranslateKeyFiles(spec string) (map[string]userKeyAccount, error) {
	out := map[string]userKeyAccount{}
	for _, pair := range strings.Split(spec, ",") {
		name, file, ok := strings.Cut(strings.TrimSpace(pair), "=")
		service := resolveUserKeyService(name)
		if !ok || service == userKeyServiceOff {
			return nil, fmt.Errorf("-key-file wants service=file, got %q", pair)
		}
		data, err := os.ReadFile(file)
		if err != nil {
			return nil, fmt.Errorf("read the %s key: %w", service, err)
		}
		key := strings.TrimSpace(string(data))
		if key == "" {
			return nil, fmt.Errorf("the %s key file is empty", service)
		}
		registerSecrets(key)
		out[service] = userKeyAccount{service: service, key: key}
	}
	return out, nil
}
