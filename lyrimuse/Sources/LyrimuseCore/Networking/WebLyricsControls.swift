import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 副屏网页发回来的一次指针事件:`{"ptr":["d",u,v]}`,阶段是按下 `d` / 移动 `m` / 抬起 `u` / 取消 `c`,位置是画面上的
/// 相对位置(左上为原点)。拖到画面外面的位置夹回 0…1;离得太远或不是数就不认。见 19 章决策 4。
public struct WebLyricsPointer: Equatable, Sendable {
    public enum Phase: String, Sendable { case down = "d", move = "m", up = "u", cancel = "c" }

    public let phase: Phase
    public let point: CGPoint

    public init(phase: Phase, point: CGPoint) {
        self.phase = phase
        self.point = point
    }

    public static func parse(_ payload: Data) -> WebLyricsPointer? {
        guard payload.count <= 256,
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let triple = object["ptr"] as? [Any], triple.count == 3,
              let tag = triple[0] as? String, let phase = Phase(rawValue: tag),
              let u = (triple[1] as? NSNumber)?.doubleValue, let v = (triple[2] as? NSNumber)?.doubleValue,
              u.isFinite, v.isFinite, (-0.5...1.5).contains(u), (-0.5...1.5).contains(v) else { return nil }
        return WebLyricsPointer(phase: phase, point: CGPoint(x: min(max(u, 0), 1), y: min(max(v, 0), 1)))
    }

    /// 本机打开的副屏一律能点;别的设备要「允许局域网设备控制播放」开着。
    public static func permits(remoteIsLoopback: Bool, lanControlEnabled: Bool) -> Bool {
        remoteIsLoopback || lanControlEnabled
    }
}

/// 副屏网页发回来的一次滚轮 / 触控板滚动:`{"whl":[u,v,dy]}`,位置同 `WebLyricsPointer`,`dy` 是按画面高度算的
/// 相对滚动量(往下滚为正)。一次最多算两屏。
public struct WebLyricsWheel: Equatable, Sendable {
    public let point: CGPoint
    public let dy: Double

    public init(point: CGPoint, dy: Double) {
        self.point = point
        self.dy = dy
    }

    public static func parse(_ payload: Data) -> WebLyricsWheel? {
        guard payload.count <= 256,
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let triple = object["whl"] as? [NSNumber], triple.count == 3 else { return nil }
        let u = triple[0].doubleValue, v = triple[1].doubleValue, dy = triple[2].doubleValue
        guard u.isFinite, v.isFinite, dy.isFinite, (0...1).contains(u), (0...1).contains(v) else { return nil }
        return WebLyricsWheel(point: CGPoint(x: u, y: v), dy: min(max(dy, -2), 2))
    }
}

/// 副屏网页报自己看不看得见:`{"vis":0}` / `{"vis":1}`,连上时发一次,`visibilitychange` 时再发。标签页切到后台、
/// 窗口被整个盖住或最小化时浏览器报不可见。没报过的网页按看得见算。见 19 章决策 13。
public enum WebLyricsVisibility {
    public static func parse(_ payload: Data) -> Bool? {
        guard payload.count <= 64,
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let flag = object["vis"] as? NSNumber else { return nil }
        switch flag.doubleValue {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }
}

/// 副屏左栏那排播放控制的位置,照 `LyricsWindowView.playbackControls`:随机贴左缘、循环贴右缘,
/// 上一首 / 播放 / 下一首成组居中;各档尺寸同歌词窗口那一份 `LyricsTransportMetrics`(按封面边长算再夹值,乘「控件大小」)。
/// 坐标是左栏自己的,y 向下。
public struct WebLyricsControlsLayout: Equatable, Sendable {
    public enum Button: CaseIterable, Sendable { case shuffle, previous, playPause, next, repeatMode }

    /// 手指点得中的最小高度(点)。
    public static let minimumHitSize: CGFloat = LyricsTransportMetrics.minimumHitSize
    /// 命中区横向最多比格子宽出去这么多(每边)。
    public static let hitReach: CGFloat = LyricsTransportMetrics.hitReach

    public let modeFontSize: CGFloat
    public let skipFontSize: CGFloat
    public let playFontSize: CGFloat
    /// 每颗键占的格子(字形在格子里居中)。
    public let cells: [Button: CGRect]

    /// `skipGlyphWidth` 是上 / 下一首字形按 `skipFontSize` 排出来的宽(App 量好传进来);`factor` 是「控件大小」的倍数。
    public init(width w: CGFloat, rowTop: CGFloat, rowHeight: CGFloat, skipGlyphWidth: CGFloat, factor: CGFloat = 1) {
        let metrics = LyricsTransportMetrics(width: w, requested: factor)
        modeFontSize = metrics.modeFontSize
        skipFontSize = metrics.skipFontSize
        playFontSize = metrics.playFontSize
        let modeCell = metrics.modeCellWidth
        let playCell = metrics.playCellWidth
        let spacing = metrics.spacing
        let group = skipGlyphWidth * 2 + playCell + spacing * 2
        var x = (w - group) / 2
        func cell(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: rowTop, width: width, height: rowHeight) }
        var cells: [Button: CGRect] = [:]
        cells[.shuffle] = cell(0, modeCell)
        cells[.repeatMode] = cell(w - modeCell, modeCell)
        cells[.previous] = cell(x, skipGlyphWidth)
        x += skipGlyphWidth + spacing
        cells[.playPause] = cell(x, playCell)
        x += playCell + spacing
        cells[.next] = cell(x, skipGlyphWidth)
        self.cells = cells
    }

    /// 点中的键:格子横向往两边各扩到跟邻键的一半间距、最多 `hitReach`,两键之间没有点不中的空档;
    /// 竖向扩到至少 `minimumHitSize` 高。
    public func button(at point: CGPoint) -> Button? {
        let ordered: [Button] = [.shuffle, .previous, .playPause, .next, .repeatMode]
        for (i, b) in ordered.enumerated() {
            guard let c = cells[b] else { continue }
            let left = i > 0 ? cells[ordered[i - 1]].map { max(0, (c.minX - $0.maxX) / 2) } ?? Self.hitReach : Self.hitReach
            let right = i < ordered.count - 1
                ? cells[ordered[i + 1]].map { max(0, ($0.minX - c.maxX) / 2) } ?? Self.hitReach : Self.hitReach
            let growY = max(0, (Self.minimumHitSize - c.height) / 2)
            let hit = CGRect(x: c.minX - min(left, Self.hitReach), y: c.minY - growY,
                             width: c.width + min(left, Self.hitReach) + min(right, Self.hitReach), height: c.height + growY * 2)
            if hit.contains(point) { return b }
        }
        return nil
    }
}
