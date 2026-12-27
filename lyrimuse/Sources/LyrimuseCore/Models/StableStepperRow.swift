import SwiftUI

/// 「标签 · 数值 …… 重置 − ＋」这样一行:数值占固定宽,「重置」一直占位、按需显形。数值位数、正负号变化,「重置」
/// 出没都不挪右边那两颗,连点时第二下还落在同一颗上(07 章决策 252)。
public struct StableStepperRow<Title: View, Value: View, Reset: View, Steppers: View>: View {
    let valueWidth: CGFloat
    let showsReset: Bool
    let title: Title
    let value: Value
    let reset: Reset
    let steppers: Steppers

    public init(valueWidth: CGFloat, showsReset: Bool, @ViewBuilder title: () -> Title, @ViewBuilder value: () -> Value,
                @ViewBuilder reset: () -> Reset, @ViewBuilder steppers: () -> Steppers) {
        self.valueWidth = valueWidth
        self.showsReset = showsReset
        self.title = title()
        self.value = value()
        self.reset = reset()
        self.steppers = steppers()
    }

    public var body: some View {
        HStack(spacing: 4) {
            title
            value.frame(width: valueWidth, alignment: .leading)
            Spacer(minLength: 16)
            reset
                .opacity(showsReset ? 1 : 0)
                .allowsHitTesting(showsReset)
                .accessibilityHidden(!showsReset)
            steppers
        }
    }
}
