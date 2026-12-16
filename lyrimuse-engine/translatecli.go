package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// runTranslateLyricsCLI 是 `lyrimuse-engine translate-lyrics`:把一份歌词按机翻链翻一遍,译文印到标准输出,用了哪几级
// 印到标准错误。不读也不写歌词缓存、不改设置,排查「这首为什么没译文」和验证某一级时用。
func runTranslateLyricsCLI(args []string) {
	fs := flag.NewFlagSet("translate-lyrics", flag.ExitOnError)
	file := fs.String("file", "-", "lyrics file (LRC), - for standard input")
	target := fs.String("target", "", "target language code (defaults to the one in Settings)")
	without := fs.String("without", "", "comma-separated engines to treat as down: ytmusic, on-device, user-key, google, bergamot, mymemory")
	bergamot := fs.Bool("bergamot", false, "turn the Bergamot step on even if it is off in Settings")
	onDeviceOnly := fs.Bool("on-device-only", false, "never send lyrics to a network service")
	models := fs.String("models", "", "Bergamot model folder (defaults to the app's)")
	timeout := fs.Duration("timeout", 90*time.Second, "time limit for the whole song")
	_ = fs.Parse(args)

	if dir := configDir(); dir != "" {
		setFeatures(loadFeatureFlags(filepath.Join(dir, clientName+"-features.json")))
	}
	f := features()
	f.LyricsBergamotTranslation = f.LyricsBergamotTranslation || *bergamot
	f.LyricsTranslationOnDeviceOnly = f.LyricsTranslationOnDeviceOnly || *onDeviceOnly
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
			f.LyricsTranslationService = ""
		case "google":
			googleTranslateEndpoint = nowhere
		case "bergamot":
			f.LyricsBergamotTranslation = false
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
	fmt.Fprintf(os.Stderr, "engines: %s (%.1fs)\n", res.engines, took)
}
