import Foundation
import LyrimuseCoreBase

/// 缓存条目编成的一段紧凑字节(`EnrichEntries` 用)。只在本进程里写、本进程里读,格式随便改,不落到用户数据里。
struct RecordWriter {
    private(set) var bytes: [UInt8] = []

    mutating func reset() { bytes.removeAll(keepingCapacity: true) }

    mutating func put(_ v: UInt64) {
        var v = v
        while v >= 0x80 { bytes.append(UInt8(truncatingIfNeeded: v) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }

    mutating func put(_ v: Bool) { bytes.append(v ? 1 : 0) }
    mutating func put(_ v: Bool?) { bytes.append(v.map { $0 ? 2 : 1 } ?? 0) }

    mutating func put(_ v: Int64?) {
        guard let v else { bytes.append(0); return }
        bytes.append(1)
        put(UInt64(bitPattern: (v << 1) ^ (v >> 63)))
    }

    mutating func put(_ v: Int?) { put(v.map(Int64.init)) }
    mutating func put(_ v: UInt32?) { put(v.map(Int64.init)) }

    mutating func put(_ v: Double?) {
        guard let v else { bytes.append(0); return }
        bytes.append(1)
        withUnsafeBytes(of: v.bitPattern) { bytes.append(contentsOf: $0) }
    }

    mutating func put(_ v: String) {
        var v = v
        v.withUTF8 { put(UInt64($0.count)); bytes.append(contentsOf: $0) }
    }

    /// 长度加一,0 是 nil。
    mutating func put(_ v: String?) {
        guard var v else { bytes.append(0); return }
        v.withUTF8 { put(UInt64($0.count) + 1); bytes.append(contentsOf: $0) }
    }

    mutating func put(_ v: [String]?) {
        guard let v else { bytes.append(0); return }
        put(UInt64(v.count) + 1)
        for s in v { put(s) }
    }

    mutating func put(_ v: [String: String]?) {
        guard let v else { bytes.append(0); return }
        put(UInt64(v.count) + 1)
        for (k, s) in v { put(k); put(s) }
    }
}

/// 按写的顺序读。读过头时给空值,不越界。
struct RecordReader {
    private let p: UnsafeRawBufferPointer
    private var i = 0

    init(_ bytes: UnsafeRawBufferPointer) { p = bytes }

    private mutating func byte() -> UInt8 {
        guard i < p.count else { return 0 }
        defer { i += 1 }
        return p[i]
    }

    mutating func number() -> UInt64 {
        var v: UInt64 = 0, shift: UInt64 = 0
        while shift < 64 {
            let b = byte()
            v |= UInt64(b & 0x7F) << shift
            if b < 0x80 { break }
            shift += 7
        }
        return v
    }

    mutating func bool() -> Bool { byte() != 0 }

    mutating func optionalBool() -> Bool? {
        let b = byte()
        return b == 0 ? nil : b == 2
    }

    mutating func int64() -> Int64? {
        guard byte() != 0 else { return nil }
        let z = number()
        return Int64(bitPattern: z >> 1) ^ -Int64(bitPattern: z & 1)
    }

    mutating func int() -> Int? { int64().map(Int.init) }
    mutating func uint32() -> UInt32? { int64().map(UInt32.init(truncatingIfNeeded:)) }

    mutating func double() -> Double? {
        guard byte() != 0, i + 8 <= p.count else { return nil }
        defer { i += 8 }
        return Double(bitPattern: p.loadUnaligned(fromByteOffset: i, as: UInt64.self))
    }

    private mutating func text(_ n: Int) -> String {
        guard n > 0, n <= p.count - i else { return "" }
        defer { i += n }
        return String(decoding: UnsafeRawBufferPointer(rebasing: p[i..<(i + n)]), as: UTF8.self)
    }

    mutating func string() -> String { text(Int(truncatingIfNeeded: number())) }

    mutating func optionalString() -> String? {
        let n = Int(truncatingIfNeeded: number())
        return n == 0 ? nil : text(n - 1)
    }

    mutating func strings() -> [String]? {
        let n = Int(truncatingIfNeeded: number())
        guard n > 0 else { return nil }
        return (0..<min(n - 1, p.count)).map { _ in string() }
    }

    mutating func pairs() -> [String: String]? {
        let n = Int(truncatingIfNeeded: number())
        guard n > 0 else { return nil }
        var out: [String: String] = [:]
        for _ in 0..<min(n - 1, p.count) {
            let k = string()
            out[k] = string()
        }
        return out
    }
}

/// 挑一组里的代表要比的几项(`EnrichCacheReader.betterEntry`)。
struct EnrichRank {
    let manual: Bool
    let hasLyrics: Bool
    let score: Int
    let hasWordTiming: Bool
    let ts: Int64

    init(_ e: EnrichCacheEntry) {
        manual = e.manualLyrics ?? false
        hasLyrics = e.hasLyrics
        score = e.lyricsScore ?? 0
        hasWordTiming = e.hasWordTiming
        ts = e.ts ?? 0
    }

    /// 记录开头那几项,跟 `write` 同序。
    init(_ r: inout RecordReader) {
        let flags = r.number()
        manual = flags & 1 != 0
        hasLyrics = flags & 2 != 0
        hasWordTiming = flags & 4 != 0
        score = Int(Int64(bitPattern: r.number()))
        ts = Int64(bitPattern: r.number())
    }

    func write(_ w: inout RecordWriter) {
        w.put(UInt64((manual ? 1 : 0) | (hasLyrics ? 2 : 0) | (hasWordTiming ? 4 : 0)))
        w.put(UInt64(bitPattern: Int64(score)))
        w.put(UInt64(bitPattern: ts))
    }
}

/// 整表过一遍时常用的几项:在记录最前面,不用把整条解出来。
struct EnrichHead {
    let rank: EnrichRank
    let coverURL: String?
    let coverAlbum: String?
    let song: String?
    let songShare: Int?

    init(_ r: inout RecordReader) {
        rank = EnrichRank(&r)
        coverURL = r.optionalString()
        coverAlbum = r.optionalString()
        song = r.optionalString()
        songShare = r.int()
    }

    static func write(_ e: EnrichCacheEntry, _ w: inout RecordWriter) {
        EnrichRank(e).write(&w)
        w.put(e.coverURL)
        w.put(e.coverAlbum)
        w.put(e.song)
        w.put(e.songShare)
    }
}

extension LyricsCredit {
    static func write(_ v: LyricsCredit?, _ w: inout RecordWriter) {
        w.put(v != nil)
        guard let v else { return }
        for s in [v.by, v.page, v.submitter, v.submitterID, v.query, v.etag] { w.put(s) }
        w.put(v.id as Int64?)
        w.put(v.checkedAt as Int64?)
    }

    static func read(_ r: inout RecordReader) -> LyricsCredit? {
        guard r.bool() else { return nil }
        var v = LyricsCredit(by: r.string(), page: r.string(), submitter: r.string(), submitterID: r.string())
        v.query = r.string()
        v.etag = r.string()
        v.id = r.int64() ?? 0
        v.checkedAt = r.int64() ?? 0
        return v
    }
}

extension PlayerLyricsVersion {
    static func write(_ all: [String: PlayerLyricsVersion]?, _ w: inout RecordWriter) {
        w.put(all != nil)
        guard let all else { return }
        w.put(UInt64(all.count))
        for (player, v) in all {
            for s in [player, v.mainFingerprint, v.source, v.lyrics, v.lyricsYRC, v.lyricsTr, v.lyricsTrLang, v.lyricsBG, v.origin] { w.put(s) }
            w.put(v.shiftMs as Int?)
            LyricsCredit.write(v.credit, &w)
        }
    }

    static func read(_ r: inout RecordReader) -> [String: PlayerLyricsVersion]? {
        guard r.bool() else { return nil }
        var out: [String: PlayerLyricsVersion] = [:]
        for _ in 0..<min(r.number(), 1 << 16) {
            let player = r.string()
            let fp = r.string(), source = r.string(), lyrics = r.string(), yrc = r.string(), tr = r.string(), trLang = r.string()
            let bg = r.string(), origin = r.string()
            let shift = r.int() ?? 0
            out[player] = PlayerLyricsVersion(mainFingerprint: fp, source: source, lyrics: lyrics, lyricsYRC: yrc, lyricsTr: tr,
                                              lyricsTrLang: trLang, lyricsBG: bg, shiftMs: shift, origin: origin, credit: LyricsCredit.read(&r))
        }
        return out
    }
}
