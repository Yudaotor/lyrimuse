package main

import (
	"strings"
	"sync"
)

// Apple 目录里这首歌的繁体写法。本地歌名是简体、Apple 目录(iTunes 搜索、区服遍历、Apple Music 匹配)里同一首是繁体时记下来,
// 给按原样收录的源(LRCLIB,resolveLRCLIBLyricForms)多问一种写法:LRCLIB 上港台歌多按繁体收录,只按简体问查不到。
// 只记在内存:同一首歌的别名轮、升级重试在同一个进程里,search-lyrics 子进程里先查的 Apple 目录也在同一个进程。见 09 章决策 520。
var (
	catalogTitleFormMu sync.Mutex
	catalogTitleForms  = map[string]string{}
)

// catalogTitleFormsMax:条目数到了整张清掉重记。只给正在解析的几首用,用不着多。
const catalogTitleFormsMax = 512

// catalogTitleFormKey 按本地歌名、专辑记:别名轮换的是歌手,歌名和专辑不变。歌名按 looseKeyPart(繁简折叠),简体本地名和
// 繁体目录名落在同一个键上。
func catalogTitleFormKey(title, album string) string {
	return looseKeyPart(title) + "|" + looseKeyPart(album)
}

// catalogTitleFormWorth:目录歌名跟本地只差繁简写法、目录那份带繁体字时返回目录那份(去掉首尾空白、NFC 组合),否则空串。
// 别的差别(括号段、大小写、标点)不算:那些不是另一种写法,多问一轮只是多打请求。纯函数。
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

// noteCatalogTitleForm 记下目录里这一首的另一种写法(catalogTitleFormWorth 不认的不记)。
func noteCatalogTitleForm(title, album, catalog string) {
	form := catalogTitleFormWorth(title, catalog)
	if form == "" {
		return
	}
	key := catalogTitleFormKey(title, album)
	catalogTitleFormMu.Lock()
	defer catalogTitleFormMu.Unlock()
	if len(catalogTitleForms) >= catalogTitleFormsMax {
		catalogTitleForms = map[string]string{}
	}
	catalogTitleForms[key] = form
}

// catalogTitleFormFor:noteCatalogTitleForm 给这首歌记下的写法,没有是空串。title 是交给歌词源的那份(可能已经繁转简)。
func catalogTitleFormFor(title, album string) string {
	catalogTitleFormMu.Lock()
	form := catalogTitleForms[catalogTitleFormKey(title, album)]
	catalogTitleFormMu.Unlock()
	if form == "" || catalogTitleFormWorth(title, form) == "" {
		return ""
	}
	return form
}
