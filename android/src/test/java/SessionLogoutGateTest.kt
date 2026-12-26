package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.nio.file.Files

class SessionLogoutGateTest {
    private class Disk {
        var flag = false
        var token: String? = "synthetic-old"
        var markerReadFails = false
        var tokenReadFails = false
        var markerWriteFails = false
        var markerRemoveFails = false
        var eraseFails = false
        var saveFails = false
        var reads = 0
        val order = mutableListOf<String>()
        fun restart() = SessionLogoutGate(
            { if (markerReadFails) throw IOException(); flag },
            { order += "deny"; if (markerWriteFails) throw IOException(); flag = true },
            { order += "allow"; if (markerRemoveFails) throw IOException(); flag = false },
            { reads++; if (tokenReadFails) throw IOException(); token },
            { order += "write"; if (saveFails) throw IOException(); token = it },
            { order += "erase"; if (eraseFails) throw IOException(); token = null })
    }
    @Test fun existingSessionCanResumeUntilExplicitLogout() {
        val d = Disk(); val gate = d.restart()
        assertEquals("synthetic-old",gate.candidate())
        assertEquals(SessionLogoutGate.Result.ERASED,gate.forget())
        assertEquals(listOf("deny","erase"),d.order)
        assertNull(gate.candidate()); assertNull(d.restart().candidate()); assertEquals(1,d.reads)
    }
    @Test fun protectedStoreFailureCannotRestoreAfterProcessRestart() {
        val d = Disk().apply { eraseFails = true }
        assertEquals(SessionLogoutGate.Result.BLOCKED_NOT_ERASED,d.restart().forget())
        assertNotNull(d.token); assertNull(d.restart().candidate()); assertEquals(0,d.reads)
        d.eraseFails = false
        assertEquals(SessionLogoutGate.Result.ERASED,d.restart().forget()); assertNull(d.token)
    }
    @Test fun noMarkerButSuccessfulErasureStillProtectsNextProcess() {
        val d = Disk().apply { markerWriteFails = true }
        assertEquals(SessionLogoutGate.Result.ERASED,d.restart().forget())
        assertNull(d.restart().candidate())
    }
    @Test fun doubleFailureDoesNotClaimRestartSafety() {
        val d = Disk().apply { markerWriteFails = true; eraseFails = true }; val gate = d.restart()
        assertEquals(SessionLogoutGate.Result.NOT_DURABLE,gate.forget())
        assertNull(gate.candidate()); assertEquals(0,d.reads)
        // No storage operation succeeded; nothing can represent logout after process death.
        assertEquals("synthetic-old",d.restart().candidate())
    }
    @Test fun unknownMarkerStateDoesNotEvenReadAStoredToken() {
        val d = Disk().apply { markerReadFails = true }
        assertNull(d.restart().candidate()); assertEquals(0,d.reads)
    }
    @Test fun unreadableCredentialsNeverGetReusedAndFreshLoginCanReplaceThem() {
        val d = Disk().apply { tokenReadFails = true }
        val gate = d.restart()
        assertNull(gate.candidate())
        assertNull(gate.candidate()); assertEquals(1,d.reads)
        assertTrue(runCatching { gate.acceptVerified("synthetic-stale",false) }.isFailure)
        assertTrue(d.order.isEmpty())
        d.tokenReadFails = false
        gate.acceptVerified("synthetic-new",true)
        assertEquals(listOf("deny","write","allow"),d.order)
        assertEquals("synthetic-new",d.restart().candidate())
    }
    @Test fun onlyFreshAuthCanLiftTombstoneAfterTokenReplacement() {
        val d = Disk().apply { flag = true }; val gate = d.restart()
        assertTrue(runCatching { gate.acceptVerified("synthetic-stale",false) }.isFailure)
        assertTrue(d.order.isEmpty())
        gate.acceptVerified("synthetic-new",true)
        assertEquals(listOf("deny","write","allow"),d.order)
        assertEquals("synthetic-new",d.restart().candidate())
    }
    @Test fun failedNewTokenWriteOrUnblockDoesNotRestore() {
        val d = Disk().apply { flag = true; saveFails = true }; val gate = d.restart()
        assertTrue(runCatching { gate.acceptVerified("synthetic-new",true) }.isFailure)
        assertNull(d.restart().candidate()); assertEquals("synthetic-old",d.token)
        d.saveFails = false; d.markerRemoveFails = true
        assertTrue(runCatching { gate.acceptVerified("synthetic-new",true) }.isFailure)
        assertNull(d.restart().candidate()); assertEquals("synthetic-new",d.token)
    }
    @Test fun realMarkerSurvivesConstructionOfNewAdapter() {
        val directory = Files.createTempDirectory("promax-test-logout")
        val path = directory.resolve("session.resume-denied")
        try {
            val a = SessionResumeBarrier(path)
            assertFalse(a.blocked()); a.block(); a.block()
            val b = SessionResumeBarrier(path)
            assertTrue(b.blocked()); b.unblock(); assertFalse(a.blocked())
        } finally { Files.deleteIfExists(path); Files.deleteIfExists(directory) }
    }
}
