import Foundation

/// 该听的时候到底听不听得见。声音在别的设备上放(Spotify Connect)、播放器自己静音、没给授权时一直读不到,先停下不取声,
/// 隔一阵再试。纯值类型,selftest 覆盖。见 02 章决策 431。
public struct TranscriptHearing: Equatable, Sendable {
    public enum Sound: Equatable, Sendable {
        case audible
        /// 有回调,一个非零采样都没有。
        case silent
        /// 没有回调,或者回调早就停了。
        case none
    }

    public enum Phase: Equatable, Sendable {
        /// 听得见,或者刚开始听还不好说。
        case listening
        /// 读不到声音,不取声了。
        case deaf
        /// 停下之后又试一次,听见才算恢复。
        case trying
    }

    public private(set) var phase = Phase.listening
    /// 播放器在出声、读到的一直是静音:多半没给「仅系统录音」授权。这次运行里读到过有声的就不是,是播放器自己调到了静音。
    public private(set) var likelyDenied = false
    private var everHeard = false
    private var unheardSince: Date?
    private var changedAt = Date.distantPast
    private var wasOutputting = true

    static let giveUpAfter = 12.0
    static let tryFor = 4.0
    static let retryEvery = 30.0
    /// 停下之后隔多久看一次播放器有没有在本机出声,不建 tap。
    public static let checkEvery = 10.0

    public init() {}

    /// 取着声的时候每秒报一次。
    public mutating func heard(_ sound: Sound, outputting: Bool, at now: Date) {
        guard phase != .deaf else { return }
        if sound == .audible {
            phase = .listening
            unheardSince = nil
            everHeard = true
            likelyDenied = false
            return
        }
        let since = unheardSince ?? now
        unheardSince = since
        guard now.timeIntervalSince(since) >= (phase == .trying ? Self.tryFor : Self.giveUpAfter) else { return }
        likelyDenied = sound == .silent && outputting && !everHeard
        phase = .deaf
        changedAt = now
        wasOutputting = outputting
    }

    /// 停下之后看了一次播放器在不在本机出声:刚开始出声马上试,一直在出声的隔 `retryEvery` 秒试一次,没出声不试。
    public mutating func checked(outputting: Bool, at now: Date) {
        guard phase == .deaf else { return }
        defer { wasOutputting = outputting }
        guard outputting, !wasOutputting || now.timeIntervalSince(changedAt) >= Self.retryEvery else { return }
        phase = .trying
        unheardSince = nil
    }

    /// 暂停、换了播放器:从头听。
    public mutating func restart() {
        phase = .listening
        unheardSince = nil
    }

    /// 换了一集、拨了开关:授权提示收起,重新判。
    public mutating func forgetDenial() { likelyDenied = false }
}

/// 同一时间只识别一段。系统的识别进程卡住时那一次永远不返回,过了 `timeout` 秒当它没了,放下一段进来。纯值类型,selftest 覆盖。
public struct TranscriptRecognitionSlot: Equatable, Sendable {
    private var number = 0
    private var startedAt: Date?
    /// 识别十几秒的一段平时不到两秒。
    static let timeout = 60.0

    public init() {}

    public func isFree(at now: Date) -> Bool { startedAt.map { now.timeIntervalSince($0) > Self.timeout } ?? true }

    /// 占住,给出这一次的编号。
    public mutating func begin(at now: Date) -> Int {
        number += 1
        startedAt = now
        return number
    }

    /// 这一次回来了。已经被放弃的那次回来不算,返回 false。
    public mutating func finish(_ turn: Int) -> Bool {
        guard turn == number, startedAt != nil else { return false }
        startedAt = nil
        return true
    }
}

/// 一集里识别连着失败了几次,到 `SongAlignRound.maximumFailures` 次这一集就不再听。识别成功(哪怕没对上)重新数。
/// 纯值类型,selftest 覆盖。见 02 章决策 459。
public struct TranscriptRecognitionFailures: Equatable, Sendable {
    private var episode: String?
    public private(set) var inARow = 0

    public init() {}

    public var gaveUp: Bool { inARow >= SongAlignRound.maximumFailures }

    /// 此刻对着哪一集,换了才重新数。nil 是会话暂时读不到单集,不算换。
    public mutating func follow(episode new: String?) {
        guard let new, new != episode else { return }
        episode = new
        inARow = 0
    }

    public mutating func note(failed: Bool) { inARow = failed ? inARow + 1 : 0 }

    /// 用户拨了开关:同一集也重新听。
    public mutating func forget() { inARow = 0 }
}

/// 识别要用的系统语言包此刻怎样。
public enum TranscriptSpeechPack: Equatable, Sendable {
    /// 还没碰到插了广告的单集,不知道要哪种语言。
    case unknown
    case ready
    case missing(language: String)
    case downloading(language: String, fraction: Double)
    case failed(language: String)
    case unsupported(language: String)

    /// 刚选好一份语言包时是哪一档。`fraction` 是它正在下的进度,跟哪一集无关;没在下为 nil。
    public static func resolve(language: String, installed: Bool, downloading fraction: Double?) -> Self {
        if installed { return .ready }
        return fraction.map { .downloading(language: language, fraction: $0) } ?? .missing(language: language)
    }
}
