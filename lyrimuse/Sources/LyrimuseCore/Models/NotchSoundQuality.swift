import Foundation
import LyrimuseCoreBase

/// 声音面板顶行的音质信息:Apple Music 的音质徽标、本地文件播放器在放的文件格式、当前输出设备的采样率。读数在 App 侧
/// (`NotchSoundQualityModel`),这里是规则。别的流媒体播放器不显示音质:它们报不出这一首实际在放哪一档。见 05 章决策 199。
public enum NotchSoundQuality {
    /// Apple Music 的音质徽标,判定照 Apple 自己的(`MPNowPlayingInfoAudioFormat.badging`)。
    public enum AudioBadge: String, Equatable, Sendable {
        case lossless
        case hiResLossless = "hi-res-lossless"
        case dolbyAtmos = "dolby-atmos"
        case dolbyAudio = "dolby-audio"

        /// 界面文案的键,各语言取 Apple Music 自己的叫法。
        public var titleKey: String {
            switch self {
            case .lossless: return "无损"
            case .hiResLossless: return "高解析度无损"
            case .dolbyAtmos: return "杜比全景声"
            case .dolbyAudio: return "杜比音效"
            }
        }
    }

    /// `activeFormat` 的档位 → 徽标:2 无损、3 高解析度无损、4 且空间化是杜比全景声、4 不空间化是杜比音效;0、1(有损)和
    /// 别的值没有徽标。只看档位:`spatialized` 在立体声无损曲上也会是真,单看它会把无损判成全景声。
    public static func badge(tier: Int?, spatialized: Bool?) -> AudioBadge? {
        switch tier {
        case 2: return .lossless
        case 3: return .hiResLossless
        case 4: return spatialized == true ? .dolbyAtmos : .dolbyAudio
        default: return nil
        }
    }

    /// nowplaying-clients helper format 模式那一行输出里的格式。
    public struct ActiveFormat: Decodable, Equatable, Sendable {
        public var tier: Int?
        public var codec: String?
        public var sampleRate: Double?
        public var bitDepth: Int?
        public var bitrate: Int?
        public var spatialized: Bool?

        public init(tier: Int? = nil, codec: String? = nil, sampleRate: Double? = nil, bitDepth: Int? = nil,
                    bitrate: Int? = nil, spatialized: Bool? = nil) {
            self.tier = tier
            self.codec = codec
            self.sampleRate = sampleRate
            self.bitDepth = bitDepth
            self.bitrate = bitrate
            self.spatialized = spatialized
        }

        public var badge: AudioBadge? { NotchSoundQuality.badge(tier: tier, spatialized: spatialized) }
    }

    /// helper format 模式的一行:当前这首的歌名和格式(没有格式时 `format` 为 nil)。
    public struct ActiveFormatReport: Decodable, Equatable, Sendable {
        public var title: String?
        public var format: ActiveFormat?
    }

    /// 解出 helper format 模式的输出;那个 App 没在系统里注册(字面量 `null`)、解不开为 nil。
    public static func decodeActiveFormat(_ data: Data) -> ActiveFormatReport? {
        try? JSONDecoder().decode(ActiveFormatReport.self, from: data)
    }

    /// helper 这一下算不算答上了:报了歌名或格式。两样都没有(`{}`,队列里没有当前这一条)说不出是哪一首、什么音质,
    /// 同没答上(nil):不动已显示的徽标,也不当成「这首是有损」清掉记下的徽标。
    public static func reportAnswers(_ report: ActiveFormatReport?) -> Bool {
        guard let report else { return false }
        let title = (report.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !title.isEmpty || report.format != nil
    }

    /// 读到的格式算不算此刻这首:helper 报的歌名和此刻的歌名有一个为空时算;都不空时不分大小写、一个含另一个才算
    /// (此刻的歌名可能是清洗过的)。读的那一下刚好换歌时,别把下一首的徽标挂到上一首上。
    public static func reportMatches(reportTitle: String?, currentTitle: String) -> Bool {
        let reported = (reportTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let current = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !reported.isEmpty, !current.isEmpty else { return true }
        return reported.contains(current) || current.contains(reported)
    }

    /// 换歌、打开面板之后第 `index` 次读完(从 0 数)隔多久再读。流媒体开播先报有损,二三十秒内才升档,所以前几次读得密,
    /// 之后按 `steadyRereadSeconds` 一直读到面板收起或再换歌。
    public static func rereadDelay(afterRead index: Int) -> TimeInterval {
        rereadDelays.indices.contains(index) ? rereadDelays[index] : steadyRereadSeconds
    }

    public static let rereadDelays: [TimeInterval] = [3, 5, 7, 10]
    public static let steadyRereadSeconds: TimeInterval = 30

    /// 面板再打开时先挂上的徽标:只记最近一首读到的徽标,读到有损(没有徽标)就不记,开播时的有损读数不会被当成这首的结论。
    public struct BadgeMemory: Equatable, Sendable {
        public private(set) var trackKey: String?
        public private(set) var badge: AudioBadge?

        public init() {}

        public mutating func record(_ badge: AudioBadge?, trackKey: String) {
            if let badge {
                self.trackKey = trackKey
                self.badge = badge
            } else if self.trackKey == trackKey {
                self.trackKey = nil
                self.badge = nil
            }
        }

        public func badge(for trackKey: String) -> AudioBadge? {
            self.trackKey == trackKey ? badge : nil
        }
    }

    // MARK: - 本地文件

    /// 显示文件格式的播放器:只放本机文件(或放本机文件时这条路给的就是那个文件)的几家;any-listen 放在线歌曲时没有文件、不显示。
    /// QQ 音乐、网易云、酷狗、Spotify 这类流媒体播放器放本机文件时也不显示。
    public static let localFilePlayers: Set<String> = [
        PlaybackPlayer.vox.bundleIdentifier, PlaybackPlayer.audirvana.bundleIdentifier,
        PlaybackPlayer.swinsian.bundleIdentifier, PlaybackPlayer.foobar2000.bundleIdentifier,
        PlaybackPlayer.cog.bundleIdentifier, PlaybackPlayer.iina.bundleIdentifier,
        PlaybackPlayer.reamp.bundleIdentifier, PlaybackPlayer.pinePlayer.bundleIdentifier,
        PlaybackPlayer.mygoMusic.bundleIdentifier, PlaybackPlayer.anyListen.bundleIdentifier,
        PlaybackPlayer.vlc.bundleIdentifier,
    ]

    /// 顶行右侧显示什么。
    public enum Source: Equatable, Sendable {
        case appleMusic
        case localFile(path: String)
        case none
    }

    /// 此刻在放的播放器(`playerBundleID`,模拟播放时不算)是 Apple Music 就读它的徽标;否则正在放的本地文件
    /// (`NowPlayingLocalFile`)是名单里的播放器放的就读文件格式;别的都不显示。
    public static func source(playerBundleID: String?, simulating: Bool, localFile: NowPlayingLocalFile?) -> Source {
        if !simulating, playerBundleID == PlaybackPlayer.appleMusic.bundleIdentifier { return .appleMusic }
        if let localFile, localFilePlayers.contains(localFile.player) { return .localFile(path: localFile.path) }
        return .none
    }

    /// 音频文件的格式:编码名、是不是无损、采样率、位深(读不到为 nil)、码率(bit/s,读不到为 nil)。
    public struct FileFormat: Equatable, Sendable {
        public var codec: String
        public var lossless: Bool
        public var sampleRate: Double
        public var bitDepth: Int?
        public var bitRate: Int?

        public init(codec: String, lossless: Bool, sampleRate: Double, bitDepth: Int? = nil, bitRate: Int? = nil) {
            self.codec = codec
            self.lossless = lossless
            self.sampleRate = sampleRate
            self.bitDepth = bitDepth
            self.bitRate = bitRate
        }
    }

    /// AudioToolbox 的格式号(`mFormatID`)→ 显示的编码名、是不是无损。线性 PCM 按扩展名报容器(WAV / AIFF)。不认识的为 nil,
    /// 不显示。
    public static func codec(formatID: UInt32, pathExtension: String) -> (name: String, lossless: Bool)? {
        switch fourCC(formatID) {
        case "flac": return ("FLAC", true)
        case "alac": return ("ALAC", true)
        case "lpcm":
            switch pathExtension.lowercased() {
            case "wav", "wave": return ("WAV", true)
            case "aif", "aiff", "aifc": return ("AIFF", true)
            default: return ("PCM", true)
            }
        case ".mp3": return ("MP3", false)
        case "aac ", "aach", "aacp", "aacl", "aace", "aacf", "aacg", "aacs": return ("AAC", false)
        case "opus": return ("Opus", false)
        default: return nil
        }
    }

    /// 文件格式那一格的文字。无损写「编码 位深/千赫」(`FLAC 24/96`),没有位深写「编码 千赫 kHz」;有损写「编码 码率 kbps」,
    /// 没有码率只写编码。采样率读不到(≤ 0)时无损也只写编码。
    public static func fileFormatText(_ format: FileFormat, decimalSeparator: String = ".") -> String {
        if format.lossless {
            guard let rate = kHz(format.sampleRate, decimalSeparator: decimalSeparator) else { return format.codec }
            if let bits = format.bitDepth, bits > 0 { return "\(format.codec) \(bits)/\(rate)" }
            return "\(format.codec) \(rate) kHz"
        }
        guard let bitRate = format.bitRate, bitRate >= 1000 else { return format.codec }
        return "\(format.codec) \(Int((Double(bitRate) / 1000).rounded())) kbps"
    }

    // MARK: - 采样率

    /// 赫兹 → 千赫的数字,最多一位小数、整数不带小数(44100 → `44.1`,48000 → `48`)。≤ 0 或不是有限数为 nil。
    public static func kHz(_ hertz: Double, decimalSeparator: String = ".") -> String? {
        guard hertz.isFinite, hertz > 0 else { return nil }
        let tenths = Int((hertz / 100).rounded())
        guard tenths > 0 else { return nil }
        let whole = tenths / 10, fraction = tenths % 10
        return fraction == 0 ? "\(whole)" : "\(whole)\(decimalSeparator)\(fraction)"
    }

    /// 设备名旁边那一小段:`48 kHz`。读不到为 nil,不显示。
    public static func deviceRateText(_ hertz: Double?, decimalSeparator: String = ".") -> String? {
        guard let hertz, let rate = kHz(hertz, decimalSeparator: decimalSeparator) else { return nil }
        return "\(rate) kHz"
    }

    static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}
