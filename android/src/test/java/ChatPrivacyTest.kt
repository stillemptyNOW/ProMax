package io.github.stillemptynow.promax

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ChatPrivacyTest {
    @Test fun missingKeyOrFileCannotSilentlyRemoveLocks() {
        var key=false
        var raw="{}"
        val store=ChatPrivacyFile(7,{raw},{key},{raw=it; key=true})
        assertTrue(store.load().isEmpty())
        store.replace(emptySet(),setOf(-6,10)) { true }
        assertEquals(setOf(-6L,10L),store.load())
        assertThrows(IllegalStateException::class.java) { ChatPrivacyFile(8,{raw},{true},{}).load() }
        assertThrows(IllegalStateException::class.java) { store.replace(setOf(-6,10),emptySet()) { false } }
        assertThrows(IllegalStateException::class.java) { store.replace(emptySet(),setOf(10)) { true } }
        assertThrows(IllegalStateException::class.java) {
            ChatPrivacyFile(7,{raw},{true},{}).replace(setOf(-6,10),emptySet()) { true }
        }
        raw="{}"
        assertThrows(IllegalStateException::class.java) { store.load() }
        raw="locks-v1|7|1,1"
        assertThrows(IllegalStateException::class.java) { store.load() }
    }

    private val scope=ReceiptScope(7,3,-6)
    private val room=Room(-6,"Synthetic","secret",100,false,receipt=PeerReceipt(scope,9,0))
    @Test fun searchNeverReadsLockedPreview() {
        val list=listOf(room,room.copy(id=8,preview="visible"))
        assertEquals("",privateListRows(list,setOf(-6),false).first().preview)
        assertTrue(privateListRows(list,null,true).isEmpty())
        assertEquals(listOf(8L),privateListRows(list,setOf(-6),true).map { it.id })
        assertEquals(list,privateListRows(list,emptySet(),false))
    }

    @Test fun settingsApprovalIsSingleUseAndNeverUnlocks() {
        val route=ChatRoute(scope)
        var current:ChatRoute?=route
        var reply:((PromptResult)->Unit)?=null
        val gate=ChatUnlockGate({current},{ChatLockPolicy.Scene.ACTIVE},ChatPrompt { finish ->
            reply=finish
            ({})
        })
        for (enable in listOf(true,false)) {
            val ids=if (enable) emptySet<Long>() else setOf(-6L)
            val purpose=if (enable) ChatLockPolicy.Purpose.ENABLE else ChatLockPolicy.Purpose.DISABLE
            assertTrue(gate.loaded(route,gate.select(route)!!,ids))
            assertTrue(gate.startPrompt(route,purpose))
            assertNull(gate.takeSettings(route))
            reply!!(PromptResult.BIOMETRIC)
            if (!enable) assertFalse(gate.mayDisplay(route))
            assertEquals(if(enable) setOf(-6L) else emptySet(),gate.takeSettings(route))
            assertNull(gate.takeSettings(route))
            assertFalse(gate.mayDisplay(route))
        }
        assertTrue(gate.loaded(route,gate.select(route)!!,setOf(-6)))
        gate.startPrompt(route,ChatLockPolicy.Purpose.DISABLE)
        current=ChatRoute(scope)
        reply!!(PromptResult.BIOMETRIC)
        assertNull(gate.takeSettings(route))
    }

    @Test fun offlineOnlyExactLivePlainOwnAndNeverAfterRevoke() {
        val row=Line("3",7,10,"synthetic",null,true,JSONArray(),0,scope,true,scope,displayScope=scope)
        fun capture(rows:List<Line>,locked:Set<Long>?=emptySet(),archive:Set<Long>?=emptySet()) =
            disconnectSnapshot(scope,room,rows,locked,archive,20)
        assertNull(capture(listOf(row),null))
        assertNull(capture(listOf(row),setOf(-6)))
        assertNull(capture(listOf(row),archive=setOf(-6)))
        assertNull(capture(listOf(row),archive=null))
        assertNull(capture(listOf(row.copy(sender=9),row.copy(confirmed=null),row.copy(deleteProof=null),
            row.copy(displayScope=scope.copy(generation=4)),row.copy(quote="hidden"),
            row.copy(strictRegularPayload=false),row.copy(fire=100))))
        val snapshot=capture(listOf(row))!!
        assertEquals("",snapshot.rooms.single().preview)
        val cache=DisconnectHistory(7,4)
        cache.save(snapshot)
        assertNull(cache.read(8,4))
        assertNull(cache.read(7,3))
        assertEquals(snapshot,cache.read(7,4))
        cache.revoke()
        assertNull(cache.read(7,4))
        assertThrows(IllegalStateException::class.java) { cache.save(snapshot) }
    }
}
