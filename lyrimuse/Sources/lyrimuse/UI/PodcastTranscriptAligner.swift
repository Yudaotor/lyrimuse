import AppKit
import Combine
import Foundation
import LyrimuseCore
import NaturalLanguage
import Speech
import os

/// 「文字稿跟随声音」(`AppSettings.podcastTranscriptFollowsAudio`)听声音的那一头:插了广告的 Spotify 单集,读一小段播放器的声音、
/// 本机识别成文字,跟文字稿对上之后按差多少挪时间(`TranscriptFollower`、`ApplePodcastTranscripts.show`)。
///
/// 只在 `TranscriptListeningPolicy.mode` 说要听时取声。声音只在内存里留十几秒,识别出的字用完就丢,都不写盘、不上传、不进日志。
/// 见 02 章决策 423。
@MainActor
final class PodcastTranscriptAligner: ObservableObject {
    static let shared = PodcastTranscriptAligner()

    private nonisolated static let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "transcript-align")

    /// 本机识别从 macOS 26 起才有。
    static let isSupported: Bool = {
        if #available(macOS 26.0, *) { return SpeechTranscriber.isAvailable }
        return false
    }()

    @Published private(set) var pack: TranscriptSpeechPack = .unknown
    /// 见 `TranscriptHearing.likelyDenied`。
    @Published private(set) var likelyDenied = false

    private let source = LocalPlaybackSource.shared
    private let ear = PlayerAudioEar(keepSecs: 12, label: "transcript-align")
    private var subscriptions: Set<AnyCancellable> = []
    private var timer: Timer?
    private var mode: TranscriptListeningPolicy.Mode = .off
    private var hearing = TranscriptHearing()
    /// 此刻听的是哪个播放器。
    private var listeningTo = ""
    /// 正在下的语言包和进度,换了一集、拨了开关也接着算。
    private var downloads: [String: Double] = [:]

    /// 此刻对着的那一集,换了一集或者广告总长变了就从头来。
    private var target: TranscriptAlignment.Target?
    private var follower = TranscriptFollower(inserted: 0)
    private var index: TranscriptSpeechMatch.Index?
    private var activity: [Float] = []
    private var locale: Locale?
    private var shownSegments: [TranscriptOffsetMap.Segment]?
    private var lastMoment: TranscriptPlaybackMoment?
    private var generation = 0
    private var slot = TranscriptRecognitionSlot()
    private var failures = TranscriptRecognitionFailures()
    private var recognition: Task<Void, Never>?
    private var lastRecognizedAt = Date.distantPast
    private var recognitions = 0
    private var searchingSince: Date?

    /// 识别用多长一段;响静不像了用短的,少掺进广告前的那几秒。
    private static let clipSecs = 8.0
    private static let shortClipSecs = 6.0
    private static let searchEvery = 3.0
    /// 一直找不到(长广告、识别不了的口音)时放慢。
    private static let slowSearchAfter = 180.0
    private static let slowSearchEvery = 10.0
    private static let watchEvery = 12.0

    func start() {
        guard subscriptions.isEmpty, Self.isSupported else { return }
        TranscriptAlignment.setSink { [weak self] in
            Task { @MainActor [weak self] in self?.evaluate() }
        }
        AppSettings.shared.$podcastTranscriptFollowsAudio.removeDuplicates().sink { [weak self] on in
            TranscriptAlignment.setEnabled(on)
            self?.hearing.forgetDenial()
            // 歌词窗口的提示跟着开关当场换。
            self?.source.transcriptTimingChanged()
            self?.failures.forget()
            // 从关拨到开的那一下就去要授权,别等到下一集插了广告才突然弹框。
            if on, self?.started == true { self?.ear.primeAuthorization() }
            DispatchQueue.main.async { self?.evaluate() }
        }.store(in: &subscriptions)
        started = true
        source.$anchor.map { _ in () }.merge(with: source.$isPlayingNow.removeDuplicates().map { _ in () }, LyricsAudience.changes)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard TranscriptAlignment.isEnabled else { return }
                self?.evaluate()
            }.store(in: &subscriptions)
    }

    private var started = false

    // MARK: - 该不该听

    private func position(at date: Date) -> Double? {
        guard let anchor = source.anchor else { return nil }
        let now = Date()
        return Double(anchor.extrapolatedPositionMs(now: now)) / 1000 - now.timeIntervalSince(date) * playbackRate
    }

    private var playbackRate: Double {
        guard let rate = source.anchor?.rate, rate > 0 else { return 1 }
        return rate
    }

    /// 重新判一遍该不该听、此刻显示什么。没在听的时候只由事件叫起来,不定时。
    private func evaluate() {
        let found = AppSettings.shared.podcastTranscriptFollowsAudio ? TranscriptAlignment.target(bundleID: source.lastResolvedBundleID) : nil
        let current = found.flatMap { $0.title == source.title && $0.show == source.artist ? $0 : nil }
        if current?.episodeID != target?.episodeID || current?.transcript != target?.transcript
            || abs((current?.inserted ?? 0) - (target?.inserted ?? 0)) > 1 {
            adopt(current)
        }
        // 同一集换了播放器接着放(网页版换到桌面版):原来那份声音不是它的了。
        let player = source.lastResolvedBundleID ?? "", switched = player != listeningTo
        listeningTo = player
        if switched { hearing.restart() }
        let now = Date()
        let here = position(at: now) ?? 0
        noteJump(to: here, at: now)
        var situation = TranscriptListeningPolicy.Situation()
        situation.enabled = AppSettings.shared.podcastTranscriptFollowsAudio && Self.isSupported
        situation.recognizerReady = pack == .ready && locale != nil
        situation.isPlaying = source.isPlayingNow && source.anchor != nil
        situation.hasTranscript = index != nil
        situation.insertedSecs = target?.inserted
        situation.hasAudience = LyricsAudience.isPresent
        situation.canHear = hearing.phase != .deaf
        situation.recognitionGaveUp = failures.gaveUp
        let next = TranscriptListeningPolicy.mode(situation, offset: follower.offset(at: here), heardAhead: follower.map.heardAhead(of: here))
        if next != mode {
            Self.logger.info("transcript-align: mode=\(String(describing: next), privacy: .public) position=\(here, format: .fixed(precision: 1), privacy: .public) recognitions=\(self.recognitions, privacy: .public)")
            if next == .searching { searchingSince = now }
            mode = next
            schedule()
        } else if switched {
            schedule()
        }
        // 停下之后隔一阵试的那几秒不说正在对时,听见了才说。
        source.setTranscriptAligning(mode == .searching && hearing.phase == .listening)
        if likelyDenied != hearing.likelyDenied { likelyDenied = hearing.likelyDenied }
        if situation.isPlaying || shownSegments != nil { present(at: here) }
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        switch mode {
        case .off: ear.stop()
        case .resting: ear.stop(); startTimer(every: 5)
        case .deaf: ear.stop(); startTimer(every: TranscriptHearing.checkEvery)
        case .watching, .searching:
            ear.listen(bundleID: listeningTo)
            startTimer(every: 1)
        }
        if mode == .off || mode == .resting {
            hearing.restart()
            lastRecognizedAt = .distantPast
        }
    }

    private func startTimer(every interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 位置跳了、换了倍速:之前录的那截对不上现在的位置,不要了。
    private func noteJump(to here: Double, at now: Date) {
        let moment = TranscriptPlaybackMoment(at: now, seconds: here, rate: playbackRate)
        defer { lastMoment = moment }
        guard let lastMoment, !moment.continues(lastMoment, playing: source.isPlayingNow) else { return }
        ear.clear()
        generation += 1
        lastRecognizedAt = .distantPast
        searchingSince = now
    }

    private func adopt(_ new: TranscriptAlignment.Target?) {
        let sameEpisode = new?.episodeID == target?.episodeID && new?.transcript == target?.transcript
        if let old = target, shownSegments != nil { ApplePodcastTranscripts.withdraw(title: old.title, artist: old.show); source.transcriptTimingChanged() }
        target = new
        failures.follow(episode: new?.episodeID)
        follower = TranscriptFollower(inserted: new?.inserted ?? 0)
        shownSegments = nil
        generation += 1
        ear.clear()
        lastMoment = nil
        guard !sameEpisode else { return }
        hearing.restart()
        hearing.forgetDenial()
        index = nil
        activity = []
        locale = nil
        pack = .unknown
        guard let transcript = new?.transcript else { return }
        let id = transcript.episode
        Task.detached(priority: .utility) {
            let words = TranscriptWords.parse(lrc: transcript.lrc, yrc: transcript.yrc)
            let tokens = TranscriptSpeechMatch.tokens(words)
            let index = TranscriptSpeechMatch.Index(tokens: tokens)
            let activity = TranscriptRhythm.activity(tokens)
            let language = Self.language(of: words.prefix(1500).map(\.text).joined())
            await MainActor.run { [weak self] in
                guard let self, self.target?.transcript?.episode == id else { return }
                self.index = index
                self.activity = activity
                self.checkPack(language: language)
            }
        }
    }

    // MARK: - 听

    private func tick() {
        evaluate()
        if mode == .deaf {
            ear.checkOutputting(bundleID: listeningTo) { [weak self] outputting in
                guard let self, self.mode == .deaf else { return }
                self.hearing.checked(outputting: outputting, at: Date())
                self.evaluate()
            }
        }
        guard mode == .watching || mode == .searching, let index, let locale else { return }
        ear.retarget()
        let now = Date(), rate = playbackRate, before = hearing
        let sound = ear.clip(last: 1, minimum: 0.1).map { $0.isSilent ? TranscriptHearing.Sound.silent : .audible }
        hearing.heard(sound ?? .none, outputting: ear.playerOutputting, at: now)
        if hearing.phase != before.phase || hearing.likelyDenied != before.likelyDenied { evaluate() }
        guard hearing.phase == .listening, let clip = ear.clip(last: Self.clipSecs, minimum: 5), !clip.isSilent else { return }
        guard let clipStart = position(at: clip.startedAt), let here = position(at: now) else { return }
        if mode == .watching, let offset = follower.offset(at: here) {
            let levels = TranscriptRhythm.levels(clip.samples, sampleRate: clip.sampleRate, rate: rate)
            follower.noteRhythm(TranscriptRhythm.score(levels: levels, activity: activity, transcriptStart: clipStart - offset), at: here)
        }
        let every: Double
        if mode == .searching {
            every = now.timeIntervalSince(searchingSince ?? now) > Self.slowSearchAfter ? Self.slowSearchEvery : Self.searchEvery
        } else {
            every = follower.rhythmSuspicious ? Self.searchEvery : Self.watchEvery
        }
        guard slot.isFree(at: now), now.timeIntervalSince(lastRecognizedAt) >= every else { return }
        let short = mode == .watching && follower.rhythmSuspicious
        guard let piece = short ? ear.clip(last: Self.shortClipSecs, minimum: 5) : clip, let from = position(at: piece.startedAt) else { return }
        recognize(piece, from: from, rate: rate, index: index, locale: locale)
    }

    private func recognize(_ clip: TimedSampleRing.Clip, from: Double, rate: Double, index: TranscriptSpeechMatch.Index, locale: Locale) {
        guard #available(macOS 26.0, *) else { return }
        // 上一次还没回就轮到这一次,是等过了头的。
        recognition?.cancel()
        let started = Date(), number = slot.begin(at: started)
        lastRecognizedAt = started
        recognitions += 1
        let turn = generation, allowed = -TranscriptOffsetMap.edgeSlack...(follower.map.inserted + TranscriptOffsetMap.edgeSlack)
        recognition = Task.detached(priority: .utility) {
            var verdict: TranscriptSpeechMatch.Verdict?
            do {
                let words = try await SpeechClipRecognizer.words(in: clip, locale: locale)
                let heard = TranscriptSpeechMatch.tokens(words.map { (time: from + $0.time * rate, text: $0.text) })
                verdict = TranscriptSpeechMatch.match(heard: heard, index: index, allowed: allowed)
            } catch {
                Self.logger.warning("transcript-align: recognition failed error=\((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            }
            let result = verdict
            await MainActor.run { [weak self] in
                guard let self, self.slot.finish(number) else { return }
                self.recognition = nil
                guard turn == self.generation else { return }
                self.failures.note(failed: result == nil)
                guard let result else {
                    if self.failures.gaveUp { self.evaluate() }
                    return
                }
                self.follower.noteSpeech(result, from: from)
                Self.logger.info("transcript-align: heard \(Self.describe(result), privacy: .public) from=\(from, format: .fixed(precision: 1), privacy: .public)")
                self.evaluate()
            }
        }
    }

    /// 日志里的写法:只有判断和秒数,不写识别出的字。
    private nonisolated static func describe(_ verdict: TranscriptSpeechMatch.Verdict) -> String {
        switch verdict {
        case .program(let offset, _, _): String(format: "program offset=%.2f", offset)
        case .ad: "ad"
        case .unclear: "unclear"
        }
    }

    // MARK: - 显示

    private func present(at here: Double) {
        guard let target else { return }
        guard follower.offset(at: here) != nil else {
            guard shownSegments != nil else { return }
            shownSegments = nil
            ApplePodcastTranscripts.withdraw(title: target.title, artist: target.show)
            Self.logger.info("transcript-align: hide position=\(here, format: .fixed(precision: 1), privacy: .public)")
            source.transcriptTimingChanged()
            return
        }
        // 段的结尾往后延不影响每一行挪多少,起点和偏移变了才重排。
        let segments = follower.map.segments
        if let shownSegments, shownSegments.count == segments.count,
           zip(shownSegments, segments).allSatisfy({ $0.start == $1.start && $0.offset == $1.offset }) { return }
        guard ApplePodcastTranscripts.show(episodeID: target.episodeID, title: target.title, artist: target.show, shiftedBy: follower.map) else { return }
        shownSegments = segments
        Self.logger.info("transcript-align: show position=\(here, format: .fixed(precision: 1), privacy: .public) segments=\(segments.map { String(format: "%.0f-%.0f:%.2f", $0.start, $0.end, $0.offset) }.joined(separator: " "), privacy: .public)")
        source.transcriptTimingChanged()
    }

    // MARK: - 语言包

    private nonisolated static func language(of text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    private static func name(_ locale: Locale) -> String {
        L10n.locale.localizedString(forLanguageCode: locale.language.languageCode?.identifier ?? locale.identifier) ?? locale.identifier
    }

    private func checkPack(language: Locale.Language?) {
        guard #available(macOS 26.0, *), let language else { return }
        let episode = target?.episodeID
        Task { [weak self] in
            let choice = await SpeechClipRecognizer.locale(for: language)
            let status = if let choice { await SpeechClipRecognizer.status(of: choice) } else { AssetInventory.Status.unsupported }
            guard let self, let episode, self.target?.episodeID == episode else { return }
            guard let choice else {
                self.pack = .unsupported(language: Self.name(Locale(identifier: language.minimalIdentifier)))
                return
            }
            self.locale = choice
            self.pack = .resolve(language: Self.name(choice), installed: status == .installed, downloading: self.downloads[choice.identifier])
            Self.logger.info("transcript-align: locale=\(choice.identifier, privacy: .public) installed=\(status == .installed, privacy: .public)")
            // 系统已经在下这一份了(App 半路重开过):接上去,跟着报进度。
            if status == .downloading { self.downloadPack() }
            self.evaluate()
        }
    }

    /// 用户点了下载才下。
    func downloadPack() {
        guard #available(macOS 26.0, *), let locale else { return }
        switch pack {
        case .missing, .failed: break
        default: return
        }
        let name = Self.name(locale), id = locale.identifier
        downloads[id] = 0
        pack = .downloading(language: name, fraction: 0)
        Task { [weak self] in
            do {
                try await SpeechClipRecognizer.install(locale) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.downloads[id] != nil else { return }
                        self.downloads[id] = fraction
                        guard self.locale == locale, case .downloading = self.pack else { return }
                        self.pack = .downloading(language: name, fraction: fraction)
                    }
                }
                self?.downloads[id] = nil
                if self?.locale == locale { self?.pack = .ready }
            } catch {
                Self.logger.warning("transcript-align: language pack failed error=\(error.localizedDescription, privacy: .public)")
                self?.downloads[id] = nil
                if self?.locale == locale { self?.pack = .failed(language: name) }
            }
            self?.evaluate()
        }
    }

    /// `debug/state` 里的那一段。
    var debugState: [String: Any] {
        ["enabled": AppSettings.shared.podcastTranscriptFollowsAudio, "supported": Self.isSupported, "mode": String(describing: mode),
         "episode": target?.episodeID ?? "", "inserted": target?.inserted ?? 0, "locale": locale?.identifier ?? "", "pack": String(describing: pack),
         "shown": shownSegments != nil, "recognitions": recognitions, "failuresInARow": failures.inARow, "hearing": String(describing: hearing.phase), "likelyDenied": likelyDenied, "audience": LyricsAudience.isPresent,
         "tap": ear.isListening, "segments": follower.map.segments.map { ["start": $0.start, "end": $0.end, "offset": $0.offset] }]
    }
}
