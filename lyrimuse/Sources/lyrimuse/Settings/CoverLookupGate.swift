import LyrimuseCore

/// 视图画一行时当场查本机封面(`EnrichCacheReader.coverURL`)的几处用:查询要的索引还没备好时交给后台备,这一次先当没有,备好叫一次
/// `onReady` 重画。备着的期间再问不重复登记。
@MainActor
final class CoverLookupGate {
    private(set) var isWaiting = false

    /// 返回 true = 正在备,这一次先别查。
    func defers(_ onReady: @escaping @MainActor () -> Void) -> Bool {
        if isWaiting { return true }
        guard !EnrichCacheReader.coverLookupsReady else { return false }
        isWaiting = EnrichCacheReader.prepareCoverLookupsInBackground { [weak self] in
            self?.isWaiting = false
            onReady()
        }
        return isWaiting
    }
}
