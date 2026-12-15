import Foundation

/// 设置「翻译语言包」读完一轮状态之后怎么发布:系统翻译服务(translationd)冷启动、闲置退出后的头一轮查询会把
/// 已装的语言整体或部分报成没装,几秒内自愈(10 章决策 86)。一轮读数可疑时等几秒再读一遍,以第二遍为准。
public enum LanguagePackRecheck: Equatable {
    /// 照这一轮发布,不复查。
    case publish
    /// 先发布这一轮(界面不空着),过几秒再读一遍、以那一遍为准。
    case publishThenRecheck
    /// 这一轮不发布(界面留着上一次的读数),过几秒再读一遍、以那一遍为准。
    case recheckWithoutPublishing

    /// 复查前等多久。
    public static let delaySeconds: UInt64 = 5

    /// - Parameters:
    ///   - listed: 这一轮列出来的语言数(去掉不支持的之前)。
    ///   - installed: 这一轮报已装的语言数。
    ///   - lastPublishedInstalled: 这个进程里上一次发布的已装数;还没发布过是 nil。
    ///   - sameTarget: 上一次发布的跟这一轮是同一个目标语言。换了目标时上一次的已装数不能拿来比,按头一次读处理。
    public static func plan(listed: Int, installed: Int, lastPublishedInstalled: Int?, sameTarget: Bool = true)
        -> LanguagePackRecheck
    {
        guard listed > 0 else { return .publish }
        if installed == 0 { return .recheckWithoutPublishing }
        guard let last = lastPublishedInstalled, sameTarget else { return .publishThenRecheck }
        return installed < last ? .recheckWithoutPublishing : .publish
    }
}
