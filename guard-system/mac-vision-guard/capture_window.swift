import Cocoa
import CoreGraphics

// 仅监控浏览器、视频播放器和社交客户端，绝不打扰代码/笔记/终端/微信等工作软件
let MONITORED_BUNDLES: Set<String> = [
    "com.apple.Safari",
    "com.google.Chrome",
    "com.google.Chrome.canary",
    "com.microsoft.edgemac",
    "org.mozilla.firefox",
    "company.thebrowser.Browser",       // Arc
    "com.brave.Browser",
    "com.operasoftware.Opera",
    "com.vivaldi.Vivaldi",
    "com.kagi.kagimacOS",               // Orion
    "com.tabbit-ai.Tabbit",
    "com.quark.browser",
    "com.ucweb.quark",
    "com.colliderli.iina",
    "org.videolan.vlc",
    "com.apple.QuickTimePlayerX",
    "ru.keepcoder.Telegram",
    "org.telegram.desktop",
    "com.hnc.Discord",
    "com.twitter.twitter-mac",
    "tv.danmaku.bili",
    "com.bilibili.bilibili"
]

func colorFromHex(_ hex: String) -> NSColor {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var int: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&int)
    let r = CGFloat((int >> 16) & 0xFF) / 255.0
    let g = CGFloat((int >> 8) & 0xFF) / 255.0
    let b = CGFloat(int & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: 0.96)
}

func showBanner(bgHex: String, textHex: String, message: String, seconds: Double) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    guard let screen = NSScreen.main else { return }
    let font = NSFont.boldSystemFont(ofSize: 17)
    let attrs: [NSAttributedString.Key: Any] = [.font: font]
    let textSize = (message as NSString).size(withAttributes: attrs)
    let w = max(170, ceil(textSize.width) + 56)
    let h: CGFloat = 48
    let x = screen.frame.midX - w / 2
    let y = screen.visibleFrame.maxY - h - 22

    let panel = NSPanel(
        contentRect: NSRect(x: x, y: y, width: w, height: h),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .statusBar
    panel.ignoresMouseEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

    let container = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
    container.wantsLayer = true
    container.layer?.backgroundColor = colorFromHex(bgHex).cgColor
    container.layer?.cornerRadius = h / 2
    container.layer?.shadowOpacity = 0.28
    container.layer?.shadowRadius = 10

    let label = NSTextField(labelWithString: message)
    label.font = font
    label.textColor = colorFromHex(textHex)
    label.alignment = .center
    label.frame = NSRect(x: 0, y: (h - textSize.height) / 2 - 1, width: w, height: textSize.height + 4)
    container.addSubview(label)

    panel.contentView = container
    panel.orderFrontRegardless()

    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        panel.orderOut(nil)
        app.terminate(nil)
    }
    app.run()
}

func hideApp(bundleId: String) {
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleId) {
        app.hide()
    }
    // 把 Finder 推到前台避免浏览窗口残留焦距
    NSWorkspace.shared.frontmostApplication?.hide()
    print("HIDDEN:\(bundleId)")
}

func captureFrontWindow(outPath: String, forceCapture: Bool) {
    guard let front = NSWorkspace.shared.frontmostApplication else {
        print("SKIP:none")
        return
    }
    let bid = front.bundleIdentifier ?? "unknown"
    if !forceCapture && !MONITORED_BUNDLES.contains(bid) {
        print("SKIP:\(bid)")
        return
    }

    let pid = front.processIdentifier
    guard let winList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        print("ERR:no_window_list")
        return
    }

    var bestId: CGWindowID = 0
    var bestArea: CGFloat = 0
    var bestBounds = CGRect.zero

    for info in winList {
        guard let ownerPid = info[kCGWindowOwnerPID as String] as? Int32, ownerPid == pid else { continue }
        let layer = (info[kCGWindowLayer as String] as? Int) ?? 99
        if layer != 0 { continue }
        guard let num = info[kCGWindowNumber as String] as? UInt32 else { continue }
        guard let dict = info[kCGWindowBounds as String] as? NSDictionary else { continue }
        var rect = CGRect.zero
        if !CGRectMakeWithDictionaryRepresentation(dict, &rect) { continue }
        if rect.width < 120 || rect.height < 120 { continue }
        let area = rect.width * rect.height
        if area > bestArea {
            bestArea = area
            bestId = num
            bestBounds = rect
        }
    }

    if bestId == 0 {
        print("SKIP:\(bid):no_window")
        return
    }

    if !CGPreflightScreenCaptureAccess() {
        print("ERR:no_screen_permission")
        return
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-o", "-l", String(bestId), "-t", "jpg", outPath]
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    do {
        try proc.run()
        proc.waitUntilExit()
    } catch {
        print("ERR:screencapture_launch")
        return
    }
    if proc.terminationStatus != 0 || !FileManager.default.fileExists(atPath: outPath) {
        print("ERR:no_screen_permission")
        return
    }
    print("OK:\(bid):\(Int(bestBounds.width))x\(Int(bestBounds.height))")
}

func runDaemonSupervisor() {
    // 以 GuardVision.app 自身作为 launchd 根进程启动 Python 引擎，
    // 确保 macOS TCC 录屏权限归属于 com.guard.vision（而不是 python3！）
    let dir = "/usr/local/libexec/guard-vision"
    let py = "\(dir)/.venv/bin/python"
    let script = "\(dir)/mac_vision_guard.py"
    // 未授权录屏前静默等待（不弹窗、不退出、不拉起 Python 占内存），授权后 15 秒内自动启动视觉引擎
    while !CGPreflightScreenCaptureAccess() {
        Thread.sleep(forTimeInterval: 15.0)
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: py)
    proc.arguments = [script]
    do {
        try proc.run()
        proc.waitUntilExit()
        exit(proc.terminationStatus)
    } catch {
        fputs("ERR:daemon_spawn_\(error)\n", stderr)
        exit(1)
    }
}

let args = CommandLine.arguments
if args.count >= 2 && args[1] == "--daemon" {
    runDaemonSupervisor()
} else if args.count >= 6 && args[1] == "--banner" {
    showBanner(bgHex: args[2], textHex: args[3], message: args[4], seconds: Double(args[5]) ?? 2.6)
} else if args.count >= 3 && args[1] == "--hide" {
    hideApp(bundleId: args[2])
} else if args.count >= 2 {
    let force = args.contains("--force")
    let outPath = args.first(where: { !$0.hasPrefix("--") && $0 != args[0] }) ?? "/tmp/mac_guard_win.jpg"
    captureFrontWindow(outPath: outPath, forceCapture: force)
} else {
    print("USAGE: capture_window --daemon | <out.jpg> [--force] | --banner <bg> <fg> <msg> <sec> | --hide <bundle>")
}
