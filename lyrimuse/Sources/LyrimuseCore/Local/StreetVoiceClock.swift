import Foundation
import os

private let streetVoiceClockLogger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "local")

/// 街声(StreetVoice 中国版)不报时长时的位置表。它播放中不重发锚点,开播连发好几份锚点(准的只有一份),
/// 换歌第一帧带着上一首的进度,Lyrimuse 自己发的跳转也不回帧。每份读数按「读数时刻 − 位置」推出起点,
/// 起点或锚点值变了就是播放器新发了一份锚点;这里挑出该采用的那份,其余的照旧按已采用的起点外推。
/// 只给 `LocalPlaybackSource` 里街声无时长那一支用,别的播放器不过这里。取值与实测见 02 章决策 369。
struct StreetVoiceClock {
    /// 开播那份锚点之后补发的 `elapsed == 0` 锚点比真起点晚的量;紧跟旧进度读数或换歌后暂停中的 0 帧、离换歌帧 `openingWindowSecs` 以内、又不在补发间隔里的那份 0 帧同样按它扣。
    static let openingRepeatLagSecs = 0.35
    /// 补发那份跟前一份锚点的间隔落在这个区间里才算补发(实测 0.52~0.57 秒)。
    static let openingRepeatGapSecs: ClosedRange<Double> = 0.3...1.0
    /// 采用过补发那份之后,位置在这以内再来的 `elapsed == 0` 锚点不采用(只会更晚,实测迟到到 3.8 秒)。
    static let openingWindowSecs = 5.0
    /// 放歌中自己发的跳转,它真落到目标位置比发出晚的量。
    static let seekLandLagSecs = 0.18
    /// 换歌第一帧的锚点值跟上一首推到同一时刻的位置差在这以内,算带过来的旧进度。
    static let carryToleranceSecs = 1.0
    /// 锚点值差在这以内算同一个值。
    static let sameElapsedSecs = 0.05
    /// 换歌前最后一拍离现在这么近才算一直在看着它放,头一份读数是 0 秒时才当漏了带旧进度的那一帧。
    static let missedCarryMaxGapSecs = 6.0
    /// 同一份锚点推出的起点抖动在这以内。
    static let sameStartSecs = 0.1

    private(set) var key: String?
    /// 当前采用的起点:位置 0 对应的墙钟时刻。
    private var startAt: Date?
    /// 最近一份播放中见到的锚点(锚点值、锚点时刻)。
    private var lastAnchor: (elapsed: Double, at: Date)?
    /// 最近一份读数(播放或暂停)的原始锚点值,自己跳转时记成「跳转前那份」。
    private var lastRaw: Double?
    private var openingRepeatTaken = false
    /// 已把紧跟旧进度读数的那份 0 帧按补发扣过;之后补发间隔里再来的 0 帧照收,窗口内更晚的不追。
    private var openingAfterCarryTaken = false
    /// 换歌时头一份读到的就是 0 秒:在放时换歌的第一帧一定带着上一首的进度(见 02 章决策 465),没见到就是漏了,这份 0 帧按补发扣。
    private var missedCarry = false
    /// 换歌第一帧带过来的上一首进度;这一首后面锚点值还是它的(含加载中的暂停帧)都按位置 0 算。
    private var carryElapsed: Double?
    /// 自己发的跳转:跳转前那份锚点没换之前,位置从目标起算。`at` 为 nil = 暂停中跳的,恢复那一拍才开始走。
    private var seekHold: (anchor: Double?, target: Double, at: Date?)?
    /// 上一拍给出的位置,换歌时判旧进度用。
    private var last: (position: Double, at: Date, playing: Bool, rate: Double)?

    /// 播放中的一拍。`reported` 是按这份读数外推到 `now` 的位置,`anchorElapsed` 是原始锚点值。
    mutating func playingPosition(key: String, anchorElapsed: Double?, reported: Double, rate: Double, now: Date) -> Double {
        let raw = anchorElapsed ?? reported
        let anchorAt = now.addingTimeInterval(-(reported - raw) / rate)
        let readStart = now.addingTimeInterval(-reported / rate)
        if key != self.key {
            let watched = last.map { $0.playing && now.timeIntervalSince($0.at) < Self.missedCarryMaxGapSecs } ?? false
            switchTrack(to: key, firstElapsed: raw, anchorAt: anchorAt)
            missedCarry = watched && raw < Self.sameElapsedSecs
        }
        let afterCarry = lastRaw.map { isCarry($0) || (carryElapsed != nil && last?.playing == false && $0 < Self.sameElapsedSecs) } ?? false
        lastRaw = raw
        let isNewAnchor = lastAnchor.map {
            abs($0.elapsed - raw) > Self.sameElapsedSecs || abs($0.at.timeIntervalSince(anchorAt)) > Self.sameStartSecs
        } ?? true
        if isNewAnchor {
            if let hold = seekHold {
                streetVoiceClockLogger.notice("streetvoice clock: own seek hold released by anchor \(raw, format: .fixed(precision: 3)) (target \(hold.target, format: .fixed(precision: 3)))")
            }
            seekHold = nil
            adopt(raw: raw, anchorAt: anchorAt, readStart: readStart, rate: rate, now: now, afterCarry: afterCarry)
            lastAnchor = (raw, anchorAt)
        }
        let position: Double
        if let hold = seekHold {
            let since = hold.at ?? now
            if hold.at == nil { seekHold = (hold.anchor, hold.target, now) }
            position = hold.target + max(0, now.timeIntervalSince(since)) * rate
        } else {
            position = max(0, now.timeIntervalSince(startAt ?? readStart) * rate)
        }
        last = (position, now, true, rate)
        return position
    }

    /// 暂停中的一拍:返回该停在的位置。
    mutating func pausedPosition(key: String, anchorElapsed: Double?, reported: Double, now: Date) -> Double {
        let raw = anchorElapsed ?? reported
        if key != self.key { switchTrack(to: key, firstElapsed: raw, anchorAt: now) }
        // 漏了换歌帧、扣过那一份之后又停住的是在加载,放起来那份 0 帧才是真开播,照收。
        if missedCarry { missedCarry = false; openingRepeatTaken = false }
        lastRaw = raw
        let position: Double
        if isCarry(raw) {
            position = 0
        } else if let hold = seekHold, let anchor = hold.anchor, abs(anchor - raw) <= Self.sameElapsedSecs {
            // 放歌中跳的、暂停帧还没到:停在暂停这一刻推到的位置。
            position = hold.target + (hold.at.map { max(0, now.timeIntervalSince($0)) * (last?.rate ?? 1) } ?? 0)
            seekHold = (anchor, position, nil)
        } else {
            seekHold = nil
            position = reported
        }
        last = (position, now, false, last?.rate ?? 1)
        return position
    }

    /// Lyrimuse 自己发出一次跳转。
    mutating func noteOwnSeek(to target: Double, playing: Bool, now: Date) {
        streetVoiceClockLogger.notice("streetvoice clock: own seek to \(target, format: .fixed(precision: 3)) held (playing \(playing, privacy: .public))")
        seekHold = (lastRaw, target, playing ? now.addingTimeInterval(Self.seekLandLagSecs) : nil)
        carryElapsed = nil
        last = (target, now, playing, last?.rate ?? 1)
    }

    private func isCarry(_ raw: Double) -> Bool {
        guard let carry = carryElapsed else { return false }
        return abs(raw - carry) <= Self.sameElapsedSecs
    }

    /// `afterCarry`:这一首前一份读数(在放或暂停)还是带过来的旧进度,或者这一首带过旧进度、前一份是暂停中的 0 帧。
    private mutating func adopt(raw: Double, anchorAt: Date, readStart: Date, rate: Double, now: Date, afterCarry: Bool) {
        if isCarry(raw) {
            streetVoiceClockLogger.notice("streetvoice clock: switch frame carries previous progress \(raw, format: .fixed(precision: 3)), counted from 0")
            startAt = anchorAt
            openingRepeatTaken = false
            openingAfterCarryTaken = false
            return
        }
        let isZero = raw < Self.sameElapsedSecs
        if isZero, !openingRepeatTaken, let prev = lastAnchor,
           Self.openingRepeatGapSecs.contains(anchorAt.timeIntervalSince(prev.at)) {
            startAt = readStart.addingTimeInterval(-Self.openingRepeatLagSecs)
            openingRepeatTaken = true
            streetVoiceClockLogger.notice("streetvoice clock: repeat zero anchor after \(anchorAt.timeIntervalSince(prev.at), format: .fixed(precision: 3))s taken minus \(Self.openingRepeatLagSecs, format: .fixed(precision: 2))s")
            return
        }
        if isZero, openingRepeatTaken || openingAfterCarryTaken, let start = startAt,
           now.timeIntervalSince(start) * rate < Self.openingWindowSecs {
            streetVoiceClockLogger.notice("streetvoice clock: late zero anchor ignored at \(now.timeIntervalSince(start) * rate, format: .fixed(precision: 3))s into the track")
            return
        }
        if isZero, afterCarry, let start = startAt, now.timeIntervalSince(start) * rate < Self.openingWindowSecs {
            startAt = readStart.addingTimeInterval(-Self.openingRepeatLagSecs)
            openingAfterCarryTaken = true
            streetVoiceClockLogger.notice("streetvoice clock: zero anchor after carried-over progress taken minus \(Self.openingRepeatLagSecs, format: .fixed(precision: 2))s")
            return
        }
        if isZero, missedCarry, lastAnchor == nil {
            startAt = readStart.addingTimeInterval(-Self.openingRepeatLagSecs)
            openingRepeatTaken = true
            streetVoiceClockLogger.notice("streetvoice clock: switch frame missed, zero anchor taken minus \(Self.openingRepeatLagSecs, format: .fixed(precision: 2))s")
            return
        }
        startAt = readStart
        openingRepeatTaken = false
        openingAfterCarryTaken = false
    }

    private mutating func switchTrack(to key: String, firstElapsed raw: Double, anchorAt: Date) {
        let previous = last.map { $0.playing ? $0.position + anchorAt.timeIntervalSince($0.at) * $0.rate : $0.position }
        self.key = key
        startAt = nil
        lastAnchor = nil
        missedCarry = false
        openingRepeatTaken = false
        openingAfterCarryTaken = false
        seekHold = nil
        carryElapsed = previous.flatMap { raw > 1 && abs(raw - $0) <= Self.carryToleranceSecs ? raw : nil }
    }
}
