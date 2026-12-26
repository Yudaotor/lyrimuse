import Foundation

/// 实时活动封面小图的账:哪张图写成了哪个文件、哪张正在编。只记账,编码、写盘、删文件都在 App 侧。
///
/// 播放器换歌时歌名先到、封面后到,头一拍手里还是上一首的图;同一张专辑的下一首又可能一直是同一张。两种此刻分不出来,
/// 所以图没换就沿用已有的文件、不重新编码,跟别的展示面留着旧封面等新的到一致;等到这首没有图(nil)就当场不给。
public struct LiveActivityArtworkLedger {
    /// 弱引用:图放掉之后地址可能被新图复用,拿地址比会把新图当成编过的。
    private weak var image: AnyObject?
    private var track = ""
    private var shown: (track: String, name: String)?
    private var encoding = false
    /// 编过、还没清掉的文件可能留在盘上。
    public private(set) var mayHaveFiles = false

    public init() {}

    /// 交给系统的文件名;这首没有封面、或头一张还没编好时 nil。
    public func name(for track: String) -> String? {
        shown.flatMap { $0.track == track ? $0.name : nil }
    }

    /// 这首的封面正在编,手里又没有别的能先用:此刻发出去只能是音符。
    public func isPending(for track: String) -> Bool {
        encoding && self.track == track && name(for: track) == nil
    }

    /// 正显示着的那个文件,不管是哪一首的:换上新的之前别删。
    public var shownName: String? { shown?.name }

    /// 此刻手里是这张图。返回 true:要编码,编完调 `finish`。
    public mutating func update(image next: AnyObject?, track: String) -> Bool {
        guard let next else {
            image = nil
            shown = nil
            encoding = false
            return false
        }
        self.track = track
        if image === next {
            if !encoding, let current = shown { shown = (track, current.name) }
            return false
        }
        image = next
        encoding = true
        mayHaveFiles = true
        return true
    }

    /// `image` 编完了,`name` 为 nil 是没写成。返回 true:文件名变了,内容要重发。编的时候又换了图的不算。
    public mutating func finish(_ finished: AnyObject, name: String?) -> Bool {
        guard encoding, image === finished else { return false }
        encoding = false
        let before = self.name(for: track)
        shown = name.map { (track, $0) }
        return self.name(for: track) != before
    }

    /// 清掉全部记录;文件由调用方删。
    public mutating func reset() {
        self = LiveActivityArtworkLedger()
    }
}
