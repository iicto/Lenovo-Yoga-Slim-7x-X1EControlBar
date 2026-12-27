import Foundation

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("❌ 断言失败: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct BootMailboxTestRunner {
    static func main() {
        // 测试 1：标准 IEEE 802.3 CRC32 校验向量（"123456789" -> 0xCBF43926）
        do {
            let vec = Data("123456789".utf8)
            let crc = BootMailboxCodec.ieeeCRC32(vec)
            assertTrue(crc == 0xCBF4_3926, String(format: "IEEE CRC32 校验向量不匹配: 0x%08X", crc))
            print("✅ [1/5] IEEE 802.3 CRC32 校验向量匹配 (0xCBF43926)")
        }

        // 测试 2：X1EMBOX1 4 KiB 块打包、152B 头字段偏移与解析往返
        do {
            let reqId = Data(repeating: 0xA5, count: 16)
            let block = BootMailboxCodec.packMailboxBlock(
                seq: 1_766_841_600_000_001,
                requestId: reqId,
                mode: BootMailboxHeader.modeBootOnce,
                targetEntryId: "ubuntu"
            )
            assertTrue(block.count == 4096, "Mailbox 块大小必须严格为 4096 字节")
            assertTrue(String(data: block.subdata(in: 0..<8), encoding: .ascii) == "X1EMBOX1", "Magic 必须为 X1EMBOX1")

            let parsed = BootMailboxCodec.parseMailboxBlock(block)
            assertTrue(parsed != nil, "合法 X1EMBOX1 块必须解析成功")
            assertTrue(parsed!.version == 1, "Version 必须为 1")
            assertTrue(parsed!.seq == 1_766_841_600_000_001, "Seq 解析偏差")
            assertTrue(parsed!.requestId == reqId, "RequestId 解析偏差")
            assertTrue(parsed!.mode == BootMailboxHeader.modeBootOnce, "Mode 必须为 BOOT_ONCE(1)")
            assertTrue(parsed!.targetEntryId == "ubuntu", "TargetEntryId 解析偏差: \(parsed!.targetEntryId)")
            print("✅ [2/5] X1EMBOX1 4 KiB 块与 152B 小端头部打包/解析往返通过")
        }

        // 测试 3：CRC32 篡改检测（覆盖全 4096 字节，包括头部与尾区）
        do {
            var tamperedHead = BootMailboxCodec.packMailboxBlock(seq: 42, mode: 1, targetEntryId: "macos-hdr")
            tamperedHead[90] ^= 0x01
            assertTrue(BootMailboxCodec.parseMailboxBlock(tamperedHead) == nil, "修改 TargetEntryId 后必须 CRC 校验失败")

            var tamperedTail = BootMailboxCodec.packMailboxBlock(seq: 42, mode: 1, targetEntryId: "macos-hdr")
            tamperedTail[4095] ^= 0x80
            assertTrue(BootMailboxCodec.parseMailboxBlock(tamperedTail) == nil, "修改块尾填充字节后必须 CRC 校验失败")
            print("✅ [3/5] 全 4096 字节 IEEE CRC32 篡改拒收校验通过")
        }

        // 测试 4：Mode = 0 (DISARMED) 更高 Seq 墓碑中和旧 BOOT_ONCE 块（防 APFS CoW 旧块重放）
        do {
            let bootBlock = BootMailboxCodec.packMailboxBlock(seq: 1000, mode: BootMailboxHeader.modeBootOnce, targetEntryId: "ubuntu")
            let cancelBlock = BootMailboxCodec.packMailboxBlock(seq: 1001, mode: BootMailboxHeader.modeDisarmed, targetEntryId: "")
            var combined = Data()
            combined.append(bootBlock)
            combined.append(cancelBlock)
            let winner = BootMailboxCodec.scanBestMailbox(in: combined)
            assertTrue(winner != nil, "多块扫描应找到最高 Seq 块")
            assertTrue(winner!.seq == 1001 && winner!.mode == BootMailboxHeader.modeDisarmed, "更高 Seq 的 DISARMED 墓碑必须压过旧 BOOT_ONCE")
            print("✅ [4/5] Mode=0 DISARMED 墓碑中和旧 BOOT_ONCE 防重放校验通过")
        }

        // 测试 5：4x 副本（16 KiB）封装与单份损坏容错扫描
        do {
            let block = BootMailboxCodec.packMailboxBlock(seq: 2026, mode: BootMailboxHeader.modeBootOnce, targetEntryId: "macos-prev")
            var replicated = BootMailboxCodec.replicateMailboxFile(block)
            assertTrue(replicated.count == 16_384, "4 份副本文件总长必须为 16384 字节")
            // 破坏前 3 份副本，验证第 4 份副本仍可完整恢复
            replicated[0] = 0x00
            replicated[4096] = 0x00
            replicated[8192] = 0x00
            let recovered = BootMailboxCodec.scanBestMailbox(in: replicated)
            assertTrue(recovered != nil && recovered!.seq == 2026 && recovered!.targetEntryId == "macos-prev", "第 4 份副本应能容错恢复")
            print("✅ [5/5] 16 KiB 四副本容错扫描校验通过")
        }

        print("🎉 全部 5 组 UniXNU iSC Boot Mailbox 自动化断言通过！")
    }
}
