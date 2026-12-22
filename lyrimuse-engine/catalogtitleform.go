package main

import (
	"strings"
	"sync"
)

// 这首歌在目录里的繁体写法。本地标签是简体、Apple 目录(iTunes 搜索、区服遍历、Apple Music 匹配)里同一首的歌名或署名是繁体时
// 记下来,给按原样收录的源(LRCLIB,lrclib.go 的 lrclibTraditionalForm)多问一种写法:LRCLIB 上港台歌多按繁体收录,歌名、歌手
// 有一个字形对不上就搜不到。只记在内存:同一首歌的别名轮、升级重试在同一个进程里,search-lyrics 子进程里先查的 Apple 目录也在
// 同一个进程。见 09 章决策 520、522。
var (
	catalogTitleFormMu sync.Mutex
	catalogTitleForms  = map[string]catalogForm{}
)

// catalogForm:目录里同一条结果的歌名和署名,原样(去首尾空白、NFC 组合)。
type catalogForm struct{ title, artist string }

// catalogTitleFormsMax:条目数到了整张清掉重记。只给正在解析的几首用,用不着多。
const catalogTitleFormsMax = 512

// catalogTitleFormKey 按本地歌名、专辑记:别名轮换的是歌手,歌名和专辑不变。歌名按 looseKeyPart(繁简折叠),简体本地名和
// 繁体目录名落在同一个键上。
func catalogTitleFormKey(title, album string) string {
	return looseKeyPart(title) + "|" + looseKeyPart(album)
}

// catalogTitleFormWorth:目录写法跟本地只差繁简、目录那份带繁体字时返回目录那份(去掉首尾空白、NFC 组合),否则空串。歌名、署名
// 都用它判。别的差别(括号段、大小写、标点)不算:那些不是另一种写法,多问一轮只是多打请求。纯函数。
func catalogTitleFormWorth(local, catalog string) string {
	l, c := composeNFC(strings.TrimSpace(local)), composeNFC(strings.TrimSpace(catalog))
	if l == "" || c == "" || c == l {
		return ""
	}
	sc := toSimplified(c)
	if sc == c || sc != toSimplified(l) {
		return ""
	}
	return c
}

// noteCatalogTitleForm 记下目录里这一首的写法。歌名折成简体后要跟本地相同,而且歌名、署名至少一个带繁体字;歌名带繁体的那份不被
// 歌名不带的盖掉(大陆区目录的歌名是简体)。artist 是同一条目录结果的署名,没有时为空。
func noteCatalogTitleForm(title, album, catalogTitle, catalogArtist string) {
	f := catalogForm{title: composeNFC(strings.TrimSpace(catalogTitle)), artist: composeNFC(strings.TrimSpace(catalogArtist))}
	local := composeNFC(strings.TrimSpace(title))
	if local == "" || toSimplified(f.title) != toSimplified(local) {
		return
	}
	titleTrad := toSimplified(f.title) != f.title
	if !titleTrad && toSimplified(f.artist) == f.artist {
		return
	}
	key := catalogTitleFormKey(title, album)
	catalogTitleFormMu.Lock()
	defer catalogTitleFormMu.Unlock()
	old, ok := catalogTitleForms[key]
	if ok && !titleTrad && toSimplified(old.title) != old.title {
		return
	}
	// 同一首的另一条结果署的是罗马字(美区「Stefanie Sun」)时,留着先前记下的繁体署名。
	if ok && toSimplified(f.artist) == f.artist && toSimplified(old.artist) != old.artist {
		f.artist = old.artist
	}
	if !ok && len(catalogTitleForms) >= catalogTitleFormsMax {
		catalogTitleForms = map[string]catalogForm{}
	}
	catalogTitleForms[key] = f
}

// catalogFormFor:noteCatalogTitleForm 给这首歌记下的歌名、署名里跟本地只差繁简、带繁体字的那份,没有的那一栏是空串。title、artist
// 是交给歌词源的那份(可能已经繁转简)。
func catalogFormFor(artist, title, album string) (formArtist, formTitle string) {
	catalogTitleFormMu.Lock()
	f := catalogTitleForms[catalogTitleFormKey(title, album)]
	catalogTitleFormMu.Unlock()
	return catalogTitleFormWorth(artist, f.artist), catalogTitleFormWorth(title, f.title)
}
