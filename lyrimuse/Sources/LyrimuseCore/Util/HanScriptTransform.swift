import Foundation

/// 简繁转换,结果跟系统 ICU 的 `Hans-Hant` / `Hant-Hans`(`CFStringTransform`、`StringTransform` 的
/// `Simplified-Traditional` / `Traditional-Simplified` 是同一对)逐字相同。规则由 `scripts/gen-han-script-rules.py` 从 ICU 导出。
///
/// 别改回直接调 ICU:它的转换器建过一次,两张表就一直占着约 4 MB;这里的表在程序的只读段里,不算进程占用(见 15 章决策 225)。
public enum HanScriptTransform {
    /// 简体转繁体(ICU `Hans-Hant`)。
    public static func toTraditional(_ text: String) -> String { HanScriptRules.simplifiedToTraditional.apply(to: text) }

    /// 繁体转简体(ICU `Hant-Hans`)。
    public static func toSimplified(_ text: String) -> String { HanScriptRules.traditionalToSimplified.apply(to: text) }

    /// 没按键的字节序排好(二分会漏)的那几组的词长(selftest 对账用)。
    public static func unsortedGroups(toTraditional: Bool) -> [Int] {
        (toTraditional ? HanScriptRules.simplifiedToTraditional : HanScriptRules.traditionalToSimplified).unsortedGroups
    }
}

/// 一个方向的规则。从左往右走,每个位置先试看前后文的,再试最长的词,最后试单字;换完从后面接着走,换出来的字不再转。
struct HanScriptRuleSet: Sendable {
    /// 前后一个字落在给定的字里才换(空 = 不看)。前文看的是已经转好的字。
    struct Context: Sendable {
        let key: [UInt8]
        let before: String
        let after: String
        let value: [UInt8]

        init(key: String, before: String, after: String, value: String) {
            self.key = Array(key.utf8)
            self.before = before
            self.after = after
            self.value = Array(value.utf8)
        }
    }

    /// 第 n 项是 n+1 个字的词:定长记录(键、值各 3(n+1) 个字节)按键的字节序排好。
    private let groups: [StaticString]
    /// 键或值是四个字节的单字。
    private let wide: [[UInt8]: [UInt8]]
    private let contexts: [Context]

    init(groups: [StaticString], wide: [(String, String)], contexts: [Context]) {
        self.groups = groups
        self.wide = Dictionary(wide.map { (Array($0.0.utf8), Array($0.1.utf8)) }, uniquingKeysWith: { first, _ in first })
        self.contexts = contexts
    }

    var unsortedGroups: [Int] {
        groups.indices.filter { n in
            let table = groups[n].utf8Start, bytes = (n + 1) * 3, size = groups[n].utf8CodeUnitCount
            guard size > 0, size % (bytes * 2) == 0 else { return true }
            return stride(from: bytes * 2, to: size, by: bytes * 2).contains { memcmp(table + $0 - bytes * 2, table + $0, bytes) >= 0 }
        }.map { $0 + 1 }
    }

    func apply(to text: String) -> String {
        var text = text
        return text.withUTF8 { source -> String? in
            // 规则里的字都在 U+2E80 以后,UTF-8 首字节不小于 0xE2。
            guard source.contains(where: { $0 >= 0xE2 }) else { return nil }
            return convert(source)
        } ?? text
    }

    private func convert(_ source: UnsafeBufferPointer<UInt8>) -> String? {
        guard let base = source.baseAddress else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(source.count + 8)
        var changed = false
        var i = 0
        while i < source.count {
            let lead = source[i]
            guard lead >= 0xE2 else {
                out.append(lead)
                i += 1
                continue
            }
            let width = lead >= 0xF0 ? 4 : 3
            if width == 3, let (value, length) = match(base + i, remaining: source.count - i, output: out) {
                switch value {
                case .table(let bytes): out.append(contentsOf: bytes)
                case .bytes(let bytes): out.append(contentsOf: bytes)
                }
                changed = true
                i += length
                continue
            }
            let end = min(i + width, source.count)
            if let value = wide[Array(source[i..<end])] {
                out.append(contentsOf: value)
                changed = true
            } else {
                out.append(contentsOf: source[i..<end])
            }
            i = end
        }
        return changed ? String(decoding: out, as: UTF8.self) : nil
    }

    private enum Value {
        case table(UnsafeBufferPointer<UInt8>)
        case bytes([UInt8])
    }

    private func match(_ at: UnsafePointer<UInt8>, remaining: Int,
                       output: [UInt8]) -> (value: Value, length: Int)? {
        for context in contexts where context.key.count <= remaining && memcmp(at, context.key, context.key.count) == 0 {
            let length = context.key.count
            if !context.before.isEmpty {
                guard let previous = Self.lastScalar(output), context.before.unicodeScalars.contains(previous) else { continue }
            }
            if !context.after.isEmpty {
                guard let next = Self.firstScalar(at + length, remaining: remaining - length),
                      context.after.unicodeScalars.contains(next) else { continue }
            }
            return (.bytes(context.value), length)
        }
        for n in stride(from: min(groups.count, remaining / 3), to: 1, by: -1) {
            if let value = lookup(at, group: groups[n - 1], bytes: n * 3) { return (.table(value), n * 3) }
        }
        guard remaining >= 3, let single = groups.first, let value = lookup(at, group: single, bytes: 3) else { return nil }
        return (.table(value), 3)
    }

    private func lookup(_ key: UnsafePointer<UInt8>, group: StaticString, bytes: Int) -> UnsafeBufferPointer<UInt8>? {
        let table = group.utf8Start
        var low = 0
        var high = group.utf8CodeUnitCount / (bytes * 2)
        while low < high {
            let middle = (low + high) / 2
            let record = table + middle * bytes * 2
            let order = memcmp(record, key, bytes)
            if order == 0 { return UnsafeBufferPointer(start: record + bytes, count: bytes) }
            if order < 0 { low = middle + 1 } else { high = middle }
        }
        return nil
    }

    private static func lastScalar(_ bytes: [UInt8]) -> Unicode.Scalar? {
        String(decoding: bytes.suffix(4), as: UTF8.self).unicodeScalars.last
    }

    private static func firstScalar(_ at: UnsafePointer<UInt8>, remaining: Int) -> Unicode.Scalar? {
        String(decoding: UnsafeBufferPointer(start: at, count: min(4, max(0, remaining))), as: UTF8.self).unicodeScalars.first
    }
}
