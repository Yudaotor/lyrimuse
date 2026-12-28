import SwiftUI

/// 歌词迷你窗的骨架:顶部信息、歌词、底边进度条、浮在歌词下沿的控制条。
///
/// 整列高度恒等于给它的高度:歌词那一块带 `minHeight: 0`,内容再高也只在自己那块里截,撑不高整列。
/// 进度条和控制条按底边摆,整列一撑高它们就跟着掉出窗外,所以别把这个 0 去掉。窗口矮到摆了顶部信息、歌词就剩不下
/// `minLyricsHeight` 时,顶部信息让位(07 章决策 253)。
public struct MiniWindowScaffold<Header: View, Lyrics: View, Bar: View, Deck: View>: View {
    /// 顶部信息让位后歌词从多低开始:悬停时右上角那颗窗口控件胶囊伸进内容区这么多,别压着第一行。
    static var headerlessTopInset: CGFloat { 12 }

    let deckReserve: CGFloat
    let deckBottomInset: CGFloat
    let barHeight: CGFloat
    let minLyricsHeight: CGFloat
    let header: Header
    let lyrics: Lyrics
    let bar: Bar
    let deck: Deck

    /// `deckReserve` 是歌词下面给控制条常驻留的那一格高(控制条关着是 0),`deckBottomInset` 是控制条离窗底多远,`barHeight` 是
    /// 窗底那条进度条多高:歌词下面至少留它那么高,不管它此刻画不画,开关它歌词不跳。
    public init(deckReserve: CGFloat, deckBottomInset: CGFloat, barHeight: CGFloat, minLyricsHeight: CGFloat, @ViewBuilder header: () -> Header,
                @ViewBuilder lyrics: () -> Lyrics, @ViewBuilder bar: () -> Bar, @ViewBuilder deck: () -> Deck) {
        self.deckReserve = deckReserve
        self.deckBottomInset = deckBottomInset
        self.barHeight = barHeight
        self.minLyricsHeight = minLyricsHeight
        self.header = header()
        self.lyrics = lyrics()
        self.bar = bar()
        self.deck = deck()
    }

    public var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                header
                lyrics.frame(maxWidth: .infinity, minHeight: minLyricsHeight, idealHeight: minLyricsHeight, maxHeight: .infinity)
                Color.clear.frame(height: max(deckReserve, barHeight))
            }
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.headerlessTopInset)
                lyrics.frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                Color.clear.frame(height: max(deckReserve, barHeight))
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) { bar }
        .overlay(alignment: .bottom) { deck.padding(.bottom, deckBottomInset) }
    }
}

/// 迷你窗控制条按窗宽收几档,从宽到窄;先收时间轴那颗胶囊里的「歌词」两个字,再收音量,别的键一颗不少。
public enum MiniDeckDensity: CaseIterable, Sendable {
    case full, withoutOffsetLabel, tight

    public var showsVolume: Bool { self != .tight }
    public var showsOffsetLabel: Bool { self == .full }
}

/// 迷你窗控制条:挑放得进窗宽的最宽一档。两端至少留 `edge`,胶囊的描边不贴窗边。
public struct MiniDeckRow<Content: View>: View {
    public static var edge: CGFloat { 6 }
    let content: (MiniDeckDensity) -> Content

    public init(@ViewBuilder content: @escaping (MiniDeckDensity) -> Content) { self.content = content }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            content(.full)
            content(.withoutOffsetLabel)
            content(.tight)
        }
        .padding(.horizontal, Self.edge)
    }
}
