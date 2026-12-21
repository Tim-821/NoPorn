# Guard System — Handoff for the next AI

Goal: enforceable anti-porn / self-control system on Samsung S23 Ultra (Android 16) + macOS (standard user `a0000`, admin `guard`, friend holds the `guard` password). Must NOT break Chinese apps, Tailscale (home Immich), or a US job video interview (Greenheart SWT, Chrome).

## Layout
- `android-guard/` — Kotlin app `com.bulldog.guard` (Device Owner, no launcher icon). Accessibility service + offline NSFW TFLite (`open_nsfw`, assets/nsfw.tflite NOT included: add a Yahoo open_nsfw ResNet-50 tflite, input 1x224x224x3 BGR mean 104/117/123, output [1,2]). Screenshot via `takeScreenshot()`, 3-strike overlay (Caution / Final Warning / Locked 15m). VPN dialog whitelist: only FlClash + Tailscale.
- `mac-gatekeeper/` — `safe-install.py` (3-layer install review: notarized whitelist -> Cloudflare Worker + AI -> friend approval via ntfy button), `worker/` Cloudflare Worker, `native-app/` installer UI, `profiles/` SafeSearch/DoH lock mobileconfig.
- `flclash-patches/` — changed files for a locked FlClash fork (chen08209/FlClash v0.9.4): Guard rules generator, subscription usage bar, update popup disabled. `guard_locked_config.dart` holds the DNS/rules (v3 CN/foreign split).
- `docs/` — friend SOP, blueprint, sync notes.
Secrets were redacted (`YOUR-...`). Provide your own airport URL, Cloudflare IDs, ntfy topic, signing keystore.

## State
Done: phone AI guard (900+ scans, no crashes), dual-VPN whitelist, Mac gatekeeper layers 1-3 verified, FlClash v3 split built for Mac+Android.

## TODO (user's open requests)
1. **Mac websites "not found" (Safari, school sites)**: root cause found — Clash Verge (TUN, fake-ip, `ipv6:true`, DNS nameserver `8.8.8.8` first, fallback-filter) was running alongside FlClash and its Script.js keyword-REJECTs (`DOMAIN-KEYWORD,porn|av01|tube8|hitomi...`) + AdGuard sentinel `0.0.0.0` cause false kills. Clash Verge TUN/autostart was disabled in verge.yaml; its root service `clash-verge-service` still runs and `~/Library/LaunchAgents/io.github.clash-verge-rev.clash-verge-rev.plist` exists. Finish: remove Clash Verge fully, use only FlClash (system proxy on, v3 rules), verify school/Safari sites, check macOS system DNS wasn't left altered ("set system dns failed" in logs).
2. **Phone: small-window / split-screen bypass of AI scan**: currently full-screen screenshot only. Implement (a) detect freeform/PiP/split windows via `AccessibilityWindowInfo` (getWindows(), bounds) and scan each window's bounds cropped (takeScreenshot then crop), (b) optionally block freeform/multi-window for browsers via DPM/`setLockTaskPackages` or `android:resizeableActivity` policy, (c) motion-region detection: diff consecutive frames, scan only the changing rectangle (video area), upscale crop to 224.
3. Rotate Worker ntfy topics, strip debug actions (`ACTION_CLEAR_LOCKS`, `ACTION_TEST_AI_BLOCK`), friend takes custody of `guard` password + keystore + Cloudflare account, delete Clash Verge.

Build notes: Android via gradle `--offline` without proxy; FlClash Mac via `flutter assemble` (no Xcode), re-sign ad-hoc; Android FlClash via assemble AOT + swap libapp.so + apksigner with guard.jks.
