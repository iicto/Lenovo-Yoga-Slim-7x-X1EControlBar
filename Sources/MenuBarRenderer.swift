import AppKit
import Foundation

// MARK: - 模块化菜单栏渲染输入与帧去重指纹

/// 菜单栏单帧渲染数据快照（纯值类型，便于单元测试验证）
struct MenuBarRenderInput {
    let flags: MenuBarItemFlags
    let isDarkBar: Bool
    let isRecordingCapture: Bool
    let battery: BatteryTelemetry
    let thermal: ThermalTelemetry
    let cpuPower: CpuPowerSnapshot
    let systemOverview: SystemOverviewSnapshot
    let network: NetworkTelemetry
    let ecBoostOverlay: EcBoostOverlayKind
}

/// 菜单栏渲染指纹：完全相等时跳过 NSImage 重绘，静止桌面零 GPU Slumber 唤醒
struct MenuBarRenderFingerprint: Equatable {
    let symbolName: String
    let useAccentBoltTint: Bool
    let titleText: String
    let showNetwork: Bool
    let networkDualStacked: Bool
    let isDarkBar: Bool
    let txText: String
    let rxText: String
    let txActive: Bool
    let rxActive: Bool
}

// MARK: - 模块化菜单栏渲染器（自由拼装 + 样式 A 粉紫/蔚蓝双行网速 + 宽度防抖）

final class MenuBarRenderer {
    private var lastFingerprint: MenuBarRenderFingerprint?
    /// 宽度防抖缓存：避免文本位数 1~2 字符波动引起状态栏左侧图标持续左右跳动
    private var stabilizedTitleWidth: CGFloat = 0
    private var stabilizedNetWidth: CGFloat = 0
    private var lastLayoutSignature: String = ""

    /// 重置帧缓存与防抖宽度（切换显示项配置或深浅色外观时调用）
    func invalidate() {
        lastFingerprint = nil
        stabilizedTitleWidth = 0
        stabilizedNetWidth = 0
        lastLayoutSignature = ""
    }

    /// 计算当前帧指纹与规范化展示文本（纯逻辑，暴露给单元测试直接校验）
    static func buildFingerprint(from input: MenuBarRenderInput) -> MenuBarRenderFingerprint {
        let f = input.flags
        let b = input.battery
        let t = input.thermal

        let symbolName: String
        let useAccentBoltTint: Bool
        if f.showBattery {
            if b.isLimited && b.shipLimitHeld {
                symbolName = "powerplug.fill"
                useAccentBoltTint = false
            } else if b.isCharging && b.isFastCharging {
                symbolName = "bolt.fill"
                useAccentBoltTint = true
            } else if b.isCharging {
                symbolName = "battery.100percent.bolt"
                useAccentBoltTint = false
            } else if b.percent <= 20 && b.powerSourceKnown {
                symbolName = "battery.25percent"
                useAccentBoltTint = false
            } else {
                symbolName = "battery.75percent"
                useAccentBoltTint = false
            }
        } else {
            symbolName = "cpu.fill"
            useAccentBoltTint = false
        }

        var parts: [String] = []

        if f.showBattery {
            let limitBadge = b.isLimited ? "(\(b.limitStopSoc)%)" : ""
            parts.append("\(b.percent)%\(limitBadge)")
        }

        if f.showCpuPercent {
            let pct = Int(input.systemOverview.cpu.totalPercent.rounded())
            parts.append(input.systemOverview.cpu.valid ? "\(pct)%" : "--%")
        }

        if f.showMemoryPercent {
            let pct = Int(input.systemOverview.memory.usedPercent.rounded())
            parts.append(input.systemOverview.memory.valid ? "M\(pct)%" : "M--%")
        }

        switch f.powerMode {
        case .none:
            break
        case .cpuOnly:
            parts.append(String(format: "%.1fW", input.cpuPower.totalWatts))
        case .sysAndCpu:
            if let sysW = input.cpuPower.displayPld?.systemW ?? input.cpuPower.batterySystemWatts {
                parts.append(String(format: "%.1f/%.1fW", sysW, input.cpuPower.totalWatts))
            } else {
                parts.append(String(format: "%.1fW", input.cpuPower.totalWatts))
            }
        case .current:
            let ma = b.instantAmperageMa
            let signed = ma > 0 ? "+\(ma)mA" : "\(ma)mA"
            parts.append(signed)
        }

        if f.showTemp {
            let tempText = t.tsensValid ? String(format: "%.0f°C", t.maxTempC) : "--°C"
            parts.append(tempText)
        }

        if f.showFan {
            let fanPrefix: String
            switch input.ecBoostOverlay {
            case .manualQuickCool: fanPrefix = "❄️"
            case .autoThermalAssist: fanPrefix = "⚡"
            case .none: fanPrefix = ""
            }
            let fanText = t.ecFanRpm >= 0 ? "\(fanPrefix)\(t.ecFanRpm)" : "--"
            parts.append(fanText)
        }

        let recPrefix = input.isRecordingCapture ? "● " : ""
        let joined = parts.joined(separator: " · ")
        let titleText = joined.isEmpty ? (recPrefix.isEmpty ? "" : " \(recPrefix)") : " \(recPrefix)\(joined)"

        let showNet = f.showNetwork
        let txText = showNet ? input.network.compactTxText : ""
        let rxText = showNet ? input.network.compactRxText : ""
        let txActive = showNet && input.network.txBytesPerSec >= NetworkSpeedFormatter.menuBarIdleThresholdBps
        let rxActive = showNet && input.network.rxBytesPerSec >= NetworkSpeedFormatter.menuBarIdleThresholdBps

        return MenuBarRenderFingerprint(
            symbolName: symbolName,
            useAccentBoltTint: useAccentBoltTint,
            titleText: titleText,
            showNetwork: showNet,
            networkDualStacked: showNet ? f.networkDualStacked : false,
            isDarkBar: input.isDarkBar,
            txText: txText,
            rxText: rxText,
            txActive: txActive,
            rxActive: rxActive
        )
    }

    /// 宽度防抖计算（纯函数，暴露给单元测试）：短幅收缩保持稳定宽，增宽即时跟随，变化 >18pt（如切配置）立即重算
    static func stabilizeWidth(measured: CGFloat, previous: CGFloat, minFloor: CGFloat) -> CGFloat {
        let target = max(minFloor, ceil(measured))
        if previous <= 0 {
            return target
        }
        if target >= previous {
            return target
        }
        // 小幅回落（<= 14pt）沿用历史宽度防止顶栏图标左右抖动；大幅缩减则立即收缩释放空间
        if (previous - target) <= 14.0 {
            return previous
        }
        return target
    }

    /// 若内容未变化返回 nil（跳过重绘）；有变化则返回全新渲染结果
    func renderIfNeeded(input: MenuBarRenderInput) -> (fingerprint: MenuBarRenderFingerprint, image: NSImage)? {
        let fp = Self.buildFingerprint(from: input)
        if fp == lastFingerprint {
            return nil
        }
        lastFingerprint = fp

        let layoutSig = "\(input.flags.showBattery)-\(input.flags.powerMode.rawValue)-\(input.flags.showCpuPercent)-\(input.flags.showMemoryPercent)-\(input.flags.showTemp)-\(input.flags.showFan)-\(input.flags.showNetwork)-\(input.flags.networkDualStacked)"
        if layoutSig != lastLayoutSignature {
            lastLayoutSignature = layoutSig
            stabilizedTitleWidth = 0
            stabilizedNetWidth = 0
        }

        let image = renderCompositeImage(fp: fp)
        return (fp, image)
    }

    /// 渲染完整菜单栏位图（自适应深/浅色壁纸高对比度色板 + 样式 A 粉紫/蔚蓝双行网速）
    private func renderCompositeImage(fp: MenuBarRenderFingerprint) -> NSImage {
        let barHeight: CGFloat = 22.0
        let primaryColor = fp.isDarkBar
            ? NSColor.white
            : NSColor.black.withAlphaComponent(0.90)
        let separatorColor = fp.isDarkBar
            ? NSColor.white.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(0.22)
        let iconColor = fp.useAccentBoltTint
            ? (fp.isDarkBar
                ? NSColor(srgbRed: 1.0, green: 0.80, blue: 0.20, alpha: 1.0)
                : NSColor(srgbRed: 0.82, green: 0.50, blue: 0.00, alpha: 1.0))
            : primaryColor

        // 样式 A 经典色板：深色顶栏直出 #EB88FF（粉紫上行）/ #3EAAFF（蔚蓝下行）；
        // 浅色顶栏加深同色相（#A61EC7 / #0066CC）确保白底清晰锐利
        let baseTxColor = fp.isDarkBar
            ? NSColor(srgbRed: 0.922, green: 0.533, blue: 1.000, alpha: 1.0)
            : NSColor(srgbRed: 0.651, green: 0.118, blue: 0.780, alpha: 1.0)
        let baseRxColor = fp.isDarkBar
            ? NSColor(srgbRed: 0.243, green: 0.667, blue: 1.000, alpha: 1.0)
            : NSColor(srgbRed: 0.000, green: 0.400, blue: 0.800, alpha: 1.0)
        let txColor = fp.txActive ? baseTxColor : baseTxColor.withAlphaComponent(fp.isDarkBar ? 0.86 : 0.80)
        let rxColor = fp.rxActive ? baseRxColor : baseRxColor.withAlphaComponent(fp.isDarkBar ? 0.86 : 0.80)

        let symCfg = NSImage.SymbolConfiguration(pointSize: fp.useAccentBoltTint ? 12.0 : 13.0, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [iconColor]))
        let symImg = NSImage(systemSymbolName: fp.symbolName, accessibilityDescription: "X1E 控制台状态")?
            .withSymbolConfiguration(symCfg)
        let iconSize = symImg?.size ?? NSSize(width: 15.0, height: 11.0)

        let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let titleAttr = NSAttributedString(
            string: fp.titleText,
            attributes: [.font: titleFont, .foregroundColor: primaryColor]
        )
        let rawTitleWidth = fp.titleText.isEmpty ? 0.0 : ceil(titleAttr.size().width)
        if rawTitleWidth > 0 {
            stabilizedTitleWidth = Self.stabilizeWidth(measured: rawTitleWidth, previous: stabilizedTitleWidth, minFloor: rawTitleWidth)
        } else {
            stabilizedTitleWidth = 0
        }

        let iconX: CGFloat = 0.0
        let titleX = iconX + iconSize.width
        var cursorX = titleX + stabilizedTitleWidth

        // 网速区块测算
        var sepX: CGFloat = 0
        var netX: CGFloat = 0
        var netBlockWidth: CGFloat = 0

        let netFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let arrowFont = NSFont.systemFont(ofSize: 8.5, weight: .bold)
        let singleNetFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .semibold)

        let upArrow = NSAttributedString(string: "↑", attributes: [.font: arrowFont, .foregroundColor: txColor])
        let downArrow = NSAttributedString(string: "↓", attributes: [.font: arrowFont, .foregroundColor: rxColor])
        let txValAttr = NSAttributedString(string: fp.txText, attributes: [.font: netFont, .foregroundColor: txColor])
        let rxValAttr = NSAttributedString(string: fp.rxText, attributes: [.font: netFont, .foregroundColor: rxColor])

        let singleIsTx = fp.txActive && !fp.rxActive
        let singleText = singleIsTx ? "↑\(fp.txText)" : "↓\(fp.rxText)"
        let singleAttr = NSAttributedString(
            string: singleText,
            attributes: [.font: singleNetFont, .foregroundColor: singleIsTx ? txColor : rxColor]
        )

        if fp.showNetwork {
            let sepGapBefore: CGFloat = fp.titleText.isEmpty ? 4.0 : 5.5
            let sepLineWidth: CGFloat = 1.0
            let sepGapAfter: CGFloat = 5.0
            sepX = cursorX + sepGapBefore
            netX = sepX + sepLineWidth + sepGapAfter

            let measuredNetWidth: CGFloat
            if fp.networkDualStacked {
                let arrowCol: CGFloat = 6.5
                let arrowGap: CGFloat = 1.5
                let valCol = max(32.0, ceil(max(txValAttr.size().width, rxValAttr.size().width)))
                measuredNetWidth = arrowCol + arrowGap + valCol
            } else {
                measuredNetWidth = max(44.0, ceil(singleAttr.size().width))
            }
            stabilizedNetWidth = Self.stabilizeWidth(measured: measuredNetWidth, previous: stabilizedNetWidth, minFloor: fp.networkDualStacked ? 40.0 : 44.0)
            netBlockWidth = stabilizedNetWidth
            cursorX = netX + netBlockWidth + 1.0
        } else {
            cursorX += 1.0
        }

        let totalWidth = max(20.0, ceil(cursorX))
        let composite = NSImage(size: NSSize(width: totalWidth, height: barHeight), flipped: false) { _ in
            if let sym = symImg {
                let iconY = ((barHeight - iconSize.height) * 0.5).rounded(.toNearestOrAwayFromZero)
                sym.draw(in: NSRect(x: iconX, y: iconY, width: iconSize.width, height: iconSize.height))
            }

            if !fp.titleText.isEmpty {
                let titleY = (barHeight - titleAttr.size().height) * 0.5 + 0.5
                titleAttr.draw(at: NSPoint(x: titleX, y: titleY))
            }

            if fp.showNetwork {
                separatorColor.setFill()
                NSBezierPath.fill(NSRect(x: sepX, y: 5.5, width: 1.0, height: 11.0))

                if fp.networkDualStacked {
                    let txSize = txValAttr.size()
                    let rxSize = rxValAttr.size()
                    let topY = barHeight - txSize.height + 0.5
                    let bottomY: CGFloat = 0.5

                    upArrow.draw(at: NSPoint(x: netX, y: topY + 0.5))
                    downArrow.draw(at: NSPoint(x: netX, y: bottomY + 0.5))

                    let valRightEdge = netX + netBlockWidth
                    txValAttr.draw(at: NSPoint(x: valRightEdge - txSize.width, y: topY))
                    rxValAttr.draw(at: NSPoint(x: valRightEdge - rxSize.width, y: bottomY))
                } else {
                    let sSize = singleAttr.size()
                    let sy = (barHeight - sSize.height) * 0.5 + 0.5
                    singleAttr.draw(at: NSPoint(x: netX + netBlockWidth - sSize.width, y: sy))
                }
            }
            return true
        }
        composite.isTemplate = false
        return composite
    }
}
