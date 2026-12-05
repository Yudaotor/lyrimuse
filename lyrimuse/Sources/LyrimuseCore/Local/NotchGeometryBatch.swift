import CoreGraphics
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 把一批对象的重算攒到最外层 `run` 结束时各算一次:批量期间调用方先 `deferIfBatching`,返回 true 就只登记、这次不算。
/// 嵌套的 `run` 只在最外层进入时跑一次 `prepare`(在 `body` 之前),最外层退出时对登记过的每个对象调一次 `flush`,
/// 同一个对象只调一次;对象弱引用,中途释放的不再调。灵动岛套用预设时用,见 05 章决策 195。
public final class DeferredRecomputeBatch<Member: AnyObject> {
    public private(set) var depth = 0
    private let pending = NSHashTable<Member>.weakObjects()

    public init() {}

    public func deferIfBatching(_ member: Member) -> Bool {
        guard depth > 0 else { return false }
        pending.add(member)
        return true
    }

    public func run(prepare: () -> Void, _ body: () -> Void, flush: (Member) -> Void) {
        if depth == 0 { prepare() }
        depth += 1
        defer {
            depth -= 1
            if depth == 0 {
                let members = pending.allObjects
                pending.removeAllObjects()
                for member in members { flush(member) }
            }
        }
        body()
    }
}

/// 灵动岛窗口在一批设置写进去之前先撑宽的那一下:宽 = 展开宽 + 两侧余量,取整同窗口几何重算(原点向下、宽向上),
/// 高度和底边不动。不比现在宽,或不在原地(水平中心差 1.5pt 以上,换屏、挪位置那种)时返回 nil,留给写完那一次重算。
public enum NotchWindowWidenAhead {
    public static func frame(current: CGRect, centerX: CGFloat, expandedWidth: CGFloat, margin: CGFloat) -> CGRect? {
        let width = expandedWidth + 2 * margin
        let frame = CGRect(x: (centerX - width / 2).rounded(.down), y: current.minY,
                           width: width.rounded(.up), height: current.height)
        guard frame.width > current.width + 0.5, abs(frame.midX - current.midX) < 1.5 else { return nil }
        return frame
    }
}
