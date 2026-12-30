import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 简介各来源的结论落盘:`lyrimuse-editorial-cache.json`,App 写、App 读,纯缓存(删了只是重新联网问)。
///
/// 每条记一个键(调用方拼:界面语言 + 来源 + 那一家的 id)、结论和取到的时刻。结论是值的 JSON;`nil` = 那一家明确没有。
/// 有正文的 `foundTTL` 后再问,明确没有的 `missingTTL` 后再问;没问成(网络、限流、形状不对)调用方不记。过期的读不出来,
/// 读文件、存盘时顺手丢掉;条目超过 `maxEntries` 时丢最早取到的。见 18 章决策 54。
public final class EditorialNotesDiskCache {
    public static let foundTTL: TimeInterval = 30 * 86_400
    public static let missingTTL: TimeInterval = 7 * 86_400
    public static let maxEntries = 20_000
    static let version = 1

    public static var defaultURL: URL { LyrimusePaths.cacheFile("lyrimuse-editorial-cache.json") }

    struct Entry: Codable, Equatable, Sendable {
        /// 值的 JSON;nil = 明确没有。
        var v: String?
        /// 取到的时刻(Unix 秒)。
        var at: Double
        /// 按「明确没有」算期限(值本身在,但里面要的那段正文没有)。
        var m: Bool?

        var missing: Bool { v == nil || m == true }

        func expired(_ now: Date) -> Bool {
            now.timeIntervalSince1970 - at >= (missing ? EditorialNotesDiskCache.missingTTL : EditorialNotesDiskCache.foundTTL)
        }
    }

    struct File: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    /// 记着的大头:放在只读映射表里不占内存,查到哪条解哪条。值 = 标记 1 字节 + 取到的时刻 8 字节 + 值的 JSON。
    struct Packed: Sendable {
        static let empty = Packed(table: .empty)
        private static let hasValue: UInt8 = 1, countsAsMissing: UInt8 = 2
        private static let headBytes = 9
        fileprivate let table: MappedTable

        var count: Int { table.count }

        private init(table: MappedTable) { self.table = table }

        /// 映射文件和内存都写不下时给 nil。
        init?(count: Int, _ entries: some Sequence<(String, Entry)>) {
            let builder = MappedTableBuilder(expected: count)
            var bytes: [UInt8] = []
            for (key, e) in entries {
                bytes.removeAll(keepingCapacity: true)
                bytes.append((e.v == nil ? 0 : Self.hasValue) | (e.m == true ? Self.countsAsMissing : 0))
                withUnsafeBytes(of: e.at.bitPattern) { bytes.append(contentsOf: $0) }
                if let v = e.v { bytes.append(contentsOf: v.utf8) }
                bytes.withUnsafeBytes { _ = builder.append(key, $0) }
            }
            guard let table = builder.finish() else { return nil }
            self.table = table
        }

        func key(at i: Int) -> String { table.key(at: i) }

        func entry(at i: Int) -> Entry {
            let raw = table.value(at: i)
            let flags = raw[0]
            let at = Double(bitPattern: raw.loadUnaligned(fromByteOffset: 1, as: UInt64.self))
            let v = flags & Self.hasValue == 0 ? nil
                : String(decoding: UnsafeRawBufferPointer(rebasing: raw[Self.headBytes...]), as: UTF8.self)
            return Entry(v: v, at: at, m: flags & Self.countsAsMissing == 0 ? nil : true)
        }

        func contains(_ key: String) -> Bool { table.find(key) != nil }

        subscript(key: String) -> Entry? { table.find(key).map(entry(at:)) }
    }

    /// 从盘上读到的内容(可以在后台读完再交给用它的那个线程)。
    public struct Contents: Sendable {
        let stored: Packed
        public static let empty = Contents(stored: .empty)
    }

    private var stored: Packed
    /// `stored` 之后记下的,盖过 `stored` 里同一个键;攒多了存盘时并进去(`adopt`)。
    private var fresh: [String: Entry] = [:]
    public private(set) var dirty = false

    public var count: Int { stored.count + fresh.keys.reduce(0) { $0 + (stored.contains($1) ? 0 : 1) } }

    /// 还没并进映射表的条数(自测看)。
    package var unsettledCount: Int { fresh.count }

    /// 读不到、解不开、版本对不上都当空的(只是重新联网问);过期的不要。
    public static func read(_ url: URL, now: Date = Date()) -> Contents {
        guard let file = FileIO.decodeJSON(File.self, from: url), file.version == version,
              let stored = Packed(count: file.entries.count, file.entries.lazy.filter { !$0.value.expired(now) }.map { ($0.key, $0.value) })
        else { return .empty }
        return Contents(stored: stored)
    }

    public init(_ contents: Contents = .empty) { stored = contents.stored }

    /// 后读到的盘上内容并进来:这边已经记着的(读盘期间刚取到的)留着。
    public func merge(_ contents: Contents) {
        for i in 0..<stored.count {
            let key = stored.key(at: i)
            if fresh[key] == nil { fresh[key] = stored.entry(at: i) }
        }
        stored = contents.stored
    }

    /// `.none` = 没记过或已过期;`.some(nil)` = 明确没有;`.some(v)` = 记着的值。值解不开当没记过。
    public func lookup<V: Decodable>(_ key: String, as _: V.Type, now: Date = Date()) -> V?? {
        guard let e = fresh[key] ?? stored[key], !e.expired(now) else { return .none }
        guard let json = e.v else { return .some(nil) }
        guard let data = json.data(using: .utf8), let value = try? JSONDecoder().decode(V.self, from: data) else { return .none }
        return .some(value)
    }

    /// 记一条结论:`value` 为 nil = 明确没有;`missing` 为 true 时值照存、期限按明确没有算。值编不出来时不记。
    public func store<V: Encodable>(_ key: String, _ value: V?, missing: Bool = false, now: Date = Date()) {
        var json: String?
        if let value {
            guard let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else { return }
            json = text
        }
        fresh[key] = Entry(v: json, at: now.timeIntervalSince1970, m: missing && json != nil ? true : nil)
        dirty = true
    }

    /// 要写盘的那一份:在用它的线程上取(`takeSnapshot`,不拷内容),去掉过期的、超过上限时丢最早取到的、整份编成 JSON
    /// (`encoded()`)都放到写盘的队列上做。
    public struct Snapshot: Sendable {
        /// 攒了这么多新记的、或要丢的,才重排一次映射表;条数少时按十六分之一算。
        private static let settleAfter = 64
        private static let encodeBatch = 256

        fileprivate let stored: Packed
        fileprivate let fresh: [String: Entry]
        fileprivate let now: Date

        private func kept() -> (stored: [Int], fresh: [String], dropped: Int) {
            var fromStored: [Int] = [], fromFresh: [String] = []
            var times: [Double] = []
            for i in 0..<stored.count where fresh[stored.key(at: i)] == nil {
                let e = stored.entry(at: i)
                guard !e.expired(now) else { continue }
                fromStored.append(i)
                times.append(e.at)
            }
            let split = times.count
            for (key, e) in fresh where !e.expired(now) {
                fromFresh.append(key)
                times.append(e.at)
            }
            let over = times.count - EditorialNotesDiskCache.maxEntries
            if over > 0 {
                let drop = Set(times.indices.sorted { times[$0] < times[$1] }.prefix(over))
                fromStored = fromStored.indices.filter { !drop.contains($0) }.map { fromStored[$0] }
                fromFresh = fromFresh.indices.filter { !drop.contains(split + $0) }.map { fromFresh[$0] }
            }
            return (fromStored, fromFresh, stored.count + fresh.count - fromStored.count - fromFresh.count)
        }

        private func entries(_ kept: (stored: [Int], fresh: [String], dropped: Int)) -> some Sequence<(String, Entry)> {
            let old = kept.stored.lazy.map { (stored.key(at: $0), stored.entry(at: $0)) }
            let new = kept.fresh.lazy.map { ($0, fresh[$0]!) }
            return [AnySequence(old), AnySequence(new)].lazy.joined()
        }

        /// 分批编,一次只在内存里摊开一批。
        public func encoded() -> Data? {
            var out = Data("{\"version\":\(EditorialNotesDiskCache.version),\"entries\":{".utf8)
            var batch: [String: Entry] = [:]
            var first = true
            func flush() -> Bool {
                guard !batch.isEmpty else { return true }
                return autoreleasepool {
                    guard let data = try? JSONEncoder().encode(batch) else { return false }
                    if !first { out.append(UInt8(ascii: ",")) }
                    first = false
                    out.append(data.dropFirst().dropLast())
                    batch.removeAll(keepingCapacity: true)
                    return true
                }
            }
            for (key, e) in entries(kept()) {
                batch[key] = e
                if batch.count >= Self.encodeBatch, !flush() { return nil }
            }
            guard flush() else { return nil }
            out.append(contentsOf: "}}".utf8)
            return out
        }

        /// 新记的并进映射表、丢掉不要的,得到的给 `adopt`;还不值得重排时给 nil。
        public func settled() -> Contents? {
            let kept = kept()
            let total = kept.stored.count + kept.fresh.count
            guard fresh.count + kept.dropped > min(Self.settleAfter, total / 16) else { return nil }
            return Packed(count: total, entries(kept)).map(Contents.init(stored:))
        }
    }

    /// 要写盘的内容。没改过返回 nil。
    public func takeSnapshot(now: Date = Date()) -> Snapshot? {
        guard dirty else { return nil }
        dirty = false
        return Snapshot(stored: stored, fresh: fresh, now: now)
    }

    /// 换上 `snapshot.settled()` 排好的那份;取快照之后又记下的留着。
    public func adopt(_ contents: Contents, from snapshot: Snapshot) {
        guard stored.table === snapshot.stored.table else { return }
        stored = contents.stored
        fresh = fresh.filter { snapshot.fresh[$0.key] != $0.value }
    }

    /// `takeSnapshot` 之后马上编码、重排(测试和不在意主线程的调用方用)。
    public func snapshotForSave(now: Date = Date()) -> Data? {
        guard let snapshot = takeSnapshot(now: now) else { return nil }
        if let contents = snapshot.settled() { adopt(contents, from: snapshot) }
        return snapshot.encoded()
    }

    /// 写盘没成:下一次存盘照样整份写(取快照时已经清了脏标记)。
    public func markDirty() { dirty = true }

    /// 原子写盘(先写临时文件再换名),目录不在就建。失败由 `FileIO` 记一次、返回 false。
    @discardableResult
    public static func write(_ data: Data, to url: URL) -> Bool {
        FileIO.createDirectory(url.deletingLastPathComponent()) && FileIO.write(data, to: url)
    }
}
