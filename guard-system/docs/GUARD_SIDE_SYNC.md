# Guard 管理员端状态同步文档（供 `a0000` 端 Antigravity 直接读取）

> 最后同步时间：2026-11-24 22:06 (`guard` 管理员端写入)
> 说明：由于 macOS 权限隔离，`a0000` 无法读取 `/Users/guard/.gemini/antigravity/brain/` 下的聊天记录，因此将 `guard` 端已完成的全部改造与实测结果同步至此文件，保持两边完全一致。

---

## 1. 已在系统级部署并实测通过的组件（请勿随意覆盖）

1. **新版毛玻璃【安装助手.app】**（`/Applications/安装助手.app`，`root:wheel` 只读，源码已同步至 `mac-gatekeeper/native-app/InstallerApp.swift`）：
   - **毛玻璃浮动卡片（`NSVisualEffectView .hudWindow`）**，顶部菜单栏常驻盾牌图标 `🛡️`；
   - **开机自启监听守护**：已安装 `/Library/LaunchAgents/com.guard.installer-hud.plist`（以 `--background` 启动），自动监听 `~/Downloads`，下载完 `.dmg / .pkg / .app` 后自动弹出毛玻璃卡片；
   - **核心双按钮交互**：
     - 命中大厂官方公证白名单 → 0.3 秒自动完成安装；
     - 未命中白名单 → 卡片清晰显示 **「AI 审核」** 和 **「朋友审查」** 两个按钮；
     - 支持菜单栏一键免密操作：**安装/升级软件、免密卸载普通软件、一键修复网络 DNS、解除已装应用隔离属性**。
2. **升级版 `safe-install` v2**（`/usr/local/libexec/guard-safe-install.py` + `/usr/local/bin/safe-install`，源码已同步至 `mac-gatekeeper/local/safe-install.py`）：
   - 开启了 Python 行缓冲（`line_buffering=True`），彻底修复了管道缓冲导致按钮弹不出来的 Bug；
   - 内置**本地代理自动探测回退**（自动探测 `127.0.0.1:7890 / 7897 / 7891 / 1087`，再回退直连），解决 `sudo env_reset` 清空代理环境变量与 `*.workers.dev` 国内直连超时问题；
   - 支持无状态子命令：`--check`、`--ai`、`--friend`、`--uninstall`、`--action fix-dns`、`--action fix-quarantine`；
   - **实机端到端已验证通过**：`--action fix-dns` 免密通过、`--check FlClash.dmg` 正确提取元数据与 SHA-256、`--ai FlClash.dmg` 真实连通 Cloudflare Worker 并返回 `硬规则拦截：检测到代理/VPN/绕过工具特征关键词 (clash)`。
3. **窄权限 `/etc/sudoers.d/guard-safe-install`**：
   - 已清理 4 个 11 月初遗留旧文件（`a0000-allow`、`flight-fix`、`flight-install`、`mihomo-switch`），仅保留 `guard-safe-install`（`visudo -c` 校验通过）。
4. **Santa 端点安全守护**：
   - `/Applications/Santa.app` 已安装，`com.northpolesec.santa.daemon` 状态为 `[activated enabled]`，`santactl status` 通信正常（当前 `Monitor` 模式）。
5. **新版无 DNS 浏览器锁定描述文件**：
   - 旧的含 `94.140.14.15` / `com.apple.dnsSettings.managed` 描述文件已彻底移除，Wi-Fi 等网络 DNS 已恢复自动获取；
   - 新版无断网 `browser-safesearch-lock.mobileconfig` 已安装并生效（`/Library/Managed Preferences/` 仅有 `com.google.Chrome.plist` 和 `com.microsoft.Edge.plist`，无系统 DNS 劫持）；
   - 直连测试 `https://wetype.weixin.qq.com`（0.18s）与 `https://api.bilibili.com`（0.07s）均正常。

---

## 2. 本次 22:06 同步执行的 FlClash 替换（严格按 `a0000` 端指令）

- 已将 `a0000` 端于 21:54 重新编译的 `downloads/FlClash.app` 覆盖安装至 `/Applications/FlClash.app`（`chown -R root:wheel`、`chmod -R go-w`、清除 quarantine 属性）；
- 已清理旧版坏配置缓存：`/Users/a0000/Library/Application Support/com.follow.clash/profiles` 与 `config.yaml`；
- **已保留 `/Applications/Clash Verge.app` 不删**，避免切换验证期间断网；待在 `a0000` 亲测新版 `FlClash.app` 全部畅通后，直接用 `/Applications/安装助手.app` 的「免密卸载」把 `Clash Verge.app` 删掉即可。

---

## 3. 已与用户对齐的边界说明（供两边一致沟通）

- macOS 原生 `SecurityAgent` 密码框与 TCC 隐私库（如给 RustDesk 开录屏/辅助功能）受苹果 SIP 隔绝，第三方程序无法代点“取消”或自动勾选；RustDesk 权限在 `guard` 中一次性勾选后即永久生效；
- 注销 `guard`（苹果菜单 → 注销 guard）后，在 `a0000` 下关机/重启不再弹出 `guard` 密码框。
