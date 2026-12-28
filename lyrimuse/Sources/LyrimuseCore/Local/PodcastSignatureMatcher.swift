import AVFoundation
import Foundation
import ShazamKit
import os

/// 拿 Apple 给原版音频做的指纹,在本机比出这一次放的音频每一段差多少秒。不听声音、不联网、不要权限。
/// 每窗解码几秒音频做一次比对,在调用方的后台线程上同步跑。见 02 章决策 453。
enum PodcastSignatureMatcher {
    static let window = 3.0

    struct Result: Sendable {
        var timeline: PodcastTimeline
        var windows: Int
    }

    enum Failure: Error, Equatable {
        case signature, audio
        case missing
        /// 拿到的音频跟正在放的不一样长:不是同一份,或者还没下全。
        case otherAudio
        case cancelled
        /// 系统的比对一直没回来。
        case stuck
    }

    /// 一窗的比对平时几十毫秒,机器很忙时零点几秒;这么久没回来就当它不会回来了。
    static let matchTimeout = 15.0

    static func run(signature: URL, audio: URL, sessionDuration: Double, slack: Double, isCancelled: () -> Bool) throws -> Result {
        guard FileIO.fileStat(audio) != nil, let raw = FileIO.read(signature) else { throw Failure.missing }
        guard let reference = (try? NSKeyedUnarchiver.unarchivedObject(ofClass: SHSignature.self, from: raw))
                ?? (try? SHSignature(dataRepresentation: raw)) else { throw Failure.signature }
        let catalog = SHCustomCatalog()
        guard (try? catalog.addReferenceSignature(reference, representing: [SHMediaItem(properties: [.title: "episode"])])) != nil else {
            throw Failure.signature
        }
        guard let file = try? AVAudioFile(forReading: audio), file.length > 0 else { throw Failure.audio }
        let rate = file.processingFormat.sampleRate
        let duration = Double(file.length) / rate
        guard abs(duration - sessionDuration) <= slack else { throw Failure.otherAudio }

        let frames = AVAudioFrameCount(window * rate)
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let read = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let mixed = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: frames) else { throw Failure.audio }
        let session = SHSession(catalog: catalog)
        var windows = 0
        let timeline = try PodcastTimeline.solve(duration: duration, window: window) { time in
            if isCancelled() { throw Failure.cancelled }
            windows += 1
            return try autoreleasepool { () throws -> Double? in
                file.framePosition = AVAudioFramePosition(time * rate)
                guard (try? file.read(into: read, frameCount: frames)) != nil, read.frameLength > 0 else { return nil }
                mix(read, into: mixed)
                let generator = SHSignatureGenerator()
                guard (try? generator.append(mixed, at: nil)) != nil else { return nil }
                return try matchOffset(session, generator.signature()).map { time - $0 }
            }
        }
        return Result(timeline: timeline, windows: windows)
    }

    private static func mix(_ source: AVAudioPCMBuffer, into mono: AVAudioPCMBuffer) {
        mono.frameLength = source.frameLength
        guard let input = source.floatChannelData, let output = mono.floatChannelData?[0] else { return }
        let channels = Int(source.format.channelCount)
        for i in 0..<Int(source.frameLength) {
            var sum: Float = 0
            for c in 0..<channels { sum += input[c][i] }
            output[i] = sum / Float(channels)
        }
    }

    /// 这一窗落在文字稿那份音频的第几秒。比对只有异步接口;这里在自己的后台队列上等,不占协程线程池。
    private static func matchOffset(_ session: SHSession, _ signature: SHSignature) throws -> Double? {
        nonisolated(unsafe) let session = session
        nonisolated(unsafe) let signature = signature
        return try waiting(seconds: matchTimeout) {
            if case .match(let match) = await session.result(from: signature) { match.mediaItems.first?.matchOffset } else { nil }
        }
    }

    /// 同步等一个异步结果,`seconds` 秒没回来就扔 `stuck`,晚到的结果不要。
    static func waiting(seconds: Double, for operation: @escaping @Sendable () async -> Double?) throws -> Double? {
        let result = OSAllocatedUnfairLock<Double?>(initialState: nil), done = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .utility) {
            let value = await operation()
            result.withLock { $0 = value }
            done.signal()
        }
        guard done.wait(timeout: .now() + seconds) == .success else {
            task.cancel()
            throw Failure.stuck
        }
        return result.withLock { $0 }
    }
}
