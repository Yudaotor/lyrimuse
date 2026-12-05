import CoreGraphics
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 挂在灵动岛卡片下沿下面的几块面板(声音面板、「+」列表、简介浮框):上沿贴卡片下沿下面 `gap`。卡片开着面板时也会变高变矮
/// (歌词晚到、换歌后这首有没有词 / 时长、进出广告),窗口按最大形态留高、不会挪,所以由控制器在卡片下沿变了时叫面板跟上。
/// 见 05 章决策 200。
public enum NotchCardPanelFollow {
    /// 卡片下沿变了多少以内不重摆。
    public static let tolerance: Double = 0.5

    /// 卡片下沿此刻在 `cardBottom`(屏幕坐标,y 朝上)时面板上沿该在哪;跟面板现在的上沿 `current` 差不到 `tolerance` 时为 nil,不用重摆。
    public static func topEdge(cardBottom: Double, gap: Double, current: Double) -> Double? {
        let next = cardBottom - gap
        return abs(next - current) < tolerance ? nil : next
    }
}

/// 灵动岛展开卡顶行音浪点开的声音面板:能不能开、什么时候收回、点设备切不切、面板横向摆在哪、滑杆按在哪算多少、
/// `debug/notch-sound-panel` 的命令。面板窗口与内容在 App 侧 `NotchSoundPanelWindow`,开关状态在灵动岛控制器。见 05 章决策 198。
public enum NotchSoundPanel {
    /// 指针离开卡片和面板多久后收回,同就地编辑(`NotchQuickEdit.leaveExitSeconds`)。
    public static let leaveCloseSeconds = NotchQuickEdit.leaveExitSeconds
    /// 面板宽度。
    public static let width: Double = 260
    /// 面板上沿与卡片下沿的间隙,同「+」列表:指针从卡片移进面板时赶得上收起前那一点点延迟。
    public static let gap: Double = 4
    /// 面板外侧边比音浪外侧边再往外这么多(贴右耳时面板右沿、贴左耳时面板左沿)。
    public static let outerInset: Double = 10
    /// 面板离屏幕可用区左右边至少这么远。
    public static let screenMargin: Double = 8
    /// 音浪命中区比音浪本身四边各放宽这么多。
    public static let hitOutset: Double = 6

    /// 能不能开 / 还能不能开着:窗口开着且看得见、有曲目、画着音浪、没在就地编辑快捷操作。
    public static func allowed(visible: Bool, surfaceVisible: Bool, hasTrack: Bool, showsEqualizer: Bool, quickEditing: Bool) -> Bool {
        visible && surfaceVisible && hasTrack && showsEqualizer && !quickEditing
    }

    /// 音浪此刻接不接点击:卡片展开着、没在就地编辑。收起态 / 稳态那份不接,点下去照旧没反应。
    public static func waveClickable(expanded: Bool, quickEditing: Bool) -> Bool {
        expanded && !quickEditing
    }

    /// 面板开着、指针不在卡片上也不在面板上:该开始倒数收回。
    public static func shouldCountDownLeave(open: Bool, cardHovered: Bool, panelHovered: Bool) -> Bool {
        open && !cardHovered && !panelHovered
    }

    /// 面板开着时卡片上按下鼠标键的处理。
    public enum PointerOutcome: Equatable, Sendable {
        /// 照常往下发。
        case pass
        /// 收回面板,这一下吞掉(连同它的松手)。
        case close
    }

    /// 面板开着时,按在音浪上照常往下发(由音浪自己的点击收回);按在卡片别处收回、这一下吞掉。面板关着一律照常往下发。
    /// 位置落在窗口外的按下(合成事件同一下会先派一次窗口外的坐标)不算按在卡片别处,照常往下发。
    public static func pointerDown(open: Bool, onWave: Bool, inWindow: Bool) -> PointerOutcome {
        open && inWindow && !onWave ? .close : .pass
    }

    /// 点了某台设备要不要真去切默认输出:已经是当前那台就不切。
    public static func shouldSelect(_ id: UInt32, current: UInt32?) -> Bool {
        id != current
    }

    /// `select=<序号>` 对应哪台设备:序号按面板列表的顺序从 0 数,越界为 nil。
    public static func device(at index: Int, in ids: [UInt32]) -> UInt32? {
        ids.indices.contains(index) ? ids[index] : nil
    }

    /// 面板左沿的横坐标(屏幕坐标)。音浪在卡片右半边时面板右沿对着音浪右沿再往外 `outerInset`,在左半边时面板左沿对着音浪左沿
    /// 再往外 `outerInset`;再夹进屏幕可用区(左右各留 `screenMargin`)。
    public static func originX(waveMinX: Double, waveMaxX: Double, cardMidX: Double, visibleMinX: Double, visibleMaxX: Double,
                               width: Double = width) -> Double {
        let onRight = (waveMinX + waveMaxX) / 2 >= cardMidX
        let x = onRight ? waveMaxX + outerInset - width : waveMinX - outerInset
        let lower = visibleMinX + screenMargin, upper = visibleMaxX - screenMargin - width
        guard upper >= lower else { return lower }
        return min(max(x, lower), upper)
    }

    /// 自绘滑杆:按在 `x`(滑杆左沿起)处对应的值,0～1。两头各让出半个滑块,轨道没有可走的行程时为 0。
    public static func fraction(at x: Double, width: Double, knob: Double) -> Double {
        let travel = width - knob
        guard travel > 0 else { return 0 }
        return min(1, max(0, (x - knob / 2) / travel))
    }

    /// 收回面板的原因,只进日志。
    public enum CloseReason: String, Sendable {
        case toggle, blankClick = "blank-click", outsideClick = "outside-click", pointerLeft = "pointer-left"
        case unavailable, windowMoved = "window-moved", spaceChanged = "space-changed", debug
    }

    /// `debug/notch-sound-panel` 的一条命令,跟点音浪、点设备那一行走同一个入口。
    public enum Command: Equatable, Sendable {
        case open
        case close
        /// 点列表里第几台(从 0 数,按面板列表的顺序)。
        case select(Int)

        /// 从查询参数读,一次只认一个动作。
        public init?(query value: (String) -> String?) {
            let names = ["open", "close", "select"].filter { value($0) != nil }
            guard names.count == 1 else { return nil }
            switch names[0] {
            case "open", "close":
                guard value(names[0]).flatMap(LyrimuseDeepLink.parseBool) == true else { return nil }
                self = names[0] == "open" ? .open : .close
            default:
                guard let index = value("select").flatMap(Int.init), index >= 0 else { return nil }
                self = .select(index)
            }
        }

        public var queryItems: [URLQueryItem] {
            switch self {
            case .open: return [URLQueryItem(name: "open", value: "1")]
            case .close: return [URLQueryItem(name: "close", value: "1")]
            case let .select(index): return [URLQueryItem(name: "select", value: String(index))]
            }
        }
    }
}
