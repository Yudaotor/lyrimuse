package main

import (
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"os"
	"slices"
	"sync"
	"time"
)

// 自填密钥的翻译服务被拒:引擎 → App 的状态文件(lyrimuse-translate-status.json)。这一级失败时 Google 悄悄接手,不写出来用户
// 就不知道自己填的那家没在用。只在密钥被拒、额度用完时存在;这一家翻成一次、换了这一家的密钥(applyConfigChange)、
// 引擎启动都删。App 用存着的密钥「测试」测通了这一家也会删,引擎看到文件没了就解除这一家的冷却(userKeyStatusDismissed)。只记一条:几家都开着、先后被拒时留最后那家;App 按 service 认,挂在那一家那一行上。App 侧读取在 Core TranslationServiceStatus,样例在 shared/testdata/translate-status/。

const userKeyStatusSchema = 1

type userKeyStatusFile struct {
	Schema  int    `json:"schema"`
	Service string `json:"service"`
	Kind    string `json:"kind"`
	Since   int64  `json:"since"` // 第一次被拒的时刻(unix 秒)
}

var (
	userKeyStatusMu      sync.Mutex
	userKeyStatusPath    string // 空 = 不落盘(单测、子命令)
	userKeyStatusWritten userKeyStatusFile
)

// setUserKeyStatusPath 登记状态文件的路径,同时删掉上一次运行留下的那份。
func setUserKeyStatusPath(path string) {
	userKeyStatusMu.Lock()
	userKeyStatusPath = path
	userKeyStatusMu.Unlock()
	clearUserKeyStatus()
}

// noteUserKeyFailure:密钥被拒、额度用完、大模型的地址或模型名不对才写(都要用户去改设置);同一家同一种已经写过就不动
// (since 留第一次的)。
func noteUserKeyFailure(e *userKeyError) {
	switch e.kind {
	case userKeyFailAuth, userKeyFailQuota, userKeyFailAuthOrQuota, userKeyFailModel:
	default:
		return
	}
	userKeyStatusMu.Lock()
	defer userKeyStatusMu.Unlock()
	if userKeyStatusPath == "" || userKeyStatusWritten.Service == e.service && userKeyStatusWritten.Kind == e.kind {
		return
	}
	next := userKeyStatusFile{Schema: userKeyStatusSchema, Service: e.service, Kind: e.kind, Since: time.Now().Unix()}
	data, err := json.Marshal(next)
	if err != nil {
		return
	}
	if writeFileAtomic(userKeyStatusPath, data) == nil {
		userKeyStatusWritten = next
	}
}

// noteUserKeyWorked:service 翻成过一次,状态文件记的正是这一家就删掉。
func noteUserKeyWorked(service string) {
	userKeyStatusMu.Lock()
	written := userKeyStatusWritten != userKeyStatusFile{} && userKeyStatusWritten.Service == service
	userKeyStatusMu.Unlock()
	if written {
		clearUserKeyStatus()
	}
}

// clearUserKeyStatusFor:状态文件记的是 services 里的某一家才删(换了那一家的密钥或区域)。
func clearUserKeyStatusFor(services ...string) {
	userKeyStatusMu.Lock()
	written := userKeyStatusWritten.Service
	userKeyStatusMu.Unlock()
	if written != "" && slices.Contains(services, written) {
		clearUserKeyStatus()
	}
}

// userKeyStatusDismissed:这次运行写过的状态文件记的是 service、文件已经不在了(App 撤掉的),返回 true 并忘掉写过的那份。
func userKeyStatusDismissed(service string) bool {
	userKeyStatusMu.Lock()
	defer userKeyStatusMu.Unlock()
	if userKeyStatusPath == "" || userKeyStatusWritten.Service != service {
		return false
	}
	if _, err := os.Stat(userKeyStatusPath); !errors.Is(err, fs.ErrNotExist) {
		return false
	}
	userKeyStatusWritten = userKeyStatusFile{}
	return true
}

func clearUserKeyStatus() {
	userKeyStatusMu.Lock()
	defer userKeyStatusMu.Unlock()
	userKeyStatusWritten = userKeyStatusFile{}
	if userKeyStatusPath == "" {
		return
	}
	if err := os.Remove(userKeyStatusPath); err != nil && !errors.Is(err, fs.ErrNotExist) {
		log.Printf("translate: could not remove the translation service status file: %v", err)
	}
}
