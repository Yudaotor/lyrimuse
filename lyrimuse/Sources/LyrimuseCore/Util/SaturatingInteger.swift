public extension FixedWidthInteger {
    /// 四舍五入取整,装不下时停在最大 / 最小值,不是数为 0。外面来的数(深链、播放器、网页、脚本回的)换成整数用它:
    /// `Int(_:)` 碰到 NaN、无穷大、超出范围的会直接崩。要把离谱的值当没有,用 `Int(exactly: 值.rounded())`。
    init(saturating value: Double) {
        let rounded = value.rounded()
        if let exact = Self(exactly: rounded) {
            self = exact
        } else {
            self = rounded.isNaN ? 0 : rounded < 0 ? .min : .max
        }
    }
}
