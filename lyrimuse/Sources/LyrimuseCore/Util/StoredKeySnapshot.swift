import Foundation

/// 记下一组偏好键此刻存着的原值,之后原样放回:存过的写回原值,原来没存过的删掉。
/// `debug/checkpoint` / `debug/restore` 用:只按设置的当前值设回去的话,没存过的键会留下一个「正好等于默认值」的存值。
public struct StoredKeySnapshot {
    fileprivate let values: [String: Any]
    fileprivate let keys: [String]

    public init(keys: [String], in defaults: UserDefaults) {
        self.keys = keys
        values = keys.reduce(into: [:]) { $0[$1] = defaults.object(forKey: $1) }
    }

    /// 放回去,返回动过的键。值没变的不写。
    @discardableResult
    public func restore(in defaults: UserDefaults) -> [String] {
        keys.filter { key in
            let now = defaults.object(forKey: key)
            guard let old = values[key] else {
                if now != nil { defaults.removeObject(forKey: key) }
                return now != nil
            }
            if let now, (now as AnyObject).isEqual(old) { return false }
            defaults.set(old, forKey: key)
            return true
        }
    }
}

/// 记过点之后每条深链写了哪些偏好键:写之前、写之后各是什么。没还原就退出 App 时只退回此刻还等于「写之后」的那些:
/// 之后用户自己改过的、深链从没碰过的都不动。见 14 章决策 378。
public struct StoredKeyWrites {
    private var writes: [String: (before: Any?, after: Any?)] = [:]

    public init() {}

    /// 一条深链前后各拍的一份:不一样的键就是它写的。接着上一次写的再写,起点仍是头一次写之前;中间用户改过的,从用户改的那份算起。
    public mutating func note(from before: StoredKeySnapshot, to after: StoredKeySnapshot) {
        for key in after.keys where !Self.same(before.values[key], after.values[key]) {
            if let last = writes[key], Self.same(last.after, before.values[key]) {
                writes[key] = (last.before, after.values[key])
            } else {
                writes[key] = (before.values[key], after.values[key])
            }
        }
    }

    /// 退回去,返回动过的键(按名字排)。
    @discardableResult
    public func undo(in defaults: UserDefaults) -> [String] {
        writes.keys.sorted().filter { key in
            guard let write = writes[key], Self.same(defaults.object(forKey: key), write.after),
                  !Self.same(write.before, write.after) else { return false }
            if let before = write.before { defaults.set(before, forKey: key) } else { defaults.removeObject(forKey: key) }
            return true
        }
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return (a as AnyObject).isEqual(b)
        default: return false
        }
    }
}
