package com.bulldog.guard

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.TextView
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.ceil

/**
 * 精准无障碍守护 + 纯离线本地 AI 视觉鉴黄服务 v3.1（仿 Bulldog 三级渐进拦截）
 *
 * 三级渐进机制（全英文极简浮窗，旁人看到也完全不尴尬）：
 *  - 第 1 次命中：顶部弹出黄色浮窗 [ Caution ]
 *  - 第 2 次命中：顶部弹出红色浮窗 [ Final Warning ]
 *  - 第 3 次命中：顶部弹出深红浮窗 [ Locked · 15m ]，立刻弹回桌面并封禁该 App 15 分钟（持久化防重启清零）
 */
class GuardAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile var instance: GuardAccessibilityService? = null

        private const val TAG = "BulldogGuardAI"
        private const val PREFS_LOCKOUT = "guard_ai_lockouts"
        private const val SCAN_INTERVAL_MS = 2200L
        private const val STRIKE_COOLDOWN_MS = 8000L
        private const val STRIKE_WINDOW_MS = 5L * 60L * 1000L
        private const val LOCKOUT_DURATION_MS = 15L * 60L * 1000L

        private const val THRESHOLD_INSTANT = 0.88f
        private const val THRESHOLD_CONFIRM = 0.78f

        private val SETTINGS_PACKAGES = setOf(
            "com.android.settings",
            "com.samsung.android.settings",
            "com.google.android.permissioncontroller",
            "com.android.permissioncontroller"
        )

        private val AI_SKIP_PACKAGES = setOf(
            "com.sec.android.app.launcher",
            "com.android.systemui",
            "com.android.settings",
            "com.samsung.android.settings",
            "com.google.android.permissioncontroller",
            "com.android.permissioncontroller",
            "com.samsung.android.dialer",
            "com.samsung.android.incallui",
            "com.samsung.android.app.contacts",
            "com.sec.android.app.clockpackage",
            "com.sec.android.app.popupcalculator",
            "com.sec.android.app.camera",
            "com.follow.clash",
            "com.tailscale.ipn",
            "com.bulldog.guard",
            "com.everaccountable.bulldog",
            "com.tencent.mm",
            "com.eg.android.AlipayGphone",
            "com.unionpay",
            "com.icbc",
            "com.chinamworld.main",
            "com.chinamworld.bocmbci",
            "com.android.bankabc",
            "cmb.pb",
            "com.samsung.android.honeyboard",
            "com.tencent.wetype",
            "com.sohu.inputmethod.sogou",
            "com.baidu.input"
        )

        private val IGNORE_WINDOW_PACKAGES = setOf(
            "com.android.systemui",
            "com.samsung.android.honeyboard",
            "com.tencent.wetype",
            "com.sohu.inputmethod.sogou",
            "com.baidu.input"
        )

        private val SETTINGS_HOME_MARKERS = listOf(
            "声音和振动", "壁纸和风格", "锁定屏幕", "连接", "显示",
            "connections", "sounds and vibration", "wallpaper and style", "lock screen"
        )

        private val SAFE_LIST_TITLES = listOf(
            "已安装的应用程序", "已安装的应用", "installed apps", "installed services"
        )

        private val PROTECTED_KEYWORDS = listOf(
            "bulldog blocker",
            "斗牛犬拦截器",
            "斗牛犬",
            "bulldog 精准无障碍守护",
            "精准无障碍守护",
            "guard",
            "flclash"
        )

        private val CONTROL_MARKERS = listOf(
            "快捷方式", "shortcut", "停止使用", "关闭", "停用", "强行停止", "卸载",
            "清除数据", "存储", "权限", "电池", "不受限制", "优化", "受限制",
            "深度休眠", "休眠", "不允许", "拒绝", "取消激活", "设备管理",
            "使用情况数据", "出现在顶部", "悬浮窗", "turn off", "disable", "force stop",
            "uninstall", "permissions", "battery", "allow", "deny", "don't allow"
        )
    }

    private data class StrikeState(var count: Int = 0, var lastStrikeAt: Long = 0L)

    private var lastBounceTime = 0L
    private var lastLockBounceTime = 0L
    @Volatile private var currentForegroundPackage: String = ""
    @Volatile private var consecutiveNsfwHits = 0

    private val strikeMap = ConcurrentHashMap<String, StrikeState>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val aiExecutor = Executors.newSingleThreadExecutor()
    private val scanInFlight = AtomicBoolean(false)
    @Volatile private var classifier: NsfwClassifier? = null
    private var scanCount = 0

    private var activeOverlayView: View? = null
    private val removeOverlayRunnable = Runnable { removeOverlayNow() }

    private val scanRunnable = object : Runnable {
        override fun run() {
            try {
                maybeTriggerAiScan()
            } finally {
                mainHandler.postDelayed(this, SCAN_INTERVAL_MS)
            }
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        aiExecutor.execute {
            try {
                classifier = NsfwClassifier(applicationContext)
            } catch (t: Throwable) {
                Log.e(TAG, "Failed to load NsfwClassifier", t)
            }
        }
        mainHandler.removeCallbacks(scanRunnable)
        mainHandler.postDelayed(scanRunnable, SCAN_INTERVAL_MS)
        Log.i(TAG, "GuardAccessibilityService v3.1 connected (3-stage AI vision active)")
    }

    override fun onDestroy() {
        instance = null
        mainHandler.removeCallbacks(scanRunnable)
        mainHandler.post { removeOverlayNow() }
        aiExecutor.execute {
            classifier?.close()
            classifier = null
        }
        aiExecutor.shutdown()
        super.onDestroy()
    }

    // ==================== 三级极简英文彩色浮窗 ====================

    private fun showOverlayBanner(bgHex: String, textHex: String, message: String, durationMs: Long) {
        mainHandler.post {
            try {
                removeOverlayNow()
                val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
                val density = resources.displayMetrics.density
                val hPad = (28 * density).toInt()
                val vPad = (14 * density).toInt()
                val radius = 24 * density

                val bg = GradientDrawable().apply {
                    setColor(Color.parseColor(bgHex))
                    cornerRadius = radius
                }

                val tv = TextView(applicationContext).apply {
                    text = message
                    setTextColor(Color.parseColor(textHex))
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
                    typeface = Typeface.DEFAULT_BOLD
                    gravity = Gravity.CENTER
                    setPadding(hPad, vPad, hPad, vPad)
                    background = bg
                    elevation = 16f
                }

                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                    y = (76 * density).toInt()
                }

                wm.addView(tv, params)
                activeOverlayView = tv
                mainHandler.removeCallbacks(removeOverlayRunnable)
                mainHandler.postDelayed(removeOverlayRunnable, durationMs)
                Log.i(TAG, "OVERLAY_SHOWN text='$message' bg=$bgHex")
            } catch (t: Throwable) {
                Log.e(TAG, "showOverlayBanner failed", t)
            }
        }
    }

    private fun removeOverlayNow() {
        val view = activeOverlayView ?: return
        activeOverlayView = null
        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            wm.removeViewImmediate(view)
        } catch (_: Throwable) {
        }
    }

    // ==================== 15 分钟应用封禁持久化 ====================

    private fun lockoutPrefs() = getSharedPreferences(PREFS_LOCKOUT, Context.MODE_PRIVATE)

    private fun getLockedUntil(pkg: String): Long = lockoutPrefs().getLong("lock_$pkg", 0L)

    private fun setLockedFor15Min(pkg: String) {
        val until = System.currentTimeMillis() + LOCKOUT_DURATION_MS
        lockoutPrefs().edit().putLong("lock_$pkg", until).apply()
        Log.w(TAG, "APP_LOCKED_15M pkg=$pkg until=$until")
    }

    private fun enforceLockoutIfNeeded(pkg: String): Boolean {
        if (pkg.isEmpty() || pkg in AI_SKIP_PACKAGES) return false
        val until = getLockedUntil(pkg)
        val now = System.currentTimeMillis()
        if (until <= now) return false

        if (now - lastLockBounceTime > 1200L) {
            lastLockBounceTime = now
            val minsLeft = ceil((until - now) / 60000.0).toInt().coerceAtLeast(1)
            mainHandler.post {
                performGlobalAction(GLOBAL_ACTION_HOME)
            }
            showOverlayBanner("#8B0000", "#FFFFFF", "Locked · ${minsLeft}m", 2600L)
        }
        return true
    }

    // ==================== 命中后触发三级升级 ====================

    private fun handleNsfwStrike(pkg: String, score: Float) {
        val now = System.currentTimeMillis()
        val state = strikeMap.getOrPut(pkg) { StrikeState() }

        // 冷却期内不重复叠层（防止 4 秒内连跳三级）
        if (now - state.lastStrikeAt < STRIKE_COOLDOWN_MS) return

        // 超过 5 分钟没有再犯，自动清零计数
        if (now - state.lastStrikeAt > STRIKE_WINDOW_MS) {
            state.count = 0
        }

        state.count += 1
        state.lastStrikeAt = now
        Log.w(TAG, "NSFW_STRIKE stage=${state.count} pkg=$pkg score=${"%.3f".format(score)}")

        when (state.count) {
            1 -> {
                // 第 1 步：黄色弹窗 Caution
                showOverlayBanner("#F5C518", "#1A1A1A", "Caution", 3200L)
            }
            2 -> {
                // 第 2 步：红色弹窗 Final Warning
                showOverlayBanner("#D93025", "#FFFFFF", "Final Warning", 3500L)
            }
            else -> {
                // 第 3 步：封禁该应用 15 分钟 + 弹回桌面
                state.count = 0
                setLockedFor15Min(pkg)
                mainHandler.post {
                    performGlobalAction(GLOBAL_ACTION_HOME)
                }
                showOverlayBanner("#8B0000", "#FFFFFF", "Locked · 15m", 3800L)
            }
        }
    }

    /**
     * 实机肉眼验证演示：依次在手机屏幕上展示 黄色(Caution) -> 红色(Final Warning) -> 深红(Locked · 15m) + 弹回桌面
     * （不真正锁死当前 App，仅用于用户现场确认视觉效果）
     */
    fun triggerThreeStageDemo() {
        Log.w(TAG, "THREE_STAGE_DEMO_START")
        showOverlayBanner("#F5C518", "#1A1A1A", "Caution", 2600L)
        mainHandler.postDelayed({
            showOverlayBanner("#D93025", "#FFFFFF", "Final Warning", 2600L)
        }, 3000L)
        mainHandler.postDelayed({
            performGlobalAction(GLOBAL_ACTION_HOME)
            showOverlayBanner("#8B0000", "#FFFFFF", "Locked · 15m", 3200L)
            Log.w(TAG, "THREE_STAGE_DEMO_DONE")
        }, 6000L)
    }

    // ==================== 定时本地 AI 截屏扫描 ====================

    private fun maybeTriggerAiScan() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val clf = classifier ?: return

        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (pm != null && !pm.isInteractive) return

        val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (km != null && km.isKeyguardLocked) return

        var fg = currentForegroundPackage
        if (fg.isEmpty()) {
            val root = rootInActiveWindow
            if (root != null) {
                fg = root.packageName?.toString() ?: ""
                @Suppress("DEPRECATION")
                root.recycle()
                if (fg.isNotEmpty() && fg !in IGNORE_WINDOW_PACKAGES) {
                    currentForegroundPackage = fg
                }
            }
        }
        if (fg.isEmpty() || fg in AI_SKIP_PACKAGES) {
            consecutiveNsfwHits = 0
            return
        }

        // 如果该 App 正处于 15 分钟封禁期，直接弹回，无需再推理
        if (enforceLockoutIfNeeded(fg)) return

        if (!scanInFlight.compareAndSet(false, true)) return

        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                aiExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(screenshot: ScreenshotResult) {
                        var softBitmap: Bitmap? = null
                        val startMs = SystemClock.elapsedRealtime()
                        try {
                            val hwBuffer = screenshot.hardwareBuffer
                            val colorSpace = screenshot.colorSpace
                            val hwBitmap = try {
                                Bitmap.wrapHardwareBuffer(hwBuffer, colorSpace)
                            } finally {
                                hwBuffer.close()
                            }
                            if (hwBitmap != null) {
                                try {
                                    softBitmap = hwBitmap.copy(Bitmap.Config.ARGB_8888, false)
                                } finally {
                                    hwBitmap.recycle()
                                }
                            }
                            val bmp = softBitmap ?: return
                            val score = clf.classify(bmp)
                            val costMs = SystemClock.elapsedRealtime() - startMs
                            scanCount++

                            if (scanCount <= 5 || score >= 0.45f || scanCount % 15 == 0) {
                                Log.i(
                                    TAG,
                                    "SCAN #$scanCount pkg=$fg score=${"%.3f".format(score)} cost=${costMs}ms"
                                )
                            }

                            val triggered = if (score >= THRESHOLD_INSTANT) {
                                true
                            } else if (score >= THRESHOLD_CONFIRM) {
                                consecutiveNsfwHits++
                                consecutiveNsfwHits >= 2
                            } else {
                                consecutiveNsfwHits = 0
                                false
                            }

                            if (triggered) {
                                consecutiveNsfwHits = 0
                                handleNsfwStrike(fg, score)
                            }
                        } catch (t: Throwable) {
                            Log.e(TAG, "AI scan inference error", t)
                        } finally {
                            softBitmap?.let { if (!it.isRecycled) it.recycle() }
                            scanInFlight.set(false)
                        }
                    }

                    override fun onFailure(errorCode: Int) {
                        if (scanCount < 5) {
                            Log.w(TAG, "takeScreenshot failed code=$errorCode pkg=$fg")
                        }
                        scanInFlight.set(false)
                    }
                }
            )
        } catch (t: Throwable) {
            Log.e(TAG, "takeScreenshot threw", t)
            scanInFlight.set(false)
        }
    }

    // ==================== 窗口监听 + 设置页防篡改 ====================

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val pkg = event.packageName?.toString() ?: return

        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            pkg !in IGNORE_WINDOW_PACKAGES
        ) {
            if (currentForegroundPackage != pkg) {
                currentForegroundPackage = pkg
                consecutiveNsfwHits = 0
            }
            // 一进入处于 15 分钟封禁期的应用，毫秒级弹回桌面！
            if (enforceLockoutIfNeeded(pkg)) return
        }

        // 模块 1.5：双 VPN 白名单（仅放行 FlClash 与 Tailscale 的系统 VPN 授权框，其他任何 VPN 秒弹回）
        if (pkg == "com.android.vpndialogs") {
            val root = rootInActiveWindow ?: return
            try {
                val texts = mutableListOf<String>()
                fun collect(n: AccessibilityNodeInfo?, d: Int) {
                    if (n == null || d > 10) return
                    n.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { texts.add(it.lowercase()) }
                    n.contentDescription?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { texts.add(it.lowercase()) }
                    for (i in 0 until n.childCount) {
                        val c = n.getChild(i)
                        collect(c, d + 1)
                        @Suppress("DEPRECATION")
                        c?.recycle()
                    }
                }
                collect(root, 0)
                val joined = texts.joinToString(" ")
                val allowed = joined.contains("flclash") || joined.contains("tailscale")
                if (!allowed && texts.isNotEmpty()) {
                    val now = System.currentTimeMillis()
                    if (now - lastBounceTime > 250) {
                        lastBounceTime = now
                        Log.w(TAG, "BLOCKED_UNAUTHORIZED_VPN text=$joined")
                        performGlobalAction(GLOBAL_ACTION_HOME)
                        showOverlayBanner("#8B0000", "#FFFFFF", "Restricted", 2200L)
                    }
                }
            } finally {
                @Suppress("DEPRECATION")
                root.recycle()
            }
            return
        }

        if (pkg !in SETTINGS_PACKAGES) return

        val clsName = event.className?.toString()?.lowercase() ?: ""
        if (clsName.contains("homepage") || clsName.contains("search")) return

        val root = rootInActiveWindow ?: return
        try {
            if (shouldBounce(root)) {
                val now = System.currentTimeMillis()
                if (now - lastBounceTime > 250) {
                    lastBounceTime = now
                    performGlobalAction(GLOBAL_ACTION_HOME)
                }
            }
        } finally {
            @Suppress("DEPRECATION")
            root.recycle()
        }
    }

    private fun shouldBounce(root: AccessibilityNodeInfo): Boolean {
        val allTexts = mutableListOf<String>()
        var hasInteractiveToggle = false
        var hasSearchBox = false

        fun traverse(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 14) return
            val cls = node.className?.toString()?.lowercase() ?: ""
            if (cls.contains("switch") || cls.contains("checkbox") || cls.contains("radiobutton") || node.isCheckable) {
                hasInteractiveToggle = true
            }
            if (cls.contains("edittext") || cls.contains("searchview")) {
                hasSearchBox = true
            }
            node.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { allTexts.add(it.lowercase()) }
            node.contentDescription?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { allTexts.add(it.lowercase()) }

            for (i in 0 until node.childCount) {
                val child = node.getChild(i)
                traverse(child, depth + 1)
                @Suppress("DEPRECATION")
                child?.recycle()
            }
        }

        traverse(root, 0)
        if (allTexts.isEmpty()) return false

        val joined = allTexts.joinToString(" | ")

        if (hasSearchBox || joined.contains("最近搜索") || joined.contains("recent searches") || joined.contains("搜索设置")) {
            return false
        }
        if (SETTINGS_HOME_MARKERS.count { joined.contains(it) } >= 2) return false
        if (!hasInteractiveToggle && SAFE_LIST_TITLES.any { joined.contains(it) }) return false

        val filtered = allTexts.filterNot {
            it.contains("归贵组织") || it.contains("管理") || it.contains("managed by") || it.contains("organization")
        }
        val hitsProtected = PROTECTED_KEYWORDS.any { kw ->
            filtered.any { txt -> txt.contains(kw) }
        }
        if (!hitsProtected) return false

        return hasInteractiveToggle || CONTROL_MARKERS.any { joined.contains(it) }
    }

    override fun onInterrupt() {}
}
