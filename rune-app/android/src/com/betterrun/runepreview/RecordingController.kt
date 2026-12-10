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
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicReference

/** The worker is both the native callback queue and the recorder's stop fence. */
@SuppressLint("MissingPermission") // The activity supplies the current Android permissions.
internal class RecordingController private constructor(private val context: Context) {
    private val worker = Handler(HandlerThread("Better Run recorder").apply { start() }.looper)
    private val locations = context.getSystemService(LocationManager::class.java)
    private val store = RecordingStore(context)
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
    private var saved = JSONArray()
    private var detail: JSONObject? = null
    private var service: RecordingService? = null
    private var pendingObservation: Triple<String, JSONObject, Mark>? = null
    private var liveMetres: Double? = null
    private var lastLiveFix: Location? = null
    private val liveDisplay = LiveRunDisplay()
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
                issue = error.message ?: "The recording action could not finish."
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
                    val resumed = requireNotNull(run).next("recording", now, beginInterval = true)
                    resumed.body.put("generation", java.util.UUID.randomUUID().toString())
                    commit(resumed, event = "resume", checkpoint = true)
                } else {
                    val source = if (command == "startWithoutHeartRate") null else belts.chosen?.source()
                    commit(Run.start(now, source), event = "recording", checkpoint = true)
                    liveMetres = null
                }
                activeFrom = now
                captureFrom = now
                lastLiveFix = null
                detailID = null
                detail = null
                issue = null
                syncSensors()
            } catch (error: Exception) {
                issue = error.message ?: "Could not begin recording."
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
            if (captureActive) {
                activeFrom = null
                captureFrom = null
                try {
                    commit(requireNotNull(run).recover(), event = "interrupted", checkpoint = true)
                } catch (error: Exception) {
                    issue = error.message ?: "Could not mark the run interrupted."
                }
            }
            syncSensors()
            publish()
        }
    }

    private fun recover() {
        try {
            run = store.latest()
            val latest = run
            if (latest?.state in setOf("recording", "paused")) {
                commit(requireNotNull(latest).recover(), event = "interrupted", checkpoint = true)
            }
            refreshHistory()
            if (run?.state == "reviewing") showDetail(requireNotNull(run).id)
        } catch (error: Exception) {
            issue = error.message ?: "Could not reopen local recordings."
        }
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
            "retry" -> { flushObservation(); syncSensors(); issue = null }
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
        flushObservation()
        commit(requireNotNull(run).next("paused", Mark.now(), activeFrom), event = "pause", checkpoint = true)
        activeFrom = null
        lastLiveFix = null
    }

    private fun resume() {
        val current = requireState("paused", "interrupted", "reviewing")
        flushObservation()
        if (current.state == "paused" && service != null) {
            val now = Mark.now()
            commit(requireNotNull(run).next("recording", now, beginInterval = true), event = "resume", checkpoint = true)
            activeFrom = now
            lastLiveFix = null
            return
        }
        startService("resume")
    }

    private fun review() {
        val current = requireState("recording", "paused", "interrupted", "reviewing")
        if (current.state != "reviewing") {
            flushObservation()
            val last = requireNotNull(run)
            val stopAt = if (last.state == "interrupted") last.checkpoint else Mark.now()
            commit(last.next("reviewing", stopAt, activeFrom), event = "reviewing", checkpoint = true)
            activeFrom = null
            captureFrom = null
            lastLiveFix = null
            service?.stopSelf()
            syncSensors()
        }
        showDetail(current.id)
    }

    private fun save() {
        val current = requireState("reviewing")
        commit(current.next("saved", current.checkpoint), event = "saved", checkpoint = true)
        detailID = null
        detail = null
        refreshHistory()
        syncSensors()
    }

    private fun discard() {
        val current = requireState("reviewing", "interrupted")
        commit(current.next("discarded", current.checkpoint), event = "discarded", checkpoint = true)
        pendingObservation = null
        detailID = null
        detail = null
        syncSensors()
    }

    private fun requireState(vararg allowed: String): Run {
        val current = requireNotNull(run) { "There is no recording yet." }
        check(current.state in allowed) { "This action is unavailable in ${current.state}." }
        return current
    }

    private fun commit(next: Run, observation: Pair<String, JSONObject>? = null, event: String? = null, checkpoint: Boolean = false) {
        store.commit(next, observation, event, checkpoint)
        run = next
        if (checkpoint) lastCheckpoint = next.checkpoint
    }

    private val ticker = object : Runnable {
        override fun run() {
            val current = run
            if (captureActive && captureFrom != null && pendingObservation == null && current != null) {
                val now = Mark.now()
                if (checkpointDue(now)) {
                    try {
                        commit(current.next(current.state, now, activeFrom), checkpoint = true)
                    } catch (error: Exception) {
                        issue = error.message ?: "Could not checkpoint the recording."
                    }
                }
            }
            publish()
            worker.postDelayed(this, 1000L)
        }
    }

    private fun syncSensors() {
        val preview = foreground && page == "record" && !hasUnfinishedRun()
        val running = captureActive && captureFrom != null && pendingObservation == null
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
                if (acceptObservation("locations", evidence, now) && current.state == "recording") addLiveFix(location)
            }
            publish()
        }

        override fun onProviderDisabled(provider: String) { lastFix = null; publish() }
    }

    private fun addLiveFix(location: Location) {
        if (location.accuracy !in 0f..30f || location.elapsedRealtimeNanos / 1_000_000_000.0 < (activeFrom?.uptime ?: Double.MAX_VALUE)) {
            lastLiveFix = null
            return
        }
        val previous = lastLiveFix
        if (previous != null) {
            val delta = (location.elapsedRealtimeNanos - previous.elapsedRealtimeNanos) / 1_000_000_000.0
            val metres = previous.distanceTo(location).toDouble()
            if (delta > 0 && delta <= 15.0 && metres <= delta * 12.0) liveMetres = (liveMetres ?: 0.0) + metres
        }
        lastLiveFix = location
    }

    private fun heartRateReceived(belt: Belt, packet: ByteArray, received: Mark) {
        if (captureActive && captureFrom != null && belt.source().getString("id") == run?.source?.getString("id")) {
            acceptObservation("heartRates", HeartRateCapture.evidence(belt, packet, received), received)
        }
        publish()
    }

    private fun acceptObservation(kind: String, body: JSONObject, received: Mark): Boolean {
        if (pendingObservation != null) return false
        pendingObservation = Triple(kind, body, received)
        return try {
            flushObservation()
            true
        } catch (error: Exception) {
            issue = error.message ?: "Local storage is unavailable. Capture is paused until you retry."
            syncSensors()
            false
        }
    }

    private fun flushObservation() {
        val (kind, body, received) = pendingObservation ?: return
        val current = requireNotNull(run)
        val updated = current.next(current.state, received, activeFrom)
        commit(updated, kind to body, checkpoint = checkpointDue(received))
        pendingObservation = null
    }

    private fun checkpointDue(at: Mark): Boolean {
        val checkpoint = lastCheckpoint ?: return true
        return checkpoint.epoch != at.epoch || at.uptime - checkpoint.uptime >= 5.0
    }

    private fun refreshHistory() {
        saved = JSONArray(store.saved().mapNotNull { stored -> store.inspect(stored.id)?.let { LocalRunMetrics(it).summary() } })
    }

    private fun showDetail(id: String) {
        val archive = requireNotNull(store.inspect(id)) { "This recording could not be reopened." }
        detail = LocalRunMetrics(archive).detail()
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

    private fun publish() {
        val current = run
        val state = current?.state?.takeUnless { it == "saved" || it == "discarded" } ?: "ready"
        val now = Mark.now()
        val runningSeconds = activeFrom?.let { (now.uptime - it.uptime).coerceAtLeast(0.0) } ?: 0.0
        val intervals = current?.body?.getJSONArray("intervals")
        val committedActiveInterval = if (state == "recording" && intervals != null && intervals.length() > 0) {
            intervals.getJSONObject(intervals.length() - 1).getDouble("seconds")
        } else 0.0
        val active = (current?.activeSeconds ?: 0.0) - committedActiveInterval + runningSeconds
        val showLiveRun = state == "recording" || state == "paused"
        val liveDistance = if (showLiveRun) liveMetres ?: 0.0 else 0.0
        liveDisplay.update(current?.id?.takeIf { showLiveRun }, lastLiveFix, liveDistance, active)
        val mapFix = lastFix?.takeIf { permissionGPS && it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0 }
        val controls = JSONArray()
        when (state) {
            "ready" -> {
                if (belts.chosen == null || belts.ready) controls.put(action("start", "Start", gpsReady, "primary"))
                else controls.put(action("startWithoutHeartRate", "Start without heart rate", gpsReady, "primary"))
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
        if (pendingObservation != null) controls.put(action("retry", "Retry saving samples"))
        if (liveMetres != null && state == "recording") controls.put(action("recordMap", "Recording map"))
        if (state != "reviewing") controls.put(action("diagnostics", "Recording diagnostics"))
        val notices = JSONArray()
        issue?.let { notices.put(it) }
        if (pendingObservation != null) notices.put("Capture is paused while local storage is unavailable.")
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
            "distance" to distance(liveMetres.takeUnless { state == "ready" }),
            "pace" to pace(liveMetres.takeUnless { state == "ready" }, active), "gpsStatus" to gpsStatus(),
            "gpsReady" to gpsReady, "gpsSettings" to (!permissionGPS || locations?.isProviderEnabled(LocationManager.GPS_PROVIDER) == false),
            "gpsAccuracy" to mapFix?.takeIf { gpsReady }?.let { "${it.accuracy.toInt()} m" },
            "location" to mapFix?.let(::locationPoint), "route" to liveDisplay.route(),
            "beltStatus" to beltStatus(), "beltName" to belts.chosen?.name,
            "heartRate" to belts.lastReading?.first?.takeIf { belts.ready }?.let { "$it bpm" },
            "browsingBelts" to belts.browsing, "beltIssue" to belts.issue,
            "candidates" to JSONArray(belts.found.map(Belt::describe)), "canSelectBelt" to !hasUnfinishedRun(),
            "notices" to notices, "actions" to controls, "splits" to liveDisplay.splits(liveDistance, active),
            "splitPace" to liveDisplay.splitPace(liveDistance, active),
        )
        val history = json("signedIn" to false, "loading" to false, "loaded" to true, "hasMore" to false,
            "local" to true, "runs" to saved, "pending" to JSONArray())
        val account = json("configured" to false, "signedIn" to false, "busy" to false, "challengeReady" to false,
            "note" to "Android recordings stay on this device. Cloud backup needs Sign in with Apple for Android.",
            "unassigned" to JSONArray())
        snapshot = json("record" to record, "history" to history, "account" to account, "detail" to detail).toString()
    }

    init {
        worker.post {
            recover()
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
