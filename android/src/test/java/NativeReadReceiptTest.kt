package io.github.stillemptynow.promax

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test

class NativeReadReceiptTest {
    private val target = readReceiptTarget(7L, 42L, "808", 8L, 100L, 0L)!!

    @Test fun onlyValidIncomingServerRowsCanBeMarked() {
        assertEquals(50, CHAT_READ_OPCODE)
        assertEquals(mapOf("type" to "READ_MESSAGE", "chatId" to 42L,
            "messageId" to 808L, "mark" to 100L), target.wireFields())
        assertNull(readReceiptTarget(7,42,"808",7,100,0))
        assertNull(readReceiptTarget(7,42,"808",0,100,0))
        assertNull(readReceiptTarget(0,42,"808",8,100,0))
        assertNull(readReceiptTarget(7,0,"808",8,100,0))
        assertNull(readReceiptTarget(7,42,"-808",8,100,0))
        assertNull(readReceiptTarget(7,42,"x",8,100,0))
        assertNull(readReceiptTarget(7,42,"808",8,0,0))
        assertNull(readReceiptTarget(7,42,"808",8,100,123))
    }

    @Test fun offscreenAndClippedRowsNotMarked() {
        assertTrue(readReceiptVisible(0,100,0,600))
        assertFalse(readReceiptVisible(601,100,0,600))
        assertFalse(readReceiptVisible(-50,100,0,600))
        assertTrue(readReceiptVisible(-40,100,0,600))
        assertTrue(readReceiptVisible(-50,1000,0,600))
        assertFalse(readReceiptVisible(0,0,0,600))
    }

    @Test fun noSendWhileSuppressedOrViewportChangesBeforeDispatch() = runBlocking {
        val gate = ReadReceiptGate()
        var sent = 0
        assertFalse(gate.submit(target,1,{ false }) { sent++; true })
        var checks = 0
        assertFalse(gate.submit(target,1,{ ++checks == 1 }) { sent++; true })
        assertEquals(0,sent)
    }

    @Test fun acknowledgedWatermarkSuppressesOlderAndDuplicateAndIsAccountScoped() = runBlocking {
        val gate = ReadReceiptGate()
        var sent = 0
        suspend fun submit(value: ReadReceiptTarget) = gate.submit(value,1,{ true }) { sent++; true }
        assertTrue(submit(target))
        assertFalse(submit(target))
        assertFalse(submit(target.copy(mark=99)))
        assertTrue(submit(target.copy(messageId=809, mark=101)))
        assertTrue(submit(target.copy(owner=9)))
        assertTrue(submit(target.copy(chat=43)))
        assertEquals(4,sent)
    }

    @Test fun failuresNeverAdvanceWatermark() = runBlocking {
        val gate = ReadReceiptGate()
        assertFalse(gate.submit(target,1,{ true }) { false })
        try {
            gate.submit(target,1,{ true }) { throw IllegalStateException("timeout") }
            fail("Expected failure")
        } catch (_: IllegalStateException) {}
        assertTrue(gate.submit(target,1,{ true }) { true })
    }

    @Test fun singleFlightAndStaleAckAfterReconnect() = runBlocking {
        val gate = ReadReceiptGate()
        val oldResponse = CompletableDeferred<Boolean>()
        val currentResponse = CompletableDeferred<Boolean>()
        val old = async { gate.submit(target,1,{ true }) { oldResponse.await() } }
        yield()
        assertFalse(gate.submit(target,1,{ true }) { fail("Already in flight"); true })
        gate.reset()
        val current = async { gate.submit(target,2,{ true }) { currentResponse.await() } }
        yield()
        oldResponse.complete(true)
        assertFalse(old.await())
        assertFalse(gate.submit(target,2,{ true }) { fail("New request must still be in flight"); true })
        currentResponse.complete(true)
        assertTrue(current.await())
        assertFalse(gate.submit(target,2,{ true }) { fail("Already acknowledged"); true })
    }
}
