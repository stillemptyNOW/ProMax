package io.github.stillemptynow.promax

import java.util.UUID
import kotlin.math.abs
import kotlin.math.min

/** Local gesture state. Releasing a recording stops for review, never sends. */
internal class RecordingGesturePolicy {
    enum class Phase { IDLE, REQUESTING, HELD, LOCKED, FINISHING, REVIEW }
    enum class Action { NONE, REQUEST_PERMISSION, START_CAPTURE, CANCEL, FINISH_FOR_REVIEW }
    var phase = Phase.IDLE; private set
    var epoch: UUID? = null; private set
    fun begin(): Action {
        if (phase != Phase.IDLE) return Action.NONE
        epoch = UUID.randomUUID(); phase = Phase.REQUESTING
        return Action.REQUEST_PERMISSION
    }
    fun permission(id: UUID, granted: Boolean): Action {
        if (phase != Phase.REQUESTING || epoch != id) return Action.NONE
        if (!granted) return reset(Action.CANCEL)
        phase = Phase.HELD
        return Action.START_CAPTURE
    }
    /** Coordinates in dp relative to the beginning of the gesture, not pixels. */
    fun drag(x: Float, y: Float): Action {
        if (phase != Phase.HELD || !x.isFinite() || !y.isFinite()) return Action.NONE
        if (x <= -85 && abs(x) > abs(y)) return reset(Action.CANCEL)
        if (y <= -65 && abs(y) >= abs(x)) phase = Phase.LOCKED
        return Action.NONE
    }
    fun release(): Action = when (phase) {
        Phase.REQUESTING -> reset(Action.CANCEL)
        Phase.HELD -> finish()
        else -> Action.NONE
    }
    fun finish(): Action {
        if (phase != Phase.HELD && phase != Phase.LOCKED) return Action.NONE
        phase = Phase.FINISHING
        return Action.FINISH_FOR_REVIEW
    }
    fun finished(id: UUID, valid: Boolean): Action {
        if (epoch != id || phase != Phase.FINISHING) return Action.NONE
        if (!valid) return reset(Action.CANCEL)
        phase = Phase.REVIEW
        return Action.NONE
    }
    fun cancel(): Action = if (phase == Phase.IDLE) Action.NONE else reset(Action.CANCEL)
    fun resetAfterExplicitSend() { reset(Action.NONE) }
    private fun reset(action: Action): Action { phase = Phase.IDLE; epoch = null; return action }
}

internal class RecordingWaveform {
    private val values = ArrayList<Float>()
    fun add(amplitude: Int) {
        if (values.size >= 2400 || amplitude < 0) return
        values.add((amplitude.coerceAtMost(32767) / 32767f))
    }
    fun bars(count: Int = 80): List<Float> {
        if (count !in 1..160 || values.isEmpty()) return emptyList()
        val n = min(count, values.size)
        return List(n) { i -> values.subList(i * values.size / n, (i + 1) * values.size / n).maxOrNull() ?: 0f }
    }
}
