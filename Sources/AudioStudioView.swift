import SwiftUI

/// 仿 SoundSource 原生音效工坊面板（嵌入 X1EControlBar 400pt Popover 与独立悬浮窗）
struct AudioStudioView: View {
    @ObservedObject var store: TelemetryStore
    @State private var selectedCategory: AudioPresetCategory = .all
    @State private var showGeq: Bool = true
    @State private var showSavePrompt: Bool = false
    @State private var newPresetName: String = ""

    private var cfg: AudioStudioConfig { store.audio.config }
    private var hw: AudioHardwareStatus { store.audio.hardware }
    private var micDev: MicInputDeviceState { store.audio.micDevice }
    private var micSt: MicRuntimeStatus { store.audio.micStatus }

    private var filteredPresets: [AudioDspPreset] {
        switch selectedCategory {
        case .all:
            return AudioDspPreset.allCases.filter { $0 != .bypass }
        case .cinemaRef:
            return AudioDspPreset.allCases.filter { $0.category == .cinemaRef && $0 != .bypass }
        case .musicStyle:
            return AudioDspPreset.allCases.filter { $0.category == .musicStyle }
        case .custom:
            return []
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // 音效工坊内二级子页切换：🔊 四扬声器 | 🎙 AI 降噪麦
            Picker("音频子页", selection: $store.selectedAudioSubTab) {
                ForEach(AudioStudioSubTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if store.selectedAudioSubTab == .speaker {
                masterHeaderCard
                if cfg.soloChannel >= 0 {
                    soloWarningBanner
                }
                presetSelectorCard
                coreSlidersCard
                geqCard
                hardwareStatusCard
            } else {
                micMasterCard
                micTuningCard
                micStatusFooterCard
            }
        }
    }

    // MARK: - 顶部总控开关（仿 SoundSource Master Toggle）

    private var masterHeaderCard: some View {
        let enabled = !cfg.bypass
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: enabled ? "hifispeaker.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(
                        LinearGradient(
                            colors: enabled
                                ? [Color(red: 0.32, green: 0.48, blue: 0.98), Color(red: 0.54, green: 0.34, blue: 0.96)]
                                : [Color.gray.opacity(0.6), Color.gray.opacity(0.4)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text("音效工坊")
                            .font(.system(size: 12.5, weight: .bold))
                        Text("0.15s 免密热切")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                    }
                    Text(enabled ? "当前：\(cfg.activePreset.title) · \(cfg.activePreset.subtitle)" : "已切换为原始直通（1秒盲听对照）")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { !cfg.bypass },
                    set: { store.actionDelegate?.handleToggleAudioBypass(enabled: $0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .help("开启/关闭全部音效处理（直通盲听对比）")
            }
        }
        .padding(11)
        .background(cardFill)
        .overlay(cardBorder)
    }

    // MARK: - 单通道定位防呆恢复条

    private var soloWarningBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 12))
            Text("当前仅物理通道 \(cfg.soloChannel) 发声（单通道定位模式）")
                .font(.system(size: 10.5, weight: .medium))
            Spacer()
            Button("恢复 4 声道") {
                store.actionDelegate?.handleResetAudioSolo()
            }
            .font(.system(size: 10.5, weight: .semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.14)))
    }

    // MARK: - 13 套专业预设网格 + 自定义预设

    private var presetSelectorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("场景音效预设", systemImage: "dial.medium.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    newPresetName = ""
                    showSavePrompt.toggle()
                } label: {
                    Label("保存预设", systemImage: "plus.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            Picker("分类", selection: $selectedCategory) {
                ForEach(AudioPresetCategory.allCases) { cat in
                    Text(cat.rawValue).tag(cat)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if showSavePrompt {
                HStack(spacing: 6) {
                    TextField("输入自定义预设名称（如 夜间看剧）", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                    Button("保存") {
                        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        store.actionDelegate?.handleSaveCustomAudioPreset(name: trimmed)
                        showSavePrompt = false
                        selectedCategory = .custom
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if selectedCategory == .custom {
                if store.audio.customPresets.isEmpty {
                    Text("还没有自定义预设。调整下方滑块或 10 段 EQ 后，点击右上角「保存预设」即可随时调用。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 5) {
                        ForEach(store.audio.customPresets) { item in
                            HStack(spacing: 8) {
                                Button {
                                    store.actionDelegate?.handleApplyCustomAudioPreset(item)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.yellow)
                                        Text(item.name)
                                            .font(.system(size: 11, weight: .semibold))
                                        Spacer()
                                        Text(String(format: "低%+.1f / 高%+.1f", item.config.wooferGainDb, item.config.tweeterGainDb))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.actionDelegate?.handleDeleteCustomAudioPreset(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                        }
                    }
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 5),
                        GridItem(.flexible(), spacing: 5),
                        GridItem(.flexible(), spacing: 5)
                    ],
                    spacing: 5
                ) {
                    ForEach(filteredPresets) { preset in
                        let isActive = (!cfg.bypass && cfg.activePreset == preset)
                        Button {
                            store.actionDelegate?.handleSelectAudioPreset(preset)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: preset.symbolName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(isActive ? Color.white : Color.accentColor)
                                    .frame(width: 14)
                                Text(preset.title)
                                    .font(.system(size: 10.5, weight: isActive ? .bold : .medium))
                                    .foregroundStyle(isActive ? Color.white : Color.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isActive
                                        ? AnyShapeStyle(LinearGradient(
                                            colors: [Color(red: 0.25, green: 0.49, blue: 0.98), Color(red: 0.46, green: 0.35, blue: 0.96)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                          ))
                                        : AnyShapeStyle(Color.primary.opacity(0.055)))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isActive ? Color.white.opacity(0.22) : Color.primary.opacity(0.06), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(preset.subtitle)
                    }
                }
            }
        }
        .padding(11)
        .background(cardFill)
        .overlay(cardBorder)
    }

    // MARK: - 仿 SoundSource 核心四维快捷滑块

    private var coreSlidersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("快捷音色精调", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("还原预设") {
                    store.actionDelegate?.handleSelectAudioPreset(cfg.activePreset)
                }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            sliderRow(
                title: "魔力增响",
                icon: "bolt.fill",
                valueText: String(format: "%.0f%%", cfg.magicBoostPercent),
                value: Binding(
                    get: { cfg.magicBoostPercent },
                    set: { newVal in
                        var next = cfg
                        next.bypass = false
                        next.setMagicBoostPercent(newVal)
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ),
                range: 0...100,
                step: 2
            )

            sliderRow(
                title: "低音厚度",
                icon: "speaker.wave.3.fill",
                valueText: String(format: "%+.1f dB", cfg.wooferGainDb),
                value: Binding(
                    get: { cfg.wooferGainDb },
                    set: { newVal in
                        var next = cfg
                        next.bypass = false
                        next.wooferGainDb = newVal
                        next.bassHarmMix = min(0.45, max(0.0, 0.14 + (newVal + 2.0) * 0.04))
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ),
                range: -4.0...6.0,
                step: 0.2
            )

            sliderRow(
                title: "高音柔化",
                icon: "sparkles",
                valueText: String(format: "%+.1f dB", cfg.tweeterGainDb),
                value: Binding(
                    get: { cfg.tweeterGainDb },
                    set: { newVal in
                        var next = cfg
                        next.bypass = false
                        next.tweeterGainDb = newVal
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ),
                range: -8.0...2.0,
                step: 0.2
            )

            sliderRow(
                title: "空间声场",
                icon: "dot.radiowaves.left.and.right",
                valueText: String(format: "%.2f×", cfg.stereoWidth),
                value: Binding(
                    get: { cfg.stereoWidth },
                    set: { newVal in
                        var next = cfg
                        next.bypass = false
                        next.stereoWidth = newVal
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ),
                range: 0.8...1.55,
                step: 0.02
            )

            HStack(spacing: 12) {
                Toggle("动态等响度", isOn: Binding(
                    get: { cfg.loudnessEnable },
                    set: { on in
                        var next = cfg
                        next.loudnessEnable = on
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 10.5))

                Toggle("虚拟低音谐波", isOn: Binding(
                    get: { cfg.bassHarmMix > 0.02 },
                    set: { on in
                        var next = cfg
                        next.bassHarmMix = on ? max(0.32, cfg.activePreset.defaultConfig.bassHarmMix) : 0.0
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 10.5))

                Spacer()
                Text(String(format: "分频 %.0fHz", cfg.crossoverHz))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
        .padding(11)
        .background(cardFill)
        .overlay(cardBorder)
        .opacity(cfg.bypass ? 0.45 : 1.0)
        .disabled(cfg.bypass)
    }

    private func sliderRow(
        title: String,
        icon: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 13)
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: 48, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .controlSize(.mini)
            Text(valueText)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }

    // MARK: - 仿 SoundSource 10 段图形均衡器（10-Band GEQ）

    private var geqCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showGeq.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showGeq ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Label("10 段图形均衡器 (EQ)", systemImage: "chart.bar.xaxis")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button("归零 (Flat)") {
                    var next = cfg
                    next.bypass = false
                    next.geqDb = Array(repeating: 0.0, count: 10)
                    store.actionDelegate?.handleUpdateAudioConfig(next)
                }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            if showGeq {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(0..<10, id: \.self) { idx in
                        let val = idx < cfg.geqDb.count ? cfg.geqDb[idx] : 0.0
                        GeqBandBar(
                            label: AudioGeqBands.labels[idx],
                            value: val,
                            onChange: { newDb in
                                var next = cfg
                                next.bypass = false
                                if next.geqDb.count < 10 { next.geqDb = Array(repeating: 0.0, count: 10) }
                                next.geqDb[idx] = newDb
                                store.actionDelegate?.handleUpdateAudioConfig(next)
                            }
                        )
                    }
                }
                .frame(height: 108)
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(cardFill)
        .overlay(cardBorder)
        .opacity(cfg.bypass ? 0.45 : 1.0)
        .disabled(cfg.bypass)
    }

    // MARK: - 底部四颗 WSA8845 与 RNNoise 降噪麦健康状态条

    private var hardwareStatusCard: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(hw.out4ch ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(hw.out4ch ? "4声道硬件分频" : "2声道兼容")
                .font(.system(size: 10, weight: .semibold))
            Text("·")
                .foregroundStyle(.secondary)
            Text("WSA8845 \(hw.activeAmps)/4")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("·")
                .foregroundStyle(.secondary)
            Text(hw.paSummaryText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Text("映射 \(cfg.channelMap.map(String.init).joined())")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(cardFill)
        .overlay(cardBorder)
    }

    // MARK: - AI 降噪麦克风控制面板（v1.7.0 · 3 卡极简克制设计）

    private var micMasterCard: some View {
        let muted = cfg.micMute
        let nsSelected = micDev.isNoiseReducedSelected
        let rawSelected = micDev.isRawSelected

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(
                        LinearGradient(
                            colors: muted
                                ? [Color.red.opacity(0.90), Color.orange.opacity(0.80)]
                                : [Color(red: 0.12, green: 0.68, blue: 0.62), Color(red: 0.16, green: 0.50, blue: 0.94)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text("AI 降噪麦克风")
                            .font(.system(size: 12.5, weight: .bold))
                        Text(muted ? "全局已闭麦" : "RNNoise 48kHz")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(muted ? .red : .green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill((muted ? Color.red : Color.green).opacity(0.15)))
                    }
                    Text("默认输入：\(micDev.defaultDeviceName)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    store.actionDelegate?.handleToggleMicMute()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(muted ? "已闭麦" : "一键闭麦")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(muted ? .white : Color.red.opacity(0.92))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(muted ? Color.red : Color.red.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.red.opacity(muted ? 0.0 : 0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("HAL 底层全局硬静音（同时切断 AI 降噪麦与原始双麦输出）")
            }

            // 一键切换系统默认输入设备：AI 降噪麦 <-> 原始双麦
            HStack(spacing: 8) {
                micDeviceOptionButton(
                    title: "AI 降噪麦",
                    subtitle: "RNNoise 会议推荐",
                    symbol: "waveform.and.mic",
                    selected: nsSelected,
                    enabled: micDev.hasNoiseReducedDevice
                ) {
                    store.actionDelegate?.handleSelectDefaultMic(useNoiseReduced: true)
                }

                micDeviceOptionButton(
                    title: "原始双麦",
                    subtitle: "无处理原声采集",
                    symbol: "mic",
                    selected: rawSelected,
                    enabled: micDev.hasRawDevice
                ) {
                    store.actionDelegate?.handleSelectDefaultMic(useNoiseReduced: false)
                }
            }
        }
        .padding(11)
        .background(cardFill)
        .overlay(cardBorder)
    }

    private func micDeviceOptionButton(
        title: String,
        subtitle: String,
        symbol: String,
        selected: Bool,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? .white : (enabled ? Color.accentColor : Color.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? .white : .primary)
                    Text(enabled ? subtitle : "未检测到设备")
                        .font(.system(size: 9))
                        .foregroundStyle(selected ? Color.white.opacity(0.82) : .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        selected
                            ? AnyShapeStyle(LinearGradient(
                                colors: [Color(red: 0.14, green: 0.62, blue: 0.72), Color(red: 0.20, green: 0.46, blue: 0.94)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                            : AnyShapeStyle(Color.primary.opacity(0.055))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.clear : Color.primary.opacity(0.09), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.55)
    }

    private var micTuningCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("降噪与拾音精调", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 5) {
                    Text("RNNoise 降噪")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: Binding(
                        get: { cfg.micNsEnable },
                        set: { val in
                            var next = cfg
                            next.micNsEnable = val
                            store.actionDelegate?.handleUpdateAudioConfig(next)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                }
            }

            // 三档场景快选：轻度自然 60% / 均衡会议 85% / 强力净噪 100%
            HStack(spacing: 6) {
                ForEach(MicNoisePreset.allCases) { preset in
                    let isSel = cfg.micNsEnable && abs(cfg.micNsStrength - preset.strength) < 0.03 && (cfg.micVadGate == preset.vadGate)
                    Button {
                        store.actionDelegate?.handleSelectMicPreset(preset)
                    } label: {
                        VStack(spacing: 1.5) {
                            Text(preset.title)
                                .font(.system(size: 10.5, weight: isSel ? .bold : .medium))
                            Text(preset.subtitle)
                                .font(.system(size: 9, design: .monospaced))
                                .opacity(0.8)
                        }
                        .foregroundStyle(isSel ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSel ? Color.accentColor : Color.primary.opacity(0.055))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSel ? Color.clear : Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // 两条核心精调滑块：降噪强度（干湿比）+ 前置拾音增益（带防爆音软限幅）
            sliderRow(
                title: "降噪强度",
                icon: "wand.and.stars",
                valueText: cfg.micNsEnable ? String(format: "%.0f%%", cfg.micNsStrength * 100.0) : "直通",
                value: Binding(
                    get: { cfg.micNsStrength * 100.0 },
                    set: { v in
                        var next = cfg
                        next.micNsEnable = (v > 1.0)
                        next.micNsStrength = min(1.0, max(0.0, v / 100.0))
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ),
                range: 0...100,
                step: 5
            )
            .opacity(cfg.micNsEnable ? 1.0 : 0.65)

            sliderRow(
                title: "拾音增益",
                icon: "waveform.badge.plus",
                valueText: String(format: "%+.1f dB", cfg.micGainDb),
                value: Binding(
                    get: { cfg.micGainDb },
                    set: { v in
                        var next = cfg
                        next.micGainDb = min(18.0, max(-6.0, v))
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ),
                range: -6...18,
                step: 0.5
            )

            // 柔和 VAD 背景静音门 + 双麦阵列拾音模式
            HStack(spacing: 10) {
                Toggle("柔和静音门 (VAD)", isOn: Binding(
                    get: { cfg.micVadGate },
                    set: { v in
                        var next = cfg
                        next.micVadGate = v
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: 10.5))
                .help("停顿 120 ms 后平滑衰减残余底噪至 -18 dB，开口瞬间放行不切字头")

                Spacer()

                Text("内置防爆音软限幅")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("双麦阵列拾音模式")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("双麦模式", selection: Binding(
                    get: { cfg.micMixMode },
                    set: { mode in
                        var next = cfg
                        next.micMixMode = mode
                        store.actionDelegate?.handleUpdateAudioConfig(next)
                    }
                )) {
                    ForEach(MicMixMode.allCases) { m in
                        Text(m.shortLabel).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
            }
        }
        .padding(11)
        .background(cardFill)
        .overlay(cardBorder)
    }

    private var micStatusFooterCard: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(cfg.micMute ? Color.red : (micSt.active ? Color.green : Color.secondary.opacity(0.6)))
                .frame(width: 7, height: 7)
            if cfg.micMute {
                Text("全局麦克风已硬静音 · 零信号输出")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.red)
            } else if micSt.active {
                Text(String(format: "降噪运行中 · 抑制 %.1f dB · 人声 %.0f%%", micSt.nrDb, micSt.vad * 100.0))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
            } else {
                Text("RNNoise 待机 · 0% CPU · 70ms 延迟")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(cfg.micMixMode.shortLabel)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(cardFill)
        .overlay(cardBorder)
    }

    private var cardFill: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.04))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }
}

/// 仿 SoundSource 单根垂直 EQ 拖拽条（零依赖原生 SwiftUI 手势，支持直接点击与上下拖动）
private struct GeqBandBar: View {
    let label: String
    let value: Double // -12 .. +12 dB
    let onChange: (Double) -> Void

    private let trackHeight: CGFloat = 72

    var body: some View {
        VStack(spacing: 3) {
            Text(String(format: "%+.0f", value))
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(abs(value) >= 0.5 ? Color.accentColor : Color.secondary)
                .frame(height: 11)

            GeometryReader { geo in
                let h = geo.size.height
                let midY = h * 0.5
                let norm = CGFloat((value + 12.0) / 24.0)
                let thumbY = h * (1.0 - norm)
                let barTop = min(midY, thumbY)
                let barHeight = max(2, abs(thumbY - midY))

                ZStack {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 5)
                    Rectangle()
                        .fill(Color.primary.opacity(0.22))
                        .frame(width: 12, height: 1)
                        .position(x: geo.size.width * 0.5, y: midY)
                    Capsule()
                        .fill(value >= 0
                              ? Color(red: 0.28, green: 0.54, blue: 0.98)
                              : Color(red: 0.92, green: 0.48, blue: 0.24))
                        .frame(width: 5, height: barHeight)
                        .position(x: geo.size.width * 0.5, y: barTop + barHeight * 0.5)
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                        .frame(width: 10, height: 10)
                        .position(x: geo.size.width * 0.5, y: min(h - 5, max(5, thumbY)))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let ratio = 1.0 - Double(min(max(0, drag.location.y), h) / h)
                            let rawDb = (ratio * 24.0) - 12.0
                            let snapped = (rawDb * 2.0).rounded() / 2.0
                            onChange(min(12.0, max(-12.0, snapped)))
                        }
                )
            }
            .frame(height: trackHeight)

            Text(label)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(height: 11)
        }
        .frame(maxWidth: .infinity)
    }
}
