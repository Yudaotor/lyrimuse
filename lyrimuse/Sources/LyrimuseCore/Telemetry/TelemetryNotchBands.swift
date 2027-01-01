import Foundation

/// 灵动岛的平时宽度、展开宽度、歌词字号报成的档位(`setting_values` 里的三项连续数值)。
///
/// 出厂值和内置预设定的值各自单独一档,其余按区间;报的是设置里存的值,不是耳朵下限、岛屏下限抬过之后画出来的宽度。
/// 档位名单在 `TelemetrySettingChoices.values`,跟 Worker 的 `SETTING_CHOICES` 逐字一致。档位怎么定的见 14 章决策 406。
public enum TelemetryNotchBands {
    /// 每档的下界(取整后比)和写法,从小到大;最后一档没有上界。
    struct Band: Equatable, Sendable {
        let from: Int
        let label: String
        var exact = false
    }

    /// 200 是「极简」压到的宽度,252 是出厂值,360 是两套居中预设的宽度,480 是「贴顶」抬到的宽度。旧的 350-479 档仍然接收其余宽度。
    static let steadyWidth = [Band(from: .min, label: "200"), Band(from: 201, label: "201-251"), Band(from: 252, label: "252"),
                              Band(from: 253, label: "253-299"), Band(from: 300, label: "300-349"), Band(from: 350, label: "350-479"),
                              Band(from: 360, label: "360", exact: true),
                              Band(from: 480, label: "480"), Band(from: 481, label: "481-800")]
    /// 482 是出厂值,582 是四套内置预设共用的展开宽度(`NotchStylePreset.builtInExpandedWidth`)。
    static let expandedWidth = [Band(from: .min, label: "200-399"), Band(from: 400, label: "400-481"), Band(from: 482, label: "482"),
                                Band(from: 483, label: "483-581"), Band(from: 582, label: "582"), Band(from: 583, label: "583-699"),
                                Band(from: 700, label: "700-800")]
    /// 13 是出厂值,范围见 `NotchLyricRowMetrics.mainFontSizeRange`。
    static let fontSize = [Band(from: .min, label: "11-12"), Band(from: 13, label: "13"), Band(from: 14, label: "14-15"),
                           Band(from: 16, label: "16-17"), Band(from: 18, label: "18-23"), Band(from: 24, label: "24-32")]

    static let bands: [String: [Band]] = ["notchContentWidth": steadyWidth, "notchExpandedContentWidth": expandedWidth,
                                          "notchFontSize": fontSize]

    /// 这一项的全部档位,从小到大;不是这三项为空。
    public static func labels(setting: String) -> [String] { bands[setting]?.map(\.label) ?? [] }

    /// 这一项设置的值落在哪一档;不是这三项、或值不是有限的数为 nil。
    public static func label(setting: String, value: Double) -> String? {
        guard let bands = bands[setting], value.isFinite else { return nil }
        let rounded = Int(min(max(value, -1_000_000), 1_000_000).rounded())
        return bands.last { $0.exact ? rounded == $0.from : rounded >= $0.from }?.label
    }
}
