package com.betterrun.runepreview

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.net.http.HttpResponseCache
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.LruCache
import android.view.Gravity
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.tan

/** A north-up map for the live recorder. Only the map's viewport is sent to the tile service. */
internal class NativeRunMap(context: Context) : FrameLayout(context) {
    private val map = MapCanvas(context)
    private val recenter = ImageButton(context).apply {
        contentDescription = "Center on current location"
        setImageDrawable(LocationTarget(dp(22)))
        scaleType = ImageView.ScaleType.CENTER
        background = GradientDrawable().apply {
            setColor(0xf6fcfdfb.toInt())
            cornerRadius = dp(23).toFloat()
        }
        setPadding(0, 0, 0, 0)
        setOnClickListener { map.centerOnLocation() }
        isEnabled = false
        alpha = 0.6f
    }
    private val attribution = TextView(context).apply {
        text = "© OpenStreetMap contributors"
        textSize = 10f
        setTextColor(Color.rgb(42, 47, 49))
        setPadding(dp(6), dp(3), dp(6), dp(3))
        background = GradientDrawable().apply {
            setColor(0xeefcfdfc.toInt())
            cornerRadius = dp(6).toFloat()
        }
        setOnClickListener {
            try {
                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.openstreetmap.org/copyright")))
            } catch (_: ActivityNotFoundException) {
                // Keep the visible attribution when a device has no browser installed.
            }
        }
    }

    var bottomInsetPx: Int = 0
        set(value) {
            val inset = value.coerceAtLeast(0)
            if (field == inset) return
            field = inset
            map.bottomInsetPx = inset
            (attribution.layoutParams as LayoutParams).let {
                it.bottomMargin = inset + dp(6)
                attribution.layoutParams = it
            }
        }

    init {
        addView(map, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(attribution, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM or Gravity.START).apply {
            marginStart = dp(8)
            bottomMargin = dp(6)
        })
        addView(recenter, LayoutParams(dp(46), dp(46), Gravity.TOP or Gravity.END).apply {
            topMargin = dp(14)
            marginEnd = dp(14)
        })
    }

    fun update(record: JSONObject) {
        val location = record.optJSONObject("location").mapPoint()
        val route = segments(record.optJSONArray("route"))
        map.update(location, route)
        val canCenter = location != null || route.isNotEmpty()
        if (recenter.isEnabled != canCenter) {
            recenter.isEnabled = canCenter
            recenter.alpha = if (canCenter) 1f else 0.6f
        }
    }

    fun centerOnLocation() = map.centerOnLocation()

    fun close() = map.close()

    @Suppress("DEPRECATION")
    override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
        val safeTop = if (Build.VERSION.SDK_INT >= 30) {
            insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()).top
        } else insets.systemWindowInsetTop
        (recenter.layoutParams as LayoutParams).let {
            val top = safeTop + dp(14)
            if (it.topMargin != top) {
                it.topMargin = top
                recenter.layoutParams = it
            }
        }
        return super.onApplyWindowInsets(insets)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    private fun segments(source: JSONArray?): List<List<MapPoint>> = buildList {
        if (source == null) return@buildList
        for (i in 0 until source.length()) {
            val segment = source.optJSONArray(i) ?: continue
            val points = (0 until segment.length()).mapNotNull { segment.optJSONObject(it).mapPoint() }
            if (points.size > 1) add(points)
        }
    }
}

private class LocationTarget(private val size: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(37, 42, 40)
        strokeCap = Paint.Cap.ROUND
    }

    override fun draw(canvas: Canvas) {
        val x = bounds.exactCenterX()
        val y = bounds.exactCenterY()
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = size * 0.07f
        canvas.drawCircle(x, y, size * 0.33f, paint)
        canvas.drawLine(x - size * 0.5f, y, x - size * 0.34f, y, paint)
        canvas.drawLine(x + size * 0.34f, y, x + size * 0.5f, y, paint)
        canvas.drawLine(x, y - size * 0.5f, x, y - size * 0.34f, paint)
        canvas.drawLine(x, y + size * 0.34f, x, y + size * 0.5f, paint)
        paint.style = Paint.Style.FILL
        canvas.drawCircle(x, y, size * 0.12f, paint)
    }

    override fun getIntrinsicWidth() = size
    override fun getIntrinsicHeight() = size
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(filter: ColorFilter?) { paint.colorFilter = filter }
    @Deprecated("Defined by Drawable")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

private data class MapPoint(val x: Double, val y: Double)

private fun JSONObject?.mapPoint(): MapPoint? {
    val latitude = this?.optDouble("lat") ?: return null
    val longitude = optDouble("lon")
    if (latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return null
    val radians = Math.toRadians(latitude.coerceIn(-85.05112878, 85.05112878))
    val ordinate = (1.0 - ln(tan(Math.PI / 4.0 + radians / 2.0)) / Math.PI) / 2.0
    return MapPoint((longitude + 180.0) / 360.0, ordinate.coerceIn(0.0, 1.0))
}

private class MapCanvas(context: Context) : View(context) {
    private val density get() = resources.displayMetrics.density
    private val tiles = MapTiles(context.applicationContext, ::invalidate)
    private val tilePaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val routePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(184, 33, 94)
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val markerPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val target = RectF()
    private val routePath = Path()
    private var center: MapPoint? = null
    private var location: MapPoint? = null
    private var route: List<List<MapPoint>> = emptyList()
    private var zoom = 16.0
    private var following = true
    var bottomInsetPx = 0
        set(value) {
            field = value
            invalidate()
        }

    private val viewportHeight get() = (height - bottomInsetPx).coerceAtLeast(0)
    private val worldSize get() = 256.0 * density * 2.0.pow(zoom)
    private val scale = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            changeZoom(ln(detector.scaleFactor.toDouble()) / ln(2.0), detector.focusX, detector.focusY)
            return true
        }
    })
    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(event: MotionEvent) = true

        override fun onScroll(first: MotionEvent?, current: MotionEvent, dx: Float, dy: Float): Boolean {
            if (!scale.isInProgress) {
                center?.let { move(it.x + dx / worldSize, it.y + dy / worldSize) }
            }
            return true
        }

        override fun onDoubleTap(event: MotionEvent): Boolean {
            changeZoom(1.0, event.x, event.y)
            return true
        }
    })

    init {
        setBackgroundColor(Color.rgb(233, 239, 235))
        contentDescription = "Recording map"
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
    }

    fun update(location: MapPoint?, route: List<List<MapPoint>>) {
        if (this.location == location && this.route == route) return
        this.location = location
        this.route = route
        val anchor = location ?: route.lastOrNull()?.lastOrNull()
        if (anchor != null && (center == null || following)) center = anchor
        invalidate()
    }

    fun centerOnLocation(): Boolean {
        center = location ?: route.lastOrNull()?.lastOrNull() ?: return false
        following = true
        invalidate()
        return true
    }

    private fun move(x: Double, y: Double) {
        following = false
        center = MapPoint(x - floor(x), y.coerceIn(0.0, 1.0))
        invalidate()
    }

    private fun changeZoom(delta: Double, focusX: Float, focusY: Float) {
        val center = center ?: return
        val oldScale = worldSize
        zoom = (zoom + delta).coerceIn(3.0, 19.0)
        val offsetX = focusX - width / 2f
        val offsetY = focusY - viewportHeight / 2f
        move(center.x + offsetX / oldScale - offsetX / worldSize,
            center.y + offsetY / oldScale - offsetY / worldSize)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (center == null) return false
        scale.onTouchEvent(event)
        gestures.onTouchEvent(event)
        return true
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        if (center == null) return
        info.isScrollable = true
        info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
        info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
    }

    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        if (center != null && (action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD || action == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)) {
            val step = if (action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) 1.0 else -1.0
            changeZoom(step, width / 2f, viewportHeight / 2f)
            return true
        }
        return super.performAccessibilityAction(action, arguments)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val center = center
        if (center == null || viewportHeight == 0 || width == 0) {
            tiles.display(emptySet())
            return
        }
        canvas.save()
        canvas.clipRect(0, 0, width, viewportHeight)
        drawTiles(canvas, center)
        drawRoute(canvas, center)
        location?.let { drawLocation(canvas, center, it) }
        canvas.restore()
    }

    private fun drawTiles(canvas: Canvas, center: MapPoint) {
        val tileZoom = zoom.roundToInt()
        val count = 1 shl tileZoom
        val tileSize = worldSize / count
        val left = center.x * worldSize - width / 2.0
        val top = center.y * worldSize - viewportHeight / 2.0
        val visible = mutableSetOf<MapTile>()
        for (y in floor(top / tileSize).toInt()..floor((top + viewportHeight - 1) / tileSize).toInt()) {
            if (y !in 0 until count) continue
            for (x in floor(left / tileSize).toInt()..floor((left + width - 1) / tileSize).toInt()) {
                val tile = MapTile(tileZoom, Math.floorMod(x, count), y)
                visible.add(tile)
                val bitmap = tiles[tile] ?: continue
                val x0 = (x * tileSize - left).roundToInt().toFloat()
                val y0 = (y * tileSize - top).roundToInt().toFloat()
                val x1 = ((x + 1) * tileSize - left).roundToInt().toFloat()
                val y1 = ((y + 1) * tileSize - top).roundToInt().toFloat()
                target.set(x0, y0, x1, y1)
                canvas.drawBitmap(bitmap, null, target, tilePaint)
            }
        }
        tiles.display(visible)
    }

    private fun drawRoute(canvas: Canvas, center: MapPoint) {
        routePaint.strokeWidth = 4f * density
        routePath.rewind()
        for (segment in route) {
            var previousX: Float? = null
            for (point in segment) {
                val x = projectX(point, center)
                val y = projectY(point, center)
                if (previousX == null || abs(x - previousX) > worldSize / 2) routePath.moveTo(x, y)
                else routePath.lineTo(x, y)
                previousX = x
            }
        }
        canvas.drawPath(routePath, routePaint)
    }

    private fun drawLocation(canvas: Canvas, center: MapPoint, point: MapPoint) {
        val x = projectX(point, center)
        val y = projectY(point, center)
        markerPaint.color = 0x43b8215e
        canvas.drawCircle(x, y, 13f * density, markerPaint)
        markerPaint.color = Color.WHITE
        canvas.drawCircle(x, y, 8f * density, markerPaint)
        markerPaint.color = routePaint.color
        canvas.drawCircle(x, y, 6f * density, markerPaint)
    }

    private fun projectX(point: MapPoint, center: MapPoint): Float {
        val delta = point.x - center.x
        return (width / 2.0 + (delta - floor(delta + 0.5)) * worldSize).toFloat()
    }

    private fun projectY(point: MapPoint, center: MapPoint) =
        (viewportHeight / 2.0 + (point.y - center.y) * worldSize).toFloat()

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        if (visibility != VISIBLE) tiles.display(emptySet())
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility != VISIBLE) tiles.display(emptySet())
    }

    override fun onDetachedFromWindow() {
        tiles.display(emptySet())
        super.onDetachedFromWindow()
    }

    fun close() = tiles.close()
}

private data class MapTile(val zoom: Int, val x: Int, val y: Int)

/** Keeps decoded tiles in memory and lets Android honor the server's disk-cache headers. */
private class MapTiles(context: Context, private val invalidate: () -> Unit) {
    private val cacheDir = File(context.cacheDir, "osm-map-http")
    private val main = Handler(Looper.getMainLooper())
    private val retry = Runnable(invalidate)
    private val requests = ThreadPoolExecutor(2, 2, 0L, TimeUnit.SECONDS, ArrayBlockingQueue(16))
    private val bitmaps = object : LruCache<MapTile, Bitmap>(12 * 1024 * 1024) {
        override fun sizeOf(key: MapTile, value: Bitmap) = value.allocationByteCount
    }
    private val pending = mutableSetOf<MapTile>()
    private val retryAt = LruCache<MapTile, Long>(128)
    private var closed = false
    @Volatile private var visible: Set<MapTile> = emptySet()
    @Volatile private var pausedUntil = 0L

    operator fun get(tile: MapTile): Bitmap? = bitmaps.get(tile)

    fun display(tiles: Set<MapTile>) {
        visible = tiles
        main.removeCallbacks(retry)
        if (closed || tiles.isEmpty()) return
        val now = SystemClock.elapsedRealtime()
        if (now < pausedUntil) {
            main.postDelayed(retry, pausedUntil - now)
            return
        }
        var nextRetry = Long.MAX_VALUE
        for (tile in tiles) {
            if (this[tile] != null) continue
            val retryTime = retryAt.get(tile) ?: 0L
            if (retryTime > now) {
                nextRetry = minOf(nextRetry, retryTime)
                continue
            }
            if (!pending.add(tile)) continue
            try {
                requests.execute { fetch(tile) }
            } catch (_: RejectedExecutionException) {
                pending.remove(tile)
                break
            }
        }
        if (nextRetry != Long.MAX_VALUE) main.postDelayed(retry, nextRetry - now)
    }

    private fun fetch(tile: MapTile) {
        val wanted = tile in visible && SystemClock.elapsedRealtime() >= pausedUntil
        val map = if (wanted) {
            try { download(tile) } catch (_: IOException) { null }
        } else null
        main.post {
            pending.remove(tile)
            if (closed) return@post
            if (map != null) bitmaps.put(tile, map)
            else if (wanted) retryAt.put(tile, SystemClock.elapsedRealtime() + 60_000)
            if (visible.isNotEmpty()) invalidate()
        }
    }

    private fun download(tile: MapTile): Bitmap? {
        installTileCache(cacheDir)
        val address = "https://tile.openstreetmap.org/${tile.zoom}/${tile.x}/${tile.y}.png"
        val connection = URL(address).openConnection() as HttpURLConnection
        connection.connectTimeout = 5_000
        connection.readTimeout = 7_000
        connection.instanceFollowRedirects = false
        connection.useCaches = true
        connection.setRequestProperty("User-Agent", "BetterRun/0.1 (https://github.com/201549BL/better-run)")
        try {
            return when (connection.responseCode) {
                200 -> connection.inputStream.use { BitmapFactory.decodeStream(it) }
                403, 429, 503 -> {
                    val retrySeconds = connection.getHeaderField("Retry-After")?.toLongOrNull() ?: 300L
                    pausedUntil = SystemClock.elapsedRealtime() + retrySeconds.coerceIn(60L, 86_400L) * 1000
                    null
                }
                else -> null
            }
        } finally {
            connection.disconnect()
        }
    }

    fun close() {
        closed = true
        visible = emptySet()
        main.removeCallbacks(retry)
        requests.shutdownNow()
        bitmaps.evictAll()
    }
}

@Synchronized
private fun installTileCache(directory: File) {
    if (HttpResponseCache.getInstalled() == null) {
        HttpResponseCache.install(directory, 24L * 1024 * 1024)
    }
}
