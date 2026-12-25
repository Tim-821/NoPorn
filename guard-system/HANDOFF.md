# Guard System — Full Architecture & Status (v5.4 / Guard v3.5 / Mac Vision Guard)

End-to-end enforceable anti-porn / self-control system across Samsung S23 Ultra (Android 16) + Apple Silicon macOS (standard user + friend-held admin). Preserves domestic China apps at full native speed, Tailscale (home Immich), and daily productivity.

## Components
1. **`android-guard/` (`Guard v3.5`, `com.bulldog.guard`, Device Owner, no launcher icon)**:
   - Offline ResNet-50 TFLite (`nsfw.tflite`, Yahoo OpenNSFW, omitted from repo for size).
   - 4-layer anti-bypass: Android system Split-Screen (`TYPE_SPLIT_SCREEN_DIVIDER`) & PiP blocker (zero Chrome menu false triggers), exact active-window bounds cropping, 64x96 localized motion-region diff cropping (catches embedded mini-videos), static suspicious center crop.
   - Discreet 3-stage English pill overlays (`Caution` -> `Final Warning` -> `Locked · 15m` persistent lockout).
   - Dual-VPN dialog whitelist (FlClash + Tailscale only).
2. **`flclash-patches/` (`FlClash v5.4` over `chen08209/FlClash v0.9.4`)**:
   - Single flat node grid (`节点`), multi-select nodes -> one-tap `⚡自选最快` (`url-test` with `lazy: false`).
   - Built-in 4-AI auto-routing panel (`Antigravity`, `Gemini`, `ChatGPT`, `Claude` — default US/JP/TW native pool, zero HK IP).
   - Built-in Cold-Turkey-style append-only URL/domain blocker (`🚫 封禁网站`, no delete button, pre-seeded `whos.tv`, instant local reload via `force: true`).
   - Deadlock-free `fake-ip` DNS: domestic 5ms direct (`223.5.5.5` / `119.29.29.29`), overseas live auto-updating Cloudflare Family (`https://1.1.1.3/dns-query#节点` + `tls://1.1.1.3#节点` + `tls://1.0.0.3#节点`) + 38 core adult keywords + `GEOSITE,category-porn,REJECT`.
   - Silent boot (`silentLaunch: true`) + auto-update popup disabled + real-time subscription traffic bar.
3. **`mac-vision-guard/` (`Mac Vision Guard`)**:
   - Native Swift `GuardVision.app` (`--daemon` launchd root process for clean macOS Screen Recording TCC) + Python LiteRT (`nsfw.tflite`, ~46ms/frame on Apple Silicon).
   - Never bans small windows; monitors ONLY frontmost browser/video player windows (zero CPU/capture on coding/office apps) with window crop + localized motion-region diff + 3-stage discreet macOS HUD + 15m hide-lockout.
4. **`mac-gatekeeper/`**:
   - 3-layer install review (`safe-install.py` + silent-boot `InstallerApp.swift` + Cloudflare Worker with zero-VPN `ntfy` one-tap friend approval & append-only `/report` + `/blocklist.txt`).
