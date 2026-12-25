# 🛡️ NoPorn — Open-Source Offline-AI Self-Control Firewall (macOS + Android)

> **A layered, privacy-first, zero-subscription anti-porn & self-control system across macOS and Android — built in real daily combat.**
>
> 一个真正跑在日常主力机上的 **全链路防破戒 / 自控技术体系**（Android + macOS）。**100% 开源免费 · 纯本地离线 AI 鉴黄（零截图上传云端）· 国内 App 满速不卡 · 极低误杀。**

[![Platform](https://img.shields.io/badge/Platform-macOS%20(Apple%20Silicon)%20%7C%20Android%2011+-blue)](#architecture)
[![Privacy](https://img.shields.io/badge/AI%20Vision-100%25%20Offline%20Local-brightgreen)](#offline-ai-vision)
[![Cost](https://img.shields.io/badge/Cost-%240%20Forever-success)](#architecture)
[![PRs Welcome](https://img.shields.io/badge/PRs-Welcome-orange)](CONTRIBUTING.md)

*本仓库仅包含开源架构、源码与配置模板，不包含任何个人密钥、代理节点或模型权重文件。*

---

## ✨ Why Build This? / 为什么做这套开源系统？

Commercial self-control tools (Bulldog Blocker, Covenant Eyes, Cold Turkey, Qustodio) all suffer from at least one fatal flaw:
1. **Expensive subscriptions** (\$10–\$20/month forever)
2. **Privacy nightmares** (uploading your screen captures to third-party servers)
3. **Trivial bypasses** (shrinking a browser into Android Pop-up View / Split-Screen, switching VPNs, using newly registered domains)
4. **Broken daily workflow** (breaking Chinese domestic apps like WeChat / Bilibili / Quark, blocking Tailscale LAN access, or breaking AI tools like Gemini / Claude / ChatGPT due to wrong regional IPs)

**NoPorn** solves all four by combining **OS-level privilege isolation**, **deadlock-free split DNS + append-only URL blocking**, and **100% offline local AI vision** on both phone and laptop.

---

## 🗺️ Architecture / 总体四层防线架构

```mermaid
flowchart TB
    subgraph Android["📱 Android (Device Owner · No Root)"]
        A1["Guard v3.6 (com.bulldog.guard)\n无桌面图标 · 防卸载 · 防关无障碍"]
        A2["Offline ResNet-50 TFLite\n窗口裁切 + 64×96 局部动态视频差分 + 静态中心补扫"]
        A3["系统级真多窗口封杀\n系统分屏条 + 画中画 + 底层异包名弹出小窗(0误伤Chrome菜单)"]
        A4["双 VPN 白名单\n仅放行 FlClash + Tailscale"]
    end

    subgraph Network["🌐 Locked FlClash v5.4 (macOS & Android)"]
        N1["国内 5ms 直连 DNS (223.5.5.5)\n不误杀国内 App/校园网"]
        N2["海外实时动态过滤\nCloudflare Family (1.1.1.3/1.0.0.3#节点) + 38词 + category-porn"]
        N3["Cold-Turkey 风格内置黑名单\n只增不减 · 本地 0.5s 生效"]
        N4["单页平铺节点 + 多选自动测速\n+ 4大 AI 自动分流 (Antigravity/Gemini/ChatGPT/Claude)"]
    end

    subgraph Mac["💻 macOS (Standard User + Friend-Held Admin)"]
        M1["GuardVision.app (root 锁定不可删)\n仅抓前台浏览器/播放器单窗口 · 单帧 46ms · 工作软件 0 占用"]
        M2["安装助手.app + Cloudflare Worker\n大厂白名单 → 不可对话 AI 审核 → 朋友 ntfy 通知栏一键审批"]
        M3["MDM 描述文件\n锁死浏览器 SafeSearch & 禁用绕过 DoH"]
    end

    Android --- Network --- Mac
```

---

## 🔥 Core Modules / 核心模块一览

| 目录 | 平台 | 核心能力 |
| :--- | :--- | :--- |
| [`guard-system/android-guard/`](guard-system/android-guard/) | Android 11–16 (Samsung One UI 实测) | **Guard v3.6**：Device Owner 防卸载/防停用 + 纯离线 OpenNSFW TFLite 鉴黄（实机连续运行 43,000+ 次零崩溃）+ 真实系统分屏/画中画/三星 Freeform 弹出小窗精准拦截（已实机 E2E 验证对 Chrome 菜单 0 误触发）+ 局部动态视频差分裁剪 + 三级极简英文浮窗（`Caution` → `Final Warning` → `Locked · 15m`）+ 双 VPN 白名单 |
| [`guard-system/flclash-patches/`](guard-system/flclash-patches/) | macOS & Android | **魔改锁定版 FlClash v5.4**（基于 `chen08209/FlClash v0.9.4`）：单页平铺节点 + 长按/右键多选节点一键自动测速 + Antigravity / Gemini / ChatGPT / Claude 四大 AI 专属自动分流（避开易风控地区）+ **App 内置只增不减封禁网址（Cold-Turkey 风格）** + 零死锁 `fake-ip` 国内直连 / 海外 Cloudflare Family 实时过滤 |
| [`guard-system/mac-vision-guard/`](guard-system/mac-vision-guard/) | macOS (Apple Silicon) | **Mac 本地离线 AI 视觉守护 (`GuardVision.app`)**：不禁止电脑开小窗；仅在前台为浏览器/播放器时抓取该活动窗口，结合 `64×48` 动态视频差分与本地 LiteRT 推理（M 芯片实测单帧 **46ms**，写代码/办公时 **0% 占用**），`root:wheel` 锁定不可被标准账户删除 |
| [`guard-system/mac-gatekeeper/`](guard-system/mac-gatekeeper/) | macOS + Cloudflare Workers | **三层免密软件安装审核系统**：Layer 1 苹果公证大厂白名单秒过（含官方 Tailscale 特例）→ Layer 2 远端不可对话 AI 审核 → Layer 3 朋友手机 `ntfy` 通知栏一键同意（零 VPN、零实名、零费用），配合静默常驻菜单栏的原生 Swift `安装助手.app` |
| [`guard-system/docs/`](guard-system/docs/) | Docs | 施工总图纸、朋友监督者交接 SOP、架构演进交接文档 [`HANDOFF.md`](guard-system/HANDOFF.md) |

---

## 🚀 Quick Start / 快速上手提示

1. **AI Model Weight（离线视觉模型）**：
   Due to GitHub file size practices, `nsfw.tflite` (Yahoo OpenNSFW ResNet-50, `FLOAT32 [1,224,224,3]` BGR mean `[104,117,123]`, output `[1,2]`) is not committed. Place it at:
   - Android: `guard-system/android-guard/app/src/main/assets/nsfw.tflite`
   - macOS: `guard-system/mac-vision-guard/nsfw.tflite`
2. **Android Build**：
   Configure your own signing keystore in `app/build.gradle.kts`, run `./gradlew assembleRelease`, and activate Device Owner via ADB on a clean user profile (`dpm set-device-owner com.bulldog.guard/.AdminReceiver`).
3. **FlClash Locked Fork**：
   Clone `chen08209/FlClash` (v0.9.4), copy files from `guard-system/flclash-patches/` into `lib/`, replace `kDefaultAirportUrl` with your own subscription URL (or leave empty to import in-app), and build for macOS / Android.
4. **Mac Gatekeeper + Vision Guard**：
   Deploy `guard-system/mac-gatekeeper/worker/worker.js` to Cloudflare Workers (free tier, 100k req/day), bind KV `APPROVAL_KV`, and install `GuardVision.app` under `/Applications` owned by `root:wheel`.

---

## 🤝 Call for Contributors / 诚邀开源社区大神共建！

I am not a professional software engineer — I built this whole system iteratively through real daily battles with bypasses and friction. **The architecture and edge cases are battle-tested, and now we'd love developers to help turn it into a clean, one-click open-source ecosystem for everyone who needs it!**

👉 See [**`CONTRIBUTING.md`**](CONTRIBUTING.md) for our roadmap and **Good First Issues** (Windows Vision Guard, Apple CoreML ANE native acceleration, GitHub Actions auto-builds, lighter/newer vision models, iOS/Linux support).

---

## 📜 Evolution History / 历史版本
- **v1** (`mac/`, `android/`, `config/`): Early Clash Verge + ECDSA hardware-key signature prototype.
- **v3 / `guard-system/` (Current Main)**: Full offline AI vision on both Android & macOS, locked FlClash v5.4 with multi-select / 4-AI routing / Cold-Turkey append-only blocker, and zero-VPN `ntfy` friend approval.

## License
MIT — free forever for anyone fighting for self-control.
