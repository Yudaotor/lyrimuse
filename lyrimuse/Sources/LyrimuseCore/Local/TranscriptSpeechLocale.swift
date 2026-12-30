import Foundation

/// 一种语言用哪一份识别语言包。系统给的列表没有固定顺序,这里先排序再选,同样的输入总选同一份。
public enum TranscriptSpeechLocale {
    /// 装好的优先;同一批里先挑系统所在地区的,再挑这种语言的默认地区,最后按标识排第一的。中文要简繁一致。
    public static func pick(for language: Locale.Language, installed: [Locale], supported: [Locale], region: Locale.Region?) -> Locale? {
        func same(_ l: Locale) -> Bool {
            guard l.language.languageCode == language.languageCode else { return false }
            guard language.languageCode?.identifier == "zh" else { return true }
            return Locale.Language(identifier: l.language.maximalIdentifier).script == Locale.Language(identifier: language.maximalIdentifier).script
        }
        let home = Locale.Language(identifier: language.maximalIdentifier).region
        func best(_ list: [Locale]) -> Locale? {
            let fit = list.filter(same).sorted { $0.identifier < $1.identifier }
            return fit.first { $0.region == region } ?? fit.first { $0.region == home } ?? fit.first
        }
        return best(installed) ?? best(supported)
    }
}
