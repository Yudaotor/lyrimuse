import Foundation
import LyrimuseCore

/// 界面上怎么说一个错误:认得出的按 `ErrorCause` 说,自家的错误用它自己的 `errorDescription`(已是界面语言),
/// 都不是才显示系统原话。给用户看的地方别直接用 `localizedDescription`。
enum ErrorText {
    static func describe(_ error: Error) -> String {
        if let cause = ErrorCause.classify(error) { return text(cause) }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    static func text(_ cause: ErrorCause) -> String {
        switch cause {
        case .offline: L10n.t("网络连接失败")
        case .timedOut: L10n.t("连接超时，请稍后重试")
        case .unreachable: L10n.t("无法连接服务器")
        case .insecure: L10n.t("无法建立安全连接")
        case .diskFull: L10n.t("磁盘空间不足")
        case .readOnlyDisk: L10n.t("文件所在的磁盘是只读的")
        case .noPermission: L10n.t("没有访问权限")
        case .fileMissing: L10n.t("找不到这个文件")
        }
    }
}
