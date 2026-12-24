import Foundation
import LyrimuseCore

/// 自测里不开偏好套件:`UserDefaults(suiteName:)` 写过一次就在 `~/Library/Preferences` 留一个 plist,清域、删文件都删不干净
/// (cfprefsd 会写回一份空的),套件名带 pid 时每跑一次多一个。隔离偏好用 `InMemoryUserDefaults.make()`;被测代码在后台队列上写
/// 偏好的,用标准域加带 pid 的键、测完逐个删。见 15 章决策 196。
func checkNoPreferenceSuites() {
    print("\n== 自测不留偏好文件 ==")
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".swift") }
    let opensSuite = ["UserDefaults(suiteName:", ".addSuite(named:", "CFPreferencesSetAppValue(", "CFPreferencesSetValue(", ".setPersistentDomain("]
    var found: [String] = []
    for file in files.sorted() {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8),
              opensSuite.contains(where: { sourceBytes(text, contain: $0) }) else { continue }
        // 引号里的不算:契约里会拿这几个写法当字面量去查 App 源码。
        let code = strippingCommentLines(text).replacingOccurrences(of: #""(?:[^"\\\n]|\\.)*""#, with: "", options: .regularExpression)
        found += opensSuite.filter { sourceBytes(code, contain: $0) }.map { "\(file): \($0)" }
    }
    expectEqual(files.count > 50, true, "自测不留偏好文件: 扫得到自测源码")
    expectEqual(found, [], "自测不留偏好文件: 没有哪个用例开偏好套件(改用 InMemoryUserDefaults.make())")
}
