package main

import (
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"unicode"
)

// ---- 内置的 Last.fm API key ----
//
// 发版构建把作者那把 key 放进 .app 的 Contents/Resources/lastfm-app.dat(lyrimuse/scripts/lastfm-app-blob.py,build.sh 调),
// 引擎跟它在同一个目录。没有这份文件的构建(源码自编、fork、单测)没有内置 key,只走用户自己的 key。
// 文件是轻度混淆、不是加密:base64 的「v1\n<key>\n<secret>[\n<account>]」异或一段 SHA-256 密钥流;account 是 key 所属的
// Last.fm 账号,只有 App 查 Pro 状态用,引擎认得这一行、不用它。三处解码要一致:
// 这里、Core 的 LastfmBuiltinCredentials、生成脚本(两边单测解同一组向量)。见 12 章决策 104。

const (
	lastfmBuiltinFileName = "lastfm-app.dat"
	lastfmBuiltinMaskSeed = "me.yudaotor.lyrimuse/lastfm-app"
)

type lastfmAppCreds struct {
	key, secret string
}

// lastfmBuiltinPath:内置 key 文件的位置,测试换成临时文件。
var lastfmBuiltinPath = func() string {
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	return filepath.Join(filepath.Dir(exe), lastfmBuiltinFileName)
}

var (
	lastfmBuiltinMu     sync.Mutex
	lastfmBuiltinLoaded bool
	lastfmBuiltinCreds  lastfmAppCreds
)

// lastfmBuiltin 返回内置 key;构建里没有就 ok = false。读一次就记住(文件随 .app 一起换,换了引擎也会重启)。
func lastfmBuiltin() (lastfmAppCreds, bool) {
	lastfmBuiltinMu.Lock()
	defer lastfmBuiltinMu.Unlock()
	if !lastfmBuiltinLoaded {
		lastfmBuiltinLoaded = true
		lastfmBuiltinCreds = lastfmAppCreds{}
		if p := lastfmBuiltinPath(); p != "" {
			data, err := os.ReadFile(p)
			if err != nil {
				noteFileErr("read", p, err)
			} else if c, err := decodeLastfmAppBlob(data); err == nil {
				lastfmBuiltinCreds = c
			} else {
				warnf("lastfm: built-in key file %s unreadable: %v", p, err)
			}
		}
	}
	return lastfmBuiltinCreds, lastfmBuiltinCreds.key != ""
}

// setLastfmBuiltinForTest 换掉内置 key(空 = 没有),返回还原函数。
func setLastfmBuiltinForTest(key, secret string) func() {
	lastfmBuiltinMu.Lock()
	prevLoaded, prev := lastfmBuiltinLoaded, lastfmBuiltinCreds
	lastfmBuiltinLoaded, lastfmBuiltinCreds = true, lastfmAppCreds{key: key, secret: secret}
	lastfmBuiltinMu.Unlock()
	return func() {
		lastfmBuiltinMu.Lock()
		lastfmBuiltinLoaded, lastfmBuiltinCreds = prevLoaded, prev
		lastfmBuiltinMu.Unlock()
	}
}

func lastfmAppMask(n int) []byte {
	out := make([]byte, 0, n+sha256.Size)
	for i := 0; len(out) < n; i++ {
		sum := sha256.Sum256([]byte(lastfmBuiltinMaskSeed + ":" + strconv.Itoa(i)))
		out = append(out, sum[:]...)
	}
	return out[:n]
}

func decodeLastfmAppBlob(data []byte) (lastfmAppCreds, error) {
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(data)))
	if err != nil {
		return lastfmAppCreds{}, err
	}
	m := lastfmAppMask(len(raw))
	for i := range raw {
		raw[i] ^= m[i]
	}
	parts := strings.Split(string(raw), "\n")
	if (len(parts) != 3 && len(parts) != 4) || parts[0] != "v1" || slices.Contains(parts[1:], "") ||
		strings.IndexFunc(strings.Join(parts[1:], ""), unicode.IsSpace) >= 0 {
		return lastfmAppCreds{}, errors.New("unexpected format")
	}
	return lastfmAppCreds{key: parts[1], secret: parts[2]}, nil
}
