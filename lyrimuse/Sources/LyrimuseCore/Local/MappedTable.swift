import Foundation
import LyrimuseCoreBase

/// 只读的「键 → 一段字节」表。几万条的大表用它代替字典:内容写进一个建好就删掉名字的临时文件再只读映射,干净的映射页不算进程占用、
/// 内存紧张时系统直接丢掉、用到再读回。文件只在本进程里有效,不跨启动复用,不会过期也不会读到写了一半的。
/// 临时文件建不了、写不下(磁盘满)时整份退回内存,查到的结果一样。
///
/// 键的相等跟 `Dictionary<String, …>` 一致(Unicode 规范等价):先比字节,不等再按 `String` 比。
final class MappedTable: @unchecked Sendable {
    /// 一条的位置和校验值。值紧跟在键后面。
    struct Slot {
        var offset: UInt64
        var hash: UInt64
        var keySum: UInt64
        var valueSum: UInt64
        var keyLength: UInt32
        var valueLength: UInt32
    }

    static let empty = MappedTableBuilder().finish() ?? MappedTable()

    let count: Int
    /// 内容在映射文件里(false = 在内存里)。
    let isMapped: Bool
    private let base: UnsafeRawPointer
    private let length: Int
    private let slotsAt: Int
    private let keyBucketsAt: Int
    /// 按 `keySum` 查的那张桶表,建表时没要就是 nil。
    private let sumBucketsAt: Int?
    private let mask: Int

    private init() {
        count = 0
        isMapped = false
        base = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16))
        length = 0
        slotsAt = 0
        keyBucketsAt = 0
        sumBucketsAt = nil
        mask = 0
    }

    fileprivate init(base: UnsafeRawPointer, length: Int, isMapped: Bool, count: Int, slotsAt: Int, keyBucketsAt: Int,
                     sumBucketsAt: Int?, mask: Int) {
        self.base = base
        self.length = length
        self.isMapped = isMapped
        self.count = count
        self.slotsAt = slotsAt
        self.keyBucketsAt = keyBucketsAt
        self.sumBucketsAt = sumBucketsAt
        self.mask = mask
    }

    deinit {
        if isMapped { munmap(UnsafeMutableRawPointer(mutating: base), length) } else { base.deallocate() }
    }

    @inline(__always) func slot(_ i: Int) -> Slot {
        base.load(fromByteOffset: slotsAt + i * MemoryLayout<Slot>.stride, as: Slot.self)
    }

    private func keyBytes(_ s: Slot) -> UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(start: base + Int(s.offset), count: Int(s.keyLength))
    }

    func key(at i: Int) -> String { String(decoding: keyBytes(slot(i)), as: UTF8.self) }

    /// 只在表还活着时有效,别带出去。
    func value(at i: Int) -> UnsafeRawBufferPointer {
        let s = slot(i)
        return UnsafeRawBufferPointer(start: base + Int(s.offset) + Int(s.keyLength), count: Int(s.valueLength))
    }

    func find(_ key: String) -> Int? {
        guard count > 0 else { return nil }
        let hash = Self.hash(key)
        var bucket = Int(truncatingIfNeeded: hash) & mask
        while true {
            let v = base.load(fromByteOffset: keyBucketsAt + bucket * 4, as: UInt32.self)
            if v == 0 { return nil }
            let i = Int(v) - 1
            let s = slot(i)
            if s.hash == hash, Self.same(key, keyBytes(s)) { return i }
            bucket = (bucket + 1) & mask
        }
    }

    func find(keySum: UInt64) -> Int? {
        guard count > 0, let sumBucketsAt else { return nil }
        var bucket = Self.bucket(keySum: keySum, mask: mask)
        while true {
            let v = base.load(fromByteOffset: sumBucketsAt + bucket * 4, as: UInt32.self)
            if v == 0 { return nil }
            if slot(Int(v) - 1).keySum == keySum { return Int(v) - 1 }
            bucket = (bucket + 1) & mask
        }
    }

    static func hash(_ key: String) -> UInt64 { UInt64(bitPattern: Int64(key.hashValue)) }

    static func bucket(keySum: UInt64, mask: Int) -> Int {
        Int(truncatingIfNeeded: (keySum ^ (keySum >> 32)) &* 0x9E37_79B9_7F4A_7C15 >> 20) & mask
    }

    static func same(_ key: String, _ bytes: UnsafeRawBufferPointer) -> Bool {
        var key = key
        let sameBytes = key.withUTF8 { $0.count == bytes.count && ($0.isEmpty || memcmp($0.baseAddress!, bytes.baseAddress!, bytes.count) == 0) }
        return sameBytes || key == String(decoding: bytes, as: UTF8.self)
    }
}

/// 逐条往里写,最后 `finish()` 出一张 `MappedTable`。
final class MappedTableBuilder {
    /// 内容不到这么多就不建文件,直接放内存。
    static let fileThreshold = 64 << 10
    private static let flushBytes = 256 << 10

    private var slots: [MappedTable.Slot] = []
    private var buckets: [UInt32]
    private let indexesSums: Bool
    private let allowsFile: Bool
    private let directory: String
    /// 还没写进文件的那一段;不走文件时就是全部内容。
    private var pending: [UInt8] = []
    private var flushed = 0
    private var fd: Int32 = -1
    private var fileFailed = false
    /// 退回内存时已写进文件的那一段读不回来:整张表作废。
    private var broken = false

    /// `indexesSums`:要不要能按 `keySum` 查。`allowsFile` 为 false 时只放内存。
    init(expected: Int = 0, indexesSums: Bool = false, allowsFile: Bool = true,
         directory: String = NSTemporaryDirectory()) {
        self.indexesSums = indexesSums
        self.allowsFile = allowsFile
        self.directory = directory
        slots.reserveCapacity(expected)
        buckets = Array(repeating: 0, count: Self.bucketCount(expected))
    }

    deinit { if fd >= 0 { close(fd) } }

    var count: Int { slots.count }

    private static func bucketCount(_ n: Int) -> Int {
        var c = 16
        while c < n * 2 { c <<= 1 }
        return c
    }

    /// 已经有这个键时不写、给 false。
    @discardableResult
    func append(_ key: String, _ value: UnsafeRawBufferPointer, keySum: UInt64 = 0, valueSum: UInt64 = 0) -> Bool {
        if (slots.count + 1) * 2 > buckets.count { grow() }
        let hash = MappedTable.hash(key)
        let mask = buckets.count - 1
        var bucket = Int(truncatingIfNeeded: hash) & mask
        while buckets[bucket] != 0 {
            let s = slots[Int(buckets[bucket]) - 1]
            if s.hash == hash, holds(key, at: s) { return false }
            bucket = (bucket + 1) & mask
        }
        var key = key
        let offset = flushed + pending.count
        let keyLength = key.withUTF8 { pending.append(contentsOf: $0); return $0.count }
        pending.append(contentsOf: value)
        slots.append(.init(offset: UInt64(offset), hash: hash, keySum: keySum, valueSum: valueSum,
                           keyLength: UInt32(keyLength), valueLength: UInt32(value.count)))
        buckets[bucket] = UInt32(slots.count)
        if pending.count >= Self.flushBytes { flush() }
        return true
    }

    @discardableResult
    func append(_ key: String, _ value: String) -> Bool {
        var value = value
        return value.withUTF8 { append(key, UnsafeRawBufferPointer($0)) }
    }

    private func grow() {
        buckets = Array(repeating: 0, count: buckets.count * 2)
        let mask = buckets.count - 1
        for (i, s) in slots.enumerated() {
            var bucket = Int(truncatingIfNeeded: s.hash) & mask
            while buckets[bucket] != 0 { bucket = (bucket + 1) & mask }
            buckets[bucket] = UInt32(i + 1)
        }
    }

    private func holds(_ key: String, at s: MappedTable.Slot) -> Bool {
        let at = Int(s.offset), n = Int(s.keyLength)
        if at >= flushed {
            return pending.withUnsafeBytes { MappedTable.same(key, UnsafeRawBufferPointer(rebasing: $0[(at - flushed)..<(at - flushed + n)])) }
        }
        guard let bytes = readBack(at, n) else { broken = true; return true }
        return bytes.withUnsafeBytes { MappedTable.same(key, $0) }
    }

    private func readBack(_ offset: Int, _ n: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: n)
        var done = 0
        while done < n {
            let r = out.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, n - done, off_t(offset + done)) }
            if r < 0, errno == EINTR { continue }
            guard r > 0 else { return nil }
            done += r
        }
        return out
    }

    private func flush() {
        guard allowsFile, !fileFailed, !pending.isEmpty else { return }
        if fd < 0 {
            var path = Array((directory + "/lyrimuse-table-XXXXXX").utf8CString)
            fd = mkstemp(&path)
            guard fd >= 0 else { fileFailed = true; return }
            unlink(path)
        }
        var done = 0
        while done < pending.count {
            let r = pending.withUnsafeBytes { write(fd, $0.baseAddress! + done, $0.count - done) }
            if r < 0, errno == EINTR { continue }
            guard r > 0 else {
                // 写不下去:把已写进去的读回内存,后面都放内存
                fileFailed = true
                if flushed > 0 {
                    guard let head = readBack(0, flushed) else { broken = true; return }
                    pending = head + pending
                    flushed = 0
                }
                return
            }
            done += r
        }
        flushed += pending.count
        pending.removeAll(keepingCapacity: true)
    }

    private func pad(to alignment: Int) {
        while (flushed + pending.count) % alignment != 0 { pending.append(0) }
    }

    /// 写不进内存也写不进文件时给 nil。
    func finish() -> MappedTable? {
        let mask = buckets.count - 1
        pad(to: 16)
        let slotsAt = flushed + pending.count
        slots.withUnsafeBytes { pending.append(contentsOf: $0) }
        let keyBucketsAt = flushed + pending.count
        buckets.withUnsafeBytes { pending.append(contentsOf: $0) }
        var sumBucketsAt: Int?
        if indexesSums {
            var sums = [UInt32](repeating: 0, count: buckets.count)
            for (i, s) in slots.enumerated() {
                var bucket = MappedTable.bucket(keySum: s.keySum, mask: mask)
                while sums[bucket] != 0 { bucket = (bucket + 1) & mask }
                sums[bucket] = UInt32(i + 1)
            }
            sumBucketsAt = flushed + pending.count
            sums.withUnsafeBytes { pending.append(contentsOf: $0) }
        }
        pad(to: 16)
        let length = flushed + pending.count
        if length >= Self.fileThreshold { flush() }
        guard !broken else { return nil }
        func table(_ base: UnsafeRawPointer, mapped: Bool) -> MappedTable {
            MappedTable(base: base, length: length, isMapped: mapped, count: slots.count, slotsAt: slotsAt,
                        keyBucketsAt: keyBucketsAt, sumBucketsAt: sumBucketsAt, mask: mask)
        }
        if pending.isEmpty, flushed == length, let p = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), p != MAP_FAILED {
            return table(UnsafeRawPointer(p), mapped: true)
        }
        if flushed > 0 {
            guard let head = readBack(0, flushed) else { return nil }
            pending = head + pending
            flushed = 0
        }
        let p = UnsafeMutableRawPointer.allocate(byteCount: max(length, 16), alignment: 16)
        pending.withUnsafeBytes { p.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return table(UnsafeRawPointer(p), mapped: false)
    }
}

/// 「字符串 → 字符串」的 `MappedTable`。
public struct StringTable: Sendable, Equatable, ExpressibleByDictionaryLiteral {
    let table: MappedTable

    /// `directory`:临时文件建在哪(自测传写不了的目录)。
    public init(_ all: [String: String], directory: String = NSTemporaryDirectory()) {
        let builder = MappedTableBuilder(expected: all.count, directory: directory)
        for (k, v) in all { builder.append(k, v) }
        table = builder.finish() ?? .empty
    }

    public init(dictionaryLiteral elements: (String, String)...) {
        self.init(Dictionary(elements, uniquingKeysWith: { a, _ in a }))
    }

    public var count: Int { table.count }

    /// 内容在映射文件里(false = 内存里)。
    public var isMapped: Bool { table.isMapped }

    public subscript(key: String) -> String? {
        table.find(key).map { String(decoding: table.value(at: $0), as: UTF8.self) }
    }

    /// 摊开成字典(整份占内存,只给自测和比对用)。
    public var dictionary: [String: String] {
        var out: [String: String] = [:]
        out.reserveCapacity(count)
        for i in 0..<count { out[table.key(at: i)] = String(decoding: table.value(at: i), as: UTF8.self) }
        return out
    }

    public static func == (a: Self, b: Self) -> Bool { a.table === b.table || a.dictionary == b.dictionary }
}

/// 只跟键有关、算起来贵的结果(looseKey 之类)的记忆表:攒下的大头在 `StringTable` 里,新算的先放字典,`settled` 时并进去。
public struct MemoTable: Sendable {
    private var stored: StringTable = [:]
    private var fresh: [String: String] = [:]

    public init() {}

    public init(_ all: [String: String]) { stored = StringTable(all) }

    /// `fresh` 里没有 `stored` 有的键,相加就是条数。
    public var count: Int { stored.count + fresh.count }

    public subscript(key: String) -> String? {
        get { fresh[key] ?? stored[key] }
        set {
            guard let newValue, stored[key] == nil else { return }
            fresh[key] = newValue
        }
    }

    /// 新算的攒多了就并进表里;`keep` 不为 nil 时顺带只留它认的键。在后台调:要整份重写。
    public func settled(keep: ((String) -> Bool)? = nil) -> MemoTable {
        guard keep != nil || fresh.count > max(256, stored.count / 16) else { return self }
        let builder = MappedTableBuilder(expected: count)
        for i in 0..<stored.table.count {
            let k = stored.table.key(at: i)
            if keep?(k) != false { builder.append(k, stored.table.value(at: i)) }
        }
        for (k, v) in fresh where keep?(k) != false { builder.append(k, v) }
        guard let table = builder.finish() else { return self }
        var out = MemoTable()
        out.stored = StringTable(table: table)
        return out
    }

    public var dictionary: [String: String] { stored.dictionary.merging(fresh) { a, _ in a } }
}

extension StringTable {
    init(table: MappedTable) { self.table = table }
}
