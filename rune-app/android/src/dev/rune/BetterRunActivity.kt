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
import android.util.Log
import android.view.SurfaceHolder
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsetsController
import android.widget.Toast
import com.betterrun.runepreview.NativeRunMap
import com.betterrun.runepreview.RecordingController
import com.betterrun.runepreview.screens.Action
import com.betterrun.runepreview.screens.Command
import com.betterrun.runepreview.screens.Content
import com.betterrun.runepreview.screens.Export
import com.betterrun.runepreview.screens.Screen
import com.betterrun.runepreview.screens.Tab
import com.betterrun.runepreview.screens.page
import com.betterrun.runepreview.screens.readActions

class BetterRunActivity : RuneActivity() {
    private val ui = Handler(Looper.getMainLooper())
    private val recorder by lazy { RecordingController.get(this) }
    private lateinit var chrome: AndroidChrome
    private lateinit var recordingMap: NativeRunMap
    private var selectedTab = Tab.RECORD
    private var visible = false
    private var shown: Content? = null
    private var runeScreen: Screen? = null
    private val redraw = Runnable { if (visible) runeScreen?.let(::draw) }
    private var pendingPermissionPress: Action.Press? = null
    private var permissionResultPress: Action.Press? = null
    private var pendingExport: Export? = null

    /** Returns what is wrong with the screen, or null. */
    private external fun publishScreen(screen: String): String?
    private external fun takeActions(): String

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        selectedTab = Tab.entries.firstOrNull { it.key == savedInstanceState?.getString(SELECTED_TAB) } ?: Tab.RECORD
        (runeView.parent as? ViewGroup)?.removeView(runeView)
        chrome = AndroidChrome(
            this, runeView, ::selectTab,
            onBack = { recorder.dispatch(Action.CloseRun) },
            onFindGps = { press(Action.Press(Command.FIND_GPS)) },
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
        recorder.showTab(selectedTab)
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
            val content = recorder.content
            if (content != null && content != shown) show(content)
            val sent = readActions(takeActions())
            for (problem in sent.problems) Log.e(TAG, "Can't read what Rune sent. $problem")
            for (action in sent.actions) handle(action)
            if (pendingExport == null) recorder.takeExport()?.let { shareRecording(it) }
            ui.postDelayed(this, 125L)
        }
    }

    private fun show(content: Content) {
        shown = content
        val page = page(selectedTab, content)
        val previousCanvas = chrome.showsRecordingCanvas
        chrome.setFrame(page.frame)
        if (page.screen is Screen.Record) {
            recordingMap.update(content.location, content.route)
            chrome.setGps(content.gps)
            chrome.setRecordingAlert(page.screen.alert)
        }
        if (previousCanvas != chrome.showsRecordingCanvas) updateBars(resources.configuration)
        if (page.screen != runeScreen) {
            runeScreen = page.screen
            draw(page.screen)
        }
    }

    private fun draw(screen: Screen) {
        publishScreen(screen.json().encode())?.let { Log.e(TAG, "Rune can't read the screen. $it") }
    }

    private fun selectTab(tab: Tab) {
        if (selectedTab == tab) return
        selectedTab = tab
        recorder.showTab(tab)
        shown?.let(::show)
    }

    private fun handle(action: Action) {
        when (action) {
            is Action.OpenTab -> selectTab(action.tab)
            is Action.CoverMap -> {
                chrome.setCover(action.cover)
                updateBars(resources.configuration)
            }
            is Action.Press -> press(action)
            is Action.ForRecorder -> recorder.dispatch(action)
        }
    }

    /** Asks for what a press needs before the recorder gets it. */
    private fun press(press: Action.Press) {
        val command = press.command
        if (command == Command.DISCARD) {
            AlertDialog.Builder(this).setTitle("Discard this run?")
                .setMessage("This run won’t appear in History.")
                .setNegativeButton("Cancel", null)
                .setPositiveButton("Discard run") { _, _ -> recorder.dispatch(press) }
                .show()
            return
        }
        if (command == Command.FIND_GPS && hasGPS() && getSystemService(LocationManager::class.java)?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false) {
            startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
            return
        }
        val permission = when {
            command == Command.FIND_GPS && !hasGPS() -> arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
            command == Command.FIND_BELTS && !hasBluetooth() && Build.VERSION.SDK_INT >= 31 -> arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
            command == Command.FIND_BELTS && !hasBluetooth() -> arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
            (command == Command.START || command == Command.START_WITHOUT_HEART_RATE) && Build.VERSION.SDK_INT >= 33 &&
                !allowed(Manifest.permission.POST_NOTIFICATIONS) && !askedNotifications -> {
                askedNotifications = true
                arrayOf(Manifest.permission.POST_NOTIFICATIONS)
            }
            else -> null
        }
        if (permission != null) {
            if (pendingPermissionPress == null) {
                pendingPermissionPress = press
                requestPermissions(permission, REQUEST_PERMISSION)
            }
        } else recorder.dispatch(press)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode != REQUEST_PERMISSION) return
        permissionResultPress = pendingPermissionPress
        pendingPermissionPress = null
        ui.post {
            supplyPermissions()
            dispatchPermissionResult()
        }
    }

    private fun dispatchPermissionResult() {
        if (!visible) return
        val press = permissionResultPress ?: return
        permissionResultPress = null
        recorder.dispatch(press)
    }

    private fun supplyPermissions() = recorder.permissionState(visible, hasGPS(), hasBluetooth())
    private fun allowed(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    private fun hasGPS() = allowed(Manifest.permission.ACCESS_FINE_LOCATION)
    private fun hasBluetooth() = if (Build.VERSION.SDK_INT >= 31) {
        allowed(Manifest.permission.BLUETOOTH_SCAN) && allowed(Manifest.permission.BLUETOOTH_CONNECT)
    } else hasGPS()

    @Suppress("DEPRECATION")
    private fun shareRecording(file: Export) {
        pendingExport = file
        val create = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/json").putExtra(Intent.EXTRA_TITLE, file.name)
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
                    .bufferedWriter(Charsets.UTF_8).use { it.write(file.text) }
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
        private const val TAG = "BetterRun"
    }
}
