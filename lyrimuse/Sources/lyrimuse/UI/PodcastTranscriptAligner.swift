import AVFoundation
import AppKit
import Combine
import CoreMedia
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

    /// 识别这一集要用的系统语言包。
    enum Pack: Equatable {
        /// 还没碰到插了广告的单集,不知道要哪种语言。
        case unknown
        case ready
        case missing(language: String)
        case downloading(language: String, fraction: Double)
        case failed(language: String)
        case unsupported(language: String)
    }

    private nonisolated static let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "transcript-align")

    /// 本机识别从 macOS 26 起才有。
    static let isSupported: Bool = {
        if #available(macOS 26.0, *) { return SpeechTranscriber.isAvailable }
        return false
    }()

    @Published private(set) var pack: Pack = .unknown
    /// 播放器在出声、却一直只读到静音:多半没给「仅系统录音」授权。
    @Published private(set) var likelyDenied = false

    private let source = LocalPlaybackSource.shared
    private let ear = TranscriptEar()
    private var subscriptions: Set<AnyCancellable> = []
    private var timer: Timer?
    private var mode: TranscriptListeningPolicy.Mode = .off

    /// 此刻对着的那一集,换了一集或者广告总长变了就从头来。
    private var target: TranscriptAlignment.Target?
    private var follower = TranscriptFollower(inserted: 0)
    private var index: TranscriptSpeechMatch.Index?
    private var activity: [Float] = []
    private var locale: Locale?
    private var shownSegments: [TranscriptOffsetMap.Segment]?
    private var lastMoment: TranscriptPlaybackMoment?
    private var generation = 0
    private var recognizing = false
    private var lastRecognizedAt = Date.distantPast
    private var recognitions = 0
    private var searchingSince: Date?
    private var silentSince: Date?

    /// 识别用多长一段;响静不像了用短的,少掺进广告前的那几秒。
    private static let clipSecs = 8.0
    private static let shortClipSecs = 6.0
    private static let searchEvery = 3.0
    /// 一直找不到(长广告、识别不了的口音)时放慢。
    private static let slowSearchAfter = 180.0
    private static let slowSearchEvery = 10.0
    private static let watchEvery = 12.0
    private static let deniedAfter = 12.0

    func start() {
        guard subscriptions.isEmpty, Self.isSupported else { return }
        TranscriptAlignment.setSink { [weak self] in
            Task { @MainActor [weak self] in self?.evaluate() }
        }
        AppSettings.shared.$podcastTranscriptFollowsAudio.removeDuplicates().sink { [weak self] on in
            TranscriptAlignment.setEnabled(on)
            // 歌词窗口的提示跟着开关当场换。
            self?.source.transcriptTimingChanged()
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
        let next = TranscriptListeningPolicy.mode(situation, offset: follower.offset(at: here), heardAhead: follower.map.heardAhead(of: here))
        if next != mode {
            Self.logger.info("transcript-align: mode=\(String(describing: next), privacy: .public) position=\(here, format: .fixed(precision: 1), privacy: .public) recognitions=\(self.recognitions, privacy: .public)")
            if next == .searching { searchingSince = now }
            mode = next
            source.setTranscriptAligning(next == .searching)
            schedule()
        }
        if situation.isPlaying || shownSegments != nil { present(at: here) }
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        switch mode {
        case .off: ear.stop()
        case .resting: ear.stop(); startTimer(every: 5)
        case .watching, .searching:
            ear.listen(bundleID: source.lastResolvedBundleID ?? "")
            startTimer(every: 1)
        }
        if mode == .off || mode == .resting {
            silentSince = nil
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
        follower = TranscriptFollower(inserted: new?.inserted ?? 0)
        shownSegments = nil
        generation += 1
        ear.clear()
        lastMoment = nil
        guard !sameEpisode else { return }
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
        guard mode == .watching || mode == .searching, let index, let locale else { return }
        ear.retarget()
        let now = Date(), rate = playbackRate
        guard let clip = ear.clip(last: Self.clipSecs, minimum: 5) else { return }
        if clip.isSilent {
            if silentSince == nil { silentSince = now }
            let denied = now.timeIntervalSince(silentSince ?? now) > Self.deniedAfter && ear.playerOutputting
            if denied != likelyDenied { likelyDenied = denied }
            return
        }
        silentSince = nil
        if likelyDenied { likelyDenied = false }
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
        guard !recognizing, now.timeIntervalSince(lastRecognizedAt) >= every else { return }
        let short = mode == .watching && follower.rhythmSuspicious
        guard let piece = short ? ear.clip(last: Self.shortClipSecs, minimum: 5) : clip, let from = position(at: piece.startedAt) else { return }
        recognize(piece, from: from, rate: rate, index: index, locale: locale)
    }

    private func recognize(_ clip: TimedSampleRing.Clip, from: Double, rate: Double, index: TranscriptSpeechMatch.Index, locale: Locale) {
        guard #available(macOS 26.0, *) else { return }
        recognizing = true
        lastRecognizedAt = Date()
        recognitions += 1
        let turn = generation, allowed = -TranscriptOffsetMap.edgeSlack...(follower.map.inserted + TranscriptOffsetMap.edgeSlack)
        Task.detached(priority: .utility) {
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
                guard let self else { return }
                self.recognizing = false
                guard let result, turn == self.generation else { return }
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
            let installed = if let choice { await SpeechClipRecognizer.isInstalled(choice) } else { false }
            guard let self, let episode, self.target?.episodeID == episode else { return }
            guard let choice else {
                self.pack = .unsupported(language: Self.name(Locale(identifier: language.minimalIdentifier)))
                return
            }
            self.locale = choice
            self.pack = installed ? .ready : .missing(language: Self.name(choice))
            Self.logger.info("transcript-align: locale=\(choice.identifier, privacy: .public) installed=\(installed, privacy: .public)")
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
        let name = Self.name(locale)
        pack = .downloading(language: name, fraction: 0)
        Task { [weak self] in
            do {
                try await SpeechClipRecognizer.install(locale) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.locale == locale, case .downloading = self.pack else { return }
                        self.pack = .downloading(language: name, fraction: fraction)
                    }
                }
                if self?.locale == locale { self?.pack = .ready }
            } catch {
                Self.logger.warning("transcript-align: language pack failed error=\(error.localizedDescription, privacy: .public)")
                if self?.locale == locale { self?.pack = .failed(language: name) }
            }
            self?.evaluate()
        }
    }

    /// `debug/state` 里的那一段。
    var debugState: [String: Any] {
        ["enabled": AppSettings.shared.podcastTranscriptFollowsAudio, "supported": Self.isSupported, "mode": String(describing: mode),
         "episode": target?.episodeID ?? "", "inserted": target?.inserted ?? 0, "locale": locale?.identifier ?? "", "pack": String(describing: pack),
         "shown": shownSegments != nil, "recognitions": recognitions, "likelyDenied": likelyDenied, "audience": LyricsAudience.isPresent,
         "tap": ear.isListening, "segments": follower.map.segments.map { ["start": $0.start, "end": $0.end, "offset": $0.offset] }]
    }
}

/// 读播放器声音的那一头。tap 的建拆放在自己的队列上(要几十毫秒)。
private final class TranscriptEar: @unchecked Sendable {
    private static let keepSecs = 12.0
    private static let primeSeconds = 1.5

    private let queue = DispatchQueue(label: "lyrimuse.transcript-ear", qos: .userInitiated)
    private var bundleID: String?
    private var tap: AnyObject?
    private var primeTap: AnyObject?
    private var targets: [AudioObjectID] = []
    private var nextRetarget = 0.0
    private let shared = OSAllocatedUnfairLock<(ring: TimedSampleRing?, outputting: Bool)>(uncheckedState: (nil, false))

    var isListening: Bool { shared.withLockUnchecked { $0.ring != nil } }
    var playerOutputting: Bool { shared.withLockUnchecked { $0.outputting } }

    func clip(last seconds: Double, minimum: Double) -> TimedSampleRing.Clip? {
        shared.withLockUnchecked { $0.ring }?.clip(last: seconds, minimum: minimum)
    }

    func clear() { shared.withLockUnchecked { $0.ring }?.clear() }

    func listen(bundleID: String) {
        queue.async { [self] in
            if bundleID != self.bundleID { teardown() }
            self.bundleID = bundleID
            nextRetarget = 0
            connect()
        }
    }

    /// 播放器换了出声的进程、换了输出设备就重建,两秒看一次。
    func retarget() { queue.async { [self] in connect() } }

    func stop() {
        queue.async { [self] in
            bundleID = nil
            teardown()
        }
    }

    func primeAuthorization() {
        queue.async { [self] in
            guard #available(macOS 14.2, *), tap == nil, primeTap == nil else { return }
            primeTap = ProcessAudioTap(processObjects: [], label: "permission")
            queue.asyncAfter(deadline: .now() + Self.primeSeconds) { [self] in
                (primeTap as? ProcessAudioTap)?.stop()
                primeTap = nil
            }
        }
    }

    private func connect() {
        guard #available(macOS 14.2, *), let bundleID else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextRetarget else { return }
        nextRetarget = now + 2
        let rows = ProcessAudioOutput.tapTargets(bundleID: bundleID), wanted = rows.map(\.object)
        shared.withLockUnchecked { $0.outputting = rows.contains(where: \.outputting) }
        guard ProcessAudioOutput.needsRetap(targets: wanted, tapped: targets, tapOutputUID: (tap as? ProcessAudioTap)?.outputDeviceUID,
                                            outputUID: ProcessAudioTap.defaultOutputDeviceUID()) else { return }
        teardown()
        guard !wanted.isEmpty else { return }
        var ring: TimedSampleRing?
        guard let made = ProcessAudioTap(processObjects: wanted, label: "transcript-align", recorder: { rate in
            let r = TimedSampleRing(seconds: Self.keepSecs, nominalRate: rate)
            ring = r
            return r
        }) else { return }
        tap = made
        targets = wanted
        shared.withLockUnchecked { $0.ring = ring }
    }

    private func teardown() {
        if #available(macOS 14.2, *) { (tap as? ProcessAudioTap)?.stop() }
        tap = nil
        targets = []
        shared.withLockUnchecked { $0 = (nil, false) }
    }
}

/// 系统的本机识别。识别只用已经装好的语言包,这里不会自己去下。
@available(macOS 26.0, *)
private enum SpeechClipRecognizer {
    enum Failure: Error { case format, unavailable }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    /// 本机已经有的语言包,App 占用之后状态才是 installed;占用不触发下载。没有的不占用,等用户点下载。
    static func isInstalled(_ locale: Locale) async -> Bool {
        if await SpeechTranscriber.installedLocales.contains(where: { $0.identifier == locale.identifier }) {
            await makeRoom(for: locale)
            _ = try? await AssetInventory.reserve(locale: locale)
        }
        return await AssetInventory.status(forModules: [transcriber(locale)]) == .installed
    }

    /// 占用名额有限,满了先放掉这个 App 占着的别的语言。
    private static func makeRoom(for locale: Locale) async {
        let reserved = await AssetInventory.reservedLocales
        guard reserved.count >= AssetInventory.maximumReservedLocales,
              !reserved.contains(where: { $0.identifier == locale.identifier }) else { return }
        for old in reserved { await AssetInventory.release(reservedLocale: old) }
    }

    static func locale(for language: Locale.Language) async -> Locale? {
        TranscriptSpeechLocale.pick(for: language, installed: await SpeechTranscriber.installedLocales,
                                    supported: await SpeechTranscriber.supportedLocales, region: Locale.current.region)
    }

    static func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        await makeRoom(for: locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) else { return }
        let watch = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        defer { watch.invalidate() }
        try await request.downloadAndInstall()
    }

    /// 每个词从这段声音的第几秒开始。
    static func words(in clip: TimedSampleRing.Clip, locale: Locale) async throws -> [(time: Double, text: String)] {
        let transcriber = transcriber(locale)
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { throw Failure.unavailable }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let buffer = convert(clip, to: format) else { throw Failure.format }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task {
            var out: [(time: Double, text: String)] = []
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    out.append((range.start.seconds, String(result.text[run.range].characters)))
                }
            }
            return out
        }
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        input.yield(AnalyzerInput(buffer: buffer))
        input.finish()
        do {
            _ = try await analyzer.analyzeSequence(stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            collect.cancel()
            throw error
        }
        return try await collect.value
    }

    private static func convert(_ clip: TimedSampleRing.Clip, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: clip.sampleRate.rounded(), channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(clip.samples.count)),
              let converter = AVAudioConverter(from: source, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.duration * format.sampleRate) + 4096) else { return nil }
        input.frameLength = AVAudioFrameCount(clip.samples.count)
        clip.samples.withUnsafeBufferPointer { input.floatChannelData?[0].update(from: $0.baseAddress!, count: $0.count) }
        var fed = false, error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            status.pointee = fed ? .endOfStream : .haveData
            defer { fed = true }
            return fed ? nil : input
        }
        return error == nil ? output : nil
    }
}
