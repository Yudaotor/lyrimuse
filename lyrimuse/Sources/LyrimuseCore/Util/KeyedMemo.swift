import Foundation

/// 按一个键记住上一次算出的值:键没变直接给,变了才重算。给 SwiftUI body 里那种「输入很少变、算一次不便宜」的派生数据用,
/// 放在 `@State` 里(引用类型,读写不触发重画)。只记最近一份。
public final class KeyedMemo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?
    /// 真算过几次(单测读)。
    public private(set) var computes = 0

    public init() {}

    public func value(for key: Key, compute: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let fresh = compute()
        computes += 1
        self.key = key
        value = fresh
        return fresh
    }
}
