import AppKit
import CoreServices
import LyrimuseCoreBase

/// 直接按进程号给一个在跑的 App 发 Apple Event。
///
/// 按进程号寻址的事件,目标进程没了只会报错,系统不会去启动它。发给浏览器的都走这里,别改回 osascript:AppleScript 的
/// `tell application id` 和 JXA 的 `Application(进程号)` 在连接断掉以后都会重连,重连就是把刚退出的 App 重新启动、还抢到前台;
/// 脚本里先判 `is running`、按错误码退出都拦不住(有时一个错都不报)。见 02 章决策 424。
public struct AppleEventTarget: Sendable {
    /// 发一条事件没成的几种情形。
    public enum Failure: Error, Equatable, Sendable {
        /// 目标进程没了,或者连接失效(-600 / -609)。
        case gone
        /// 对方收下了、到点没回(-1712)。
        case timedOut
        /// 整件事的时限用完了,这一条没发。
        case outOfTime
        /// 对方或系统回的别的错误。
        case failed(code: Int, message: String)

        /// 后面的事件也不用再发了。
        public var endsConversation: Bool { self == .gone || self == .outOfTime }
    }

    public let pid: pid_t
    /// 整件事到这一刻为止,每条事件的等待时长不超过剩下的。
    public let deadline: Date

    public init(pid: pid_t, timeLimit: TimeInterval) {
        self.pid = pid
        deadline = Date().addingTimeInterval(timeLimit)
    }

    /// 没在跑返回 nil。
    public init?(bundleID: String, timeLimit: TimeInterval) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated && $0.processIdentifier > 0 }) else { return nil }
        self.init(pid: app.processIdentifier, timeLimit: timeLimit)
    }

    /// 发一条事件、等回应,返回回应里的结果(没有结果为 nil)。同步阻塞,别在主线程上调。
    @discardableResult
    public func send(_ eventClass: String, _ eventID: String, _ parameters: [(String, NSAppleEventDescriptor)] = [],
                     timeout: TimeInterval = 120) throws -> NSAppleEventDescriptor? {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw Failure.outOfTime }
        let event = NSAppleEventDescriptor(eventClass: Self.code(eventClass), eventID: Self.code(eventID),
                                           targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        for (key, value) in parameters { event.setParam(value, forKeyword: Self.code(key)) }
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, Self.dontReconnect], timeout: min(timeout, remaining))
        } catch {
            throw Self.failure(code: (error as NSError).code, message: error.localizedDescription)
        }
        if let code = reply.paramDescriptor(forKeyword: Self.code("errn"))?.int32Value, code != 0 {
            throw Self.failure(code: Int(code), message: reply.paramDescriptor(forKeyword: Self.code("errs"))?.stringValue ?? "")
        }
        return reply.paramDescriptor(forKeyword: Self.code("----"))
    }

    /// 错误码 → `Failure`。
    public static func failure(code: Int, message: String) -> Failure {
        switch code {
        case Int(procNotFound), Int(connectionInvalid): return .gone
        case Int(errAETimeout): return .timedOut
        default: return .failed(code: code, message: message)
        }
    }

    /// `kAEDontReconnect`:连接断了不重连。`NSAppleEventDescriptor.SendOptions` 里没有这一项。
    public static let dontReconnect = NSAppleEventDescriptor.SendOptions(rawValue: 0x80)

    /// 四字符码。
    public static func code(_ s: String) -> FourCharCode {
        s.utf8.prefix(4).reduce(0) { $0 << 8 | FourCharCode($1) }
    }
}

/// 拼对象说明符(「窗口 1 的标签页 3」的「URL」)。
enum AppleEventObject {
    /// App 本身。
    static let application = NSAppleEventDescriptor.null()

    /// 第 `index` 个(从 1 数)。
    static func element(_ type: String, _ index: Int, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(type, form: "indx", data: NSAppleEventDescriptor(int32: Int32(clamping: index)), of: container)
    }

    /// 每一个。
    static func every(_ type: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        var all = AppleEventTarget.code("all ")
        let data = NSAppleEventDescriptor(descriptorType: AppleEventTarget.code("abso"), bytes: &all, length: 4) ?? .null()
        return specifier(type, form: "indx", data: data, of: container)
    }

    static func element(_ type: String, id: NSAppleEventDescriptor, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(type, form: "ID  ", data: id, of: container)
    }

    static func property(_ name: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier("prop", form: "prop", data: NSAppleEventDescriptor(typeCode: AppleEventTarget.code(name)), of: container)
    }

    private static func specifier(_ type: String, form: String, data: NSAppleEventDescriptor,
                                  of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: AppleEventTarget.code(type)), forKeyword: AppleEventTarget.code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: AppleEventTarget.code(form)), forKeyword: AppleEventTarget.code("form"))
        record.setDescriptor(data, forKeyword: AppleEventTarget.code("seld"))
        record.setDescriptor(container, forKeyword: AppleEventTarget.code("from"))
        return record.coerce(toDescriptorType: AppleEventTarget.code("obj ")) ?? record
    }
}
