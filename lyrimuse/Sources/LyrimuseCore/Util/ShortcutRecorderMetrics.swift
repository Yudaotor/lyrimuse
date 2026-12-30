import Foundation

/// 快捷键录制框的尺寸,和没录好时框里会出现的几句话。每句在每种语言里都要放得下(selftest settings-surfaces 组按字体量),
/// 放不下就换短译文,别加宽:快捷键页两列排,再宽左边的名字就要折成两行。
public enum ShortcutRecorderMetrics {
    public static let minimumWidth: Double = 96
    public static let height: Double = 24
    public static let textSize: Double = 11.5
    /// 一句话最多多宽:胶囊两头各留 3pt,不碰描边。
    public static let maxTextWidth: Double = 90

    public static let emptyKey = "未设置"
    public static let hoverKey = "点按录制"
    public static let recordingKey = "请按下快捷键…"
    public static let textKeys = [emptyKey, hoverKey, recordingKey]
}
