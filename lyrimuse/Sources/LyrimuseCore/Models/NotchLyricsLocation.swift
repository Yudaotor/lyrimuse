/// 灵动岛「歌词放在」四档:歌词行 / 耳朵 / 顶行 / 不显示。见 05 章决策 172。
///
/// 不单独存,由两样现有设置合成:有一只耳朵在画当前句(`NotchEarLyricLines.showsCurrentLine`,「歌词」「当前句」都算)就是「耳朵」,
/// 这时歌词行和顶行本来就按不显示画(`NotchLyricsPlacement.presentation`);否则照「收起时显示歌词」三档
/// (`np:notchShowLyrics` + `np:notchLyricsInTopRow`)。只放了「下一句」的耳朵不算:当前句仍在歌词行 / 顶行。
public enum NotchLyricsLocation: String, CaseIterable, Sendable {
    case lyricRow
    case ears
    case topRow
    case hidden

    public init(placement: NotchLyricsPlacement, left: NotchEarLyricModule?, right: NotchEarLyricModule?) {
        if NotchEarLyricLines.showsCurrentLine(left: left, right: right) {
            self = .ears
            return
        }
        switch placement {
        case .belowRow: self = .lyricRow
        case .topRow: self = .topRow
        case .hidden: self = .hidden
        }
    }

    /// 选这一档时三档写成什么;「耳朵」不动三档(nil),切回去时回到原来那一档。
    public var placement: NotchLyricsPlacement? {
        switch self {
        case .lyricRow: return .belowRow
        case .ears: return nil
        case .topRow: return .topRow
        case .hidden: return .hidden
        }
    }

    /// 这只耳朵的模块会画当前句(「歌词」「当前句」),切出「耳朵」时要换回去。「下一句」不算。
    public static func holdsCurrentLine(_ module: NotchEarLyricModule?) -> Bool {
        module == .alternating || module == .current
    }

    /// 切到这一档时两只耳朵怎么变。`Module` 是 App 的耳朵模块,`lyric` 把它映成歌词模块(不是歌词模块时 nil)。
    ///
    /// - 切到「耳朵」:已经是「耳朵」(用户自己配的组合)时不动;否则记住此刻两耳的模块,两耳都设成 `lyrics`(左右轮流)。
    /// - 从「耳朵」切到别的档:画当前句的那只耳朵换回记住的模块;没记住、或记住的也画当前句时换成 `fallback`
    ///   (默认模块,不是歌词模块)。放「下一句」或非歌词模块的那只不动。用过的记忆清掉。
    /// - 别的档之间切:耳朵不动,记忆原样留着。
    public func earSwitch<Module: Equatable>(current: NotchEarPair<Module>, remembered: NotchEarPair<Module>?,
                                             lyrics: Module, fallback: NotchEarPair<Module>,
                                             lyric: (Module) -> NotchEarLyricModule?) -> NotchLyricsEarSwitch<Module> {
        let inEars = NotchEarLyricLines.showsCurrentLine(left: lyric(current.left), right: lyric(current.right))
        if self == .ears {
            guard !inEars else { return NotchLyricsEarSwitch(ears: current, remembered: remembered) }
            return NotchLyricsEarSwitch(ears: NotchEarPair(left: lyrics, right: lyrics), remembered: current)
        }
        guard inEars else { return NotchLyricsEarSwitch(ears: current, remembered: remembered) }
        func restored(_ now: Module, _ saved: Module?, _ fallback: Module) -> Module {
            guard Self.holdsCurrentLine(lyric(now)) else { return now }
            if let saved, !Self.holdsCurrentLine(lyric(saved)) { return saved }
            return fallback
        }
        return NotchLyricsEarSwitch(
            ears: NotchEarPair(left: restored(current.left, remembered?.left, fallback.left),
                               right: restored(current.right, remembered?.right, fallback.right)),
            remembered: nil)
    }

    /// 在左右耳浮层里直接改一只耳朵的模块之后记忆怎么变:这一改让「耳朵」档进来了,记住改之前的两耳(之后切回别的档回到它);
    /// 让「耳朵」档没了,清掉记忆(用户自己选了模块);进出都不涉及时原样留着。
    public static func rememberedAfterEarEdit<Module: Equatable>(before: NotchEarPair<Module>, after: NotchEarPair<Module>,
                                                                 remembered: NotchEarPair<Module>?,
                                                                 lyric: (Module) -> NotchEarLyricModule?) -> NotchEarPair<Module>? {
        let wasInEars = NotchEarLyricLines.showsCurrentLine(left: lyric(before.left), right: lyric(before.right))
        let isInEars = NotchEarLyricLines.showsCurrentLine(left: lyric(after.left), right: lyric(after.right))
        switch (wasInEars, isInEars) {
        case (false, true): return before
        case (true, false): return nil
        default: return remembered
        }
    }
}

/// 左右两只耳朵各一个值。
public struct NotchEarPair<Module: Equatable>: Equatable {
    public var left: Module
    public var right: Module
    public init(left: Module, right: Module) {
        self.left = left
        self.right = right
    }
}

/// 切「歌词放在」之后两只耳朵的模块和记忆(nil = 清掉)。
public struct NotchLyricsEarSwitch<Module: Equatable>: Equatable {
    public var ears: NotchEarPair<Module>
    public var remembered: NotchEarPair<Module>?
    public init(ears: NotchEarPair<Module>, remembered: NotchEarPair<Module>?) {
        self.ears = ears
        self.remembered = remembered
    }
}
