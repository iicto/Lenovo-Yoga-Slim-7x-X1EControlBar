import Foundation

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("❌ 断言失败: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct SystemMetricsTestRunner {
    static func main() {
        // 测试 1：CPU 用户/系统/总占用率差分计算
        do {
            let pct = SystemMetricsCollector.computeCpuPercentages(dUser: 20, dNice: 5, dSys: 15, dIdle: 60)
            assertTrue(pct != nil, "正常 tick 增量应返回有效百分比")
            assertTrue(abs(pct!.user - 25.0) < 0.01, "用户占比应为 25%，实际 \(pct!.user)")
            assertTrue(abs(pct!.system - 15.0) < 0.01, "系统占比应为 15%，实际 \(pct!.system)")
            assertTrue(abs(pct!.total - 40.0) < 0.01, "总占比应为 40%，实际 \(pct!.total)")
            assertTrue(SystemMetricsCollector.computeCpuPercentages(dUser: 0, dNice: 0, dSys: 0, dIdle: 0) == nil, "零增量应返回 nil")
            print("✅ [1/5] Mach CPU 占比差分数学校验通过")
        }

        // 测试 2：活动监视器口径内存占用分解
        do {
            let pageSize: UInt64 = 16384
            let gb: UInt64 = 1024 * 1024 * 1024
            let totalBytes = 32 * gb
            // 10 GiB app + 4 GiB wired + 2 GiB compressed = 16 GiB (50%)
            let m = SystemMetricsCollector.computeMemoryMetrics(
                internalPages: (11 * gb) / pageSize,
                purgeablePages: (1 * gb) / pageSize,
                wiredPages: (4 * gb) / pageSize,
                compressorPages: (2 * gb) / pageSize,
                pageSize: pageSize,
                totalBytes: totalBytes
            )
            assertTrue(m.valid, "内存快照应有效")
            assertTrue(m.appBytes == 10 * gb, "应用内存应扣除可清除页等于 10 GiB")
            assertTrue(m.wiredBytes == 4 * gb, "联动内存应为 4 GiB")
            assertTrue(m.compressedBytes == 2 * gb, "压缩内存应为 2 GiB")
            assertTrue(abs(m.usedPercent - 50.0) < 0.01, "已用百分比应为 50%，实际 \(m.usedPercent)")
            print("✅ [2/5] 内存分解（应用/联动/压缩）与百分比校验通过")
        }

        // 测试 3：格式化器边界值（字节/运行时间/报文千分位/预计时长）
        do {
            assertTrue(SystemMetricsFormatter.formatBytes(0) == "0 B", "0 B 格式异常")
            assertTrue(SystemMetricsFormatter.formatBytes(10_737_418_240) == "10.0 GB", "10 GiB 格式异常: \(SystemMetricsFormatter.formatBytes(10_737_418_240))")
            assertTrue(SystemMetricsFormatter.formatUptime(5 * 3600 + 47 * 60) == "5 小时 47 分", "运行时间格式异常")
            assertTrue(SystemMetricsFormatter.formatUptime(2 * 86400 + 3 * 3600) == "2 天 3 小时", "跨天运行时间格式异常")
            assertTrue(SystemMetricsFormatter.formatPacketCount(1_284_310) == "1,284,310", "报文千分位格式异常")
            assertTrue(SystemMetricsFormatter.formatEtaMinutes(65535) == nil, "65535 未知值必须过滤")
            assertTrue(SystemMetricsFormatter.formatEtaMinutes(125) == "2 小时 5 分", "分钟格式化异常")
            print("✅ [3/5] 字节、运行时间、报文与预计时长格式化校验通过")
        }

        // 测试 4：BatteryTelemetry 快充与 ETA 解析
        do {
            var b = BatteryTelemetry()
            b.externalConnected = true
            b.isCharging = true
            b.adapterWatts = 65
            b.timeToFullMin = 42
            assertTrue(b.isFastCharging, "65W 外接电源应识别为快充")
            assertTrue(b.fastChargeBadge == "PD · 65W", "快充胶囊应为 PD · 65W")
            assertTrue(b.etaSummary == "约 42分钟充满", "充电 ETA 异常: \(b.etaSummary ?? "nil")")

            b.externalConnected = false
            b.isCharging = false
            b.timeToEmptyMin = 315
            assertTrue(!b.isFastCharging, "离电不应识别为快充")
            assertTrue(b.etaSummary == "预计可用 5小时15分", "放电 ETA 异常: \(b.etaSummary ?? "nil")")
            print("✅ [4/5] 电池快充标识与充放电剩余时间校验通过")
        }

        // 测试 5：本机原生采集器烟雾测试 + 演示模式 30 点历史上限校验
        do {
            let collector = SystemMetricsCollector()
            _ = collector.sample(mask: .all)
            let snap = collector.sample(mask: .all)
            assertTrue(snap.memory.valid && snap.memory.totalBytes > 0, "本机内存采样应大于 0")
            assertTrue(snap.storage.valid && snap.storage.totalBytes > 0, "本机存储采样应大于 0")
            assertTrue(!snap.osVersionSummary.isEmpty, "系统版本摘要不应为空")

            let demoCollector = SystemMetricsCollector()
            var lastDemo = SystemOverviewSnapshot()
            for tick in 1...40 {
                lastDemo = demoCollector.sampleDemo(tick: tick, avgBusyPct: 20.0 + Double(tick % 10))
            }
            assertTrue(lastDemo.cpu.history.count == SystemMetricsCollector.maxHistoryPoints, "CPU 迷你折线图历史长度必须严格限制为 30 点")
            print("✅ [5/5] 本机原生零子进程采集与 30 点环形缓冲校验通过（总内存 \(SystemMetricsFormatter.formatBytes(snap.memory.totalBytes))）")
        }

        print("🎉 全部 5 组 SystemMetricsCollector 自动化断言通过！")
    }
}
