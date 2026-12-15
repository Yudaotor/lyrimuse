import Foundation

// 进度外推:锚点(progressMs)不会每一拍都刷新,真实位置 = progressMs + 锚点年龄(ms) * rate,
// 不限龄,夹在 [0, durationMs]。durationMs 为 0 表示总时长未知,只限制下界。
public struct ProgressAnchor {
    public let durationMs: Int
    public let progressMs: Int
    public let rate: Double
    public let progressTs: Int?   // 服务器锚点的 epoch 毫秒;没有 ageMs 时的兜底基准
    public let baseAgeMs: Int?    // 服务器算好的锚点年龄(Cloudflare 时钟,不受本机时钟偏差影响)
    public let fetchedAt: Date    // 本机收到这份数据的时刻
    /// 暂停类通知先到、把外推冻在那一刻(rate 0),下一次轮询才知道是不是真停了。rate 0 本身不能当这个信号:
    /// 播放器没报速率时锚点也是 0,别处都按 1 倍速算。
    public let isFrozen: Bool

    public init(durationMs: Int, progressMs: Int, rate: Double, progressTs: Int?, baseAgeMs: Int?, fetchedAt: Date,
                isFrozen: Bool = false) {
        self.durationMs = durationMs
        self.progressMs = progressMs
        self.rate = rate
        self.progressTs = progressTs
        self.baseAgeMs = baseAgeMs
        self.fetchedAt = fetchedAt
        self.isFrozen = isFrozen
    }

    // from(_ state: NowPlayingState, fetchedAt:) 工厂方法已删:它与
    // NowPlayingState/NowPlayingClient 是远程模式的遗留,全仓零调用方,一起清掉。
    // 本地模式的锚点由 LocalPlaybackSource 直接用 memberwise init 构造。

    public func extrapolatedPositionMs(now: Date = Date()) -> Int {
        let position = unclampedPositionMs(now: now)
        return Int(durationMs == 0 ? position : min(Double(durationMs), position))
    }

    /// 外推出的位置,只夹住 0、不按锚点时长截;按哪个总时长截由调用方定(`shownPositionMs`)。
    fileprivate func unclampedPositionMs(now: Date) -> Double {
        let ageMs: Double
        if let base = baseAgeMs {
            // 服务器锚点年龄 + 本设备收到后走过的相对时间——只用本机时钟的相对差,
            // 不看绝对时钟,消除跨设备时钟偏差。
            ageMs = Double(base) + now.timeIntervalSince(fetchedAt) * 1000
        } else if let ts = progressTs {
            // 没有 ageMs(比如 LB 直连兜底)才退回本机绝对时钟跟服务器时间戳比较。
            ageMs = now.timeIntervalSince1970 * 1000 - Double(ts)
        } else {
            ageMs = 0
        }
        var pos = Double(progressMs)
        if rate > 0, ageMs > 0 {
            pos += ageMs * rate
        }
        return max(0, pos)
    }
}

extension ProgressAnchor {
    /// 同一首歌两版混音(立体声 / 空间音频)的时长差的上限,超过就不是同一份录音。
    public static let spatialDurationMaxSecs: Double = 15

    /// 界面上的总时长(进度条的分母、剩余时间、拖进度换算):有在放那一版的时长(`currentDurationMs`)就用它,没有才用锚点
    /// 自带的。锚点的 `durationMs` 是快照里的时长,Apple Music 放空间音频版时那是目录里立体声版的(08 章决策 54)。
    /// 两者差出空间音频那个区间(`spatialDurationMaxSecs`)就不是同一份录音(换歌那一拍两样先后到),
    /// 用锚点自带的、跟外推的位置配套(05 章决策 89)。没锚点时只看在放那一版的;都拿不到是 nil。见 05 章决策 186。
    public static func shownDurationMs(anchor: ProgressAnchor?, playingDurationMs: Int?) -> Int? {
        let playing = playingDurationMs.flatMap { $0 > 0 ? $0 : nil }
        guard let anchor, anchor.durationMs > 0 else { return playing }
        guard let playing,
              Double(abs(playing - anchor.durationMs)) <= spatialDurationMaxSecs * 1000 else { return anchor.durationMs }
        return playing
    }

    /// 界面上的播放位置:从锚点外推,只按 `shownDurationMs` 那个分母截一次。在放那一版比锚点时长长时不能先按锚点时长截,
    /// 否则进度在锚点时长处停住、走不到头。见 05 章决策 194。
    public func shownPositionMs(now: Date = Date(), playingDurationMs: Int?) -> Int {
        guard let total = Self.shownDurationMs(anchor: self, playingDurationMs: playingDurationMs) else {
            return extrapolatedPositionMs(now: now)
        }
        return Int(min(Double(total), unclampedPositionMs(now: now)))
    }
}
