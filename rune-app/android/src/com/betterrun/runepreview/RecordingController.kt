package com.betterrun.runepreview

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import com.betterrun.runepreview.recorder.Capture
import com.betterrun.runepreview.recorder.DamagedRecordings
import com.betterrun.runepreview.recorder.Fix
import com.betterrun.runepreview.recorder.HeldReadings
import com.betterrun.runepreview.recorder.Mark
import com.betterrun.runepreview.recorder.Reading
import com.betterrun.runepreview.recorder.RunHistory
import com.betterrun.runepreview.recorder.RunProgress
import com.betterrun.runepreview.recorder.StorageError
import com.betterrun.runepreview.recorder.StorageFailure
import com.betterrun.runepreview.recorder.storageNotice
import com.betterrun.runepreview.screens.Action
import com.betterrun.runepreview.screens.Activity
import com.betterrun.runepreview.screens.BeltState
import com.betterrun.runepreview.screens.Command
import com.betterrun.runepreview.screens.Content
import com.betterrun.runepreview.screens.Coordinate
import com.betterrun.runepreview.screens.GpsState
import com.betterrun.runepreview.screens.NearbyBelt
import com.betterrun.runepreview.screens.OpenRun
import com.betterrun.runepreview.screens.Screen
import com.betterrun.runepreview.screens.Stopped
import com.betterrun.runepreview.screens.Tab
import com.betterrun.runepreview.screens.distanceOrUnavailable
import com.betterrun.runepreview.screens.duration
import com.betterrun.runepreview.screens.isFor
import com.betterrun.runepreview.screens.liveRoute
import com.betterrun.runepreview.screens.paceOrUnavailable
import com.betterrun.runepreview.screens.readyScreen
import com.betterrun.runepreview.screens.recoveryScreen
import com.betterrun.runepreview.screens.runningScreen
import java.util.UUID
import java.util.concurrent.atomic.AtomicReference

/** The worker is both the native callback queue and the recorder's stop fence. */
@SuppressLint("MissingPermission") // The activity supplies the current Android permissions.
internal class RecordingController private constructor(private val context: Context) {
    private val worker = Handler(HandlerThread("Better Run recorder").apply { start() }.looper)
    private val locations = context.getSystemService(LocationManager::class.java)
    private val store = RecordingStore(context, DamagedRecordings(context.getDatabasePath(RecordingStore.FILE)), ::recordingsDamaged)
    private val belts = HeartRateCapture(context, worker, ::publish, ::heartRateReceived)
    private var run: Run? = null
    private var activeFrom: Mark? = null
    private var captureFrom: Mark? = null
    private var lastFix: Location? = null
    private var locationAttached = false
    private var foreground = false
    private var permissionGPS = false
    private var permissionBelt = false
    private var tab = Tab.RECORD
    private var issue: String? = null
    private var pendingStart: Command? = null
    private var history = RunHistory<Activity>()
    private var damagedNote: String? = null
    private var openRun: OpenRun? = null
    private var service: RecordingService? = null

    /** False until the app has looked for a run that was never finished. A new run can't start before that. */
    private var recovered = false
    private val held = HeldReadings()

    /** Why the last write failed. Null as soon as one works. */
    private var storageFailure: StorageFailure? = null
    private var damage: String? = null

    /** Null when the saved readings couldn't be read, because then the distance so far is unknown. */
    private var progress: RunProgress? = null
    private var lastCheckpoint: Mark? = null
    private val export = AtomicReference<Pair<String, String>?>(null)

    /** Null until the first look at the stored runs is done. */
    @Volatile var content: Content? = null
        private set

    private val captureActive get() = run?.state in setOf("recording", "paused")
    private val gpsReady get() = permissionGPS && (lastFix?.let {
        it.hasAccuracy() && it.accuracy in 0f..50f &&
            SystemClock.elapsedRealtimeNanos() - it.elapsedRealtimeNanos in 0..10_000_000_000L
    } ?: false)

    fun permissionState(visible: Boolean, gps: Boolean, bluetooth: Boolean) {
        worker.post {
            foreground = visible
            permissionGPS = gps
            permissionBelt = bluetooth
            syncSensors()
            publish()
        }
    }

    /** GPS and the belt are on before a run only while the runner looks at Record. */
    fun showTab(shown: Tab) {
        worker.post {
            tab = shown
            syncSensors()
            publish()
        }
    }

    fun dispatch(action: Action.ForRecorder) {
        worker.post {
            try {
                dispatchOnWorker(action)
            } catch (error: Exception) {
                report(error, "The recording action could not finish.")
            }
            publish()
        }
    }

    fun takeExport(): Pair<String, String>? = export.getAndSet(null)

    fun serviceStarted(instance: RecordingService) {
        worker.post {
            if (pendingStart == null) {
                instance.stopSelf()
                return@post
            }
            service = instance
            val command = pendingStart
            pendingStart = null
            val now = Mark.now()
            try {
                if (command == Command.RESUME) {
                    val current = requireNotNull(run)
                    val resumed = current.next("recording", now, beginInterval = true)
                    resumed.body.put("generation", UUID.randomUUID().toString())
                    if (progress == null) progress = savedMetrics(current.id)?.progress
                    commit(resumed, event = "resume")
                } else {
                    val source = if (command == Command.START_WITHOUT_HEART_RATE) null else belts.chosen?.source()
                    commit(Run.start(now, source), event = "recording")
                    progress = runProgress()
                    damage = null
                }
                beginStretch(now)
                captureFrom = now
                openRun = null
                issue = null
                syncSensors()
            } catch (error: Exception) {
                report(error, "Could not begin recording.")
                instance.stopSelf()
            }
            publish()
        }
    }

    fun serviceFailed(message: String) {
        worker.post {
            pendingStart = null
            issue = message
            publish()
        }
    }

    fun serviceStopped(instance: RecordingService) {
        worker.post {
            if (service !== instance) return@post
            service = null
            if (captureActive) interrupt(held.lastReceived ?: requireNotNull(run).checkpoint)
            syncSensors()
            publish()
        }
    }

    /** Opens a run that was never finished, whatever was recorded after it. */
    private fun recover() {
        recovered = false
        val found = try {
            store.unfinished().runs.firstOrNull()
        } catch (_: StorageError) {
            return // The notice says so, and the next tick tries again.
        }
        recovered = true
        if (found == null) return
        val saved = savedMetrics(found.id)
        run = found
        progress = saved?.progress
        if (captureActive) interrupt(found.checkpoint)
        if (found.state == "reviewing") openRun = saved?.openRun()
    }

    /**
     * The interruption has already happened, so it shows even if it can't be saved yet. If the app stops before
     * that, the next launch finds the run at its last checkpoint and gets here again.
     */
    private fun interrupt(at: Mark) {
        run = requireNotNull(run).interrupted(at, activeFrom)
        activeFrom = null
        captureFrom = null
        held.hold(recordingEvent("interrupted", Mark.now()))
        saveHeld(at, checkpoint = true)
    }

    private fun savedMetrics(id: String): LocalRunMetrics? = try {
        store.inspect(id)?.let(::LocalRunMetrics)
    } catch (_: Exception) {
        null // The run can still be resumed or saved. Its distance shows as unavailable.
    }

    /**
     * The store has set a damaged database aside. The runs it held can't be listed any more, but the open run is
     * written to the new one. Otherwise it could be neither reviewed nor discarded.
     */
    private fun recordingsDamaged() {
        damage = DamagedRecordings.NOTICE
        worker.post {
            run?.takeIf { hasUnfinishedRun() }?.let { current ->
                saveHeld(captureMark(current), checkpoint = true)
                if (current.state == "reviewing") savedMetrics(current.id)?.let {
                    issue = null
                    openRun = it.openRun()
                }
            }
            refreshHistory()
            publish()
        }
    }

    /** A failed write has a notice of its own, which goes away when a write works. */
    private fun report(error: Exception, fallback: String) {
        if (error is StorageError && storageFailure != null) return
        issue = error.message ?: fallback
    }

    private fun dispatchOnWorker(action: Action.ForRecorder) {
        when (action) {
            is Action.Press -> press(action)
            is Action.OpenRun -> open(action.run)
            Action.CloseRun -> openRun = null
            Action.RefreshHistory -> refreshHistory()
            is Action.SelectBelt -> {
                requireNoRun()
                belts.select(action.belt)
            }
        }
    }

    private fun press(press: Action.Press) {
        check(press.isFor(openRun)) { "This run is no longer open." }
        when (press.command) {
            Command.START, Command.START_WITHOUT_HEART_RATE -> startService(press.command)
            Command.PAUSE -> pause()
            Command.RESUME -> resume()
            Command.REVIEW -> review()
            Command.SAVE -> save()
            Command.DISCARD -> discard()
            Command.RETRY_SAVE -> { issue = null; run?.let { saveHeld(captureMark(it)) } }
            Command.FIND_GPS -> syncSensors()
            Command.FIND_BELTS -> {
                require(permissionBelt) { "Allow Nearby Devices to find your belt." }
                requireNoRun()
                belts.scan()
            }
            Command.FORGET_BELT -> {
                requireNoRun()
                belts.forget()
            }
            Command.SHOW_DIAGNOSTICS -> showDiagnostics()
            Command.EXPORT -> export(requireNotNull(press.run))
        }
    }

    private fun requireNoRun() = require(!hasUnfinishedRun()) { "Finish the current run before changing its belt." }

    private fun export(id: String) {
        val archive = requireNotNull(store.inspect(id))
        check(Run(archive.getJSONObject("run")).state == "saved") { "Save the run before sharing its recording." }
        export.set("better-run-$id.json" to archive.toString(2))
    }

    private fun hasUnfinishedRun() = run?.state in setOf("recording", "paused", "reviewing", "interrupted")

    private fun startService(command: Command) {
        require(foreground && permissionGPS) { "Allow precise location while Better Run is open." }
        require(pendingStart == null) { "The recording service is already starting." }
        val resuming = command == Command.RESUME
        if (!resuming) {
            require(!hasUnfinishedRun()) { "Finish or discard the current run first." }
            require(recovered) { "Better Run hasn’t been able to look for an unfinished run yet." }
            require(gpsReady) { "Wait for an accurate GPS fix." }
            if (command == Command.START && belts.chosen != null) {
                require(belts.ready) { "Wait for the belt or start without heart rate." }
            }
        }
        val useBelt = permissionBelt && if (resuming) run?.source != null else command == Command.START && belts.chosen != null
        val intent = Intent(context, RecordingService::class.java).putExtra("belt", useBelt)
        pendingStart = command
        try {
            context.startForegroundService(intent)
        } catch (error: RuntimeException) {
            pendingStart = null
            throw error
        }
    }

    private fun pause() {
        requireState("recording")
        commit(requireNotNull(run).next("paused", Mark.now(), activeFrom), event = "pause")
        activeFrom = null
    }

    private fun resume() {
        val current = requireState("paused", "interrupted", "reviewing")
        if (current.state == "paused" && service != null) {
            val now = Mark.now()
            commit(current.next("recording", now, beginInterval = true), event = "resume")
            beginStretch(now)
            return
        }
        startService(Command.RESUME)
    }

    private fun beginStretch(at: Mark) {
        activeFrom = at
        progress?.endStretch()
    }

    private fun review() {
        val current = requireState("recording", "paused", "interrupted", "reviewing")
        if (current.state != "reviewing") {
            val stopAt = if (current.state == "interrupted") current.checkpoint else Mark.now()
            commit(current.next("reviewing", stopAt, activeFrom), event = "reviewing")
            activeFrom = null
            captureFrom = null
            service?.stopSelf()
            syncSensors()
        }
        open(current.id)
    }

    private fun save() {
        val current = requireState("reviewing")
        commit(current.next("saved", current.checkpoint), event = "saved")
        openRun = null
        recover()
        refreshHistory()
        syncSensors()
    }

    private fun discard() {
        val current = requireState("reviewing", "interrupted")
        commit(current.next("discarded", current.checkpoint), event = "discarded")
        openRun = null
        recover()
        syncSensors()
    }

    private fun requireState(vararg allowed: String): Run {
        val current = requireNotNull(run) { "There is no recording yet." }
        check(current.state in allowed) { "This action is unavailable in ${current.state}." }
        return current
    }

    /**
     * Everything held goes into the same write as [next], so no state or checkpoint is ever saved ahead of a
     * reading that came before it. If the write fails, the run stays as it was and the readings stay held.
     */
    private fun commit(next: Run, event: String? = null, checkpoint: Boolean = true) {
        val stopped = held.isFull
        val last = listOfNotNull(event?.let { recordingEvent(it, Mark.now()) })
        try {
            held.save { readings -> store.commit(next, readings + last, checkpoint) }
        } catch (error: StorageError) {
            storageFailure = error.failure
            throw error
        }
        storageFailure = null
        run = next
        if (checkpoint) lastCheckpoint = next.checkpoint
        if (stopped) syncSensors()
    }

    /** Runs for every new reading and every tick, so a failed write is tried again without anyone asking. */
    private fun saveHeld(at: Mark, checkpoint: Boolean = checkpointDue(at)) {
        val current = run ?: return
        try {
            commit(current.next(current.state, at, activeFrom), checkpoint = checkpoint)
        } catch (_: StorageError) {
            // The notice says so, and what is held goes into the next write.
        }
    }

    /** An interrupted run ends at its checkpoint, whenever it's saved. */
    private fun captureMark(current: Run) = if (captureActive) Mark.now() else current.checkpoint

    private val ticker = object : Runnable {
        override fun run() {
            if (!recovered) {
                recover()
                if (recovered) refreshHistory()
            }
            val current = run
            if (current != null && (captureActive || !held.isEmpty)) {
                val at = captureMark(current)
                if (!held.isEmpty || checkpointDue(at)) saveHeld(at)
            }
            publish()
            worker.postDelayed(this, 1000L)
        }
    }

    private fun syncSensors() {
        val preview = foreground && tab == Tab.RECORD && !hasUnfinishedRun()
        val running = captureActive && captureFrom != null && !held.isFull
        val gps = permissionGPS && (running || preview)
        if (gps != locationAttached) {
            try {
                if (gps) {
                    checkNotNull(locations) { "GPS is unavailable on this device." }
                    locations.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, listener, worker.looper)
                    lastFix = locations.getLastKnownLocation(LocationManager.GPS_PROVIDER)
                } else locations?.removeUpdates(listener)
                locationAttached = gps
            } catch (error: RuntimeException) {
                issue = error.message ?: "GPS capture is unavailable."
            }
        }
        belts.setEnabled(permissionBelt && (preview || (running && run?.source != null)))
    }

    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            lastFix = location
            val capture = captureFrom
            val current = run
            if (captureActive && current != null && capture != null &&
                location.elapsedRealtimeNanos / 1_000_000_000.0 >= capture.uptime &&
                location.time / 1000.0 >= current.startedAt && location.hasAccuracy() &&
                location.accuracy.isFinite() && location.accuracy >= 0 &&
                location.latitude in -90.0..90.0 && location.longitude in -180.0..180.0) {
                val now = Mark.now()
                val evidence = json(
                    "id" to "gps:${location.elapsedRealtimeNanos}", "delivered" to now.encode(),
                    "observedAt" to location.time / 1000.0, "latitude" to location.latitude,
                    "longitude" to location.longitude, "horizontalAccuracy" to location.accuracy.toDouble(),
                    "altitude" to location.altitude.takeIf { location.hasAltitude() && it.isFinite() },
                    "verticalAccuracy" to location.verticalAccuracyMeters.toDouble().takeIf { location.hasVerticalAccuracy() && it.isFinite() },
                    "speed" to location.speed.toDouble().takeIf { location.hasSpeed() && it.isFinite() },
                    "course" to location.bearing.toDouble().takeIf { location.hasBearing() && it.isFinite() },
                    "source" to location.provider,
                )
                if (current.state == "recording") addLiveFix(location, now)
                accept(Reading("locations", evidence.getString("id"), evidence.toString(), now))
            }
            publish()
        }

        override fun onProviderDisabled(provider: String) { lastFix = null; publish() }
    }

    private fun addLiveFix(location: Location, now: Mark) {
        if (location.elapsedRealtimeNanos / 1_000_000_000.0 < (activeFrom?.uptime ?: Double.MAX_VALUE)) return
        val fix = Fix(location.latitude, location.longitude, location.accuracy.toDouble(), location.time / 1000.0)
        progress?.add(fix, activeSeconds(now))
    }

    private fun heartRateReceived(belt: Belt, packet: ByteArray, received: Mark) {
        if (captureActive && captureFrom != null && belt.source().getString("id") == run?.source?.getString("id")) {
            val evidence = HeartRateCapture.evidence(belt, packet, received)
            accept(Reading("heartRates", evidence.getString("id"), evidence.toString(), received))
        }
        publish()
    }

    /** The reading is held before anything is written, so a failed write can't lose it. */
    private fun accept(reading: Reading) {
        held.hold(reading)
        saveHeld(reading.received)
        if (held.isFull) {
            held.hold(recordingEvent("captureStopped", reading.received))
            syncSensors()
        }
    }

    private fun checkpointDue(at: Mark): Boolean {
        val checkpoint = lastCheckpoint ?: return true
        return checkpoint.epoch != at.epoch || at.uptime - checkpoint.uptime >= 5.0
    }

    private fun refreshHistory() {
        history = try {
            val saved = store.saved { LocalRunMetrics(it).activity() }
            RunHistory(saved.runs, saved.unreadable + store.unfinished().unreadable)
        } catch (_: StorageError) {
            history.readFailed()
        }
        damagedNote = DamagedRecordings.HISTORY_NOTE.takeIf { store.hasDamagedRecordings }
    }

    private fun open(id: String) {
        openRun = requireNotNull(savedMetrics(id)) { "This recording could not be reopened." }.openRun()
    }

    private fun showDiagnostics() {
        val belt = when {
            belts.ready -> "Belt ready"
            belts.chosen != null -> "Waiting for heart rate"
            else -> "No belt selected"
        }
        val sensors = listOf(gpsState().status, belt)
        val archive = run?.takeIf { hasUnfinishedRun() }?.let { store.inspect(it.id) }
        openRun = archive?.let { LocalRunMetrics(it).diagnostics(sensors, issue) } ?: OpenRun(
            OpenRun.Kind.DIAGNOSTICS,
            Screen.Run(
                id = "diagnostics", title = OpenRun.Kind.DIAGNOSTICS.title, date = null, distance = distanceOrUnavailable(null),
                pace = paceOrUnavailable(null, 0.0), activeTime = duration(0.0), elapsedTime = duration(0.0), route = emptyList(),
                heartRate = emptyList(), splits = emptyList(), notices = sensors + listOfNotNull(issue), issue = null,
                actions = OpenRun.Kind.DIAGNOSTICS.actions,
            ),
        )
    }

    private fun gpsState() = when {
        !permissionGPS -> GpsState.NO_PERMISSION
        locations?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false -> GpsState.OFF
        gpsReady -> GpsState.READY
        else -> GpsState.SEARCHING
    }

    private fun activeSeconds(now: Mark): Double {
        val current = run ?: return 0.0
        val from = activeFrom ?: return current.activeSeconds
        val intervals = current.body.getJSONArray("intervals")
        val committed = intervals.getJSONObject(intervals.length() - 1).getDouble("seconds")
        return current.activeSeconds - committed + (now.uptime - from.uptime).coerceAtLeast(0.0)
    }

    private fun currentStorageNotice() = storageFailure?.let {
        storageNotice(it, when {
            run?.state == "paused" -> Capture.PAUSED
            captureActive && held.isFull -> Capture.STOPPED
            captureActive -> Capture.RUNNING
            held.hasObservations -> Capture.ENDED
            else -> Capture.IDLE
        })
    } ?: "Better Run can’t open the runs on this phone yet. It keeps trying. If storage is full, free some space.".takeUnless { recovered }

    private fun publish() {
        val state = run?.state
        val live = progress.takeIf { captureActive }
        val gps = gpsState()
        val fix = lastFix?.takeIf { permissionGPS && it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0 }
        val storageNotice = currentStorageNotice()
        val alert = storageNotice ?: damage
        val otherNotices = listOfNotNull(damage.takeUnless { it == alert }, issue)
        val seconds = activeSeconds(Mark.now())
        val canRetrySave = storageFailure != null && !held.isEmpty
        val belt = BeltState(
            belts.chosen?.name, belts.ready, belts.lastReading?.first, belts.issue, belts.found.map { NearbyBelt(it.address, it.name) },
        )
        val accuracy = fix?.accuracy?.toInt()
        val recorder = when (state) {
            "recording", "paused" ->
                runningScreen(state == "paused", seconds, live, gps, accuracy, belt, canRetrySave, alert, otherNotices)
            "interrupted", "reviewing" -> recoveryScreen(
                if (state == "reviewing") Stopped.FINISHED else Stopped.INTERRUPTED,
                seconds, progress?.metres, canRetrySave, listOfNotNull(alert) + otherNotices,
            )
            else -> readyScreen(gps, accuracy, belt, canStart = recovered, alert, otherNotices)
        }
        // A review covers the Record tab, so it shows the alert too.
        val shownRun = openRun?.let { if (it.kind == OpenRun.Kind.REVIEW) it.copy(screen = it.screen.copy(issue = alert)) else it }
        content = Content(
            recorder, Screen.History(history.issue, damagedNote, history.runs), shownRun, gps,
            fix?.let { Coordinate(it.latitude, it.longitude) }, live?.let { liveRoute(it.route) }.orEmpty(),
        )
    }

    init {
        worker.post {
            recover()
            refreshHistory()
            publish()
            worker.postDelayed(ticker, 1000L)
        }
    }

    companion object {
        private var instance: RecordingController? = null

        @Synchronized
        fun get(context: Context) = instance ?: RecordingController(context.applicationContext).also { instance = it }
    }
}
