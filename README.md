# X1EControlBar v1.6.0

**Lenovo Yoga Slim 7x (14Q8X9 / `83ED` · Snapdragon `X1E-78-100`) 原生 macOS 菜单栏电池、散热、PLD 硬件分路功耗、实时曲线与四扬声器音效工坊控制台**

基于纯 Swift 5 + SwiftUI + AppKit + IOKit + ServiceManagement 构建，零第三方依赖、极低常驻开销。v1.6.0 在 v1.5.0（融合 [Kanepan/X1EControlBar](https://github.com/Kanepan/X1EControlBar) PLD 实测、离电 GPU 节能、PSCI/DDR 诊断、30 列 CSV 录制、深空暗黑圆角悬浮窗与 `EC63-quiet55` 温控）基础上，新增 **仿 SoundSource 原生「音效工坊」**，直连 4 颗 WSA8845 四扬声器 DSP V2.1 引擎（配套 [iicto/X1EAudio-MicNS](https://github.com/iicto/X1EAudio-MicNS)），实现 **0.15 秒免密码热切换**。

<p align="center">
  <img src="docs/preview-v1.6.0-system.png" alt="X1EControlBar v1.6.0 电源与散热深空暗黑悬浮窗、PLD 实测与实时功率曲线" width="380" valign="top" />
  &nbsp;&nbsp;
  <img src="docs/preview-v1.6.0-audio.png" alt="X1EControlBar v1.6.0 仿 SoundSource 四扬声器音效工坊、13 套预设与 10 段图形 EQ" width="380" valign="top" />
</p>

---

## 核心特性（v1.6.0 · 新增仿 SoundSource 音效工坊）

### 0. 仿 SoundSource 四扬声器「音效工坊」（v1.6.0 新增）
- **同窗分段切换，不额外占菜单栏图标**：顶栏一键切换 `电源与散热 | 音效工坊`，电源页顶部常驻 1 行极简音效状态快捷条，右键菜单新增「🎛 音效」子菜单支持一键盲切与 Bypass；
- **13 套精心声学校准预设 + 自定义预设管理**：内置 `MacBook 旗舰 / 影院杜比 / 音乐高保真 / 清晰人声 / 超重低音 / 深夜护耳 / 播客电台 / 原声吉他 / 电子舞曲 / 游戏定位 / 会议通话 / 舒缓古典 / 室内扩音` 13 套预设与原始直通开关，支持自定义保存/删除预设；
- **四维精调滑块 + 10 段 ISO 图形均衡器**：实时调节 `魔力增响 / 低音厚度 / 高音柔化 / 空间声场` 及 `31 Hz – 16 kHz` 10 段垂直推子，60 ms 防抖免密码原子写入 `/Users/Shared/X1EAudio/dsp.json`，驱动侧 0.15 秒平滑交叉淡变生效；
- **硬件功放状态遥测**：底部直读内核 `debug.x1e_audio_status`，实时展示 `out4ch` 四通道激活态、4 颗 WSA8845 功放健康数及高低音硬件模拟推力（兼容新版 `pa_w/pa_t` 与旧版 `pa` 格式），同步写入「复制诊断快照」。

### 1. 统一四策略引擎 + 核心控制全模式解耦
- **原生节能（推荐）**：保留内核原生动态调频（`gov=3`，Yoga 闲时可降至 `710.4 MHz`），离电时自动事务级降低 GPU 加速下限（`anim_opp=0 / swap_opp=3 / target=75`），插电、切换、休眠或退出时无损精准还原，并自动跳过已被外部工具修改的键；
- **静音自适应 (`AutoGovernor`)**：默认稳驻 `S0 (1.67 GHz)` 过滤桌面短突刺，高载自动跃升 `S1 (2.52 GHz) → S2 (3.42 GHz)`，内置睡眠唤醒 `+1.5s / +4.0s` 双重校频自愈与高温自动借调 EC 增风；
- **仅监控 / 手动预设**：支持完全只读监控，或自由切换 `极静办公 / 均衡省电 / 原厂默认` 与底层 sysctl 微调；
- **全模式解耦**：无论处于哪种调频策略，**PMIC 电池硬件限充（65% / 85% / 95% / 100%）** 与 **`EC63-quiet55` 风扇余量 / 档位切换 / ❄️ 一键速冷** 始终保持可见且可用。

### 2. 三级硬件功耗源 + 2 秒防锯齿保持 + 30 分钟实时曲线
- **三级功耗源降级链（诚实标注来源）**：
  1. **Yoga PLD 硬件分路实测 (`debug.x1e_power`)**：严格校验 `ms1000` / `ms100` 双窗口时间戳单调递增（首帧仅作基准），直接读取三簇 CPU（`c0/c1/c2`）、整机 `SYS`、非 CPU 余量与 `USB 输入/输出`（标注 **`PLD 实测`**，插电亦可绘出真实整机曲线）；
  2. **内核 CPU 硬件功率 (`debug.x1e_cpu_power_mw`)**：自动探测纯 CPU 硬件功率接口（标注 **`硬件实测`**）；
  3. **X1E-78-100 物理功耗模型**：基于 13 档 OPP 电压-频率 $V(f)^2 \cdot f \cdot u$ 动态功耗 + TSENS 温度静态漏电 + 整机放电物理上界校验（标注 **`X1E 估算`**）；
- **UI 2 秒防锯齿短保持窗口**：当 `ms1000` 单秒时间戳未推进时，界面曲线在 2 秒内平滑保持上帧真值，避免在实测与估算间锯齿跳动（超过 2 秒才平滑降级）；同时 **CSV 录制字段严格零伪造**，仅记录真实新到达的硬件帧；
- **原生 `Canvas` 30 分钟动态曲线**：支持 `1分钟 / 5分钟 / 30分钟`（1800 点环形缓冲）无缝切换、均值/峰值统计、整机功耗虚线对比、鼠标悬停准星读数与 `C0 / C1 / C2` 三簇分解；
- **紧凑菜单栏样式**：新增 `含整机/CPU` 紧凑样式（如 `8.0/4.3W`），不撑宽菜单栏。

### 3. 硬件诊断（PSCI / DDR）与 30 列 CSV 功耗录制
- 默认展开「硬件诊断与 CSV 功耗录制」卡片（可按需折叠）：直观展示 `machdep.x1e_idle` PSCI 空闲态与成功/错误计数、`debug.x1e_memlat_status` 的 `DDR / LLCC` 带宽请求；
- 支持一键录制 `3 / 5 / 10 分钟` 30 列结构化 CSV（含 PLD 分路、CPU/GPU 频点与温度、PSCI、DDR/LLCC、VPU 编解码、OLED 刷新率与亮度），便于固件/内核调优对比分析；
- 升级 `readSysctlString` 为固定 4096B 缓冲区一次原子读取并校验 `\0`，彻底消除动态计数器长度竞态截断。

### 4. 深空暗黑圆角独立悬浮窗（左键直开）
- **左键菜单栏图标**：默认直接打开 / 收起无灰色标题栏遮挡的深空暗黑圆角独立悬浮窗（16pt 圆角 + 微光描边），首次自动停靠于菜单栏图标正下方偏右，窗口高度随屏幕可见区域自适应完整展开卡片；
- **自由拖拽与常驻置顶**：按住空白区即可任意拖动位置，支持 `hidesOnDeactivate = false` 实时盯盘；顶栏右侧提供 `📌 置顶切换`、`🔄 立即刷新`、`✕ 收起` 三个极简按钮；
- **右键快捷菜单**：极速切换策略、一键速冷、限充档位与复制完整诊断快照。

---

## 快速安装

### 方式一：直接下载 Release 预编译 ARM64 安装包（推荐）
前往本仓库 [Releases](https://github.com/iicto/X1EControlBar/releases) 下载 `X1EControlBar-v1.6.0-arm64.zip`，解压后将 `X1EControlBar.app` 拖入 `/Applications/` 并打开即可。

### 方式二：在 Yoga Slim 7x 本机原生编译
```bash
git clone https://github.com/iicto/X1EControlBar.git
cd X1EControlBar
bash build.sh

# 停止旧版并安装到 /Applications
pkill -x X1EControlBar 2>/dev/null || true
sudo rm -rf /Applications/X1EControlBar.app
sudo cp -a build/X1EControlBar.app /Applications/X1EControlBar.app
open -a /Applications/X1EControlBar.app
```

### 跨架构编译、非 Yoga Mac 演示模式与全套单测
```bash
# 1. 运行全套 12 组单元测试（功率物理模型 + PLD/PSCI/防锯齿/CSV/BatteryGPU）
bash Tests/check.sh

# 2. 在 Intel Mac 上为 Yoga Slim 7x 交叉编译 ARM64 版本
TARGET_ARCH=arm64 bash build.sh

# 3. 在非 Yoga Mac 上编译并以演示模式预览完整 UI、PLD 分路与实时曲线
BUILD_DIR_OVERRIDE=build-x86_64 bash build.sh
X1E_DEMO_MODE=1 build-x86_64/X1EControlBar.app/Contents/MacOS/X1EControlBar --demo --open-window
```

---

## 可选：配置电池限充免密 `sudoers`

配置仅放行 4 个固定参数的最小白名单，即可实现一键无感切限充与开机/唤醒自动恢复：

```bash
sudo tee /etc/sudoers.d/x1e-battery-set >/dev/null <<'EOF'
%admin ALL=(root) NOPASSWD: /usr/local/bin/x1e-battery-set 0, /usr/local/bin/x1e-battery-set 65, /usr/local/bin/x1e-battery-set 85, /usr/local/bin/x1e-battery-set 95
EOF
sudo chmod 0440 /etc/sudoers.d/x1e-battery-set
sudo visudo -c -f /etc/sudoers.d/x1e-battery-set
```

---

## 配套 EC 固件（Yoga Slim 7x `83ED` · 搭配 BIOS `NHCN62WW`）

> ⚠️ **刷写前务必插牢原装 65W 电源，确认 `BIOS Flip to Boot = Disabled`，并在 OpenABL 中先执行 `Export EC firmware` 备份原机固件！** 详见 [docs/EC维护保养手册_EC63-quiet55.md](docs/EC维护保养手册_EC63-quiet55.md)。

| 文件 | 大小 | SHA-256（前 16 位） | 说明 |
| :--- | ---: | :--- | :--- |
| `firmware/EC163-v3-port-quiet55-64KiB.bin` | `65,536 B` | `d7987e7ba14ce474` | **当前主力修改版**：`EC 00.63.00` + `v3` 工程机补丁 + `Mode 0x11` `55 °C` 零噪静音曲线 + `0x7FE6=65 °C` |
| `firmware/ec62-power-FnLock-S5-wake-v3-combined-128KiB.img` | `131,072 B` | `7b5a8b432b8660f4` | **EC62 黄金回滚底包**：`EC62 + v3` 修复电源键 / FnLock / S5 唤醒底包（搭配官方 BIOS `NHCN62WW`，即 ESP 中备份的 `ec62-fix.bin`） |
| `firmware/EC163-v3-port-payload-64KiB.bin` | `65,536 B` | `e05cd50c1ce474af` | **EC63-v3 原曲线底包**：含 `00.63.00` 深睡防竞态修复与 `v3` 补丁，保留原厂三套风扇曲线 |
| `firmware/build_ec163_quiet55_portable.py` | `7,831 B` | `e616d6f873593a15` | 通用复现与风扇曲线微调脚本（基于原曲线底包重编并自动重算三组硬件校验和） |
| `firmware/openabl/openabl.efi` | `236,544 B` | `725c45813a37e852` | UEFI 环境下安全刷写 / 导出备份 EC 固件的 OpenABL 刷写器 |

刷写前校验完整性：
```bash
cd firmware && shasum -a 256 -c SHA256SUMS.txt
```

---

## 目录结构

```text
X1EControlBar/
├── build.sh                     # 单步编译与自签名脚本（支持 arm64 交叉编译）
├── Resources/Info.plist         # 应用元信息（v1.5.0 / Build 7）
├── Sources/
│   ├── main.swift               # 菜单栏常驻入口、单实例防重与退出还原钩子
│   ├── YogaPower.swift          # PLD 分路解析、PSCI 空闲态、BatteryGPU、ControlStrategy 与 30 列 CSV 录制
│   ├── Models.swift             # 电池/散热/CPU功率模型与 EC63-quiet55 余量算法
│   ├── AutoGovernor.swift       # host_processor_info 12核采样与 S0/S1/S2 自适应状态机
│   ├── CpuPowerEstimator.swift  # 三级功率源 + 2s 防锯齿短保持 + 1800s(30分钟) 环形缓冲
│   ├── SystemBridge.swift       # IOKit 电池遥测、4096B 原子 sysctl、限充桥接与诊断导出
│   ├── TelemetryStore.swift     # SwiftUI 响应式状态仓库（按可见性节流刷新）
│   ├── PowerCurveView.swift     # 纯 Canvas 30 分钟功率曲线、PLD 整机/USB 条与三簇分解
│   ├── DashboardView.swift      # 现代化磨砂玻璃控制面板（解耦策略、EC63、限充与诊断抽屉）
│   └── AppController.swift      # 状态栏双交互、悬浮窗管理、策略调度与 CSV 录制主控
├── Tests/
│   ├── check.sh                 # 一键运行全套单元测试（兼容 CLT 模块映射）
│   ├── verify_estimator.swift   # 功耗物理模型单调性、区间校准、离电约束与 30 分钟缓冲单测
│   └── verify_yoga.swift        # PLD、PSCI、2s 防锯齿/CSV 零伪造、BatteryGPU 事务回滚单测
├── firmware/
│   ├── EC163-v3-port-quiet55-64KiB.bin                   # 当前主力 EC63-quiet55 静音修改版
│   ├── ec62-power-FnLock-S5-wake-v3-combined-128KiB.img  # EC62 黄金回滚底包
│   ├── EC163-v3-port-payload-64KiB.bin                   # EC63-v3 原曲线底包
│   ├── build_ec163_quiet55_portable.py                   # 曲线复现与微调脚本
│   ├── openabl/openabl.efi                               # OpenABL UEFI 刷写工具
│   └── SHA256SUMS.txt                                    # 固件 SHA-256 校验清单
└── docs/
    ├── preview-v1.5.0.png                                # v1.5.0 仪表盘预览图
    ├── preview-v1.4.0.png                                # v1.4.0 历史预览图
    └── EC维护保养手册_EC63-quiet55.md                     # EC 刷写、回滚与保养手册
```

---

## 致谢
- 感谢 [Kanepan/X1EControlBar](https://github.com/Kanepan/X1EControlBar) 贡献的 Yoga PLD 硬件分路实测解析、`BatteryGPU` 离电节能、PSCI/memlat 诊断与 30 列 CSV 采样思路。
