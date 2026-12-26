package io.github.stillemptynow.promax

import org.junit.Assert.assertEquals
import org.junit.Test

class NativeScreenShareTest {
    @Test fun neverExceedsUserRequestedFps() {
        assertEquals(30, ScreenShareFps.SMOOTH.effective(true, false).fps)
        assertEquals(15, ScreenShareFps.SMOOTH.effective(false, true).fps)
        assertEquals(15, ScreenShareFps.ECONOMY.effective(false, false).fps)
    }

    @Test fun orientationAspectAndEncoderAlignment() {
        assertEquals(720 to 1280, ScreenShareSize.HD.fit(1080, 1920))
        assertEquals(1280 to 720, ScreenShareSize.HD.fit(1920, 1080))
        assertEquals(640 to 358, ScreenShareSize.FULL_HD.fit(641, 359))
        assertEquals(1920 to 1080, ScreenShareSize.FULL_HD.fit(3840, 2160))
    }

    @Test(expected = IllegalArgumentException::class)
    fun invalidCaptureSizeRejected() { ScreenShareSize.HD.fit(0, 1920) }
}
