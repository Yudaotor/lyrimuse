package main

import "strings"

// 简体歌名、歌手名的繁体写法(猜的)。只给「按原样收录、字形对不上就搜不到」的源多问一种写法用(lrclib.go 的
// lrclibTraditionalForm),不进展示、不进缓存 key、不参与候选比对:一个简体字对着几个繁体字时会猜错,猜错只是那一问落空。
// 单字按 s2tCharMap(OpenCC 的第一候选),再换成港台歌名里常见的字形;词表和保留表只收单字表会转错、歌名歌手名里常见的。
// 见 09 章决策 522。

// traditionalCommonGlyphs:OpenCC 标准字形 → 港台曲库常用的字形。「着」不在 s2tCharMap 里,原字直接换。
var traditionalCommonGlyphs = map[rune]rune{
	'爲': '為', '裏': '裡', '衆': '眾', '啓': '啟', '羣': '群', '峯': '峰', '僞': '偽', '麪': '麵', '臺': '台', '悽': '淒', '着': '著',
}

// traditionalWording 是一栏(歌名或歌手名)自己的例外。
type traditionalWording struct {
	// phrases:单字表会转错的词(2～3 个字),整段换。
	phrases map[string]string
	// keep:繁体也这么写的字,单字表会转成另一个字。
	keep string
	// chars:单字表的第一候选不合这一栏的字。
	chars map[rune]rune
}

var (
	traditionalTitleWording = traditionalWording{
		phrases: map[string]string{
			"头发": "頭髮", "长发": "長髮", "短发": "短髮", "白发": "白髮", "黑发": "黑髮", "理发": "理髮",
			"皇后": "皇后", "王后": "王后", "太后": "太后", "干杯": "乾杯", "钟情": "鍾情", "钟爱": "鍾愛",
			"七里香": "七里香", "西西里": "西西里", "公里": "公里", "千里": "千里", "万里": "萬里", "百里": "百里",
			"故里": "故里", "阿里": "阿里", "里程": "里程",
		},
		chars: map[rune]rune{'钟': '鐘'},
	}
	// 姓余、范、于、郁、岳、涂、朴、游的不写成餘、範、於、鬱、嶽、塗、樸、遊;采、里、后是人名用字。
	traditionalArtistWording = traditionalWording{
		phrases: map[string]string{"周杰伦": "周杰倫"},
		keep:    "余范于郁岳涂朴游采里后",
		chars:   map[rune]rune{'钟': '鍾'},
	}
)

// guessTraditionalTitle / guessTraditionalArtist:跟原来一样时返回空串。纯函数。
func guessTraditionalTitle(s string) string  { return traditionalTitleWording.guess(s) }
func guessTraditionalArtist(s string) string { return traditionalArtistWording.guess(s) }

func (w traditionalWording) guess(s string) string {
	s = composeNFC(s)
	rs := []rune(s)
	var b strings.Builder
next:
	for i := 0; i < len(rs); i++ {
		for n := min(3, len(rs)-i); n >= 2; n-- {
			if v, ok := w.phrases[string(rs[i:i+n])]; ok {
				b.WriteString(v)
				i += n - 1
				continue next
			}
		}
		b.WriteString(w.guessRune(rs[i]))
	}
	if out := b.String(); out != s {
		return out
	}
	return ""
}

func (w traditionalWording) guessRune(r rune) string {
	if strings.ContainsRune(w.keep, r) {
		return string(r)
	}
	if v, ok := w.chars[r]; ok {
		return string(v)
	}
	t := string(r)
	if v, ok := s2tCharMap[t]; ok {
		t = v
	}
	return strings.Map(func(c rune) rune {
		if v, ok := traditionalCommonGlyphs[c]; ok {
			return v
		}
		return c
	}, t)
}
