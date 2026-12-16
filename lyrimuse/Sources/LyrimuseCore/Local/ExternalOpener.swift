import AppKit
import Foundation
import LyrimuseCoreBase
import os

/// 把链接 / 文件 / 文件夹交给系统打开(浏览器、访达、别的 App、系统设置)。App 侧一律走这里,别直接调单参数的
/// `NSWorkspace.shared.open(_:)`:那是同步版,要等 LaunchServices 定好由谁打开、把链接递过去才返回,浏览器冷启动、
/// 机器忙时主线程跟着等好几秒(selftest `external-open` 组的源码守卫拦新写的同步调用,14 章决策 334)。
/// 这里用带 configuration 的异步版,调用当场返回;打不开只在 `onFailure` 里说(回到主线程),默认只记日志。
@MainActor
public enum ExternalOpener {
    public typealias Completion = @Sendable (NSRunningApplication?, (any Error)?) -> Void
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "external-open")

    /// `debug/hold-opens`:开着时只记下地址、不打开(不落盘),记下的给 `debug/state` 的 `heldOpens` 读。
    public static var holding = false
    public static var held: [String] = []

    /// 真正交给系统的那一步;selftest 换成替身,验调用当场返回、配置对不对。
    public static var backend: (URL, NSWorkspace.OpenConfiguration, @escaping Completion) -> Void = { url, configuration, done in
        NSWorkspace.shared.open(url, configuration: configuration, completionHandler: done)
    }

    /// `activates: false` = 交给对方 App 但不把它带到前台(「稍后播放」这类不打断正在用的)。
    public static func open(_ url: URL, activates: Bool = true, onFailure: (@MainActor (NSError) -> Void)? = nil) {
        if holding {
            held.append(url.absoluteString)
            logger.notice("external open held \(url.absoluteString, privacy: .public)")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        backend(url, configuration) { _, error in
            guard let error else { return }
            let failure = error as NSError
            Task { @MainActor in
                logger.notice("external open failed \(url.absoluteString, privacy: .public): \(String(describing: failure), privacy: .public)")
                onFailure?(failure)
            }
        }
    }
}
