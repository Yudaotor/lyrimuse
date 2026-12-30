import Foundation
import os
import LyrimuseCoreBase

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "ytm-rs-remote")

/// ytm-rs 自带的遥控接口(WebSocket,只听本机 `127.0.0.1:26540`,它设置里「连接 › Stream Deck」开着才有,不带鉴权)。
/// 连上先推一份快照,之后快照变了才推:歌名、歌手、专辑、封面地址、在不在放、喜欢、循环、随机、音量、整秒位置、时长;
/// 在放时位置每过一个整秒一帧;0.5.0 起窗口看不见时它一秒才看一次位置,帧会晚近一秒,准不准要靠问(`Frame.ticks`、`Clock.askAt`)。
/// 命令是一行 JSON(`{"cmd":"like","value":true}` 这类),这里不用它跳转、调速。
///
/// 这里拿它补系统会话缺的几样:加载中(系统那份已经报在放、声音还没出来)、开播时刻(`Clock`)、播放速度(`Tempo`)、
/// 喜欢 / 模式 / 音量的读写、视频封面地址里的 videoId。播放 / 暂停、上下首照旧走系统会话。没开(连不上)时什么都不给,调用方只用系统会话;
/// 连接失败不打日志,只在连上、连上后断开时各打一行。连接由 `keepAlive` 每拍维持。见 02 章决策 354、419。
public final class YtmRsRemote: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public static let shared = YtmRsRemote()

    public static let endpoint = URL(string: "ws://127.0.0.1:26540")!

    public enum Event: Equatable, Sendable {
        case trackChanged
        case playState(playing: Bool)
        case seeked
        /// 读数按的播放速度变了(量出、量不出之间的来回,步速变了,下一帧逾期了)。
        case rateChanged
    }

    /// 一帧快照里用得上的几样。
    public struct Frame: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var coverURL: String?
        public var playing: Bool
        public var liked: Bool
        public var repeatMode: String
        public var shuffle: Bool
        public var volume: Double
        public var position: Double
        public var duration: Double
        /// 0.5.0 起的快照(带 `up_next`):窗口看不见时一秒才看一次位置,帧可能晚近一秒;收到认得的命令会当场再看一次。
        /// 更早的版本窗口看不看得见都准时。
        public var ticks: Bool

        public init(title: String, artist: String, coverURL: String? = nil, playing: Bool, liked: Bool = false,
                    repeatMode: String = "off", shuffle: Bool = false, volume: Double = 1, position: Double, duration: Double = 0,
                    ticks: Bool = false) {
            self.title = title
            self.artist = artist
            self.coverURL = coverURL
            self.playing = playing
            self.liked = liked
            self.repeatMode = repeatMode
            self.shuffle = shuffle
            self.volume = volume
            self.position = position
            self.duration = duration
            self.ticks = ticks
        }

        /// 认「是不是同一首」的键:歌名、歌手去掉首尾空白。
        public var song: String { Self.song(title: title, artist: artist) }

        public static func song(title: String?, artist: String?) -> String {
            let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let a = (artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t + "\u{1F}" + a
        }
    }

    /// 快照正文 → `Frame`;不是 JSON、缺 `title` / `playing` / `position` 时 nil。纯函数,selftest 覆盖。
    public static func frame(from text: String) -> Frame? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let title = object["title"] as? String, let playing = object["playing"] as? Bool,
              let position = (object["position"] as? NSNumber)?.doubleValue else { return nil }
        return Frame(title: title, artist: object["artist"] as? String ?? "", coverURL: object["cover_url"] as? String,
                     playing: playing, liked: object["liked"] as? Bool ?? false,
                     repeatMode: object["repeat"] as? String ?? "off", shuffle: object["shuffle"] as? Bool ?? false,
                     volume: (object["volume"] as? NSNumber)?.doubleValue ?? 1, position: position,
                     duration: (object["duration"] as? NSNumber)?.doubleValue ?? 0, ticks: object["up_next"] != nil)
    }

    /// 封面地址是 YouTube 视频缩略图(`https://i.ytimg.com/vi/<videoId>/…`)时取出那个 videoId;歌曲版的封面
    /// (`yt3.googleusercontent.com/…`)不带 id,nil。纯函数,selftest 覆盖。
    public static func videoID(fromCoverURL url: String?) -> String? {
        guard let url, let components = URLComponents(string: url), components.scheme == "https",
              let host = components.host, host.hasSuffix(".ytimg.com") else { return nil }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "vi" || parts[0] == "vi_webp" else { return nil }
        let id = String(parts[1])
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard id.count == 11, id.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return id
    }

    /// 系统会话那份该怎么用。
    public enum Reading: Equatable, Sendable {
        /// 照系统那份,不改。
        case system
        /// 报在放、声音没走起来:位置停在这里,等着出声。
        case waiting(position: Double)
        /// 位置换成按遥控接口的开播时刻算出来的。
        case clock(position: Double)
        /// 倍速不是 1、或者走慢了还没量出来:位置和速度都按遥控接口进格的节奏算(`Tempo`)。
        case tempo(position: Double, rate: Double)
    }

    /// 按整秒位置进格的节奏量播放速度(它不报速度,系统会话也不报,照 1 倍报)。
    ///
    /// 在放时位置每过一个整秒来一帧,这一帧(一格)的到达时刻比真过整秒的时刻晚不到 `jitter`;帧会晚近一秒的版本(`Frame.ticks`),
    /// 每一格各带一个「最多晚这么久」(`Step.slack`),下面说的晚出都跟那一格自己的比。速度只取它滑杆上有的那些档(`grid`):
    /// 把窗口里每一格按某一档折回「歌内 0 秒的时刻」,最新一格不比最早的晚出 `jitter`、晚出的不超过八分之一,这一档就算对得上。
    ///
    /// 当它是 1 倍时(`offUnit` 为假)攒够 `minSteps` 格才量:1 倍对得上就是 1 倍(位置照 `Clock` 原来的算),否则只拿最近连着的
    /// 几格到达时刻知道得准的(`exactSlack`,同样要够 `minSteps`)取对得上的最慢一档;连着两格哪一档都对不上(小幅跳转)就只留最近两格重新量。
    /// 量出过不是 1 倍就进变速上下文(`offUnit`):两格起就取对得上的最慢一档,哪一档都对不上只留最近两格再取;
    /// 不够 `minSteps` 格的只当步速(`pace`,不超过之前的步速,之前没有就不超过 1),读数从最近一帧的整秒起按步速走;
    /// 够 `minSteps` 格、对得上的最慢一档就是 1 倍,才算回到 1 倍。暂停、换歌、跳转不出变速上下文,步速带过去(它的倍速跨歌保留)。
    /// 比读数正在用的速度(`pacing`)走得慢的迹象有三种:一格比按它该到的时候晚出 `jitter`、窗口里最新一格按它折回比最早的
    /// 晚出 `jitter`、下一格逾期没来(`expire`)。有了就进变速上下文、落到最慢一档,只从这之后的格重新量:
    /// 之前的格是按旧速度到的,留着会把步速带高。
    /// 一律取最慢的,别改成取最接近的:估慢了只落后一点,估快了会超前。
    /// 相位取最近 `phaseSteps` 格里最早的折回时刻,不取整个窗口的:速度刚调慢、还没量出来时,老的格会把位置顶到前面去。
    /// 纯数据,selftest 覆盖。见 02 章决策 355、356、419。
    public struct Tempo: Equatable, Sendable {
        public struct Step: Equatable, Sendable {
            public var at: Double
            public var position: Double
            /// 这一格最多可能晚到这么久:真过整秒的时刻在 `at - slack` 之后。
            public var slack: Double

            public init(at: Double, position: Double, slack: Double = Tempo.jitter) {
                self.at = at
                self.position = position
                self.slack = slack
            }
        }

        /// 确认回到 1 倍的那一格交出来的:这一段按 1 倍折回的歌内 0 秒时刻,和量它用的最早一格的时刻。
        public struct Unit: Equatable, Sendable {
            public var start: Double
            public var since: Double
        }

        /// 它的速度滑杆:0.5~2.0,一档 0.05。
        public static let grid: [Double] = (10...40).map { Double($0) / 20 }
        /// 一格的到达时刻最多晚这么久(实录里同一速度下散开约 0.15 秒)。
        public static let jitter: Double = 0.25
        /// 当它是 1 倍时,没有 `after` 的格多容这么久才算走慢:0.4.x 窗口看不见时每 0.25 秒看一次位置,加上推送,一格能稳定晚出
        /// 0.30 秒。量别的速度不放宽,放宽了会取到慢一档。
        public static let unitGrace: Double = 0.1
        /// 问出来的下界再放宽这么多:它自己的位置约 0.1 秒才更新一次。`Clock.askLateSecs` 的头一次落在这个范围里:只问过那一次的,
        /// 答得再慢也不会让准时的一格算成走慢。
        public static let askSlack: Double = 0.08
        /// 晚到的范围在这以内的格,才拿来量 1 倍以外的速度。
        public static let exactSlack: Double = 0.45
        /// 至少这么多格才算量出来。
        public static let minSteps = 6
        /// 窗口:最近这么多秒、最多这么多格。
        public static let windowSecs: Double = 12
        public static let maxSteps = 24
        public static let phaseSteps = 4

        public private(set) var steps: [Step] = []
        /// 够 `minSteps` 格量出来的速度;没量出、或者就是 1 倍时 nil。
        public private(set) var rate: Double?
        /// 按 `rate` 折回的歌内 0 秒时刻。
        public private(set) var start: Double = 0
        /// 变速上下文:量出过不是 1 倍、或者有走慢了的迹象,之后还没确认回到 1 倍。
        public private(set) var offUnit = false
        /// 变速上下文里读数的步速:量出 `rate` 时等于它,没量出时是临时取的;nil 时按最慢一档。
        public private(set) var pace: Double?
        private var mark: Step?
        private var misses = 0

        public init() {}

        /// 读数这一段按哪个速度走:量出来的,或变速上下文里的步速;照 `Clock` 原来的算(1 倍)时 nil。
        public var effective: Double? { offUnit ? pace ?? Self.grid[0] : nil }

        /// 暂停、换歌、另起一段播放时清掉格子;变速上下文和步速留着。
        public mutating func reset() {
            let kept = (offUnit, pace)
            self = Tempo()
            (offUnit, pace) = kept
        }

        /// 在放时的一帧。头一帧(翻成在放、换歌)只记下来当起点;位置没变的帧(别的项变了)不算;位置走得比最快一档还快、
        /// 比最慢一档还慢的是跳转或卡顿,从这一帧重新数。这一格确认回到 1 倍时交出 `Unit`,其余为 nil。
        /// `after`:知道位置在这一刻还没到(`Clock` 问过没动、或者上一次看还是老位置);帧本来就准时的不给。
        @discardableResult
        public mutating func observe(position: Double, at now: Double, after: Double? = nil) -> Unit? {
            let slack = max(Self.jitter, after.map { now - $0 + Self.askSlack } ?? 0)
            let grace = after == nil && !offUnit ? Self.unitGrace : 0
            guard let last = mark else {
                mark = Step(at: now, position: position, slack: slack)
                return nil
            }
            guard position != last.position else { return nil }
            mark = Step(at: now, position: position, slack: slack)
            let moved = position - last.position
            let took = now - last.at
            guard moved > 0, took >= moved / Self.grid[Self.grid.count - 1] - last.slack,
                  took <= moved / Self.grid[0] + slack else {
                steps = []
                rate = nil
                misses = 0
                return nil
            }
            steps.append(Step(at: now, position: position, slack: slack))
            steps.removeAll { now - $0.at > Self.windowSecs }
            if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
            if let pacing, took > moved / pacing + slack + grace || Self.lags(steps, rate: pacing, grace: grace) {
                steps.removeFirst(steps.count - 1)
                slowDown()
            }
            return offUnit ? measureOffUnit() : measureUnit(grace: grace)
        }

        private mutating func measureUnit(grace: Double) -> Unit? {
            guard steps.count >= Self.minSteps else {
                rate = nil
                return nil
            }
            // 不是 1 倍时只拿到达时刻知道得准的那几格量:晚多久说不准的格对得上一大片速度,取最慢的会慢出一截。
            let exact = Array(steps.reversed().prefix { $0.slack <= Self.exactSlack }.reversed())
            let unit = Self.start(of: steps, rate: 1, grace: grace).map { (rate: 1.0, start: $0) }
            if unit == nil, exact.count < Self.minSteps {
                rate = nil
                return nil
            }
            guard let measured = unit ?? Self.measure(exact) else {
                rate = nil
                misses += 1
                if misses >= 2 {
                    steps.removeFirst(steps.count - 2)
                    misses = 0
                }
                return nil
            }
            misses = 0
            start = measured.start
            guard measured.rate != 1 else {
                rate = nil
                return nil
            }
            // 前面那些是调速之前的格,留着下一格就会被当成走慢了。
            steps = exact
            rate = measured.rate
            pace = measured.rate
            offUnit = true
            return nil
        }

        private mutating func measureOffUnit() -> Unit? {
            misses = 0
            var fit = steps.count >= 2 ? Self.slowest(steps) : nil
            if fit == nil, steps.count > 2 {
                steps.removeFirst(steps.count - 2)
                fit = Self.slowest(steps)
            }
            guard let fit else {
                rate = nil
                return nil
            }
            guard steps.count >= Self.minSteps else {
                rate = nil
                pace = min(fit.rate, pace ?? 1)
                return nil
            }
            start = fit.start
            guard fit.rate == 1 else {
                rate = fit.rate
                pace = fit.rate
                return nil
            }
            offUnit = false
            rate = nil
            pace = nil
            return Unit(start: fit.start, since: steps[0].at)
        }

        /// 读数正在用的速度:变速上下文里的步速、当它是 1 倍时的 1;已经按最慢一档走时 nil。
        private var pacing: Double? { offUnit ? pace : 1 }

        private mutating func slowDown() {
            offUnit = true
            rate = nil
            pace = nil
            misses = 0
        }

        /// 最新一格按 `rate` 折回的时刻比窗口里最早的晚出它自己的 `slack` 加 `grace`:走得比它慢。
        public static func lags(_ steps: [Step], rate: Double, grace: Double = 0) -> Bool {
            guard let earliest = steps.map({ $0.at - $0.position / rate }).min(), let newest = steps.last else { return false }
            return newest.at - newest.position / rate - earliest > newest.slack + grace
        }

        /// 这些格按 `rate` 对不对得上;对得上时交出按它折回的歌内 0 秒时刻(最近 `phaseSteps` 格里最早的)。
        public static func start(of steps: [Step], rate: Double, grace: Double = 0) -> Double? {
            let starts = steps.map { $0.at - $0.position / rate }
            guard let earliest = starts.min(), !lags(steps, rate: rate, grace: grace) else { return nil }
            let late = zip(starts, steps).filter { $0 - earliest > $1.slack + grace }.count
            guard late <= steps.count / 8 else { return nil }
            return starts.suffix(phaseSteps).min()
        }

        /// 1 倍对得上就是 1 倍,否则取对得上的最慢一档;哪一档都对不上为 nil。
        public static func measure(_ steps: [Step]) -> (rate: Double, start: Double)? {
            if let start = start(of: steps, rate: 1) { return (1, start) }
            return slowest(steps)
        }

        /// 对得上的最慢一档;哪一档都对不上为 nil。
        public static func slowest(_ steps: [Step]) -> (rate: Double, start: Double)? {
            for rate in grid {
                if let start = start(of: steps, rate: rate) { return (rate, start) }
            }
            return nil
        }

        /// 变速上下文里下一格最晚该到的时刻:过了它还没来,就是速度调慢了、或者卡住了(`expire`)。当它是 1 倍时(归 `Clock` 算)、
        /// 已经按最慢一档走时为 nil。
        public var overdueAt: Double? {
            guard let mark else { return nil }
            if let rate { return start + (mark.position + 1) / rate + Self.jitter }
            guard offUnit, let pace, pace > Self.grid[0] else { return nil }
            return mark.at + 1 / pace + Self.jitter
        }

        /// 下一格逾期了:进变速上下文,量出来的速度、步速和攒下的格都不要了(读数落到最慢一档),等后面的格重新量。
        public mutating func expire() {
            steps = []
            slowDown()
        }

        /// 这一拍的位置和速度;照 `Clock` 原来的算(1 倍)时 nil。量出速度的按那条线走;变速上下文里没量出的,从最近一帧的整秒起
        /// 按步速走;下一格逾期了按最慢一档走。都不超过最近一帧的下一个整秒(下一格没到,位置就还没过它)。
        public func reading(at now: Double) -> (position: Double, rate: Double)? {
            guard offUnit, let mark else { return nil }
            let inTime = overdueAt.map { now <= $0 } ?? true
            if let rate, inTime { return (max(0, min(rate * (now - start), mark.position + 1)), rate) }
            let pace = (rate == nil && inTime ? pace : nil) ?? Self.grid[0]
            return (min(mark.position + pace * max(0, now - mark.at), mark.position + 1), pace)
        }
    }

    /// 按一帧帧的整秒位置夹出这一段连续播放的开播时刻。
    ///
    /// 位置是向下取整的秒数,所以每一帧的「到达时刻 − 位置」都不早于真开播时刻;取这一段里最小的那个(`startBound`)当上界。
    /// 这一首头一回从 0 秒翻成在放的那一帧(加载完)、和紧跟上一帧走了一秒的帧,离真值不到 0.2 秒,算夹准了(`settled`);暂停后恢复、跳转后的
    /// 第一帧落在一秒里的哪儿不知道,上界可能晚到 1 秒,等下一个整秒帧再夹准。
    /// 帧会晚近一秒的版本(`ticks`)另有一套:一格晚到不当走慢,到点没来先问(`askAt`),问过还没动才算(`overdueAt`);
    /// 夹没夹准看这一格的到达时刻知道到多大范围以内(`pinnedSecs`),没夹准就一路问到下一格。问一次还会让它那一秒从此刻重新数,
    /// 所以 1 倍时问过之后的帧都贴着整秒来,用不着一直密问。
    /// 倍速不是 1 时位置走得比时钟快或慢,上界跟着每帧挪,按它算的读数是锯齿状的,走慢时还会超前;`tempo` 在变速上下文里时
    /// 读数改按它算,它确认回到 1 倍的那一格把上界重夹到那一段上(`unitSince`)。
    /// 纯数据,selftest 覆盖。见 02 章决策 419。
    public struct Clock: Equatable, Sendable {
        /// 系统那份的开播时刻比上界晚出这么多,就是它晚了(上界不会早于真值)。
        public static let lateSlack: Double = 0.15
        /// 夹准后,系统那份的开播时刻比上界早出这么多就不采信(开播那一帧报早了、声音还没出来)。
        public static let settledEarlySlack: Double = 0.45
        /// 没夹准时放宽到一整秒多一点。
        public static let looseEarlySlack: Double = 1.2
        /// 「到达时刻 − 位置」比上界大出这么多:往回跳了、或者卡了一阵,另起一段。
        public static let stallSecs: Double = 1.05
        /// 跳了这么多秒才发「拖了进度」;小的只另起一段,不发。
        public static let seekEventSecs: Double = 2.5
        /// 在放时这么久没有新帧,这块表就不用(它在放时大约每秒一帧)。
        public static let staleSecs: Double = 3.5
        /// 按量出来的速度算的位置比系统那份(量速度这段时间里发的锚点,按同一速度推到这一拍)超前这么多,这一拍的位置就照系统那份
        /// (不早于最近一帧的整秒)。
        public static let tempoLeadSlack: Double = 0.3
        /// 帧会晚近一秒的(`Frame.ticks`):不问的话,一格最多晚这么久。
        public static let tickSecs: Double = 1.3
        /// 下一格按现在的算法该到了、过了这么久还没来就问;还没来,到后面几个时刻再各问一次。
        public static let askLateSecs: [Double] = [0.05, 0.1, 0.15]
        /// 走 1 倍时每隔这么多格,在下一格该到之前 `earlyAskSecs` 多问一次:变快了的帧不会自己早来。
        public static let earlyAskEvery = 4
        public static let earlyAskSecs: Double = 0.15
        /// 两次问至少隔这么久。
        public static let askGapSecs: Double = 0.03
        /// 不知道下一格什么时候该到时,隔这么久问一次。
        public static let askEverySecs: Double = 0.1
        /// 它答一次最快、最慢按多久算,拿最近几格的来定。
        public static let answerRange: ClosedRange<Double> = 0.1...0.25
        public static let answerSamples = 6
        public static let answerMargin: Double = 0.05
        /// 一格的到达时刻知道到这个范围以内,上界就算夹准;上界一下早出 `boundSlack`,就是之前没夹准或者变快了。
        public static let pinnedSecs: Double = 0.4
        public static let boundSlack: Double = 0.15
        /// 认成变快之后一路问这么多格。
        public static let chaseSteps = Tempo.minSteps + 4

        public private(set) var song: String?
        public private(set) var playing = false
        public private(set) var startBound: Double?
        public private(set) var settled = false
        /// 上界是从变速回到 1 倍时重夹的:量那一段用的最早一格的时刻。系统那份更早的锚点是变速时发的,不采信。
        public private(set) var unitSince: Double?
        /// 这一首放起来过没有。
        public private(set) var played = false
        public private(set) var heldPosition: Double = 0
        public private(set) var lastPosition: Double = 0
        public private(set) var lastAt: Double = 0
        public private(set) var tempo = Tempo()
        /// 帧会晚近一秒(`Frame.ticks`):晚到的不当走慢,要问过才算。
        public private(set) var ticks = false
        /// 上界夹得不够准,得一路问到下一格来。只在 `ticks` 时有用。
        public private(set) var loose = false
        /// 上界比 `chasedFrom` 早出 `boundSlack`(变快了):接下来这么多格也一路问,好攒够量速度的格。只在 `ticks` 时有用。
        public private(set) var chase = 0
        /// 夹准时、或者上一次认成变快时的上界。
        private var chasedFrom: Double = 0
        /// 上界来自加载完翻成在放的那一帧:它是当场推的,比系统那份开播锚点准。只在 `ticks` 时有用。
        public private(set) var witnessed = false
        /// 位置走到最近这一格之后问过的时刻,从早到晚。
        public private(set) var asks: [Double] = []
        /// 最近一次看到位置还是这一格的时刻(这一格自己来的那一刻起)。
        private var seenAt: Double = 0
        /// 最近几格从问到答用了多久;没问就准时来了的按最快算。一开始、和刚认成走慢时按最慢算。
        private var answers: [Double] = [Clock.answerRange.upperBound]
        /// 问过之后这么久没有新的一格,就是那一刻还没走到。
        public var answerSecs: Double { min(max((answers.max() ?? 0) + Self.answerMargin, Self.answerRange.lowerBound), Self.answerRange.upperBound) }

        public init() {}

        /// 一帧进来(`at`:到达时刻,1970 秒),返回要发的事件(没有为 nil)。
        public mutating func handle(_ frame: Frame, at now: Double) -> Event? {
            let pace = tempo.effective
            let event = step(frame, at: now)
            if tempo.offUnit, tempo.rate == nil { answers = [Self.answerRange.upperBound] }
            return event ?? (tempo.effective != pace ? .rateChanged : nil)
        }

        private mutating func step(_ frame: Frame, at now: Double) -> Event? {
            ticks = frame.ticks
            /// 这一刻位置还没走到这一帧;帧准时的不用(nil)。
            var after = ticks ? max(now - Self.tickSecs, seenAt, asks.last { now - $0 > answerSecs } ?? 0) : nil
            // 按 1 倍该到的时候自己来的一格:跟准时的帧一样看。
            if ticks, settled, !tempo.offUnit, asks.isEmpty, let known = startBound,
               abs(now - frame.position - known) <= Tempo.askSlack { after = max(after ?? 0, now - Tempo.jitter) }
            let pinned = after.map { now - $0 <= Self.pinnedSecs } ?? false
            defer {
                if frame.position != lastPosition || !frame.playing {
                    chase = frame.playing ? max(0, chase - 1) : 0
                    asks = []
                }
                if loose || chasedFrom < startBound ?? 0 { chasedFrom = startBound ?? 0 }
                lastPosition = frame.position
                lastAt = now
                seenAt = now
            }
            let bound = now - frame.position
            guard frame.song == song else {
                let first = song == nil
                song = frame.song
                playing = frame.playing
                startBound = frame.playing ? bound : nil
                settled = false
                loose = true
                witnessed = false
                unitSince = nil
                played = frame.playing
                heldPosition = frame.position
                tempo.reset()
                if frame.playing { tempo.observe(position: frame.position, at: now) }
                return first ? nil : .trackChanged
            }
            guard frame.playing else {
                let paced = tempo.reading(at: now)?.position
                tempo.reset()
                if playing {
                    playing = false
                    heldPosition = (paced ?? startBound.map { now - $0 })
                        .map { min(max($0, frame.position), frame.position + 1) } ?? frame.position
                    startBound = nil
                    settled = false
                    unitSince = nil
                    return .playState(playing: false)
                }
                guard frame.position != lastPosition else { return nil }
                heldPosition = frame.position
                return .seeked
            }
            guard playing, let known = startBound else {
                playing = true
                startBound = bound
                settled = frame.position == 0 && lastPosition == 0 && !played
                loose = !settled
                witnessed = settled
                unitSince = nil
                played = true
                tempo.observe(position: frame.position, at: now)
                return .playState(playing: true)
            }
            if let unit = tempo.observe(position: frame.position, at: now, after: after) {
                startBound = unit.start
                settled = true
                loose = false
                witnessed = false
                unitSince = unit.since
                return nil
            }
            if ticks, settled, !tempo.offUnit || tempo.rate != nil, frame.position == lastPosition + 1 {
                let due = tempo.rate.map { tempo.start + frame.position / $0 } ?? known + frame.position
                answers = answers.suffix(Self.answerSamples - 1) + [asks.first { $0 >= due }.map { now - $0 } ?? 0]
            }
            let jump = bound - known
            if ticks, !loose, bound < chasedFrom - Self.boundSlack {
                chase = Self.chaseSteps
                chasedFrom = bound
            }
            let stalled = jump > Self.stallSecs && (after.map { $0 - frame.position - known > Self.boundSlack } ?? true)
            if frame.position < lastPosition || stalled {
                startBound = bound
                settled = false
                loose = true
                witnessed = false
                unitSince = nil
                return frame.position < lastPosition || jump > Self.seekEventSecs ? .seeked : nil
            }
            if jump < -(settled ? Self.settledEarlySlack : Self.stallSecs) {
                startBound = bound
                settled = false
                loose = true
                witnessed = false
                unitSince = nil
                return jump < -Self.seekEventSecs ? .seeked : nil
            }
            if ticks {
                if pinned, frame.position != lastPosition {
                    settled = true
                    loose = false
                }
            } else if frame.position == lastPosition + 1, (0.7...1.4).contains(now - lastAt) {
                settled = true
            }
            startBound = min(known, bound)
            return nil
        }

        /// 系统会话报的这一首(`song`:`Frame.song(title:artist:)`)、在不在放、按它的锚点倒推的开播时刻(没有位置为 nil)、
        /// 那份锚点的时刻(`systemAt`,不知道为 nil),该怎么用。
        public func reading(song systemSong: String, systemPlaying: Bool, systemStart: Double?, systemAt: Double? = nil,
                            now: Double) -> Reading {
            guard systemSong == song, systemPlaying else { return .system }
            guard playing else { return .waiting(position: heldPosition) }
            guard let known = startBound, now - lastAt <= Self.staleSecs else { return .system }
            if let paced = tempo.reading(at: now) {
                let anchored = systemAnchored(rate: paced.rate, systemStart: systemStart, systemAt: systemAt, now: now)
                let leads = anchored.map { paced.position - $0 > Self.tempoLeadSlack } ?? false
                return .tempo(position: leads ? max(lastPosition, anchored ?? 0) : paced.position, rate: paced.rate)
            }
            let current = unitSince.map { since in systemAt.map { $0 >= since } ?? false } ?? true
            let early = !settled ? Self.looseEarlySlack : ticks && witnessed ? Self.lateSlack : Self.settledEarlySlack
            if current, let systemStart, systemStart <= known + Self.lateSlack, systemStart >= known - early {
                return .system
            }
            return .clock(position: max(0, now - known))
        }

        /// 系统那份锚点按 `rate` 推到这一拍的位置。只认量速度这段时间里发的(它倍速时每偏出 1 秒重发一份,位置带小数);
        /// 更早的是别的速度下发的,为 nil。
        private func systemAnchored(rate: Double, systemStart: Double?, systemAt: Double?, now: Double) -> Double? {
            guard let systemStart, let systemAt, let first = tempo.steps.first, systemAt >= first.at, systemAt <= now else { return nil }
            return systemAt - systemStart + rate * (now - systemAt)
        }

        /// 在放时下一帧最晚该到的时刻:过了它还没来,就是走慢了或者卡住了(`expire`)。变速上下文照 `Tempo.overdueAt`;
        /// 当它是 1 倍时按上界算。没在放、没有可逾期的为 nil。帧会晚近一秒的(`ticks`):该到之后问过两次没动才算,没问过的等满 `tickSecs`。
        public var overdueAt: Double? {
            guard playing, let known = startBound else { return nil }
            guard let due = tempo.offUnit ? tempo.overdueAt : known + lastPosition + 1 + Tempo.jitter else { return nil }
            guard ticks else { return tempo.offUnit ? due : due + Tempo.unitGrace }
            let expected = due - Tempo.jitter
            let late = asks.filter { $0 >= expected + Tempo.askSlack }.prefix(2)
            guard late.count == 2, let asked = late.last else { return expected + Self.tickSecs }
            return max(due, asked + answerSecs)
        }

        /// 下一次该问它位置走到哪了的时刻(问 = 发一条什么都不改的命令,它当场看一次位置,走过了整秒就推一帧);不用问为 nil。
        /// 上界夹准了、是 1 倍:下一格晚了才问,每 `earlyAskEvery` 格提前问一次。没夹准、变快了、在量速度:隔 `askEverySecs` 一路问到
        /// 下一格来。量出速度的:下一格该到之前问一次、之后没来再问。
        public var askAt: Double? {
            guard ticks, playing, let known = startBound else { return nil }
            let last = max(lastAt, asks.last ?? 0)
            guard last - lastAt <= Self.staleSecs else { return nil }
            let offsets: [Double]
            let expected: Double
            if tempo.offUnit {
                guard let rate = tempo.rate else { return last + Self.askEverySecs }
                expected = tempo.start + (lastPosition + 1) / rate
                offsets = [-Self.earlyAskSecs] + Self.askLateSecs
            } else {
                guard !loose, chase == 0 else { return last + Self.askEverySecs }
                expected = known + lastPosition + 1
                let early = Int(lastPosition) % Self.earlyAskEvery == 0
                offsets = (early ? [-Self.earlyAskSecs] : []) + Self.askLateSecs
            }
            return offsets.map { expected + $0 }.first { $0 > last + Self.askGapSecs }
        }

        /// 问了一次。
        public mutating func asked(at now: Double) { asks.append(now) }

        /// 到了 `overdueAt` 还没有新帧时调:读数落到从最近一帧的整秒起按最慢一档走。返回要发的事件;还没逾期、这块表已经
        /// 不用了(`staleSecs`)为 nil。
        public mutating func expire(at now: Double) -> Event? {
            guard let due = overdueAt, now >= due, now - lastAt <= Self.staleSecs else { return nil }
            tempo.expire()
            return .rateChanged
        }
    }

    /// 循环档 + 随机 → 播放模式,换算同 Kaset(单曲循环优先,其次随机)。
    public static func playbackMode(of frame: Frame) -> MusicPlaybackController.MusicPlaybackMode? {
        MusicPlaybackController.kasetPlaybackMode(shuffling: frame.shuffle, repeating: frame.repeatMode)
    }

    /// 换到某一档要发的命令,和发完应该读到的两项。语义同 Kaset:随机和循环互斥,「列表」「随机」只把单曲循环关掉,
    /// 列表循环开着就留着。随机只有切换命令,现在不是要的那样才发。纯函数,selftest 覆盖。
    public static func modeCommands(from frame: Frame, to target: MusicPlaybackController.MusicPlaybackMode)
        -> (commands: [String], shuffle: Bool, repeatMode: String) {
        let wantShuffle = target == .shuffle
        let wantRepeat: String
        switch target {
        case .list, .shuffle: wantRepeat = frame.repeatMode == "one" ? "off" : frame.repeatMode
        case .repeatAll: wantRepeat = "all"
        case .repeatOne: wantRepeat = "one"
        }
        var commands: [String] = []
        if frame.repeatMode != wantRepeat { commands.append(#"{"cmd":"repeat","value":"\#(wantRepeat)"}"#) }
        if frame.shuffle != wantShuffle { commands.append(#"{"cmd":"shuffle"}"#) }
        return (commands, wantShuffle, wantRepeat)
    }

    /// 设置页那一行的三种状态:没开、开了连不上(多半是 ytm-rs 没开着)、连着。
    public enum Link: Equatable, Sendable { case off, unreachable, connected }

    /// ytm-rs 存设置的文件;遥控接口开没开是其中 `remote_enabled` 那一格。
    static let settingsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ytm-rs/app.ron")

    /// 设置文件的原文里遥控接口是不是开着。它存盘比界面上拨开关晚,所以只拿来分「没开」和「开了连不上」。纯函数,selftest 覆盖。
    public static func enabled(inSettings text: String?) -> Bool {
        text?.contains(#""remote_enabled": "1""#) == true
    }

    /// 连不上时隔多久再试。
    public static let retrySecs: TimeInterval = 5
    /// 隔多久探一次连接还活着没有(它没在放时不推帧)。
    public static let pingSecs: TimeInterval = 20
    /// 发了命令等它推回新快照的上限。
    public static let writeWaitSecs: TimeInterval = 1.5
    /// 问它位置走到哪了用的命令:从队列里去掉一首不存在的歌,它什么都不改,只当场走一帧。
    public static let askCommand = #"{"cmd":"remove","value":4294967295,"id":"lyrimuse"}"#
    /// 过了 `Clock.overdueAt` 再等这么久才查逾期(帧和定时器同时到时让帧先进)。
    public static let overdueMarginSecs: TimeInterval = 0.02

    private let state = NSCondition()
    /// 换模式一次只做一个:随机只有切换命令,两次同时按同一帧算会切两回。
    private let modeGate = NSLock()
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var opened = false
    private var lastAttempt: Date?
    private var lastPing: Date?
    private var clock = Clock()
    /// 每来一帧、每问一次加一;排着的检查见它变了就作废。
    private var checkToken = 0
    private var askCount = 0
    private var latest: Frame?
    private var lastVideo: (trackKey: String, videoID: String)?
    private var lastReading: String?
    private var lastReadingLogged: (song: String, at: Date)?
    private var loggedPodcast: String?
    private var settingsModified: Date?
    private var settingsEnabled = false
    private var onEvent: (@Sendable (Event) -> Void)?

    /// 有事件时叫谁(只留一个)。回调在后台队列上。
    public func setEventHandler(_ handler: (@Sendable (Event) -> Void)?) {
        state.lock()
        onEvent = handler
        state.unlock()
    }

    /// 每拍调:`wanted` = 该连着(设置认 ytm-rs、它开着、这条腿没被拔)。不该连时连着的断开。
    public func keepAlive(wanted: Bool) {
        state.lock()
        defer { state.unlock() }
        guard wanted, !SourceKnockout.isOut(.ytmRsRemote) else {
            if task != nil {
                task?.cancel(with: .goingAway, reason: nil)
                resetLocked()
            }
            return
        }
        let now = Date()
        if let task {
            guard opened, now.timeIntervalSince(lastPing ?? .distantPast) >= Self.pingSecs else { return }
            lastPing = now
            task.sendPing { [weak self] error in
                guard let self, error != nil else { return }
                self.dropped(task)
            }
            return
        }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < Self.retrySecs { return }
        lastAttempt = now
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: Self.endpoint)
        self.session = session
        self.task = task
        task.resume()
        receive(task)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                self.state.lock()
                let mine = task === self.task
                var event: Event?
                if mine, let frame = text.flatMap(Self.frame(from:)) {
                    event = self.clock.handle(frame, at: Date().timeIntervalSince1970)
                    if event == .rateChanged {
                        logger.notice("ytm-rs remote: tempo \(self.clock.tempo.effective ?? 1, format: .fixed(precision: 2), privacy: .public)x")
                    }
                    self.scheduleCheckLocked()
                    self.latest = frame
                    self.state.broadcast()
                }
                let handler = self.onEvent
                self.state.unlock()
                guard mine else { return }
                if let event { handler?(event) }
                self.receive(task)
            case .failure:
                self.dropped(task)
            }
        }
    }

    /// 排下一次检查:该问位置了(`Clock.askAt`)就问;到 `Clock.overdueAt` 还没有新帧,读数就落到最慢一档、发事件让播放源立刻补查
    /// (不然它照旧速度外推到下一拍)。没有界面在用位置时不问,量着速度的照问(写给引擎的位置按它推)。
    /// `after`:只排这一刻之后的(检查自己续排时给当下,已经过点、不会再有结果的不反复排)。
    private func scheduleCheckLocked(after floor: Double = 0) {
        checkToken &+= 1
        let ask = PlayheadSliderAudience.isAway && !clock.tempo.offUnit ? nil : clock.askAt
        let overdue = clock.overdueAt.map { $0 + Self.overdueMarginSecs }
        guard let due = [ask, overdue].compactMap({ $0 }).filter({ $0 > floor }).min() else { return }
        let token = checkToken
        let delay = max(0, due - Date().timeIntervalSince1970)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in self?.check(token) }
    }

    private func check(_ token: Int) {
        state.lock()
        guard token == checkToken else {
            state.unlock()
            return
        }
        let now = Date().timeIntervalSince1970
        let event = clock.expire(at: now)
        if event == nil, let ask = clock.askAt, now >= ask, let task {
            clock.asked(at: now)
            askCount += 1
            task.send(.string(Self.askCommand)) { _ in }
        }
        scheduleCheckLocked(after: now)
        let handler = onEvent
        state.unlock()
        guard let event else { return }
        logger.notice("ytm-rs remote: next frame overdue, pacing from the last one")
        handler?(event)
    }

    private func dropped(_ task: URLSessionWebSocketTask) {
        state.lock()
        let mine = task === self.task
        let wasOpen = opened
        if mine { resetLocked() }
        state.unlock()
        if mine, wasOpen { logger.notice("ytm-rs remote: closed") }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        state.lock()
        let mine = webSocketTask === task
        if mine {
            opened = true
            lastPing = Date()
        }
        state.unlock()
        if mine { logger.notice("ytm-rs remote: connected") }
    }

    private func resetLocked() {
        task = nil
        session?.invalidateAndCancel()
        session = nil
        opened = false
        clock = Clock()
        checkToken &+= 1
        latest = nil
        lastVideo = nil
        lastReading = nil
        lastReadingLogged = nil
        state.broadcast()
    }

    /// 最近一帧;没连上为 nil。
    public func frame() -> Frame? {
        state.lock()
        defer { state.unlock() }
        return latest
    }

    /// 系统会话这份该怎么用(`Clock.reading`),顺带记下这一首的 videoId(封面地址里有才有)。`anchor` 是系统那份原始的锚点
    /// (位置、发出的时刻,`YtmRsSessionAnchor.latestAnchor`):有就按它倒推开播时刻、当锚点时刻;没有才按 `elapsed` 在
    /// `capturedAt`(没有为 `now`)那一刻倒推,这时不知道锚点是什么时候发的。快照里的位置是按 1 倍推到读的那一刻的,
    /// 拿读的时刻当锚点时刻,倍速时会把 1 倍外推值当成刚发的锚点、护栏把按速度算的位置拽回 1 倍。
    public func reading(trackKey: String, title: String?, artist: String?, playing: Bool, elapsed: Double?, capturedAt: Date?,
                        anchor: (elapsed: Double, at: Date)? = nil, now: Date = Date()) -> Reading {
        state.lock()
        defer { state.unlock() }
        guard let frame = latest else { return .system }
        let song = Frame.song(title: title, artist: artist)
        if song == frame.song, let id = Self.videoID(fromCoverURL: frame.coverURL) {
            lastVideo = (trackKey, id)
        } else if lastVideo?.trackKey != trackKey {
            lastVideo = nil
        }
        let anchor = elapsed == nil ? nil : anchor
        let start = anchor.map { $0.at.timeIntervalSince1970 - $0.elapsed }
            ?? elapsed.map { (capturedAt ?? now).timeIntervalSince1970 - $0 }
        let systemAt = anchor?.at.timeIntervalSince1970 ?? (elapsed == nil ? nil : capturedAt?.timeIntervalSince1970)
        let reading = clock.reading(song: song, systemPlaying: playing, systemStart: start, systemAt: systemAt,
                                    now: now.timeIntervalSince1970)
        let label: String
        switch reading {
        case .system: label = "system"
        case .waiting: label = "waiting"
        case .clock: label = "clock"
        case .tempo: label = "tempo"
        }
        if label != lastReading {
            lastReading = label
            // 倍速不是 1、还没量出速度时两种读数来回换,同一首 30 秒里只记一行。
            if lastReadingLogged?.song != song || now.timeIntervalSince(lastReadingLogged?.at ?? .distantPast) >= 30 {
                lastReadingLogged = (song, now)
                logger.notice("ytm-rs remote: position from \(label, privacy: .public)")
            }
        }
        return reading
    }

    /// 这一首(`trackKey`)的 videoId;封面地址里没有、或记的不是这一首时 nil。
    public func videoID(forTrackKey trackKey: String) -> String? {
        state.lock()
        defer { state.unlock() }
        return lastVideo?.trackKey == trackKey ? lastVideo?.videoID : nil
    }

    /// 这一首这一拍不当歌报:这一帧的封面带 videoId 的(视频、播客单集)按 YouTube Music 登记的类型认,播客单集和还没问出
    /// 结论的都不报(`KasetVideoKind`,问不成当不是)。没连上、不是同一首、封面里没有 videoId 的照常报。
    public func withholds(title: String?, artist: String?) -> Bool {
        state.lock()
        let frame = latest
        state.unlock()
        guard let frame, frame.song == Frame.song(title: title, artist: artist),
              let id = Self.videoID(fromCoverURL: frame.coverURL) else { return false }
        let verdict = KasetVideoKind.verdict(for: id)
        if verdict == .podcastEpisode {
            state.lock()
            let first = loggedPodcast != id
            loggedPodcast = id
            state.unlock()
            if first { logger.notice("ytm-rs remote: \(id, privacy: .public) is a podcast episode, not reported") }
        }
        return verdict != .notPodcast
    }

    public func liked() -> Bool? { frame()?.liked }

    /// 设成喜欢 / 不喜欢,等它推回的快照对上才算成。没登录时它不理这条命令,算没生效。会等到 `writeWaitSecs`,别在主线程调。
    /// `shown` 是点的时候屏上那一首:这条命令只认「此刻在放的」,快照里已经换了歌就不发,等的时候换了歌不算数。
    public func setLiked(_ value: Bool, shown: PlaybackStateFile.Tags?) -> FavoriteWriteResult {
        func stillSame(_ frame: Frame) -> Bool {
            FavoriteTrackCheck.matches(shown: shown, title: frame.title, artist: frame.artist, player: .ytmRs)
        }
        guard let frame = frame() else { return .ignored }
        guard stillSame(frame) else { return .skipped }
        if write([#"{"cmd":"like","value":\#(value)}"#], until: { !stillSame($0) || $0.liked == value }),
           let after = self.frame() {
            return stillSame(after) ? FavoriteWriteResult(landed: after.liked == value) : .skipped
        }
        return .ignored
    }

    public func playbackMode() -> MusicPlaybackController.PlaybackModeState? {
        guard let frame = frame(), let mode = Self.playbackMode(of: frame) else { return nil }
        return .init(mode: mode, options: .all)
    }

    public func setPlaybackMode(_ mode: MusicPlaybackController.MusicPlaybackMode) -> Bool {
        modeGate.lock()
        defer { modeGate.unlock() }
        guard let frame = frame() else { return false }
        let plan = Self.modeCommands(from: frame, to: mode)
        return write(plan.commands) { $0.shuffle == plan.shuffle && $0.repeatMode == plan.repeatMode }
    }

    /// 音量 0~100。
    public func volume() -> Int? {
        frame().map { Int(($0.volume * 100).rounded()) }
    }

    public func setVolume(_ percent: Int) -> Bool {
        let value = Double(max(0, min(100, percent))) / 100
        return write([#"{"cmd":"set_volume","value":\#(value)}"#]) { abs($0.volume - value) < 0.006 }
    }

    /// 发几条命令,等到最近一帧满足 `done`。已经满足就不发。
    private func write(_ commands: [String], until done: (Frame) -> Bool) -> Bool {
        state.lock()
        defer { state.unlock() }
        guard let task, opened, let frame = latest else { return false }
        if done(frame) { return true }
        for command in commands {
            task.send(.string(command)) { _ in }
        }
        let deadline = Date().addingTimeInterval(Self.writeWaitSecs)
        while task === self.task, let frame = latest, !done(frame) {
            guard state.wait(until: deadline) else { break }
        }
        return task === self.task && latest.map(done) == true
    }

    /// 设置页那一行画哪种状态。连着就是连着;没连上时看它设置文件里开没开(按修改时间缓存)。
    public func link() -> Link {
        let modified = FileIO.modificationDate(Self.settingsURL)
        state.lock()
        defer { state.unlock() }
        if opened { return .connected }
        if modified != settingsModified {
            settingsModified = modified
            settingsEnabled = modified != nil
                && Self.enabled(inSettings: FileIO.read(Self.settingsURL).flatMap { String(data: $0, encoding: .utf8) })
        }
        return settingsEnabled ? .unreachable : .off
    }

    /// 给 `debug/state` 看的现状。
    public var debugState: [String: Any] {
        state.lock()
        defer { state.unlock() }
        var out: [String: Any] = ["connected": opened]
        guard let frame = latest else { return out }
        out["title"] = frame.title
        out["artist"] = frame.artist
        out["playing"] = frame.playing
        out["liked"] = frame.liked
        out["repeat"] = frame.repeatMode
        out["shuffle"] = frame.shuffle
        out["volume"] = frame.volume
        out["position"] = frame.position
        out["settled"] = clock.settled
        out["ticks"] = clock.ticks
        out["asks"] = askCount
        if let bound = clock.startBound { out["startBound"] = bound }
        if let rate = clock.tempo.rate { out["tempoRate"] = rate }
        if let pace = clock.tempo.effective { out["tempoPace"] = pace }
        out["tempoSteps"] = clock.tempo.steps.count
        if let lastReading { out["reading"] = lastReading }
        if let id = Self.videoID(fromCoverURL: frame.coverURL) { out["videoID"] = id }
        return out
    }
}
