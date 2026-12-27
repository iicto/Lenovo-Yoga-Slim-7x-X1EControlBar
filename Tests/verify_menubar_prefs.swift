import Foundation

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("❌ 断言失败: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct MenuBarAndPrefsTestRunner {
    static func main() {
        // 测试 1：v1.8.0 旧 UserDefaults 偏好无损迁移至 v2.0 ControlBarPreferences
        do {
            let suiteName = "com.x1e.test.prefs.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }

            defaults.set(StatusBarDisplayStyle.withCurrent.rawValue, forKey: "displayStyle")
            defaults.set(false, forKey: "showNetSpeedInMenuBar")

            let migrated = ControlBarPreferences.load(from: defaults)
            assertTrue(migrated.menuBar.powerMode == .current, "旧 withCurrent 样式应迁移为 .current 功耗模式")
            assertTrue(migrated.menuBar.showNetwork == false, "旧隐藏网速开关应无损保留为 false")
            assertTrue(migrated.refreshInterval == .twoSeconds, "默认后台刷新周期应为 2 秒")

            // 持久化往返
            var updated = migrated
            updated.menuBar.showMemoryPercent = true
            updated.refreshInterval = .fiveSeconds
            updated.setPlacement(QuickControlPlacement(showInPanel: true, pinToMenuBar: true), for: "keep-awake")
            updated.save(to: defaults)

            let reloaded = ControlBarPreferences.load(from: defaults)
            assertTrue(reloaded == updated, "v2.0 偏好编解码往返必须完全一致")
            assertTrue(reloaded.placement(for: "keep-awake").pinToMenuBar, "钉选菜单栏状态必须持久化")
            print("✅ [1/4] v1.8.0 旧偏好无损迁移与 v2.0 持久化往返通过")
        }

        // 测试 2：MenuBarRenderer 指纹拼装、快充实心闪电与帧去重
        do {
            var batt = BatteryTelemetry()
            batt.percent = 85
            batt.limitStopSoc = 85
            batt.externalConnected = true
            batt.isCharging = true
            batt.adapterWatts = 65

            var therm = ThermalTelemetry()
            therm.tsensValid = true
            therm.maxTempC = 44.2
            therm.ecFanRpm = 0

            var power = CpuPowerSnapshot()
            power.totalWatts = 1.8
            power.batterySystemWatts = 5.3

            var sys = SystemOverviewSnapshot()
            sys.cpu.valid = true
            sys.cpu.totalPercent = 18.0
            sys.memory.valid = true
            sys.memory.usedPercent = 52.0

            var net = NetworkTelemetry()
            net.isConnected = true
            net.rxBytesPerSec = 2_500_000
            net.txBytesPerSec = 190_000

            var flags = MenuBarItemFlags()
            flags.showBattery = true
            flags.showCpuPercent = true
            flags.showMemoryPercent = true
            flags.powerMode = .sysAndCpu
            flags.showTemp = true
            flags.showFan = true
            flags.showNetwork = true

            let input = MenuBarRenderInput(
                flags: flags,
                isDarkBar: true,
                isRecordingCapture: false,
                battery: batt,
                thermal: therm,
                cpuPower: power,
                systemOverview: sys,
                network: net,
                ecBoostOverlay: .none
            )

            let fp = MenuBarRenderer.buildFingerprint(from: input)
            assertTrue(fp.symbolName == "bolt.fill" && fp.useAccentBoltTint, "65W 快充中应展示实心闪电图标")
            assertTrue(fp.titleText.contains("85%(85%)"), "电量与限充括号异常: \(fp.titleText)")
            assertTrue(fp.titleText.contains("18%"), "CPU 百分比缺失: \(fp.titleText)")
            assertTrue(fp.titleText.contains("M52%"), "内存百分比缺失: \(fp.titleText)")
            assertTrue(fp.titleText.contains("5.3/1.8W"), "整机/CPU 功耗缺失: \(fp.titleText)")
            assertTrue(fp.titleText.contains("44°C") && fp.titleText.contains("0"), "温度或风扇缺失: \(fp.titleText)")

            let renderer = MenuBarRenderer()
            let first = renderer.renderIfNeeded(input: input)
            let second = renderer.renderIfNeeded(input: input)
            assertTrue(first != nil && second == nil, "完全相同帧必须被指纹拦截跳过重绘")
            print("✅ [2/4] 模块化菜单栏指纹拼装、快充图标与帧去重校验通过")
        }

        // 测试 3：菜单栏固定槽位宽度防抖策略
        do {
            let w1 = MenuBarRenderer.stabilizeWidth(measured: 150.0, previous: 0, minFloor: 40.0)
            assertTrue(w1 == 150.0, "首帧宽度应等于实测宽")
            let w2 = MenuBarRenderer.stabilizeWidth(measured: 142.0, previous: w1, minFloor: 40.0)
            assertTrue(w2 == 150.0, "小幅收缩 (8pt <= 14pt) 必须保持原宽防止图标左跳")
            let w3 = MenuBarRenderer.stabilizeWidth(measured: 158.0, previous: w2, minFloor: 40.0)
            assertTrue(w3 == 158.0, "内容变宽必须立即扩张防截断")
            let w4 = MenuBarRenderer.stabilizeWidth(measured: 120.0, previous: w3, minFloor: 40.0)
            assertTrue(w4 == 120.0, "大幅收缩 (>14pt) 必须及时释放空间")
            print("✅ [3/4] 菜单栏固定宽防抖策略校验通过")
        }

        // 测试 4：UpdateChecker 语义化版本号比较
        do {
            assertTrue(UpdateChecker.compareVersions("1.8.0", "2.0.0") == .orderedAscending, "1.8.0 应小于 2.0.0")
            assertTrue(UpdateChecker.compareVersions("v2.0.0", "2.0.0") == .orderedSame, "v2.0.0 应等于 2.0.0")
            assertTrue(UpdateChecker.compareVersions("2.0.1", "2.0.0") == .orderedDescending, "2.0.1 应大于 2.0.0")
            assertTrue(UpdateChecker.compareVersions("2.10.0", "2.2.0") == .orderedDescending, "数值比较 2.10.0 应大于 2.2.0")
            print("✅ [4/4] 语义化版本号比较校验通过")
        }

        print("🎉 全部 4 组菜单栏与偏好配置自动化断言通过！")
    }
}
