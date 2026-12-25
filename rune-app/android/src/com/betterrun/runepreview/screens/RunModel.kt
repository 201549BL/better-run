package com.betterrun.runepreview.screens

import com.betterrun.runepreview.json.JsonError
import com.betterrun.runepreview.recorder.DamagedRecordings
import com.betterrun.runepreview.recorder.HeartRateChoice
import com.betterrun.runepreview.recorder.Recorder
import com.betterrun.runepreview.recorder.RecordingCodec
import com.betterrun.runepreview.recorder.RunHistory
import com.betterrun.runepreview.recorder.RunState
import com.betterrun.runepreview.recorder.RunStore
import com.betterrun.runepreview.recorder.StorageError

/** How the phone's sensors are doing. */
internal data class Sensors(
    val gps: GpsState,
    /** Android refused to turn GPS on. */
    val gpsFailed: Boolean,
    val accuracyMetres: Int?,
    val location: Coordinate?,
    val belt: BeltState,
)

/** A file that the runner chooses a place for. */
internal data class Export(val name: String, val text: String)

/** What the runner sees of the recorder: the open page, History, and why something didn't happen. */
internal class RunModel(private val recorder: Recorder, private val store: RunStore) {
    private var tab = Tab.RECORD
    private var open: OpenRun? = null
    private var history = RunHistory<Activity>()

    /**
     * Why the last thing the runner asked for didn't happen. It stays until they do something else. What the
     * recorder does by itself can't clear it, because their run still isn't saved, started or discarded.
     */
    private var failure: Failure? = null

    /** A damaged database was set aside since the last run started. */
    private var isDamageNew = false

    fun launch() {
        recorder.recover()
        showReview()
        refreshHistory()
    }

    // ── What the runner asks for ──

    /** Forgets an earlier failure. False if the action came too late, because the page it was on is gone. */
    fun begins(action: Action.ForRecorder): Boolean {
        if (action is Action.Press && !action.isFor(open)) return false
        failure = null
        return true
    }

    fun show(shown: Tab) {
        tab = shown
        failure = null
    }

    fun start(heartRate: HeartRateChoice, localOffsetSeconds: Int) = attempt(Attempt.START) {
        recorder.start(heartRate, localOffsetSeconds)
        if (recorder.isCapturing) isDamageNew = false
        showReview()
    }

    fun pause() = attempt(Attempt.PAUSE, recorder::pause)

    fun resume() = attempt(Attempt.RESUME) {
        recorder.resume()
        showReview()
    }

    fun review() = attempt(Attempt.FINISH) {
        recorder.review()
        showReview()
    }

    fun save() = attempt(Attempt.SAVE) {
        recorder.save()
        showReview()
        refreshHistory()
    }

    fun discard() = attempt(Attempt.DISCARD) {
        recorder.discard()
        showReview()
    }

    fun openRun(id: String) = attempt(Attempt.OPEN) {
        val recording = store.recording(id)
        if (recording == null) failed(Attempt.OPEN, Reason.MISSING) else open = finishedPage(recording)
    }

    fun closeRun() {
        open = null
    }

    fun refreshHistory() {
        history = try {
            val saved = store.saved(::activity)
            RunHistory(saved.runs, saved.unreadable + store.unfinished().unreadable)
        } catch (_: StorageError) {
            history.readFailed()
        }
    }

    /** Null if the run can't be read. Then its page says why. */
    fun export(id: String): Export? {
        var export: Export? = null
        attempt(Attempt.EXPORT) {
            val recording = store.recording(id)
            if (recording == null) failed(Attempt.EXPORT, Reason.MISSING)
            else export = Export("better-run-$id.json", RecordingCodec.encode(recording).encodeForReading())
        }
        return export
    }

    fun showDiagnostics(sensors: Sensors) = attempt(Attempt.OPEN) {
        val belt = when {
            sensors.belt.ready -> "Belt ready"
            sensors.belt.name != null -> "Waiting for heart rate"
            else -> "No belt selected"
        }
        val recording = recorder.run?.takeIf { recorder.hasUnfinishedRun }?.let { store.recording(it.id) }
        open = diagnosticsPage(recording, listOf(sensors.gps.status, belt))
    }

    /** The phone couldn't do its part. */
    fun failed(attempt: Attempt, reason: Reason) {
        failure = Failure(attempt, reason)
    }

    private fun attempt(attempt: Attempt, work: () -> Unit) {
        try {
            work()
        } catch (error: StorageError) {
            failed(attempt, error.failure.reason)
        } catch (_: JsonError) {
            failed(attempt, Reason.UNREADABLE)
        }
    }

    /** The page of the run under review covers the tabs, whenever there is one. */
    private fun showReview() {
        open = null
        recorder.run?.takeIf { it.state == RunState.REVIEWING }?.let { openRun(it.id) }
    }

    // ── What the phone reports ──

    fun tick() {
        val hadRecovered = recorder.hasRecovered
        recorder.tick()
        if (hadRecovered || !recorder.hasRecovered) return
        showReview()
        refreshHistory()
    }

    /** The store calls this in the middle of something else, so [storeStartedOver] follows when that is done. */
    fun recordingsDamaged() {
        isDamageNew = true
    }

    fun storeStartedOver() {
        recorder.storeStartedOver()
        if (recorder.run?.state == RunState.REVIEWING) showReview()
        refreshHistory()
    }

    /** Everything there is to show right now. */
    fun content(sensors: Sensors): Content {
        val message = failure?.message
        // When no readings are waiting, the storage notice only says the same as a failed action.
        val isRepeated = failure?.reason?.isAboutStorage == true && !recorder.canRetrySaving
        val alerts = listOfNotNull(
            recorder.storageNotice.takeUnless { isRepeated },
            message.takeIf { open == null && tab == Tab.RECORD },
            DamagedRecordings.NOTICE.takeIf { isDamageNew },
        )
        val live = recorder.progress.takeIf { recorder.isCapturing }
        return Content(
            recorder = recorderScreen(sensors, alerts),
            history = Screen.History(
                issue = message.takeIf { open == null && tab == Tab.HISTORY } ?: history.issue,
                note = DamagedRecordings.HISTORY_NOTE.takeIf { store.hasDamagedRecordings },
                runs = history.runs,
            ),
            // A review covers the Record tab, so it shows the alert too.
            openRun = open?.let {
                it.copy(screen = it.screen.copy(issue = message ?: alerts.firstOrNull().takeIf { _ -> it.kind == OpenRun.Kind.REVIEW }))
            },
            gps = sensors.gps,
            location = sensors.location,
            route = live?.let { liveRoute(it.route) }.orEmpty(),
        )
    }

    private fun recorderScreen(sensors: Sensors, alerts: List<String>): Screen.Recorder {
        val alert = alerts.firstOrNull()
        val notices = alerts.drop(1) + listOfNotNull(GPS_FAILED.takeIf { sensors.gpsFailed })
        val seconds = recorder.activeSeconds
        return when (recorder.run?.state) {
            RunState.RECORDING, RunState.PAUSED -> runningScreen(
                recorder.run?.state == RunState.PAUSED, seconds, recorder.progress, sensors.gps, sensors.accuracyMetres, sensors.belt,
                recorder.canRetrySaving, alert, notices,
            )
            RunState.INTERRUPTED ->
                recoveryScreen(Stopped.INTERRUPTED, seconds, recorder.progress?.metres, recorder.canRetrySaving, listOfNotNull(alert) + notices)
            RunState.REVIEWING ->
                recoveryScreen(Stopped.FINISHED, seconds, recorder.progress?.metres, recorder.canRetrySaving, listOfNotNull(alert) + notices)
            RunState.SAVED, RunState.DISCARDED, null ->
                readyScreen(sensors.gps, sensors.accuracyMetres, sensors.belt, canStart = recorder.hasRecovered, alert, notices)
        }
    }

    private companion object {
        const val GPS_FAILED = "This phone can’t find its position right now. Better Run keeps trying."
    }
}
