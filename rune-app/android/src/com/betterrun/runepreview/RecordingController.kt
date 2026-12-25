package com.betterrun.runepreview

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import com.betterrun.runepreview.recorder.DamagedRecordings
import com.betterrun.runepreview.recorder.GpsFix
import com.betterrun.runepreview.recorder.HeartRateChoice
import com.betterrun.runepreview.recorder.HeartRatePacket
import com.betterrun.runepreview.recorder.Mark
import com.betterrun.runepreview.recorder.Recorder
import com.betterrun.runepreview.screens.Action
import com.betterrun.runepreview.screens.Attempt
import com.betterrun.runepreview.screens.BeltState
import com.betterrun.runepreview.screens.Command
import com.betterrun.runepreview.screens.Content
import com.betterrun.runepreview.screens.Coordinate
import com.betterrun.runepreview.screens.Export
import com.betterrun.runepreview.screens.GpsState
import com.betterrun.runepreview.screens.NearbyBelt
import com.betterrun.runepreview.screens.Reason
import com.betterrun.runepreview.screens.RunModel
import com.betterrun.runepreview.screens.Sensors
import com.betterrun.runepreview.screens.Tab
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicReference

/**
 * Connects the recorder to Android's sensors, service and permissions.
 *
 * Everything runs on [worker], also the sensors' callbacks. So nothing arrives after the recorder has stopped.
 */
@SuppressLint("MissingPermission") // The activity supplies the current Android permissions.
internal class RecordingController private constructor(private val context: Context) {
    /** What to do once Android has started the recording service. */
    private enum class PendingStart(val attempt: Attempt) {
        NEW_RUN(Attempt.START), NEW_RUN_WITHOUT_BELT(Attempt.START), RESUME(Attempt.RESUME)
    }

    private val worker = Handler(HandlerThread("Better Run recorder").apply { start() }.looper)
    private val locations = context.getSystemService(LocationManager::class.java)
    private val store = RecordingStore(context, DamagedRecordings(context.getDatabasePath(RecordingStore.FILE)), ::recordingsDamaged)
    private val belts = HeartRateCapture(context, worker, ::publish, ::packetReceived)
    private val recorder = Recorder(store, PhoneClock)
    private val model = RunModel(recorder, store)
    private var lastLocation: Location? = null
    private var locationAttached = false
    private var locationFailed = false
    private var foreground = false
    private var permissionGPS = false
    private var permissionBelt = false
    private var tab = Tab.RECORD
    private var pendingStart: PendingStart? = null
    private var service: RecordingService? = null
    private val export = AtomicReference<Export?>(null)

    /** Null until the first look at the stored runs is done. */
    @Volatile var content: Content? = null
        private set

    private val gpsReady get() = permissionGPS && (lastLocation?.let {
        it.hasAccuracy() && it.accuracy in 0f..50f && PhoneClock.now().uptime - it.uptime in 0.0..10.0
    } ?: false)

    fun permissionState(visible: Boolean, gps: Boolean, bluetooth: Boolean) = onWorker {
        foreground = visible
        permissionGPS = gps
        permissionBelt = bluetooth
    }

    /** GPS and the belt are on before a run only while the runner looks at Record. */
    fun showTab(shown: Tab) = onWorker {
        tab = shown
        model.show(shown)
    }

    fun dispatch(action: Action.ForRecorder) = onWorker {
        if (model.begins(action)) when (action) {
            is Action.Press -> press(action)
            is Action.OpenRun -> model.openRun(action.run)
            Action.CloseRun -> model.closeRun()
            Action.RefreshHistory -> model.refreshHistory()
            is Action.SelectBelt -> if (!recorder.hasUnfinishedRun && !belts.select(action.belt)) {
                model.failed(Attempt.SELECT_BELT, Reason.BELT_NOT_FOUND)
            }
        }
    }

    fun takeExport(): Export? = export.getAndSet(null)

    fun serviceStarted(instance: RecordingService) = onWorker {
        val start = pendingStart
        pendingStart = null
        if (start != null) service = instance
        when (start) {
            PendingStart.NEW_RUN -> startRun(belts.chosen?.source?.let(HeartRateChoice::Belt) ?: HeartRateChoice.GpsOnly)
            PendingStart.NEW_RUN_WITHOUT_BELT -> startRun(HeartRateChoice.GpsOnly)
            PendingStart.RESUME -> model.resume()
            null -> Unit
        }
        if (!recorder.isCapturing) instance.stopSelf()
    }

    fun serviceFailed() = onWorker {
        val start = pendingStart ?: return@onWorker
        pendingStart = null
        model.failed(start.attempt, Reason.BACKGROUND_REFUSED)
    }

    fun serviceStopped(instance: RecordingService) = onWorker {
        if (service !== instance) return@onWorker
        service = null
        recorder.captureLost()
    }

    /** The store is in the middle of something here. The recorder writes its run to the new database afterwards. */
    private fun recordingsDamaged() {
        model.recordingsDamaged()
        onWorker(model::storeStartedOver)
    }

    /** Whatever happened, the sensors and the screen follow from it. */
    private fun onWorker(work: () -> Unit) {
        worker.post {
            work()
            syncSensors()
            publish()
        }
    }

    private fun press(press: Action.Press) {
        when (press.command) {
            Command.START -> startService(if (belts.chosen == null) PendingStart.NEW_RUN_WITHOUT_BELT else PendingStart.NEW_RUN)
            Command.START_WITHOUT_HEART_RATE -> startService(PendingStart.NEW_RUN_WITHOUT_BELT)
            Command.PAUSE -> model.pause()
            Command.RESUME -> if (recorder.isCapturing) model.resume() else startService(PendingStart.RESUME)
            Command.REVIEW -> {
                model.review()
                if (!recorder.isCapturing) service?.stopSelf()
            }
            Command.SAVE -> model.save()
            Command.DISCARD -> model.discard()
            Command.RETRY_SAVE -> recorder.retrySaving()
            // The activity has asked for the permission. The sensors follow from the answer.
            Command.FIND_GPS -> Unit
            Command.FIND_BELTS -> when {
                recorder.hasUnfinishedRun -> Unit
                permissionBelt -> belts.scan()
                else -> model.failed(Attempt.FIND_BELTS, Reason.NO_BLUETOOTH_PERMISSION)
            }
            Command.FORGET_BELT -> if (!recorder.hasUnfinishedRun) belts.forget()
            Command.SHOW_DIAGNOSTICS -> model.showDiagnostics(sensors())
            Command.EXPORT -> press.run?.let(model::export)?.let(export::set)
        }
    }

    private fun startRun(heartRate: HeartRateChoice) =
        model.start(heartRate, localOffsetSeconds = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 1000)

    private fun startService(start: PendingStart) {
        val resumes = start == PendingStart.RESUME
        // These presses came late. What the runner asked for has already happened, or is about to.
        if (pendingStart != null || resumes != recorder.hasUnfinishedRun) return
        val missing = when {
            !foreground || !permissionGPS -> Reason.NO_LOCATION_PERMISSION
            resumes -> null
            !gpsReady -> Reason.NO_POSITION
            start == PendingStart.NEW_RUN && !belts.ready -> Reason.BELT_NOT_READY
            else -> null
        }
        if (missing != null) return model.failed(start.attempt, missing)
        val usesBelt = permissionBelt && if (resumes) recorder.belt != null else start == PendingStart.NEW_RUN
        pendingStart = start
        try {
            context.startForegroundService(Intent(context, RecordingService::class.java).putExtra("belt", usesBelt))
        } catch (error: RuntimeException) {
            Log.e(TAG, "Android didn't start the recording service", error)
            pendingStart = null
            model.failed(start.attempt, Reason.BACKGROUND_REFUSED)
        }
    }

    private val ticker = object : Runnable {
        override fun run() {
            onWorker(model::tick)
            worker.postDelayed(this, 1000L)
        }
    }

    private fun syncSensors() {
        val preview = foreground && tab == Tab.RECORD && !recorder.hasUnfinishedRun
        val gps = permissionGPS && (recorder.isListening || preview)
        if (gps == locationAttached) locationFailed = false else attachLocation(gps)
        belts.setEnabled(permissionBelt && (preview || (recorder.isListening && recorder.belt != null)))
    }

    private fun attachLocation(attach: Boolean) {
        try {
            if (attach) {
                locations?.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, listener, worker.looper)
                lastLocation = locations?.getLastKnownLocation(LocationManager.GPS_PROVIDER)
            } else locations?.removeUpdates(listener)
            locationAttached = attach && locations != null
            locationFailed = attach && locations == null
        } catch (error: RuntimeException) {
            if (!locationFailed) Log.e(TAG, "Android didn't turn GPS on or off", error)
            locationFailed = attach
        }
    }

    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            lastLocation = location
            val wasListening = recorder.isListening
            fix(location, PhoneClock.now())?.let { recorder.add(it, measuredAt = location.uptime) }
            if (recorder.isListening != wasListening) syncSensors()
            publish()
        }

        override fun onProviderDisabled(provider: String) { lastLocation = null; publish() }
    }

    private fun packetReceived(packet: HeartRatePacket) {
        val wasListening = recorder.isListening
        recorder.add(packet)
        if (recorder.isListening != wasListening) syncSensors()
        publish()
    }

    private fun gpsState() = when {
        !permissionGPS -> GpsState.NO_PERMISSION
        locations?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false -> GpsState.OFF
        gpsReady -> GpsState.READY
        else -> GpsState.SEARCHING
    }

    private fun sensors(): Sensors {
        val location = lastLocation?.takeIf { permissionGPS && it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0 }
        return Sensors(
            gpsState(), locationFailed, location?.accuracy?.toInt(), location?.let { Coordinate(it.latitude, it.longitude) },
            BeltState(
                belts.chosen?.name, belts.ready, belts.lastReading?.first, belts.issue, belts.found.map { NearbyBelt(it.address, it.name) },
            ),
        )
    }

    private fun publish() {
        content = model.content(sensors())
    }

    init {
        onWorker(model::launch)
        worker.postDelayed(ticker, 1000L)
    }

    companion object {
        private const val TAG = "BetterRun"
        private var instance: RecordingController? = null

        @Synchronized
        fun get(context: Context) = instance ?: RecordingController(context.applicationContext).also { instance = it }
    }
}

private val Location.uptime get() = elapsedRealtimeNanos / 1_000_000_000.0

/** Null for a position that can't be right. A poor one is kept, and the metrics decide what to do with it. */
private fun fix(location: Location, delivered: Mark): GpsFix? {
    fun Double.known(isKnown: Boolean) = takeIf { isKnown && isFinite() }
    val accuracy = location.accuracy.toDouble().known(location.hasAccuracy() && location.accuracy >= 0) ?: return null
    if (location.latitude !in -90.0..90.0 || location.longitude !in -180.0..180.0) return null
    return GpsFix(
        id = "gps:${location.elapsedRealtimeNanos}",
        delivered = delivered,
        observedAt = location.time / 1000.0,
        latitude = location.latitude,
        longitude = location.longitude,
        horizontalAccuracy = accuracy,
        altitude = location.altitude.known(location.hasAltitude()),
        verticalAccuracy = location.verticalAccuracyMeters.toDouble().known(location.hasVerticalAccuracy()),
        speed = location.speed.toDouble().known(location.hasSpeed()),
        course = location.bearing.toDouble().known(location.hasBearing()),
        source = location.provider,
    )
}
