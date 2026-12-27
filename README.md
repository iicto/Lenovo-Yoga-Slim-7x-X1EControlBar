# Lenovo Yoga Slim 7x · X1EControlBar v2.0.0

<p align="center">
  <strong>Lenovo Yoga Slim 7x (14Q8X9 / <code>83ED</code> · Snapdragon <code>X1E-78-100</code>) 原生 macOS 菜单栏一站式控制中心</strong><br/>
  深度融合 <code>ErhaiStatus</code> Bento 系统监控、快捷开关与零唤醒节能架构 · 集三栏控制中心 · 独立滚轮反转 · 保持唤醒 · 纯应用层多系统切换 · PMIC 限充 · <code>EC63-quiet55</code> · PLD 实测曲线 · 四扬声器音效工坊与 AI 降噪麦于一体
</p>

<p align="center">
  <a href="https://github.com/iicto/Lenovo-Yoga-Slim-7x-X1EControlBar/releases/latest"><img src="https://img.shields.io/badge/Release-v2.0.0-2563eb?style=flat-square" alt="Release v2.0.0" /></a>
  <img src="https://img.shields.io/badge/macOS-15%20%7C%2026%20%7C%2027-0f172a?style=flat-square&logo=apple" alt="macOS 15/26/27" />
  <img src="https://img.shields.io/badge/Arch-ARM64%20(X1E--78--100)-0891b2?style=flat-square" alt="ARM64 X1E-78-100" />
  <img src="https://img.shields.io/badge/Swift-5%20%C2%B7%20Zero%20Deps-f97316?style=flat-square&logo=swift&logoColor=white" alt="Pure Swift 5" />
  <a href="https://github.com/iicto/X1EAudio-MicNS/releases/latest"><img src="https://img.shields.io/badge/Companion%20HAL-X1EAudio--MicNS%20v2.2.0-16a34a?style=flat-square" alt="X1EAudio-MicNS v2.2.0" /></a>
</p>

<p align="center">
  <img src="docs/preview-v1.7.0-system.png" alt="电源与散热深空暗黑悬浮窗、PLD 实测曲线与音麦双态快捷条" width="275" valign="top" />
  &nbsp;
  <img src="docs/preview-v1.7.0-audio.png" alt="仿 SoundSource 四扬声器音效工坊（13 套预设与 10 段 EQ）" width="275" valign="top" />
  &nbsp;
  <img src="docs/preview-v1.7.0-mic.png" alt="AI 降噪麦克风控制台（一键切麦、全局闭麦、降噪强度与增益热调）" width="275" valign="top" />
</p>

<p align="center">
  <sub>左：电源与散热主面板（PLD 实测 + EC63 + 限充 + PSCI/DDR 诊断） &nbsp;|&nbsp; 中：仿 SoundSource 四扬声器音效工坊 &nbsp;|&nbsp; 右：AI 降噪麦克风控制台</sub>
</p>

---

## 生态配套一览

本项目基于纯 Swift 5 + SwiftUI + AppKit + CoreAudio + IOKit + ServiceManagement 构建，**零第三方依赖、待机极低开销**。各模块按需协同工作：

| 模块 | 对应仓库 / 组件 | 作用 | 是否必需 |
| :--- | :--- | :--- | :---: |
| **菜单栏控制中心** | 本仓库 (`X1EControlBar.app v2.0.0`) | 三栏 Bento 监控、快捷控制与独立滚轮反转、电源散热调校、PLD 实时曲线、实时双行网速、四扬声器 & AI 降噪麦控制台 | **必需** |
| **四扬声器 DSP + AI 降噪麦驱动** | [iicto/X1EAudio-MicNS v2.2.0](https://github.com/iicto/X1EAudio-MicNS) | 提供 4 通道 LR4 主动分频 DSP、13 套音效预设、RNNoise 降噪麦与 0.15s 免密热加载 | 使用「音效工坊」必需 |
| **硬件功放解封内核与引导** | [iicto/Snapdragon-Hackintosh (`integrated-20261221`)](https://github.com/iicto/Snapdragon-Hackintosh/tree/integrated-20261221) | 4 颗 WSA8845 功放高低音独立推力解封（低音 `+3.0 dB` / 高音 `0.0 dB`）、合盖唤醒音频修复与 PLD/EC sysctl | 推荐配套 |
| **EC63 静音风扇固件** | 本仓库 `firmware/` 目录 | `EC 00.63.00` + `Mode 0x11` `55 °C` 零噪停转风扇曲线 + EC62 黄金回滚底包 | 可选增强 |

---

## 核心特性（v1.8.0）

### 1. 零子进程实时网速监控与样式 A 彩色双行菜单栏（v1.8.0 新增）
<p align="left">
  <img src="docs/preview-v1.8.0-netbar.png" alt="样式 A 双行彩色菜单栏实时网速（深浅色菜单栏自适应）" width="320" />
</p>

- **零子进程原生采集**：复用现有 `1s` 采样节拍，通过 BSD 原生 `sysctl(NET_RT_IFLIST2)` 直接读取活跃物理网卡（`en*` / `pdp_ip*`）64-bit 收发字节计数（异常时自动回退 `getifaddrs` 32-bit 计数并启用回绕保护），精准过滤 `lo0 / utun* / awdl* / llw* / bridge*` 防重复计数，单次耗时 `< 0.05 ms`；
- **防尖峰与自动归零**：内置合盖深睡唤醒首帧防尖峰（`reset()` + `dt > 5s` 断点保护）与断网自动归零，杜绝醒后闪出假几百 MB/s；
- **样式 A 双行上下堆叠（省宽定宽 + 深浅色自适应）**：紧接在电量/功耗/温度/风扇右侧，深色菜单栏直出**上行粉紫 `#EB88FF` / 下行蔚蓝 `#3EAAFF`**，浅色菜单栏自动切换同色相高对比色并通过 `effectiveAppearance` KVO 实时跟随壁纸明暗变化；固定列宽零左右抖动；
- **防 GPU Slumber 唤醒跳过重绘**：内置 `StatusBarRenderKey` 帧去重，当上下行均 `< 1 KB/s`（静默 `0K`）且其余数值未变时完全跳过菜单栏重绘；
- **同色系悬浮窗卡片 & 独立显隐开关**：悬浮窗「实时网络速率」卡片展示实时下行/上行速率、本次开机累计收发流量与活跃接口名（`en0`），右键快捷菜单、卡片胶囊与高级偏好设置均支持一键显隐。

### 2. 仿 SoundSource「音效工坊」：四扬声器 DSP + AI 降噪麦克风
- **同窗二级切换，不额外占菜单栏图标**：顶栏极简两栏切换 `电源与散热 | 音效工坊`，音效工坊内部切换 `🔊 四扬声器 | 🎙 AI 降噪麦`；电源首页顶部提供极简 1 行**音麦双态快捷条**，右键菜单提供「🎛 音效」与「🎙 麦克风」双快捷子菜单；
- **四扬声器 4 通道 DSP V2.1 实时调音**（配套 `X1EAudio-MicNS v2.2.0`）：
  - **13 套实听校准预设 + 自定义预设管理**：内置 `MacBook 暖厚 / 杜比影院 / 魔力增响 / 深夜影院 / Hi-Fi 原声 / 重低音 / 流行 Pop / 清澈人声 / 古典爵士 / 电音舞曲 / 游戏辨位 / 护耳柔高音 / 原始直通`，支持自由保存与删除自定义预设；
  - **四维音色精调 + 10 段 ISO 图形 EQ (`32 Hz – 16 kHz`)**：实时调节 `魔力增响 / 低音厚度 / 高音柔化 / 空间声场` 与 10 段垂直推子，60 ms 防抖免密码原子写入 `/Users/Shared/X1EAudio/dsp.json`，驱动侧 **0.15 秒无爆音平滑生效**；
  - **WSA8845 硬件功放遥测**：直读 `debug.x1e_audio_status`，底部实时显示 `out4ch` 四通道态、4 颗 WSA8845 健康数与高低音模拟推力（兼容新版 `pa_w/pa_t` 与旧版 `pa` 格式）；
- **AI 降噪麦克风全链路热控（v1.7.0 新增）**：
  - **原生 CoreAudio 一键切换默认麦**：毫秒级切换 `AI 降噪麦 (RNNoise)` ↔ `原始双麦`，解决系统默认麦易漏切痛点；
  - **一键全局硬闭麦（Mute）**：HAL 底层同时切断降噪麦与原始双麦输出，会议防漏音；
  - **0.15 秒免密热调降噪与拾音**：三档场景快选（`轻度自然 60% / 均衡会议 85% / 强力净噪 100%`）、`0–100%` 干湿比滑块、`-6 ~ +18 dB` 前置拾音增益（内置 `tanh` 防爆音软限幅）、120 ms 柔和 VAD 背景静音门及 `双麦平均 / 仅左麦 / 仅右麦 / 差分反相` 阵列拾音模式热切；
  - **零耗电运行态反馈**：录音活跃时实时展示降噪抑制 dB 与人声 VAD 概率，待机 0% CPU 零磁盘唤醒；扬声器调音与麦克风配置彻底解耦互不覆盖。

### 3. 统一四策略功耗引擎 + 核心控制全模式解耦
- **原生节能（推荐）**：保留内核原生三簇动态调频（`gov=3`，Yoga 闲时可降至 `710.4 MHz`），离电时自动事务级降低 GPU 加速下限（`anim_opp=0 / swap_opp=3 / target=75`），插电、切换、休眠或退出时无损精准还原，并自动跳过已被外部工具修改的键；
- **静音自适应 (`AutoGovernor`)**：默认稳驻 `S0 (1.67 GHz)` 过滤桌面短突刺，高载自动跃升 `S1 (2.52 GHz) → S2 (3.42 GHz)`，内置睡眠唤醒 `+1.5s / +4.0s` 双重校频自愈与高温自动借调 EC 增风；
- **仅监控 / 手动预设**：支持完全只读监控，或自由切换 `极静办公 / 均衡省电 / 原厂默认` 与底层 sysctl 微调；
- **全模式解耦**：无论处于哪种调频策略，**PMIC 电池硬件限充（65% / 85% / 95% / 100%）** 与 **`EC63-quiet55` 风扇余量 / 档位切换 / ❄️ 一键速冷** 始终保持可见且可用。

### 4. 三级硬件功耗源 + 2 秒防锯齿保持 + 30 分钟实时曲线
- **三级功耗源降级链（诚实标注来源）**：
  1. **Yoga PLD 硬件分路实测 (`debug.x1e_power`)**：严格校验 `ms1000` / `ms100` 双窗口时间戳单调递增（首帧仅作基准），直接读取三簇 CPU（`c0/c1/c2`）、整机 `SYS`、非 CPU 余量与 `USB 输入/输出`（标注 **`PLD 实测`**，插电亦可绘出真实整机曲线）；
  2. **内核 CPU 硬件功率 (`debug.x1e_cpu_power_mw`)**：自动探测纯 CPU 硬件功率接口（标注 **`硬件实测`**）；
  3. **X1E-78-100 物理功耗模型**：基于 13 档 OPP 电压-频率 $V(f)^2 \cdot f \cdot u$ 动态功耗 + TSENS 温度静态漏电 + 整机放电物理上界校验（标注 **`X1E 估算`**）；
- **UI 2 秒防锯齿短保持窗口**：界面曲线在 2 秒内平滑保持上帧真值，避免在实测与估算间锯齿跳动；同时 **CSV 录制字段严格零伪造**，仅记录真实新到达的硬件帧；
- **原生 `Canvas` 30 分钟动态曲线**：支持 `1分钟 / 5分钟 / 30分钟`（1800 点环形缓冲）切换、均值/峰值统计、整机功耗虚线对比、鼠标悬停准星读数与 `C0 / C1 / C2` 三簇分解；
- **紧凑菜单栏样式**：支持 `含整机/CPU`（如 `8.0/4.3W`）、`含 CPU 功率`、`含实时电流`、`紧凑`、`极简` 5 种状态栏样式。

### 5. 硬件诊断（PSCI / DDR）与 30 列 CSV 功耗录制
- 默认展开「硬件诊断与 CSV 功耗录制」卡片（可折叠）：直观展示 `machdep.x1e_idle` PSCI 空闲态与成功/错误计数、`debug.x1e_memlat_status` 的 `DDR / LLCC` 带宽请求；
- 支持一键录制 `3 / 5 / 10 分钟` 30 列结构化 CSV（含 PLD 分路、CPU/GPU 频点与温度、PSCI、DDR/LLCC、VPU 编解码、OLED 刷新率与亮度）；
- 「复制诊断快照」一键汇总功耗、电池、散热、四扬声器 DSP 与 AI 降噪麦完整运行态，方便排障与社区交流。

### 6. 深空暗黑圆角独立悬浮窗（左键直开）
- **左键菜单栏图标**：默认直接打开 / 收起无灰色标题栏遮挡的深空暗黑圆角独立悬浮窗（16pt 圆角 + 微光描边），首次自动停靠于菜单栏图标正下方偏右；
- **自由拖拽与常驻置顶**：按住空白区即可任意拖动，支持 `hidesOnDeactivate = false` 实时盯盘；顶栏右侧提供 `📌 置顶切换`、`🔄 立即刷新`、`✕ 收起` 三个极简按钮。

---

## 快速安装

### 方式一：直接下载 Release 预编译 ARM64 安装包（推荐）
前往本仓库 [Releases](https://github.com/iicto/Lenovo-Yoga-Slim-7x-X1EControlBar/releases/latest) 下载 `X1EControlBar-v2.0.0-arm64.zip`，解压后将 `X1EControlBar.app` 拖入 `/Applications/` 并打开即可。

> 如需使用「音效工坊」的四扬声器 13 套预设与 AI 降噪麦热调，请同步从 [iicto/X1EAudio-MicNS Releases](https://github.com/iicto/X1EAudio-MicNS/releases/latest) 安装 `X1EAudio.driver v2.2.0`。

### 方式二：在 Yoga Slim 7x 本机原生编译
```bash
git clone https://github.com/iicto/Lenovo-Yoga-Slim-7x-X1EControlBar.git
cd Lenovo-Yoga-Slim-7x-X1EControlBar
bash build.sh

# 停止旧版并安装到 /Applications
pkill -x X1EControlBar 2>/dev/null || true
sudo rm -rf /Applications/X1EControlBar.app
sudo cp -a build/X1EControlBar.app /Applications/X1EControlBar.app
open -a /Applications/X1EControlBar.app
```

### 跨架构编译、非 Yoga Mac 演示模式与全套单测
```bash
# 1. 运行全套 7 组单元测试（33 项断言：功率物理模型 + PLD/PSCI/CSV/BatteryGPU + 音效与降噪麦 + 实时网速 + 系统遥测 + Boot Mailbox + 菜单栏偏好）
bash Tests/check.sh

# 2. 在 Intel Mac 上为 Yoga Slim 7x 交叉编译 ARM64 版本
TARGET_ARCH=arm64 bash build.sh

# 3. 在非 Yoga Mac 上编译并以演示模式预览完整 UI（含 PLD 曲线、四扬声器与 AI 降噪麦）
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
| `firmware/ec62-power-FnLock-S5-wake-v3-combined-128KiB.img` | `131,072 B` | `7b5a8b432b8660f4` | **EC62 黄金回滚底包**：`EC62 + v3` 修复电源键 / FnLock / S5 唤醒底包（搭配官方 BIOS `NHCN62WW`） |
| `firmware/EC163-v3-port-payload-64KiB.bin` | `65,536 B` | `e05cd50c1ce474af` | **EC63-v3 原曲线底包**：含 `00.63.00` 深睡防竞态修复与 `v3` 补丁，保留原厂三套风扇曲线 |
| `firmware/build_ec163_quiet55_portable.py` | `7,831 B` | `e616d6f873593a15` | 通用复现与风扇曲线微调脚本（基于原曲线底包重编并自动重算三组硬件校验和） |
| `firmware/openabl/openabl.efi` | `236,544 B` | `725c45813a37e852` | UEFI 环境下安全刷写 / 导出备份 EC 固件的 OpenABL 刷写器 |

刷写前校验完整性：
```bash
cd firmware && shasum -a 256 -c SHA256SUMS.txt
```

---

## 常见问题（FAQ）

- **切预设或拖滑块没有声音变化？**
  请确认已安装配套的 [X1EAudio-MicNS v2.2.0](https://github.com/iicto/X1EAudio-MicNS/releases/latest)（`X1EAudio.driver`），且 `/Users/Shared/X1EAudio/` 对当前用户可写（`ls -ld /Users/Shared/X1EAudio`）。
- **「AI 降噪麦」卡片提示「未检测到设备」？**
  请检查 `system_profiler SPAudioDataType` 是否列出 `Yoga Slim 7x Mic (Noise Reduced)`；若未出现，请重新热部署 `X1EAudio.driver v2.2.0` 并重启 `coreaudiod`。
- **更新后菜单栏图标无反应或显示旧版？**
  执行 `pkill -x X1EControlBar && open -a /Applications/X1EControlBar.app` 重启即可。

---

## 目录结构

```text
Lenovo-Yoga-Slim-7x-X1EControlBar/
├── build.sh                     # 单步编译与严格自签名脚本（支持 arm64 交叉编译）
├── Resources/Info.plist         # 应用元信息（v1.8.0 / Build 10）
├── Sources/
│   ├── main.swift               # 菜单栏常驻入口、单实例防重与退出还原钩子
│   ├── YogaPower.swift          # PLD 分路解析、PSCI 空闲态、BatteryGPU、ControlStrategy 与 30 列 CSV 录制
│   ├── Models.swift             # 电池/散热/CPU功率模型与 EC63-quiet55 余量算法
│   ├── NetworkSpeedMonitor.swift # 零子进程 NET_RT_IFLIST2 64-bit 物理网卡采样、回绕/唤醒防尖峰与样式 A 格式化
│   ├── AudioStudio.swift        # 13 套四扬声器预设、10 段 EQ、AI 降噪麦热调模型与 WSA8845 反相 dB 解析
│   ├── AutoGovernor.swift       # host_processor_info 12核采样与 S0/S1/S2 自适应状态机
│   ├── CpuPowerEstimator.swift  # 三级功率源 + 2s 防锯齿短保持 + 1800s(30分钟) 环形缓冲
│   ├── SystemBridge.swift       # IOKit 电池、CoreAudio 切默认麦、4096B 原子 sysctl 与诊断快照导出
│   ├── TelemetryStore.swift     # SwiftUI 响应式状态仓库（按可见性节流刷新）
│   ├── PowerCurveView.swift     # 纯 Canvas 30 分钟功率曲线、PLD 整机/USB 条与三簇分解
│   ├── AudioStudioView.swift    # 仿 SoundSource 四扬声器面板 + 3 卡极简 AI 降噪麦控制台
│   ├── DashboardView.swift      # 深空暗黑圆角悬浮窗主面板（音麦双态快捷条、策略、EC63、限充与诊断）
│   └── AppController.swift      # 状态栏双交互、右键双音频子菜单、悬浮窗管理与 CSV 录制主控
├── Tests/
│   ├── check.sh                 # 一键运行全套 19 组单元测试（兼容 CLT 模块映射）
│   ├── verify_estimator.swift   # 功耗物理模型单调性、区间校准、离电约束与 30 分钟缓冲单测（5 组）
│   ├── verify_yoga.swift        # PLD、PSCI、2s 防锯齿/CSV 零伪造、BatteryGPU 事务回滚单测（7 组）
│   ├── verify_audio.swift       # 13 套预设、10 段 EQ、AI 降噪麦往返钳位与 WSA8845 解析单测
│   └── verify_net.swift         # 物理口过滤、差分测速、32-bit 回绕保护、唤醒防尖峰与断网归零单测（6 组）
├── firmware/
│   ├── EC163-v3-port-quiet55-64KiB.bin                   # 当前主力 EC63-quiet55 静音修改版
│   ├── ec62-power-FnLock-S5-wake-v3-combined-128KiB.img  # EC62 黄金回滚底包
│   ├── EC163-v3-port-payload-64KiB.bin                   # EC63-v3 原曲线底包
│   ├── build_ec163_quiet55_portable.py                   # 曲线复现与微调脚本
│   ├── openabl/openabl.efi                               # OpenABL UEFI 刷写工具
│   └── SHA256SUMS.txt                                    # 固件 SHA-256 校验清单
└── docs/
    ├── preview-v1.8.0-netbar.png                         # v1.8.0 样式 A 双行彩色实时网速状态栏预览图
    ├── preview-v1.7.0-system.png                         # v1.7.0 电源与散热主面板预览图
    ├── preview-v1.7.0-audio.png                          # v1.7.0 四扬声器音效工坊预览图
    ├── preview-v1.7.0-mic.png                            # v1.7.0 AI 降噪麦控制台预览图
    └── EC维护保养手册_EC63-quiet55.md                     # EC 刷写、回滚与保养手册
```

---

## 版本演进

- **v2.0.0**：
  - **三栏 Bento 控制中心 + 内联自定义页**：升级为 `系统概览 | 功耗与散热 | 音效工坊` 顶部三栏，新增双列 CPU/内存 Bento 卡片（30 点折线图、三色内存条与压力等级）、实时网络双线折线图与 IPv4/报文统计、Wave 1 硬件总览（VPU33 / GPU Slumber / 显示 / 存储 / 运行时间）及渐进式展开/收起；延续非透明深空暗黑底板杜绝 Adreno GPU 毛玻璃闪烁；
  - **Control Center 快捷开关与独立滚动反转**：内置 6 枚圆形开关（保持唤醒 / 鼠标反向 / 触控板反向 / 一键速冷 / 全局闭麦 / 音效直通），每项支持独立钉选到菜单栏；滚轮反转采用独立线程 `CGEventTap` + `dlsym` 动态 `IOHIDEventGetSenderID` 隔离外接鼠标与触控板，全关时零 Hook 零权限请求；
  - **零唤醒双速调度 & 模块化菜单栏**：息屏/休眠/切用户彻底停采（0 定时器唤醒），后台待机默认 `2s` 低频刷新（支持 `1/2/5/10s`），前台/自适应/速冷/CSV 自动切回 `1s`；菜单栏支持自由拼装、宽度防抖、浅色高对比适配及旧版 `UserDefaults` 无损迁移；
  - **纯应用层多系统切换 & 无痕更新/开源致谢**：原生编解码 4 KiB `X1EMBOX1`（IEEE CRC32 + `Mode=0` 墓碑取消 + `kAERestart`，零 ESP 修改），内置无痕 GitHub Releases 更新检查与「关于与开源致谢」窗口（附 `NOTICE` 全文）；补齐 3 组新单测（全套 7 组 33 项断言全绿）与 `--snapshot` 离线 PNG 截图自测模式；
- **v1.8.0**：新增零子进程实时网速监控（BSD `NET_RT_IFLIST2` 64-bit 采样 + 32-bit 回绕/唤醒防尖峰 + 断网归零）、样式 A 双行彩色菜单栏（深色上行 `#EB88FF` / 下行 `#3EAAFF`、浅色高对比自适应与静止免重绘防 GPU 唤醒）及悬浮窗同色系实时网速卡片，补齐 `Tests/verify_net.swift` 6 组单元测试；
- **v1.7.0**：整合 AI 降噪麦克风控制台（CoreAudio 一键切麦、HAL 全局硬闭麦、降噪干湿比/软限幅增益/柔和 VAD 门限/双麦模式 0.15s 免密热调）、电源页音麦双态快捷条与右键麦克风子菜单；
- **v1.6.0**：融合仿 SoundSource 四扬声器「音效工坊」（13 套实听校准预设、自定义预设、四维精调、10 段 ISO 图形 EQ、WSA8845 高低音硬件 PA 遥测）；
- **v1.5.0**：融合 Yoga PLD 硬件分路实测、离电 GPU 节能、2 秒防锯齿保持、30 分钟实时曲线、PSCI/DDR 诊断与 30 列 CSV 录制、左键直开深空暗黑圆角独立悬浮窗；
- **v1.4.0**：纯 SwiftUI 现代化仪表盘、CPU 实时功率物理估算模型、`EC63-quiet55` 静音温控与 PMIC 电池限充。

---

## 致谢与开源合规
- 特别感谢 **[yzddmr6/ErhaiStatus](https://github.com/yzddmr6/ErhaiStatus)**（`BSD-2-Clause-Patent` 许可，完整许可与版权声明见根目录 [NOTICE](NOTICE) 及应用内 `Contents/Resources/NOTICE` /「关于与开源致谢」窗口）为 `v2.0.0` 提供的 Bento 网格视觉灵感、Mach/BSD 零子进程系统遥测算法、独立鼠标/触控板滚动反转机制、息屏零唤醒双速调度、内联自定义页及无痕更新检查架构思路；
- 感谢 [sqlsec/Snapdragon-Hackintosh](https://github.com/sqlsec/Snapdragon-Hackintosh) 为骁龙 X Elite macOS 生态奠定的内核与驱动基础；
- 感谢 [Kanepan/X1EControlBar](https://github.com/Kanepan/X1EControlBar) 贡献的 Yoga PLD 硬件分路实测解析、`BatteryGPU` 离电节能、PSCI/memlat 诊断与 30 列 CSV 采样思路；
- 感谢 [mccding/Snapdragon8Elite-Hackintosh](https://github.com/mccding/Snapdragon8Elite-Hackintosh) 与 Xiph.Org `RNNoise` 在实时降噪麦克风方向的开源贡献。
