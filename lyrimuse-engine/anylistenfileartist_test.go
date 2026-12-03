package main

import (
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

// anyListenArtistFixtureMP3 拼对拍样例那个 MP3:ID3v2.3,TIT2 是 Song,TPE1 是 enc 加 artist,后面跟几帧静音(AudioToolbox 要认得出是 MP3)。
// selftest 的 AnyListenTests 拼法相同。
func anyListenArtistFixtureMP3(enc byte, artist []byte) []byte {
	tag := id3Tag(3, id3Frame(3, "TIT2", []byte{0, 'S', 'o', 'n', 'g'}), id3Frame(3, "TPE1", append([]byte{enc}, artist...)))
	for range 20 {
		tag = append(tag, append([]byte{0xFF, 0xFB, 0x90, 0x00}, make([]byte, 413)...)...)
	}
	return tag
}

// 补歌手跟 App 逐字相同:同一份样例(testdata/anylisten/file-artist.json),selftest 那边按 AudioToolbox 读出来再补。
func TestAnyListenTagArtistMatchesAppFixtures(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("testdata", "anylisten", "file-artist.json"))
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Cases []struct {
			Name      string `json:"name"`
			Encoding  byte   `json:"encoding"`
			ArtistHex string `json:"artistHex"`
			Want      string `json:"want"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil || len(doc.Cases) == 0 {
		t.Fatalf("样例读不出: %v", err)
	}
	for _, c := range doc.Cases {
		b, err := hex.DecodeString(c.ArtistHex)
		if err != nil {
			t.Fatalf("%s: %v", c.Name, err)
		}
		path := writeTemp(t, "fixture.mp3", anyListenArtistFixtureMP3(c.Encoding, b))
		if got := anyListenTagArtist(readLocalFileTags(path)); got != c.Want {
			t.Errorf("%s: 补出 %q,App 那边是 %q", c.Name, got, c.Want)
		}
	}
}

func TestRepairLatin1CJK(t *testing.T) {
	for in, want := range map[string]string{
		"ÖÜ½ÜÂ×":      "周杰伦",
		"Mötley Crüe": "Mötley Crüe",
		"Adele":       "Adele",
		"周杰伦":         "周杰伦",
		"":            "",
	} {
		if got := repairLatin1CJK(in); got != want {
			t.Errorf("repairLatin1CJK(%q) = %q, want %q", in, got, want)
		}
	}
	if got := collapseRepeatedTagArtist("ÖÜ½ÜÂ× ; 周杰伦"); got != "周杰伦" {
		t.Errorf("乱码;中文 该收成一份: %q", got)
	}
	if got := collapseRepeatedTagArtist("甲;乙"); got != "甲;乙" {
		t.Errorf("两份不一样不收: %q", got)
	}
}
