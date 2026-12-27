import AppKit
import Foundation

// MARK: - 无痕 GitHub Releases 自动更新检查与开源致谢弹窗
// 设计致谢 yzddmr6/ErhaiStatus (BSD-2-Clause-Patent)：ephemeral URLSession、零 Cookie、零磁盘缓存

enum UpdateCheckStatus: Equatable {
    case idle
    case checking
    case upToDate(latestVersion: String)
    case updateAvailable(latestVersion: String, releaseURL: String, notes: String)
    case failed(message: String)
}

struct GitHubReleaseItem: Equatable {
    let tagName: String
    let displayVersion: String
    let title: String
    let body: String
    let htmlURL: String
}

final class UpdateChecker {
    static let repoSlug = "iicto/Lenovo-Yoga-Slim-7x-X1EControlBar"
    static let releasesPageURL = "https://github.com/iicto/Lenovo-Yoga-Slim-7x-X1EControlBar/releases"
    static let erhaiRepoURL = "https://github.com/yzddmr6/ErhaiStatus"
    static let snapdragonRepoURL = "https://github.com/iicto/Snapdragon-Hackintosh"
    static let autoCheckIntervalSec: TimeInterval = 86_400.0

    private static let lastCheckKey = "x1e.v2.update.lastCheckTimestamp"

    private let defaults: UserDefaults
    private let session: URLSession
    private var activeTask: URLSessionDataTask?
    private var aboutWindowController: AboutAndUpdatesWindowController?

    private(set) var status: UpdateCheckStatus = .idle
    private(set) var recentReleases: [GitHubReleaseItem] = []
    var onStatusChanged: ((UpdateCheckStatus) -> Void)?

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.0.0"
    }

    var currentBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "20"
    }

    var currentGitCommit: String {
        (Bundle.main.object(forInfoDictionaryKey: "X1EGitCommit") as? String) ?? ""
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 12.0
        cfg.timeoutIntervalForResource = 20.0
        cfg.httpAdditionalHeaders = [
            "Accept": "application/vnd.github+json",
            "User-Agent": "X1EControlBar"
        ]
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        activeTask?.cancel()
        session.invalidateAndCancel()
    }

    /// 语义化版本号归一化（去掉前导 v/V 与后缀）
    static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s = String(s.dropFirst())
        }
        return s
    }

    /// 语义化版本号大小比较（例如 2.0.1 > 2.0.0 > 1.8.0）
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let leftParts = normalizeVersion(lhs).split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let rightParts = normalizeVersion(rhs).split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let maxCount = max(leftParts.count, rightParts.count)
        for i in 0..<maxCount {
            let a = i < leftParts.count ? leftParts[i] : 0
            let b = i < rightParts.count ? rightParts[i] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }

    /// 满足每日频率节流时静默发起一次无痕检查
    func checkIfDue(isDemoMode: Bool) {
        guard !isDemoMode else { return }
        let lastTs = defaults.double(forKey: Self.lastCheckKey)
        let now = Date().timeIntervalSince1970
        guard lastTs == 0 || (now - lastTs) >= Self.autoCheckIntervalSec else { return }
        checkNow(force: false)
    }

    func checkNow(force: Bool = true) {
        if !force, case .checking = status { return }
        activeTask?.cancel()
        updateStatus(.checking)

        guard let url = URL(string: "https://api.github.com/repos/\(Self.repoSlug)/releases?per_page=8") else {
            updateStatus(.failed(message: "更新地址无效"))
            return
        }

        let task = session.dataTask(with: url) { [weak self] data, response, error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let error {
                    self.updateStatus(.failed(message: "网络请求失败：\(error.localizedDescription)"))
                    return
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let data else {
                    let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                    self.updateStatus(.failed(message: "GitHub API 返回异常 (HTTP \(code))"))
                    return
                }
                self.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                self.handleReleasesResponse(data)
            }
        }
        activeTask = task
        task.resume()
    }

    private func handleReleasesResponse(_ data: Data) {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            updateStatus(.failed(message: "解析发布列表失败"))
            return
        }

        var items: [GitHubReleaseItem] = []
        for entry in arr {
            if (entry["draft"] as? Bool) == true || (entry["prerelease"] as? Bool) == true {
                continue
            }
            guard let tag = entry["tag_name"] as? String, !tag.isEmpty else { continue }
            let item = GitHubReleaseItem(
                tagName: tag,
                displayVersion: Self.normalizeVersion(tag),
                title: (entry["name"] as? String) ?? tag,
                body: (entry["body"] as? String) ?? "",
                htmlURL: (entry["html_url"] as? String) ?? Self.releasesPageURL
            )
            items.append(item)
        }
        recentReleases = items

        guard let latest = items.first else {
            updateStatus(.upToDate(latestVersion: currentVersion))
            return
        }

        if Self.compareVersions(currentVersion, latest.displayVersion) == .orderedAscending {
            updateStatus(.updateAvailable(latestVersion: latest.displayVersion, releaseURL: latest.htmlURL, notes: latest.body))
        } else {
            updateStatus(.upToDate(latestVersion: latest.displayVersion))
        }
    }

    private func updateStatus(_ next: UpdateCheckStatus) {
        status = next
        aboutWindowController?.refreshContent(status: next, releases: recentReleases)
        onStatusChanged?(next)
    }

    /// 打开原生「关于、更新与开源致谢」窗口
    func showAboutAndUpdatesWindow(triggerCheck: Bool = false) {
        if aboutWindowController == nil {
            aboutWindowController = AboutAndUpdatesWindowController(
                versionText: "v\(currentVersion) (Build \(currentBuild))",
                commitText: currentGitCommit,
                onCheckUpdates: { [weak self] in
                    self?.checkNow(force: true)
                }
            )
        }
        aboutWindowController?.refreshContent(status: status, releases: recentReleases)
        aboutWindowController?.showAndFocus()
        if triggerCheck {
            checkNow(force: true)
        }
    }
}

// MARK: - 原生「关于、更新与开源致谢」窗口（清晰标注引入代码、灵感来源与 BSD-2-Clause-Patent 原文）

final class AboutAndUpdatesWindowController {
    private let panel: NSPanel
    private let statusLabel = NSTextField(labelWithString: "")
    private let checkButton = NSButton(title: "检查更新", target: nil, action: nil)
    private let downloadButton = NSButton(title: "前往下载", target: nil, action: nil)
    private let updaterAppButton = NSButton(title: "打开 X1EUpdater", target: nil, action: nil)
    private let segmented = NSSegmentedControl(labels: ["开源致谢与灵感来源", "版本更新日志"], trackingMode: .selectOne, target: nil, action: nil)
    private let textView = NSTextView()

    private let onCheckUpdates: () -> Void
    private var latestReleaseURL: String = UpdateChecker.releasesPageURL
    private var cachedReleases: [GitHubReleaseItem] = []

    init(versionText: String, commitText: String, onCheckUpdates: @escaping () -> Void) {
        self.onCheckUpdates = onCheckUpdates

        let rect = NSRect(x: 0, y: 0, width: 540, height: 500)
        panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "关于 X1EControlBar · 更新与开源致谢"
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.appearance = NSAppearance(named: .darkAqua)

        setupLayout(versionText: versionText, commitText: commitText)
        renderCreditsText()
    }

    func showAndFocus() {
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func refreshContent(status: UpdateCheckStatus, releases: [GitHubReleaseItem]) {
        cachedReleases = releases
        switch status {
        case .idle:
            statusLabel.stringValue = "无痕更新检查已就绪（仅访问 GitHub Releases API，零 Cookie/缓存）"
            statusLabel.textColor = .secondaryLabelColor
            checkButton.isEnabled = true
            downloadButton.isHidden = true
        case .checking:
            statusLabel.stringValue = "正在无痕检查 GitHub 新版本…"
            statusLabel.textColor = .secondaryLabelColor
            checkButton.isEnabled = false
            downloadButton.isHidden = true
        case .upToDate(let latest):
            statusLabel.stringValue = "当前已是最新版本（远端最新 v\(latest)）"
            statusLabel.textColor = NSColor.systemGreen
            checkButton.isEnabled = true
            downloadButton.isHidden = true
        case .updateAvailable(let latest, let url, _):
            latestReleaseURL = url
            statusLabel.stringValue = "发现新版本 v\(latest)！"
            statusLabel.textColor = NSColor.systemBlue
            checkButton.isEnabled = true
            downloadButton.isHidden = false
        case .failed(let msg):
            statusLabel.stringValue = msg
            statusLabel.textColor = NSColor.systemOrange
            checkButton.isEnabled = true
            downloadButton.isHidden = true
        }

        if segmented.selectedSegment == 1 {
            renderReleaseNotesText()
        }
    }

    private func setupLayout(versionText: String, commitText: String) {
        guard let contentView = panel.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        // 顶部应用信息行
        let titleLabel = NSTextField(labelWithString: "Lenovo Yoga Slim 7x · X1EControlBar \(versionText)")
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let subText = commitText.isEmpty
            ? "Snapdragon X1E-78-100 原生电源、散热、音效与系统状态控制中心"
            : "Snapdragon X1E-78-100 控制中心 · Commit \(commitText)"
        let subtitleLabel = NSTextField(labelWithString: subText)
        subtitleLabel.font = NSFont.systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor
        root.addArrangedSubview(titleLabel)
        root.addArrangedSubview(subtitleLabel)

        // 更新状态与操作按钮行
        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.lineBreakMode = .byWordWrapping
        root.addArrangedSubview(statusLabel)

        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        checkButton.bezelStyle = .rounded
        checkButton.target = self
        checkButton.action = #selector(handleCheckClick)

        downloadButton.bezelStyle = .rounded
        downloadButton.target = self
        downloadButton.action = #selector(handleOpenReleaseClick)
        downloadButton.isHidden = true

        updaterAppButton.bezelStyle = .rounded
        updaterAppButton.target = self
        updaterAppButton.action = #selector(handleLaunchUpdaterApp)
        updaterAppButton.isHidden = !FileManager.default.fileExists(atPath: "/Applications/X1EUpdater.app")

        let repoBtn = NSButton(title: "项目仓库", target: self, action: #selector(handleOpenProjectRepo))
        repoBtn.bezelStyle = .rounded
        let erhaiBtn = NSButton(title: "ErhaiStatus 原仓", target: self, action: #selector(handleOpenErhaiRepo))
        erhaiBtn.bezelStyle = .rounded

        btnRow.addArrangedSubview(checkButton)
        btnRow.addArrangedSubview(downloadButton)
        btnRow.addArrangedSubview(updaterAppButton)
        btnRow.addArrangedSubview(repoBtn)
        btnRow.addArrangedSubview(erhaiBtn)
        root.addArrangedSubview(btnRow)

        // 分段切换：开源致谢与灵感来源 | 版本更新日志
        segmented.selectedSegment = 0
        segmented.target = self
        segmented.action = #selector(handleSegmentChanged)
        root.addArrangedSubview(segmented)

        // 滚动文本区域
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = NSFont.systemFont(ofSize: 12)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        root.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 310)
        ])
    }

    @objc private func handleCheckClick() {
        onCheckUpdates()
    }

    @objc private func handleOpenReleaseClick() {
        if let url = URL(string: latestReleaseURL) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleLaunchUpdaterApp() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/X1EUpdater.app"))
    }

    @objc private func handleOpenProjectRepo() {
        if let url = URL(string: UpdateChecker.releasesPageURL) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleOpenErhaiRepo() {
        if let url = URL(string: UpdateChecker.erhaiRepoURL) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleSegmentChanged() {
        if segmented.selectedSegment == 0 {
            renderCreditsText()
        } else {
            renderReleaseNotesText()
        }
    }

    private func renderCreditsText() {
        let noticeText = Self.loadBundledNoticeText()
        let full = """
        【引入代码、架构移植与灵感来源说明】

        1. yzddmr6 / ErhaiStatus（BSD-2-Clause-Patent 许可）
           仓库：https://github.com/yzddmr6/ErhaiStatus
           引入与参考模块：
           • Apple Control Center 风格 Bento 双列信息卡片与渐进式展开/收起交互
           • 内联「自定义」设置页及快捷开关独立钉选到菜单栏设计
           • 零子进程 Mach/BSD 系统遥测算法（CPU 用户/系统占比、内存应用/联动/压缩/Swap 与内存压力分级、网卡接口分类与可路由 IPv4 提取）
           • 独立线程 CGEventTap + IOHIDEventGetSenderID 鼠标/触控板独立滚动反转机制，以及 IOPMAssertion 保持唤醒控制
           • 息屏/休眠/切用户彻底停采与后台低频双速调度生命周期治理
           • 无痕（ephemeral URLSession）GitHub Releases 更新检查与 kAERestart 优雅重启思路

        2. Snapdragon-Hackintosh / UniXNU & Lenovo Yoga Slim 7x 原生社区生态
           仓库：https://github.com/iicto/Snapdragon-Hackintosh
           底层硬件与协议支持：
           • UniXNU iSC Boot Mailbox（X1EMBOX1 · 152B 头 / 4 KiB 块 / IEEE CRC32 / DISARMED 墓碑取消规范）
           • Yoga Slim 7x PLD 硬件分路功耗遥测、EC63-quiet55 零噪风扇曲线协同与 PMIC ShipChargeLimit 硬件限充
           • X1EAudio 四扬声器 WSA8845 10 段参量/图示均衡与 RNNoise AI 降噪麦克风 DSP 框架

        3. Scroll Reverser 滚动事件顺序参考
           • CGEvent 滚动字段改写顺序参考（Line Delta → FixedPt Delta → Point Delta → IOHIDEvent）

        ------------------------------------------------------------------
        【第三方开源许可证与版权声明（BSD-2-Clause-Patent）】

        \(noticeText)
        """
        textView.string = full
        textView.scrollToBeginningOfDocument(nil)
    }

    private func renderReleaseNotesText() {
        if cachedReleases.isEmpty {
            textView.string = "暂未拉取到 GitHub Releases 更新日志。\n请点击上方「检查更新」无痕获取最新版本发布说明。"
            return
        }
        var lines: [String] = []
        for rel in cachedReleases.prefix(6) {
            lines.append("==========================================")
            lines.append("\(rel.title) (\(rel.tagName))")
            lines.append("==========================================")
            lines.append(rel.body.isEmpty ? "（无详细变更日志）" : rel.body)
            lines.append("")
        }
        textView.string = lines.joined(separator: "\n")
        textView.scrollToBeginningOfDocument(nil)
    }

    private static func loadBundledNoticeText() -> String {
        if let url = Bundle.main.url(forResource: "NOTICE", withExtension: nil),
           let content = try? String(contentsOf: url, encoding: .utf8), !content.isEmpty {
            return content
        }
        return """
        Portions of the UI design, system metrics collection, scroll direction reversal,
        low-power lifecycle scheduling, and privacy-preserving update checker are adapted from
        or inspired by ErhaiStatus (https://github.com/yzddmr6/ErhaiStatus), licensed under
        the BSD-2-Clause-Patent License.

        Redistribution and use in source and binary forms, with or without modification,
        are permitted provided that the above copyright notice, this list of conditions,
        and the disclaimer in the BSD-2-Clause-Patent license are retained.
        """
    }
}
