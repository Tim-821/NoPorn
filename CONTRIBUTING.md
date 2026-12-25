# Contributing to NoPorn / 参与共建指南

感谢你关注 **NoPorn**！这个项目的初衷很简单：**用免费、开源、纯本地离线（零隐私泄露）的技术防线，帮助需要自控的人彻底摆脱昂贵且满是漏洞的商业拦截软件。**

无论你是擅长 **Android (Kotlin)**、**macOS (Swift / ScreenCaptureKit / CoreML)**、**Flutter / Mihomo**、**Windows (C# / Rust / Python)** 还是 **轻量 CV 模型**，都非常欢迎提 Issue 或 PR！

---

## 🎯 High-Impact Roadmap & Good First Issues（最欢迎认领的方向）

### 1. CI/CD 一键自动打包（🔥 极高价值）
- [ ] 配置 GitHub Actions 自动编译发布 **Android Guard APK**（带测试签名或自动签发）与 **macOS GuardVision.app**
- [ ] 提供一键下载预编译模型权重（如从 HuggingFace / GitHub Release 自动拉取 `nsfw.tflite` 并校验 SHA-256）的安装脚本

### 2. macOS 视觉守护进阶优化
- [ ] 将 `GuardVision.app` 的推理从 Python `ai-edge-litert` 升级为纯原生 **Swift + CoreML（Apple Neural Engine 加速）**，实现零 Python 依赖、单文件分发、单帧 <10ms
- [ ] 用 `ScreenCaptureKit` (`SCScreenshotManager`) 替代 `screencapture` CLI，减少菜单栏录屏状态提示干扰

### 3. Windows 端支持
- [ ] 移植 `mac-vision-guard` 的「前台浏览器单窗口裁切 + 局部动态视频差分 + 三级极简英文浮窗」逻辑到 **Windows 10/11**（`Win32 PrintWindow / DXGI` + ONNX Runtime / DirectML）

### 4. 模型升级（更准、更低误杀）
- [ ] 评估并支持可选切换更现代的轻量开源模型（如 MobileNetV3 / EfficientNet / NudeNet INT8 量化版），降低动漫/艺术画作误判，同时保持手机端 <150ms、无发热

### 5. FlClash 锁死版增强
- [ ] 实现 **“安全全局”模式**（跳过国内直连但永远不跳过顶层色情规则与黑名单）
- [ ] 支持将 App 内置只增不减黑名单与个人 Cloudflare Worker `/blocklist.txt` 自动双向同步（同样只增不减）

---

## 🛡️ Security & Privacy Principles（贡献红线）
1. **100% 本地推理**：绝不将用户的任何截图、浏览记录或窗口内容上传到第三方服务器。
2. **零密钥入库**：提交 PR 前请确认不包含任何个人 API Key、机场订阅链接、Keystore 证书或真实邮箱。
3. **实机验证优先**：涉及系统级多窗口拦截、DNS 分流或权限隔离的改动，请在 PR 中附带实机日志或测试结果。

欢迎直接在 GitHub 开 Issue 讨论想法，哪怕只是反馈你在自己手机/电脑型号上踩到的坑，也是极宝贵的贡献！
