import CoreGraphics
import Darwin
import Foundation
import LyrimuseCoreLyrics

/// 按 `ScreenGeometryReport` 的屏幕和窗口列表算心跳带的刘海几何。见 14 章决策 332。
extension TelemetryNotch {
    /// 内建屏有刘海时的那份;别的屏、没有刘海、缺辅助区或屏幕范围时 nil。
    /// 窗口:不是自己进程、层级高于普通层(> 0)、跟刘海左右各外扩 `sideMargin`、往下 `ScreenGeometryReport.topBandHeight`
    /// 的那块相交;盖满整块屏的(锁屏、窗口服务器的全屏层)不算,只放行系统灵动岛那扇(`systemIslandProcess`)。去重后按层级
    /// 从高到低、同层按上沿和宽排,最多 `maxWindows` 扇,系统灵动岛那扇排在后面也留着。
    /// `executablePath` 只对挑中的窗口和盖满整屏的窗口调用。
    public static func make(screen: ScreenGeometryReport.Screen, entries: [ScreenGeometryReport.WindowServerEntry], ownPID: Int32,
                            executablePath: (Int32) -> String?) -> TelemetryNotch? {
        guard screen.isBuiltIn, screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              let bounds = screen.globalBounds, right.minX > left.maxX else { return nil }
        // 辅助区的坐标原点各系统版本不一定一致;左块总从屏幕左边起,按相对左块左沿的距离换到全局坐标。
        let notchMinX = bounds.minX + left.width
        let notchMaxX = bounds.minX + (right.minX - left.minX)
        let band = CGRect(x: notchMinX - sideMargin, y: bounds.minY,
                          width: notchMaxX - notchMinX + 2 * sideMargin, height: min(ScreenGeometryReport.topBandHeight, bounds.height))
        var picked: [Window] = []
        var islandWindow: Window?
        for entry in entries {
            let r = entry.bounds
            guard entry.ownerPID != ownPID, entry.layer > 0, r.width > 0, r.height > 0, r.intersects(band) else { continue }
            let process = processTag(executablePath: executablePath(entry.ownerPID))
            let fillsScreen = r.width >= bounds.width && r.height >= bounds.height
            guard !fillsScreen || process == systemIslandProcess else { continue }
            let window = Window(layer: entry.layer, width: points(r.width), height: points(r.height), top: points(r.minY - bounds.minY),
                                onScreen: entry.isOnScreen, process: process)
            if fillsScreen, islandWindow.map({ $0.layer < window.layer }) ?? true { islandWindow = window }
            if !picked.contains(window) { picked.append(window) }
        }
        picked.sort {
            if $0.layer != $1.layer { return $0.layer > $1.layer }
            if $0.top != $1.top { return $0.top < $1.top }
            return $0.width > $1.width
        }
        var kept = Array(picked.prefix(maxWindows))
        if let islandWindow, !kept.contains(islandWindow) { kept[kept.count - 1] = islandWindow }
        return TelemetryNotch(
            safeTop: points(screen.safeAreaInsets.top), auxLeft: points(left.width), auxRight: points(right.width),
            touch: screen.touchCapabilities.map { Int(min($0, 0xFFFF)) },
            width: points(screen.notchGeometry.notchWidth), height: points(screen.notchGeometry.notchHeight),
            windows: kept)
    }

    /// 进程的可执行文件路径(`proc_pidpath`,不要额外权限);取不到 nil。
    public static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
