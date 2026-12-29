import CoreGraphics

/// 「播放控制触发区域」:「悬停时显示播放控制」开着时,指针移到哪儿才露出那排按钮。见 04 章决策 149。
/// 锁定位置时露出的是解锁键,同一档说了算。
public enum OverlayHoverControlsTrigger: String, CaseIterable, Hashable, Sendable {
    /// 移到歌词文字上就露出来。没存过、存的值不认得都是这一档。
    case lyricsAndControls
    /// 移到按钮那一排(锁定时是解锁键)所在的位置才露出来,碰到歌词不露。
    case controlsOnly

    public static let `default` = OverlayHoverControlsTrigger.lyricsAndControls

    public static func stored(_ raw: String?) -> OverlayHoverControlsTrigger {
        raw.flatMap(Self.init(rawValue:)) ?? .default
    }
}

extension OverlayControlHitTest {
    /// 「仅按钮」档露出来之后,指针要离开胶囊这么远才收起,免得压着边沿来回闪。
    /// 要小于胶囊到歌词卡片的那道缝(4pt):不然指针已经到了歌词上还不收。
    public static let controlsOnlyExitMargin: CGFloat = 3

    /// 「仅按钮」档认的那一块:没锁定是画出来的胶囊(按钮之间的间隙也在里面),锁定时是解锁键。
    /// 还没上报(nil 或空矩形)就是没有,不找别的区域顶替。
    public static func controlsOnlyZone(
        positionLocked: Bool, controlsPill: CGRect?, controlRects: [OverlayControlID: CGRect]
    ) -> CGRect? {
        let zone = positionLocked ? controlRects[.unlockPill] : controlsPill
        return zone.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 控制排(锁定时是解锁键)此刻该不该露出来,两档的总入口。`nil` = 谁都没上报位置,调用点退回整窗判定;
    /// 「仅按钮」档不会返回 nil:位置没上报就不露。
    ///
    /// `layoutPending`:控制排刚换到卡片另一边、新矩形还没报来。「仅按钮」档这时维持原样,不拿差一格的旧矩形判。
    public static func controlsHoverHit(
        trigger: OverlayHoverControlsTrigger, at point: CGPoint, positionLocked: Bool,
        lyrics: CGRect?, controlsPill: CGRect?, controlRects: [OverlayControlID: CGRect], chrome: CGRect?,
        alreadyShowing: Bool, layoutPending: Bool
    ) -> Bool? {
        switch trigger {
        case .lyricsAndControls:
            return chromeHoverHit(at: point, lyrics: lyrics, chrome: chrome, alreadyShowing: alreadyShowing)
        case .controlsOnly:
            if layoutPending { return alreadyShowing }
            guard let zone = controlsOnlyZone(
                positionLocked: positionLocked, controlsPill: controlsPill, controlRects: controlRects)
            else { return false }
            let margin = alreadyShowing ? controlsOnlyExitMargin : 0
            return zone.insetBy(dx: -margin, dy: -margin).contains(point)
        }
    }
}
