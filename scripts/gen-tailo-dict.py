#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成引擎的台罗词典(lyrimuse-engine/dictionary/Tailo*.txt)。

    python3 scripts/gen-tailo-dict.py <taibun 仓库里 taibun/data 目录> <taibun 的提交号>

输入是 taibun(https://github.com/andreihar/taibun)随包带的 msgpack 数据,它整理自 ChhoeTaigi 字词资料库
(https://github.com/ChhoeTaigi/ChhoeTaigiDatabase)里的「台華線頂對照典」(CC BY-SA 4.0)和「iTaigi 華台對照典」(CC0)。
生成的四份文件按 CC BY-SA 4.0 提供,署名见 THIRD_PARTY_LICENSES。

- TailoWords.txt     词 → 台罗(教育部台湾闽南语罗马字拼音方案,本调,音节间「-」,轻声音节前「--」;一律小写,
                     音节数跟字数对不上的词条不收)
- TailoChars.txt     单字 → 台罗。词表里没有这个单字时用;多个读音取第一个,「南部/北部」两读取南部那个
- TailoS2T.txt       简体(1~4 字)→ 词表用的繁体写法
- TailoVariants.txt  异体字 → 词表用的字,在简转繁之前逐字换

只用 Python 标准库;msgpack 只认这几份数据用到的类型(map、str、array)。
"""

import os
import sys


def read_msgpack(data):
    pos = 0

    def take(n):
        nonlocal pos
        chunk = data[pos:pos + n]
        if len(chunk) != n:
            raise ValueError('msgpack: 数据提前结束')
        pos += n
        return chunk

    def uint(n):
        return int.from_bytes(take(n), 'big')

    def value():
        b = take(1)[0]
        if b <= 0x7f:
            return b
        if 0x80 <= b <= 0x8f:
            return mapping(b & 0x0f)
        if 0x90 <= b <= 0x9f:
            return array(b & 0x0f)
        if 0xa0 <= b <= 0xbf:
            return take(b & 0x1f).decode('utf-8')
        if b == 0xc0:
            return None
        if b == 0xd9:
            return take(uint(1)).decode('utf-8')
        if b == 0xda:
            return take(uint(2)).decode('utf-8')
        if b == 0xdb:
            return take(uint(4)).decode('utf-8')
        if b == 0xdc:
            return array(uint(2))
        if b == 0xdd:
            return array(uint(4))
        if b == 0xde:
            return mapping(uint(2))
        if b == 0xdf:
            return mapping(uint(4))
        raise ValueError('msgpack: 不支持的类型 0x%02x' % b)

    def mapping(n):
        out = {}
        for _ in range(n):
            k = value()
            out[k] = value()
        return out

    def array(n):
        return [value() for _ in range(n)]

    result = value()
    if pos != len(data):
        raise ValueError('msgpack: 末尾有多余数据')
    return result


def load(data_dir, name):
    with open(os.path.join(data_dir, name + '.msgpack'), 'rb') as f:
        return read_msgpack(f.read())


def south(reading):
    return reading.split('/')[0]


def all_han(s):
    return all(0x3400 <= ord(c) <= 0x9fff or 0x20000 <= ord(c) <= 0x323af for c in s)


def syllables(reading):
    return len([s for s in reading.replace('--', '-').split('-') if s])


def write(path, header, rows):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        for line in header:
            f.write('# ' + line + '\n')
        for k, v in rows:
            f.write(k + '\t' + v + '\n')


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    data_dir, commit = sys.argv[1], sys.argv[2]
    words = load(data_dir, 'words')
    prons = load(data_dir, 'prons')
    trad = load(data_dir, 'traditional')
    variants = load(data_dir, 'vars')

    out_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'lyrimuse-engine', 'dictionary')
    common = [
        '**生成产物,不要手改**。生成:python3 scripts/gen-tailo-dict.py <taibun/data 目录> <提交号>',
        '数据来源:taibun %s 的 taibun/data(MIT 代码,数据 CC BY-SA 4.0),整理自 ChhoeTaigi 字词资料库的' % commit,
        '「台華線頂對照典」(CC BY-SA 4.0)与「iTaigi 華台對照典」(CC0)。本文件按 CC BY-SA 4.0 提供,署名见 THIRD_PARTY_LICENSES。',
    ]

    word_rows = sorted((k, v.lower()) for k, v in words.items()
                       if k and v and all_han(k) and syllables(v) == len(k))
    write(os.path.join(out_dir, 'TailoWords.txt'), ['台语词 → 台罗(本调;音节间 -,轻声音节前 --)。'] + common, word_rows)

    char_rows = sorted((k, south(v[0]).lower()) for k, v in prons.items() if len(k) == 1 and all_han(k) and v and v[0])
    write(os.path.join(out_dir, 'TailoChars.txt'), ['单字 → 台罗(词表里没有这个单字时用;取第一个读音的南部读法)。'] + common, char_rows)

    s2t_rows = sorted((k, v) for k, v in trad.items() if k and v and 1 <= len(k) <= 4 and len(k) == len(v))
    write(os.path.join(out_dir, 'TailoS2T.txt'), ['简体 → 词表用的繁体写法(1~4 字,按最长匹配换)。'] + common, s2t_rows)

    var_rows = sorted((k, v) for k, v in variants.items() if len(k) == 1 and len(v) == 1)
    write(os.path.join(out_dir, 'TailoVariants.txt'), ['异体字 → 词表用的字(简转繁之前逐字换)。'] + common, var_rows)

    print('TailoWords %d, TailoChars %d, TailoS2T %d, TailoVariants %d'
          % (len(word_rows), len(char_rows), len(s2t_rows), len(var_rows)))


if __name__ == '__main__':
    main()
