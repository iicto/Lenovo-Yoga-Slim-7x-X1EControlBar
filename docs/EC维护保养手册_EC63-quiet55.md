# Lenovo Yoga Slim 7x (14Q8X9 / 83ED) EC 维护保养手册（`EC63-quiet55` 分享版）

**适用设备**：Lenovo Yoga Slim 7x Gen 9 / 14Q8X9（型号 `83ED` 工程机，Qualcomm Snapdragon `X1E-78-100`）  
**EC 硬件**：`ITE IT8987` 独立嵌入式控制器（8051 架构，`128 KiB` eFlash = Primary `P1 64 KiB` + Backup `P2 64 KiB`）  
**推荐固件组合**：BIOS `NHCN62WW`（`Flip to Boot = Disabled`）+ `BBK V:00.21.00$` + `EC VER:00.63.00$`（含 `v3` 工程机补丁 + `55 °C` 极致零噪静音曲线）  
**配套控制台**：`X1EControlBar v1.3.0 (Build 5)`（详阅同目录《X1EControlBar v1.3.0 编译安装与使用手册》）  
**修订日期**：2026-12-18

---

## 一、EC 硬件架构与工作机制总览

`IT8987` 是整机电源管理、按键/FnLock、合盖检测、充电协同与双风扇硬件温控的核心微控制器。它独立于高通 SoC 的 Secure Boot eFuse 验签体系，通过以下两条通路与主机交互：

- **UEFI 刷写通路**：`OpenABL 1.2 EC-R13`（`\EFI\OpenABL\openabl.efi` 或 U 盘 `\EFI\BOOT\Bootaa64.efi`）通过 I2C-HID（`048D:8987`）与 `IT8987` Bootblock 通信，采用按 `1 KiB` 扇区增量擦写（`0xE2` 擦除 / `0xE3` 写页）、原生硬件校验和确认（`Native primary checksum: ac`）与冷复位回读验证，刷写失败时具备内存级自动回滚机制。
- **操作系统运行时通路**：主机通过 GENI I2C5 从设备地址 `0x76` 读取 6 路热敏温度（`0x29..0x2E`）、风扇转速，并通过寄存器 `0x82`（`Smart_Fan_Mode`）动态切换三套硬件温控曲线（`0x11` 安静 / `0x13` 均衡 / `0x15` 性能）。

```mermaid
flowchart LR
    OS["操作系统层 (macOS X1EControlBar v1.3.0 / Ubuntu / Win11)"] -->|"GENI I2C5 (0x76) 读写 0x82 / 0x29..0x2E"| MAIN["IT8987 Main 固件 (0x2000..0xFB5F)"]
    UEFI["OpenABL 1.2 EC-R13"] -->|"I2C-HID (048D:8987) 增量擦写 P1 64KiB"| BBK["IT8987 Bootblock (0x0000..0x1FFF, BBK V:00.21)"]
    BBK -->|"上电验签 0x1FFC & 0xFB60"| MAIN
    MAIN -->|"查表状态机 (0x5CB9)"| FAN["双风扇 PWM 闭环 (Fan1 / Fan2)"]
    MAIN -->|"0x5E0B 协同告警 (0x7FE4..0x7FE7)"| SCI["主机 SCI 0x36 / 0x37 通知"]
    MAIN -->|"0x5FA5 硬保护 (0x0458 >= 118°C)"| SHUT["硬件强制过温关机 (0x71FF)"]
```

---

## 二、固件版本与标准校验和对照

刷机前务必核对文件大小与 SHA-256，**切勿删除或覆盖原有的黄金回滚底包**：

| 文件名 | 大小 | SHA-256 | 定位与说明 |
| :--- | ---: | :--- | :--- |
| `EC163-v3-port-quiet55-64KiB.bin` | `65,536 B` | `d7987e7ba14ce47407944566983ff6e30b81d0f196fd32e2551d896373681ae9` | **推荐主力版**：官方 `00.63.00` 底包 + `v3` 工程机补丁 + `0x11` 模式 `55 °C` 极致零噪静音曲线 + `0x7FE6=65 °C` |
| `EC163-v3-port-payload-64KiB.bin` | `65,536 B` | `e05cd50c1ce474afb846cd66c04936b070e1c3f67ea6358803d07f973dfe764b` | **EC63 原曲线底包**：含 `00.63.00` S0ix 深睡防竞态修复与 `v3` 补丁，三套风扇曲线 100% 保持原厂 |
| `ec62-power-FnLock-S5-wake-v3-combined-128KiB.img` | `131,072 B` | `7b5a8b432b8660f462a29b6e6c397006191c4f475a7dd7a9c7a6c4a3085cf894` | **EC62 黄金回滚底包**：长期验证稳定的 `EC62 + v3` 版本（建议常驻 ESP 分区根目录备查） |

> [!NOTE]
> `OpenABL 1.2 EC-R13` 原生兼容 **64 KiB (`0x10000`)** 与 **128 KiB (`0x20000`)** 两种镜像大小，且**永远只对比和刷写 Primary 前 64 KiB**（`0x0000..0xFFFF`）；Bootblock（`0x0000..0x1FFF`）在 `BBK V:00.21` 同版本下保持 0 字节写入，风险极低。

---

## 三、EC 固件底层地图与温控曲线规范

### 1. Flash 布局与四组校验和公式（32 位大端）

| 地址区间 / 偏移 | 含义 | 说明与校验规则 |
| :--- | :--- | :--- |
| `0x0000..0x1FFF` | Bootblock（`BBK V:00.21.00$` `@0x0050`） | 包含 I2C-HID 写入协议与上电自检表（`0x0168..0x0188`），**严禁改动** |
| `0x1FFC..0x1FFF` | Bootblock 校验和 | `sum(img[0x0800:0x1FF0]) & 0xFFFFFFFF`（恒为 `0x000B8899`） |
| `0x2000..0xFB5F` | Main 固件区 | 含 `v3` 工程机 25 处补丁（`0x1605→0x1604` 及 `0x7C00`/`0x7C80`/`0x7D00`/`0x7D40` 四组 Hook）与 `00.63.00` 深睡防竞态补丁（`0xB1F8..0xB2D7`） |
| `0x7F00..0x7FFF` | 风扇温控表与告警阈值区 | `0x7F00/7F01` 复位初速（`3400/3200 RPM`）；`0x7F02` 性能 9 档；`0x7F5C` 均衡 7 档；`0x7FA2` 安静 5 档；`0x7FD4..0x7FE3` 表索引；`0x7FE4..0x7FEC` SCI 告警表；`0x7FED..0x7FFF` 全为 `0xFF`（无子表校验和） |
| `0xFB60..0xFB63` | **Main 主校验和（硬件必检）** | `sum(img[0x2000:0xFB60]) & 0xFFFFFFFF`（`quiet55` 为 `0x008C5C22`） |
| `0xFB64..0xFB67` | 全镜像预留校验和 | `sum(img[0x0000:0xFB60]) & 0xFFFFFFFF`（`quiet55` 为 `0x009B949E`） |
| `0xFB68..0xFB6B` | `0x0100` 起预留校验和 | `sum(img[0x0100:0xFB60]) & 0xFFFFFFFF`（`quiet55` 为 `0x009B272B`） |
| `0xFB80..0xFB8F` | 版本标识串 | `EC VER:00.63.00$` |

### 2. 温控引擎精确逻辑与安全防线

1. **三套曲线选择（寄存器 `0x82`）**：
   - `0x15`（十进制 `21`）：性能 9 档表 `@0x7F02`（保持原厂 100% 未动，作为随时可用的极限散热与「一键速冷 / 高温联动」兜底）；
   - `0x13`（十进制 `19`）：均衡 7 档表 `@0x7F5C`（保持原厂 100% 未动，适合插电中等负载或编译）；
   - `0x11`（十进制 `17`）：安静 5 档表 `@0x7FA2`（**已优化为 `quiet55` 极致零噪曲线**）。
2. **每档 10 字节格式（`>HBBHBBBB`）与状态机判断（`0x5CB9..0x5E0A`）**：
   - 结构：`[s1_ptr=0x0458, s1_up, s1_dn, s2_ptr=0x0590(ec0), s2_up, s2_dn, fan1/100, fan2/100]`
   - **升档条件**：`s1 > s1_up OR ec0 > s2_up`（实际触发温度为 `>= up + 1`）
   - **降档条件**：`s1 < s1_dn AND ec0 < s2_dn AND level > 0`（实际回落温度为 `<= dn - 1`）
   - **防抖机制**：每次换档后写入冷却计数器 `0x0472 = 5`，杜绝临界点高频抽风启停。
3. **两道热安全红线**：
   - **软告警协同（`0x5E0B`）**：原厂 `0x7FE4`（`0x15`）、`0x7FE5`（`0x13`）、`0x7FE6`（`0x11`）分别对应三模式下 `ec0` 触发 SCI `0x36` 通知系统的阈值（原厂为 `68 / 60 / 54 °C`）。`quiet55` 将 `0x7FE6` 同步调至 **`65 °C` (`0x41`)**，避免尚未起转先报热降频，且仍比性能模式保守 `3 °C`。`ec1` 告警（`0x7FE8..0x7FEB` = `95 °C` / SCI `0x37`）保持原厂未动。
   - **硬过温关机（`0x5FA5`）**：当传感器 `s1`（`0x0458`）达到 **`>= 118 °C`**（`> 0x75`）时，EC 无条件调用 `0x71FF` 触发硬件紧急关机并写日志 `0xF2`，**任何温控表调整都无法绕过该兜底保护**。

### 3. `Mode 0x11` 原厂曲线 vs `quiet55` 曲线完整对照表

| 档位 | 原厂 `0x11` 升/降 (`ec0`) | 原厂转速 (`Fan1/Fan2`) | **`quiet55` 升/降 (`ec0`)** | **`quiet55` 转速 (`Fan1/Fan2`)** | 设计要点 |
| :---: | :---: | :---: | :---: | :---: | :--- |
| `lv0` | `>= 43 °C` / `---` | `0 / 0 RPM` | **`>= 55 °C`** (`up=54`) / `---` | **`0 / 0 RPM`** | 轻办公/浏览/视频全程零噪停转 |
| `lv1` | `>= 46 °C` / `<= 36 °C` | `2800 / 2600` | **`>= 59 °C`** / **`<= 46 °C`** | **`1900 / 1700 RPM`** | `9 °C` 宽回滞防抽风；低噪微风远离 `1000 RPM` 失速线 |
| `lv2` | `>= 50 °C` / `<= 39 °C` | `3400 / 3200` | **`>= 63 °C`** / **`<= 52 °C`** | **`2600 / 2400 RPM`** | 中轻载平稳过渡，全档 `200 RPM` 差速防拍频共振 |
| `lv3` | `>= 55 °C` / `<= 43 °C` | `3800 / 3800` | **`>= 67 °C`** / **`<= 57 °C`** | **`3600 / 3400 RPM`** | 修复原厂 `3800/3800` 同频共振啸叫 |
| `lv4` | 最高档 / `<= 47 °C` | `4200 / 4000` | 最高档 / **`<= 61 °C`** | **`4800 / 4600 RPM`** | 比原厂提高 `600 RPM` 强力兜底散热 |

---

## 四、EC 日常保养铁律与六大红线

> [!CAUTION]
> 以下六条为工程机长期稳定运行的硬性底线，违反任一条均可能导致电源键失灵、固件被覆盖甚至需编程器救砖。

1. **BIOS 强制锁定 `Flip to Boot = Disabled`**：
   - `EC62` 与 `EC63` 均沿用社区 `v3` S5 唤醒 Hook 补丁，依赖关闭开盖即开机。每次进 BIOS 或重置 BIOS 默认值后，**必须第一顺位确认 `Flip to Boot = Disabled`**。
2. **严格拦截 Windows 自动固件覆盖**：
   - Windows Update 或 Lenovo Vantage 一旦后台静默推送官方 `AlaxEC` Capsule 更新，会覆盖魔改 `v3` EC 导致工程机电源键/FnLock 异常。
   - 建议在 Windows 11 保持暂停固件更新，设备管理器中切勿手动更新 `System Firmware / EC`，并定期检查 ESP 分区 `\EFI\UpdateCapsule\` 是否出现异常新文件。
3. **严禁在操作系统内直写 EC Flash**：
   - 切勿在 Ubuntu、macOS 或 Windows 内用第三方脚本直写 `IT8987` eFlash。**唯一认可的刷写方式是在 UEFI 环境下运行 `OpenABL 1.2 EC-R13`**。
4. **全程插原装 65W 电源刷机 + 日常 80–85% 硬件限充**：
   - 刷写 EC 与进 BIOS/OpenABL 调试时务必插牢原装 65W USB-C 电源适配器；
   - 日常长期插电办公建议在 macOS 下使用 `X1EControlBar v1.3.0` 限充 **`85%`**（Windows 下限充 `80%`），既养护电芯又降低充电 IC 发热对 `ec0` 的热串扰。
5. **不随意改写 `BootOrder`，尽量使用一次性 `BootNext` 或 `F12`**：
   - 进入 OpenABL 建议使用开机 `F12` 菜单或 Linux 下 `sudo efibootmgr --bootnext <OpenABL项>`，避免多系统引导顺序错乱。
6. **物理散热与积灰定期保养（每 6–12 个月）**：
   - 静音曲线提高起转门槛后日常吸灰更少，但若同室温、同负载下 `ec0` 基线比刚刷完时整体抬升 `>= 5 °C`，应及时清理底壳进风滤网与出风口鳍片积灰。

---

## 五、标准刷写、备份与紧急回滚 SOP

### 1. 刷前 5 项必检清单

- [ ] 已插牢原装 65W 电源适配器，电池电量健康；
- [ ] 待刷固件 `EC163-v3-port-quiet55-64KiB.bin` 大小为 `65,536 B`，且 **`sha256sum` 严格等于 `d7987e7ba14ce47407944566983ff6e30b81d0f196fd32e2551d896373681ae9`**；
- [ ] 已确认当前机器运行的 EC 已经是 `BBK V:00.21`（如 `EC62-v3` 或原版 `EC63-v3`）；
- [ ] 目标 FAT32 分区（机内 ESP 或 U 盘）剩余空间 `>= 5 MB`，且保留了旧版回滚底包；
- [ ] 若自行用脚本微调过曲线，必须已看到脚本输出 **`[ALL ASSERTIONS PASSED]`**。

### 2. 标准刷写流程（OpenABL 1.2 EC-R13）

**方式 A：通过机内 ESP 分区（Linux / Windows 均可准备）**
- 将 `EC163-v3-port-quiet55-64KiB.bin` 复制到 ESP 分区根目录（可简命名为 `ec63-quiet55.bin`）并再次 `sha256sum` 校验；
- 若在 Ubuntu 下已将 `openabl.efi` 注册为 UEFI 启动项（例如 `Boot0000`），执行：
  ```bash
  sudo efibootmgr --bootnext 0000 && sudo reboot
  ```
- 或开机连按 `F12` 直接选择 `OpenABL EC Flasher`。

**方式 B：通过 FAT32 U 盘启动（最通用，不依赖机内 ESP）**
- 准备 FAT32 格式 U 盘，把 `openabl.efi` 放到 U 盘 **`\EFI\BOOT\Bootaa64.efi`**；
- 把 `EC163-v3-port-quiet55-64KiB.bin`（及旧版回滚底包）复制到 U 盘根目录；
- 插电开机按 `F12` 选择从 U 盘启动。

**进入 OpenABL 屏幕后的关键操作步骤：**
1. 先选 **`Export EC firmware`**，将机内当前运行中的 `128 KiB` EC 完整导出备份；
2. 再选 **`Upgrade / downgrade EC firmware`**，选中 `EC163-v3-port-quiet55-64KiB.bin`（或 `ec63-quiet55.bin`）；
3. **关键人工核对**：确认屏幕显示 **`Target EC 63 / Boot 21`** 且 **`Target primary SHA256`** 前 16 位为 **`d7987e7ba14ce474`**；
4. 按确认开始刷写（过程约数秒，**全程严禁断电或强制长按电源键**），等待提示 `installed=1 main_verified=1 status=0x0` 后重启；
5. 重启按 `F2` 复核 BIOS **`Flip to Boot = Disabled`**。

### 3. 紧急回滚流程

- 开机按 `F12` 再次进入 OpenABL（机内 ESP 或 FAT32 急救 U 盘）；
- 选择 **`Upgrade / downgrade EC firmware`** → 选中刷前导出的备份文件、原版 `EC163-v3-port-payload-64KiB.bin` 或黄金回滚底包 `ec62-fix.bin` 刷回即可恢复。

---

## 六、曲线二次微调与重新构建指南

如希望把起转点微调为 `52 °C` 或把 `lv1` 停转点调为 `<= 48 °C`（更快自然停转），可直接编辑本包附带的 `01_EC固件_quiet55/build_ec163_quiet55_portable.py` 中的 `QUIET55_TABLE_0X11` 表格，并基于原版 `EC163-v3-port-payload-64KiB.bin` 重新生成**新命名**的 `.bin` 文件：

```bash
python3 build_ec163_quiet55_portable.py \
  --input /path/to/EC163-v3-port-payload-64KiB.bin \
  --output /path/to/EC163-v3-port-custom-64KiB.bin
```

**调参 5 条铁律**（脚本已内置自动断言拦截）：
1. **保持 `200 RPM` 差速**：`Fan1` 与 `Fan2` 始终差 `200 RPM`（如 `19/17`、`26/24`），防止双风扇拍频共振；
2. **起转转速不低于 `1500 RPM`**：低于 `1200 RPM` 易触发无刷风扇失速停转重试；
3. **回滞宽度 `>= 6 °C`**：每档满足 `s2_up - s2_dn >= 5`（即实际升/降档温差 `>= 7 °C`）；
4. **同步调整 `0x7FE6`**：保持 `0x7FE6` 介于 `lv2_up` 与 `lv3_up` 之间（高于起转点且 `<= 66 °C`）；
5. **只刷通过 `[ALL ASSERTIONS PASSED]` 的镜像**：确保 Bootblock、性能表与均衡表 0 字节变动。

---

## 七、日常巡检与验收命令速查

### macOS 实机验收（配合 `X1EControlBar v1.3.0`）

```bash
# 查看主板温度 ec0、风扇转速、EC 曲线模式 (17/19/21) 与 SoC 温度
sysctl debug.x1e_ec_temp debug.x1e_ec_fan debug.x1e_ec_mode debug.x1e_tsens

# 手动切换 EC 曲线（17=quiet55 安静 / 19=原厂均衡 / 21=原厂性能）
sysctl -w debug.x1e_ec_mode=17

# 每 2 秒实时滚动观察起转/停转拐点
while true; do date +%H:%M:%S; sysctl -n debug.x1e_ec_temp debug.x1e_ec_fan debug.x1e_ec_mode | paste -sd' ' -; sleep 2; done
```

**验收通过标准**：
- `debug.x1e_ec_mode = 17` 且冷态升温至 `ec0 <= 54 °C` 时保持 **`0 RPM`**；
- 负载推至 **`ec0 >= 55 °C`** 后立即起转并稳驻 **`~1900 / 1700 RPM`**；
- 撤载降温至 **`ec0 <= 46 °C`** 后自动停转归零（若想快速退回零噪，直接在 `X1EControlBar v1.3.0` 点击 **`❄️ 一键速冷`**，约 30–45 秒即可吹回 `<= 45 °C` 并自动切回静音停转）；
- 切至 `debug.x1e_ec_mode = 21` 时，原厂性能 9 档策略即时生效。

### Ubuntu 刷写日志查看

```bash
# 核对 OpenABL 刷写日志中的 Native primary checksum: ac 与 installed=1
ls -lt /boot/efi/EFI/OpenABL/EC/
tail -n 30 /boot/efi/EFI/OpenABL/EC/ec-update-*.log
```

---

## 八、常见故障排查速查表

| 现象 | 常见根因 | 处置步骤 |
| :--- | :--- | :--- |
| **电源键短按失灵 / FnLock 异常** | Windows Update 覆盖了原版 EC，或误刷非 `v3` 固件 | 插电进 OpenABL 刷回 `EC163-v3-port-quiet55-64KiB.bin` 或 `ec62-fix.bin` |
| **关机后异常自动开机 / 翻盖乱唤醒** | BIOS `Flip to Boot` 被重置为 Enabled | 开机按 `F2` 进 BIOS 将 **`Flip to Boot`** 设为 **`Disabled`** |
| **未插电按电源键无反应** | 工程机 EC 特性或低电锁死 | 插原装 65W 电源等 10 秒再按；仍无反应则拔电长按电源键 `15–20 秒` 放静电后再插电开机 |
| **系统切换后黑屏** | OLED eDP 链路偶发未就绪 | **合盖等待 3 秒再开盖**通常可立即恢复点亮 |
| **47–54 °C 风扇仍在转，没立刻停** | ① EC 当前在 `19/21` 模式；② 之前触发过 `>= 55 °C`，现处于 `47–54 °C` 回滞保持区 | 确认 `debug.x1e_ec_mode=17`；等待 `ec0 <= 46 °C` 自然停转，或在控制台点 **「❄️ 一键速冷」** 快速归零 |
| **OpenABL 预检拒绝刷写** | 传输损坏、校验和不对或非 `BBK 21` 底包 | **切勿强刷！** 核对 SHA-256 哈希与 `01_EC固件_quiet55/SHA256SUMS.txt` |

---

## 九、实机全拐点动态压测验收参考（2026-12-18）

实机通过 `OpenABL 1.2 EC-R13` 刷入 `EC163-v3-port-quiet55-64KiB.bin` 后，在 macOS 下闭环压测全部通过：

| 验收项 | 设计目标 | 实机采测结果 | 结论 |
| :--- | :--- | :--- | :---: |
| **冷态静默上限 (`lv0`)** | `ec0 <= 54 °C` 保持 `0 RPM` | 开机 `44→45 °C` 及升温 `46→54 °C` 全程 **`0 RPM`** | ✅ 通过 |
| **起转临界点 (`lv0 → lv1`)** | `ec0 >= 55 °C` 起转 `1900/1700 RPM` | **`ec0 = 55 °C`** 当秒起转（瞬启 `2141` → 稳驻 **`1909–1921 RPM`**） | ✅ 通过 |
| **`lv1` 稳锁区间** | `55–58 °C` 不提前跳档 | 压测推至 **`58 °C`** 全程稳锁 **`1884–1933 RPM`** | ✅ 通过 |
| **逐级退档与停转** | `lv2 2600 → lv1 1900 → 0 RPM` | `mode=17` 在 `ec0=45 °C` 下走完 **`2632 → 1925 → 0 RPM`**（14s 停转） | ✅ 通过 |
| **原厂性能表兜底 (`mode=21`)** | 原厂 `0x15` 9 档表 0 改动 | 切 `21` 后 3s 跃升 **`3385 → 3796 / 4227 RPM`**，48s 速冷回 `45 °C` | ✅ 通过 |
| **关联硬件与零回归** | I2C/HID/睡眠/显示/音频/限充正常 | 键鼠触控板、合盖/唤醒、电池限充、90 Hz 显示、Wi-Fi/音频全部零回归 | ✅ 通过 |
