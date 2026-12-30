# -*- coding: utf-8 -*-
"""生成菜单栏胶囊里音浪用的两份字体(`fonts/LyrimuseWave.ttf`、`fonts/LyrimuseWaveSoft.ttf`)。

    uv run --with fonttools LiveActivity/make-wave-fonts.py

实时活动里不能跑动画,只有计时文字由系统自己往前走。这两份字体把计时文字的「秒的个位 + 小数点 + 十分位」经连字换成
一帧音浪,别的字符都不占地方,于是同一段计时文字每秒换 10 帧、10 秒一循环。画法见 `LiveActivityPillSlots.swift`。
条宽和缝宽跟 Core `LiveActivityPillMetrics.waveBarWidth` / `waveGap` 是同一组比例,两处一起改。同样的输入生成的文件逐字节一样。
"""
import math
import os

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fonts")
DIGITS = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
# 字号 1000 为单位;16pt 时条宽 1.875、缝 1.25。
BARS, BAR, GAP, HEIGHT = 6, 117, 78, 1000
WIDTH = BARS * BAR + (BARS - 1) * GAP
LOOP = 10


def height(bar, second, loudness):
    """一根条在一个循环里第几秒有多高(0..1),首尾相接。"""
    w = 2 * math.pi / LOOP
    base = [7, 9, 6, 8, 10, 7][bar]
    v = (0.5 * math.sin(w * base * second + bar * 1.9)
         + 0.32 * math.sin(w * (base * 2 - 1) * second + bar * 4.1)
         + 0.18 * math.sin(w * (base * 3 + 2) * second + bar * 2.3))
    shape = [0.62, 0.86, 1, 0.94, 0.8, 0.58][bar]
    return max(0.12, min(1, shape * loudness * (0.55 + 0.5 * v)))


def draw(pen, heights):
    for i, h in enumerate(heights):
        x, half, r = i * (BAR + GAP) + BAR / 2, max(h * HEIGHT, BAR) / 2, BAR / 2
        points = []
        for start, cy in ((180, HEIGHT / 2 + half - r), (0, HEIGHT / 2 - half + r)):
            for k in range(5):
                a = math.radians(start - 45 * k)
                points.append((round(x + r * math.cos(a)), round(cy + r * math.sin(a))))
        pen.moveTo(points[0])
        for p in points[1:]:
            pen.lineTo(p)
        pen.closePath()


def build(name, loudness):
    frames = {f"f{k}": [height(b, k / 10, loudness) for b in range(BARS)] for k in range(LOOP * 10)}
    order = [".notdef", "space", "colon", "period", "comma", "uni200E", "minus"] + DIGITS + list(frames)
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(order)
    cmap = {0x20: "space", 0xA0: "space", 0x202F: "space", 0x3A: "colon", 0x2E: "period", 0x2C: "comma",
            0x200E: "uni200E", 0x2D: "minus", 0x2212: "minus"}
    cmap.update({0x30 + i: DIGITS[i] for i in range(10)})
    fb.setupCharacterMap(cmap)
    glyphs = {}
    for g in order:
        pen = TTGlyphPen(None)
        if g in frames:
            draw(pen, frames[g])
        glyphs[g] = pen.glyph()
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics({g: (WIDTH, glyphs[g].xMin) if g in frames else (0, 0) for g in order})
    fb.setupHorizontalHeader(ascent=1000, descent=0)
    fb.setupNameTable({"familyName": name, "styleName": "Regular", "uniqueFontIdentifier": f"{name}-1", "fullName": name,
                       "psName": f"{name}-Regular", "version": "Version 1.0"})
    fb.setupOS2(sTypoAscender=1000, sTypoDescender=0, sTypoLineGap=0, usWinAscent=1000, usWinDescent=0)
    fb.setupPost()
    rules = "\n".join(f"sub {DIGITS[k // 10]} {point} {DIGITS[k % 10]} by f{k};"
                      for k in range(LOOP * 10) for point in ("period", "comma"))
    addOpenTypeFeaturesFromString(fb.font, "languagesystem DFLT dflt; languagesystem latn dflt;\n"
                                  + "\n".join(f"feature {tag} {{\n{rules}\n}} {tag};" for tag in ("liga", "rlig")))
    # 不写生成时刻,重跑才逐字节一样。
    fb.font["head"].created = fb.font["head"].modified = 0
    fb.font.recalcTimestamp = False
    fb.save(os.path.join(OUT, f"{name}.ttf"))


if __name__ == "__main__":
    build("LyrimuseWave", 1.0)
    build("LyrimuseWaveSoft", 0.5)
