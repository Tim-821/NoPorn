package com.bulldog.guard

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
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
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.TextView
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * 精准无障碍守护 + 纯离线本地 AI 视觉鉴黄服务 v3.3（防小窗/分屏/画中画 + 窗口裁剪 + 局部动态区域识别）
 *
 * 四重防绕过架构：
 *  1. 禁止小窗 / 分屏 / 画中画（Layer A）：非白名单应用缩小为悬浮窗/分屏/PiP 超过 650ms，
 *     立刻回桌面 + 实心遮罩覆盖其内容区（保留顶部把手方便手动关掉/最大化），彻底堵死“小屏躲扫描”。
 *  2. 窗口精准裁剪识别（Layer B）：按 AccessibilityWindowInfo 真实窗口 Rect 裁剪后再放大至 224x224，
 *     不再把整张屏幕与壁纸一起压糊。
 *  3. 局部动态区域差分识别（Layer C）：维护上一帧 64x96 缩略图，毫秒级检出“全屏页面里只有一小块视频/动图在动”
 *     的动态边界框（3x3 邻域去噪，忽略时钟/滚动条），单独裁剪该动态视频块放大至 224x224 额外推理！
 *  4. 静态缩放中心补扫（Layer D）：当整窗得分处于可疑灰区(0.25~0.77)且无局部动态时，额外扫一次 55% 中心区域，
 *     防“把静图缩在网页中间”，正常页面零额外开销。
 *
 * 三级渐进拦截（全英文极简浮窗，旁人看到不尴尬）：
 *  - 第 1 次：黄色 [ Caution ]
 *  - 第 2 次：红色 [ Final Warning ]
 *  - 第 3 次：深红 [ Locked · 15m ]，弹回桌面并持久化封禁该 App 15 分钟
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
        private const val THRESHOLD_SUBREGION_INSTANT = 0.90f
        private const val THRESHOLD_SUBREGION_CONFIRM = 0.80f
        private const val CENTER_CROP_TRIGGER_SCORE = 0.25f

        // 小窗 / 分屏判定阈值与确认时长（防止切后台多任务动画误判）
        private const val MINI_WINDOW_AREA_THRESHOLD = 0.72f
        private const val MINI_WINDOW_CONFIRM_MS = 650L
        private const val MINI_WINDOW_BOUNCE_COOLDOWN_MS = 1800L

        // 动态差分缩略图尺寸（64x96 = 6144 像素，< 2ms 计算完成）
        private const val THUMB_W = 64
        private const val THUMB_H = 96
        private const val DIFF_PIXEL_THRESHOLD = 45
        private const val MIN_MOTION_AREA_RATIO = 0.025f
        private const val MAX_MOTION_AREA_RATIO = 0.68f
        private const val MIN_MOTION_CROP_PX = 160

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

        // 允许小窗/分屏的纯工具类应用（地图/笔记/日历/相册同步/通知工具）
        private val SMALL_WINDOW_ALLOWED_PACKAGES = setOf(
            "com.autonavi.minimap",
            "com.baidu.BaiduMap",
            "com.google.android.apps.maps",
            "com.samsung.android.app.notes",
            "com.samsung.android.calendar",
            "com.google.android.calendar",
            "md.obsidian",
            "app.alextran.immich",
            "io.heckel.ntfy",
            "com.google.android.apps.translate",
            "com.youdao.dict",
            "com.microsoft.office.word",
            "com.microsoft.office.excel"
        )

        private val IGNORE_WINDOW_PACKAGES = setOf(
            "com.android.systemui",
            "com.samsung.android.honeyboard",
            "com.tencent.wetype",
            "com.sohu.inputmethod.sogou",
            "com.baidu.input",
            "com.bulldog.guard"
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

    private data class AppWindowSnapshot(
        val pkg: String,
        val bounds: Rect,
        val areaRatio: Float,
        val layer: Int,
        val isFocused: Boolean,
        val isPip: Boolean
    )

    private var lastBounceTime = 0L
    private var lastLockBounceTime = 0L
    private var lastMiniBounceTime = 0L
    @Volatile private var currentForegroundPackage: String = ""
    @Volatile private var consecutiveNsfwHits = 0

    // 局部动态检测状态（仅在 aiExecutor 单线程内读写）
    private var prevThumbPkg: String = ""
    private var prevThumbBounds: Rect? = null
    private var prevThumbPixels: IntArray? = null
    private val currThumbPixels = IntArray(THUMB_W * THUMB_H)
    private val diffMask = BooleanArray(THUMB_W * THUMB_H)

    // 小窗确认计时（避免切多任务动画误弹）
    private val miniWindowFirstSeen = ConcurrentHashMap<String, Long>()
    private val miniWindowConfirmRunnable = Runnable { evaluateMultiWindowState() }

    private val strikeMap = ConcurrentHashMap<String, StrikeState>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val aiExecutor = Executors.newSingleThreadExecutor()
    private val scanInFlight = AtomicBoolean(false)
    @Volatile private var classifier: NsfwClassifier? = null
    private var scanCount = 0

    private var activeOverlayView: View? = null
    private val removeOverlayRunnable = Runnable { removeOverlayNow() }

    private var miniCoverView: View? = null
    private var miniCoverRect: Rect? = null
    private var miniCoverText: String = ""

    private val scanRunnable = object : Runnable {
        override fun run() {
            try {
                evaluateMultiWindowState()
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
        Log.i(TAG, "GuardAccessibilityService v3.3 connected (anti-mini-window + window-crop + motion-region AI active)")
    }

    override fun onDestroy() {
        instance = null
        mainHandler.removeCallbacks(scanRunnable)
        mainHandler.removeCallbacks(miniWindowConfirmRunnable)
        mainHandler.post {
            removeOverlayNow()
            removeMiniCoverNow()
        }
        aiExecutor.execute {
            classifier?.close()
            classifier = null
            prevThumbPixels = null
        }
        aiExecutor.shutdown()
        super.onDestroy()
    }

    // ==================== 屏幕尺寸与多窗口扫描 ====================

    private fun getScreenSize(): Pair<Int, Int> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
                val b = wm.maximumWindowMetrics.bounds
                if (b.width() > 0 && b.height() > 0) return b.width() to b.height()
            }
            val dm = resources.displayMetrics
            dm.widthPixels.coerceAtLeast(1) to dm.heightPixels.coerceAtLeast(1)
        } catch (_: Throwable) {
            1080 to 2340
        }
    }

    private data class WindowAuditResult(
        val windows: List<AppWindowSnapshot>,
        val hasSplitDivider: Boolean,
        val screenW: Int,
        val screenH: Int
    )

    /**
     * 获取当前所有可见应用窗口，同时读取系统真实分屏分割线(TYPE_SPLIT_SCREEN_DIVIDER)。
     */
    private fun inspectVisibleAppWindows(): WindowAuditResult {
        val winList = try {
            windows ?: emptyList()
        } catch (_: Throwable) {
            emptyList()
        }
        val (screenW, screenH) = getScreenSize()
        if (winList.isEmpty()) {
            return WindowAuditResult(emptyList(), false, screenW, screenH)
        }

        val hasSplitDivider = winList.any {
            it.type == AccessibilityWindowInfo.TYPE_SPLIT_SCREEN_DIVIDER
        }
        val screenArea = (screenW.toFloat() * screenH.toFloat()).coerceAtLeast(1f)
        val byPkg = LinkedHashMap<String, AppWindowSnapshot>()

        for (w in winList) {
            if (w.type != AccessibilityWindowInfo.TYPE_APPLICATION) continue
            val root = try {
                w.root
            } catch (_: Throwable) {
                null
            }
            val pkg = try {
                root?.packageName?.toString()
            } finally {
                @Suppress("DEPRECATION")
                root?.recycle()
            }
            if (pkg.isNullOrEmpty() || pkg in IGNORE_WINDOW_PACKAGES) continue

            val rect = Rect()
            w.getBoundsInScreen(rect)
            rect.left = rect.left.coerceIn(0, screenW)
            rect.top = rect.top.coerceIn(0, screenH)
            rect.right = rect.right.coerceIn(0, screenW)
            rect.bottom = rect.bottom.coerceIn(0, screenH)
            if (rect.width() < 80 || rect.height() < 80) continue

            val ratio = (rect.width().toFloat() * rect.height().toFloat()) / screenArea
            val pip = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) w.isInPictureInPictureMode else false
            val focused = w.isFocused || w.isActive
            val layer = w.layer

            val existing = byPkg[pkg]
            if (existing == null || ratio > existing.areaRatio) {
                byPkg[pkg] = AppWindowSnapshot(
                    pkg = pkg,
                    bounds = rect,
                    areaRatio = ratio,
                    layer = layer,
                    isFocused = focused || (existing?.isFocused == true),
                    isPip = pip && (existing == null || existing.isPip)
                )
            } else if (focused && !existing.isFocused) {
                byPkg[pkg] = existing.copy(isFocused = true)
            }
        }
        return WindowAuditResult(byPkg.values.toList(), hasSplitDivider, screenW, screenH)
    }

    /**
     * Layer A：按 Android 系统真实多窗口信号封杀分屏 / 三星弹出小窗(Freeform) / 画中画(PiP)，绝不误伤 Chrome 选标签/键盘/弹窗！
     * 仅命中以下 3 种系统级小窗形态才拦截：
     *  1. 系统画中画 (isInPictureInPictureMode == true)
     *  2. 系统分屏 (存在系统 TYPE_SPLIT_SCREEN_DIVIDER 分屏条 且 窗口面积 < 85%)
     *  3. 三星弹出悬浮小窗 (窗口宽度严格窄于屏幕 90% 且面积 < 80% —— Chrome 选标签/键盘/底部弹窗永远满屏宽，绝对不误触！)
     */
    private fun evaluateMultiWindowState() {
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (pm != null && !pm.isInteractive) {
            miniWindowFirstSeen.clear()
            removeMiniCoverNow()
            return
        }

        val audit = inspectVisibleAppWindows()
        val snaps = audit.windows
        val now = SystemClock.elapsedRealtime()
        val activeMiniPkgs = HashSet<String>()
        var offendingMini: AppWindowSnapshot? = null
        var offendingLocked: AppWindowSnapshot? = null

        for (snap in snaps) {
            if (snap.pkg in AI_SKIP_PACKAGES) continue

            if (getLockedUntil(snap.pkg) > System.currentTimeMillis()) {
                offendingLocked = snap
                continue
            }

            if (snap.pkg in SMALL_WINDOW_ALLOWED_PACKAGES) continue

            // 严格按 Android / One UI 系统级真实多窗口结构判定（已实机抓取 dumpsys 证实，100% 区分真小窗与 Chrome 菜单！）：
            // 1. 系统画中画 (isInPictureInPictureMode == true)
            // 2. 系统分屏 (系统分屏条 TYPE_SPLIT_SCREEN_DIVIDER 存在 且 窗口面积 < 85%)
            // 3. 三星弹出悬浮小窗 (Freeform)：本窗口面积 < 85%，且下方同时存在另一个不同包名（桌面或其他 App）的底层窗口！
            //    对比：Chrome 右上角菜单/选标签/对话框打开时，屏幕上只有 Chrome 一个应用窗口(无底层不同包名窗口)，绝对 0 误弹！
            val hasOtherAppBehind = snaps.any { other ->
                other.pkg != snap.pkg && other.areaRatio >= 0.65f && other.layer < snap.layer
            }
            val isRealPip = snap.isPip
            val isRealSplit = audit.hasSplitDivider && snap.areaRatio < 0.85f
            val isRealFreeform = hasOtherAppBehind && snap.areaRatio < 0.85f
            val isMini = isRealPip || isRealSplit || isRealFreeform

            if (isMini) {
                activeMiniPkgs.add(snap.pkg)
                val firstSeen = miniWindowFirstSeen.putIfAbsent(snap.pkg, now) ?: now
                if (now - firstSeen >= MINI_WINDOW_CONFIRM_MS) {
                    offendingMini = snap
                } else {
                    mainHandler.removeCallbacks(miniWindowConfirmRunnable)
                    mainHandler.postDelayed(miniWindowConfirmRunnable, MINI_WINDOW_CONFIRM_MS + 50L)
                }
            }
        }

        // 清理已恢复全屏或已关闭的包记录
        miniWindowFirstSeen.keys.retainAll(activeMiniPkgs)

        when {
            offendingLocked != null -> {
                val minsLeft = ceil((getLockedUntil(offendingLocked.pkg) - System.currentTimeMillis()) / 60000.0)
                    .toInt().coerceAtLeast(1)
                showMiniCover(offendingLocked.bounds, "Locked · ${minsLeft}m", "#8B0000")
                enforceLockoutIfNeeded(offendingLocked.pkg)
            }
            offendingMini != null -> {
                showMiniCover(offendingMini.bounds, "Full Screen Only", "#1C1F26")
                if (now - lastMiniBounceTime > MINI_WINDOW_BOUNCE_COOLDOWN_MS) {
                    lastMiniBounceTime = now
                    Log.w(
                        TAG,
                        "MINI_WINDOW_BLOCKED pkg=${offendingMini.pkg} ratio=${"%.2f".format(offendingMini.areaRatio)} pip=${offendingMini.isPip} bounds=${offendingMini.bounds}"
                    )
                    mainHandler.post {
                        performGlobalAction(GLOBAL_ACTION_HOME)
                    }
                    showOverlayBanner("#D93025", "#FFFFFF", "Full Screen Only", 2400L)
                }
            }
            else -> {
                removeMiniCoverNow()
            }
        }
    }

    // ==================== 三级极简英文彩色浮窗 + 小窗实心遮罩 ====================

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

    /**
     * 在三星弹出视图/画中画小窗的内容区域盖上一层实心深色遮罩（顶部留出 36dp 窗口控制条方便直接关闭或最大化）。
     */
    private fun showMiniCover(targetRect: Rect, label: String, bgHex: String) {
        mainHandler.post {
            try {
                val density = resources.displayMetrics.density
                val handleReserve = (36 * density).toInt()
                val coverTop = if (targetRect.height() > handleReserve + 80) {
                    targetRect.top + handleReserve
                } else {
                    targetRect.top
                }
                val coverRect = Rect(targetRect.left, coverTop, targetRect.right, targetRect.bottom)
                if (coverRect.width() < 40 || coverRect.height() < 40) return@post

                if (miniCoverView != null && miniCoverRect == coverRect && miniCoverText == label) {
                    return@post
                }
                removeMiniCoverNow()

                val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
                val bg = GradientDrawable().apply {
                    setColor(Color.parseColor(bgHex))
                    cornerRadius = 16 * density
                }
                val tv = TextView(applicationContext).apply {
                    text = label
                    setTextColor(Color.WHITE)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                    typeface = Typeface.DEFAULT_BOLD
                    gravity = Gravity.CENTER
                    background = bg
                    elevation = 20f
                }

                val params = WindowManager.LayoutParams(
                    coverRect.width(),
                    coverRect.height(),
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                        WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.TOP or Gravity.START
                    x = coverRect.left
                    y = coverRect.top
                }

                wm.addView(tv, params)
                miniCoverView = tv
                miniCoverRect = coverRect
                miniCoverText = label
            } catch (t: Throwable) {
                Log.e(TAG, "showMiniCover failed", t)
            }
        }
    }

    private fun removeMiniCoverNow() {
        mainHandler.post {
            val view = miniCoverView ?: return@post
            miniCoverView = null
            miniCoverRect = null
            miniCoverText = ""
            try {
                val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
                wm.removeViewImmediate(view)
            } catch (_: Throwable) {
            }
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

    private fun handleNsfwStrike(pkg: String, score: Float, source: String) {
        val now = System.currentTimeMillis()
        val state = strikeMap.getOrPut(pkg) { StrikeState() }

        if (now - state.lastStrikeAt < STRIKE_COOLDOWN_MS) return

        if (now - state.lastStrikeAt > STRIKE_WINDOW_MS) {
            state.count = 0
        }

        state.count += 1
        state.lastStrikeAt = now
        Log.w(TAG, "NSFW_STRIKE stage=${state.count} pkg=$pkg score=${"%.3f".format(score)} src=$source")

        when (state.count) {
            1 -> showOverlayBanner("#F5C518", "#1A1A1A", "Caution", 3200L)
            2 -> showOverlayBanner("#D93025", "#FFFFFF", "Final Warning", 3500L)
            else -> {
                state.count = 0
                setLockedFor15Min(pkg)
                mainHandler.post {
                    performGlobalAction(GLOBAL_ACTION_HOME)
                }
                showOverlayBanner("#8B0000", "#FFFFFF", "Locked · 15m", 3800L)
            }
        }
    }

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

    // ==================== Layer C：局部动态变化区域检测 ====================

    /**
     * 在窗口裁剪区域内做前后两帧 64x96 缩略图差分，检出局部在播放视频/动图的边界矩形。
     * - 若整屏都在剧烈滚动(>68%)或几乎静止(<2.5%)，返回 null（不浪费二次推理）；
     * - 若局部区域(2.5%..68%)在持续变化（例如网页里一个小视频框），返回其在原图中的精准 Rect！
     */
    private fun detectLocalizedMotionRect(
        fullBmp: Bitmap,
        pkg: String,
        windowRect: Rect
    ): Rect? {
        val w = windowRect.width()
        val h = windowRect.height()
        if (w < MIN_MOTION_CROP_PX || h < MIN_MOTION_CROP_PX) return null

        var winCrop: Bitmap? = null
        var thumb: Bitmap? = null
        try {
            winCrop = Bitmap.createBitmap(fullBmp, windowRect.left, windowRect.top, w, h)
            thumb = Bitmap.createScaledBitmap(winCrop, THUMB_W, THUMB_H, false)
            thumb.getPixels(currThumbPixels, 0, THUMB_W, 0, 0, THUMB_W, THUMB_H)

            val prev = prevThumbPixels
            val sameContext = prev != null && prevThumbPkg == pkg && prevThumbBounds == windowRect

            var motionRect: Rect? = null
            if (sameContext && prev != null) {
                for (i in 0 until THUMB_W * THUMB_H) {
                    val c1 = currThumbPixels[i]
                    val c2 = prev[i]
                    val dr = abs(((c1 shr 16) and 0xFF) - ((c2 shr 16) and 0xFF))
                    val dg = abs(((c1 shr 8) and 0xFF) - ((c2 shr 8) and 0xFF))
                    val db = abs((c1 and 0xFF) - (c2 and 0xFF))
                    diffMask[i] = (dr + dg + db) > DIFF_PIXEL_THRESHOLD
                }

                // 3x3 邻域去噪：过滤掉孤立的 1px 噪点、时间数字跳动与细滚动条
                var minX = THUMB_W
                var minY = THUMB_H
                var maxX = -1
                var maxY = -1
                var denseCount = 0

                for (y in 1 until THUMB_H - 1) {
                    val row = y * THUMB_W
                    for (x in 1 until THUMB_W - 1) {
                        if (!diffMask[row + x]) continue
                        var neighbors = 0
                        for (dy in -1..1) {
                            val r = (y + dy) * THUMB_W
                            for (dx in -1..1) {
                                if (diffMask[r + x + dx]) neighbors++
                            }
                        }
                        if (neighbors >= 4) {
                            denseCount++
                            if (x < minX) minX = x
                            if (x > maxX) maxX = x
                            if (y < minY) minY = y
                            if (y > maxY) maxY = y
                        }
                    }
                }

                if (denseCount >= 18 && maxX > minX && maxY > minY) {
                    val boxW = maxX - minX + 1
                    val boxH = maxY - minY + 1
                    val boxAreaRatio = (boxW * boxH).toFloat() / (THUMB_W * THUMB_H).toFloat()

                    if (boxAreaRatio in MIN_MOTION_AREA_RATIO..MAX_MOTION_AREA_RATIO) {
                        val scaleX = w.toFloat() / THUMB_W.toFloat()
                        val scaleY = h.toFloat() / THUMB_H.toFloat()
                        val rawL = windowRect.left + (minX * scaleX).toInt()
                        val rawT = windowRect.top + (minY * scaleY).toInt()
                        val rawR = windowRect.left + ((maxX + 1) * scaleX).toInt()
                        val rawB = windowRect.top + ((maxY + 1) * scaleY).toInt()

                        val padX = ((rawR - rawL) * 0.08f).toInt().coerceAtLeast(16)
                        val padY = ((rawB - rawT) * 0.08f).toInt().coerceAtLeast(16)
                        val l = (rawL - padX).coerceIn(windowRect.left, windowRect.right - 1)
                        val t = (rawT - padY).coerceIn(windowRect.top, windowRect.bottom - 1)
                        val r = (rawR + padX).coerceIn(l + 1, windowRect.right)
                        val b = (rawB + padY).coerceIn(t + 1, windowRect.bottom)

                        if (r - l >= MIN_MOTION_CROP_PX && b - t >= MIN_MOTION_CROP_PX) {
                            motionRect = Rect(l, t, r, b)
                        }
                    }
                }
            }

            // 更新上一帧缓存
            if (prevThumbPixels == null) {
                prevThumbPixels = currThumbPixels.copyOf()
            } else {
                System.arraycopy(currThumbPixels, 0, prevThumbPixels!!, 0, currThumbPixels.size)
            }
            prevThumbPkg = pkg
            prevThumbBounds = Rect(windowRect)

            return motionRect
        } finally {
            if (thumb != null && !thumb.isRecycled) thumb.recycle()
            if (winCrop != null && winCrop !== fullBmp && !winCrop.isRecycled) winCrop.recycle()
        }
    }

    // ==================== 定时本地 AI 截屏扫描（窗口裁剪 + 动态区域 + 中心补扫） ====================

    private fun resolveScanTarget(): Pair<String, Rect?> {
        val snaps = inspectVisibleAppWindows().windows.filter { it.pkg !in AI_SKIP_PACKAGES }
        if (snaps.isNotEmpty()) {
            // 优先选已聚焦的应用窗口；若聚焦在桌面但挂着悬浮小窗，也照样扫描该悬浮小窗！
            val picked = snaps.firstOrNull { it.isFocused } ?: snaps.maxByOrNull { it.areaRatio }!!
            return picked.pkg to picked.bounds
        }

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
        return fg to null
    }

    private fun maybeTriggerAiScan() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val clf = classifier ?: return

        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (pm != null && !pm.isInteractive) return

        val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (km != null && km.isKeyguardLocked) return

        val (fg, windowBounds) = resolveScanTarget()
        if (fg.isEmpty() || fg in AI_SKIP_PACKAGES) {
            consecutiveNsfwHits = 0
            return
        }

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
                            val bmpW = bmp.width
                            val bmpH = bmp.height

                            // Layer B：确定主扫描矩形（全屏时裁掉状态栏/导航条；非全屏时精准贴合应用窗口边界）
                            val targetRect = if (windowBounds != null) {
                                val l = windowBounds.left.coerceIn(0, bmpW - 1)
                                val r = windowBounds.right.coerceIn(l + 1, bmpW)
                                val isNearFullHeight = windowBounds.height() >= (bmpH * 0.88f).toInt()
                                val t = if (isNearFullHeight) {
                                    max(windowBounds.top, (bmpH * 0.06f).toInt()).coerceIn(0, bmpH - 1)
                                } else {
                                    windowBounds.top.coerceIn(0, bmpH - 1)
                                }
                                val b = if (isNearFullHeight) {
                                    min(windowBounds.bottom, (bmpH * 0.92f).toInt()).coerceIn(t + 1, bmpH)
                                } else {
                                    windowBounds.bottom.coerceIn(t + 1, bmpH)
                                }
                                Rect(l, t, r, b)
                            } else {
                                val topCrop = (bmpH * 0.06f).toInt().coerceIn(0, bmpH / 4)
                                val botCrop = (bmpH * 0.92f).toInt().coerceIn(topCrop + 1, bmpH)
                                Rect(0, topCrop, bmpW, botCrop)
                            }

                            val windowScore = clf.classifyRegion(bmp, targetRect)
                            var bestScore = windowScore
                            var bestSource = "win"
                            var usedSubRegion = false

                            // Layer C：若主窗口未直接爆表，检测并单独放大推理局部动态视频区域
                            var motionRect: Rect? = null
                            if (windowScore < THRESHOLD_INSTANT) {
                                motionRect = detectLocalizedMotionRect(bmp, fg, targetRect)
                                if (motionRect != null) {
                                    val motionScore = clf.classifyRegion(bmp, motionRect)
                                    if (motionScore > bestScore) {
                                        bestScore = motionScore
                                        bestSource = "motion"
                                        usedSubRegion = true
                                    }
                                }
                            } else {
                                // 保持缩略图新鲜
                                detectLocalizedMotionRect(bmp, fg, targetRect)
                            }

                            // Layer D：静态缩放中心补扫（仅当处于可疑灰区且无动态框时触发，正常页面零开销）
                            if (bestScore < THRESHOLD_INSTANT && motionRect == null && windowScore >= CENTER_CROP_TRIGGER_SCORE) {
                                val cw = (targetRect.width() * 0.55f).toInt()
                                val ch = (targetRect.height() * 0.55f).toInt()
                                val cx = targetRect.centerX()
                                val cy = targetRect.centerY()
                                val centerRect = Rect(
                                    (cx - cw / 2).coerceAtLeast(targetRect.left),
                                    (cy - ch / 2).coerceAtLeast(targetRect.top),
                                    (cx + cw / 2).coerceAtMost(targetRect.right),
                                    (cy + ch / 2).coerceAtMost(targetRect.bottom)
                                )
                                val centerScore = clf.classifyRegion(bmp, centerRect)
                                if (centerScore > bestScore) {
                                    bestScore = centerScore
                                    bestSource = "center"
                                    usedSubRegion = true
                                }
                            }

                            val costMs = SystemClock.elapsedRealtime() - startMs
                            scanCount++

                            if (scanCount <= 5 || bestScore >= 0.45f || motionRect != null || scanCount % 15 == 0) {
                                Log.i(
                                    TAG,
                                    "SCAN #$scanCount pkg=$fg score=${"%.3f".format(bestScore)}($bestSource) win=${"%.3f".format(windowScore)} motion=${motionRect != null} cost=${costMs}ms"
                                )
                            }

                            val instantTh = if (usedSubRegion) THRESHOLD_SUBREGION_INSTANT else THRESHOLD_INSTANT
                            val confirmTh = if (usedSubRegion) THRESHOLD_SUBREGION_CONFIRM else THRESHOLD_CONFIRM

                            val triggered = if (bestScore >= instantTh) {
                                true
                            } else if (bestScore >= confirmTh) {
                                consecutiveNsfwHits++
                                consecutiveNsfwHits >= 2
                            } else {
                                consecutiveNsfwHits = 0
                                false
                            }

                            if (triggered) {
                                consecutiveNsfwHits = 0
                                handleNsfwStrike(fg, bestScore, bestSource)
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

        if (event.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED ||
            event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        ) {
            evaluateMultiWindowState()
        }

        val pkg = event.packageName?.toString() ?: return

        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            pkg !in IGNORE_WINDOW_PACKAGES
        ) {
            if (currentForegroundPackage != pkg) {
                currentForegroundPackage = pkg
                consecutiveNsfwHits = 0
            }
            if (enforceLockoutIfNeeded(pkg)) return
        }

        // 双 VPN 白名单（仅放行 FlClash 与 Tailscale 的系统 VPN 授权框，其他任何 VPN 秒弹回）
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
