package main

import (
	"encoding/binary"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

// spotubeTestFile 按 DataStore 的编码写一份只有这几项的表。
func spotubeTestFile(items ...[2]string) []byte {
	field := func(num int, b []byte) []byte {
		out := binary.AppendUvarint(nil, uint64(num<<3|2))
		out = binary.AppendUvarint(out, uint64(len(b)))
		return append(out, b...)
	}
	var raw []byte
	for _, it := range items {
		entry := append(field(1, []byte(it[0])), field(2, field(5, []byte(it[1])))...)
		raw = append(raw, field(1, entry)...)
	}
	return raw
}

const spotubeTestQueue = `{"entries":[
{"type":"local","name":"One","artists":["A","B"],"duration":60000,"album":"LP","url":"/Music/one.flac"},
{"type":"streaming","track":{"id":"x","title":"Two","durationMs":181500,"trackNumber":null,"artists":[{"id":"1","name":"C"},{"id":"2","name":"D"}],"album":{"type":"detailed","id":"al","title":"EP"},"isrcCode":null},"url":"","addedBy":""},
{"type":"streaming","track":{"id":"y","title":"","durationMs":0,"artists":[],"album":null},"url":""},
{"type":"local","name":"Three","artists":["A"],"duration":45000,"album":null,"url":"/Music/three.mp3"},
{"type":"local","name":"One","artists":["A, B"],"duration":60000,"album":null,"url":"/Music/one-copy.flac"}
],"currentIndex":0}`

func TestSpotubeUpcoming(t *testing.T) {
	q, ok := spotubeParseQueue(spotubeTestFile([2]string{"other", "{}"}, [2]string{spotubeQueueKey, spotubeTestQueue}))
	if !ok || len(q.Entries) != 5 {
		t.Fatalf("解析队列: ok=%v, %d 条", ok, len(q.Entries))
	}
	two := upcomingTrack{artist: "C, D", title: "Two", album: "EP", duration: 181.5}
	three := upcomingTrack{artist: "A", title: "Three", duration: 45, path: "/Music/three.mp3"}
	last := upcomingTrack{artist: "A, B", title: "One", duration: 60, path: "/Music/one-copy.flac"}
	at := func(i int) *int { return &i }
	for _, c := range []struct {
		name          string
		saved         *int
		artist, title string
		n             int
		want          []upcomingTrack
		ok            bool
	}{
		{"按记的序号认,跳过没歌名的", at(0), "A, B", "One", 5, []upcomingTrack{two, three, last}, true},
		{"只要两首", at(0), "A, B", "One", 2, []upcomingTrack{two, three}, true},
		{"同名两条时按序号认后一条,放到底", at(4), "a, b", "one", 5, nil, true},
		{"序号还停在上一首,按名字找", at(0), "C, D", "Two", 5, []upcomingTrack{three, last}, true},
		{"序号对不上、同名两条", at(1), "A, B", "One", 5, nil, false},
		{"没记序号", nil, "A", "Three", 5, []upcomingTrack{last}, true},
		{"序号越界", at(9), "A", "Three", 5, []upcomingTrack{last}, true},
		{"不在队列里", at(0), "Z", "Other", 5, nil, false},
		{"没歌名的不算同一首", at(2), "", "", 5, nil, false},
	} {
		q.CurrentIndex = c.saved
		got, ok := spotubeUpcomingFrom(q, c.artist, c.title, c.n)
		if ok != c.ok || !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %+v ok=%v, want %+v ok=%v", c.name, got, ok, c.want, c.ok)
		}
	}
}

func TestSpotubeQueueFile(t *testing.T) {
	spotubeDataDirOverride = t.TempDir()
	t.Cleanup(func() { spotubeDataDirOverride = "" })
	if _, ok := upcomingFromQueue("A, B", "One", "", spotubeBundleID, 60, 5); ok {
		t.Error("没有队列文件时应当退回")
	}
	if s := upcomingQueueStamp(spotubeBundleID); s != "" {
		t.Errorf("没有队列文件时标记应为空,得到 %q", s)
	}
	path := filepath.Join(spotubeDataDirOverride, "spotube_audio_player_queue.preferences_pb")
	write := func(raw []byte) {
		if err := os.WriteFile(path, raw, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write(spotubeTestFile([2]string{spotubeQueueKey, spotubeTestQueue}))
	if got, ok := upcomingFromQueue("A, B", "One", "", spotubeBundleID, 60, 5); !ok || len(got) != 3 {
		t.Errorf("读队列文件: %+v ok=%v", got, ok)
	}
	before := upcomingQueueStamp(spotubeBundleID)
	write(nil)
	if after := upcomingQueueStamp(spotubeBundleID); before == "" || after == before {
		t.Errorf("改写后标记没变: %q → %q", before, after)
	}
	if _, ok := upcomingFromQueue("A, B", "One", "", spotubeBundleID, 60, 5); ok {
		t.Error("队列清空时应当退回")
	}
	if q, ok := spotubeParseQueue(nil); !ok || len(q.Entries) != 0 {
		t.Errorf("队列清空是空队列、不算文件形状不对: %+v ok=%v", q, ok)
	}
	for _, raw := range [][]byte{
		{0xff},
		spotubeTestFile([2]string{spotubeQueueKey, "not json"}),
		append([]byte{0x0a}, hugeUvarint()...),
	} {
		if _, ok := spotubeParseQueue(raw); ok {
			t.Errorf("坏文件 %x 应当认不出", raw)
		}
	}
}

func TestSpotubeTopicArtist(t *testing.T) {
	for in, want := range map[string]string{
		"Keane - Topic": "Keane", "Keane": "Keane", "Hot Topic": "Hot Topic", " - Topic": " - Topic",
	} {
		if got := spotubeArtistWithoutTopic(in); got != want {
			t.Errorf("spotubeArtistWithoutTopic(%q) = %q, want %q", in, got, want)
		}
	}
	q, ok := spotubeParseQueue(spotubeTestFile([2]string{spotubeQueueKey, `{"entries":[
		{"type":"streaming","track":{"title":"Somewhere Only We Know","durationMs":237000,"artists":[{"name":"Keane - Topic"}]}},
		{"type":"streaming","track":{"title":"Yellow","durationMs":267000,"artists":[{"name":"Coldplay - Topic"}]}}],"currentIndex":0}`}))
	if !ok {
		t.Fatal("队列没认出来")
	}
	got, ok := spotubeUpcomingFrom(q, "Keane", "Somewhere Only We Know", 3)
	if !ok || len(got) != 1 || got[0].artist != "Coldplay" || got[0].title != "Yellow" {
		t.Errorf("App 报来的歌手不带后缀时要对得上当前这首,下一首的歌手也不带: %+v ok=%v", got, ok)
	}
}
