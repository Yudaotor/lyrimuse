import Foundation

/// 主程序跟 ActivityKit 之间的接口。
///
/// 主程序用旧 SDK 编,那份 SDK 把 ActivityKit 标成 Mac 上不可用,所以调用 ActivityKit 的代码单独编成
/// `Contents/Frameworks/LyrimuseLiveActivity.bundle`,主程序运行时加载,按这个协议使用。
/// 这份文件主程序和桥各编一遍,两边靠 Objective-C 协议名对上;`state` 是 `LiveActivityState` 的 JSON。
/// 全部方法在主线程调用,回调也回到主线程。
@objc(LyrimuseLiveActivityBridging)
public protocol LiveActivityBridging: NSObjectProtocol {
    init()
    /// 系统设置里允许 Lyrimuse 发实时活动。
    var isEnabled: Bool { get }
    var onEnablement: ((Bool) -> Void)? { get set }
    /// 当前这条活动的状态变化:`active` / `stale` / `ended` / `dismissed`。自己调 `end` 之后不再回调,
    /// 收到 `ended` / `dismissed` 就是系统或用户结束的。
    var onActivityState: ((String) -> Void)? { get set }
    /// 接管上次运行留下的一条、结束其余,返回有没有接管到。
    func adopt() -> Bool
    /// 发起一条,成功返回 nil,失败返回原因。要求 App 有一扇显示中的窗口。
    func start(state: Data, staleAt: Date) -> String?
    func update(state: Data, staleAt: Date)
    /// 结束本 App 的全部活动,都结束后回调。
    func end(completion: @escaping () -> Void)
}
