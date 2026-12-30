import Foundation
import LyrimuseCoreBase

/// 一版缓存的全部条目:每条编成紧凑字节放在 `MappedTable` 里,用到哪条现解哪条。几万条解成对象常驻要一百多 MB。
/// 值语义、内容不变:刷新一次得到新的一份(`updating`),没变的那些条目跟上一份共用同一张表。
public struct EnrichEntries: Sendable, Sequence, ExpressibleByDictionaryLiteral {
    /// 攒在 `delta` 里的改动超过这么多条就并回一张表。
    static let deltaLimit = 512

    private let base: MappedTable
    /// 相对 `base` 改了、新增的条目。
    private let delta: MappedTable
    /// `base` 里删掉的、被 `delta` 顶掉的那几条的位置。
    private let hidden: Set<Int>
    /// 每条都带着校验值(能按增量刷新)。
    public let hasSums: Bool

    private init(base: MappedTable, delta: MappedTable, hidden: Set<Int>, hasSums: Bool) {
        self.base = base
        self.delta = delta
        self.hidden = hidden
        self.hasSums = hasSums
    }

    init(table: MappedTable, hasSums: Bool) {
        self.init(base: table, delta: .empty, hidden: [], hasSums: hasSums)
    }

    public init(_ all: [String: EnrichCacheEntry]) {
        let builder = MappedTableBuilder(expected: all.count)
        var w = RecordWriter()
        for (key, entry) in all { builder.append(key, entry, &w) }
        self.init(table: builder.finish() ?? .empty, hasSums: false)
    }

    public init(dictionaryLiteral elements: (String, EnrichCacheEntry)...) {
        self.init(Dictionary(elements, uniquingKeysWith: { a, _ in a }))
    }

    public var count: Int { base.count - hidden.count + delta.count }

    /// `delta` 里有几条(自测看增量刷新有没有沿用原来那张表)。
    public var deltaCount: Int { delta.count }

    public subscript(key: String) -> EnrichCacheEntry? {
        withRecord(key) { EnrichCacheEntry(record: $0) }
    }

    public func contains(_ key: String) -> Bool { withRecord(key) { _ in true } ?? false }

    func rank(_ key: String) -> EnrichRank? {
        withRecord(key) { var r = RecordReader($0); return EnrichRank(&r) }
    }

    func head(_ key: String) -> EnrichHead? {
        withRecord(key) { var r = RecordReader($0); return EnrichHead(&r) }
    }

    private func withRecord<T>(_ key: String, _ body: (UnsafeRawBufferPointer) -> T) -> T? {
        if let i = delta.find(key) { return body(delta.value(at: i)) }
        guard let i = base.find(key), !hidden.contains(i) else { return nil }
        return body(base.value(at: i))
    }

    private func forEachSlot(_ body: (MappedTable, Int) -> Void) {
        for i in 0..<base.count where hidden.isEmpty || !hidden.contains(i) { body(base, i) }
        for i in 0..<delta.count { body(delta, i) }
    }

    /// 逐条给 key 和排序用的几项,不解整条。
    func forEachRank(_ body: (String, EnrichRank) -> Void) {
        forEachSlot { t, i in
            var r = RecordReader(t.value(at: i))
            body(t.key(at: i), EnrichRank(&r))
        }
    }

    /// 逐条给 key 和开头那几项,不解整条。
    func forEachHead(_ body: (String, EnrichHead) -> Void) {
        forEachSlot { t, i in
            var r = RecordReader(t.value(at: i))
            body(t.key(at: i), EnrichHead(&r))
        }
    }

    /// 全部的 key,顺序不定。
    public var keys: [String] {
        var out: [String] = []
        out.reserveCapacity(count)
        forEachSlot { t, i in out.append(t.key(at: i)) }
        return out
    }

    public var underestimatedCount: Int { count }

    public func makeIterator() -> AnyIterator<(key: String, value: EnrichCacheEntry)> {
        var i = 0
        return AnyIterator {
            while i < base.count, !hidden.isEmpty, hidden.contains(i) { i += 1 }
            let (t, at) = i < base.count ? (base, i) : (delta, i - base.count)
            guard at < t.count else { return nil }
            i += 1
            return (t.key(at: at), EnrichCacheEntry(record: t.value(at: at)))
        }
    }

    // MARK: 按校验值刷新

    /// 一条在哪张表的哪个位置,连同它的校验值。
    struct Located {
        fileprivate let inDelta: Bool
        fileprivate let at: Int
        let valueSum: UInt64
    }

    func locate(keySum: UInt64) -> Located? {
        if let i = delta.find(keySum: keySum) { return Located(inDelta: true, at: i, valueSum: delta.slot(i).valueSum) }
        guard let i = base.find(keySum: keySum), !hidden.contains(i) else { return nil }
        return Located(inDelta: false, at: i, valueSum: base.slot(i).valueSum)
    }

    /// 新一版里见到过哪几条。
    struct Seen {
        private var base: [Bool]
        private var delta: [Bool]
        private(set) var count = 0

        init(_ e: EnrichEntries) {
            base = Array(repeating: false, count: e.base.count)
            delta = Array(repeating: false, count: e.delta.count)
        }

        /// 已经见过时给 false。
        mutating func mark(_ l: Located) -> Bool {
            if l.inDelta {
                guard !delta[l.at] else { return false }
                delta[l.at] = true
            } else {
                guard !base[l.at] else { return false }
                base[l.at] = true
            }
            count += 1
            return true
        }

        fileprivate func has(delta i: Int) -> Bool { delta[i] }
        fileprivate func has(base i: Int) -> Bool { base[i] }
    }

    /// 没见到的那几条的 key。
    func keys(notIn seen: Seen) -> [String] {
        guard seen.count < count else { return [] }
        var out: [String] = []
        for i in 0..<base.count where !seen.has(base: i) && !hidden.contains(i) { out.append(base.key(at: i)) }
        for i in 0..<delta.count where !seen.has(delta: i) { out.append(delta.key(at: i)) }
        return out
    }

    struct Change {
        let key: String
        let entry: EnrichCacheEntry
        let keySum: UInt64
        let valueSum: UInt64
    }

    /// 换上 `changed`、去掉 `removed` 的新一份;写不出来时给 nil。
    func updating(_ changed: [Change], removed: [String]) -> EnrichEntries? {
        let gone = Set(removed).union(changed.map(\.key))
        var hidden = hidden
        for key in gone { if let i = base.find(key) { hidden.insert(i) } }
        let merges = delta.count + changed.count > Self.deltaLimit || hidden.count > Self.deltaLimit
        let builder = MappedTableBuilder(expected: merges ? count + changed.count : delta.count + changed.count,
                                         indexesSums: hasSums, allowsFile: merges)
        func copy(_ t: MappedTable, _ i: Int) {
            let s = t.slot(i)
            builder.append(t.key(at: i), t.value(at: i), keySum: s.keySum, valueSum: s.valueSum)
        }
        if merges { for i in 0..<base.count where !hidden.contains(i) { copy(base, i) } }
        for i in 0..<delta.count where !gone.contains(delta.key(at: i)) { copy(delta, i) }
        var w = RecordWriter()
        for c in changed where !builder.append(c.key, c.entry, &w, keySum: c.keySum, valueSum: c.valueSum) { return nil }
        guard let table = builder.finish() else { return nil }
        return merges ? EnrichEntries(table: table, hasSums: hasSums)
            : EnrichEntries(base: base, delta: table, hidden: hidden, hasSums: hasSums)
    }

    /// 每条的校验值摊成字典(只给自测比对用)。
    public var fingerprints: EnrichIndexDiff.Fingerprints? {
        guard hasSums else { return nil }
        var out = EnrichIndexDiff.Fingerprints(values: [:], keys: [:])
        forEachSlot { t, i in
            let s = t.slot(i)
            out.values[s.keySum] = s.valueSum
            out.keys[s.keySum] = t.key(at: i)
        }
        return out
    }
}

extension MappedTableBuilder {
    /// `w` 是反复用的那块缓冲。
    @discardableResult
    func append(_ key: String, _ entry: EnrichCacheEntry, _ w: inout RecordWriter, keySum: UInt64 = 0, valueSum: UInt64 = 0) -> Bool {
        w.reset()
        entry.write(&w)
        return w.bytes.withUnsafeBytes { append(key, $0, keySum: keySum, valueSum: valueSum) }
    }
}
