import Foundation
import LyrimuseCoreBase

/// 触控栏的「更多」页:点歌词旁边的「⋯」键,整条换成这一页;左端收起键照旧(见 17 章决策 47)。
///
/// 系统的弹出式触控栏项(`NSPopoverTouchBarItem`,含长按弹出)在系统模态条里弹不出来:模拟器里调 `showPopover`,
/// 它自己报看得见,画面不变。所以换页是改展开条的 `defaultItemIdentifiers`,跟拨「显示封面」同一个入口。
public enum TouchBarMorePage {
    /// 这一页从左到右的一项。
    public enum Item: Hashable, Sendable {
        /// 回到歌词那一页。
        case back
        /// 播放进度:知道时长就显示,播放器不接受跳转时只显示、不能拖(同灵动岛的进度条)。
        case progress
        /// 进度左边的已放时间、右边的剩余时间:只在占满整条、放得下时有(`addingTimes`)。
        case elapsed
        case remaining
        /// 歌词校准:− 读数 +,步长同设置里的「微调步长」。没有歌词可调时不放(同灵动岛)。
        case offset
        case favorite
        case shuffle
        case `repeat`
        case volume
    }

    /// 这一页没有操作多久回到歌词那一页。
    public static let autoReturnDelayMs = 8_000
    /// 除了返回没有别的项之后,过多久才拿掉「⋯」键:换歌、换播放器的空当里歌名和时长会空一下,当场拿掉的话键和歌词那一格的宽会闪。
    public static let emptySettleMs = 1_000
    /// 这一页每颗键的宽(同三键的一格)。不占满整条时只有约 621pt,按默认宽度排,末尾几项会被系统藏掉(17 章决策 48)。
    public static let keyWidth: Double = 44
    /// 歌词校准中间那一格读数的宽:英文「Lyrics +10.0s」13pt 等宽数字放得下。
    public static let offsetReadoutWidth: Double = 96
    /// 歌词校准 − 读数 + 三格之间的间距。
    public static let offsetStackSpacing: Double = 4
    /// 两条滑杆最窄缩到多少(滑杆本身,不含下面两项)。
    public static let progressMinWidth: Double = 50
    public static let volumeMinWidth: Double = 60
    /// 滑杆那一项比滑杆本身宽出的两侧留白(系统定的,实测)。
    public static let sliderItemPadding: Double = 12
    /// 音量两端的喇叭图标连同间距(系统定的,实测)。
    public static let volumeAccessoriesWidth: Double = 60
    /// 不占满整条时给这一页的宽:系统模态条给 App 的那一块减去左端的 ✕(或自己那颗收起键)。
    public static let narrowPageWidth: Double = TouchBarLyricsStyle.systemModalWidth - TouchBarLyricsStyle.firstItemX

    /// 占满整条时给这一页的宽:整条减去左端的收起键,1st generation 再减去 esc 键那一格。
    public static func fullPageWidth(escapeKey: Bool) -> Double {
        let bar = escapeKey ? TouchBarLyricsStyle.fullWidthModalWidthWithEscapeKey - TouchBarLyricsStyle.escapeSlotWidth
                            : TouchBarLyricsStyle.fullWidthModalWidth
        return bar - TouchBarLyricsStyle.firstItemX
    }

    /// 时间那两格各自的宽:按这首时长的位数定(13pt 等宽数字,剩余时间前面多一个负号),放的过程中不随数字变。
    public static func timeLabelWidth(durationMs: Int) -> Double {
        let digits = NotchClockPhase.mmss(ms: durationMs).filter(\.isNumber).count
        return (Double(digits) * 8.5 + 14).rounded(.up)
    }

    /// 已放、剩余两段文字。先取整秒再相减,两边在同一刻翻,加起来恒等于总长;位置超出时长时停在末尾。
    public static func timeTexts(positionMs: Int, durationMs: Int) -> (elapsed: String, remaining: String) {
        let total = max(0, durationMs) / 1000
        let played = min(max(0, positionMs) / 1000, total)
        return (NotchClockPhase.mmss(ms: played * 1000), "-" + NotchClockPhase.mmss(ms: (total - played) * 1000))
    }

    /// 占满整条时在进度两边加上时间;没有进度、不知道时长,或者加上之后各项缩到最窄还是放不下,就原样返回。见 17 章决策 74。
    public static func addingTimes(to items: [Item], durationMs: Int, fullWidth: Bool, escapeKey: Bool) -> [Item] {
        guard fullWidth, durationMs > 0, let progress = items.firstIndex(of: .progress) else { return items }
        var timed = items
        timed.insert(.remaining, at: progress + 1)
        timed.insert(.elapsed, at: progress)
        return minimumWidth(of: timed, durationMs: durationMs) <= fullPageWidth(escapeKey: escapeKey) ? timed : items
    }

    /// 这几项都缩到最窄时连同间距要多宽。系统放不下时把显示优先级最低的那一档整档藏掉(同一档的几项一起藏,
    /// 不是逐项藏到放得下为止),所以全部七项按这个宽要放得进 `narrowPageWidth`(17 章决策 62)。`durationMs` 只有带时间时用到。
    public static func minimumWidth(of items: [Item], durationMs: Int = 0) -> Double {
        let widths = items.map { item -> Double in
            switch item {
            case .back, .favorite, .shuffle, .repeat: return keyWidth
            case .offset: return keyWidth * 2 + offsetStackSpacing * 2 + offsetReadoutWidth
            case .progress: return progressMinWidth + sliderItemPadding
            case .elapsed, .remaining: return timeLabelWidth(durationMs: durationMs)
            case .volume: return volumeMinWidth + sliderItemPadding + volumeAccessoriesWidth
            }
        }
        return widths.reduce(0, +) + TouchBarLyricsStyle.itemSpacing * Double(max(items.count - 1, 0))
    }

    /// 这一页放哪几项:返回一直在;进度只在知道这首多长时放;歌词校准只在有曲目、有歌词时间轴可调时放
    /// (`offersOffset`,规则同灵动岛和两处菜单的「歌词偏移」);喜欢、随机、循环、音量只放当前播放器
    /// 支持的(同灵动岛展开区:读数是 nil / 不能切那一档就不显示)。
    public static func items(hasDuration: Bool, offersOffset: Bool, supportsFavorite: Bool, canShuffle: Bool,
                             canRepeat: Bool, supportsVolume: Bool) -> [Item] {
        [.back]
            + (hasDuration ? [.progress] : [])
            + (offersOffset ? [.offset] : [])
            + (supportsFavorite ? [.favorite] : [])
            + (canShuffle ? [.shuffle] : [])
            + (canRepeat ? [.repeat] : [])
            + (supportsVolume ? [.volume] : [])
    }

    /// 除了返回还有没有别的项。没有时歌词那一页不放「⋯」键,正停在这一页就回到歌词(17 章决策 76)。
    public static func offersActions(_ items: [Item]) -> Bool { items.contains { $0 != .back } }
}
