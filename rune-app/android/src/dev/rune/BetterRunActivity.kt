package dev.rune

import android.Manifest
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.SurfaceHolder
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsetsController
import android.widget.Toast
import com.betterrun.runepreview.NativeRunMap
import com.betterrun.runepreview.RecordingController
import org.json.JSONArray
import org.json.JSONObject

class BetterRunActivity : RuneActivity() {
    private val ui = Handler(Looper.getMainLooper())
    private val recorder by lazy { RecordingController.get(this) }
    private lateinit var chrome: AndroidChrome
    private lateinit var recordingMap: NativeRunMap
    private var selectedTab = AndroidTab.RECORD
    private var visible = false
    private var lastSnapshot: String? = null
    private var runeSnapshot: String? = null
    private val redraw = Runnable { if (visible) runeSnapshot?.let(::publishSnapshot) }
    private var pendingPermissionAction: JSONObject? = null
    private var permissionResultAction: JSONObject? = null
    private var pendingExport: Pair<String, String>? = null

    private external fun publishSnapshot(snapshot: String)
    private external fun takeActions(): String

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        selectedTab = AndroidTab.entries.firstOrNull { it.key == savedInstanceState?.getString(SELECTED_TAB) }
            ?: AndroidTab.RECORD
        (runeView.parent as? ViewGroup)?.removeView(runeView)
        chrome = AndroidChrome(
            this, runeView, ::selectTab,
            onBack = { recorder.dispatch(action("closeDetail")) },
            onFindGps = { dispatch(action("findGps")) },
        )
        recordingMap = NativeRunMap(this)
        chrome.setRecordingMap(recordingMap)
        runeView.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) = Unit
            override fun surfaceDestroyed(holder: SurfaceHolder) = Unit

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                if (width <= 0 || height <= 0) return
                // Wake Rune after Android has resized the surface, even on a static page.
                runeView.removeCallbacks(redraw)
                runeView.postOnAnimation(redraw)
            }
        })
        setContentView(chrome)
        runeView.requestFocus()
        chrome.requestApplyInsets()
        if (selectedTab != AndroidTab.RECORD) recorder.dispatch(action(selectedTab.action))
        updateBars(resources.configuration)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putString(SELECTED_TAB, selectedTab.key)
        super.onSaveInstanceState(outState)
    }

    override fun onResume() {
        super.onResume()
        visible = true
        supplyPermissions()
        dispatchPermissionResult()
        ui.post(bridge)
    }

    override fun onPause() {
        visible = false
        ui.removeCallbacks(bridge)
        runeView.removeCallbacks(redraw)
        supplyPermissions()
        super.onPause()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        updateBars(newConfig)
    }

    override fun onDestroy() {
        recordingMap.close()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun updateBars(configuration: Configuration) {
        val light = (configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) != Configuration.UI_MODE_NIGHT_YES
        chrome.setDark(!light)
        val lightStatus = if (chrome.showsRecordingCanvas) !chrome.showsExpandedStats else light
        val lightNavigation = light && !chrome.showsRecordingCanvas
        if (Build.VERSION.SDK_INT >= 30) {
            val flags = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            val status = if (lightStatus) WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS else 0
            val navigation = if (lightNavigation) WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS else 0
            window.insetsController?.setSystemBarsAppearance(status or navigation, flags)
        } else {
            val flags = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
            val now = window.decorView.systemUiVisibility
            val status = if (lightStatus) View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR else 0
            val navigation = if (lightNavigation) View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0
            window.decorView.systemUiVisibility = (now and flags.inv()) or status or navigation
        }
    }

    private val bridge = object : Runnable {
        override fun run() {
            if (!visible) return
            val snapshot = recorder.snapshot
            if (snapshot != lastSnapshot && snapshot != "{}") {
                lastSnapshot = snapshot
                updateSnapshot(snapshot)
            }
            val commands = JSONArray(takeActions())
            for (index in 0 until commands.length()) dispatch(commands.getJSONObject(index))
            if (pendingExport == null) recorder.takeExport()?.let { shareRecording(it) }
            ui.postDelayed(this, 125L)
        }
    }

    private fun updateSnapshot(raw: String) {
        val snapshot = JSONObject(raw)
        val record = snapshot.optJSONObject("record")
        val detail = snapshot.optJSONObject("detail")
        val isReview = detail?.optBoolean("isReview") == true
        val title = detail?.let {
            when (val bodyTitle = it.optString("title")) {
                "Recording diagnostics", "Recording route" -> bodyTitle
                else -> if (isReview) "Review run" else "Activity"
            }
        }
        val canvas = selectedTab == AndroidTab.RECORD && record?.optString("state", "ready") in CANVAS_STATES
        val previousCanvas = chrome.showsRecordingCanvas
        val previousStats = chrome.showsExpandedStats
        chrome.setPage(AndroidPage(selectedTab, canvas, title, isReview))
        if (chrome.showsRecordingCanvas && record != null) {
            recordingMap.update(record)
            chrome.setGpsStatus(record.optBoolean("gpsReady"), record.optBoolean("gpsSettings"))
            chrome.setRecordingAlert(record.optString("alert"))
        }
        if (previousCanvas != chrome.showsRecordingCanvas || previousStats != chrome.showsExpandedStats) {
            updateBars(resources.configuration)
        }
        val payload = snapshot.put("androidTab", selectedTab.key).toString()
        runeSnapshot = payload
        publishSnapshot(payload)
    }

    private fun selectTab(tab: AndroidTab) {
        if (selectedTab == tab) return
        selectedTab = tab
        recorder.dispatch(action(tab.action))
        lastSnapshot?.let(::updateSnapshot)
    }

    private fun action(kind: String) = JSONObject().put("kind", kind)

    private fun dispatch(command: JSONObject) {
        val kind = command.getString("kind")
        AndroidTab.entries.firstOrNull { it.action == kind }?.let {
            selectTab(it)
            return
        }
        if (kind == "recordLayout") {
            RecordingLayout.entries.firstOrNull { it.key == command.optString("id") }?.let {
                chrome.setRecordingLayout(it)
                updateBars(resources.configuration)
            }
            return
        }
        if (kind == "centerMap") {
            recordingMap.centerOnLocation()
            return
        }
        if (kind == "discardInterrupted" || kind == "discardRun") {
            AlertDialog.Builder(this).setTitle("Discard this run?")
                .setMessage("This run won’t appear in History.")
                .setNegativeButton("Cancel", null)
                .setPositiveButton("Discard run") { _, _ -> recorder.dispatch(command) }
                .show()
            return
        }
        if (kind == "findGps" && hasGPS() && getSystemService(LocationManager::class.java)?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false) {
            startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
            return
        }
        val permission = when {
            kind == "findGps" && !hasGPS() -> arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
            kind == "browseBelts" && !hasBluetooth() && Build.VERSION.SDK_INT >= 31 -> arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
            kind == "browseBelts" && !hasBluetooth() -> arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
            (kind == "start" || kind == "startWithoutHeartRate") && Build.VERSION.SDK_INT >= 33 &&
                !allowed(Manifest.permission.POST_NOTIFICATIONS) && !askedNotifications -> {
                askedNotifications = true
                arrayOf(Manifest.permission.POST_NOTIFICATIONS)
            }
            else -> null
        }
        if (permission != null) {
            if (pendingPermissionAction == null) {
                pendingPermissionAction = command
                requestPermissions(permission, REQUEST_PERMISSION)
            }
        } else recorder.dispatch(command)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode != REQUEST_PERMISSION) return
        permissionResultAction = pendingPermissionAction
        pendingPermissionAction = null
        ui.post {
            supplyPermissions()
            dispatchPermissionResult()
        }
    }

    private fun dispatchPermissionResult() {
        if (!visible) return
        val command = permissionResultAction ?: return
        permissionResultAction = null
        recorder.dispatch(command)
    }

    private fun supplyPermissions() = recorder.permissionState(visible, hasGPS(), hasBluetooth())
    private fun allowed(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    private fun hasGPS() = allowed(Manifest.permission.ACCESS_FINE_LOCATION)
    private fun hasBluetooth() = if (Build.VERSION.SDK_INT >= 31) {
        allowed(Manifest.permission.BLUETOOTH_SCAN) && allowed(Manifest.permission.BLUETOOTH_CONNECT)
    } else hasGPS()

    @Suppress("DEPRECATION")
    private fun shareRecording(file: Pair<String, String>) {
        pendingExport = file
        val create = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/json").putExtra(Intent.EXTRA_TITLE, file.first)
        startActivityForResult(create, REQUEST_EXPORT)
    }

    @Deprecated("Used by the Rune activity's platform result contract")
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_EXPORT) return
        val file = pendingExport
        pendingExport = null
        val uri = data?.data
        if (resultCode != RESULT_OK || file == null || uri == null) return
        Thread {
            val outcome = runCatching {
                checkNotNull(contentResolver.openOutputStream(uri)) { "Could not open the export file." }
                    .bufferedWriter(Charsets.UTF_8).use { it.write(file.second) }
            }
            ui.post {
                val text = if (outcome.isSuccess) "Recording JSON saved" else "Could not save the recording JSON"
                Toast.makeText(this, text, Toast.LENGTH_SHORT).show()
            }
        }.start()
    }

    private var askedNotifications = false

    companion object {
        private const val REQUEST_PERMISSION = 1401
        private const val REQUEST_EXPORT = 1402
        private const val SELECTED_TAB = "selectedTab"
        private val CANVAS_STATES = setOf("ready", "starting", "recording", "paused", "finishing", "reviewing")
    }
}
