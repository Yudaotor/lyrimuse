import Accelerate
import CoreGraphics
import LyrimuseCoreBase

// 歌词描边的计算:剪影高斯模糊往外胀一圈,再把透明度拉成实心、外沿留一像素过渡。
// SwiftUI 文字(`LyricTextStroke`)和图层行(`OverlayRowRaster`)都走这里。

/// 歌词描边的外沿参数。SwiftUI 文字和图层行(`OverlayScrollingLyricRow`)两条路都读这一份,粗细都取
/// `OverlayTextStrokeWidth` 的同一档,否则换行和滚动两种模式的描边粗细不一样。
public enum LyricsTextStrokeMetrics {
    /// 描边外沿 = 模糊剪影透明度 1% 的等值线,在直边上离字边 2.326σ。
    private static let edgeSigmas = 2.326

    /// 模糊剪影的透明度在 `lo...hi` 之间线性拉到 0...1,低于 lo 全透、高于 hi 实心。`width` 是这一档的 σ(点)。
    /// 区间按直边算:以外沿等值线为中心、横跨一个设备像素,所以描边粗细不随比例变,
    /// 外沿有一像素的过渡。别改回单一硬阈值:外沿二值化,1x 屏上是一格一格的锯齿。
    public static func alphaRamp(width: CGFloat, scale: CGFloat) -> (lo: Double, hi: Double) {
        let half = Double(0.5 / (width * max(scale, 1)))
        func tail(_ x: Double) -> Double { 0.5 * erfc(x / 2.0.squareRoot()) }
        return (tail(edgeSigmas + half), tail(edgeSigmas - half))
    }
}

public enum LyricStrokeMask {
    /// 剪影的 8 位透明度 → 描边的透明度(0...1)。`width` 是这一档的 σ(点),`opacity` 是字色自己的透明度:
    /// 半透明的字描边跟着细一点。拉伸在浮点的模糊结果上做:外沿那段透明度只有百分之几,先落成 8 位就只剩几级。
    public static func expand(_ silhouette: UnsafePointer<UInt8>, stride: Int = 1, width w: Int, height h: Int,
                              sigma width: CGFloat, scale: CGFloat, opacity: Double = 1) -> [Float] {
        let n = vDSP_Length(w * h)
        var plane = [Float](repeating: 0, count: w * h)
        vDSP_vfltu8(silhouette, stride, &plane, 1, n)
        var mask = PlaneFilter.blur(plane, width: w, height: h, sigma: Double(width * scale), edge: .clamp)
        let ramp = LyricsTextStrokeMetrics.alphaRamp(width: width, scale: scale)
        let k = 1 / (ramp.hi - ramp.lo)
        var gain = Float(k * opacity / 255), offset = Float(-ramp.lo * k), low: Float = 0, high: Float = 1
        vDSP_vsmsa(mask, 1, &gain, &offset, &mask, 1, n)
        vDSP_vclip(mask, 1, &low, &high, &mask, 1, n)
        return mask
    }

    /// 离屏那份内容摆在哪:`origin` 跟屏幕上是同一个坐标(负的加整数点挪正),`pixel` 是它取整后的整像素。
    /// 正文按「自己的坐标加各层留白」取整到像素,两份的加数一样,取整才落在同一格;只带小数部分的话,正好半个像素时
    /// 浮点尾数会让描边偏一格。
    public static func placement(_ origin: CGFloat, scale: CGFloat) -> (origin: CGFloat, pixel: CGFloat) {
        let o = origin < 0 ? origin + (-origin).rounded(.up) : origin
        return (o, (o * scale).rounded())
    }
}
