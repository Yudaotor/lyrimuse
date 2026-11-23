package main

import (
	"encoding/json"
	"errors"
	"slices"
	"sync"
	"time"
)

// 插件的持久键值存储(脚本里的 ctx.storage)。存储跟插件绑定:一个插件一份,报文里没有插件 id,读写不到别的插件的。
// 这里是接口和进程内的实现;落盘(plugins/<id>/storage.json、多个引擎进程之间共享)还没接。见 09 章决策 402。

const (
	// pluginStorageQuotaBytes:每个插件的存储总量(全部键加序列化后的值)。
	pluginStorageQuotaBytes = 262144
	// pluginMaxStorageKeyBytes:存储键的长度上限。
	pluginMaxStorageKeyBytes = 256
)

// errPluginStorageQuota:这次写入之后会超过存储额度,原来的内容不变。
var errPluginStorageQuota = errors.New("plugin storage quota exceeded")

// pluginStorage 是一个插件的键值存储。键是 1 到 pluginMaxStorageKeyBytes 字节的字符串,由调用方先查过;值是 JSON 原文。
// 实现要自己管过期和并发。
type pluginStorage interface {
	// Get:没有这个键或者已经过期时 found 为 false。
	Get(key string) (value json.RawMessage, found bool, err error)
	// Set:ttl 为 0 表示不过期。写入之后总量会超过 pluginStorageQuotaBytes 时返回 errPluginStorageQuota,不写。
	Set(key string, value json.RawMessage, ttl time.Duration) error
	// Delete:existed 是原来有没有这个键(过期的算没有)。
	Delete(key string) (existed bool, err error)
	// Keys:没过期的全部键,按字节序。
	Keys() ([]string, error)
}

// pluginMemoryStorage 是只在这个引擎进程里的存储,进程退出就没了。
type pluginMemoryStorage struct {
	mu      sync.Mutex
	entries map[string]pluginStoredValue
}

type pluginStoredValue struct {
	value json.RawMessage
	// expires:零值 = 不过期。
	expires time.Time
}

func newPluginMemoryStorage() *pluginMemoryStorage {
	return &pluginMemoryStorage{entries: map[string]pluginStoredValue{}}
}

// prune 清掉过期的键。调用方持锁。
func (s *pluginMemoryStorage) prune() {
	now := time.Now()
	for k, e := range s.entries {
		if !e.expires.IsZero() && !now.Before(e.expires) {
			delete(s.entries, k)
		}
	}
}

func (s *pluginMemoryStorage) Get(key string) (json.RawMessage, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune()
	e, ok := s.entries[key]
	return e.value, ok, nil
}

func (s *pluginMemoryStorage) Set(key string, value json.RawMessage, ttl time.Duration) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune()
	total := len(key) + len(value)
	for k, e := range s.entries {
		if k != key {
			total += len(k) + len(e.value)
		}
	}
	if total > pluginStorageQuotaBytes {
		return errPluginStorageQuota
	}
	e := pluginStoredValue{value: slices.Clone(value)}
	if ttl > 0 {
		e.expires = time.Now().Add(ttl)
	}
	s.entries[key] = e
	return nil
}

func (s *pluginMemoryStorage) Delete(key string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune()
	_, ok := s.entries[key]
	delete(s.entries, key)
	return ok, nil
}

func (s *pluginMemoryStorage) Keys() ([]string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune()
	keys := make([]string, 0, len(s.entries))
	for k := range s.entries {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	return keys, nil
}
