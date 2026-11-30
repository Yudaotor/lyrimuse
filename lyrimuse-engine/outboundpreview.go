package main

import (
	"encoding/json"
	"fmt"
	"os"
)

// outboundPreviewTitle / outboundPreviewArtist:预览用的曲目。歌手以 Lyrimuse测试 开头,跟测试曲同一个口径。
const (
	outboundPreviewTitle  = "Outbound Preview"
	outboundPreviewArtist = "Lyrimuse测试"
)

// outboundPreview:按给的来源名拼一首没有封面、没有歌词的曲目,交回要发给 ListenBrainz 的 single 请求体和推给网页中继
// 的状态,两份都走真实发送用的那条路(lbSubmitBody、relayStateWith)。不读缓存、不联网、不写盘。
func outboundPreview(coverSource, lyricsSource string) (map[string]json.RawMessage, error) {
	enr := map[string]string{"cover_source": coverSource, "lyrics_source": lyricsSource}
	s := snapshot{Title: outboundPreviewTitle, Artist: outboundPreviewArtist, Remote: true}
	lb, err := lbSubmitBody("single", 1, lbMetaWith(s, enr))
	if err != nil {
		return nil, err
	}
	relay, err := json.Marshal(relayStateWith(s, enr, true, "mac", 0, true))
	if err != nil {
		return nil, err
	}
	return map[string]json.RawMessage{"listenbrainz": lb, "relay": relay}, nil
}

func runOutboundPreviewCLI(args []string) {
	coverSource, lyricsSource := "netease", pluginSourcePrefix+"org.example.preview"
	for i := 0; i+1 < len(args); i += 2 {
		switch args[i] {
		case "-cover-source":
			coverSource = args[i+1]
		case "-lyrics-source":
			lyricsSource = args[i+1]
		}
	}
	out, err := outboundPreview(coverSource, lyricsSource)
	if err == nil {
		err = json.NewEncoder(os.Stdout).Encode(out)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "outbound-preview:", err)
		os.Exit(1)
	}
}
