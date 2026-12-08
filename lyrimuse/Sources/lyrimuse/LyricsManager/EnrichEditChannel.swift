import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lyrics-manager")

/// 把一次歌词缓存改动交给引擎执行。
///
/// 引擎是 enrich-cache.json 和 lyrics/ 歌词文件唯一的写入方(见 lyrimuse-engine/enrichedit.go):
/// 它把整份缓存握在内存里,每次存盘都整份写回,App 在它背后改文件的话下一次存盘就被盖掉。所以 App 这边
/// 只描述「要做什么」(op + 参数),字段规则、导出文件、删文件都在引擎里。别在 App 侧再加直接写
/// 缓存或歌词文件的路径。
///
/// 后台服务在跑:请求原子写进 `lyrimuse-enrich-requests/<id>.json`,等 `<id>.result.json`。
/// 没在跑:用同一个引擎二进制跑 `apply-enrich-edit <请求文件>`,它先拿单实例锁再执行同一段代码。
enum EnrichEditChannel {
    struct Result: Sendable {
        var ok: Bool
        var changed: Int
        var error: String?
        /// error 是不是已经本地化的、可以直接给用户看的一句(这边自己的超时、系统错误);引擎回的是英文内部错误。
        var errorIsLocalized = false
        /// probe_file_lyrics / write_file_lyrics:引擎的错误码(`LyricsWriteback.errorKey`)、解开软链接后的文件、文件里原本有没有歌词。
        var errorCode: String?
        var filePath: String?
        var fileHasLyrics = false
        /// write_file_lyrics 写成了、换掉的是别的软件写的歌词(引擎已先备份);遥测记 `overwritten`。
        var replacedForeign = false
        /// 带 undoable 的改动成功后引擎给的 undo_id(`undo_edit` 撤这一笔用);撤销失败时 errorCode 是 undo_expired / undo_changed。
        var undoID: String?
    }

    /// 跟引擎 main.go 里 setEnrichEditDir 的目录名逐字节一致。
    static let directoryName = "lyrimuse-enrich-requests"
    /// 等引擎取走请求的上限。引擎那边比 1 分钟还老的请求不再执行(enrichEditStaleAfter),
    /// 这里必须比它短:超时撤回之后,请求不能再被悄悄执行。
    static let resultTimeout: TimeInterval = 20
    /// 请求已被取走(引擎正在执行)时继续等结果的上限。取走了就一定会执行完,这时报失败就是假话,
    /// 所以超过 resultTimeout 也接着等;清空、恢复这类要搬几千个文件的操作会超过 20 秒。
    static let executingTimeout: TimeInterval = 120
    private static let pollInterval: Duration = .milliseconds(100)

    private static let enginePath = LyrimusePaths.bundledEnginePath

    /// 执行一个 op。`fields` 的键名跟引擎侧 enrichEditRequest 的 json tag 一致。
    static func send(_ op: String, _ fields: [String: Any] = [:]) async -> Result {
        var body = fields
        body["op"] = op
        guard JSONSerialization.isValidJSONObject(body),
              let data = SafeSerialization.jsonData(body) else {
            return Result(ok: false, changed: 0, error: "invalid request")
        }
        // 交出去之后不跟调用方一起取消:请求可能已经被执行,结果得等回来;调用方任务被取消时 Task.sleep 立刻抛错,
        // 留在原任务里等的话轮询会空转到超时。
        return await Task.detached(priority: .userInitiated) { await deliver(data) }.value
    }

    private static func deliver(_ data: Data) async -> Result {
        let path = enginePath
        let deadline = Date().addingTimeInterval(resultTimeout)
        while true {
            if EngineServiceManager.isRunning {
                return await viaRequestDirectory(data)
            }
            // 子进程要阻塞一条线程等它跑完(可能到两分钟),放 GCD 上等,不占 Swift 并发池里的线程。
            let cli = await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: viaCLI(data, enginePath: path))
                }
            }
            guard !cli.ok, cli.error == "engine is running" else { return cli }
            // 拿不到锁:要么判断「没在跑」之后后台服务刚好起来了(回到上面改走请求目录),要么是另一条
            // apply-enrich-edit 还占着锁(连发了两个改动),稍等再试。别直接转去请求目录:没有常驻进程处理它,
            // 只会空等到超时报「无响应」。
            guard Date() < deadline else { return cli }
            try? await Task.sleep(for: cliRetryInterval)
        }
    }

    private static let cliRetryInterval: Duration = .milliseconds(250)

    /// id 以纳秒时间戳开头:引擎按文件名顺序处理,顺序即提交顺序。时间戳只增不减(比上一个至少大 1):
    /// 系统时钟往回调的那一下连发几个改动,顺序也不会颠倒。
    private static func makeID() -> String {
        let now = UInt64(max(0, Date().timeIntervalSince1970) * 1_000_000_000)
        let nanos = lastIDNanos.withLock { last -> UInt64 in
            last = max(now, last &+ 1)
            return last
        }
        return String(format: "%020llu-%@", nanos, String(UUID().uuidString.prefix(8)))
    }

    private static let lastIDNanos = OSAllocatedUnfairLock(initialState: UInt64(0))

    /// 等结果用 Task.sleep 而不是 Thread.sleep:一次改动最长要等两分钟,不能一直占着并发池里的线程。
    private static func viaRequestDirectory(_ data: Data) async -> Result {
        let dir = LyrimusePaths.configFile(directoryName)
        let id = makeID()
        let request = dir.appendingPathComponent("\(id).json")
        let result = dir.appendingPathComponent("\(id).result.json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // 先写临时名(不以 .json 结尾,引擎不认)再改名:引擎不会读到半截请求。
            let tmp = dir.appendingPathComponent(".\(id).tmp")
            try data.write(to: tmp, options: .atomic)
            try FileManager.default.moveItem(at: tmp, to: request)
        } catch {
            logger.error("enrich edit: writing the request failed: \(error.localizedDescription, privacy: .public)")
            return Result(ok: false, changed: 0, error: error.localizedDescription, errorIsLocalized: true)
        }
        if let answer = await waitForResult(result, timeout: resultTimeout) { return answer }
        // 超时:撤回还没被取走的请求,免得它过后被执行。撤不回说明引擎已经取走、正在执行,那就等它做完 ——
        // 这时报失败,改动过后照样生效。
        if (try? FileManager.default.removeItem(at: request)) != nil {
            logger.error("enrich edit: engine did not pick up the request within \(Int(resultTimeout), privacy: .public)s")
            return Result(ok: false, changed: 0, error: L10n.t("歌词引擎无响应"), errorIsLocalized: true)
        }
        logger.notice("enrich edit: engine is still executing the request, waiting for it")
        if let answer = await waitForResult(result, timeout: executingTimeout) { return answer }
        logger.error("enrich edit: engine did not finish within \(Int(resultTimeout + executingTimeout), privacy: .public)s")
        return Result(ok: false, changed: 0, error: L10n.t("歌词引擎无响应"), errorIsLocalized: true)
    }

    private static func waitForResult(_ url: URL, timeout: TimeInterval) async -> Result? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let raw = FileIO.read(url) {
                try? FileManager.default.removeItem(at: url)
                return decode(raw)
            }
            try? await Task.sleep(for: pollInterval)
        }
        return nil
    }

    private static func viaCLI(_ data: Data, enginePath: String) -> Result {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-enrich-edit-\(makeID()).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try data.write(to: tmp, options: .atomic)
        } catch {
            return Result(ok: false, changed: 0, error: error.localizedDescription, errorIsLocalized: true)
        }
        // 超时跟请求目录那条路的总上限一样:清空、恢复要搬几千个文件,但卡住的子进程不能让 send 永远不返回
        // (editsInFlight 归不了零,快照也就一直不释放)。
        guard let run = ProcessRunner.run(enginePath, ["apply-enrich-edit", tmp.path],
                                          timeout: resultTimeout + executingTimeout,
                                          environment: LyrimusePaths.engineProcessEnvironment()) else {
            logger.error("enrich edit: launching engine failed")
            return Result(ok: false, changed: 0, error: L10n.t("歌词引擎无响应"), errorIsLocalized: true)
        }
        if run.timedOut {
            logger.error("enrich edit: apply-enrich-edit timed out")
            return Result(ok: false, changed: 0, error: L10n.t("歌词引擎无响应"), errorIsLocalized: true)
        }
        // 结果是 stdout 最后一行 JSON;前面可能有日志行。
        let lastLine = String(decoding: run.stdout, as: UTF8.self)
            .split(separator: "\n").last.map(String.init) ?? ""
        return decode(Data(lastLine.utf8))
    }

    private static func decode(_ raw: Data) -> Result {
        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return Result(ok: false, changed: 0, error: "unreadable result")
        }
        return Result(ok: obj["ok"] as? Bool ?? false,
                      changed: (obj["changed"] as? NSNumber)?.intValue ?? 0,
                      error: obj["error"] as? String,
                      errorCode: obj["error_code"] as? String,
                      filePath: obj["file_path"] as? String,
                      fileHasLyrics: obj["file_has_lyrics"] as? Bool ?? false,
                      replacedForeign: obj["replaced_foreign"] as? Bool ?? false,
                      undoID: (obj["undo_id"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}
