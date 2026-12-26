package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test

class RecordingGesturePolicyTest {
    @Test fun stalePermissionNeverStarts() {
        val p = RecordingGesturePolicy()
        assertEquals(RecordingGesturePolicy.Action.REQUEST_PERMISSION, p.begin())
        val id = p.epoch!!
        assertEquals(RecordingGesturePolicy.Action.CANCEL, p.release())
        assertEquals(RecordingGesturePolicy.Action.NONE, p.permission(id, true))
        assertEquals(RecordingGesturePolicy.Phase.IDLE, p.phase)
    }
    @Test fun lockReleaseThenStopProducesReview() {
        val p = RecordingGesturePolicy()
        p.begin(); val id = p.epoch!!; p.permission(id, true)
        p.drag(-10f, -70f)
        assertEquals(RecordingGesturePolicy.Phase.LOCKED, p.phase)
        assertEquals(RecordingGesturePolicy.Action.NONE, p.release())
        assertEquals(RecordingGesturePolicy.Action.FINISH_FOR_REVIEW, p.finish())
        p.finished(id, true)
        assertEquals(RecordingGesturePolicy.Phase.REVIEW, p.phase)
    }
    @Test fun cancelAndActualMeter() {
        val p = RecordingGesturePolicy()
        p.begin(); p.permission(p.epoch!!, true)
        assertEquals(RecordingGesturePolicy.Action.CANCEL, p.drag(-90f, -20f))
        val wave = RecordingWaveform()
        assertTrue(wave.bars().isEmpty())
        wave.add(0); wave.add(32767); wave.add(-1)
        assertEquals(listOf(0f,1f), wave.bars(2))
    }
}
