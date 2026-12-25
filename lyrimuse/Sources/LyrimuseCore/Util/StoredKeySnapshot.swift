import Foundation

/// 记下一组偏好键此刻存着的原值,之后原样放回:存过的写回原值,原来没存过的删掉。
/// `debug/checkpoint` / `debug/restore` 用:只按设置的当前值设回去的话,没存过的键会留下一个「正好等于默认值」的存值。
public struct StoredKeySnapshot {
    private let values: [String: Any]
    private let keys: [String]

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
