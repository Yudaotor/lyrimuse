#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""scripts/check-doc-orphans.py 的自测:临时 git 仓库里造改动,核对该报的报、不该报的不报。

    python3 scripts/test-check-doc-orphans.py     # 全过打 all ok,否则非零退出

提交校验里改到守卫或本文件时由守卫自己调起。只用临时目录,不碰仓库。
"""

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, 'check-doc-orphans.py')

SWIFT_BASE = '''enum Demo {
    /// 原有注释第一行。
    /// 原有注释第二行。
    static func owner() -> Int { 1 }

    /// 纯函数,selftest 覆盖。
    static func other() -> Int { 2 }

    /// 主线程上跑。
    @MainActor
    func attributed() {}

    // 普通注释,不是文档注释。
    func plain() {}

    /// 下面整段只在调试版里有。
    #if DEBUG
    func debugOnly() {}
    #endif
}
'''

GO_BASE = '''package demo

// owner 是原有的那个函数。
// 第二行说明。
func owner() int { return 1 }
'''

CASES = [
    # (名字, 文件名, 改之前, 改之后, 该报几处)
    ('Swift 插进注释和原声明之间', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第二行。\n',
        '    /// 原有注释第二行。\n    static func inserted() -> Int { 0 }\n\n'), 1),
    ('Swift 新声明带着新注释接在原有注释后面', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第二行。\n',
        '    /// 原有注释第二行。\n    /// 新声明自己的注释。\n    static let inserted = 0\n\n'), 1),
    ('Swift 原声明前面有属性', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 主线程上跑。\n',
        '    /// 主线程上跑。\n    private var counter = 0\n\n'), 1),
    ('Swift 新声明加在注释上方', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第一行。\n',
        '    static func above() -> Int { 0 }\n\n    /// 原有注释第一行。\n'), 0),
    ('Swift 新声明带自己的新注释加在注释上方', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第一行。\n',
        '    /// 新声明自己的注释。\n    static func above() -> Int { 0 }\n\n    /// 原有注释第一行。\n'), 0),
    ('Swift 新注释末行跟原注释同字(git 对齐成上下文)', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 纯函数,selftest 覆盖。\n',
        '    /// 新的纯函数。\n    /// 纯函数,selftest 覆盖。\n    static func added() -> Int { 3 }\n\n    /// 纯函数,selftest 覆盖。\n'), 0),
    ('Swift 同一次改动里改写了那段注释', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第一行。\n    /// 原有注释第二行。\n',
        '    /// 改写过、管下面两个声明的注释。\n    /// 原有注释第二行。\n    static func inserted() -> Int { 0 }\n'), 0),
    ('Swift 注释交给新声明、原声明另写了注释', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第二行。\n',
        '    /// 原有注释第二行。\n    static func helper() -> Int { 0 }\n\n    /// 原声明另写的注释。\n'), 0),
    ('Swift 插进来的不是声明', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 原有注释第二行。\n    static func owner() -> Int { 1 }\n',
        '    /// 原有注释第二行。\n    #if DEBUG\n    static func owner() -> Int { 1 }\n    #endif\n'), 0),
    ('Swift 插在普通注释和声明之间', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    // 普通注释,不是文档注释。\n',
        '    // 普通注释,不是文档注释。\n    func inserted() {}\n\n'), 0),
    ('Swift 注释下面原本不是声明', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    /// 下面整段只在调试版里有。\n',
        '    /// 下面整段只在调试版里有。\n    func inserted() {}\n\n'), 0),
    ('Swift 原声明改了名', 'Demo.swift', SWIFT_BASE, SWIFT_BASE.replace(
        '    static func owner() -> Int { 1 }\n', '    static func renamed() -> Int { 1 }\n'), 0),
    ('Go 插进注释和原函数之间', 'demo.go', GO_BASE, GO_BASE.replace(
        '// 第二行说明。\n',
        '// 第二行说明。\n// inserted 是新加的。\nvar inserted = 0\n\n'), 1),
    ('Go 新函数带自己的注释加在上方', 'demo.go', GO_BASE, GO_BASE.replace(
        '// owner 是原有的那个函数。\n',
        '// above 是新加的。\nfunc above() int { return 0 }\n\n// owner 是原有的那个函数。\n'), 0),
    ('新文件', 'New.swift', None, '/// 新文件里的注释。\nfunc a() {}\nfunc b() {}\n', 0),
]


def run(cmd, cwd, env=None):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, env=env)


def git(repo, *args):
    r = run(['git', '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false',
             '-c', 'core.hooksPath=/dev/null'] + list(args), repo)
    if r.returncode != 0:
        raise SystemExit('git %s: %s' % (' '.join(args), r.stderr))
    return r.stdout


def main():
    failures = []
    tmp = tempfile.mkdtemp(prefix='doc-orphans-test-%d-' % os.getpid())
    try:
        for i, (name, fname, before, after, want) in enumerate(CASES):
            repo = os.path.join(tmp, 'r%d' % i)
            os.makedirs(repo)
            git(repo, 'init', '-q')
            path = os.path.join(repo, fname)
            if before is not None:
                with open(path, 'w', encoding='utf-8') as f:
                    f.write(before)
            with open(os.path.join(repo, 'keep.txt'), 'w') as f:
                f.write('x\n')
            git(repo, 'add', '-A')
            git(repo, 'commit', '-q', '-m', 'base')
            with open(path, 'w', encoding='utf-8') as f:
                f.write(after)
            git(repo, 'add', '-A')
            env = {k: v for k, v in os.environ.items() if not k.startswith('PRIVATE_COMMIT_')}
            work = run([sys.executable, '-B', CHECK, '--repo', repo], repo, env)
            got = work.stdout.count(fname + ':')
            if got != want or (work.returncode != 0) != (want > 0):
                failures.append('%s(工作区):要 %d 处,得 %d 处,退出码 %d\n%s%s' % (
                    name, want, got, work.returncode, work.stdout, work.stderr))
            git(repo, 'commit', '-q', '-m', 'change')
            commit = run([sys.executable, '-B', CHECK, '--repo', repo, '--commit', 'HEAD'], repo, env)
            got = commit.stdout.count(fname + ':')
            if got != want or (commit.returncode != 0) != (want > 0):
                failures.append('%s(--commit):要 %d 处,得 %d 处,退出码 %d\n%s%s' % (
                    name, want, got, commit.returncode, commit.stdout, commit.stderr))
            if want and '%s:' % fname not in commit.stdout.split('\n')[0]:
                failures.append('%s:报告里没有 文件:行\n%s' % (name, commit.stdout))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    for f in failures:
        print('FAIL ' + f)
    if failures:
        return 1
    print('all ok (%d 例)' % len(CASES))
    return 0


if __name__ == '__main__':
    sys.exit(main())
