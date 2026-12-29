import Foundation

/// 系统给的错误归成几类,界面按类说一句界面语言的话。系统自己的 `localizedDescription` 跟着系统语言走,
/// 跟界面语言不一定是同一种。见 14 章决策 407。
public enum ErrorCause: Equatable, Sendable {
    /// 这台电脑没联网。
    case offline
    case timedOut
    /// 解析不到、连不上、连接被断。
    case unreachable
    /// 证书不对、TLS 握手没成。
    case insecure
    case diskFull
    case readOnlyDisk
    case noPermission
    case fileMissing

    /// 认不出返回 nil。外层认不出时顺着 `NSUnderlyingErrorKey` 往里看:磁盘满、断网常被包在一条笼统的错误里。
    public static func classify(_ error: Error) -> ErrorCause? {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let e = current else { return nil }
            if let cause = own(e) { return cause }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    private static func own(_ e: NSError) -> ErrorCause? {
        switch e.domain {
        case NSURLErrorDomain: return url(e.code)
        case NSCocoaErrorDomain:
            switch e.code {
            case NSFileWriteOutOfSpaceError: return .diskFull
            case NSFileWriteVolumeReadOnlyError: return .readOnlyDisk
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError: return .noPermission
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .fileMissing
            default: return nil
            }
        case NSPOSIXErrorDomain:
            switch Int32(truncatingIfNeeded: e.code) {
            case ENOSPC, EDQUOT: return .diskFull
            case EROFS: return .readOnlyDisk
            case EACCES, EPERM: return .noPermission
            case ENOENT: return .fileMissing
            case ENETDOWN, ENETUNREACH: return .offline
            case ETIMEDOUT: return .timedOut
            case ECONNREFUSED, ECONNRESET, EHOSTUNREACH, EHOSTDOWN: return .unreachable
            default: return nil
            }
        case NSOSStatusErrorDomain: return e.code == -34 ? .diskFull : nil
        default: return nil
        }
    }

    private static func url(_ code: Int) -> ErrorCause? {
        switch code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff: return .offline
        case NSURLErrorTimedOut: return .timedOut
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorNetworkConnectionLost:
            return .unreachable
        case NSURLErrorClientCertificateRequired...NSURLErrorSecureConnectionFailed: return .insecure
        default: return nil
        }
    }
}
