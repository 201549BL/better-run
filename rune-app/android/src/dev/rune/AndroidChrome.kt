package dev.rune

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Insets
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.text.StaticLayout
import android.text.TextPaint
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toolbar
import kotlin.math.min
import kotlin.math.roundToInt

internal enum class AndroidTab(val key: String, val title: String, val action: String) {
    HISTORY("history", "History", "openHistory"),
    RECORD("record", "Record", "openRecord"),
    ACCOUNT("account", "Account", "openAccount"),
}

internal enum class RecordingLayout(val key: String) {
    MAP("map"), DRAWER("drawer"), STATS("stats"),
}

internal data class AndroidPage(
    val tab: AndroidTab,
    val recordCanvas: Boolean,
    val detailTitle: String?,
    val detailIsReview: Boolean,
)

/** Android owns the system bars and app navigation. Rune fills the page below the toolbar. */
internal class AndroidChrome(
    context: Context,
    private val runeView: RuneView,
    onTabSelected: (AndroidTab) -> Unit,
    onBack: () -> Unit,
    onFindGps: () -> Unit,
) : LinearLayout(context) {
    private val heading = TextView(context).apply {
        textSize = 34f
        typeface = Typeface.create("sans-serif", Typeface.BOLD)
        gravity = Gravity.START or Gravity.BOTTOM
        setPaddingRelative(dp(16f), dp(8f), dp(16f), dp(10f))
        minimumHeight = dp(112f)
        if (Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true
    }
    private val toolbar = Toolbar(context).apply {
        minimumHeight = dp(56f)
        setNavigationOnClickListener { onBack() }
    }
    private val content = FrameLayout(context)
    private val mapRegion = FrameLayout(context)
    private val mapBack = ImageButton(context).apply {
        contentDescription = "Back to History"
        scaleType = ImageView.ScaleType.CENTER
        setPadding(0, 0, 0, 0)
        setOnClickListener { onTabSelected(AndroidTab.HISTORY) }
    }
    private val gpsStatus = object : TextView(context) {
        override fun getAccessibilityClassName(): CharSequence =
            if (isClickable) "android.widget.Button" else super.getAccessibilityClassName()
    }.apply {
        gravity = Gravity.CENTER
        textSize = 14f
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        minimumHeight = dp(36f)
        setPaddingRelative(dp(13f), dp(5f), dp(13f), dp(5f))
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        visibility = GONE
        setOnClickListener { onFindGps() }
    }
    private val navigation = LinearLayout(context).apply {
        gravity = Gravity.CENTER
        orientation = HORIZONTAL
        setPaddingRelative(dp(12f), dp(4f), dp(12f), dp(4f))
    }
    private val tabs = AndroidTab.entries.associateWith { tab ->
        NavigationItem(context, tab).also { item ->
            item.setOnClickListener { onTabSelected(tab) }
            navigation.addView(item, LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        }
    }
    private var page = AndroidPage(AndroidTab.RECORD, true, null, false)
    private var layout = RecordingLayout.MAP
    private var alert = ""
    private var systemInsets: WindowInsets? = null
    private var statusInset = 0
    private var navigationInset = 0
    private var isDark = false
    private var cutoutLeft = 0
    private var cutoutRight = 0

    val showsRecordingCanvas get() = page.recordCanvas && page.detailTitle == null
    val showsExpandedStats get() = showsRecordingCanvas && layout == RecordingLayout.STATS
    private val showsRecordFooter get() = showsRecordingCanvas && !showsExpandedStats

    init {
        orientation = VERTICAL
        addView(heading, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        addView(toolbar, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        addView(content, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        addView(navigation, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        content.addView(mapRegion, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.TOP))
        content.addView(runeView, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.BOTTOM))
        mapRegion.addView(mapBack, FrameLayout.LayoutParams(dp(46f), dp(46f), Gravity.TOP or Gravity.START))
        mapRegion.addView(gpsStatus, FrameLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        content.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            if (right - left != oldRight - oldLeft || bottom - top != oldBottom - oldTop) updateRecordingRegions()
        }
        setOnApplyWindowInsetsListener { _, insets ->
            systemInsets = insets
            applySystemInsets(insets)
        }
        showPage()
    }

    fun setPage(value: AndroidPage) {
        if (value == page) return
        if (value.tab != page.tab || value.recordCanvas != page.recordCanvas) layout = RecordingLayout.MAP
        page = value
        showPage()
        requestApplyInsets()
    }

    fun setRecordingLayout(value: RecordingLayout) {
        if (layout == value) return
        layout = value
        updateRecordingRegions()
    }

    fun setRecordingMap(map: View) {
        mapRegion.addView(map, 0, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    fun setGpsStatus(ready: Boolean, needsSettings: Boolean) {
        val title = when {
            needsSettings -> "Precise GPS needed"
            !ready -> "Waiting for GPS"
            else -> ""
        }
        if (gpsStatus.text.toString() == title) return
        gpsStatus.text = title
        gpsStatus.visibility = if (title.isEmpty()) GONE else VISIBLE
        gpsStatus.isClickable = needsSettings
        gpsStatus.isFocusable = needsSettings
        updateMapControls()
    }

    fun setRecordingAlert(message: String) {
        if (alert == message) return
        alert = message
        updateRecordingRegions()
    }

    fun setDark(dark: Boolean) {
        if (isDark == dark) return
        isDark = dark
        updateColors()
    }

    private fun showPage() {
        val hasDetail = page.detailTitle != null
        heading.visibility = if (!hasDetail && page.tab != AndroidTab.RECORD) VISIBLE else GONE
        heading.text = page.tab.title
        toolbar.visibility = if (hasDetail || (page.tab == AndroidTab.RECORD && !page.recordCanvas)) VISIBLE else GONE
        toolbar.title = page.detailTitle ?: page.tab.title
        toolbar.navigationContentDescription = if (page.detailIsReview) "Back to run" else "Back to History"
        navigation.visibility = if (hasDetail || showsRecordingCanvas) GONE else VISIBLE
        updateColors()
        systemInsets?.let(::applySystemInsets)
        updateRecordingRegions()
    }

    private fun updateColors() {
        val grouped = page.tab == AndroidTab.ACCOUNT && page.detailTitle == null
        val recovery = page.tab == AndroidTab.RECORD && !page.recordCanvas && page.detailTitle == null
        val backdrop = when {
            recovery && isDark -> Color.BLACK
            recovery -> Color.rgb(249, 249, 250)
            isDark -> Color.rgb(18, 18, 18)
            grouped -> Color.rgb(242, 242, 247)
            else -> Color.WHITE
        }
        val label = if (isDark) Color.WHITE else Color.rgb(27, 27, 30)
        val inactive = if (isDark) Color.rgb(190, 187, 193) else Color.rgb(74, 69, 77)
        val accent = if (isDark) Color.rgb(255, 140, 184) else Color.rgb(184, 33, 94)
        val activeSurface = if (isDark) Color.rgb(71, 31, 53) else Color.rgb(252, 229, 239)
        setBackgroundColor(backdrop)
        heading.setTextColor(label)
        toolbar.setTitleTextColor(label)
        toolbar.navigationIcon = if (page.detailTitle != null) NavigationGlyph(Glyph.BACK, label, dp(24f)) else null
        navigation.setBackgroundColor(if (isDark) Color.rgb(31, 29, 33) else Color.rgb(247, 244, 248))
        tabs.forEach { (tab, item) -> item.style(tab == page.tab, accent, inactive, activeSurface) }
        updateMapControls()
    }

    @Suppress("DEPRECATION")
    private fun applySystemInsets(insets: WindowInsets): WindowInsets {
        if (Build.VERSION.SDK_INT >= 30) {
            val bars = WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
            val safe = insets.getInsets(bars)
            statusInset = safe.top
            navigationInset = safe.bottom
            cutoutLeft = safe.left
            cutoutRight = safe.right
            updateRecordingRegions()
            if (showsRecordingCanvas) {
                setPadding(0, 0, 0, 0)
                return insets
            }
            setPadding(safe.left, safe.top, safe.right, safe.bottom)
            return WindowInsets.Builder(insets).setInsets(bars, Insets.NONE).setDisplayCutout(null).build()
        }
        statusInset = insets.systemWindowInsetTop
        navigationInset = insets.systemWindowInsetBottom
        cutoutLeft = insets.systemWindowInsetLeft
        cutoutRight = insets.systemWindowInsetRight
        updateRecordingRegions()
        if (showsRecordingCanvas) {
            setPadding(0, 0, 0, 0)
            return insets
        }
        setPadding(insets.systemWindowInsetLeft, statusInset, insets.systemWindowInsetRight, navigationInset)
        return insets.consumeSystemWindowInsets()
    }

    private fun updateRecordingRegions() {
        mapRegion.visibility = if (showsRecordFooter) VISIBLE else GONE
        val viewport = content.height
        val safeHeight = (viewport - statusInset - navigationInset).coerceAtLeast(0)
        val drawer = dp(124f) + min(dp(410f), (safeHeight * 0.49f).roundToInt())
        val preferred = navigationInset + if (layout == RecordingLayout.DRAWER) drawer else dp(244f) + alertHeight()
        val footer = if (viewport == 0) preferred else min(preferred, (viewport - statusInset - dp(62f)).coerceAtLeast(0))
        val runeHeight = if (showsRecordFooter) footer else LayoutParams.MATCH_PARENT
        (runeView.layoutParams as FrameLayout.LayoutParams).let { params ->
            if (params.height != runeHeight) {
                params.height = runeHeight
                runeView.layoutParams = params
            }
        }
        (mapRegion.layoutParams as FrameLayout.LayoutParams).let { params ->
            if (params.bottomMargin != footer) {
                params.bottomMargin = footer
                mapRegion.layoutParams = params
            }
        }

        (mapBack.layoutParams as FrameLayout.LayoutParams).let { params ->
            val rtl = layoutDirection == LAYOUT_DIRECTION_RTL
            val edge = if (rtl) cutoutRight else cutoutLeft
            mapBack.scaleX = if (rtl) -1f else 1f
            val top = statusInset + dp(14f)
            val start = edge + dp(14f)
            if (params.topMargin != top || params.marginStart != start) {
                params.topMargin = top
                params.marginStart = start
                mapBack.layoutParams = params
            }
        }
        (gpsStatus.layoutParams as FrameLayout.LayoutParams).let { params ->
            val top = statusInset + dp(19f)
            if (params.topMargin != top) {
                params.topMargin = top
                gpsStatus.layoutParams = params
            }
        }
        if (content.width > 0) gpsStatus.maxWidth = (content.width - cutoutLeft - cutoutRight - dp(132f)).coerceAtLeast(dp(72f))
    }

    /** The room that Rune needs to draw the alert above the recording controls. */
    private fun alertHeight(): Int {
        val width = content.width - cutoutLeft - cutoutRight - dp(32f)
        if (alert.isEmpty() || width <= 0) return 0
        val paint = TextPaint().apply {
            textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 14f, resources.displayMetrics)
        }
        return StaticLayout.Builder.obtain(alert, 0, alert.length, paint, width).build().height + dp(14f)
    }

    private fun updateMapControls() {
        val background = if (isDark) Color.rgb(28, 28, 30) else Color.rgb(248, 249, 246)
        val ink = if (isDark) Color.WHITE else Color.rgb(22, 27, 25)
        mapBack.setImageDrawable(NavigationGlyph(Glyph.BACK, ink, dp(22f)))
        mapBack.background = mapPill(background, true)
        gpsStatus.setTextColor(ink)
        gpsStatus.background = mapPill(background, gpsStatus.isClickable)
    }

    private fun mapPill(color: Int, clickable: Boolean): Drawable {
        val body = GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(23f).toFloat()
        }
        val ripple = if (isDark) 0x30ffffff else 0x30000000
        return if (clickable) RippleDrawable(ColorStateList.valueOf(ripple), body, null) else body
    }

    private fun dp(value: Float) = (value * resources.displayMetrics.density).roundToInt()

    private inner class NavigationItem(context: Context, private val tab: AndroidTab) : LinearLayout(context) {
        private val icon = ImageView(context)
        private val indicator = FrameLayout(context)
        private val label = TextView(context).apply {
            text = tab.title
            textSize = 12f
            gravity = Gravity.CENTER
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        init {
            orientation = VERTICAL
            gravity = Gravity.CENTER
            setPaddingRelative(dp(4f), dp(3f), dp(4f), dp(3f))
            minimumHeight = dp(56f)
            isClickable = true
            isFocusable = true
            contentDescription = tab.title
            indicator.addView(icon, FrameLayout.LayoutParams(dp(24f), dp(24f), Gravity.CENTER))
            addView(indicator, LayoutParams(dp(62f), dp(31f)))
            addView(label, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(2f)
            })
        }

        override fun getAccessibilityClassName(): CharSequence = "android.widget.RadioButton"

        @Suppress("DEPRECATION") // Boolean checked state is supported on the minimum Android API.
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            info.isCheckable = true
            info.isChecked = isSelected
        }

        fun style(selected: Boolean, accent: Int, inactive: Int, activeSurface: Int) {
            isSelected = selected
            val ink = if (selected) accent else inactive
            indicator.background = rounded(if (selected) activeSurface else Color.TRANSPARENT, 16f)
            background = RippleDrawable(ColorStateList.valueOf((accent and 0x00FFFFFF) or 0x26000000), null, rounded(Color.WHITE, 16f))
            label.setTextColor(ink)
            label.typeface = Typeface.create("sans-serif", if (selected) Typeface.BOLD else Typeface.NORMAL)
            icon.setImageDrawable(NavigationGlyph(when (tab) {
                AndroidTab.HISTORY -> Glyph.HISTORY
                AndroidTab.RECORD -> Glyph.RECORD
                AndroidTab.ACCOUNT -> Glyph.ACCOUNT
            }, ink, dp(24f)))
        }

        private fun rounded(color: Int, radius: Float) = GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(radius).toFloat()
        }
    }
}

private enum class Glyph { HISTORY, RECORD, ACCOUNT, BACK }

private class NavigationGlyph(private val glyph: Glyph, color: Int, private val size: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        strokeJoin = Paint.Join.ROUND
        strokeCap = Paint.Cap.ROUND
        strokeWidth = 1.8f
    }

    override fun getIntrinsicWidth() = size
    override fun getIntrinsicHeight() = size
    override fun setAlpha(alpha: Int) { paint.alpha = alpha; invalidateSelf() }
    override fun setColorFilter(filter: ColorFilter?) { paint.colorFilter = filter; invalidateSelf() }
    @Deprecated("Underlying Android Drawable API")
    override fun getOpacity() = PixelFormat.TRANSLUCENT

    override fun draw(canvas: Canvas) {
        val checkpoint = canvas.save()
        canvas.translate(bounds.left.toFloat(), bounds.top.toFloat())
        canvas.scale(bounds.width() / 24f, bounds.height() / 24f)
        paint.style = Paint.Style.STROKE
        when (glyph) {
            Glyph.HISTORY -> {
                canvas.drawRoundRect(3.0f, 4.5f, 21.0f, 19.5f, 2f, 2f, paint)
                for (y in listOf(8f, 12f, 16f)) {
                    canvas.drawPoint(7f, y, paint)
                    canvas.drawLine(10f, y, 17f, y, paint)
                }
            }
            Glyph.RECORD -> {
                canvas.drawCircle(12f, 12f, 8.5f, paint)
                paint.style = Paint.Style.FILL
                canvas.drawCircle(12f, 12f, 3.6f, paint)
            }
            Glyph.ACCOUNT -> {
                canvas.drawCircle(12f, 12f, 8.5f, paint)
                canvas.drawCircle(12f, 9.4f, 2.5f, paint)
                canvas.drawPath(Path().apply { moveTo(6.8f, 18f); quadTo(12f, 13.5f, 17.2f, 18f) }, paint)
            }
            Glyph.BACK -> {
                canvas.drawLine(5f, 12f, 19f, 12f, paint)
                canvas.drawLine(5f, 12f, 11f, 6f, paint)
                canvas.drawLine(5f, 12f, 11f, 18f, paint)
            }
        }
        canvas.restoreToCount(checkpoint)
    }
}
