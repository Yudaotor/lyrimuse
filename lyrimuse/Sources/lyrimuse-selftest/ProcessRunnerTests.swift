import Foundation
import LyrimuseCore

// ProcessRunner 跑真实子进程,大半时间在等子进程和超时:单独一组,跟别的组并行。
@MainActor
func runProcessRunnerTests() {
    // ---- ProcessRunner ----
    //
    // 跑真实子进程（/bin/echo、/bin/sleep、/usr/bin/yes），不是合成数据 —— 这里要验证的
    // 恰恰是跟真实进程/管道打交道时的行为。
    do {
        // 正常命令。
        let hello = ProcessRunner.run("/bin/echo", ["hello"], timeout: 5)
        expectEqual(hello?.status, 0, "ProcessRunner: 正常命令退出码 0")
        expectEqual(hello?.stdoutText, "hello\n", "ProcessRunner: 拿得到 stdout")
        expectEqual(hello?.timedOut, false, "ProcessRunner: 正常命令没有超时")
        expectEqual(hello?.succeeded, true, "ProcessRunner: succeeded")

        // 非零退出：跑了但失败，跟"没跑起来"是两回事。
        // environment:不传 = 继承本进程;传了 = 子进程只有这一份。
        // 这个参数是「待补提交删除按钮点了没反应」那个 bug 的修法,值得有行为断言而不是
        // 只靠调用点的注释。
        let inherited = ProcessRunner.run("/bin/sh", ["-c", "echo \"[$LYRIMUSE_SELFTEST_ENV]\""], timeout: 5)
        expectEqual(inherited?.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines), "[]",
                    "ProcessRunner: 不传 environment 时继承本进程(这个变量本来就没有 → 空)")
        let explicit = ProcessRunner.run(
            "/bin/sh", ["-c", "echo \"[$LYRIMUSE_SELFTEST_ENV]\""], timeout: 5,
            environment: ["LYRIMUSE_SELFTEST_ENV": "on"])
        expectEqual(explicit?.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines), "[on]",
                    "ProcessRunner: 传了 environment 就真的传进子进程")

        // 超时定时器、读 stderr 的那条线优先级不能低于轮询队列(userInitiated),否则系统很忙时到点了也杀不掉、
        // 读不完 stderr 调用方也回不来(02 章决策 105)。
        expectEqual(ProcessRunner.helperQoS, .userInitiated, "ProcessRunner: 超时定时器与读 stderr 挂 userInitiated")
        let runnerSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Util/ProcessRunner.swift"), encoding: .utf8)) ?? ""
        expectEqual(!runnerSource.isEmpty && !runnerSource.contains("qos: .utility"), true,
                    "ProcessRunner: 没有挂 utility 的辅助任务")

        // 不理 SIGTERM 的子进程(osascript 等授权弹窗时就是这样):超时后补 SIGKILL,不能一直卡着。
        // 被信号杀掉时 status 是信号号;睡满 30 秒自己退出是 0。
        let stubborn = ProcessRunner.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 30"], timeout: 0.3)
        expectEqual(stubborn?.timedOut, true, "ProcessRunner: 不理 SIGTERM 的也按超时处理")
        expectEqual(stubborn?.status, SIGKILL, "ProcessRunner: 不理 SIGTERM 的宽限后被 SIGKILL,不等满 30 秒")

        let failed = ProcessRunner.run("/bin/sh", ["-c", "exit 3"], timeout: 5)
        expectEqual(failed?.status, 3, "ProcessRunner: 非零退出码如实返回")
        expectEqual(failed?.succeeded, false, "ProcessRunner: 非零退出不算成功")

        // stderr:默认不接(空),显式要了才接得到。
        //
        // 这不是可有可无的开关 —— media-control 的 `test` 失败时 stdout 全空、原因只写在
        // stderr 上,不接那根管子界面上就只剩一句「exit status 4」(真的发生过)。
        let quiet = ProcessRunner.run("/bin/sh", ["-c", "echo oops >&2; exit 4"], timeout: 5)
        expectEqual(quiet?.stderrText, "", "ProcessRunner: 默认不接 stderr —— 空,不是子进程没写")
        let loud = ProcessRunner.run("/bin/sh", ["-c", "echo oops >&2; exit 4"], timeout: 5,
                                     captureStderr: true)
        expectEqual(loud?.stderrText, "oops\n", "ProcessRunner: captureStderr 真的把 stderr 接出来了")
        expectEqual(loud?.status, 4, "ProcessRunner: 接了 stderr 不影响退出码")
        // 给了读 stderr 的队列(看门狗采栈用自己的队列,采样里认得出这条线程):照样接全。
        let errQueue = DispatchQueue(label: "selftest.process-runner-stderr")
        let onQueue = ProcessRunner.run("/bin/sh", ["-c", "echo oops >&2; exit 4"], timeout: 5, captureStderr: true,
                                        stderrQueue: errQueue)
        expectEqual([onQueue?.stderrText, onQueue.map { String($0.status) }], ["oops\n", "4"],
                    "ProcessRunner: 指定读 stderr 的队列时照样接全 stderr 和退出码")

        // 两根管子必须并发读空。这一句往 stderr 灌 256KB(远超 64KB 管道缓冲区):
        // 串行读的写法会在这里死锁,超时杀进程之后 stderr 也收不全。
        let flood = ProcessRunner.run(
            "/bin/sh", ["-c", "/usr/bin/head -c 262144 /dev/zero | /usr/bin/tr '\\0' 'x' >&2; echo done"],
            timeout: 10, captureStderr: true)
        expectEqual(flood?.timedOut, false, "ProcessRunner: stderr 灌满管道也不会卡死(两根管子并发读)")
        expectEqual(flood?.stdoutText, "done\n", "ProcessRunner: stderr 灌满时 stdout 照样完整")
        expectEqual(flood?.stderr.count, 262144, "ProcessRunner: 大块 stderr 一字节不少")

        // 可执行文件不存在 → nil（"根本没起来"），不是 status 非零。
        expectEqual(ProcessRunner.run("/nonexistent/binary", [], timeout: 5) == nil, true,
                    "ProcessRunner: 起不来的命令返回 nil")

        // 超时：这是这个类型存在的全部理由。
        // 不加超时的话这一句会等满 10 秒 —— 而 Music.app 卡住时 osascript 会等 60 秒。
        let slept = ProcessRunner.run("/bin/sleep", ["10"], timeout: 0.2)
        expectEqual(slept?.timedOut, true, "ProcessRunner: 超时的命令标记 timedOut")
        expectEqual(slept?.succeeded, false, "ProcessRunner: 超时不算成功")
        expectEqual(slept?.status, SIGTERM, "ProcessRunner: 超时后立刻返回,不等命令自己跑完(到点被 SIGTERM 杀掉)")

        // 大输出不能死锁。管道缓冲区 64KB，写满之后子进程会阻塞在 write 上；如果先
        // waitUntilExit 再读管道，两边互相等 —— 这正是各调用点原来那个形状的隐患。
        // 1MB 远超缓冲区。
        let big = ProcessRunner.run("/bin/sh", ["-c", "/usr/bin/yes ABCDEFGH | /usr/bin/head -c 1000000"], timeout: 20)
        expectEqual(big?.stdout.count, 1_000_000, "ProcessRunner: 1MB 输出完整读回,不死锁")
        expectEqual(big?.timedOut, false, "ProcessRunner: 大输出不该触发超时")

        // stderr 不该混进 stdout（丢 nullDevice，也不会因为没人读而把子进程卡住）。
        let noisy = ProcessRunner.run("/bin/sh", ["-c", "/bin/echo out; /bin/echo err >&2"], timeout: 5)
        expectEqual(noisy?.stdoutText, "out\n", "ProcessRunner: stderr 不混进 stdout")

        // 子进程往 stderr 狂写也不能卡住 —— nullDevice 不会满。
        let noisyBig = ProcessRunner.run(
            "/bin/sh", ["-c", "/usr/bin/yes ERRORLINE | /usr/bin/head -c 500000 >&2; /bin/echo done"], timeout: 20)
        expectEqual(noisyBig?.stdoutText, "done\n", "ProcessRunner: stderr 狂写不影响 stdout")
        expectEqual(noisyBig?.timedOut, false, "ProcessRunner: stderr 狂写不该超时")
    }
}
