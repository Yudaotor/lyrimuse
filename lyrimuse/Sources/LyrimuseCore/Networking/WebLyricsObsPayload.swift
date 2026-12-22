import Foundation
import ImageIO
import LyrimuseCoreBase

/// 网页歌词 OBS 那条推给网页的 JSON(19 章)。四种消息:`style`(悬浮歌词的字体、颜色与排版)、`track`(整首歌词,
/// 换歌或歌词变了才发)、`pos`(播放位置,锚点变了才发,外加定时心跳)、`song`(歌名卡的歌名、歌手、专辑、封面)。
/// 网页自己按 `pos` 往前推算。
public enum WebLyricsObsPayload {
    /// 歌名卡(左上角的歌名、歌手、专辑和封面)什么时候显示。「换歌时」显示一会儿就收起,这首没有歌词时一直显示。
    public enum SongCard: String, CaseIterable, Sendable, Identifiable {
        case off, always, songChange
        public var id: String { rawValue }
    }

    /// 歌名卡封面的最长边(像素)。OBS 画布 1920 宽时卡片封面约 120px,留一倍余量。
    public static let coverMaxPixels = 256

    /// 悬浮歌词那几项排版设置。字号、宽度、行距都是悬浮歌词自己的点数,网页按 `源宽度 / 1200` 换算。
    public struct Style: Equatable, Sendable {
        public var fontFamily: String
        public var fontSize: Double
        /// 主行、读音、译文、下一句四行的 CSS 字重(各行按 `OverlayFontWeight` 的档位差推出来)。
        public var weights: [Int]
        public var sung: String
        public var unsung: String
        /// 自定义译文色(含不透明度)。nil 时跟随正文,彩虹也跟着走。
        public var translationColor: String?
        public var stroke: String?
        /// 描边粗细档,同悬浮歌词(`OverlayTextStrokeWidth`);只在 `stroke` 非 nil 时发出去。
        public var strokeWidth: OverlayTextStrokeWidth
        public var card: String?
        public var showRomanization: Bool
        public var showTranslation: Bool
        public var showNextLine: Bool
        public var karaoke: Bool
        public var alignment: OverlayDuetAlignmentOverride
        public var overflow: OverlayLineOverflow
        public var spacing: OverlayRowSpacing.Values
        /// 读音 / 译文 / 下一句的字号占主句的比例,同悬浮歌词(`OverlayRowFontScale`)。
        public var scale: OverlayRowFontScale.Values
        public var width: Double
        public var hideWhenPaused: Bool
        public var lineChangeAnimation: Bool
        /// 对唱留白(点):左右声部近侧的舞台缩进、合唱两侧的留白,同 `OverlayCardGeometry.cardInsets` 的两个入参。
        public var duetStageInset: Double
        public var duetCenterInset: Double
        public var songCard: SongCard
        /// 悬浮歌词选了彩虹(`RainbowLyrics`):网页里字的颜色换成沿行流动的渐变,`sung` / `unsung` 只给透明度。
        public var rainbow: Bool
        /// 逐词读音标在字的上方还是下方(「注音位置」);上方时发 `rubyUp`,下方不发。
        public var readingPosition: PerWordReadingPosition

        public init(fontFamily: String, fontSize: Double, weights: [Int], sung: String, unsung: String,
                    translationColor: String? = nil, stroke: String?, strokeWidth: OverlayTextStrokeWidth = .default, card: String?,
                    showRomanization: Bool, showTranslation: Bool, showNextLine: Bool,
                    karaoke: Bool, alignment: OverlayDuetAlignmentOverride, overflow: OverlayLineOverflow,
                    spacing: OverlayRowSpacing.Values, scale: OverlayRowFontScale.Values = .standard, width: Double, hideWhenPaused: Bool, lineChangeAnimation: Bool,
                    duetStageInset: Double, duetCenterInset: Double, readingPosition: PerWordReadingPosition = .standard,
                    songCard: SongCard = .off, rainbow: Bool = false) {
            self.fontFamily = fontFamily
            self.fontSize = fontSize
            self.weights = weights
            self.sung = sung
            self.unsung = unsung
            self.translationColor = translationColor
            self.stroke = stroke
            self.strokeWidth = strokeWidth
            self.card = card
            self.showRomanization = showRomanization
            self.showTranslation = showTranslation
            self.showNextLine = showNextLine
            self.karaoke = karaoke
            self.alignment = alignment
            self.overflow = overflow
            self.spacing = spacing
            self.scale = scale
            self.width = width
            self.hideWhenPaused = hideWhenPaused
            self.lineChangeAnimation = lineChangeAnimation
            self.duetStageInset = duetStageInset
            self.duetCenterInset = duetCenterInset
            self.songCard = songCard
            self.rainbow = rainbow
            self.readingPosition = readingPosition
        }
    }

    public enum State: String, Sendable {
        case playing, paused, idle, hold
    }

    public static func style(_ s: Style) -> String {
        var o: [String: Any] = [
            "type": "style", "font": s.fontFamily, "size": s.fontSize, "weights": s.weights,
            "sung": s.sung, "unsung": s.unsung, "roma": s.showRomanization, "tr": s.showTranslation,
            "next": s.showNextLine, "karaoke": s.karaoke, "align": s.alignment.rawValue, "overflow": s.overflow.rawValue,
            "spacing": [s.spacing.romanization, s.spacing.translation, s.spacing.nextLine],
            "scale": [s.scale.romanization, s.scale.translation, s.scale.nextLine],
            "width": s.width, "hidePaused": s.hideWhenPaused, "anim": s.lineChangeAnimation,
            "duet": [s.duetStageInset, s.duetCenterInset], "songCard": s.songCard.rawValue,
        ]
        if let color = s.translationColor { o["trColor"] = color }
        if let stroke = s.stroke {
            o["stroke"] = stroke
            o["strokeWidth"] = Double(s.strokeWidth.points)
        }
        if let card = s.card { o["card"] = card }
        if s.readingPosition == .above { o["rubyUp"] = true }
        if s.rainbow {
            // 一圈的色标(首尾同色)、流过一圈的秒数、未唱的透明度;网页照触控栏那套从左往右流。
            o["rainbow"] = [
                "stops": RainbowLyrics.cycleStops.map { cssColor(red: $0.r, green: $0.g, blue: $0.b, alpha: 1) },
                "seconds": RainbowLyrics.cycleSeconds,
                "unsung": RainbowLyrics.unsungOpacity,
            ] as [String: Any]
        }
        return json(o)
    }

    /// 每行:`t` 起点、`text` 整行文字、`w` 逐字 `[起点, 时长, 字]`(没有逐字时间时省略)、`roma` / `tr`、
    /// `s` 对唱声部(没有时省略)、`g` 日文逐词读音 `[这一组几个字, 读音]`(按顺序覆盖 `w`,没有时省略)。`gaps` 是够格的间奏 `[起点, 终点]`,网页在里面跟悬浮歌词一样画「•••」和接下来那句。
    /// 时间都在歌词时间轴上(未叠偏移)。
    public static func track(id: String, lines: [LyricsWindowLine], gaps: [LyricsGapMarker]) -> String {
        let encodedLines: [[String: Any]] = lines.map { entry in
            let line = entry.line
            let text = line.plainText ?? line.mainText ?? line.words?.map(\.text).joined() ?? ""
            var o: [String: Any] = ["t": entry.timeMs, "text": text]
            if let words = line.words, !words.isEmpty {
                o["w"] = words.map { [$0.startMs, $0.durationMs, $0.text] as [Any] }
            }
            if let roma = line.romanization, !roma.isEmpty { o["roma"] = roma }
            if let tr = line.translation, !tr.isEmpty { o["tr"] = tr }
            if let side = line.side { o["s"] = side.rawValue }
            if let groups = line.wordGroups, !groups.isEmpty, line.words?.isEmpty == false {
                o["g"] = groups.map { [$0.words.count, $0.romanization ?? ""] as [Any] }
            }
            return o
        }
        return json(["type": "track", "id": id, "lines": encodedLines,
                     "gaps": gaps.map { [$0.startMs, $0.endMs] }])
    }

    /// 歌名卡:`id` 跟 `track` 的同一种拼法(网页拿它判断这首有没有歌词),`cover` 是 JPEG 的 data URL,没有封面时省略。
    public static func song(id: String, title: String, artist: String, album: String, cover: String?) -> String {
        var o: [String: Any] = ["type": "song", "id": id, "title": title, "artist": artist, "album": album]
        if let cover { o["cover"] = cover }
        return json(o)
    }

    /// 封面缩到最长边 `maxPixels` 以内、转成 JPEG 的 data URL。读不出来返回 nil。
    public static func coverDataURL(_ data: Data, maxPixels: Int = coverMaxPixels) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return "data:image/jpeg;base64," + (out as Data).base64EncodedString()
    }

    public static func position(timelineMs: Int, rate: Double, state: State) -> String {
        json(["type": "pos", "pos": timelineMs, "rate": rate, "state": state.rawValue])
    }

    /// OBS 用的时间轴:扣掉「全部播放器」那档偏移。那一档是蓝牙耳机这类设备侧的固定延迟,OBS 录的是进耳机之前的
    /// 声音,扣了才对得上;这个播放器单独配过偏移时,那一档是播放器自己的偏差,照常算。单曲、电台两层不动。
    public static func obsTimelineMs(timelineMs: Int, bundleID: String?, playerOffsets: [String: Int], globalOffsetMs: Int) -> Int {
        if let bundleID, !bundleID.isEmpty, playerOffsets[bundleID] != nil { return timelineMs }
        return timelineMs - globalOffsetMs
    }

    /// CSS 颜色(sRGB 0...1 分量)。
    public static func cssColor(red: Double, green: Double, blue: Double, alpha: Double) -> String {
        func c(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        let a = (min(1, max(0, alpha)) * 1000).rounded() / 1000
        return "rgba(\(c(red)),\(c(green)),\(c(blue)),\(a))"
    }

    /// 悬浮歌词卡片的对唱留白(点):`(舞台缩进, 合唱两侧)`,可用宽度 = 宽度 − 两侧 20pt 内边距,同 `OverlayPlayback`。
    public static func duetInsets(overlayWidth: Double, fontSize: Double) -> (stage: Double, center: Double) {
        let available = CGFloat(overlayWidth) - 40
        let stage = OverlayCardGeometry.duetStageInset(availableWidth: available, fontSize: CGFloat(fontSize))
        let center = LyricDuetLayout.insets(for: .leading, availableWidth: available, fontSize: CGFloat(fontSize)).trailing
        return (Double(stage), Double(center))
    }

    /// 悬浮歌词四行的 CSS 字重:主行是选的那一档,读音、译文、下一句按固定档位差推出来。
    public static func cssWeights(_ weight: OverlayFontWeight) -> [Int] {
        [weight, weight.lighter(by: OverlayFontWeight.romanizationSteps),
         weight.lighter(by: OverlayFontWeight.translationSteps),
         weight.lighter(by: OverlayFontWeight.nextLinePreviewSteps)].map(cssWeight)
    }

    /// 悬浮歌词字重档位 → CSS `font-weight`。
    public static func cssWeight(_ weight: OverlayFontWeight) -> Int {
        switch weight {
        case .light: return 300
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy: return 800
        }
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = SafeSerialization.jsonData(object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
