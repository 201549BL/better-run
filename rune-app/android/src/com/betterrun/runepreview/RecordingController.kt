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
import org.json.JSONArray
import org.json.JSONObject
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
    private var page = "record"
    private var issue: String? = null
    private var pendingStart: String? = null
    private var detailID: String? = null
    private var history = RunHistory<JSONObject>()
    private var damagedNote: String? = null
    private var detail: JSONObject? = null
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
    @Volatile var snapshot = "{}"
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

    fun dispatch(command: JSONObject) {
        worker.post {
            try {
                dispatchOnWorker(command)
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
                if (command == "resume") {
                    val current = requireNotNull(run)
                    val resumed = current.next("recording", now, beginInterval = true)
                    resumed.body.put("generation", java.util.UUID.randomUUID().toString())
                    if (progress == null) progress = savedMetrics(current.id)?.progress
                    commit(resumed, event = "resume")
                } else {
                    val source = if (command == "startWithoutHeartRate") null else belts.chosen?.source()
                    commit(Run.start(now, source), event = "recording")
                    progress = runProgress()
                    damage = null
                }
                beginStretch(now)
                captureFrom = now
                detailID = null
                detail = null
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
        if (found.state == "reviewing" && saved != null) showDetail(found.id, saved)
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
                    showDetail(current.id, it)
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

    private fun dispatchOnWorker(command: JSONObject) {
        val kind = command.getString("kind")
        val id = command.optString("id")
        if (kind in setOf("resumeRun", "saveRun", "discardRun") && id.isNotEmpty()) {
            check(run?.id == id) { "This run is no longer open." }
        }
        when (kind) {
            "openRecord" -> { page = "record"; syncSensors() }
            "openHistory" -> { page = "history"; syncSensors() }
            "openAccount" -> { page = "account"; syncSensors() }
            "findGps" -> syncSensors()
            "browseBelts" -> {
                require(permissionBelt) { "Allow Nearby Devices to find your belt." }
                require(!hasUnfinishedRun()) { "Finish the current run before changing its belt." }
                belts.scan()
            }
            "selectBelt" -> {
                require(!hasUnfinishedRun()) { "Finish the current run before changing its belt." }
                belts.select(id.ifEmpty { command.optString("value") })
            }
            "forgetBelt" -> {
                require(!hasUnfinishedRun()) { "Finish the current run before changing its belt." }
                belts.forget()
            }
            "start", "startWithoutHeartRate" -> startService(kind)
            "pause" -> pause()
            "resume", "resumeRun" -> resume()
            "finish", "reviewRun" -> review()
            "retry" -> { issue = null; run?.let { saveHeld(captureMark(it)) } }
            "discardInterrupted", "discardRun" -> discard()
            "saveRun" -> save()
            "openRun" -> showDetail(id)
            "recordMap", "diagnostics" -> showRecordingInfo(kind)
            "closeDetail" -> { detailID = null; detail = null }
            "refreshHistory", "retryResults" -> refreshHistory()
            "exportRun" -> {
                val archive = requireNotNull(store.inspect(id.ifEmpty { requireNotNull(detailID) }))
                val stored = Run(archive.getJSONObject("run"))
                check(stored.state == "saved") { "Save the run before sharing its recording." }
                export.set("better-run-${stored.id}.json" to archive.toString(2))
            }
        }
    }

    private fun hasUnfinishedRun() = run?.state in setOf("recording", "paused", "reviewing", "interrupted")

    private fun startService(command: String) {
        require(foreground && permissionGPS) { "Allow precise location while Better Run is open." }
        require(pendingStart == null) { "The recording service is already starting." }
        val resuming = command == "resume"
        if (!resuming) {
            require(!hasUnfinishedRun()) { "Finish or discard the current run first." }
            require(recovered) { "Better Run hasn’t been able to look for an unfinished run yet." }
            require(gpsReady) { "Wait for an accurate GPS fix." }
            if (command == "start" && belts.chosen != null) {
                require(belts.ready) { "Wait for the belt or start without heart rate." }
            }
        }
        val useBelt = permissionBelt && if (resuming) run?.source != null else command == "start" && belts.chosen != null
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
        startService("resume")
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
        showDetail(current.id)
    }

    private fun save() {
        val current = requireState("reviewing")
        commit(current.next("saved", current.checkpoint), event = "saved")
        detailID = null
        detail = null
        recover()
        refreshHistory()
        syncSensors()
    }

    private fun discard() {
        val current = requireState("reviewing", "interrupted")
        commit(current.next("discarded", current.checkpoint), event = "discarded")
        detailID = null
        detail = null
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
        val preview = foreground && page == "record" && !hasUnfinishedRun()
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
            val saved = store.saved { LocalRunMetrics(it).summary() }
            RunHistory(saved.runs, saved.unreadable + store.unfinished().unreadable)
        } catch (_: StorageError) {
            history.readFailed()
        }
        damagedNote = DamagedRecordings.HISTORY_NOTE.takeIf { store.hasDamagedRecordings }
    }

    private fun showDetail(id: String) {
        showDetail(id, requireNotNull(savedMetrics(id)) { "This recording could not be reopened." })
    }

    private fun showDetail(id: String, metrics: LocalRunMetrics) {
        detail = metrics.detail()
        detailID = id
    }

    private fun showRecordingInfo(kind: String) {
        val current = run?.takeIf { hasUnfinishedRun() }
        val archive = current?.let { store.inspect(it.id) }
        val summary = archive?.let { LocalRunMetrics(it).detail() } ?: json(
            "id" to "diagnostics", "date" to "", "distance" to "Unavailable", "pace" to "Unavailable",
            "activeTime" to "0:00:00", "elapsedTime" to "0:00:00",
        )
        val title = if (kind == "recordMap") "Recording route" else "Recording diagnostics"
        val notices = JSONArray()
        if (kind == "diagnostics") {
            notices.put(gpsStatus())
            notices.put(beltStatus())
            if (archive != null) {
                notices.put("${archive.getJSONArray("locations").length()} committed GPS fixes")
                notices.put("${archive.getJSONArray("heartRates").length()} committed heart-rate packets")
            }
            issue?.let { notices.put(it) }
        }
        detail = summary.put("title", title).put("notices", notices).put("actions", JSONArray()).put("isReview", true)
        detailID = null
    }

    private fun gpsStatus() = when {
        !permissionGPS -> "Precise location permission is needed"
        locations?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false -> "Turn on device location"
        gpsReady -> "GPS ready"
        else -> "Looking for GPS"
    }

    private fun beltStatus() = when {
        belts.ready -> "Belt ready"
        belts.chosen != null -> "Waiting for heart rate"
        else -> "No belt selected"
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
            captureActive && held.isFull -> Capture.STOPPED
            captureActive -> Capture.RUNNING
            held.hasObservations -> Capture.ENDED
            else -> Capture.IDLE
        })
    } ?: "Better Run can’t open the runs on this phone yet. It keeps trying. If storage is full, free some space.".takeUnless { recovered }

    private fun publish() {
        val current = run
        val state = current?.state?.takeUnless { it == "saved" || it == "discarded" } ?: "ready"
        val active = activeSeconds(Mark.now())
        val shown = progress.takeUnless { state == "ready" }
        val live = shown.takeIf { state == "recording" || state == "paused" }
        val mapFix = lastFix?.takeIf { permissionGPS && it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0 }
        val controls = JSONArray()
        when (state) {
            "ready" -> {
                if (belts.chosen == null || belts.ready) controls.put(action("start", "Start", gpsReady && recovered, "primary"))
                else controls.put(action("startWithoutHeartRate", "Start without heart rate", gpsReady && recovered, "primary"))
                if (!permissionGPS) controls.put(action("findGps", "Allow location"))
                else if (locations?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false) controls.put(action("findGps", "Turn on location"))
                controls.put(action("browseBelts", "Find heart-rate belts"))
                if (belts.chosen != null) controls.put(action("forgetBelt", "Forget belt"))
            }
            "recording" -> controls.put(action("pause", "Pause")).put(action("finish", "Finish", style = "primary"))
            "paused" -> controls.put(action("resume", "Resume")).put(action("finish", "Finish", style = "primary"))
            "interrupted" -> controls.put(action("resume", "Resume recording")).put(action("reviewRun", "Review and save", style = "primary"))
                .put(action("discardInterrupted", "Discard run", style = "destructive"))
            "reviewing" -> controls.put(action("reviewRun", "Review run", style = "primary"))
        }
        if (storageFailure != null && !held.isEmpty) controls.put(action("retry", "Retry saving samples"))
        if (shown?.metres != null && state == "recording") controls.put(action("recordMap", "Recording map"))
        if (state != "reviewing") controls.put(action("diagnostics", "Recording diagnostics"))
        val storageNotice = currentStorageNotice()
        val alert = storageNotice ?: damage
        val notices = JSONArray(listOfNotNull(storageNotice, damage, issue))
        val stateTitle = when (state) {
            "recording" -> "Recording"
            "paused" -> "Paused"
            "interrupted" -> "Recording interrupted"
            "reviewing" -> "Ready to review"
            else -> if (gpsReady) "Ready to run" else "Getting ready"
        }
        val record = json(
            "state" to state, "stateTitle" to stateTitle, "busy" to (pendingStart != null),
            "activeTime" to duration(if (state == "ready") 0.0 else active),
            "distance" to distance(shown?.metres), "pace" to pace(shown?.metres, active), "gpsStatus" to gpsStatus(),
            "gpsReady" to gpsReady, "gpsSettings" to (!permissionGPS || locations?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false),
            "gpsAccuracy" to mapFix?.takeIf { gpsReady }?.let { "${it.accuracy.toInt()} m" },
            "location" to mapFix?.let { json("lat" to it.latitude, "lon" to it.longitude) }, "route" to live?.let(::liveRoute),
            "beltStatus" to beltStatus(), "beltName" to belts.chosen?.name,
            "heartRate" to belts.lastReading?.first?.takeIf { belts.ready }?.let { "$it bpm" },
            "browsingBelts" to belts.browsing, "beltIssue" to belts.issue,
            "candidates" to JSONArray(belts.found.map(Belt::describe)), "canSelectBelt" to !hasUnfinishedRun(),
            "alert" to alert, "notices" to notices, "actions" to controls,
            "splits" to live?.let { liveSplits(it, active) }, "splitPace" to live?.let { liveSplitPace(it, active) },
        )
        val historyPage = json("signedIn" to false, "loading" to false, "loaded" to history.loaded, "hasMore" to false,
            "local" to true, "runs" to JSONArray(history.runs), "pending" to JSONArray(),
            "issue" to history.issue, "note" to damagedNote)
        val account = json("configured" to false, "signedIn" to false, "busy" to false, "challengeReady" to false,
            "note" to "Android recordings stay on this device. Cloud backup needs Sign in with Apple for Android.",
            "unassigned" to JSONArray())
        // A review covers the recording screen, so it shows the alert too.
        if (state == "reviewing" && detailID == current?.id) detail?.put("issue", alert)
        snapshot = json("record" to record, "history" to historyPage, "account" to account, "detail" to detail).toString()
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
