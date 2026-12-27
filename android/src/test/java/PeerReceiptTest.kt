package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class PeerReceiptTest {
    private val scope = ReceiptScope(7, 12, -42)
    private val time = 1_770_123_456_789L
    private fun chat() = JSONObject("""{"id":-42,"type":"DIALOG","participants":{"7":0,"8":0}}""")
    private fun row() = JSONObject().put("id", 51L).put("sender", 7L).put("time", time)
    private fun event() = JSONObject().put("chatId", -42L).put("userId", 8L).put("mark", time)
    private fun frame(fields: JSONObject = event()) = MaxWire.decode(MaxWire.packet(130, 1, fields))
    private fun snapshot(item: JSONObject = chat()) = PeerReceipt.snapshot(scope, item, null)
    private fun merge(old: Room?, item: JSONObject, live: Boolean = false) =
        mergeRoom(old, item, emptyMap(), scope.owner, live, scope.generation)

    @Test fun realWireEventAdvancesOnlyThroughServerTime() {
        val room = merge(null, MaxWire.decode(MaxWire.packet(53, 1, chat(), 1)).fields)
        val before = room.receipt!!
        val ack = MaxWire.decode(MaxWire.packet(64, 2, JSONObject().put("message", row().put("cid", -9)), 1))
        val proof = scope.confirmed(ack.fields.getJSONObject("message"), ack.fields, -9)
        assertEquals(Delivery.SENT, scope.delivery(proof, time, before))
        val rooms = mapOf(room.id to room)
        val updated = rooms.withPeerMark(7, 12, frame(event().put("setAsUnread", false)))
        val read = updated.getValue(room.id).receipt!!
        assertEquals(room.copy(receipt = read), updated.getValue(room.id))
        assertSame(rooms, rooms.withPeerMark(7, 12, frame(event().put("chatId", 99))))
        assertSame(rooms, rooms.withPeerMark(7, 13, frame()))
        assertSame(rooms, rooms.withPeerMark(9, 12, frame()))
        assertEquals(Delivery.READ, scope.delivery(proof, time, read))
        assertEquals(Delivery.SENT, scope.delivery(proof, time + 1, read))
        assertSame(read, read.advance(scope, frame(event().put("mark", time - 1))))
        assertSame(read, read.advance(scope, frame()))
        assertEquals(read, merge(room.copy(receipt = read), chat()).receipt)
    }

    @Test fun strictDialogIdentityAndLiveGroupOverride() {
        for (keys in listOf("{}", """{"7":0}""", """{"7":0,"8":1,"9":2}""", """{"9":0,"8":1}""",
                            """{"7":0,"08":1}""", """{"7":0,"-2":1}""", """{"7":0,"0":1}""")) {
            assertNull(snapshot(chat().put("participants", JSONObject(keys))))
        }
        for (type in listOf("CHAT", "GROUP", "dialog", true, JSONObject.NULL)) {
            assertNull(snapshot(chat().put("type", type)))
        }
        assertNull(snapshot(chat().put("id", "-42")))
        val room = merge(null, chat())
        val partial = merge(room, JSONObject("""{"id":-42,"muted":true}"""), true)
        assertEquals(room.receipt, partial.receipt)
        val group = merge(partial, chat().put("type","CHAT"), true)
        assertNull(group.receipt)
        assertNull(merge(group, chat()).receipt)
        assertNull(merge(group, chat()).peer)
    }

    @Test fun onlyMatchingNumericPeerAndExplicitRead() {
        val old = snapshot()!!
        for (key in listOf("chatId", "userId", "mark")) {
            for (value in listOf(true, false, JSONObject.NULL, "8", "-42", time.toString(), 8.0, -42.0, time.toDouble())) {
                assertSame(old, old.advance(scope, MaxFrame(0, 0, 130, event().put(key, value))))
            }
            assertSame(old, old.advance(scope, frame(event().apply { remove(key) })))
        }
        for (value in listOf(true, "false", 0, JSONObject.NULL)) {
            assertSame(old, old.advance(scope, frame(event().put("setAsUnread", value))))
        }
        for (value in listOf(0L, -1L, 253_402_300_800_000L, Long.MAX_VALUE)) {
            assertSame(old, old.advance(scope, frame(event().put("mark", value))))
        }
        for (reader in listOf(7,9,0,-1)) assertSame(old, old.advance(scope, frame(event().put("userId", reader))))
        assertSame(old, old.advance(scope, frame(event().put("chatId", 42))))
        assertSame(old, old.advance(scope, frame().copy(cmd = 1)))
        assertSame(old, old.advance(scope, frame().copy(op = 50)))
    }

    @Test fun reconnectAndAccountIsolation() {
        val old = snapshot()!!
        val confirmed = scope.confirmed(row(), JSONObject())
        for (next in listOf(scope.copy(owner = 9), scope.copy(generation = 13), scope.copy(chat = -43))) {
            assertSame(old, old.advance(next, frame()))
            assertNull(next.delivery(confirmed, time, old))
            assertEquals(Delivery.SENT, next.delivery(next, time, old.advance(scope, frame())))
        }
        val reconnected = PeerReceipt.snapshot(scope.copy(generation = 13), chat(), old.advance(scope,frame()))
        assertEquals(0L, reconnected?.mark)
    }

    @Test fun initialPeerMarkCannotComeFromOwnerOrWrongType() {
        fun pair(value: Any) = chat().apply { getJSONObject("participants").put("7", time + 1).put("8", value) }
        for (value in listOf(true, time.toDouble(), time.toString(), JSONObject.NULL, -1, Long.MAX_VALUE)) {
            assertEquals(0L, snapshot(pair(value))?.mark)
        }
        val initial = merge(null, pair(time))
        assertEquals(time, initial.receipt?.mark)
        val changed = merge(initial, chat().put("participants", JSONObject("""{"7":0,"9":1}""")), true)
        assertEquals(1L, changed.receipt?.mark)
        assertEquals(changed.receipt, changed.receipt!!.advance(scope, frame()))
    }

    @Test fun incomingVisibilityRejectsCoercionsBeforeOpcode50() {
        val envelope = JSONObject().put("chatId", -42)
        val incoming = row().put("sender", 8)
        assertEquals(scope, scope.serverRow(incoming, envelope))
        assertNull(scope.confirmed(incoming, envelope))
        assertNull(scope.serverRow(incoming, JSONObject().put("chatId", -43)))
        for ((key, bad) in listOf("time" to time.toString(), "time" to time + 0.5,
                "sender" to "8", "sender" to 8.1, "sender" to true, "id" to "051",
                "chatId" to "-42", "delayedAttributes" to false)) {
            val malformed = row().put("sender", 8).put(key, bad)
            assertNull(scope.serverRow(malformed, envelope))
        }
        // Reproduce the old optLong coercion on both org.json implementations.
        val coerced = incoming.put("sender", "8").put("time", time.toString())
        assertNotNull(readReceiptTarget(7, -42, "51", coerced.optLong("sender"), coerced.optLong("time"), 0))
        assertNull(scope.serverRow(coerced, envelope))
    }

    @Test fun explicitMetadataErrorsCannotCreateOrAdvanceReceipt() {
        assertFalse(JSONObject().hasWireError())
        assertFalse(JSONObject().put("error", JSONObject.NULL).hasWireError())
        val prior = merge(null, chat())
        for (error in listOf(false, true, 0, "denied", JSONObject())) {
            val malformed = chat().apply {
                getJSONObject("participants").put("8", time)
                put("error", error)
            }
            assertTrue(malformed.hasWireError())
            assertNull(snapshot(malformed))
            assertEquals(prior, merge(prior, malformed, live = true))
        }
        val nullError = chat().apply {
            getJSONObject("participants").put("8", time)
            put("error", JSONObject.NULL)
        }
        assertEquals(time, snapshot(nullError)?.mark)
    }

    @Test fun correlatedSendRejectsConflictingEchoedCidAtEitherLevel() {
        val requested = -9L
        val message = row()
        val envelope = JSONObject().put("message", message)
        // The socket request already verifies sequence/opcode; an absent echo
        // is not a standalone proof, but this exact correlated response is.
        assertEquals(scope, scope.confirmed(message, envelope, requested))
        assertNull(scope.confirmed(message, message, requested))
        for (wrong in listOf(9L, -10L, "-9", false, JSONObject.NULL)) {
            assertNull(scope.confirmed(message, envelope.put("cid", wrong), requested))
        }
        assertEquals(scope, scope.confirmed(message, envelope.put("cid", requested), requested))
        message.put("cid", 9L)
        assertNull(scope.confirmed(message, envelope, requested))
        message.put("cid", requested)
        assertEquals(scope, scope.confirmed(message, envelope, requested))
        assertNull(scope.confirmed(message, envelope.put("cid", 9L), requested))
    }

    @Test fun noOptimisticScheduledOrMismatchedChecks() {
        val peer = snapshot()!!.advance(scope, frame())
        assertNull(scope.delivery(null, time, peer))
        for ((key, value) in listOf("sender" to 8, "sender" to true, "sender" to "7", "time" to time.toString(),
            "time" to false, "time" to 0, "time" to 1.1, "id" to -1, "id" to 0, "id" to "01",
            "id" to true, "chatId" to -41, "delayedAttributes" to JSONObject(), "error" to false)) {
            assertNull(scope.confirmed(row().put(key, value), JSONObject()))
        }
        val msg = row().put("cid", -2)
        val envelope = JSONObject().put("message", msg)
        assertNull(scope.confirmed(msg, envelope, -1))
        assertNull(scope.confirmed(msg, msg, -2))
        assertNull(scope.confirmed(msg, envelope.put("chatId", 99), -2))
        assertNull(scope.confirmed(msg, envelope.put("chatId", -42).put("error", true), -2))
    }
    @Test fun explicitInvalidWrapperAndRowCannotBeAuthoritative() {
        val incoming=row().put("sender",8)
        assertEquals(scope,scope.serverRow(incoming,JSONObject()))
        for (bad in listOf(JSONObject().put("chat",JSONObject().put("id",-43)),
            JSONObject().put("itemType","DELAYED"),JSONObject().put("error",false),
            JSONObject().put("delayedAttributes",JSONObject()))) assertNull(scope.serverRow(incoming,bad))
        for (bad in listOf("REMOVED","FAILED",true,JSONObject.NULL)) {
            assertNull(scope.serverRow(row().put("sender",8).put("status",bad),JSONObject()))
            assertNull(scope.serverRow(incoming,JSONObject().put("status",bad)))
        }
        assertEquals(scope,scope.serverRow(incoming,JSONObject().put("status","SENT").put("messageId",51)))
        for (bad in listOf(52,"051",true,JSONObject.NULL))
            assertNull(scope.serverRow(incoming,JSONObject().put("messageId",bad)))
        val old=snapshot()!!
        assertSame(old,old.advance(scope,frame(event().put("delayedAttributes",JSONObject()))))
    }

}
