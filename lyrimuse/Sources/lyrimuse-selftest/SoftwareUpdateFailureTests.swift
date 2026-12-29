import Foundation
import LyrimuseCore

/// 更新没成时页面怎么说:阶段定标题,认得出的原因写界面语言,认不出的抄系统那句。
func runSoftwareUpdateFailureTests() {
    let sparkle = "SUSparkleErrorDomain"
    func error(_ domain: String, _ code: Int, _ under: NSError? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: "sys \(code)"]
        if let under { info[NSUnderlyingErrorKey] = under }
        return NSError(domain: domain, code: code, userInfo: info)
    }
    func classify(_ e: NSError, loaded: Bool = false) -> SoftwareUpdateFailure { SoftwareUpdateFailure.classify(e, sparkleDomain: sparkle, appcastLoaded: loaded) }
    func f(_ stage: SoftwareUpdateFailure.Stage, _ reason: SoftwareUpdateFailure.Reason) -> SoftwareUpdateFailure { SoftwareUpdateFailure(stage: stage, reason: reason) }
    let offline = error(NSURLErrorDomain, NSURLErrorNotConnectedToInternet)

    expectEqual(classify(error(sparkle, 2001, offline)), f(.check, .offline), "更新失败: 没读到更新信息就断网 = 没查成")
    expectEqual(classify(error(sparkle, 2001, offline), loaded: true), f(.update, .offline), "更新失败: 读到之后断网 = 没更新成")
    expectEqual([NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorSecureConnectionFailed].map {
        classify(error(sparkle, 2001, error(NSURLErrorDomain, $0))).reason
    }, Array(repeating: .serverUnreachable, count: 4), "更新失败: 超时、解析不到、连不上、证书不对都是连不上服务器")
    expectEqual(classify(error(sparkle, 2001, error("x", 1, offline))).reason, .offline, "更新失败: 原因埋了两层也找得到")
    expectEqual(classify(offline), f(.check, .offline), "更新失败: 不在 Sparkle 错误域里的网络错误也认")
    expectEqual([1000, 1002, 2001].map { classify(error(sparkle, $0)) }, Array(repeating: f(.check, .feedUnreadable), count: 3),
                "更新失败: 服务器答了但更新信息读不出来")
    expectEqual(classify(error(sparkle, 2001), loaded: true), f(.update, .downloadFailed), "更新失败: 更新包没下成")
    expectEqual([classify(error(sparkle, 1)), classify(error(sparkle, 3001), loaded: true), classify(error(sparkle, 3002), loaded: true)],
                [f(.check, .signature), f(.update, .signature), f(.update, .signature)], "更新失败: 签名不对")
    expectEqual([error(NSPOSIXErrorDomain, Int(ENOSPC)), error(NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), error(NSOSStatusErrorDomain, -34)].map {
        classify(error(sparkle, 3000, $0), loaded: true)
    }, Array(repeating: f(.update, .diskFull), count: 3), "更新失败: 磁盘满被包成解包错误时说磁盘")
    expectEqual(classify(error(sparkle, 3000), loaded: true), f(.update, .archiveDamaged), "更新失败: 解不开")
    expectEqual([1003, 1005].map { classify(error(sparkle, $0)) }, Array(repeating: f(.check, .notInApplications), count: 2), "更新失败: 不在「应用程序」里")
    expectEqual([4001, 4012].map { classify(error(sparkle, $0), loaded: true) }, Array(repeating: f(.update, .notPermitted), count: 2), "更新失败: 没权限")
    expectEqual(classify(error(sparkle, 4005), loaded: true), f(.update, .system("sys 4005")), "更新失败: 认不出的抄系统那句")
    expectEqual(classify(error(NSURLErrorDomain, NSURLErrorCancelled)).reason, .system("sys -999"), "更新失败: 取消不算连不上")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
    func source(_ rel: String) -> String { (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let page = source("Settings/SoftwareUpdatePage.swift")
    let manager = source("Settings/SparkleUpdaterManager.swift")
    expectEqual(sourceHas(page, "Text(Self.failureText(failure.reason))") && sourceHas(page, "Text(Self.failureTitle(failure.stage))"), true,
                "更新失败(契约): 页面的标题和原因都经分类")
    expectEqual([sourceCount(manager, "SoftwareUpdateFailure.classify("), sourceCount(manager, "flow = .failed(sourceState.failure(for: error as NSError, sparkleDomain: SUSparkleErrorDomain))")],
                [0, 1], "更新失败(契约): 当场失败的按这一轮的记录分类")
    let card = sourceBody("private var statusCard: some View", in: page)
    expectEqual(sourceHas(card, "if case .readyToInstall = updater.flow {") && sourceHas(card, "ViewThatFits(in: .horizontal)")
                && sourceCount(card, "actions.fixedSize()") == 3, true, "更新页(契约): 两颗按钮放不下就换行,按钮不截字")
    expectEqual(sourceHas(page, "HStack(alignment: .firstTextBaseline, spacing: 6) { Circle()"), true, "更新页(契约): 状态圆点对齐第一行")
    let release = sourceBody("private var currentReleaseCard: some View", in: page)
    expectEqual(sourceHas(release, "AppActions.shared.openWhatsNew?()") && sourceHas(release, "opensExternally: onGitHub") && !release.contains("ExternalOpener"), true,
                "更新页(契约): 看这一版改了什么跟别的入口走同一个动作")
    expectEqual(["1.16.0-beta.1", "1.16.0-rc.2", "1.16.0"].map { WhatsNew.releasePage(version: $0)?.absoluteString },
                ["https://github.com/Yudaotor/lyrimuse/releases/tag/v1.16.0-beta.1", "https://github.com/Yudaotor/lyrimuse/releases/tag/v1.16.0-rc.2", nil],
                "更新内容: 测试版开 GitHub Release 页,正式版开 App 里的窗口")
    let open = sourceBody("AppActions.shared.openWhatsNew = {", in: source("MenuBar/MenuBarSceneActions.swift"))
    expectEqual(sourceHas(open, "if let page = WhatsNew.releasePage(version: SparkleUpdaterManager.appVersionString) {\nExternalOpener.open(page)\nreturn\n}\nWindowActivation.openScene("), true,
                "更新内容(契约): 判断放在开窗口那一处,更新页、右键菜单、面板底栏、深链都经过它")

    // 换源重查没发出去,页面写回上一个源的错误:阶段按上一轮读没读到更新信息算,不能等记录清掉之后再算
    var state = UpdateSource.CheckState(preference: .auto, regionCode: "CN")
    state.appcastLoaded = true
    state.downloadFailed = true
    expectEqual(state.prepare(.download, after: error(sparkle, 2001), sparkleDomain: sparkle), f(.update, .downloadFailed), "更新失败: 下载失败后换源,记下的仍是没更新成")
    expectEqual(state.appcastLoaded, false, "更新失败: 归好类之后才清掉这一轮的记录")
    expectEqual(state.prepare(.appcast, after: error(sparkle, 2001, offline), sparkleDomain: sparkle), f(.check, .offline), "更新失败: 取更新信息失败后换源,记下的是没查成")
}
