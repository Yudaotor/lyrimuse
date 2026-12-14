import Foundation

/// 图片经重定向拿到时(Cover Art Archive 307 → archive.org 302 → 随机主机 200),URLCache 只按最终地址存,
/// 下次按原地址请求永远查不到、三跳全走网络。这里按原地址再存一份合成的 200,下次同一个 URLCache 直接从本地出。
/// 见 12 章决策 185。
public enum RedirectCacheAlias {
    /// 原地址那份最多存多久。Cover Art Archive 的地址不按内容哈希(封面会被编辑换掉),不照 Last.fm 图床那样存十年。
    public static let maxAgeCap: TimeInterval = 30 * 86_400

    /// 原地址那份该存多少秒;nil = 不存:没重定向、最终不是 200、服务器说别存(`no-store` / `no-cache` / `max-age=0`)。
    /// 服务器给了 `max-age` 取它和 `maxAgeCap` 小的那个,没给按 `maxAgeCap`。
    public static func maxAge(requested: URL, response: HTTPURLResponse) -> TimeInterval? {
        guard response.statusCode == 200, let final = response.url, final != requested else { return nil }
        guard let control = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() else { return maxAgeCap }
        var age: TimeInterval?
        for part in control.split(separator: ",") {
            let token = part.trimmingCharacters(in: .whitespaces)
            if token == "no-store" || token == "no-cache" { return nil }
            if token.hasPrefix("max-age="), let n = TimeInterval(token.dropFirst("max-age=".count)) { age = n }
        }
        guard let age else { return maxAgeCap }
        guard age > 0 else { return nil }
        return min(age, maxAgeCap)
    }

    /// 按 `requested` 存一份 `data`。返回存了没有。
    @discardableResult
    public static func store(data: Data, response: URLResponse, requested: URL, in cache: URLCache, now: Date = Date()) -> Bool {
        guard let http = response as? HTTPURLResponse, let age = maxAge(requested: requested, response: http) else { return false }
        var headers = ["Cache-Control": "max-age=\(Int(age))", "Date": httpDate(now), "Content-Length": String(data.count)]
        if let type = http.value(forHTTPHeaderField: "Content-Type") { headers["Content-Type"] = type }
        guard let synthetic = HTTPURLResponse(url: requested, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else { return false }
        cache.storeCachedResponse(CachedURLResponse(response: synthetic, data: data, userInfo: nil, storagePolicy: .allowed),
                                  for: URLRequest(url: requested))
        return true
    }

    static func httpDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: date)
    }
}
