import Foundation

/// 窗口不出帧时停住的动画:SwiftUI 的动画、过渡只在窗口出帧时往前走,不出帧那段里起的过渡停在起点,重新出帧也不一定
/// 接着走完。宿主每次更新问 `pass`(返回真就关掉这次的隐式动画),出不出帧变了报 `renderingChanged`(返回真 = 该整份
/// 重建一次,清掉停在半路的过渡)。歌词预览的行容器用它(11 章决策 199)。
public struct StalledAnimationTracker: Sendable {
    /// 一次过渡最多走多久,留足余量:停住时离上一次出帧的更新还不到它,算停在半路。
    public static let inFlight: Double = 1.0
    /// 不出帧那段里有过更新,或者停住时刚好在一段过渡途中。
    public private(set) var stalled = false
    private var lastRenderingPass: Double?

    public init() {}

    /// 一次更新经过宿主。返回真 = 这次不做隐式动画。
    public mutating func pass(rendering: Bool, now: Double) -> Bool {
        guard !rendering else {
            lastRenderingPass = now
            return false
        }
        stalled = true
        return true
    }

    /// 出不出帧变了(或者宿主重新读了一次)。返回真 = 刚重新出帧、之前有过停住的过渡,该整份重建。
    public mutating func renderingChanged(_ rendering: Bool, now: Double) -> Bool {
        guard rendering else {
            if let last = lastRenderingPass, now - last < Self.inFlight { stalled = true }
            return false
        }
        guard stalled else { return false }
        stalled = false
        return true
    }
}
