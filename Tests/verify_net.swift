import Foundation

/// 独立命令行单元测试：验证 NetworkSpeedMonitor 物理口过滤、差分测速、32-bit 回绕保护、唤醒防尖峰、断网归零与样式 A 格式化
func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("❌ 断言失败: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct NetworkSpeedTestRunner {
    static func main() {
        // 测试 1：物理网卡过滤（防 lo0 / utun / awdl / llw / bridge 重复计数）
        do {
            assertTrue(NetworkSpeedMonitor.isPhysicalInterface(name: "en0", isLoopback: false), "en0 必须被识别为物理接口")
            assertTrue(NetworkSpeedMonitor.isPhysicalInterface(name: "en12", isLoopback: false), "en12 必须被识别为物理接口")
            assertTrue(NetworkSpeedMonitor.isPhysicalInterface(name: "pdp_ip0", isLoopback: false), "pdp_ip0 蜂窝接口应被允许")
            for virtual in ["lo0", "utun0", "utun4", "awdl0", "llw0", "bridge0", "anpi0", "ap1", "gif0", "stf0", "vmenet0", "en0a", ""] {
                assertTrue(
                    !NetworkSpeedMonitor.isPhysicalInterface(name: virtual, isLoopback: virtual == "lo0"),
                    "虚拟/非法接口 \(virtual) 不应计入物理网速"
                )
            }
            print("✅ [1/6] 物理网卡过滤校验通过（精准排除 lo0/utun/awdl/llw/bridge 防重复计数）")
        }

        // 测试 2：正常 1s 差分测速、多物理口汇总与活跃接口判定
        do {
            let mon = NetworkSpeedMonitor()
            let t0 = mon.sample(
                counters: [
                    NetworkInterfaceCounter(name: "lo0", isLoopback: true, rxBytes: 9_000_000, txBytes: 9_000_000),
                    NetworkInterfaceCounter(name: "utun3", rxBytes: 5_000_000, txBytes: 5_000_000),
                    NetworkInterfaceCounter(name: "en0", rxBytes: 1_000_000, txBytes: 200_000),
                    NetworkInterfaceCounter(name: "en1", rxBytes: 500_000, txBytes: 100_000)
                ],
                at: 100.0
            )
            assertTrue(t0.isConnected && !t0.hasValidDelta, "首帧应建立基线且速率为 0")
            assertTrue(t0.rxBytesPerSec == 0 && t0.txBytesPerSec == 0, "首帧速率必须为 0")
            assertTrue(t0.totalRxBytes == 1_500_000 && t0.totalTxBytes == 300_000, "首帧累计字节应仅汇总物理口 en0+en1")

            let t1 = mon.sample(
                counters: [
                    NetworkInterfaceCounter(name: "lo0", isLoopback: true, rxBytes: 99_000_000, txBytes: 99_000_000),
                    NetworkInterfaceCounter(name: "utun3", rxBytes: 50_000_000, txBytes: 50_000_000),
                    NetworkInterfaceCounter(name: "en0", rxBytes: 4_565_158, txBytes: 331_072), // +3.40 MiB, +128 KiB
                    NetworkInterfaceCounter(name: "en1", rxBytes: 500_000, txBytes: 100_000)
                ],
                at: 101.0
            )
            assertTrue(t1.hasValidDelta, "第二帧应输出有效差分速率")
            assertTrue(abs(t1.rxBytesPerSec - 3_565_158.0) < 1.0, "下行速率计算偏差: \(t1.rxBytesPerSec)")
            assertTrue(abs(t1.txBytesPerSec - 131_072.0) < 1.0, "上行速率计算偏差: \(t1.txBytesPerSec)")
            assertTrue(t1.activeInterface == "en0", "活跃接口应判定为流量最大的 en0，实际: \(t1.activeInterface)")
            assertTrue(t1.compactRxText == "3.4M" && t1.compactTxText == "128K", "样式 A 紧凑格式化异常: ↓\(t1.compactRxText) ↑\(t1.compactTxText)")
            print("✅ [2/6] 差分测速与多口汇总通过 (↓\(t1.compactRxText) / ↑\(t1.compactTxText) @ \(t1.activeInterface))")
        }

        // 测试 3：32-bit 计数器回绕保护 & 驱动重置归零防尖峰
        do {
            let wrapDelta = NetworkSpeedMonitor.safeByteDelta(
                previous: 0xFFFF_F000,
                current: 0x0000_1000,
                is32Bit: true
            )
            assertTrue(wrapDelta == 0x2000, "32-bit 回绕增量应为 8192，实际 \(wrapDelta)")

            // 若 32-bit 计数器从 500MB 直接重置到 100B（非真实回绕），应安全归零而不是算出 3.8GB/s
            let fakeWrapDelta = NetworkSpeedMonitor.safeByteDelta(
                previous: 500_000_000,
                current: 100,
                is32Bit: true
            )
            assertTrue(fakeWrapDelta == 0, "非回绕的计数器重置应安全归零，实际 \(fakeWrapDelta)")

            // 64-bit 计数器倒退直接归零
            let reset64 = NetworkSpeedMonitor.safeByteDelta(
                previous: 10_000_000_000,
                current: 1024,
                is32Bit: false
            )
            assertTrue(reset64 == 0, "64-bit 倒退必须安全归零，实际 \(reset64)")
            print("✅ [3/6] 32-bit 回绕保护与驱动重置防尖峰通过")
        }

        // 测试 4：深睡唤醒首帧防尖峰（显式 reset + 超时 dt > 5s 隐式保护）
        do {
            let mon = NetworkSpeedMonitor()
            _ = mon.sample(counters: [NetworkInterfaceCounter(name: "en0", rxBytes: 1_000_000, txBytes: 1_000_000)], at: 10.0)
            // 模拟合盖深睡 300 秒后后台收了 200MB 邮件，即使漏收通知 dt=300s 也不能出尖峰
            let wakeSpikeGuard = mon.sample(
                counters: [NetworkInterfaceCounter(name: "en0", rxBytes: 201_000_000, txBytes: 21_000_000)],
                at: 310.0
            )
            assertTrue(!wakeSpikeGuard.hasValidDelta && wakeSpikeGuard.rxBytesPerSec == 0 && wakeSpikeGuard.txBytesPerSec == 0, "dt>5s 唤醒首帧必须归零重基线")

            // 显式 reset 后首帧也必须归零
            mon.reset()
            let afterReset = mon.sample(
                counters: [NetworkInterfaceCounter(name: "en0", rxBytes: 250_000_000, txBytes: 30_000_000)],
                at: 311.0
            )
            assertTrue(!afterReset.hasValidDelta && afterReset.rxBytesPerSec == 0, "reset() 后首帧必须归零")
            print("✅ [4/6] 深睡唤醒防尖峰与 reset() 校验通过")
        }

        // 测试 5：断网自动归零与重连首帧无尖峰
        do {
            let mon = NetworkSpeedMonitor()
            _ = mon.sample(counters: [NetworkInterfaceCounter(name: "en0", rxBytes: 1_000_000, txBytes: 500_000)], at: 1.0)
            let active = mon.sample(counters: [NetworkInterfaceCounter(name: "en0", rxBytes: 2_048_576, txBytes: 631_072)], at: 2.0)
            assertTrue(active.rxBytesPerSec > 1_000_000, "断网前应有正常速率")

            // 模拟断网（en0 失去 IP 或停用）
            let offline = mon.sample(
                counters: [NetworkInterfaceCounter(name: "en0", isUpAndRunning: true, hasIPAddress: false, rxBytes: 2_048_576, txBytes: 631_072)],
                at: 3.0
            )
            assertTrue(!offline.isConnected && offline.rxBytesPerSec == 0 && offline.txBytesPerSec == 0 && offline.activeInterface.isEmpty, "断网必须立即归零")

            // 重连首帧仅建基线不出尖峰
            let reconnected = mon.sample(
                counters: [NetworkInterfaceCounter(name: "en0", isUpAndRunning: true, hasIPAddress: true, rxBytes: 8_000_000, txBytes: 2_000_000)],
                at: 4.0
            )
            assertTrue(reconnected.isConnected && !reconnected.hasValidDelta && reconnected.rxBytesPerSec == 0, "重连首帧不应出现尖峰")
            print("✅ [5/6] 断网自动归零与重连无尖峰校验通过")
        }

        // 测试 6：格式化器境界值 + 本机真实内核接口读取烟雾测试
        do {
            assertTrue(NetworkSpeedFormatter.compactMenuRate(0) == "0K", "0 B/s 应为 0K")
            assertTrue(NetworkSpeedFormatter.compactMenuRate(512) == "0K", "512 B/s 静默阈值内应为 0K")
            assertTrue(NetworkSpeedFormatter.compactMenuRate(2.4 * 1024) == "2.4K", "2.4 KB/s 格式化异常")
            assertTrue(NetworkSpeedFormatter.compactMenuRate(128 * 1024) == "128K", "128 KB/s 格式化异常")
            assertTrue(NetworkSpeedFormatter.compactMenuRate(3.4 * 1024 * 1024) == "3.4M", "3.4 MB/s 格式化异常")
            assertTrue(NetworkSpeedFormatter.compactMenuRate(1.25 * 1024 * 1024 * 1024) == "1.2G" || NetworkSpeedFormatter.compactMenuRate(1.25 * 1024 * 1024 * 1024) == "1.3G", "GB/s 格式化异常")
            assertTrue(NetworkSpeedFormatter.totalBytes(0) == "0 B", "0 B 累计格式化异常")
            assertTrue(NetworkSpeedFormatter.totalBytes(1_374_389_535) == "1.28 GB", "1.28 GB 累计格式化异常: \(NetworkSpeedFormatter.totalBytes(1_374_389_535))")

            let liveList = NetworkSpeedMonitor.readSystemInterfaces()
            assertTrue(!liveList.isEmpty, "本机 Darwin sysctl/getifaddrs 应至少读取到一个网卡接口")
            let mon = NetworkSpeedMonitor()
            let snap = mon.sampleSystem()
            print("✅ [6/6] 格式化与本机 Darwin 零子进程读取通过（扫描到 \(liveList.count) 个接口，当前活跃: \(snap.activeInterface.isEmpty ? "无" : snap.activeInterface)，累计 ↓\(NetworkSpeedFormatter.totalBytes(snap.totalRxBytes)) / ↑\(NetworkSpeedFormatter.totalBytes(snap.totalTxBytes))）")
        }

        print("🎉 全部 6 组 NetworkSpeedMonitor 自动化断言通过！")
    }
}
