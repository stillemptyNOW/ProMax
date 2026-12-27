package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AndroidDeletionTest {
    private val first = DeleteScope(7,1,42)
    private val second = DeleteScope(7,2,42)

    @Test fun exactLegacyWireScopeAndCanonicalIds() {
        assertEquals(66,DELETE_MESSAGE_OPCODE)
        assertEquals(142,DELETE_MESSAGE_EVENT)
        val all = AndroidDeletionWire.request(-42L,setOf(9L,8L),true)!!
        assertEquals(-42L,all.getLong("chatId"))
        assertEquals(8L,all.getJSONArray("messageIds").getLong(0))
        assertEquals(9L,all.getJSONArray("messageIds").getLong(1))
        assertFalse(all.getBoolean("forMe"))
        assertEquals("REGULAR",all.getString("itemType"))
        assertTrue(AndroidDeletionWire.request(42,setOf(8L),false)!!.getBoolean("forMe"))
        assertNull(AndroidDeletionWire.request(0,setOf(8L),false))
        assertNull(AndroidDeletionWire.request(42,setOf(0L),true))
        assertNull(AndroidDeletionWire.request(42,(1L..101L).toSet(),true))
        listOf(true,8.0,8.2,"080","+8","8.0",0,-1).forEach { assertNull(deletionMessageId(it)) }
        assertEquals(8L,deletionMessageId("8"))
    }

    @Test fun exactAckPartialAndRejectMalformedOrUnrelated() {
        val requested=setOf(8L,9L)
        fun ack(json: String) = AndroidDeletionWire.confirmed(JSONObject(json),42,requested)
        assertEquals(setOf(8L),ack("""{"messageIds":[8]}"""))
        assertEquals(setOf(8L,9L),ack("""{"messageIds":[8,"9"],"chatId":42,"chat":{"id":42},"error":null}"""))
        assertEquals(emptySet<Long>(),ack("""{"messageIds":[]}"""))
        listOf(
            """{}""", """{"ok":true}""", """{"messageIds":[8],"error":"denied"}""",
            """{"messageIds":[8],"error":false}""", """{"chatId":43,"messageIds":[8]}""",
            """{"chat":{"id":43},"messageIds":[8]}""", """{"chat":null,"messageIds":[8]}""",
            """{"chatId":42,"chat":{"id":43},"messageIds":[8]}""",
            """{"messageIds":[8,8]}""", """{"messageIds":[8,10]}""", """{"messageIds":[8,true]}""",
            """{"messageIds":[8,9.5]}""", """{"messageIds":["08"]}""", """{"messageIds":[8,null]}"""
        ).forEach { assertNull(it,ack(it)) }
    }

    @Test fun authoritativeRemovalEventsNeedExactChatAndIdWithoutTimestamp() {
        fun notification(json: String)=AndroidDeletionWire.notification(JSONObject(json))
        assertEquals(-42L to setOf(8L,9L),notification("""{"chat":{"id":-42},"messageIds":[8,"9"]}"""))
        assertEquals(42L to setOf(8L),notification("""{"chatId":42,"messageIds":[8]}"""))
        listOf("""{"chatId":42,"chat":{"id":43},"messageIds":[8]}""",
            """{"chatId":true,"messageIds":[8]}""","""{"chatId":42,"messageIds":[8,8]}""",
            """{"chatId":42,"messageIds":[false]}""","""{"chatId":42,"messageIds":[8],"error":"x"}""",
            """{"chatId":42,"messageIds":[]}""").forEach { assertNull(it,notification(it)) }
        fun message(json: String)=AndroidDeletionWire.removedMessage(JSONObject(json),RemovalSource.NOTIFICATION)
        assertEquals(42L to setOf(8L),message("""{"chatId":42,"message":{"id":8,"status":"REMOVED"}}"""))
        assertNull(message("""{"chatId":42,"message":{"id":8,"status":"REMOVED","chatId":43}}"""))
        assertNull(message("""{"chatId":42,"message":{"id":8,"status":"SENT"}}"""))
        assertNull(message("""{"chatId":42,"message":{"id":true,"status":"REMOVED"}}"""))
        val oversized=JSONObject().put("chatId",42).put("messageIds",org.json.JSONArray((1..4097).toList()))
        assertNull(AndroidDeletionWire.notification(oversized))
        assertEquals(42L,AndroidDeletionWire.oversizedNotification(oversized))
    }

    @Test fun onlyExactLocallyProvenOrdinaryEchoIsDeletable() {
        val row=JSONObject("""{"id":8,"sender":7,"time":100,"status":"SENT","text":"привет","attaches":[],"elements":[]}""")
        assertTrue(AndroidDeletionWire.regularShape(row))
        assertTrue(AndroidDeletionWire.matchesOwnPlainSend(row,"привет",true,true,true,true))
        assertFalse(AndroidDeletionWire.matchesOwnPlainSend(row,"other",true,true,true,true))
        assertFalse(AndroidDeletionWire.matchesOwnPlainSend(row,"привет",true,false,true,true))
        assertFalse(AndroidDeletionWire.matchesOwnPlainSend(row,"привет",true,true,false,true))
        assertFalse(AndroidDeletionWire.matchesOwnPlainSend(row,"привет",true,true,true,false))
        listOf("protected","e2ee","expiresAt","unknown","delayedAttributes","link").forEach { key ->
            val withFlag=JSONObject(row.toString()).put(key,true)
            assertFalse(key,AndroidDeletionWire.regularShape(withFlag))
        }
        assertFalse(AndroidDeletionWire.regularShape(JSONObject(row.toString()).put("status","REMOVED")))
        assertFalse(AndroidDeletionWire.regularShape(JSONObject(row.toString()).put("attaches","not-array")))
    }

    @Test fun partialAckOnlyHidesConfirmedAndBlocksUncertainRetry() {
        val gate=AndroidDeletionLedger()
        gate.bind(7,1)
        assertNull(gate.begin(first,setOf(8L,9L),setOf(8L)))
        val ticket=gate.begin(first,setOf(8L,9L),setOf(8L,9L))!!
        assertNull(gate.begin(first,setOf(8L),setOf(8L)))
        assertNull(gate.finish(AndroidDeletionLedger.Ticket(ticket.scope,ticket.requested,ticket.nonce),setOf(8L)))
        val result=gate.finish(ticket,setOf(8L))!!
        assertEquals(setOf(8L),result.confirmed)
        assertEquals(setOf(9L),result.remaining)
        assertTrue(result.uncertain)
        assertFalse(gate.visible(first,8))
        assertTrue(gate.visible(first,9))
        assertFalse(gate.canRequest(first,9))
        assertNull(gate.finish(ticket,setOf(9L)))
        assertTrue(gate.observe(first,setOf(9L)))
        assertFalse(gate.visible(first,9))
        assertTrue(gate.visible(first.copy(chat=43),9))
    }

    @Test fun malformedAckOrTimeoutCannotRemoveAndEventCanLaterConfirm() {
        val gate=AndroidDeletionLedger()
        gate.bind(7,1)
        val ticket=gate.begin(first,setOf(8L),setOf(8L))!!
        val failure=gate.finish(ticket,null)!!
        assertTrue(failure.confirmed.isEmpty())
        assertTrue(gate.visible(first,8))
        assertFalse(gate.canRequest(first,8))
        assertNull(gate.begin(first,setOf(8L),setOf(8L)))
        assertTrue(gate.observe(first,setOf(8L)))
        assertFalse(gate.visible(first,8))
        val other=gate.begin(first,setOf(10L),setOf(10L))!!
        assertTrue(gate.finish(other,setOf(11L))!!.confirmed.isEmpty())
        assertTrue(gate.visible(first,10))
        assertTrue(gate.visible(first,11))
    }

    @Test fun scopeAndReconnectNeverResurrectStaleHistoryOrApplyOldAck() {
        val gate=AndroidDeletionLedger()
        gate.bind(7,1)
        gate.observe(first,setOf(8L))
        val old=gate.begin(first,setOf(9L),setOf(9L))!!
        gate.disconnect()
        gate.bind(7,2)
        assertFalse(gate.visible(second,8))
        assertFalse(gate.visible(second,null))
        assertTrue(gate.visible(second,9))
        assertFalse(gate.canRequest(second,9))
        assertNull(gate.finish(old,setOf(9L)))
        assertFalse(gate.observe(first,setOf(10L)))
        assertTrue(gate.visible(second,10))
        gate.forget()
        gate.bind(12,3)
        val other=DeleteScope(12,3,42)
        assertTrue(gate.visible(other,8))
        assertFalse(gate.visible(second,8))
        assertFalse(gate.observe(second,setOf(10L)))
    }

    @Test fun actualRoomPreviewIdTracksServerRowAndDoesNotAuthorizeStalePreview() {
        val gate=AndroidDeletionLedger()
        gate.bind(7,1)
        val room=mergeRoom(null,JSONObject("""{"id":42,"title":"Chat","lastMessage":{"id":8,"time":100,"text":"Old"}}"""),
            emptyMap(),7,false,1)
        assertEquals(8L,room.previewMessageId)
        val partial=mergeRoom(room,JSONObject("""{"id":42,"muted":true}"""),emptyMap(),7,true,1)
        assertEquals(8L,partial.previewMessageId)
        gate.observe(first,setOf(8L))
        assertFalse(gate.visible(first,partial.previewMessageId))
        val stale=mergeRoom(partial,JSONObject("""{"id":42,"lastMessage":{"id":8,"time":100,"text":"Old"}}"""),
            emptyMap(),7,false,1)
        assertFalse(gate.visible(first,stale.previewMessageId))
        val equalDifferent=mergeRoom(stale,JSONObject("""{"id":42,"lastMessage":{"id":9,"time":100}}"""),
            emptyMap(),7,true,1)
        assertEquals("",equalDifferent.preview)
        assertNull(equalDifferent.previewMessageId)
        assertFalse(gate.visible(first,equalDifferent.previewMessageId))
        val fresh=mergeRoom(stale,JSONObject("""{"id":42,"lastMessage":{"id":9,"time":101,"text":"New"}}"""),
            emptyMap(),7,true,1)
        assertEquals(9L,fresh.previewMessageId)
        assertTrue(gate.visible(first,fresh.previewMessageId))
        val unknown=mergeRoom(fresh,JSONObject("""{"id":42,"lastMessage":{"time":102,"text":"Unidentified"}}"""),
            emptyMap(),7,true,1)
        assertNull(unknown.previewMessageId)
        assertFalse(gate.visible(first,unknown.previewMessageId))
    }

    @Test fun capacityClosesUnknownAndKnownRowsWithoutEviction() {
        val gate=AndroidDeletionLedger(maxEntries=1)
        gate.bind(7,1)
        gate.observe(first,setOf(8L))
        assertTrue(gate.visible(first,9))
        gate.observe(first,setOf(9L))
        assertTrue(gate.requiresResync)
        assertFalse(gate.visible(first,8))
        assertFalse(gate.visible(first,9))
        assertFalse(gate.visible(first,10))
        assertTrue(gate.visible(first.copy(chat=99),8))
        assertTrue(gate.isQuarantined(first))
        assertFalse(gate.isQuarantined(first.copy(chat=99)))
        assertNull(gate.begin(first,setOf(10L),setOf(10L)))
    }

    @Test fun explicitConfirmationCannotRetargetIdenticalIdsAcrossAccountsOrGenerations() {
        val selected=mutableSetOf("8","9")
        val eligible=setOf(8L,9L,10L)
        val confirmation=DeleteConfirmation.capture(first,selected,eligible)!!
        selected.clear(); selected.add("10")
        assertEquals(setOf(8L,9L),confirmation.requested)
        assertTrue(confirmation.matches(first,eligible))
        assertFalse(confirmation.matches(first.copy(owner=12),eligible))
        assertFalse(confirmation.matches(second,eligible))
        assertFalse(confirmation.matches(first.copy(chat=43),eligible))
        assertFalse(confirmation.matches(null,eligible))
        assertFalse(confirmation.matches(first,setOf(8L)))
        assertNull(DeleteConfirmation.capture(first,setOf("08"),eligible))
        assertNull(DeleteConfirmation.capture(first,setOf("8","10"),setOf(8L)))
        val gate=AndroidDeletionLedger()
        gate.bind(12,1)
        assertNull(gate.begin(confirmation.scope,confirmation.requested,eligible))
        assertTrue(gate.visible(first.copy(owner=12),8))
    }

    @Test fun removedSendResponseIsNeverAuthoritativeEvenWithMatchingChat() {
        val row=JSONObject("""{"chatId":42,"message":{"id":8,"status":"REMOVED","cid":99,"sender":12}}""")
        assertNull(AndroidDeletionWire.removedMessage(row,RemovalSource.SEND_RESPONSE))
        val gate=AndroidDeletionLedger()
        gate.bind(7,1)
        AndroidDeletionWire.removedMessage(row,RemovalSource.SEND_RESPONSE)?.let { (_,ids) -> gate.observe(first,ids) }
        assertTrue(gate.visible(first,8))
        val verified=AndroidDeletionWire.removedMessage(row,RemovalSource.HISTORY)!!
        assertTrue(gate.observe(first,verified.second))
        assertFalse(gate.visible(first,8))
    }

    @Test fun delayedAndMalformedRemovalNeverQuarantineOrDeleteRegularMessages() {
        val valid=JSONObject("""{"chatId":42,"messageIds":[8]}""")
        val delayed=JSONObject(valid.toString()).put("itemType","DELAYED")
        assertNull(AndroidDeletionWire.confirmed(delayed,42,setOf(8L)))
        assertNull(AndroidDeletionWire.notification(delayed))
        val large=JSONObject().put("chatId",42).put("messageIds",org.json.JSONArray((1..4097).toList()))
        assertEquals(42L,AndroidDeletionWire.oversizedNotification(large))
        assertNull(AndroidDeletionWire.oversizedNotification(JSONObject(large.toString()).put("itemType","DELAYED")))
        for (invalid in listOf(true,1,"01",-9)) {
            val corrupt=JSONObject(large.toString())
            corrupt.getJSONArray("messageIds").put(4096,invalid)
            assertNull(AndroidDeletionWire.oversizedNotification(corrupt))
        }
        val removed=JSONObject("""{"chatId":42,"message":{"id":8,"status":"REMOVED"}}""")
        for (invalid in listOf(
            JSONObject(removed.toString()).put("status","SENT"),
            JSONObject(removed.toString()).put("messageId",9),
            JSONObject(removed.toString()).put("itemType","DELAYED"),
            JSONObject(removed.toString()).apply { getJSONObject("message").put("itemType","DELAYED") },
            JSONObject(removed.toString()).apply { getJSONObject("message").put("delayedAttributes",JSONObject()) },
            JSONObject(removed.toString()).apply { getJSONObject("message").put("error",false) }
        )) assertNull(AndroidDeletionWire.removedMessage(invalid,RemovalSource.SEARCH))
    }

}
