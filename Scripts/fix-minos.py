#!/usr/bin/env python3
"""把 Mach-O LC_BUILD_VERSION 的 minos > 15.0 就地改回 15.0。

FFmpegKit 9 的 11 个辅助框架（libass/libcrypto/libdav1d/libdovi/
libfontconfig/libfreetype/libharfbuzz/libopus/libsrt/libssl/lcms2）
minos 写成 100.0.0。不能用 vtool -set-build-version 改：这些是
fat stub 二进制，vtool 输出会把文件写坏。直接定位 load command
改 minos 字段 4 字节，其余原样保留。

用法: fix-minos.py <binary...>  逐个打印 minos，改完再校验，
任一二进制解析不到 minos 或改后仍 >15.0 则退出码 1。
"""
import struct
import sys

TARGET = (15 << 16)  # 15.0.0


def fmt(v):
    return f"{v >> 16}.{(v >> 8) & 0xFF}.{v & 0xFF}"


def slices(data):
    """返回各 Mach-O 切片的起始偏移（fat 或 thin）。"""
    if data[:4] == b"\xca\xfe\xba\xbe":
        nfat = struct.unpack_from(">I", data, 4)[0]
        return [struct.unpack_from(">I", data, 8 + i * 20 + 8)[0]
                for i in range(nfat)]
    return [0]


def process(path):
    data = bytearray(open(path, "rb").read())
    found = []
    for base in slices(data):
        if data[base:base + 4] != b"\xcf\xfa\xed\xfe":
            continue
        ncmds = struct.unpack_from("<I", data, base + 16)[0]
        off = base + 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", data, off)
            if cmd == 0x32:  # LC_BUILD_VERSION: platform, minos, sdk
                minos_off = off + 12
                minos = struct.unpack_from("<I", data, minos_off)[0]
                found.append(minos)
                if minos > TARGET:
                    struct.pack_into("<I", data, minos_off, TARGET)
                    print(f"{path}: minos {fmt(minos)} -> 15.0.0")
            off += cmdsize
    if not found:
        print(f"ERROR: {path} no LC_BUILD_VERSION minos found")
        return False
    open(path, "wb").write(data)
    # 改后复核
    data = open(path, "rb").read()
    for base in slices(data):
        if data[base:base + 4] != b"\xcf\xfa\xed\xfe":
            continue
        ncmds = struct.unpack_from("<I", data, base + 16)[0]
        off = base + 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", data, off)
            if cmd == 0x32:
                minos = struct.unpack_from("<I", data, off + 12)[0]
                print(f"{path}: minos={fmt(minos)}")
                if minos > TARGET:
                    print(f"ERROR: {path} minos still > 15.0")
                    return False
            off += cmdsize
    return True


if __name__ == "__main__":
    ok = all([process(p) for p in sys.argv[1:]])
    sys.exit(0 if ok else 1)
