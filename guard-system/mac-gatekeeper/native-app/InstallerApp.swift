import Cocoa

// MARK: - Guard HUD 毛玻璃守护卡片
class GuardHUDController: NSWindowController {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Guard 守护助手")
    private let metaLabel = NSTextField(labelWithString: "自动监听下载 · 白名单直通 · AI 审核 · 朋友审查")
    private let statusLabel = NSTextField(labelWithString: "拖入 .dmg/.app/.pkg 或从菜单栏选择操作")
    private let progress = NSProgressIndicator()

    // 核心双按钮：AI 审核 / 朋友审查
    private let aiButton = NSButton(title: "AI 审核", target: nil, action: nil)
    private let friendButton = NSButton(title: "朋友审查", target: nil, action: nil)

    // 首页快捷按钮
    private let pickInstallBtn = NSButton(title: "安装 / 升级软件", target: nil, action: nil)
    private let pickUninstallBtn = NSButton(title: "免密卸载", target: nil, action: nil)
    private let fixDnsBtn = NSButton(title: "修复 DNS", target: nil, action: nil)

    // 完成/关闭按钮
    private let doneButton = NSButton(title: "完成", target: nil, action: nil)

    private var currentFilePath: String?
    private var runningProcess: Process?

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 214),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.level = .floating
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        setupUI()
        configureIdleUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        let bg = NSVisualEffectView(frame: contentView.bounds)
        bg.autoresizingMask = [.width, .height]
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        contentView.addSubview(bg)

        // 顶部盾牌图标
        iconView.frame = NSRect(x: 24, y: 146, width: 38, height: 38)
        if let sym = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: "Guard") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 28, weight: .medium)
            iconView.image = sym.withSymbolConfiguration(cfg)
            iconView.contentTintColor = .controlAccentColor
        }
        bg.addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.frame = NSRect(x: 72, y: 164, width: 344, height: 22)
        bg.addSubview(titleLabel)

        metaLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingMiddle
        metaLabel.frame = NSRect(x: 72, y: 145, width: 344, height: 18)
        bg.addSubview(metaLabel)

        statusLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .left
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        statusLabel.frame = NSRect(x: 24, y: 78, width: 392, height: 54)
        bg.addSubview(statusLabel)

        progress.style = .bar
        progress.isIndeterminate = true
        progress.isHidden = true
        progress.frame = NSRect(x: 24, y: 58, width: 392, height: 14)
        bg.addSubview(progress)

        // 核心双按钮：AI 审核 / 朋友审查
        aiButton.bezelStyle = .rounded
        aiButton.controlSize = .large
        aiButton.target = self
        aiButton.action = #selector(triggerAIReview)
        aiButton.keyEquivalent = "\r"
        aiButton.frame = NSRect(x: 68, y: 18, width: 144, height: 34)
        bg.addSubview(aiButton)

        friendButton.bezelStyle = .rounded
        friendButton.controlSize = .large
        friendButton.target = self
        friendButton.action = #selector(triggerFriendReview)
        friendButton.frame = NSRect(x: 228, y: 18, width: 144, height: 34)
        bg.addSubview(friendButton)

        // 首页快捷按钮
        pickInstallBtn.bezelStyle = .rounded
        pickInstallBtn.target = self
        pickInstallBtn.action = #selector(pickInstallFile)
        pickInstallBtn.frame = NSRect(x: 24, y: 20, width: 136, height: 30)
        bg.addSubview(pickInstallBtn)

        pickUninstallBtn.bezelStyle = .rounded
        pickUninstallBtn.target = self
        pickUninstallBtn.action = #selector(pickUninstallApp)
        pickUninstallBtn.frame = NSRect(x: 170, y: 20, width: 116, height: 30)
        bg.addSubview(pickUninstallBtn)

        fixDnsBtn.bezelStyle = .rounded
        fixDnsBtn.target = self
        fixDnsBtn.action = #selector(triggerFixDns)
        fixDnsBtn.frame = NSRect(x: 296, y: 20, width: 120, height: 30)
        bg.addSubview(fixDnsBtn)

        // 完成按钮
        doneButton.bezelStyle = .rounded
        doneButton.controlSize = .large
        doneButton.target = self
        doneButton.action = #selector(hideWindow)
        doneButton.frame = NSRect(x: 155, y: 18, width: 130, height: 34)
        bg.addSubview(doneButton)
    }

    private func hideAllButtons() {
        aiButton.isHidden = true
        friendButton.isHidden = true
        pickInstallBtn.isHidden = true
        pickUninstallBtn.isHidden = true
        fixDnsBtn.isHidden = true
        doneButton.isHidden = true
    }

    func configureIdleUI() {
        cancelRunningProcess()
        currentFilePath = nil
        titleLabel.stringValue = "Guard 守护助手"
        metaLabel.stringValue = "下载自动感知 · 白名单直通 · AI 审核 · 朋友审查"
        statusLabel.stringValue = "下载 .dmg/.pkg 后会自动弹出卡片；也可以直接点下方免密操作。"
        progress.stopAnimation(nil)
        progress.isHidden = true
        hideAllButtons()
        pickInstallBtn.isHidden = false
        pickUninstallBtn.isHidden = false
        fixDnsBtn.isHidden = false
    }

    func showIdleMode() {
        configureIdleUI()
        bringToFront()
    }

    func bringToFront() {
        window?.center()
        showWindow(nil)
        window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func cancelRunningProcess() {
        if let p = runningProcess, p.isRunning {
            p.terminate()
        }
        runningProcess = nil
    }

    // 入口：新下载文件或拖入文件，先走 --check（命中白名单则 0.3s 自动完成，否则呈现「AI 审核」+「朋友审查」双按钮）
    func inspectFile(path: String, autoDetected: Bool = false) {
        cancelRunningProcess()
        currentFilePath = path
        let name = URL(fileURLWithPath: path).lastPathComponent
        titleLabel.stringValue = name
        metaLabel.stringValue = autoDetected ? "检测到新下载安装包 · 正在校验白名单与签名" : "正在校验白名单与签名"
        statusLabel.stringValue = "正在检查是否命中白名单直通…"
        hideAllButtons()
        progress.isHidden = false
        progress.startAnimation(nil)
        bringToFront()

        runSafeInstall(args: ["--check", path])
    }

    @objc func pickInstallFile() {
        bringToFront()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = ["dmg", "app", "pkg"]
        panel.prompt = "选择安装包"
        if panel.runModal() == .OK, let url = panel.url {
            inspectFile(path: url.path, autoDetected: false)
        }
    }

    @objc func pickUninstallApp() {
        bringToFront()
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = ["app"]
        panel.prompt = "免密卸载"
        if panel.runModal() == .OK, let url = panel.url {
            titleLabel.stringValue = "卸载 \(url.lastPathComponent)"
            metaLabel.stringValue = "白名单免密卸载操作"
            statusLabel.stringValue = "正在卸载…"
            hideAllButtons()
            progress.isHidden = false
            progress.startAnimation(nil)
            runSafeInstall(args: ["--uninstall", url.path])
        }
    }

    @objc func triggerFixDns() {
        bringToFront()
        titleLabel.stringValue = "一键修复网络 DNS"
        metaLabel.stringValue = "白名单安全操作 · 无需管理员密码"
        statusLabel.stringValue = "正在重置系统 DNS 为自动获取并刷新缓存…"
        hideAllButtons()
        progress.isHidden = false
        progress.startAnimation(nil)
        runSafeInstall(args: ["--action", "fix-dns"])
    }

    @objc func pickFixQuarantine() {
        bringToFront()
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = ["app"]
        panel.prompt = "解除打开受限"
        if panel.runModal() == .OK, let url = panel.url {
            titleLabel.stringValue = url.lastPathComponent
            metaLabel.stringValue = "白名单安全操作 · 解除隔离属性"
            statusLabel.stringValue = "正在解除下载隔离标记…"
            hideAllButtons()
            progress.isHidden = false
            progress.startAnimation(nil)
            runSafeInstall(args: ["--action", "fix-quarantine", url.path])
        }
    }

    @objc private func triggerAIReview() {
        guard let path = currentFilePath else { return }
        hideAllButtons()
        progress.isHidden = false
        progress.startAnimation(nil)
        statusLabel.stringValue = "正在提交远端无对话 AI 审核…"
        runSafeInstall(args: ["--ai", path])
    }

    @objc private func triggerFriendReview() {
        guard let path = currentFilePath else { return }
        hideAllButtons()
        progress.isHidden = false
        progress.startAnimation(nil)
        statusLabel.stringValue = "正在推送审查请求到朋友手机…"
        runSafeInstall(args: ["--friend", path, "正常学习/办公软件"])
    }

    @objc private func hideWindow() {
        cancelRunningProcess()
        window?.orderOut(nil)
    }

    private func runSafeInstall(args: [String]) {
        cancelRunningProcess()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/local/bin/safe-install")
        proc.arguments = args

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        self.runningProcess = proc

        var lineBuffer = ""
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                lineBuffer += chunk
                let parts = lineBuffer.components(separatedBy: "\n")
                lineBuffer = parts.last ?? ""
                for line in parts.dropLast() {
                    self?.handleLine(line.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }

        proc.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self = self else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                let rem = lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rem.isEmpty { self.handleLine(rem) }
                self.progress.stopAnimation(nil)
                self.progress.isHidden = true
                // 如果异常退出且当前没有任何按钮可见，补上完成/关闭按钮
                if self.aiButton.isHidden && self.friendButton.isHidden && self.doneButton.isHidden && self.pickInstallBtn.isHidden {
                    if p.terminationStatus != 0 && self.currentFilePath != nil {
                        self.aiButton.isHidden = false
                        self.friendButton.isHidden = false
                    } else {
                        self.doneButton.title = p.terminationStatus == 0 ? "完成" : "关闭"
                        self.doneButton.isHidden = false
                    }
                }
            }
        }

        do {
            try proc.run()
        } catch {
            progress.stopAnimation(nil)
            progress.isHidden = true
            statusLabel.stringValue = "无法调用 /usr/local/bin/safe-install：\(error.localizedDescription)"
            doneButton.title = "关闭"
            doneButton.isHidden = false
        }
    }

    private func handleLine(_ line: String) {
        if line.isEmpty { return }
        if line.hasPrefix("GUARD_META:") {
            let jsonStr = String(line.dropFirst("GUARD_META:".count))
            if let data = jsonStr.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let appName = (obj["app_name"] as? String) ?? ""
                let signer = (obj["signer"] as? String) ?? "未知签名"
                let notarized = (obj["notarized"] as? Bool) ?? false
                if !appName.isEmpty { titleLabel.stringValue = appName }
                metaLabel.stringValue = "\(notarized ? "✅ 苹果已公证" : "⚠️ 未公证") · \(signer)"
            }
        } else if line.hasPrefix("GUARD_STATUS:") {
            statusLabel.stringValue = String(line.dropFirst("GUARD_STATUS:".count))
        } else if line.hasPrefix("GUARD_RESULT:") {
            let rest = String(line.dropFirst("GUARD_RESULT:".count))
            let parts = rest.split(separator: ":", maxSplits: 1).map(String.init)
            let code = parts.first ?? ""
            let msg = parts.count > 1 ? parts[1] : ""

            progress.stopAnimation(nil)
            progress.isHidden = true
            hideAllButtons()

            switch code {
            case "WHITELIST_INSTALLED":
                statusLabel.stringValue = "✅ 白名单直通：已自动免密安装 \(msg)"
                doneButton.title = "完成"
                doneButton.isHidden = false
            case "AI_INSTALLED":
                statusLabel.stringValue = "✅ AI 审核通过：已自动免密安装 \(msg)"
                doneButton.title = "完成"
                doneButton.isHidden = false
            case "FRIEND_INSTALLED":
                statusLabel.stringValue = "✅ 朋友审查同意：已自动免密安装 \(msg)"
                doneButton.title = "完成"
                doneButton.isHidden = false
            case "UNINSTALLED":
                statusLabel.stringValue = "✅ 已免密卸载：\(msg)"
                doneButton.title = "完成"
                doneButton.isHidden = false
            case "ACTION_OK":
                statusLabel.stringValue = "✅ \(msg)"
                doneButton.title = "完成"
                doneButton.isHidden = false
            case "NEED_CHOICE":
                statusLabel.stringValue = msg.isEmpty ? "不在白名单直通范围内，请选择下方审核方式：" : msg
                aiButton.keyEquivalent = "\r"
                friendButton.keyEquivalent = ""
                aiButton.isHidden = false
                friendButton.isHidden = false
            case "AI_DENIED":
                statusLabel.stringValue = "🚫 AI 审核未放行：\(msg)\n如确认是正经软件，请点右侧「朋友审查」。"
                aiButton.keyEquivalent = ""
                friendButton.keyEquivalent = "\r"
                aiButton.isHidden = false
                friendButton.isHidden = false
            case "FRIEND_DENIED":
                statusLabel.stringValue = "❌ \(msg)"
                doneButton.title = "关闭"
                doneButton.isHidden = false
            default:
                statusLabel.stringValue = msg
                doneButton.title = "关闭"
                doneButton.isHidden = false
            }
        } else if line.hasPrefix("GUARD_ERROR:") {
            let msg = String(line.dropFirst("GUARD_ERROR:".count))
            progress.stopAnimation(nil)
            progress.isHidden = true
            statusLabel.stringValue = "❌ \(msg)"
            hideAllButtons()
            if currentFilePath != nil {
                aiButton.isHidden = false
                friendButton.isHidden = false
            } else {
                doneButton.title = "关闭"
                doneButton.isHidden = false
            }
        }
    }
}

// MARK: - Downloads 自动监听（新下载 .dmg / .pkg / .app 完成后自动弹出毛玻璃卡片）
class DownloadsWatcher {
    private let downloadsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    private var knownFiles = Set<String>()
    private var pendingSizes = [String: UInt64]()
    private var timer: Timer?
    var enabled = true
    var onNewInstaller: ((String) -> Void)?

    func start() {
        snapshotExisting()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.scan()
        }
    }

    private func snapshotExisting() {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: downloadsURL.path) else { return }
        for item in items { knownFiles.insert(item) }
    }

    private func scan() {
        guard enabled else { return }
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: downloadsURL.path) else { return }
        let currentSet = Set(items)
        knownFiles = knownFiles.intersection(currentSet)

        for item in items {
            if knownFiles.contains(item) || item.hasPrefix(".") { continue }
            let low = item.lowercased()
            // 忽略浏览器尚未下载完的临时文件
            if low.hasSuffix(".crdownload") || low.hasSuffix(".download") || low.hasSuffix(".part") { continue }
            guard low.hasSuffix(".dmg") || low.hasSuffix(".pkg") || low.hasSuffix(".app") else {
                knownFiles.insert(item)
                continue
            }
            let fullPath = downloadsURL.appendingPathComponent(item).path
            let size = (try? FileManager.default.attributesOfItem(atPath: fullPath)[.size] as? UInt64) ?? 0
            if size == 0 { continue }

            if let prev = pendingSizes[item], prev == size {
                pendingSizes.removeValue(forKey: item)
                knownFiles.insert(item)
                onNewInstaller?(fullPath)
            } else {
                pendingSizes[item] = size
            }
        }
    }
}

// MARK: - AppDelegate（菜单栏常驻 + 下载自动监听 + 拖拽打开）
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let hud = GuardHUDController()
    private let watcher = DownloadsWatcher()
    private var watchMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        watcher.onNewInstaller = { [weak self] path in
            self?.hud.inspectFile(path: path, autoDetected: true)
        }
        watcher.start()

        // 如果启动参数带 --background（开机自启模式），静默常驻菜单栏；否则弹出毛玻璃卡片
        if !CommandLine.arguments.contains("--background") {
            hud.showIdleMode()
        }
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            if let img = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: "Guard") {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "🛡️"
            }
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "安装 / 升级软件…", action: #selector(menuInstall), keyEquivalent: "i"))
        menu.addItem(NSMenuItem(title: "免密卸载普通软件…", action: #selector(menuUninstall), keyEquivalent: "u"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "一键修复网络 DNS（免密）", action: #selector(menuFixDns), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "解除已装应用打开受限…", action: #selector(menuFixQuarantine), keyEquivalent: ""))
        menu.addItem(.separator())
        let watchItem = NSMenuItem(title: "自动监听下载文件夹", action: #selector(toggleWatcher), keyEquivalent: "")
        watchItem.state = .on
        self.watchMenuItem = watchItem
        menu.addItem(watchItem)
        menu.addItem(NSMenuItem(title: "显示守护卡片", action: #selector(menuShowHud), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出安装助手", action: #selector(menuQuit), keyEquivalent: "q"))
        item.menu = menu
        self.statusItem = item
    }

    @objc private func menuInstall() { hud.pickInstallFile() }
    @objc private func menuUninstall() { hud.pickUninstallApp() }
    @objc private func menuFixDns() { hud.triggerFixDns() }
    @objc private func menuFixQuarantine() { hud.pickFixQuarantine() }
    @objc private func menuShowHud() { hud.showIdleMode() }
    @objc private func toggleWatcher() {
        watcher.enabled.toggle()
        watchMenuItem?.state = watcher.enabled ? .on : .off
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        if let first = filenames.first {
            hud.inspectFile(path: first, autoDetected: false)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { hud.showIdleMode() }
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
