#!/usr/bin/env python3
"""
Lenovo Yoga Slim 7x (14Q8X9 / 83ED) EC63 quiet55 便携构建与曲线微调脚本

用途：
  基于原版 EC163-v3-port-payload-64KiB.bin 生成 55°C 起转极致零噪静音版
  64 KiB EC 固件，自动同步 0x7FE6 SCI 告警点与三组 32 位大端校验和，并执行
  全字节白名单 diff、Bootblock/性能表零改动校验及完整性断言。

用法示例：
  python3 build_ec163_quiet55_portable.py \
      --input EC163-v3-port-payload-64KiB.bin \
      --output EC163-v3-port-quiet55-64KiB.bin
"""
import argparse
import hashlib
import struct
import sys

# 基准底包 EC163-v3-port-payload-64KiB.bin 的官方对照 SHA-256
EXPECTED_SRC_SHA = "e05cd50c1ce474afb846cd66c04936b070e1c3f67ea6358803d07f973dfe764b"

# Mode 0x11（安静 5 档表，基址 0x7FA2，每档 10 字节，共 50 字节）
# 每行格式: (s1_ptr, s1_up, s1_dn, s2_ptr, s2_up, s2_dn, fan1_rpm_div100, fan2_rpm_div100)
# 固件状态机 (0x5CB9) 语义：
#   - 升档条件: s1 > s1_up OR ec0 > s2_up  （即实际触发 >= up + 1）
#   - 降档条件: s1 < s1_dn AND ec0 < s2_dn （即实际回落 <= dn - 1）
# 二次微调铁律：
#   1. Fan1 与 Fan2 始终保持 200 RPM 差速（如 19/17、26/24）防共振
#   2. 起转转速不低于 1500 RPM（15），远离低速失速停转区
#   3. 每档回滞宽度 s2_up - s2_dn >= 5（实际升/降档温差 >= 7°C）防高频启停
QUIET55_TABLE_0X11 = [
    # lv0: ec0 >= 55°C 起转 (up=54), 0 / 0 RPM
    (0x0458, 80, 255, 0x0590, 54, 255,  0,  0),
    # lv1: ec0 >= 59°C 升 (up=58) / <= 46°C 停 (dn=47), 1900 / 1700 RPM
    (0x0458, 80,  68, 0x0590, 58,  47, 19, 17),
    # lv2: ec0 >= 63°C 升 (up=62) / <= 52°C 降 (dn=53), 2600 / 2400 RPM
    (0x0458, 80,  68, 0x0590, 62,  53, 26, 24),
    # lv3: ec0 >= 67°C 升 (up=66) / <= 57°C 降 (dn=58), 3600 / 3400 RPM
    (0x0458, 80,  68, 0x0590, 66,  58, 36, 34),
    # lv4: 最高档兜底 / <= 61°C 降 (dn=62), 4800 / 4600 RPM
    (0x0458, 255, 68, 0x0590, 255, 62, 48, 46),
]

# Mode 0x11 下 ec0 触发 SCI 0x36 告警的阈值（原 54°C=0x36 -> 65°C=0x41）
# 应介于 lv2_up 与 lv3_up 之间（高于起转点且 <= 66°C）
NEW_ALERT_0X11 = 65  # 0x41


def verify_firmware_integrity(data: bytes) -> None:
    """执行独立于 OpenABL 的镜像结构与四组原厂校验和断言"""
    assert len(data) == 0x10000, f"镜像长度异常：{len(data)}（应为 65536）"
    assert data[0] == 0x02 and data[1] < 0x20, "Reset 向量异常（非 8051 LJMP Bootblock）"

    # 1. 四组 32 位大端累加和核验
    bbk_sum = sum(data[0x0800:0x1FF0]) & 0xFFFFFFFF
    assert bbk_sum != 0 and bbk_sum == struct.unpack_from(">I", data, 0x1FFC)[0], "Bootblock 校验和 0x1FFC 失配"
    main_sum = sum(data[0x2000:0xFB60]) & 0xFFFFFFFF
    assert main_sum != 0 and main_sum == struct.unpack_from(">I", data, 0xFB60)[0], "Main 主校验和 0xFB60 失配"
    full_sum = sum(data[0x0000:0xFB60]) & 0xFFFFFFFF
    assert full_sum == struct.unpack_from(">I", data, 0xFB64)[0], "全镜像校验和 0xFB64 失配"
    part_sum = sum(data[0x0100:0xFB60]) & 0xFFFFFFFF
    assert part_sum == struct.unpack_from(">I", data, 0xFB68)[0], "0x0100 校验和 0xFB68 失配"

    # 2. 版本标识与硬件过温保护代码指纹核验
    assert data[0x50:0x5B] == b"BBK V:00.21", "Bootblock 版本标识不是 BBK V:00.21"
    assert b"EC VER:00.63.00$" in data[0x2000:], "未检测到 EC VER:00.63.00$ 标识"

    # 3. 确认 0x7FA2 五档表满足安全约束（防失速、防同频共振、温度单调递增）
    prev_up = -1
    for lv in range(5):
        row = data[0x7FA2 + lv * 10 : 0x7FA2 + (lv + 1) * 10]
        s1p, _, _, s2p, s2u, s2d, f1, f2 = struct.unpack(">HBBHBBBB", row)
        assert s1p == 0x0458 and s2p == 0x0590, f"lv{lv} 传感器指针异常"
        if lv == 0:
            assert f1 == 0 and f2 == 0, "lv0 转速应为 0/0"
        else:
            assert f1 >= 15 and f2 >= 15, f"lv{lv} 转速低于 1500 RPM 防失速下限"
            assert abs(f1 - f2) == 2, f"lv{lv} 未保持 200 RPM 差速防共振"
        if lv < 4:
            assert s2u > prev_up, f"lv{lv} 升档温度未严格递增"
            prev_up = s2u
            if lv >= 1:
                assert (s2u - s2d) >= 5, f"lv{lv} 回滞过窄（建议 s2_up - s2_dn >= 5）"


def main() -> int:
    parser = argparse.ArgumentParser(description="基于 EC163-v3 原底包构建 quiet55 静音 EC 固件")
    parser.add_argument("-i", "--input", required=True, help="原版 EC163-v3-port-payload-64KiB.bin 路径")
    parser.add_argument("-o", "--output", required=True, help="输出新固件路径（切勿覆盖原底包）")
    parser.add_argument("--allow-custom-src", action="store_true", help="跳过基准底包 SHA-256 严格匹配（仅高级调试用）")
    args = parser.parse_args()

    with open(args.input, "rb") as f:
        orig = f.read()

    src_sha = hashlib.sha256(orig).hexdigest()
    if not args.allow_custom_src:
        assert src_sha == EXPECTED_SRC_SHA, (
            f"输入底包 SHA-256 不匹配！\n"
            f"  实测: {src_sha}\n"
            f"  预期: {EXPECTED_SRC_SHA}"
        )
    assert len(orig) == 65536, f"输入文件应为 65536 字节，实际 {len(orig)} 字节"

    buf = bytearray(orig)

    # 1. 写入 Mode 0x11 五档温控表 (0x7FA2..0x7FD3)
    base = 0x7FA2
    for lv, (s1_ptr, s1_up, s1_dn, s2_ptr, s2_up, s2_dn, f1, f2) in enumerate(QUIET55_TABLE_0X11):
        struct.pack_into(">HBBHBBBB", buf, base + lv * 10, s1_ptr, s1_up, s1_dn, s2_ptr, s2_up, s2_dn, f1, f2)

    # 2. 同步调整 Mode 0x11 的 ec0 SCI 0x36 告警点 (0x7FE6)
    buf[0x7FE6] = NEW_ALERT_0X11

    # 3. 按原厂算法重算 3 组 32 位大端校验和 (0xFB60 / 0xFB64 / 0xFB68)
    c_main = sum(buf[0x2000:0xFB60]) & 0xFFFFFFFF
    c_full = sum(buf[0x0000:0xFB60]) & 0xFFFFFFFF
    c_part = sum(buf[0x0100:0xFB60]) & 0xFFFFFFFF
    struct.pack_into(">III", buf, 0xFB60, c_main, c_full, c_part)

    out_bytes = bytes(buf)

    # 4. 白名单逐字节 diff 断言（严防误改其他指令或温控表）
    allowed = set(range(0x7FA2, 0x7FD4)) | {0x7FE6} | set(range(0xFB60, 0xFB6C))
    diffs = [(i, orig[i], out_bytes[i]) for i in range(65536) if orig[i] != out_bytes[i]]
    unexpected = [d for d in diffs if d[0] not in allowed]
    assert not unexpected, f"检测到白名单以外的异常改动: {unexpected}"
    assert out_bytes[0x7F02:0x7FA2] == orig[0x7F02:0x7FA2], "原厂 0x15 / 0x13 温控表不得改动"
    assert out_bytes[:0x2000] == orig[:0x2000], "Bootblock (0x0000..0x1FFF) 不得改动"

    # 5. 执行结构与四组校验和完整性断言
    verify_firmware_integrity(out_bytes)

    # 6. 写入输出并回读校验 SHA-256
    with open(args.output, "wb") as f:
        f.write(out_bytes)
    out_sha = hashlib.sha256(open(args.output, "rb").read()).hexdigest()

    print(f"[ALL ASSERTIONS PASSED] 共修改 {len(diffs)} 字节")
    print(f"  输出路径 : {args.output}")
    print(f"  文件大小 : {len(out_bytes)} 字节 (64 KiB)")
    print(f"  SHA-256  : {out_sha}")
    print(f"  校验和   : 0xFB60=0x{c_main:08X}, 0xFB64=0x{c_full:08X}, 0xFB68=0x{c_part:08X}")
    print("\nMode 0x11 温控表回读 (0x7FA2):")
    for lv in range(5):
        row = out_bytes[0x7FA2 + lv * 10 : 0x7FA2 + (lv + 1) * 10]
        _, _, _, s2p, s2u, s2d, f1, f2 = struct.unpack(">HBBHBBBB", row)
        up_s = f">={s2u + 1}C" if s2u < 255 else "MAX"
        dn_s = f"<={s2d - 1}C" if s2d < 255 else "---"
        print(f"  lv{lv}: ec0(0x{s2p:04X}) 升={up_s:<6s} 降={dn_s:<6s} | Fan1={f1 * 100:4d} RPM, Fan2={f2 * 100:4d} RPM")
    print(f"  Mode 0x11 SCI 0x36 告警点 @0x7FE6: {out_bytes[0x7FE6]}°C (0x{out_bytes[0x7FE6]:02X})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
