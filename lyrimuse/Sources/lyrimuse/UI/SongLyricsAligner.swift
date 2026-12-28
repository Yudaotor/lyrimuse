import Combine
import Foundation
import LyrimuseCore
import NaturalLanguage
import Speech
import os

/// 「听声音对齐歌词」听声音的那一头:读一小段播放器的声音,本机识别成文字,跟正在放的这首歌的歌词对上,算出歌词差几秒并调好。
/// 两种情况会听:用户按了按钮(`request`);打开了 `AppSettings.lyricsAutoAlign`、这首又可疑(`SongAlignPolicy.suspicion`)。
/// 两样都没有时一个订阅回调就返回,不建 tap、不定时。
///
/// 声音只在内存里留十几秒,识别出的字用完就丢,都不写盘、不上传、不进日志。见 02 章决策 455。
@MainActor
final class SongLyricsAligner: ObservableObject {
    static let shared = SongLyricsAligner()

    private nonisolated static let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "song-align")

    static var isSupported: Bool { PodcastTranscriptAligner.isSupported }

    /// 按钮旁边那一句。自动听的过程和结果不走这里,不打扰人。
    enum Status: Equatable {
        case idle
        case listening
        /// 调好了,`ms` 是歌词挪了多少(正数 = 提前)。
        case aligned(ms: Int)
        case alreadyFine
        case unclear
        /// 读不到声音:在别的设备上放、播放器静音,或者没给授权。
        case silent(denied: Bool)
        /// 缺语言包、正在下、下载失败。
        case pack
        case unsupportedLanguage
    }

    @Published private(set) var status = Status.idle { didSet { if status != oldValue { scheduleDismiss() } } }
    private var dismissal: Task<Void, Never>?
    /// 正在放的这首要的语言包;没在听、也没开自动时是 `unknown`。
    @Published private(set) var pack = TranscriptSpeechPack.unknown
    /// 开着自动、播放器在出声却一直读到静音,多半没给授权。设置里提示。
    @Published private(set) var likelyDenied = false

    private let source = LocalPlaybackSource.shared
    private let ear = PlayerAudioEar(keepSecs: 14, label: "song-align")
    private var subscriptions: Set<AnyCancellable> = []
    private var timer: Timer?
    private var timerDue = Date.distantFuture
    private var mode = SongAlignPolicy.Mode.off
    private var hearing = TranscriptHearing()
    private var deafSince: Date?

    /// 此刻对着的那首歌,换歌、换歌词、换录音就从头来。
    private var song: LocalPlaybackSource.AlignableSong?
    private var round = SongAlignRound()
    private var index: SongSpeechMatch.Index?
    private var suspicion: SongAlignPolicy.Suspicion?
    /// 正在备的那一遍。
    private var preparation: Task<Void, Never>?
    /// 这首还没备好。暂停、没人看时不备(要读盘、算读音),放起来、有人看了再备。
    private var needsPreparation = false
    /// 这首读过几次歌曲版时长。
    private var durationReads = 0
    private var locale: Locale?
    private var downloading: [String: Double] = [:]
    private var lastMoment: TranscriptPlaybackMoment?
    private var generation = 0
    private var slot = TranscriptRecognitionSlot()
    private var recognition: Task<Void, Never>?
    private var lastRecognizedAt = Date.distantPast
    private var recognitions = 0

    private static let clipSecs = 12.0
    private static let recognizeEvery = 10.0
    /// 第一次按按钮会弹系统的授权框,等用户点完。
    private static let authorizationSecs = 30.0
    /// 按了按钮读不到声音时多久再试一次:刚点完授权框就能接着听。
    private static let requestRetryEvery = 2.0
    /// 结论在屏上停多久。
    private static let resultSecs = 10.0
    /// 自动那条读不到声音,这么久就算了。
    private static let deafLimit = 180.0

    private var autoEnabled: Bool { AppSettings.shared.lyricsAutoAlign }
    private var isEngaged: Bool { autoEnabled || round.requestedAt != nil || status != .idle || round.session != nil }
    private var isWatched: Bool { source.isPlayingNow && LyricsAudience.isPresent }

    func start() {
        guard subscriptions.isEmpty, Self.isSupported else { return }
        AppSettings.shared.$lyricsAutoAlign.removeDuplicates().dropFirst().sink { [weak self] on in
            // 授权框只在拨开关、按按钮这一下弹。
            if on { self?.ear.primeAuthorization() }
            DispatchQueue.main.async {
                self?.hearing.forgetDenial()
                // 打开时正在放的这首也重新看一遍;关掉时按钮那一轮照旧。
                if self?.round.followsRequest == false { self?.adopt(nil) }
                self?.evaluate()
            }
        }.store(in: &subscriptions)
        source.$anchor.map { _ in () }
            .merge(with: source.$isPlayingNow.removeDuplicates().map { _ in () }, source.$isMusicVideo.removeDuplicates().map { _ in () },
                   source.$trackLyricsOffsetMs.removeDuplicates().map { _ in () },
                   source.$heardAlignmentDeclines.removeDuplicates().map { _ in () }, LyricsAudience.changes)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, self.isEngaged else { return }
                self.evaluate()
            }.store(in: &subscriptions)
    }

    // MARK: - 按钮

    /// 这一刻按得动:正在放一首有带时间歌词的歌。
    var canRequest: Bool { Self.isSupported && source.isPlayingNow && source.alignableSong != nil }

    /// 按按钮:正在听就停,没在听就开始。
    func toggle() { status == .listening ? cancel() : request() }

    func request() {
        // 没有地方在看歌词(深链能走到)时听了也没人看。
        guard canRequest, LyricsAudience.isPresent else { return }
        ear.primeAuthorization()
        round.request(at: Date(), declines: source.heardAlignmentDeclines)
        // 这次运行里听到过声音那一条要留着:之后读到静音就是播放器自己调没了声,不是没授权。
        hearing.restart()
        hearing.forgetDenial()
        status = .listening
        adopt(nil)
        evaluate()
    }

    func cancel() {
        guard round.requestedAt != nil || status != .idle else { return }
        finishRequest(.idle)
        round.stop()
        evaluate()
    }

    /// 结论说完就收掉;还在听、等着下语言包的不收。
    func dismissResult() {
        switch status {
        case .idle, .listening, .pack: break
        default: status = .idle
        }
    }

    private func scheduleDismiss() {
        dismissal?.cancel()
        let shown = status
        guard shown != .idle, shown != .listening, shown != .pack else { return }
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.resultSecs))
            guard !Task.isCancelled, let self, self.status == shown else { return }
            self.dismissResult()
        }
    }

    /// 撤回这一轮调的。
    func undo() {
        source.undoHeardAlignment()
        round.stop()
        finishRequest(.idle)
        evaluate()
    }

    /// 清掉全部听出来的值。
    func clearAll() {
        LyricsAutoAlignStore.shared.removeAll()
        source.heardAlignmentsCleared()
        round.stop()
        finishRequest(.idle)
        evaluate()
    }

    private func finishRequest(_ next: Status) {
        round.endRequest()
        if status != next { status = next }
    }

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

    /// 重新判一遍该不该听。没在听的时候只由事件叫起来,不定时。
    private func evaluate() {
        stopIfDeclined()
        let current = source.alignableSong
        if let current, let song, current.continues(song) {
            if round.session == nil, current.needsReview(since: song), autoEnabled || round.requestedAt != nil { needsPreparation = true }
            self.song = current
        } else if current != nil || song != nil {
            if current == nil { finishRequest(.idle) }
            adopt(current)
        }
        prepareIfNeeded()
        let now = Date(), here = position(at: now) ?? 0
        noteJump(to: here, at: now)
        let sung = nextSung(delay: shownDelay(at: here), span: Self.clipSecs * playbackRate)
        round.resume(at: here, nextSung: sung)
        let next = round.session.map { SongAlignPolicy.mode(situation(at: here), phase: $0.phase, checked: $0.checked, nextSung: sung) } ?? .off
        apply(next, at: now)
        let denied = autoEnabled && hearing.likelyDenied
        if likelyDenied != denied { likelyDenied = denied }
    }

    /// 用户归零、接着调了:这一轮听出来的不能再盖上去,还在备的也放下。
    private func stopIfDeclined() {
        guard round.stopIfDeclined(source.heardAlignmentDeclines) else { return }
        preparation?.cancel()
        preparation = nil
        needsPreparation = false
        finishRequest(.idle)
    }

    /// 播放位置 `position`(秒)处屏上的歌词按晚多少秒显示。
    private func shownDelay(at position: Double) -> Double { source.shownLyricsDelaySecs(atRawMs: Int(position * 1000)) }

    private func nextSung(delay: Double, span: Double) -> SongAlignSession.NextSung {
        { [index] position in index.map { $0.nextSung(at: position, delay: delay, span: span) } ?? position }
    }

    private func situation(at here: Double) -> SongAlignPolicy.Situation {
        var s = SongAlignPolicy.Situation()
        s.requested = round.followsRequest
        s.autoEnabled = autoEnabled
        s.recognizerReady = pack == .ready && locale != nil
        s.isPlaying = source.isPlayingNow && source.anchor != nil
        s.hasTimedSong = song != nil && index != nil
        s.suspicion = suspicion
        s.handTuned = song?.handTuned ?? false
        s.settled = isSettled
        s.hasAudience = LyricsAudience.isPresent
        s.canHear = hearing.phase != .deaf
        s.position = here
        s.firstLine = index?.firstLine ?? 0
        s.lastLine = index?.lastLine ?? 0
        s.delay = shownDelay(at: here)
        return s
    }

    /// 自动那条这首不用再听。这一轮自己刚下的结论不算,还要复核;电台每次播的位置起点不一样,只认撤回过的。
    private var isSettled: Bool {
        guard let song else { return true }
        if let session = round.session, session.phase != .searching { return false }
        if song.isRadio { return LyricsAutoAlignStore.shared.alignment(forKey: song.key)?.state == .declined }
        return LyricsAutoAlignStore.shared.isSettled(forKey: song.key)
    }

    private func apply(_ next: SongAlignPolicy.Mode, at now: Date) {
        if next != mode, !(next.isWaiting && mode.isWaiting) {
            Self.logger.info("song-align: mode=\(next.name, privacy: .public) phase=\(String(describing: self.round.session?.phase), privacy: .public) recognitions=\(self.recognitions, privacy: .public)")
        }
        let was = mode
        mode = next
        switch next {
        case .off:
            guard was != .off || timer != nil else { return }
            stopTimer()
            ear.stop()
            hearing.restart()
            lastRecognizedAt = .distantPast
            deafSince = nil
        case .waiting(let secs):
            if !was.isWaiting { ear.stop(); hearing.restart() }
            let due = now.addingTimeInterval(max(secs / playbackRate, 1))
            if !was.isWaiting || abs(due.timeIntervalSince(timerDue)) > 1 { startTimer(after: due.timeIntervalSince(now), repeats: false) }
        case .deaf:
            if was != .deaf {
                ear.stop()
                if deafSince == nil { deafSince = now }
                startTimer(after: round.requestedAt != nil ? Self.requestRetryEvery : TranscriptHearing.checkEvery, repeats: true)
            }
        case .listening:
            if was != .listening, let song {
                ear.listen(bundleID: song.bundleID)
                startTimer(after: 1, repeats: true)
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        timerDue = .distantFuture
    }

    private func startTimer(after interval: TimeInterval, repeats: Bool) {
        stopTimer()
        let timer = Timer(timeInterval: interval, repeats: repeats) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = min(interval * 0.1, 1)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        timerDue = Date().addingTimeInterval(interval)
    }

    /// 位置跳了、换了倍速:之前录的那截对不上现在的位置,不要了,重新攒满一窗。已经投过的票照样算数。
    private func noteJump(to here: Double, at now: Date) {
        let moment = TranscriptPlaybackMoment(at: now, seconds: here, rate: playbackRate)
        defer { lastMoment = moment }
        guard let lastMoment, !moment.continues(lastMoment, playing: source.isPlayingNow) else { return }
        dropSound()
        round.jumped()
    }

    private func dropSound() {
        ear.clear()
        generation += 1
        lastRecognizedAt = .distantPast
    }

    private func adopt(_ new: LocalPlaybackSource.AlignableSong?) {
        // 换了歌,按钮那一轮和它的结果都不再有意义;同一首只是换了歌词、时长才读到,接着听。
        if let new, let song, new.trackKey != song.trackKey || new.bundleID != song.bundleID { finishRequest(.idle) }
        if new == nil, song != nil, round.requestedAt == nil { finishRequest(.idle) }
        song = new
        round.reset()
        index = nil
        suspicion = nil
        locale = nil
        lastMoment = nil
        deafSince = nil
        if pack != .unknown { pack = .unknown }
        hearing.restart()
        dropSound()
        preparation?.cancel()
        preparation = nil
        durationReads = 0
        needsPreparation = new != nil && (autoEnabled || round.requestedAt != nil)
    }

    /// 该备就备;备到一半暂停了、没人看了就先放下。
    private func prepareIfNeeded() {
        if !isWatched {
            guard preparation != nil, round.session == nil else { return }
            preparation?.cancel()
            preparation = nil
            needsPreparation = true
        } else if needsPreparation, let song {
            needsPreparation = false
            prepare(song)
        }
    }

    /// 备好这首歌的读音、语言包和「可不可疑」。
    private func prepare(_ target: LocalPlaybackSource.AlignableSong) {
        preparation?.cancel()
        let requested = round.requestedAt != nil
        // 自动那条不碰的(手调过、听过了、撤回过)连读音都不用算。
        guard requested || (!target.handTuned && !isSettled) else { return }
        let lyrics = source.alignmentLyrics
        preparation = Task { [weak self] in
            await self?.finishPreparing(target, lyrics: lyrics, requested: requested)
            // 被取消的那次,这里已经是别的一遍了。
            if !Task.isCancelled { self?.preparation = nil }
        }
    }

    private func finishPreparing(_ target: LocalPlaybackSource.AlignableSong, lyrics: LyricsSyncEngine.AlignmentLyrics, requested: Bool) async {
        if !requested {
            let secs = target.isRadio || target.isMusicVideo ? nil : await lyricsVersionSecs()
            guard !Task.isCancelled, song?.continues(target) == true else { return }
            suspicion = SongAlignPolicy.suspicion(isRadio: target.isRadio, isMusicVideo: target.isMusicVideo, lyricsSecs: secs,
                                                  playingSecs: target.durationSecs)
            guard suspicion != nil else { return }
        }
        let index = await Task.detached(priority: .utility) { () -> SongSpeechMatch.Index? in
            guard let language = SongSpeechMatch.Language.of(script: lyrics.script, isHokkien: lyrics.isHokkien, isEnglish: {
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(lyrics.sample)
                return recognizer.dominantLanguage == .english
            }) else { return nil }
            return SongSpeechMatch.Index(lines: lyrics.lines, words: lyrics.words, language: language)
        }.value
        guard !Task.isCancelled, song?.continues(target) == true else { return }
        guard let index else {
            if round.requestedAt != nil { finishRequest(.unsupportedLanguage) }
            return
        }
        self.index = index
        beginSession()
        await checkPack(for: index.language, song: target)
    }

    /// 第一次放的歌要等全部歌词源应答才有歌曲版时长,读不到就隔一阵再读,次数有上限,换歌即停。
    private func lyricsVersionSecs() async -> Double? {
        while durationReads < LocalPlaybackSource.musicVideoSongDurationAttempts {
            if durationReads > 0 { try? await Task.sleep(for: .seconds(LocalPlaybackSource.musicVideoSongDurationRetrySecs)) }
            if Task.isCancelled { return nil }
            durationReads += 1
            if let secs = await source.lyricsVersionDurationSecs() { return secs }
        }
        return nil
    }

    private func beginSession() {
        guard let index else { return }
        let here = position(at: Date()) ?? 0
        round.begin(wordTimed: index.wordTimed, introSecs: index.firstLine + shownDelay(at: here) - here,
                    declines: source.heardAlignmentDeclines)
    }

    // MARK: - 听

    private func tick() {
        evaluate()
        if mode == .deaf, let song {
            // 用户在等,别让他一直等:给够点授权框的时间就说清楚。
            if let requestedAt = round.requestedAt {
                if Date().timeIntervalSince(requestedAt) >= Self.authorizationSecs || !hearing.likelyDenied { return giveUpHearing() }
                hearing.restart()
                return evaluate()
            }
            if let deafSince, Date().timeIntervalSince(deafSince) >= Self.deafLimit { return giveUpHearing() }
            ear.checkOutputting(bundleID: song.bundleID) { [weak self] outputting in
                guard let self, self.mode == .deaf else { return }
                self.hearing.checked(outputting: outputting, at: Date())
                self.evaluate()
            }
        }
        guard mode == .listening, round.session?.isListening == true, let index, let locale else { return }
        ear.retarget()
        let now = Date(), before = hearing.phase
        let sound = ear.clip(last: 1, minimum: 0.1).map { $0.isSilent ? TranscriptHearing.Sound.silent : .audible }
        hearing.heard(sound ?? .none, outputting: ear.playerOutputting, at: now)
        if hearing.phase != before {
            if hearing.phase == .listening { deafSince = nil }
            evaluate()
        }
        guard hearing.phase == .listening, slot.isFree(at: now), now.timeIntervalSince(lastRecognizedAt) >= Self.recognizeEvery,
              let clip = ear.clip(last: Self.clipSecs, minimum: Self.clipSecs - 0.5), !clip.isSilent,
              let from = position(at: clip.startedAt) else { return }
        recognize(clip, from: from, index: index, locale: locale)
    }

    private func giveUpHearing() {
        let denied = hearing.likelyDenied
        round.stop()
        if round.requestedAt != nil { finishRequest(.silent(denied: denied)) }
        evaluate()
    }

    private func recognize(_ clip: TimedSampleRing.Clip, from: Double, index: SongSpeechMatch.Index, locale: Locale) {
        guard #available(macOS 26.0, *) else { return }
        recognition?.cancel()
        let started = Date(), number = slot.begin(at: started), turn = generation, rate = playbackRate
        lastRecognizedAt = started
        recognitions += 1
        recognition = Task.detached(priority: .utility) {
            var vote: SongSpeechMatch.Vote?
            var failed = false
            do {
                let words = try await SpeechClipRecognizer.words(in: clip, locale: locale)
                vote = index.vote(heard: words.map { (time: from + $0.time * rate, text: $0.text) })
            } catch {
                failed = true
                Self.logger.warning("song-align: recognition failed error=\((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            }
            let result = vote, broken = failed
            await MainActor.run { [weak self] in
                guard let self, self.slot.finish(number) else { return }
                self.recognition = nil
                guard turn == self.generation else { return }
                if broken, self.round.recognitionFailed() { return self.giveUpUnclear() }
                guard !broken || self.round.requestedAt != nil else { return }
                self.note(result, from: from, span: clip.duration * rate, recognized: !broken)
            }
        }
    }

    /// 听够了还是看不出,或者系统的识别一直失败。
    private func giveUpUnclear() {
        if let song, round.session?.hasConclusion == false { LyricsAutoAlignStore.shared.noteMiss(forKey: song.key) }
        if round.requestedAt != nil { finishRequest(.unclear) }
        evaluate()
    }

    private func note(_ vote: SongSpeechMatch.Vote?, from: Double, span: Double, recognized: Bool) {
        // 识别的这会儿用户可能刚归零。
        stopIfDeclined()
        guard let song, round.session != nil else { return }
        let shown = shownDelay(at: from)
        let (step, first) = round.note(vote, from: from, span: span, shown: shown, recognized: recognized, nextSung: nextSung(delay: shown, span: span))
        // 只有秒数和个数,不写识别出的字。
        Self.logger.info("song-align: from=\(from, format: .fixed(precision: 1), privacy: .public) heard=\(vote?.heard ?? 0, privacy: .public) hits=\(vote?.hits ?? 0, privacy: .public) offset=\(vote?.offset ?? 0, format: .fixed(precision: 2), privacy: .public) line=\(vote?.lineOffset ?? 0, format: .fixed(precision: 2), privacy: .public) shown=\(shown, format: .fixed(precision: 2), privacy: .public) step=\(String(describing: step), privacy: .public)")
        switch step {
        case .more, .finished: break
        case .move(let diff, let start):
            source.adoptHeardAlignment(forKey: song.key, diff: diff, fromSecs: start, atSecs: from, isFirst: first)
            if round.requestedAt != nil { finishRequest(.aligned(ms: -Int(((diff - shown) * 1000).rounded()))) }
        case .fine:
            source.noteHeardAlignmentFine(forKey: song.key, atSecs: from)
            if round.requestedAt != nil { finishRequest(.alreadyFine) }
        case .unclear:
            return giveUpUnclear()
        }
        evaluate()
    }

    // MARK: - 语言包

    private static func name(_ locale: Locale) -> String {
        L10n.locale.localizedString(forLanguageCode: locale.language.languageCode?.identifier ?? locale.identifier) ?? locale.identifier
    }

    private func checkPack(for language: SongSpeechMatch.Language, song target: LocalPlaybackSource.AlignableSong) async {
        guard #available(macOS 26.0, *) else { return }
        let wanted = Locale.Language(identifier: language == .mandarin ? "zh-Hans" : language.rawValue)
        let choice = await SpeechClipRecognizer.locale(for: wanted)
        let state = if let choice { await SpeechClipRecognizer.status(of: choice) } else { AssetInventory.Status.unsupported }
        guard song?.continues(target) == true else { return }
        guard let choice else {
            pack = .unsupported(language: Self.name(Locale(identifier: language.rawValue)))
            if round.requestedAt != nil { finishRequest(.unsupportedLanguage) }
            return
        }
        locale = choice
        pack = .resolve(language: Self.name(choice), installed: state == .installed, downloading: downloading[choice.identifier])
        Self.logger.info("song-align: locale=\(choice.identifier, privacy: .public) installed=\(state == .installed, privacy: .public)")
        if pack != .ready, round.requestedAt != nil { status = .pack }
        if state == .downloading { downloadPack() }
        evaluate()
    }

    /// 用户点了下载才下;按钮那一轮下好就接着听。
    func downloadPack() {
        guard #available(macOS 26.0, *), let locale else { return }
        switch pack {
        case .missing, .failed: break
        default: return
        }
        let name = Self.name(locale), id = locale.identifier
        downloading[id] = 0
        pack = .downloading(language: name, fraction: 0)
        Task { [weak self] in
            var next = TranscriptSpeechPack.ready
            do {
                try await SpeechClipRecognizer.install(locale) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.downloading[id] != nil else { return }
                        self.downloading[id] = fraction
                        guard self.locale == locale, case .downloading = self.pack else { return }
                        self.pack = .downloading(language: name, fraction: fraction)
                    }
                }
            } catch {
                Self.logger.warning("song-align: language pack failed error=\(error.localizedDescription, privacy: .public)")
                next = .failed(language: name)
            }
            guard let self else { return }
            self.downloading[id] = nil
            guard self.locale == locale else { return }
            self.pack = next
            if next == .ready, self.status == .pack, self.round.requestedAt != nil {
                self.round.request(at: Date(), declines: self.source.heardAlignmentDeclines)
                self.status = .listening
                self.beginSession()
            }
            self.evaluate()
        }
    }

    /// `debug/state` 里的那一段。
    var debugState: [String: Any] {
        ["auto": autoEnabled, "supported": Self.isSupported, "mode": mode.name, "phase": round.session.map { String(describing: $0.phase) } ?? "",
         "checked": round.session?.checked ?? [], "following": round.followsRequest,
         "status": String(describing: status), "song": song?.key ?? "", "suspicion": suspicion?.rawValue ?? "", "requested": round.requestedAt != nil,
         "language": index?.language.rawValue ?? "", "wordTimed": index?.wordTimed ?? false, "locale": locale?.identifier ?? "",
         "pack": String(describing: pack), "recognitions": recognitions, "hearing": String(describing: hearing.phase),
         "likelyDenied": likelyDenied, "audience": LyricsAudience.isPresent, "tap": ear.isListening, "timer": timer != nil,
         "handTuned": song?.handTuned ?? false, "alignedCount": LyricsAutoAlignStore.shared.alignedCount,
         "shownDelay": shownDelay(at: position(at: Date()) ?? 0)]
    }
}

private extension SongAlignPolicy.Mode {
    var isWaiting: Bool { if case .waiting = self { true } else { false } }
    var name: String {
        switch self {
        case .off: "off"
        case .waiting: "waiting"
        case .listening: "listening"
        case .deaf: "deaf"
        }
    }
}
