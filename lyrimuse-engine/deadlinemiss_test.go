package main

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"testing"
)

// 同一次解析里被总截止掐掉过的源,补缺席的轮次不再为它跑;没挂记录的 ctx 照旧。
func TestLyricSourcesWorthRetrySkipsDeadlineMisses(t *testing.T) {
	ctx := withLyricDeadlineMisses(context.Background())
	if again := withLyricDeadlineMisses(ctx); again != ctx {
		t.Fatal("已经挂了就该原样返回,同一次解析共用一份")
	}
	before := lyricSourcesWorthRetry(ctx, nil)
	if !slices.Contains(before, "kugou") {
		t.Skipf("用例前提:kugou 该在名单里(本机设置关了这个源?) %v", before)
	}
	noteLyricDeadlineMiss(ctx, "kugou")
	after := lyricSourcesWorthRetry(ctx, nil)
	if slices.Contains(after, "kugou") {
		t.Errorf("被截止掐掉过的源不该再进补缺席名单: %v", after)
	}
	if len(after) != len(before)-1 {
		t.Errorf("别的源不受影响: before=%v after=%v", before, after)
	}
	if !slices.Contains(lyricSourcesWorthRetry(context.Background(), nil), "kugou") {
		t.Error("没挂记录的 ctx 不受影响")
	}
}

// 一次解析里有请求没问成的源记下来:传输失败、被闸拦下、5xx、429 算;同一个端点重试成功清掉,别的端点不清;调用方取消的不算。
func TestLyricSourceUnansweredTracksFailedEndpoints(t *testing.T) {
	ctx := withLyricDeadlineMisses(context.Background())
	const search, lyric = "https://music.163.com/api/search?s=1", "https://music.163.com/api/lyric?id=1"
	note := func(url string, status int, err error) {
		noteLyricSourceAnswer(withOutboundSource(mustReq(t, ctx, http.MethodGet, url)), &http.Response{StatusCode: status}, err)
	}
	want := func(name string, unanswered bool) {
		t.Helper()
		if got := lyricSourceUnanswered(ctx, lyricSourceNetease); got != unanswered {
			t.Errorf("%s:没问成 = %v", name, got)
		}
	}
	note(search, http.StatusOK, nil)
	want("问成了", false)
	note(search, 0, context.Canceled)
	want("自己取消的", false)
	for _, status := range []int{http.StatusTooManyRequests, http.StatusBadGateway} {
		note(search, status, nil)
		want(http.StatusText(status), true)
		note(search, http.StatusNotFound, nil)
		want("重试答了没有", false)
	}
	note(lyric, 0, errors.New("connection reset"))
	note(search, http.StatusOK, nil)
	want("取词那一步断了,搜索成功不算它答了", true)
	note(lyric, http.StatusOK, nil)
	want("取词重试成功", false)
	// 每条出网请求都走 doHTTPTracked,记录挂在它身上。
	setupRescoreTest(t, []string{"deezer"}, nil)
	status := http.StatusBadGateway
	hc := &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: status, Header: http.Header{}, Body: http.NoBody, Request: r}, nil
	})}
	for _, unanswered := range []bool{true, false} {
		resp, err := doHTTPTracked(hc, mustReq(t, ctx, http.MethodGet, search))
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		want("经 doHTTPTracked 发的", unanswered)
		status = http.StatusOK
	}
	if lyricSourceUnanswered(context.Background(), lyricSourceNetease) {
		t.Error("没挂记录的 ctx 不受影响")
	}
}
