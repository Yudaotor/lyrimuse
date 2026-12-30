import CoreGraphics
import Foundation

/// 「播放控制触发区域」:「悬停时显示播放控制」开着时,指针移到哪儿才露出那排按钮。见 04 章决策 149。
/// 锁定位置时露出的是解锁键,同一档说了算。
public enum OverlayHoverControlsTrigger: String, CaseIterable, Hashable, Sendable {
    /// 移到歌词文字上就露出来。没存过、存的值不认得都是这一档。
    case lyricsAndControls
    /// 移到按钮那一排所在的位置才露出来,碰到歌词不露。锁定时认的还是那一整排,不只是解锁键。
    case controlsOnly

    public static let `default` = OverlayHoverControlsTrigger.lyricsAndControls

    public static func stored(_ raw: String?) -> OverlayHoverControlsTrigger {
        raw.flatMap(Self.init(rawValue:)) ?? .default
    }
}

/// 控制排的尺寸。视图照它排,锁定时也用它算出没画出来的那一整排有多宽。
public enum OverlayControlsRow {
    public static let buttonSize: CGFloat = 19
    /// 播放键和解锁键。
    public static let primaryButtonSize: CGFloat = 22
    public static let spacing: CGFloat = 5
    public static let dividerWidth: CGFloat = 1
    public static let horizontalPadding: CGFloat = 2
    /// 播放键以外固定有的键:上一首、下一首、展开、调整宽度、设置、锁定、关闭。
    public static let plainButtonCount = 7

    public static func width(hasFavorite: Bool) -> CGFloat {
        let plain = CGFloat(plainButtonCount + (hasFavorite ? 1 : 0))
        // 一排里还有播放键和竖线,间隔数 = 件数 − 1。
        return primaryButtonSize + plain * buttonSize + dividerWidth + (plain + 1) * spacing + horizontalPadding * 2
    }
}

/// 控制排这一刻的样子。
public struct OverlayControlsState: Equatable, Sendable {
    /// 露不露(锁定时露的是解锁键)。
    public var showing: Bool
    /// 指针压在哪一颗看得见的键上。
    public var hovered: OverlayControlID?
    /// 这扇窗接不接点击;不接就穿透到下层。
    public var takesClicks: Bool

    public init(showing: Bool, hovered: OverlayControlID?, takesClicks: Bool) {
        self.showing = showing
        self.hovered = hovered
        self.takesClicks = takesClicks
    }
}

/// 判控制排露不露、接不接点击要用的几块矩形(窗口本地坐标)。没上报的是 nil。
public struct OverlayControlsLayout: Equatable, Sendable {
    public var lyrics: CGRect?
    /// 没锁定时的那条胶囊。
    public var controlsPill: CGRect?
    /// 锁定时,没锁定的话那条胶囊会占的位置。
    public var lockedRow: CGRect?
    public var controlRects: [OverlayControlID: CGRect]
    /// 默认档露着时的命中区(`OverlayControlHitTest.chromeHoverZone`)。`lockedRow` 不并进去。
    public var chrome: CGRect?

    public init(lyrics: CGRect?, controlsPill: CGRect?, lockedRow: CGRect?,
                controlRects: [OverlayControlID: CGRect], chrome: CGRect?) {
        self.lyrics = lyrics
        self.controlsPill = controlsPill
        self.lockedRow = lockedRow
        self.controlRects = controlRects
        self.chrome = chrome
    }
}

extension OverlayControlHitTest {
    /// 「仅按钮」档露出来之后,指针要离开胶囊这么远才收起,免得压着边沿来回闪。
    /// 要小于胶囊到歌词卡片的那道缝(4pt):不然指针已经到了歌词上还不收。
    public static let controlsOnlyExitMargin: CGFloat = 3

    /// 「仅按钮」档认的那一块:没锁定是画出来的胶囊(按钮之间的间隙也在里面),锁定时是同一条胶囊会占的位置。
    /// 还没上报(nil 或空矩形)就是没有,不找别的区域顶替。
    public static func controlsOnlyZone(positionLocked: Bool, controlsPill: CGRect?, lockedRow: CGRect?) -> CGRect? {
        let zone = positionLocked ? lockedRow : controlsPill
        return zone.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 控制排(锁定时是解锁键)此刻该不该露出来,两档的总入口。`nil` = 谁都没上报位置,调用点退回整窗判定;
    /// 「仅按钮」档不会返回 nil:位置没上报就不露。
    ///
    /// `layoutPending`:控制排刚换到卡片另一边、或刚锁定 / 解锁,新矩形还没报来。「仅按钮」档这时维持原样,不拿差一格的旧矩形判。
    public static func controlsHoverHit(
        trigger: OverlayHoverControlsTrigger, at point: CGPoint, positionLocked: Bool,
        layout: OverlayControlsLayout, alreadyShowing: Bool, layoutPending: Bool
    ) -> Bool? {
        switch trigger {
        case .lyricsAndControls:
            return chromeHoverHit(at: point, lyrics: layout.lyrics, chrome: layout.chrome, alreadyShowing: alreadyShowing)
        case .controlsOnly:
            if layoutPending { return alreadyShowing }
            guard let zone = controlsOnlyZone(
                positionLocked: positionLocked, controlsPill: layout.controlsPill, lockedRow: layout.lockedRow)
            else { return false }
            let margin = alreadyShowing ? controlsOnlyExitMargin : 0
            return zone.insetBy(dx: -margin, dy: -margin).contains(point)
        }
    }

    /// 指针在这一点时控制排露不露、压着哪一颗、这扇窗接不接点击。鼠标移动和各种重判都走这里。
    ///
    /// `sidePending`:控制排换了边在等新矩形。`lockSwitch`:刚锁定 / 解锁的那一小段,按钮矩形是另一种状态的时候
    /// 不认压着哪一颗;同一处的连击还没断时接着接点击。
    public static func controlsState(
        at point: CGPoint, insideWindow: Bool, layout: OverlayControlsLayout,
        trigger: OverlayHoverControlsTrigger, positionLocked: Bool, hoverControlsEnabled: Bool, adjustingWidth: Bool,
        alreadyShowing: Bool, sidePending: Bool, lockSwitch: OverlayLockSwitch, now: TimeInterval
    ) -> OverlayControlsState {
        let lockPending = lockSwitch.layoutPending(now: now)
        let showing = insideWindow
            && (controlsHoverHit(
                    trigger: trigger, at: point, positionLocked: positionLocked, layout: layout,
                    alreadyShowing: alreadyShowing, layoutPending: sidePending || lockPending) ?? true)
        let hovered = lockPending ? nil : hoveredControl(
            at: point, in: layout.controlRects, insideWindow: insideWindow, hovering: showing,
            positionLocked: positionLocked, hoverControlsEnabled: hoverControlsEnabled, adjustingWidth: adjustingWidth)
        return OverlayControlsState(
            showing: showing, hovered: hovered,
            takesClicks: hovered != nil || lockSwitch.holdsClicks(now: now))
    }
}
