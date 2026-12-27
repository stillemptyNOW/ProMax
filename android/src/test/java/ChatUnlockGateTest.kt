package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test

class ChatUnlockGateTest {
    private val first = ChatRoute(ReceiptScope(7, 3, -10))
    private var current: ChatRoute? = first
    private var scene = ChatLockPolicy.Scene.ACTIVE
    private val callbacks = mutableListOf<(PromptResult) -> Unit>()
    private var cancellations = 0
    private val gate = ChatUnlockGate({ current }, { scene }, ChatPrompt { callback ->
        callbacks.add(callback)
        val stop: () -> Unit = {
            cancellations++
            // Hostile reentrant success while cancelling the old OS prompt.
            callback(PromptResult.BIOMETRIC)
        }
        stop
    })

    private fun start(route: ChatRoute = first) {
        current = route
        val ticket = gate.select(route)!!
        assertTrue(gate.loaded(route,ticket,setOf(route.scope.chat)))
        assertFalse(gate.mayDisplay(route))
        assertTrue(gate.startPrompt(route))
        assertFalse(gate.mayDisplay(route))
    }

    @Test fun onePromptDefersApprovalUntilFocusedAndIgnoresDuplicates() {
        start()
        assertFalse(gate.startPrompt(first))
        assertEquals(1,callbacks.size)
        scene = ChatLockPolicy.Scene.INACTIVE
        callbacks.single()(PromptResult.BIOMETRIC)
        assertFalse(gate.mayDisplay(first))
        scene = ChatLockPolicy.Scene.ACTIVE
        assertFalse(gate.startPrompt(first))
        assertTrue(gate.mayDisplay(first))
        gate.close(first)
        callbacks.single()(PromptResult.BIOMETRIC)
        assertFalse(gate.mayDisplay(first))
    }

    @Test fun ownerGenerationChatAndIdenticalReopenCannotInherit() {
        val scope = first.scope
        for (next in listOf(scope.copy(owner=8),scope.copy(generation=4),scope.copy(chat=11),scope)) {
            start()
            val stale = callbacks.last()
            val other = ChatRoute(next)
            current = other
            stale(PromptResult.BIOMETRIC)
            assertFalse(gate.mayDisplay(first))
            start(other)
            gate.close(first)
            stale(PromptResult.BIOMETRIC)
            stale(PromptResult.DENIED)
            assertFalse(gate.mayDisplay(other))
            assertFalse(gate.startPrompt(other))
            callbacks.last()(PromptResult.BIOMETRIC)
            assertTrue(gate.mayDisplay(other))
            current = null
            assertFalse(gate.mayDisplay(other))
            current = other
            assertFalse(gate.mayDisplay(other))
        }
        assertEquals(4,cancellations)
    }

    @Test fun cancelBackgroundAndDelayedSuccessAfterReselect() {
        start()
        gate.revoke()
        start()
        callbacks.first()(PromptResult.BIOMETRIC)
        assertFalse(gate.mayDisplay(first))
        scene = ChatLockPolicy.Scene.BACKGROUND
        callbacks.last()(PromptResult.BIOMETRIC)
        scene = ChatLockPolicy.Scene.ACTIVE
        assertFalse(gate.mayDisplay(first))
        assertEquals(2,cancellations)
        start()
        scene = ChatLockPolicy.Scene.INACTIVE
        callbacks.last()(PromptResult.BIOMETRIC)
        gate.revoke()
        scene = ChatLockPolicy.Scene.ACTIVE
        assertFalse(gate.mayDisplay(first))
    }

    @Test fun staleLoadUnknownAndCorruptSettingsProtect() {
        val old = gate.select(first)!!
        val latest = gate.select(first)!!
        assertFalse(gate.loaded(first,old,emptySet()))
        assertFalse(gate.loaded(first,latest,null))
        assertFalse(gate.mayDisplay(first))
        assertFalse(gate.startPrompt(first))
        assertFalse(gate.loaded(first,gate.select(first)!!,setOf(0)))
        assertFalse(gate.mayDisplay(first))
        assertTrue(gate.loaded(first,gate.select(first)!!,emptySet()))
        assertTrue(gate.mayDisplay(first))
        assertFalse(gate.startPrompt(first))
        assertTrue(callbacks.isEmpty())
    }

    @Test fun failuresAndLateSuccessCannotGrant() {
        for (reason in PromptResult.entries.filterNot { it == PromptResult.BIOMETRIC }) {
            start()
            callbacks.last()(reason)
            callbacks.last()(PromptResult.BIOMETRIC)
            assertEquals(reason,gate.failure)
            assertFalse(gate.mayDisplay(first))
        }
    }

    @Test fun synchronousUnavailableAndPermissionException() {
        for (throws in listOf(false,true)) {
            val g = ChatUnlockGate({ first }, { scene }, ChatPrompt { callback ->
                if (throws) throw SecurityException()
                callback(PromptResult.NOT_ENROLLED)
                ({ fail("no active prompt") })
            })
            assertTrue(g.loaded(first,g.select(first)!!,setOf(-10L)))
            assertFalse(g.startPrompt(first))
            assertEquals(if (throws) PromptResult.UNAVAILABLE else PromptResult.NOT_ENROLLED,g.failure)
            assertFalse(g.mayDisplay(first))
            g.revoke()
        }
    }

    @Test fun credentialsUnknownOrMissingTypeCannotGrant() {
        assertEquals(PromptResult.BIOMETRIC,StrongChatPrompt.outcome(2))
        for (type in listOf(1,0,3,null)) assertEquals(PromptResult.DENIED,StrongChatPrompt.outcome(type))
    }

    @Test fun backgroundRevokesConsumedGrant() {
        start()
        callbacks.single()(PromptResult.BIOMETRIC)
        assertTrue(gate.mayDisplay(first))
        gate.revoke()
        assertFalse(gate.mayDisplay(first))
        assertFalse(gate.startPrompt(first))
    }

    @Test fun platformErrorsNeverMapToApproval() {
        assertEquals(PromptResult.CANCELLED,StrongChatPrompt.failure(10))
        assertEquals(PromptResult.LOCKOUT,StrongChatPrompt.failure(9))
        assertEquals(PromptResult.NOT_ENROLLED,StrongChatPrompt.failure(11))
        assertEquals(PromptResult.NO_HARDWARE,StrongChatPrompt.failure(12))
        assertEquals(PromptResult.SECURITY_UPDATE,StrongChatPrompt.failure(15))
        for (code in -1..100) assertNotEquals(PromptResult.BIOMETRIC,StrongChatPrompt.failure(code))
    }
}
