#!/usr/bin/python3
# -*- coding: utf-8 -*-
"""列出目录里的 Mach-O 文件,一行一个路径。build.sh / package.sh 的架构检查和 Sparkle 瘦身只对这些跑 lipo。

用法:macho-files.py <目录>

按文件头 4 个字节的魔数认:单架构 32 / 64 位(两种字节序)、fat 32 / 64 位(两种字节序)、静态库(`!<ar`),
跟 `lipo -archs` 认得的文件是同一批。范围跟 `find <目录> -type f` 一样:不跟软链接,软链接本身也不列。
包里两百多个资源文件逐个起 lipo,每次装机要多花五六秒;判定是否一致由 macho-files_test.sh 对照 lipo 核(15 章决策 156)。
"""
import os
import sys

MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",  # MH_MAGIC / MH_CIGAM
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",  # MH_MAGIC_64 / MH_CIGAM_64
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",  # FAT_MAGIC / FAT_CIGAM
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",  # FAT_MAGIC_64 / FAT_CIGAM_64
    b"!<ar",                                    # 静态库
}


def main(argv):
    if len(argv) != 2 or not os.path.isdir(argv[1]):
        print("用法:macho-files.py <目录>", file=sys.stderr)
        return 2
    for root, _dirs, files in os.walk(argv[1]):
        for name in sorted(files):
            path = os.path.join(root, name)
            if os.path.islink(path):
                continue
            try:
                with open(path, "rb") as f:
                    head = f.read(4)
            except OSError:
                continue
            if head in MAGICS:
                print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
