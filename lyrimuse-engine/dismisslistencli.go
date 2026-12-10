package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// 待补清单上「删除」一行用的两种标记行:只让那一边的补交、重发不再交这次收听,收听行本身留着。
//
// 收听行留着是硬约束:收听同步(listenSyncExclusionsFor)靠本机收听日志认「这是 Lyrimuse 自己的收听」,整条删掉之后,
// 这次收听若已经在对面,同步会把它当成别处来的搬回被删的那一边。见 12 章决策 167。
const (
	listenDismissLastfm       = "sd"
	listenDismissListenBrainz = "bd"
)

const (
	dismissServiceLastfm       = "lastfm"
	dismissServiceListenBrainz = "listenbrainz"
)

// `lyrimuse-engine dismiss-listen -service lastfm|listenbrainz -uts <秒> [-uts ...]`:把这几次收听从那一边的待补里拿掉。
// 追加标记行,再把它们从那一边的待重发队列里撤掉(dismissListens)。输出 {"dismissed": n},n = 此刻在那一边已移除的条数
// (日志里没有这次收听的不算)。
func runDismissListenCLI(args []string) {
	fs := flag.NewFlagSet("dismiss-listen", flag.ExitOnError)
	var utsList utsFlag
	fs.Var(&utsList, "uts", "要移除的收听时间戳(Unix 秒),可重复,或用逗号分隔")
	service := fs.String("service", "", "从哪一边的待补里移除:lastfm 或 listenbrainz")
	cfgPath := fs.String("config", "", "配置文件路径(默认数据目录里的 config.json)")
	if err := fs.Parse(args); err != nil {
		os.Exit(2)
	}
	if *service != dismissServiceLastfm && *service != dismissServiceListenBrainz {
		fmt.Fprintf(os.Stderr, "dismiss-listen: -service 只认 %s 或 %s\n", dismissServiceLastfm, dismissServiceListenBrainz)
		os.Exit(2)
	}
	if len(utsList) == 0 {
		fmt.Fprintln(os.Stderr, "dismiss-listen: 至少要给一个 -uts")
		os.Exit(2)
	}
	resolved := *cfgPath
	if resolved == "" {
		if configDir() == "" {
			fmt.Fprintln(os.Stderr, "dismiss-listen: 拿不到家目录(LYRIMUSE_CONFIG_DIR 也没设)")
			os.Exit(1)
		}
		resolved = filepath.Join(configDir(), "config.json")
	}
	dir := filepath.Dir(resolved)
	// 只设路径,不调 initListenLog:那会顺带压缩一次收听日志。
	setListenLogPath(filepath.Join(dir, clientName+"-listens.jsonl"))
	lfmRetryPath = filepath.Join(dir, clientName+"-lastfm-retry.json")
	lbRetryPath = filepath.Join(dir, clientName+"-lb-retry.json")

	n, err := dismissListens(*service, utsList)
	if err != nil {
		fmt.Fprintf(os.Stderr, "dismiss-listen: %v\n", err)
		os.Exit(1)
	}
	_ = json.NewEncoder(os.Stdout).Encode(struct {
		Dismissed int `json:"dismissed"`
	}{n})
}

// dismissListens 给日志里有这次收听的那几条追加 service 那一边的移除标记(已经标过的不重写),再从那一边的待重发队列里撤掉
// 全部 targets。读和追加在同一把锁里(appendListenLogLinesIf)。返回此刻在那一边已移除的条数。
func dismissListens(service string, targets []int64) (int, error) {
	var mark string
	switch service {
	case dismissServiceLastfm:
		mark = listenDismissLastfm
	case dismissServiceListenBrainz:
		mark = listenDismissListenBrainz
	default:
		return 0, fmt.Errorf("不认识的服务 %q", service)
	}
	drop := make(map[int64]bool, len(targets))
	for _, u := range targets {
		drop[u] = true
	}
	n := 0
	now := time.Now().Unix()
	_, err := appendListenLogLinesIf(func(all []listenLogLine) []listenLogLine {
		f := foldListenLog(all)
		done := f.lfmDismissed
		if mark == listenDismissListenBrainz {
			done = f.lbDismissed
		}
		var out []listenLogLine
		seen := make(map[int64]bool, len(targets))
		for _, uts := range targets {
			if seen[uts] {
				continue
			}
			seen[uts] = true
			if _, ok := f.listens[uts]; !ok {
				continue
			}
			n++
			if !done[uts] {
				out = append(out, listenLogLine{T: mark, V: listenLogSchemaVersion, UTS: uts, AT: now})
			}
		}
		return out
	})
	if err != nil {
		return 0, fmt.Errorf("写收听日志失败: %w", err)
	}
	if mark == listenDismissLastfm {
		dropLfmRetryTimestamps(drop)
	} else {
		dropLBRetryTimestamps(drop)
	}
	return n, nil
}
