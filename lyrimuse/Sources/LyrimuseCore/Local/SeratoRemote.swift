import CryptoKit
import Foundation
import Network
import dnssd
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Serato DJ 的遥控协议(Serato Remote,原本给 iPad 遥控 App 用):Lyrimuse 在本机发布 `_SeratoIOSRemote._tcp`、只听回环,
/// Serato 自己连上来,认证、配对后按台推送歌名、歌手、文件路径、播放头(位置、倍率)和推子。有它时按台知道在不在放、实际位置,
/// 暂停、拖波形、按 cue、重新载入都跟得上;连不上、断开超过 `holdSecs` 就退回读历史库那一套(`SeratoPlayerInfo`)。
///
/// - 帧是 OSC 包后面跟 16 字节哨兵(`sentinel`);`/Status/` 推送装在 OSC bundle 里,一个 bundle 一条。
/// - 握手:Serato 发 `/StreamMgmt/Authorize/Request ,bii`(随机数, 1, 1),回 `,ssb`(名字, 实例 UUID, MD5(随机数‖`authKey`));
///   它再发 `Pair`,回 `Pair(名字, UUID, 1)` 并订阅 `subscriptions`,之后先推一遍全量再按事件推。另一条连接只有 `/Ping`,原样回。
/// - 播放头 `,ifff`(台, 位置, 倍率, BPM):放着时约每 16.7 毫秒一条,暂停推一条倍率 0 后停推;放过曲尾倍率 1 还会走约 5 秒。
/// - Serato DJ Lite 和 Pro 同时开着时各自连上来、各推各的台面(Pair 报文一模一样,分不出谁是谁):按连接分开记,
///   屏上用哪一份由 `active` 定。
/// - 只读状态,不发任何控制。
///
/// 协议照 chrisle/serato-connect(MIT)的 `docs/protocol.md`、`src/remote/`。见 02 章决策 302。
public final class SeratoRemote: @unchecked Sendable {
    // MARK: 协议常量

    /// 帧尾的哨兵。
    public static let sentinel = Data([0x4c, 0xaa, 0xc2, 0xae, 0x35, 0xb1, 0xc4, 0x76,
                                       0xdb, 0x5a, 0x64, 0x44, 0x03, 0xbd, 0x41, 0x70])
    /// Serato Remote 认证常量,见 02 章决策 302。
    static let authKey = Data([0xd2, 0x5d, 0xb2, 0x61, 0xa4, 0x41, 0x1b, 0xc1, 0xf3, 0x78, 0x8f, 0x57, 0x72, 0x3b, 0x89, 0x77,
                               0xc5, 0x41, 0xa4, 0xb6, 0x19, 0xb9, 0x4a, 0x9a, 0x8b, 0x45, 0xc4, 0x6f, 0x85, 0x11, 0xc2, 0xf8])
    public static let serviceType = "_SeratoIOSRemote._tcp"
    /// 配对后订阅的主题(`/Register/Status/<主题>`)。
    public static let subscriptions = ["Deck/Playhead", "Deck/Song/Title", "Deck/Song/Artist", "Deck/Song/Filepath",
                                       "Deck/Song/Valid", "Video/Deck/Mixer/Upfader", "Video/Mixer/Crossfader"]
    /// 配对时报给 Serato 的名字(它的运行日志记一行 `[Remote] RemoteManagement Pair: <名字>`)。
    public static let peerName = "Lyrimuse"

    /// 断开之后最多这么久仍按最后推来的台面算(位置按倍率外推),过了退回读历史库。
    public static let holdSecs: TimeInterval = 5
    /// 位置最多外推这么久:放着时每 16.7 毫秒推一条,断开后按 `holdSecs` 撑住。
    public static let maxExtrapolationSecs: TimeInterval = holdSecs
    /// 在屏上的那一台位置比按上一条外推的差过这么多算跳了(拖波形、按 cue、重新载入),马上补查一次。
    public static let jumpSecs: Double = 0.25
    /// 两台都在放时,响度(推子 × 交叉推子)高过另一台这么多才算它在台上,差不到这么多认后开播的那台。
    public static let loudnessMargin: Double = 0.1
    /// 两次通知之间至少隔这么久,中间的变化并成一次(拖波形时每 16.7 毫秒跳一次)。
    public static let minNotifyInterval: TimeInterval = 0.1
    /// 发布了这么久 Serato 还没连上来就重新发布一次。
    public static let republishSecs: TimeInterval = 30
    /// Serato 没在跑(按 `NSRunningApplication`)连续这么久、又没有连接时才撤掉发布:那个接口在后台线程上偶尔返回空。
    public static let stopAfterSecs: TimeInterval = 10
    /// 一条连接攒了这么多字节还没等到哨兵就当流坏了,断开。
    public static let maxBufferBytes = 1 << 20

    // MARK: OSC

    public enum Arg: Equatable, Sendable {
        case int(Int32)
        case float(Float)
        case string(String)
        case blob(Data)

        var number: Double? {
            switch self {
            case .int(let v): return Double(v)
            case .float(let v): return Double(v)
            default: return nil
            }
        }
    }

    public struct Message: Equatable, Sendable {
        public var address: String
        public var args: [Arg]
        public init(_ address: String, _ args: [Arg] = []) {
            self.address = address
            self.args = args
        }
    }

    private static func padded(_ data: Data) -> Data {
        var out = data
        out.append(contentsOf: [UInt8](repeating: 0, count: (4 - data.count % 4) % 4))
        return out
    }

    private static func oscString(_ s: String) -> Data {
        var d = Data(s.utf8)
        d.append(0)
        return padded(d)
    }

    private static func bigEndian(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    /// 一条消息编成 OSC 包(不带哨兵)。纯函数,selftest 覆盖。
    public static func encode(_ message: Message) -> Data {
        var tags = ","
        var body = Data()
        for arg in message.args {
            switch arg {
            case .int(let v): tags += "i"; body += bigEndian(UInt32(bitPattern: v))
            case .float(let v): tags += "f"; body += bigEndian(v.bitPattern)
            case .string(let v): tags += "s"; body += oscString(v)
            case .blob(let v): tags += "b"; body += bigEndian(UInt32(v.count)) + padded(v)
            }
        }
        return oscString(message.address) + oscString(tags) + body
    }

    /// 一条消息编成一帧(OSC 包加哨兵)。
    public static func frame(_ message: Message) -> Data { encode(message) + sentinel }

    /// 解一个 OSC 包;bundle 展开成里面的各条(可嵌套)。格式不对为 nil;没有类型串的消息算没有参数。纯函数,selftest 覆盖。
    public static func decodePacket(_ data: Data) -> [Message]? {
        let bytes = [UInt8](data)
        return decodePacket(bytes[...], depth: 0)
    }

    private static func decodePacket(_ bytes: ArraySlice<UInt8>, depth: Int) -> [Message]? {
        let start = bytes.startIndex
        let bundleTag: [UInt8] = Array("#bundle".utf8) + [0]
        if bytes.count >= 16, Array(bytes[start..<start + 8]) == bundleTag {
            guard depth < 4 else { return nil }
            var i = start + 16
            var out: [Message] = []
            while i < bytes.endIndex {
                guard let size = readUInt32(bytes, at: i).map(Int.init), size >= 0, i + 4 + size <= bytes.endIndex,
                      let inner = decodePacket(bytes[(i + 4)..<(i + 4 + size)], depth: depth + 1) else { return nil }
                out += inner
                i += 4 + size
            }
            return out
        }
        guard let (address, afterAddress) = readString(bytes, at: start), address.hasPrefix("/") else { return nil }
        guard afterAddress < bytes.endIndex, bytes[afterAddress] == UInt8(ascii: ",") else { return [Message(address)] }
        guard let (tags, afterTags) = readString(bytes, at: afterAddress) else { return nil }
        var i = afterTags
        var args: [Arg] = []
        for tag in tags.dropFirst() {
            switch tag {
            case "i":
                guard let v = readUInt32(bytes, at: i) else { return nil }
                args.append(.int(Int32(bitPattern: v)))
                i += 4
            case "f":
                guard let v = readUInt32(bytes, at: i) else { return nil }
                args.append(.float(Float(bitPattern: v)))
                i += 4
            case "s", "S":
                guard let (s, next) = readString(bytes, at: i) else { return nil }
                args.append(.string(s))
                i = next
            case "b":
                guard let n = readUInt32(bytes, at: i).map(Int.init), i + 4 + n <= bytes.endIndex else { return nil }
                args.append(.blob(Data(bytes[(i + 4)..<(i + 4 + n)])))
                i += 4 + (n + 3) / 4 * 4
            case "h", "d", "t":
                guard i + 8 <= bytes.endIndex else { return nil }
                i += 8
            case "T", "F", "N", "I":
                break
            default:
                return nil
            }
        }
        return [Message(address, args)]
    }

    private static func readUInt32(_ bytes: ArraySlice<UInt8>, at i: Int) -> UInt32? {
        guard i >= bytes.startIndex, i + 4 <= bytes.endIndex else { return nil }
        return bytes[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// 以 NUL 结尾、补齐到 4 字节的字符串;交回字符串和下一项的起点。
    private static func readString(_ bytes: ArraySlice<UInt8>, at i: Int) -> (String, Int)? {
        guard i < bytes.endIndex, let end = bytes[i...].firstIndex(of: 0) else { return nil }
        let s = String(decoding: bytes[i..<end], as: UTF8.self)
        return (s, min(bytes.endIndex, i + (end - i) / 4 * 4 + 4))
    }

    /// 按哨兵切帧。缓冲超过 `maxBufferBytes` 还没见到哨兵时 `append` 交回 nil(流坏了)。
    public struct FrameSplitter: Sendable {
        private var buffer = Data()
        public init() {}

        public mutating func append(_ data: Data) -> [Data]? {
            buffer.append(data)
            var packets: [Data] = []
            while let range = buffer.range(of: SeratoRemote.sentinel) {
                let packet = buffer[buffer.startIndex..<range.lowerBound]
                if !packet.isEmpty { packets.append(Data(packet)) }
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            }
            if buffer.count > SeratoRemote.maxBufferBytes { return nil }
            return packets
        }
    }

    /// 认证回执里的摘要:MD5(随机数‖`authKey`)。
    public static func authDigest(nonce: Data) -> Data { Data(Insecure.MD5.hash(data: nonce + authKey)) }

    // MARK: 握手

    /// 一条连接走到哪一步。
    public struct Peer: Equatable, Sendable {
        public var authorized = false
        public var paired = false
        public init() {}
    }

    /// 收到一条消息要回什么;`pairedNow` 为真表示这一条完成了配对(这条连接就是推状态的那条)。纯函数,selftest 覆盖。
    public static func respond(to message: Message, peer: inout Peer, instanceID: String) -> (replies: [Message], pairedNow: Bool) {
        switch message.address {
        case "/Ping":
            return ([Message("/Ping")], false)
        case "/StreamMgmt/Authorize/Request":
            guard let nonce = message.args.lazy.compactMap({ if case .blob(let d) = $0 { return d } else { return nil } }).first
            else { return ([], false) }
            peer.authorized = true
            return ([Message("/StreamMgmt/Authorize/Response",
                             [.string(peerName), .string(instanceID), .blob(authDigest(nonce: nonce))])], false)
        case "/StreamMgmt/Pairing/Pair":
            guard peer.authorized, !peer.paired else { return ([], false) }
            peer.paired = true
            let pair = Message("/StreamMgmt/Pairing/Pair", [.string(peerName), .string(instanceID), .int(1)])
            return ([pair] + subscriptions.map { Message("/Register/Status/" + $0) }, true)
        default:
            return ([], false)
        }
    }

    // MARK: 台面

    /// 一台此刻的样子(推来的)。
    public struct Deck: Equatable, Sendable {
        public var title = ""
        public var artist = ""
        public var path = ""
        /// `Song/Valid`;还没推过为 nil(按有歌算)。
        public var valid: Bool?
        public var position: Double = 0
        public var rate: Double = 0
        /// 最近一条播放头到达的时刻。
        public var positionAt: Date?
        /// 这首载上台以后见过它在放(倍率大于 0)。连上之前就放过、连上时暂停着的,不算;历史库退路正报它在放时除外(`Vouch`)。
        public var playedSinceLoad = false
        /// 这一段在放从哪一刻起(倍率从 0 变成大于 0 的那条)。
        public var startedAt: Date?
        /// 最近一次推来在放的时刻。
        public var lastPlayingAt: Date?
        /// 这台的推子(0~1);没推过为 nil。
        public var upfader: Double?
        public init() {}

        mutating func resetLoad() {
            playedSinceLoad = false
            startedAt = nil
            lastPlayingAt = nil
        }

        /// 算不算一首在台上的歌:有歌、不是 Serato 自带的采样素材、载上来以后放过。
        public var eligible: Bool {
            valid != false && !(title.isEmpty && path.isEmpty) && playedSinceLoad
                && !SeratoPlayerInfo.isBundledSample(portableID: path)
        }

        /// 这一刻的位置:在放时按倍率外推(最多 `maxExtrapolationSecs`)。
        public func position(at now: Date) -> Double {
            guard rate > 0, let positionAt else { return position }
            return position + rate * min(max(0, now.timeIntervalSince(positionAt)), maxExtrapolationSecs)
        }
    }

    /// 推来的全部状态和连接情况。
    public struct State: Equatable, Sendable {
        public var decks: [Int: Deck] = [:]
        /// 交叉推子(0 最左 ~ 1 最右);没推过为 nil。
        public var crossfader: Double?
        /// 在屏上的那一台(`pick`)。
        public var picked: Int?
        /// 推状态的那条连接配对着。
        public var paired = false
        /// 配对以后收到过状态推送。
        public var statusSeen = false
        /// 推状态的那条连接断开的时刻;连着、或从没连上为 nil。
        public var disconnectedAt: Date?
        /// 新配对时历史库退路正报着在放的那首(`receive(_:connection:…fallback:)`):`until` 之前推来它停着的台,算放过。
        public var vouch: Vouch?
        public init() {}
    }

    /// 历史库退路最近一次报在放的那首:台面路径(本地文件的绝对路径、流媒体的 `streaming://…`)和读到的时刻。
    /// 由 `SeratoPlayerInfo.read` 退路那一支记(`noteFallback`)。
    public struct Fallback: Equatable, Sendable {
        public var paths: Set<String>
        public var seenAt: Date

        public init(paths: Set<String>, seenAt: Date) {
            self.paths = paths.filter { !$0.isEmpty }
            self.seenAt = seenAt
        }
    }

    /// 新配对的那份台面替退路在放的那首作保:`until` 之前推来路径对得上、倍率 0 的台,当作载上来以后放过、最近在放是 `seenAt`。
    /// 见 02 章决策 312。
    public struct Vouch: Equatable, Sendable {
        public var paths: Set<String>
        public var seenAt: Date
        public var until: Date
    }

    /// 退路最后报在放离配对超过这么久就不作保(Serato 退出又重开、Lyrimuse 早就不读它了)。
    public static let vouchFreshSecs: TimeInterval = 30
    /// 配对后这么久以内推来的全量台面才认作保。
    public static let vouchSecs: TimeInterval = holdSecs

    /// 作保还在有效期里时,把路径对得上、推过播放头、还没算放过(推来倍率 0)的台记成放过。纯函数,selftest 覆盖。
    static func applyingVouch(_ s: inout State, at now: Date) {
        guard let vouch = s.vouch else { return }
        guard now <= vouch.until else {
            s.vouch = nil
            return
        }
        for (d, deck) in s.decks where !deck.playedSinceLoad && deck.positionAt != nil && vouch.paths.contains(deck.path) {
            s.decks[d]?.playedSinceLoad = true
            s.decks[d]?.lastPlayingAt = vouch.seenAt
        }
    }

    /// 屏上那一台的变化。`moved` 包括换台、换歌、位置跳了、连上断开。
    public enum Change: Equatable, Sendable {
        case paused, resumed, moved
    }

    /// 一条推送并进状态;不认得的主题原样不动。纯函数,selftest 覆盖。
    public static func applying(_ message: Message, to state: State, at now: Date) -> State {
        var s = state
        let args = message.args
        func deckIndex() -> Int? {
            guard let first = args.first, case .int(let d) = first, (0..<16).contains(d) else { return nil }
            return Int(d)
        }
        func string(_ i: Int) -> String? {
            guard args.count > i, case .string(let v) = args[i] else { return nil }
            return v
        }
        func number(_ i: Int) -> Double? { args.count > i ? args[i].number.flatMap { $0.isFinite ? $0 : nil } : nil }
        switch message.address {
        case "/Status/Deck/Song/Title", "/Status/Deck/Song/Artist", "/Status/Deck/Song/Filepath":
            guard let d = deckIndex(), let value = string(1) else { return s }
            var deck = s.decks[d] ?? Deck()
            let key: WritableKeyPath<Deck, String> = message.address.hasSuffix("Title") ? \.title
                : message.address.hasSuffix("Artist") ? \.artist : \.path
            if deck[keyPath: key] != value {
                deck[keyPath: key] = value
                deck.resetLoad()
            }
            s.decks[d] = deck
        case "/Status/Deck/Song/Valid":
            guard let d = deckIndex(), let value = number(1) else { return s }
            var deck = s.decks[d] ?? Deck()
            deck.valid = value >= 0.5
            if deck.valid == false { deck.resetLoad() }
            s.decks[d] = deck
        case "/Status/Deck/Playhead":
            guard let d = deckIndex(), let position = number(1), let rate = number(2) else { return s }
            var deck = s.decks[d] ?? Deck()
            let wasPlaying = deck.rate > 0
            deck.position = max(0, position)
            deck.rate = max(0, rate)
            deck.positionAt = now
            if deck.rate > 0 {
                if !wasPlaying || deck.startedAt == nil { deck.startedAt = now }
                deck.playedSinceLoad = true
                deck.lastPlayingAt = now
            }
            s.decks[d] = deck
        case "/Status/Video/Deck/Mixer/Upfader":
            guard let d = deckIndex(), let value = number(1) else { return s }
            var deck = s.decks[d] ?? Deck()
            deck.upfader = min(1, max(0, value))
            s.decks[d] = deck
        case "/Status/Video/Mixer/Crossfader":
            guard let value = number(0) else { return s }
            s.crossfader = min(1, max(0, value))
        default:
            return s
        }
        if message.address.hasPrefix("/Status/") { s.statusSeen = true }
        applyingVouch(&s, at: now)
        s.picked = pick(s)
        return s
    }

    /// 交叉推子给这台留了多少音量:台号双数(1、3 号台)在左、单数在右,推到另一半时线性降到 0;没推过按 1。
    public static func crossfaderGain(deck: Int, crossfader: Double?) -> Double {
        guard let x = crossfader else { return 1 }
        return deck % 2 == 0 ? min(1, max(0, 2 * (1 - x))) : min(1, max(0, 2 * x))
    }

    /// 屏上该是哪一台:在放的里面响度高过别台 `loudnessMargin` 的,差不到这么多认后开播的;都没在放时认最近在放过的那台
    /// (暂停着)。只载入、载上来以后还没放过的台不算。纯函数,selftest 覆盖。
    public static func pick(_ s: State) -> Int? {
        let eligible = s.decks.filter { $0.value.eligible }
        let playing = eligible.filter { $0.value.rate > 0 }
        func loudness(_ d: Int) -> Double { (eligible[d]?.upfader ?? 1) * crossfaderGain(deck: d, crossfader: s.crossfader) }
        if !playing.isEmpty {
            return playing.keys.sorted().reduce(nil as Int?) { best, d in
                guard let best else { return d }
                let (a, b) = (loudness(d), loudness(best))
                if a > b + loudnessMargin { return d }
                if b > a + loudnessMargin { return best }
                return (playing[d]?.startedAt ?? .distantPast) > (playing[best]?.startedAt ?? .distantPast) ? d : best
            }
        }
        return eligible.max { ($0.value.lastPlayingAt ?? .distantPast, -$0.key) < ($1.value.lastPlayingAt ?? .distantPast, -$1.key) }?.key
    }

    /// 屏上那一台的要点,前后比一比就知道要不要补查。
    public struct Picked: Equatable, Sendable {
        /// 哪一条连接(哪一个 Serato)的台面。
        public var source: Int
        public var deck: Int
        public var track: String
        public var rate: Double
        public var position: Double
        public var at: Date?
        public init(deck: Int, track: String, rate: Double, position: Double, at: Date?, source: Int = 0) {
            self.source = source
            self.deck = deck
            self.track = track
            self.rate = rate
            self.position = position
            self.at = at
        }
    }

    public static func picked(_ s: State, source: Int = 0) -> Picked? {
        guard let d = s.picked, let deck = s.decks[d] else { return nil }
        return Picked(deck: d, track: deck.title + "\u{1F}" + deck.artist + "\u{1F}" + deck.path, rate: deck.rate,
                      position: deck.position, at: deck.positionAt, source: source)
    }

    /// 前后两次的屏上那一台差在哪:换了台或歌、位置跳了算 `moved`,在放和暂停互换算 `paused` / `resumed`,放着走着为 nil。
    /// 纯函数,selftest 覆盖。
    public static func change(from before: Picked?, to after: Picked?) -> Change? {
        guard let before, let after else { return before == nil && after == nil ? nil : .moved }
        if before.source != after.source || before.deck != after.deck || before.track != after.track { return .moved }
        if (before.rate > 0) != (after.rate > 0) { return after.rate > 0 ? .resumed : .paused }
        var expected = before.position
        if before.rate > 0, let from = before.at, let to = after.at {
            expected += before.rate * max(0, to.timeIntervalSince(from))
        }
        return abs(after.position - expected) > jumpSecs ? .moved : nil
    }

    /// 这份状态现在能不能当真:配对着、收到过推送;断开不到 `holdSecs` 也算。纯函数,selftest 覆盖。
    public static func isLive(_ s: State, now: Date) -> Bool {
        guard s.statusSeen else { return false }
        if s.paired { return true }
        guard let at = s.disconnectedAt else { return false }
        let gone = now.timeIntervalSince(at)
        return gone >= 0 && gone <= holdSecs
    }

    /// 屏上那一台合成快照:位置是推来的播放头按倍率外推,夹在曲目时长以内(放过曲尾它还走约 5 秒,到了曲尾按停住报);
    /// 在放时标精确档。歌名空时用文件名(`SeratoPlayerInfo.displayTitle`),身份过 `AudirvanaPlayerInfo.identity`。
    /// 流媒体曲目(推来的路径是 `streaming://…`)没有文件:专辑、时长取库里那一条(`streamAsset`),交回的 `path` 为 nil、
    /// `stream` 是推来的那个地址。没有台在屏上为 nil。纯函数(除了读文件、读库的闭包),selftest 覆盖。
    public static func snapshot(_ s: State, now: Date, fileDuration: (String) -> Double?, fileAlbum: (String) -> String?,
                                streamAsset: (String) -> SeratoStreaming.Asset? = { _ in nil })
        -> (snapshot: MediaControlSnapshot, path: String?, stream: String?)? {
        guard let d = s.picked, let deck = s.decks[d] else { return nil }
        let pushed = deck.path.isEmpty ? nil : deck.path
        let stream = pushed.flatMap { SeratoStreaming.isStreaming($0) ? $0 : nil }
        let path = stream == nil ? pushed : nil
        let asset = stream.flatMap(streamAsset)
        let blank = deck.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let title = blank && asset != nil ? asset?.title ?? "" : SeratoPlayerInfo.displayTitle(name: deck.title, portableID: deck.path)
        let artist = blank && deck.artist.isEmpty ? asset?.artist ?? "" : deck.artist
        let id = AudirvanaPlayerInfo.identity(title: title, artist: artist,
                                              album: path.flatMap(fileAlbum) ?? asset?.album ?? "", filePath: path)
        guard !id.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let duration = (path.flatMap(fileDuration) ?? asset?.length).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        var elapsed = max(0, deck.position(at: now))
        var playing = deck.rate > 0
        if let duration, elapsed >= duration {
            elapsed = duration
            playing = false
        }
        var snapshot = MediaControlSnapshot(
            title: id.title, artist: id.artist.isEmpty ? nil : id.artist, album: id.album.isEmpty ? nil : id.album,
            duration: duration, elapsedTime: elapsed, playing: playing, playbackRate: playing ? deck.rate : 0, isMusicApp: true,
            bundleIdentifier: SeratoPlayerInfo.bundleID, anchorElapsedTime: nil, isRadio: nil, capturedAt: now)
        if playing { snapshot.positionIsPrecise = true }
        return (snapshot, path, stream)
    }

    /// 一条连接收到一段字节:按哨兵切帧、解包,回握手(`respond`),配对以后的 `/Status/` 推送并进 `state`。交回要回的消息、
    /// 这一段完成了配对没有、屏上那一台的变化(配对那一下算 `moved`:断开期间可能已经退回历史库);缓冲超了交回 nil。
    /// 纯函数,selftest 拿真机录下的报文回放。
    public static func receive(_ data: Data, peer: inout Peer, splitter: inout FrameSplitter, state: inout State,
                               instanceID: String, at now: Date) -> (replies: [Message], pairedNow: Bool, change: Change?)? {
        guard let packets = splitter.append(data) else { return nil }
        var replies: [Message] = []
        var status: [Message] = []
        var pairedNow = false
        for packet in packets {
            for message in decodePacket(packet) ?? [] {
                let r = respond(to: message, peer: &peer, instanceID: instanceID)
                replies += r.replies
                pairedNow = pairedNow || r.pairedNow
                if peer.paired, message.address.hasPrefix("/Status/") { status.append(message) }
            }
        }
        guard pairedNow || !status.isEmpty else { return (replies, false, nil) }
        let before = picked(state)
        if pairedNow {
            state.paired = true
            state.disconnectedAt = nil
        }
        for message in status { state = applying(message, to: state, at: now) }
        let change = change(from: before, to: picked(state))
        return (replies, pairedNow, pairedNow ? change ?? .moved : change)
    }

    /// 推状态的那条连接断了:不再算配对着,记下断开时刻(`holdSecs` 从这一刻起算)。原来配对着时交回 `moved`。纯函数,selftest 覆盖。
    public static func disconnecting(_ state: inout State, at now: Date) -> Change? {
        let was = state.paired
        state.paired = false
        if state.disconnectedAt == nil { state.disconnectedAt = now }
        return was ? .moved : nil
    }

    /// 还没发出去的变化并上新的一条:暂停、恢复比 `moved` 要紧,后到的暂停 / 恢复盖掉先到的。纯函数,selftest 覆盖。
    public static func merged(_ pending: Change?, _ new: Change) -> Change {
        guard let pending, new == .moved else { return new }
        return pending
    }

    // MARK: 几个 Serato 同时连着

    /// 各连接(键是连接的序号)的状态里屏上该用哪一份:只看能当真的(`isLive`);屏上那一台在放的优先,几份都在放认
    /// 那一段后开播的;都没在放认最近在放过的;都没有台在屏上时随便一份能当真的(交回的就是「没有台」)。
    /// 没有能当真的为 nil(退回历史库)。纯函数,selftest 覆盖。
    public static func active(_ states: [Int: State], now: Date) -> Int? {
        func rank(_ s: State) -> (Int, Date) {
            guard let d = s.picked, let deck = s.decks[d] else { return (0, .distantPast) }
            return deck.rate > 0 ? (2, deck.startedAt ?? .distantPast) : (1, deck.lastPlayingAt ?? .distantPast)
        }
        return states.filter { isLive($0.value, now: now) }
            .max { a, b in
                let (ra, rb) = (rank(a.value), rank(b.value))
                return ra.0 != rb.0 ? ra.0 < rb.0 : ra.1 != rb.1 ? ra.1 < rb.1 : a.key > b.key
            }?.key
    }

    /// 屏上那一份的要点(带上是哪条连接)。
    public static func activePicked(_ states: [Int: State], now: Date) -> Picked? {
        guard let id = active(states, now: now), let s = states[id] else { return nil }
        return picked(s, source: id)
    }

    /// 某条连接收到一段字节:并进它自己那份状态(`receive`),变化按屏上那一份前后比(另一个 Serato 的推送不打扰屏上这台;
    /// 屏上换成另一个 Serato 的台算 `moved`)。配对那一下照旧报 `moved`。缓冲超了交回 nil。
    /// `fallback` 是历史库退路最近报在放的那首:没有可接着用的台面、新起一份时带上作保(`Vouch`),退路期间在 Serato 里
    /// 暂停了的那台连回来就报暂停,不交空。纯函数,selftest 覆盖。
    public static func receive(_ data: Data, connection: Int, peer: inout Peer, splitter: inout FrameSplitter,
                               states: inout [Int: State], instanceID: String, fallback: Fallback? = nil,
                               at now: Date) -> (replies: [Message], pairedNow: Bool, change: Change?)? {
        let before = activePicked(states, now: now)
        // 还没配对的连接先拿最近断开的那一份垫底:Serato 断了重连是一条新连接,台面接着用(同一首暂停着、见它放过的照旧算);
        // 推来的跟它不一样(另一个 Serato、换了歌)按换歌清掉。
        let inherited = peer.paired || states[connection] != nil ? nil
            : states.filter { !$0.value.paired && $0.value.disconnectedAt != nil }
                .max { ($0.value.disconnectedAt ?? .distantPast) < ($1.value.disconnectedAt ?? .distantPast) }?.key
        var state = states[connection] ?? inherited.flatMap { states[$0] } ?? State()
        if states[connection] == nil, inherited == nil, !peer.paired, let fallback, !fallback.paths.isEmpty,
           now.timeIntervalSince(fallback.seenAt) <= vouchFreshSecs {
            state.vouch = Vouch(paths: fallback.paths, seenAt: fallback.seenAt, until: now.addingTimeInterval(vouchSecs))
        }
        guard let got = receive(data, peer: &peer, splitter: &splitter, state: &state, instanceID: instanceID, at: now)
        else { return nil }
        if got.pairedNow, let inherited { states[inherited] = nil }
        if got.pairedNow || states[connection] != nil { states[connection] = state }
        let change = change(from: before, to: activePicked(states, now: now))
        return (got.replies, got.pairedNow, got.pairedNow ? change ?? .moved : change)
    }

    /// 某条连接断了:它那份记下断开时刻(`holdSecs` 内仍能当真)。它就是屏上那一份时交回 `moved`。纯函数,selftest 覆盖。
    public static func disconnecting(_ states: inout [Int: State], connection: Int, at now: Date) -> Change? {
        guard var state = states[connection] else { return nil }
        let wasActive = active(states, now: now) == connection
        let change = disconnecting(&state, at: now)
        states[connection] = state
        return wasActive ? change : nil
    }

    /// 去掉没配对、也不再能当真的那几份(断开超过 `holdSecs`、或连上了却没配对过)。纯函数,selftest 覆盖。
    public static func pruned(_ states: [Int: State], now: Date) -> [Int: State] {
        states.filter { $0.value.paired || isLive($0.value, now: now) }
    }

    /// 遥控连着、报屏上没有台(`remoteEmpty`)时屏上那份要不要放手:别的来源这一拍也什么都没给(`othersEmpty`),且上一拍
    /// 屏上是 Serato(`showing`)或上一拍已经放手(`letGo`)。放手的那几拍交「播放器没在放音乐」,按短宽限清掉,不按焦点被占
    /// 撑 300 秒。见 02 章决策 313。纯函数,selftest 覆盖。
    public static func letsGo(remoteEmpty: Bool, othersEmpty: Bool, showing: Bool, letGo: Bool) -> Bool {
        remoteEmpty && othersEmpty && (showing || letGo)
    }

    /// 读一次的结果:`live` = 遥控这条连着(或刚断不到 `holdSecs`),交回的就是答案(nil = 没有台在屏上,别再读历史库);
    /// `unavailable` = 没连上,退回读历史库。
    public enum Reading: Sendable {
        case unavailable
        case live(MediaControlSnapshot?, filePath: String?, stream: String? = nil)
    }

    // MARK: - 线上

    public static let shared = SeratoRemote()

    private struct Shared {
        /// 各连接的状态,键是连接序号(`serial`)。
        var states: [Int: State] = [:]
        /// 各连接是哪个 Serato(可执行文件名,配对时按对端端口查;查不到没有这一项)。
        var apps: [Int: String] = [:]
        var listeningPort: UInt16?
        var connections = 0
        var lastLive: Bool?
        var onChange: (@Sendable (Change) -> Void)?
        /// 历史库退路最近报在放的那首(`noteFallback`),新配对的连接拿它作保。
        var fallback: Fallback?
    }

    private let queue = DispatchQueue(label: "lyrimuse.serato-remote", qos: .userInitiated)
    private let box = OSAllocatedUnfairLock(initialState: Shared())
    private let albums = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])
    private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "serato-remote")
    private let instanceID = UUID().uuidString

    // 以下只在 `queue` 上读写。
    private var listener: NWListener?
    private var registration: DNSServiceRef?
    private var peers: [Int: (connection: NWConnection, peer: Peer, splitter: FrameSplitter)] = [:]
    /// 配对着、推状态的那几条连接。
    private var pairedIDs: Set<Int> = []
    private var nextSerial = 1
    private var started = false
    private var publishedAt: Date?
    private var notRunningSince: Date?
    private var pendingChange: Change?
    private var flushScheduled = false
    private var lastNotifyAt: Date?

    private init() {}

    /// 屏上那一台变了时叫谁(只留一个)。回调在后台队列上,`minNotifyInterval` 以内的变化并成一次。
    public func setChangeHandler(_ handler: (@Sendable (Change) -> Void)?) {
        box.withLock { $0.onChange = handler }
    }

    /// 每拍报一次 Serato 在不在跑(设置不认它时报假):在跑就发布、等它连上,不在跑 `stopAfterSecs` 后撤掉。
    /// 拔腿开关 `serato-remote` 关着时断开、撤掉发布(状态按断开处理,`holdSecs` 后退回历史库)。不阻塞。
    public func noteAppRunning(_ running: Bool) {
        let knockedOut = SourceKnockout.isOut(.seratoRemote)
        queue.async { [self] in update(running: running, knockedOut: knockedOut, now: Date()) }
    }

    /// 历史库退路这一拍报在放的那首;没在读退路、退路没报在放时传 nil。`SeratoPlayerInfo.read` 每拍调。
    public func noteFallback(_ fallback: Fallback?) {
        box.withLock { $0.fallback = fallback }
    }

    /// 这一刻的读数。不阻塞(读文件时长、专辑、流媒体曲目的库里那一条只在换歌后第一次读盘),别在主线程调。
    public func reading(now: Date = Date()) -> Reading {
        let states = box.withLock { $0.states }
        let state = Self.active(states, now: now).flatMap { states[$0] }
        let live = state != nil
        let changed = box.withLock { s -> Bool in
            defer { s.lastLive = live }
            return s.lastLive != live
        }
        if changed {
            logger.notice("serato remote: \(live ? "using the remote's decks and playhead" : "not connected, reading the history database", privacy: .public)")
        }
        guard let state else { return .unavailable }
        let made = Self.snapshot(state, now: now, fileDuration: VoxPlayerInfo.cachedFileDuration, fileAlbum: cachedAlbum,
                                 streamAsset: { SeratoStreaming.cachedAsset(portableID: $0) })
        return .live(made?.snapshot, filePath: made?.path, stream: made?.stream)
    }

    /// 写进 `debug/state` 的:监听端口、连接数、配对着没有、能不能当真、屏上哪一台、各台的样子。
    public var debugState: [String: Any] {
        let s = box.withLock { $0 }
        let now = Date()
        func describe(_ state: State) -> [String: Any] {
            let decks: [[String: Any]] = state.decks.keys.sorted().compactMap { d in
                guard let deck = state.decks[d], deck.valid != nil || !deck.title.isEmpty else { return nil }
                return ["deck": d, "title": deck.title, "artist": deck.artist, "path": deck.path, "valid": deck.valid ?? NSNull(),
                        "position": deck.position(at: now), "rate": deck.rate, "playedSinceLoad": deck.playedSinceLoad,
                        "upfader": deck.upfader ?? NSNull()]
            }
            return ["paired": state.paired, "live": Self.isLive(state, now: now), "picked": state.picked ?? NSNull(),
                    "crossfader": state.crossfader ?? NSNull(), "decks": decks, "vouching": state.vouch != nil,
                    "disconnectedAt": state.disconnectedAt.map { $0.timeIntervalSince1970 } ?? NSNull()]
        }
        let active = Self.active(s.states, now: now)
        var out = describe(active.flatMap { s.states[$0] } ?? State())
        out["app"] = active.flatMap { s.apps[$0] } ?? NSNull()
        out["listeningPort"] = s.listeningPort.map { Int($0) } ?? NSNull()
        out["connections"] = s.connections
        out["active"] = active ?? NSNull()
        out["sources"] = s.states.keys.sorted().map { id -> [String: Any] in
            var one = describe(s.states[id] ?? State())
            one["connection"] = id
            one["app"] = s.apps[id] ?? NSNull()
            return one
        }
        return out
    }

    private func cachedAlbum(_ path: String) -> String? {
        if let hit = albums.withLock({ $0[path] }) { return hit }
        let album = LocalAudioFileTags.read(path: path)?.album
        albums.withLock { entries in
            if entries.count > 64 { entries.removeAll() }
            entries[path] = album
        }
        return album
    }

    private func update(running: Bool, knockedOut: Bool, now: Date) {
        if knockedOut {
            if started { stop(reset: false, reason: "knocked out", now: now) }
            return
        }
        if running {
            notRunningSince = nil
            if !started {
                start(now: now)
            } else if pairedIDs.isEmpty, let at = publishedAt, now.timeIntervalSince(at) >= Self.republishSecs {
                logger.notice("serato remote: Serato has not connected in \(Int(Self.republishSecs))s, publishing again")
                restart(now: now)
            }
            return
        }
        if notRunningSince == nil { notRunningSince = now }
        if started, pairedIDs.isEmpty, let since = notRunningSince, now.timeIntervalSince(since) >= Self.stopAfterSecs {
            stop(reset: true, reason: "Serato is not running", now: now)
        }
    }

    private func start(now: Date) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let made: NWListener
        do {
            made = try NWListener(using: params)
        } catch {
            logger.error("serato remote: listener create failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        listener = made
        started = true
        publishedAt = now
        made.stateUpdateHandler = { [weak self, weak made] newState in
            guard let self, let made, self.listener === made else { return }
            switch newState {
            case .ready:
                guard let port = made.port?.rawValue else { return }
                self.box.withLock { $0.listeningPort = port }
                self.register(port: port)
            case .failed(let error):
                self.logger.error("serato remote: listener failed: \(error.localizedDescription, privacy: .public)")
                self.tearDown()
                self.started = false
            default:
                break
            }
        }
        made.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        made.start(queue: queue)
    }

    /// 只在本机发布(`kDNSServiceInterfaceIndexLocalOnly`):Serato 从回环连来,局域网里看不到。
    private func register(port: UInt16) {
        var ref: DNSServiceRef?
        let callback: DNSServiceRegisterReply = { _, _, error, _, _, _, _ in
            if error != kDNSServiceErr_NoError {
                Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "serato-remote")
                    .error("serato remote: service registration failed (\(error))")
            }
        }
        let err = DNSServiceRegister(&ref, 0, UInt32.max, Self.peerName, Self.serviceType, nil, nil, port.bigEndian, 0, nil,
                                     callback, nil)
        guard err == kDNSServiceErr_NoError, let ref else {
            logger.error("serato remote: DNSServiceRegister failed (\(err))")
            return
        }
        DNSServiceSetDispatchQueue(ref, queue)
        registration = ref
        logger.notice("serato remote: published \(Self.serviceType, privacy: .public) on 127.0.0.1:\(port)")
    }

    private func accept(_ connection: NWConnection) {
        let id = nextSerial
        nextSerial += 1
        peers[id] = (connection, Peer(), FrameSplitter())
        box.withLock { $0.connections = peers.count }
        connection.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .failed, .cancelled: self?.closed(id)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(connection, id: id)
    }

    private func receive(_ connection: NWConnection, id: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.handle(data, from: id) }
            if complete || error != nil {
                connection.cancel()
                self.closed(id)
                return
            }
            if self.peers[id] != nil { self.receive(connection, id: id) }
        }
    }

    private func handle(_ data: Data, from id: Int) {
        guard var entry = peers[id] else { return }
        let now = Date()
        let instanceID = instanceID
        let result = box.withLock { s in
            Self.receive(data, connection: id, peer: &entry.peer, splitter: &entry.splitter, states: &s.states,
                         instanceID: instanceID, fallback: s.fallback, at: now)
        }
        guard let result else {
            logger.notice("serato remote: \(Self.maxBufferBytes) bytes without a frame end, closing the connection")
            entry.connection.cancel()
            closed(id)
            return
        }
        peers[id] = entry
        for reply in result.replies { entry.connection.send(content: Self.frame(reply), completion: .idempotent) }
        if result.pairedNow {
            pairedIDs.insert(id)
            var app: String?
            if case .hostPort(_, let port) = entry.connection.endpoint {
                app = SeratoPlayerInfo.executable(owningTCPPort: port.rawValue)
            }
            box.withLock { $0.apps[id] = app }
            logger.notice("serato remote: paired with \(app ?? "an unidentified Serato", privacy: .public) (connection \(id), \(self.pairedIDs.count) paired)")
        }
        if let change = result.change { emit(change) }
    }

    /// 一条推状态的连接断了只撤它那一份;另一个 Serato 还连着就不重发布(重发布会断掉它),都断了才重发布等它连回。
    private func closed(_ id: Int) {
        guard let entry = peers.removeValue(forKey: id) else { return }
        entry.connection.stateUpdateHandler = nil
        box.withLock { $0.connections = peers.count }
        guard pairedIDs.remove(id) != nil else { return }
        let now = Date()
        markDisconnected([id], at: now)
        guard pairedIDs.isEmpty else {
            logger.notice("serato remote: one Serato closed its connection, \(self.pairedIDs.count) still paired")
            return
        }
        logger.notice("serato remote: Serato closed the connection, publishing again")
        restart(now: now)
    }

    private func markDisconnected(_ ids: [Int], at now: Date) {
        let changes = box.withLock { s in ids.compactMap { Self.disconnecting(&s.states, connection: $0, at: now) } }
        changes.forEach(emit)
        queue.asyncAfter(deadline: .now() + Self.holdSecs + 0.2) { [weak self] in
            guard let self else { return }
            self.box.withLock { s in
                s.states = Self.pruned(s.states, now: Date())
                s.apps = s.apps.filter { s.states[$0.key] != nil }
            }
            self.emit(.moved)
        }
    }

    private func restart(now: Date) {
        tearDown()
        start(now: now)
    }

    private func stop(reset: Bool, reason: String, now: Date) {
        for id in pairedIDs {
            peers[id]?.connection.send(content: Self.frame(Message("/StreamMgmt/Pairing/UnPair")), completion: .idempotent)
        }
        let wasPaired = Array(pairedIDs)
        tearDown()
        started = false
        publishedAt = nil
        if reset {
            let had = box.withLock { s -> Bool in
                defer { s.states = [:] }
                return Self.activePicked(s.states, now: now) != nil
            }
            if had { emit(.moved) }
        } else {
            markDisconnected(wasPaired, at: now)
        }
        logger.notice("serato remote: stopped (\(reason, privacy: .public))")
    }

    private func tearDown() {
        if let registration { DNSServiceRefDeallocate(registration) }
        registration = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for entry in peers.values {
            entry.connection.stateUpdateHandler = nil
            entry.connection.cancel()
        }
        peers.removeAll()
        pairedIDs.removeAll()
        box.withLock {
            $0.listeningPort = nil
            $0.connections = 0
        }
    }

    /// 变化并进待发的那一份(`merged`),离上一次通知不到 `minNotifyInterval` 就等到点再发。
    private func emit(_ change: Change) {
        pendingChange = Self.merged(pendingChange, change)
        guard !flushScheduled else { return }
        flushScheduled = true
        let wait = lastNotifyAt.map { max(0, Self.minNotifyInterval - Date().timeIntervalSince($0)) } ?? 0
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.lastNotifyAt = Date()
            guard let change = self.pendingChange else { return }
            self.pendingChange = nil
            let handler = self.box.withLock { $0.onChange }
            handler?(change)
        }
    }
}
