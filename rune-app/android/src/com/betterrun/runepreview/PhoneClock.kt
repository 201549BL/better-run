package com.betterrun.runepreview

import android.os.SystemClock
import com.betterrun.runepreview.recorder.Clock
import com.betterrun.runepreview.recorder.Mark
import java.util.UUID

internal object PhoneClock : Clock {
    private val epoch = UUID.randomUUID().toString()

    override fun now() = Mark(System.currentTimeMillis() / 1000.0, SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0, epoch)
}
