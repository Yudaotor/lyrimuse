import AVFoundation
import CoreMedia
import Foundation
import LyrimuseCore
import Speech
import os

/// 读播放器声音的那一头,文字稿对时(`PodcastTranscriptAligner`)和歌词对齐(`SongLyricsAligner`)各有一个。声音只在内存里留 `keepSecs` 秒。tap 的建拆放在自己的队列上(要几十毫秒)。
final class PlayerAudioEar: @unchecked Sendable {
    private static let primeSeconds = 1.5

    /// 最多留最近这么多秒。
    private let keepSecs: Double
    private let label: String

    private let queue = DispatchQueue(label: "lyrimuse.transcript-ear", qos: .userInitiated)
    private var bundleID: String?
    private var tap: AnyObject?
    private var primeTap: AnyObject?
    private var targets: [AudioObjectID] = []
    private var nextRetarget = 0.0
    private let shared = OSAllocatedUnfairLock<(ring: TimedSampleRing?, outputting: Bool)>(uncheckedState: (nil, false))

    init(keepSecs: Double, label: String) {
        self.keepSecs = keepSecs
        self.label = label
    }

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

    /// 不建 tap,只看播放器此刻有没有在本机出声。
    func checkOutputting(bundleID: String, _ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        queue.async {
            guard #available(macOS 14.2, *) else { return }
            let outputting = ProcessAudioOutput.tapTargets(bundleID: bundleID).contains(where: \.outputting)
            Task { @MainActor in done(outputting) }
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
        defer { shared.withLockUnchecked { $0.outputting = rows.contains(where: \.outputting) } }
        guard ProcessAudioOutput.needsRetap(targets: wanted, tapped: targets, tapOutputUID: (tap as? ProcessAudioTap)?.outputDeviceUID,
                                            outputUID: ProcessAudioTap.defaultOutputDeviceUID()) else { return }
        teardown()
        guard !wanted.isEmpty else { return }
        var ring: TimedSampleRing?
        guard let made = ProcessAudioTap(processObjects: wanted, label: label, recorder: { [keepSecs] rate in
            let r = TimedSampleRing(seconds: keepSecs, nominalRate: rate)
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
enum SpeechClipRecognizer {
    enum Failure: Error { case format, unavailable }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    /// 本机已经有的语言包,App 占用之后状态才是 installed;占用不触发下载。没有的不占用,等用户点下载。
    static func status(of locale: Locale) async -> AssetInventory.Status {
        if await SpeechTranscriber.installedLocales.contains(where: { $0.identifier == locale.identifier }) {
            await makeRoom(for: locale)
            _ = try? await AssetInventory.reserve(locale: locale)
        }
        return await AssetInventory.status(forModules: [transcriber(locale)])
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
