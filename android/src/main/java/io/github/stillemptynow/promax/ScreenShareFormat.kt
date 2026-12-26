package io.github.stillemptynow.promax

/** Target upper bounds. The caller must pass the rate to the WebRTC source/sender. */
internal enum class ScreenShareFps(val fps: Int) {
    ECONOMY(15), STANDARD(30), SMOOTH(60);

    fun effective(networkLimited: Boolean, thermallyLimited: Boolean) = when {
        thermallyLimited -> ECONOMY
        networkLimited && this == SMOOTH -> STANDARD
        else -> this
    }
}

internal enum class ScreenShareSize(val maxEdge: Int) {
    HD(1280), FULL_HD(1920);

    /** Preserve orientation/aspect, stay within the source bounds and return encoder-safe dimensions. */
    fun fit(width: Int, height: Int): Pair<Int, Int> {
        require(width >= 2 && height >= 2)
        val longest = maxOf(width, height)
        val edge = minOf(longest, maxEdge)
        fun even(v: Int) = ((v.toLong() * edge / longest).toInt() and -2).coerceAtLeast(2)
        return even(width) to even(height)
    }
}
