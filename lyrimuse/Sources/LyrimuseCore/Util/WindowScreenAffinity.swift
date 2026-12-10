import Foundation

/// 窗口跟盘上记的那块屏的关系。位置只认用户拖出来的那个:记的那块屏不在时窗口借别的屏显示、
/// 这期间不写盘,那块屏回来就送回去。歌词窗口(完整、迷你各记一份屏)和歌词管理用;悬浮歌词是同一套规则,
/// 按几何判断,见 OverlayPlacement。
public enum WindowScreenAffinity {
    public enum Action: Equatable, Sendable {
        case keep
        /// 记的那块屏不在了:标记借屏,之后的位置不写盘。
        case startBorrowing
        /// 正在借屏,记的那块屏回来了:按盘上的位置摆回去。
        case returnHome
    }

    /// - savedScreenID: 盘上记的那块屏;没存过是 nil。
    /// - connected: 现在接着的屏。
    public static func onScreensChanged(savedScreenID: String?, connected: Set<String>, borrowing: Bool) -> Action {
        guard let saved = savedScreenID else { return .keep }
        if connected.contains(saved) { return borrowing ? .returnHome : .keep }
        return borrowing ? .keep : .startBorrowing
    }

    /// 启动恢复刚把窗口摆回记的那块屏、还在落定期里时,窗口又被挪走了:不是用户挪的、记的那块屏还接着、
    /// 窗口却不在它上面 → 送回去,这次位置不写盘。SwiftUI 在我们恢复之后套用系统那份场景 frame,
    /// AppKit 认不出副屏会按比例摆到主屏(07 章决策 228)。
    /// - windowScreenID: 窗口此刻所在的屏;认不出是 nil。
    public static func shouldResettle(savedScreenID: String?, windowScreenID: String?, connected: Set<String>,
                                      userMoved: Bool) -> Bool {
        guard !userMoved, let saved = savedScreenID, connected.contains(saved) else { return false }
        return windowScreenID != saved
    }
}
