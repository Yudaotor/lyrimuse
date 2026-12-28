#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""推送之前把 GitHub CI 的「测试」作业彩排一遍:步骤直接从 .github/workflows/ci.yml 里读,不另抄一份。

    python3 scripts/ci-rehearsal.py [<提交>]     送到另一台 Mac 上彩排这个提交(默认 HEAD),通过了按树记一条
    python3 scripts/ci-rehearsal.py run          就在当前这棵树里跑(另一台 Mac 上跑的就是它;自己跑要用干净的 clone)
    python3 scripts/ci-rehearsal.py steps        列出读到的步骤
    python3 scripts/ci-rehearsal.py --self-test  自测

提交校验(scripts/commit-checks.sh)跑的是增量编译、分片的引擎测试和当时那台机器的环境;这里补上它跟 CI 不一样的地方:
- 源码是 git 树里的那些,没有 .gitignore 里只留本机的文件;家目录是空的(HOME、CFFIXED_USER_HOME),不用装好的 App 里那个引擎。
- 时区 UTC、英文系统语言和地区,CI / GITHUB_ACTIONS 这些变量照 runner 的样子给。
- 引擎测试整套单进程跑、不用缓存;并发收到 runner 的 3 个核。
- 时序类的自测组(源码里转 run loop、sleep、计时器的)另外多跑两遍。
- 有一步没过照样往下跑,最后一起列出来;continue-on-error 的步骤没过只提醒。
代替不了 CI 的:那台机器上没有的 Xcode(实时活动附加件那个作业)、runner 自己的偶发故障。

通过的记录在 <git 公共目录>/ci-rehearsal/<树>.json,.githooks/pre-push 按它提醒。送过去用的命令是 $LYRIMUSE_REMOTE_BUILD
(默认 ~/.claude/bin/mbp-run,跟 build.sh 同一个),没有它时用 run。退出码:0 通过,1 没过,97 没跑成(没有结论)。
"""
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CI = os.path.join(ROOT, ".github", "workflows", "ci.yml")
JOB = "test"
# 彩排不了的作业,和原因。ci.yml 里多出别的作业要在这里或 JOB 表态,不然自测就红。
SKIPPED_JOBS = {"live-activity": "要 macOS 27.3 的 SDK(Xcode 27.3)"}
# ci.yml 顶层认得的键:多出别的(env、defaults……会作用到每一步)彩排照不出来,抛 Unsupported。
TOP_KEYS = {"name", "on", "concurrency", "permissions", "jobs"}
KNOWN_KEYS = {"name", "id", "run", "uses", "with", "env", "continue-on-error", "timeout-minutes"}
CORES = 3
ROUNDS = 2
SELFTEST = "./.build/debug/lyrimuse-selftest"
# 语言和地区只能从参数给:偏好由 cfprefsd 管,换家目录换不掉它。
SELFTEST_ARGS = " -q -AppleLanguages '(en-US)' -AppleLocale en_US"
TIMING = re.compile(r"RunLoop\.(?:main|current)\.run\(|Thread\.sleep|usleep\(|asyncAfter|\.wait\(timeout|Timer\(|scheduledTimer")
NOT_RUN = 97


class Unsupported(Exception):
    """ci.yml 里有这个脚本不认识的写法。"""


def blocks(text, indent):
    """缩进正好是 indent 的 `键:` 各开一段:[(键, 这一段的行)]。"""
    out = []
    for line in text.splitlines():
        m = re.match(r"^ {%d}([\w-]+):(.*)$" % indent, line)
        if m:
            out.append((m.group(1), [line]))
        elif out:
            out[-1][1].append(line)
    return out


def bare_keys(lines, indent):
    """缩进正好是 indent 的键。这一层有不是 `键:` 的行(键带引号、列表写在这一层)就抛:blocks 会把它当成上一段的内容漏掉。"""
    keys = []
    for line in lines:
        m = re.match(r"^ {%d}([^\s#].*)$" % indent, line)
        if not m:
            continue
        key = re.match(r"([\w-]+):(?:\s|$)", m.group(1))
        if not key:
            raise Unsupported("不认识的写法:%s" % line.strip()[:60])
        keys.append(key.group(1))
    return keys


def scalar(value):
    """单行的值:去掉引号和行尾注释。"""
    value = value.strip()
    if value[:1] in "\"'" and value[-1:] == value[:1] and len(value) > 1:
        return value[1:-1]
    return re.sub(r"\s+#.*$", "", value)


def field(lines, key):
    """步骤里一个字段的值(`key: 值` 或 `key: |` 加下面缩进更深的几行),没有返回 None。"""
    for i, line in enumerate(lines):
        m = re.match(r"^ {8}%s:(.*)$" % re.escape(key), line)
        if not m:
            continue
        value = m.group(1).strip()
        if value not in ("|", "|-", ">", ">-"):
            return scalar(value)
        if value[0] == ">":
            raise Unsupported("步骤的 %s 用了折叠写法(>)" % key)
        body = []
        for x in lines[i + 1:]:
            if x.strip() and not x.startswith(" " * 10):
                break
            body.append(x[10:])
        return "\n".join(body).rstrip() + "\n"
    return None


def parse(text):
    """测试作业的步骤:[{name, run 或 uses, optional}]。有不认识的作业、字段就抛 Unsupported。"""
    top = bare_keys(text.splitlines(), 0)
    if set(top) - TOP_KEYS:
        raise Unsupported("ci.yml 顶层多了:%s" % "、".join(sorted(set(top) - TOP_KEYS)))
    if "\njobs:\n" not in text:
        raise Unsupported("ci.yml 里没有 jobs")
    inside = re.split(r"(?m)^(?=[^\s#])", text[text.index("\njobs:\n") + 7:], maxsplit=1)[0]  # jobs 后面再有顶层键时不算进来
    bare_keys(inside.splitlines(), 2)
    jobs = dict(blocks(inside, 2))
    unknown = [x for x in jobs if x != JOB and x not in SKIPPED_JOBS]
    if JOB not in jobs or unknown:
        raise Unsupported("ci.yml 的作业变了(%s):在 ci-rehearsal.py 里说明彩不彩排" % "、".join(jobs))
    body = jobs[JOB]
    fields = bare_keys(body, 4)
    if set(fields) - {"name", "runs-on", "steps", "timeout-minutes"}:
        raise Unsupported("测试作业多了字段:%s" % "、".join(fields))
    at = next(i for i, x in enumerate(body) if re.match(r"^ {4}steps:\s*$", x))
    steps = []
    for line in body[at + 1:]:
        if re.match(r"^ {6}- ", line):
            steps.append(["        " + line[8:]])
        elif steps and not line.lstrip().startswith("#"):
            steps[-1].append(line)
        elif steps and line.startswith(" " * 10):  # run 里的注释是命令的一部分
            steps[-1].append(line)
    out = []
    for lines in steps:
        keys = bare_keys(lines, 8)
        if set(keys) - KNOWN_KEYS:
            raise Unsupported("步骤里有不认识的字段:%s" % "、".join(sorted(set(keys) - KNOWN_KEYS)))
        step = {"name": field(lines, "name") or field(lines, "uses") or "(没有名字)", "optional": field(lines, "continue-on-error") == "true"}
        if "run" in keys:
            if "env" in keys:
                raise Unsupported("「%s」带了 env,还没支持" % step["name"])
            step["run"] = field(lines, "run")
        elif "uses" in keys:
            step["uses"] = field(lines, "uses")
        else:
            raise Unsupported("「%s」既没有 run 也没有 uses" % step["name"])
        out.append(step)
    return out


def expand(command, env):
    """换掉 ${{ env.X }};别的表达式不认识就抛。"""
    def value(m):
        name = m.group(1)
        if name not in env:
            raise Unsupported("${{ env.%s }} 没有值" % name)
        return env[name]
    command = re.sub(r"\$\{\{\s*env\.(\w+)\s*\}\}", value, command)
    if "${{" in command:
        raise Unsupported("不认识的表达式:%s" % command[command.index("${{"):][:60])
    return command


def adapt(command):
    """自测照 CI 的命令跑,只加上语言参数。"""
    return re.sub(r"(?m)%s$" % re.escape(SELFTEST), lambda m: m.group(0) + SELFTEST_ARGS, command)


def runner_env(home, base):
    """照 GitHub runner 的样子给环境;本机的开关(LYRIMUSE_* 等)不带进去。"""
    env = {k: v for k, v in base.items() if not k.startswith(("LYRIMUSE_", "PRIVATE_COMMIT_", "GITHUB_", "RUNNER_", "CMUX_", "CLAUDE"))}
    temp = os.path.join(home, "runner-temp")
    os.makedirs(temp, exist_ok=True)
    for name in ("env", "output", "summary"):
        open(os.path.join(temp, name), "w").close()
    env.update(HOME=home, CFFIXED_USER_HOME=home, TZ="UTC", LANG="en_US.UTF-8", LC_ALL="en_US.UTF-8", CI="true", GITHUB_ACTIONS="true",
               GITHUB_WORKSPACE=ROOT, RUNNER_TEMP=temp, GITHUB_ENV=temp + "/env", GITHUB_OUTPUT=temp + "/output", GITHUB_STEP_SUMMARY=temp + "/summary",
               GOMAXPROCS=str(CORES), GOFLAGS=(base.get("GOFLAGS", "") + " -p=%d -count=1" % CORES).strip(),
               LYRIMUSE_SELFTEST_JOBS=str(CORES), LYRIMUSE_SELFTEST_ENGINE=home + "/no-app", LYRIMUSE_HEAVY_GATE="0")
    return env


def read_github_env(env):
    """前面的步骤写进 $GITHUB_ENV 的 `名字=值`,给后面的步骤。"""
    with open(env["GITHUB_ENV"], encoding="utf-8") as f:
        for line in f:
            name, eq, value = line.rstrip("\n").partition("=")
            if eq:
                env[name] = value


def timing_groups():
    """时序类的自测组名。分组和函数的对应借 selftest-plan.py 的。"""
    spec = importlib.util.spec_from_file_location("selftest_plan", os.path.join(ROOT, "scripts", "selftest-plan.py"))
    plan = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(plan)
    funcs = plan.top_functions()
    return [group for group, entry in plan.registry() if any(TIMING.search(funcs[f]) for f in plan.closure(entry, funcs))]


def execute(name, command, env, results, optional=False):
    print("==> " + name, flush=True)
    t0 = time.time()
    script = os.path.join(env["RUNNER_TEMP"], "step.sh")
    with open(script, "w", encoding="utf-8") as f:
        f.write(command if command.endswith("\n") else command + "\n")
    rc = subprocess.run(["/bin/bash", "-e", script], cwd=ROOT, env=env, stdin=subprocess.DEVNULL, stderr=subprocess.STDOUT).returncode
    seconds = round(time.time() - t0)
    print("    (%s:%d 秒%s)" % (name, seconds, "" if rc == 0 else ",没过,退出码 %d" % rc), flush=True)
    results.append((name, seconds, rc, optional))
    return rc == 0


def run():
    """在这棵树里跑。返回退出码。"""
    with open(CI, encoding="utf-8") as f:
        steps = parse(f.read())
    home = tempfile.mkdtemp(prefix="ci-rehearsal-home-")
    results, env, mark = [], runner_env(home, os.environ), os.environ.get("PRIVATE_COMMIT_COMPILED_MARK")
    try:
        for step in steps:
            if "uses" in step:
                continue
            command = adapt(expand(step["run"], env))
            ok = execute(step["name"], command, env, results, step["optional"])
            read_github_env(env)
            if ok and re.search(r"(?m)&& swift build$", command) and mark:
                with open(mark, "w", encoding="utf-8") as f:  # 整个工程编完了:送过来跑的那头据此知道目录接着增量编靠得住
                    f.write(os.environ.get("PRIVATE_COMMIT_TREE", "") + "\n")
        passed = {name for name, _, rc, _ in results if rc == 0}
        if any(SELFTEST in step.get("run", "") and step["name"] in passed for step in steps):
            groups = timing_groups()
            again = "cd lyrimuse\n%s%s%s\n" % (SELFTEST, SELFTEST_ARGS, "".join(" -f " + g for g in groups))
            for i in range(ROUNDS):
                execute("时序类自测再跑一遍(%d/%d,%d 组)" % (i + 1, ROUNDS, len(groups)), again, env, results)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    bad = [r for r in results if r[2] and not r[3]]
    print("\n==> 各步用时")
    for name, seconds, rc, optional in results:
        print("%5d 秒  %s  %s" % (seconds, "过" if rc == 0 else "只提醒" if optional else "没过", name))
    print("没彩排的作业:%s" % ";".join("%s(%s)" % x for x in SKIPPED_JOBS.items()))
    print("==> 合计 %d 秒,%s" % (sum(r[1] for r in results), "全过" if not bad else "%d 步没过:%s" % (len(bad), "、".join(r[0] for r in bad))))
    print("==> 跑到底了", flush=True)
    return 1 if bad else 0


def git(*args):
    return subprocess.run(["git", "-C", ROOT] + list(args), capture_output=True, text=True, check=True).stdout.strip()


def record_dir():
    return os.path.join(git("rev-parse", "--path-format=absolute", "--git-common-dir"), "ci-rehearsal")


def save_record(commit, tree, seconds):
    """通过了记一条,只留最近 50 条。"""
    d = record_dir()
    os.makedirs(d, exist_ok=True)
    path = os.path.join(d, tree + ".json")
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump({"commit": commit, "tree": tree, "at": time.strftime("%Y-%m-%d %H:%M:%S"), "seconds": seconds}, f, ensure_ascii=False)
    os.replace(path + ".tmp", path)
    old = sorted((os.path.join(d, x) for x in os.listdir(d) if x.endswith(".json")), key=os.path.getmtime)[:-50]
    for x in old:
        os.remove(x)


def send(rev):
    """送到另一台 Mac 上跑。返回退出码。"""
    commit = git("rev-parse", "--verify", rev + "^{commit}")
    tree = git("rev-parse", commit + "^{tree}")
    tool = os.environ.get("LYRIMUSE_REMOTE_BUILD") or os.path.expanduser("~/.claude/bin/mbp-run")
    if not os.path.exists(tool):
        print("没有 %s:在一份干净的 clone 里跑 python3 scripts/ci-rehearsal.py run" % tool, file=sys.stderr)
        return NOT_RUN
    print("彩排 %s(树 %s)" % (git("log", "-1", "--format=%h %s", commit), tree[:12]), flush=True)
    t0 = time.time()
    rc = subprocess.run([sys.executable, tool, "--kind", "rehearsal", "--tree", commit, "--label", "rehearsal-" + commit[:9]], stdin=subprocess.DEVNULL).returncode
    if rc == 0:
        save_record(commit, tree, round(time.time() - t0))
        print("彩排通过,记下了。推送之前再有新提交要重新彩排")
    elif rc == NOT_RUN:
        print("彩排没跑成,没有结论:原因见上面,等它能用了原样重跑", file=sys.stderr)
    else:
        print("彩排没过:照现在这样推上去,CI 多半会红。没过的步骤见上面「各步用时」", file=sys.stderr)
    return rc


def self_test():
    global ROOT, CI
    head = "name: CI\non:\n  push:\n\njobs:\n  live-activity:\n    runs-on: x\n    steps:\n      - name: 编\n        run: no\n\n"
    sample = head + '''  test:
    name: 测试
    # 说明
    runs-on: macos-26
    steps:
      - name: Checkout
        uses: a/b@1 # v1

      # 注释
      - name: 读版本
        run: |
          # 命令里的注释
          echo "V=1" >> "$GITHUB_ENV"

          echo two

      - name: 用版本
        # 夹在中间的注释
        run: echo "go${{ env.V }}"

      - name: 只提醒
        continue-on-error: true
        timeout-minutes: 5
        run: |
          exit 1
'''
    steps = parse(sample)
    assert [s["name"] for s in steps] == ["Checkout", "读版本", "用版本", "只提醒"], steps
    assert [s["optional"] for s in steps] == [False, False, False, True]
    assert steps[1]["run"] == '# 命令里的注释\necho "V=1" >> "$GITHUB_ENV"\n\necho two\n', repr(steps[1]["run"])
    assert "run" not in steps[0] and expand(steps[2]["run"], {"V": "9"}) == 'echo "go9"'

    def refuses(text, why):
        try:
            for step in parse(text):
                expand(step.get("run", ""), {})
        except Unsupported:
            return
        raise AssertionError("该拒绝却收了:" + why)
    refuses(sample, "env 里没有的变量")
    refuses(head + "  other:\n    runs-on: x\n  test:\n    runs-on: x\n    steps:\n      - run: a\n", "不认识的作业")
    refuses(head + "  test:\n    runs-on: x\n    steps:\n      - name: a\n        if: always()\n        run: a\n", "带 if 的步骤")
    refuses(head + "  test:\n    runs-on: x\n    env:\n      A: 1\n    steps:\n      - run: a\n", "作业级的 env")
    plain = head + "  test:\n    runs-on: x\n    steps:\n      - run: a\n"
    assert [s["run"] for s in parse(plain)] == ["a"]
    for extra in ("env:\n  A: 1\n", "defaults:\n  run:\n    shell: zsh\n", '"env":\n  A: 1\n', "env: {A: 1}\n"):
        refuses(plain.replace("\njobs:\n", "\n" + extra + "\njobs:\n"), "jobs 前面的顶层 " + extra)
        refuses(plain + "\n" + extra, "jobs 后面的顶层 " + extra)
    refuses(plain.replace("    runs-on: x\n    steps:\n      - run: a", '    runs-on: x\n    "env": {A: 1}\n    steps:\n      - run: a'), "带引号的作业级 env")
    refuses(plain.replace("      - run: a", '      - run: a\n        "if": always()'), "带引号的步骤级 if")
    refuses(head + "  test:\n    runs-on: x\n    steps:\n      - name: a\n        run: echo ${{ github.sha }}\n", "别的表达式")
    assert adapt("cd lyrimuse\n%s\n" % SELFTEST) == "cd lyrimuse\n%s%s\n" % (SELFTEST, SELFTEST_ARGS)

    # 真的那份:读得懂,彩排改写的几处都还在,连网测试单独一步、不让检查变红。
    with open(CI, encoding="utf-8") as f:
        text = f.read()
    real = [s for s in parse(text) if "run" in s]
    assert text.count("\n      - name: ") == text.count("\n        run: ") + text.count("\n        uses: "), "有步骤没数到"
    for step in real:
        expand(step["run"], {"GO_VERSION": "1"})
    assert sum(adapt(s["run"]) != s["run"] for s in real) == 1, "自测那一步的命令变了,语言参数加不上去"
    assert sum(bool(re.search(r"(?m)&& swift build$", s["run"])) for s in real) == 1, "编译整个 App 那一步的命令变了"
    go = [s for s in real if re.search(r"\bgo test\b", s["run"])]
    assert [s["optional"] for s in go] == [False, True], "引擎测试应该是必过的一步、只提醒的一步"
    assert " -short ./..." in go[0]["run"] and "-run 'RealNetwork$'" in go[1]["run"] and "::warning " in go[1]["run"] and "exit 1" in go[1]["run"]
    assert [s["name"] for s in real if s["optional"]] == [go[1]["name"]], "多了一步没过也不红的检查"
    groups = timing_groups()
    assert "window-ticker" in groups and "ops-diagnostics" in groups and "parsing" not in groups, groups

    # 真跑一遍两步的小工程:环境、GITHUB_ENV、没过往下跑、只提醒的不算。
    saved = ROOT, CI
    work = tempfile.mkdtemp(prefix="ci-rehearsal-test-")
    try:
        ROOT, CI = work, os.path.join(work, "ci.yml")

        def play(body):
            with open(CI, "w", encoding="utf-8") as f:
                f.write(sample + body)
            keep, out = os.dup(1), tempfile.TemporaryFile()
            sys.stdout.flush()
            os.dup2(out.fileno(), 1)
            try:
                rc = run()
            finally:
                sys.stdout.flush()
                os.dup2(keep, 1)
                os.close(keep)
            out.seek(0)
            return rc, out.read().decode("utf-8")
        os.environ["LYRIMUSE_LEAK"] = "1"
        rc, out = play('''
      - name: 环境
        run: |
          [ "$TZ" = UTC ] && [ "$CI" = true ] && [ -z "$LYRIMUSE_LEAK" ]
          [ "$HOME" = "$CFFIXED_USER_HOME" ] && [ ! -e "$HOME/Library" ]
''')
        assert rc == 0 and "go1" in out and "只提醒  只提醒" in out and out.rstrip().endswith("==> 跑到底了"), out
        rc, out = play("\n      - name: 坏的\n        run: 'false'\n\n      - name: 后面的\n        run: echo later\n")
        assert rc == 1 and "\nlater\n" in out and "1 步没过:坏的" in out, out
    finally:
        os.environ.pop("LYRIMUSE_LEAK", None)
        ROOT, CI = saved
        shutil.rmtree(work, ignore_errors=True)
    print("ci-rehearsal.py 自测通过(%d 步,时序类 %d 组)" % (len(real), len(groups)))
    return 0


def main(argv):
    if argv in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    if argv == ["--self-test"]:
        return self_test()
    try:
        if argv == ["run"]:
            return run()
        if argv == ["steps"]:
            with open(CI, encoding="utf-8") as f:
                for s in parse(f.read()):
                    print("%s%s" % (s["name"], "(只提醒)" if s["optional"] else "(不跑:%s)" % s["uses"] if "uses" in s else ""))
            return 0
        if len(argv) > 1 or argv[:1] and argv[0].startswith("-"):
            print(__doc__.strip(), file=sys.stderr)
            return 2
        return send(argv[0] if argv else "HEAD")
    except Unsupported as e:
        print("读不懂 ci.yml:%s" % e, file=sys.stderr)
        return 2
    except subprocess.CalledProcessError as e:
        print("git 失败:%s" % (e.stderr or "").strip(), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
