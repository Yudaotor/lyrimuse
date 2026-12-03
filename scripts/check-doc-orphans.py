#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""文档注释挂错声明:新加的声明插在一段原有的文档注释和它原来的声明之间,注释挂到了新声明头上。

    python3 scripts/check-doc-orphans.py                   # 有 PRIVATE_COMMIT_TREE(提交校验)时比 HEAD 和那棵树,否则比 HEAD 和工作区
    python3 scripts/check-doc-orphans.py --commit <提交>    # 查一个已有提交(对它的第一个父提交)
    python3 scripts/check-doc-orphans.py --range <A..B>    # 逐个查一段提交(跳过合并提交),汇总命中

只看这次新增的行,只管 Swift 的 `///` 和 Go 顶层的 `//` 文档注释。命中要同时满足:
  1. 一段连续新增行的上一行是文档注释,这段注释整块都是原有的(没有一行是这次加的或改的);
  2. 新增段里第一行代码(跳过空行、注释、`@` 属性)是一个声明;
  3. 改之前这段注释紧挨着的下一行(跳过 `@` 属性)是一个声明,它这次没被删;
  4. 改之后那个原声明头上没有文档注释。
第 1 条放过「改了注释、有意把它改写成管几个声明」的情形,第 4 条放过「注释整块交给新声明、原声明另写了注释」的拆分,
也放过 git 把新注释里跟原注释同字的一行对齐成上下文时的假象。
命中就打 `文件:行` 并非零退出。修法:把那段注释挪回原声明头上,新声明另写自己的。

提交校验里改到本脚本或 scripts/test-check-doc-orphans.py 时先跑那份自测。
verify 没给 prepare 时的 base,拿仓库 HEAD 当 base。见 15 章决策 145。
"""

import argparse
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SELF = 'scripts/check-doc-orphans.py'
TEST = 'scripts/test-check-doc-orphans.py'
EXTS = ('.swift', '.go')

SWIFT_MODIFIERS = (r'(?:(?:public|private|fileprivate|internal|package)\(set\)|public|private|fileprivate|internal|package|open|'
                   r'static|class|final|override|nonisolated|mutating|nonmutating|lazy|weak|unowned|required|convenience|'
                   r'dynamic|indirect|optional|consuming|borrowing|distributed)')
SWIFT_DECL = re.compile(r'^\s*(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:' + SWIFT_MODIFIERS + r'\s+)*'
                        r'(?:func|var|let|struct|enum|class|case|init|deinit|protocol|extension|actor|typealias|'
                        r'subscript|associatedtype|macro|operator|precedencegroup)\b')
SWIFT_ATTR = re.compile(r'^\s*@[\w.]+(?:\(.*\))?\s*$')
GO_DECL = re.compile(r'^(?:func|type|var|const)\b')
HUNK = re.compile(r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@')


def git(repo, *args):
    r = subprocess.run(['git', '-C', repo] + list(args), capture_output=True)
    if r.returncode != 0:
        raise RuntimeError('git %s: %s' % (' '.join(args), r.stderr.decode('utf-8', 'replace').strip()))
    return r.stdout.decode('utf-8', 'replace')


class Lang:
    def __init__(self, path):
        self.go = path.endswith('.go')

    def is_doc(self, line):
        if self.go:
            return line.startswith('//') and not line.startswith(('//go:', '//nolint', '//line '))
        return line.lstrip().startswith('///')

    def is_attr(self, line):
        return not self.go and bool(SWIFT_ATTR.match(line))

    def is_decl(self, line):
        return bool(GO_DECL.match(line)) if self.go else bool(SWIFT_DECL.match(line))

    def is_comment(self, line):
        s = line.lstrip()
        return s.startswith('//') or s.startswith('/*') or s.startswith('*')


def parse_diff(text):
    """-U0 的差异 → {路径: [(旧起, 旧行数, 新起, 新行数), …]};删掉的文件不收。"""
    files = {}
    path = None
    for line in text.split('\n'):
        if line.startswith('diff --git '):
            path = None
        elif line.startswith('+++ '):
            target = line[4:]
            path = target[2:] if target.startswith('b/') else None
            if path is not None:
                files.setdefault(path, [])
        elif line.startswith('@@') and path is not None:
            m = HUNK.match(line)
            if m:
                a, b, c, d = m.groups()
                files[path].append((int(a), 1 if b is None else int(b), int(c), 1 if d is None else int(d)))
    return files


def line_maps(hunks, n_old, n_new):
    """返回 (新增的新行号集合, 删掉的旧行号集合, 没动的行 新→旧, 旧→新),行号从 1 起。"""
    added, deleted, new2old, old2new = set(), set(), {}, {}
    o, n = 1, 1
    for a, b, c, d in hunks:
        old_start = a if b else a + 1
        new_start = c if d else c + 1
        while o < old_start and n < new_start:
            new2old[n] = o
            old2new[o] = n
            o += 1
            n += 1
        deleted.update(range(old_start, old_start + b))
        added.update(range(new_start, new_start + d))
        o, n = old_start + b, new_start + d
    while o <= n_old and n <= n_new:
        new2old[n] = o
        old2new[o] = n
        o += 1
        n += 1
    return added, deleted, new2old, old2new


def first_code(lines, start, end, lang):
    for i in range(start, end + 1):
        t = lines[i - 1]
        if not t.strip() or lang.is_comment(t) or lang.is_attr(t):
            continue
        return i
    return None


def check_file(path, old_text, new_text, hunks):
    lang = Lang(path)
    old = old_text.split('\n')
    new = new_text.split('\n')
    added, _, new2old, old2new = line_maps(hunks, len(old), len(new))
    hits = []
    runs = []
    for i in sorted(added):
        if runs and runs[-1][1] == i - 1:
            runs[-1][1] = i
        else:
            runs.append([i, i])
    for s, e in runs:
        p = s - 1
        if p < 1 or p in added or not lang.is_doc(new[p - 1]):
            continue
        top = p
        while top > 1 and lang.is_doc(new[top - 2]):
            top -= 1
        if any(k in added for k in range(top, p + 1)):
            continue
        code = first_code(new, s, e, lang)
        if code is None or not lang.is_decl(new[code - 1]):
            continue
        op = new2old.get(p)
        if op is None:
            continue
        owner = op + 1
        while owner <= len(old) and lang.is_attr(old[owner - 1]):
            owner += 1
        if owner > len(old) or not lang.is_decl(old[owner - 1]):
            continue
        owner_new = old2new.get(owner)
        if owner_new is None:
            continue
        above = owner_new - 1
        while above >= 1 and lang.is_attr(new[above - 1]):
            above -= 1
        if above >= 1 and lang.is_doc(new[above - 1]):
            continue
        hits.append((path, code, top, new[code - 1].strip(), owner_new, old[owner - 1].strip()))
    return hits


def check_pair(repo, base, new, paths=None):
    """base 是提交,new 是提交 / 树的 id,或 None(= 工作区)。"""
    spec = ['--'] + (list(paths) if paths else ['*.swift', '*.go'])
    args = ['diff', '-U0', '--no-color', '--no-ext-diff', '--no-renames', base] + ([new] if new else []) + spec
    files = parse_diff(git(repo, *args))
    hits = []
    for path, hunks in sorted(files.items()):
        if not path.endswith(EXTS) or not hunks:
            continue
        try:
            old_text = git(repo, 'show', '%s:%s' % (base, path))
        except RuntimeError:
            continue
        if new:
            new_text = git(repo, 'show', '%s:%s' % (new, path))
        else:
            with open(os.path.join(repo, path), encoding='utf-8', errors='replace') as f:
                new_text = f.read()
        hits.extend(check_file(path, old_text, new_text, hunks))
    return hits


def report(hits, label=''):
    for path, line, top, decl, owner_line, owner in hits:
        print('%s%s:%d: 新声明「%s」插在第 %d 行起那段原有文档注释和「%s」(现第 %d 行)之间,注释挂到了新声明上;'
              '把注释挪回原声明头上' % (label, path, line, decl[:60], top, owner[:60], owner_line))


def changed_list():
    p = os.environ.get('PRIVATE_COMMIT_CHANGED')
    if not p or not os.path.isfile(p):
        return None
    with open(p, encoding='utf-8') as f:
        return [l.strip() for l in f if l.strip()]


def main(argv):
    ap = argparse.ArgumentParser(description='新声明插进原有文档注释和它的声明之间')
    ap.add_argument('--repo', default=None, help='仓库根目录(默认 $PRIVATE_COMMIT_REPO,再没有就是本脚本所在的仓库)')
    ap.add_argument('--commit', help='查一个已有提交')
    ap.add_argument('--range', dest='rev_range', help='逐个查 A..B 里的提交')
    args = ap.parse_args(argv)
    repo = args.repo or os.environ.get('PRIVATE_COMMIT_REPO') or ROOT

    if args.commit or args.rev_range:
        revs = [args.commit] if args.commit else git(repo, 'rev-list', '--no-merges', '--reverse', args.rev_range).split()
        total = 0
        for rev in revs:
            try:
                parent = git(repo, 'rev-parse', '%s^' % rev).strip()
            except RuntimeError:
                continue
            hits = check_pair(repo, parent, rev)
            report(hits, git(repo, 'rev-parse', '--short', rev).strip() + ' ')
            total += len(hits)
        print('查了 %d 个提交,命中 %d 处' % (len(revs), total))
        return 1 if total else 0

    changed = changed_list()
    if changed is not None and (SELF in changed or TEST in changed):
        r = subprocess.run([sys.executable, '-B', os.path.join(os.getcwd(), TEST)])
        if r.returncode != 0:
            print('!! %s 没过' % TEST, file=sys.stderr)
            return 1
    tree = os.environ.get('PRIVATE_COMMIT_TREE')
    if not tree and subprocess.run(['git', '-C', repo, 'rev-parse', '--verify', '-q', 'HEAD'],
                                   capture_output=True).returncode != 0:
        print('    %s 不是有提交的 git 仓库,跳过' % repo)
        return 0
    paths = None
    if changed is not None:
        paths = [p for p in changed if p.endswith(EXTS)]
        if not paths:
            print('    这次没有改到 Swift / Go 文件')
            return 0
    hits = check_pair(repo, 'HEAD', tree or None, paths)
    report(hits)
    if hits:
        print('!! %d 处文档注释挂到了新插进来的声明上' % len(hits), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
