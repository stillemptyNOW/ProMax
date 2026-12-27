package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MaxClientStateTest {
    private val chat = Room(42, "Алиса", "Привет", 100, false, 8)
    private fun merge(before: Room?, json: String, live: Boolean = true): Room =
        mergeRoom(before, JSONObject(json), mapOf(8L to "Алиса"), 7L, live, 1)

    @Test fun liveMuteWithoutMessageTimestampPreservesConversation() {
        val muted = merge(chat, """{"id":42,"muted":true}""")
        assertEquals(chat.copy(muted = true, hasLiveMute = true), muted)
        assertTrue(muted.muted)
    }

    @Test fun unrelatedPartialOrPaginatedUpdateCannotUnmute() {
        val muted = merge(chat, """{"id":42,"muted":true}""")
        val partial = merge(muted, """{"id":42,"lastMessage":{"text":"Новое","time":101}}""")
        assertTrue(partial.muted)
        assertEquals("Новое", partial.preview)
        assertEquals(101L, partial.time)
        assertEquals(8L, partial.peer)
        val stale = merge(partial, """{"id":42,"muted":false,"lastMessage":{"time":99,"text":"Старое"}}""", false)
        val equal = merge(stale, """{"id":42,"muted":false,"lastMessage":{"time":101}}""", false)
        assertEquals(partial, stale)
        assertEquals(partial, equal)
    }

    @Test fun explicitLiveUnmuteWithoutTimestampIsAccepted() {
        val before = chat.copy(muted = true, hasLiveMute = true)
        val invalid = merge(before, """{"id":42,"muted":"false"}""")
        assertEquals(before, invalid)
        val after = merge(before, """{"id":42,"muted":false}""")
        assertFalse(after.muted)
        assertEquals(before.copy(muted = false), after)
    }

    @Test fun initialSnapshotPopulatesRoomAndMute() {
        val room = merge(null, """{"id":42,"muted":true,"type":"DIALOG","participants":{"7":1,"8":2},
              "lastMessage":{"text":"Привет","time":100}}""", false)
        assertEquals(chat.copy(muted = true, folderType = "DIALOG", receipt = PeerReceipt(ReceiptScope(7,1,42),8,2)), room)
    }

    @Test fun disconnectReleasesCallsAndOldCompletionCannotCancelNewRequest() {
        val inFlight = CallLoadGate().start(10)
        assertTrue(inFlight.busy)
        val disconnected = inFlight.reset()
        assertFalse(disconnected.busy)
        val retry = disconnected.start(11)
        assertTrue(retry.busy)
        assertEquals(retry, retry.finish(10))
        assertTrue(retry.finish(10).busy)
        assertFalse(retry.finish(11).busy)
    }

    @Test fun completionOrTimeoutInCurrentGenerationReleasesGate() {
        val request = CallLoadGate().start(20)
        assertEquals(request, request.start(20))
        assertFalse(request.finish(20).busy)
        assertTrue(request.finish(20).start(20).busy)
    }
    @Test fun contradictoryOrDelayedLastMessageDoesNotStealPreview() {
        val known=chat.copy(previewMessageId=8L)
        for (bad in listOf(
            JSONObject("""{"id":9,"time":900,"text":"wrong chat","chatId":43}"""),
            JSONObject("""{"id":9,"time":900,"text":"wrong kind","itemType":"DELAYED"}"""),
            JSONObject("""{"id":9,"time":900,"text":"scheduled","delayedAttributes":{}}"""),
            JSONObject("""{"id":9,"time":900,"text":"removed","status":"REMOVED"}"""),
            JSONObject("""{"id":9,"time":900,"text":"error","error":false}"""),
            JSONObject("""{"id":9,"time":"900","text":"coerced"}"""))
        ) assertEquals(known,merge(known,JSONObject().put("id",42).put("lastMessage",bad).toString()))
        for (invalid in listOf("08",true,0,-1,8.5,JSONObject.NULL)) {
            val bad=JSONObject().put("id",invalid).put("text","unproven").put("time",900)
            assertEquals(known,merge(known,JSONObject().put("id",42).put("lastMessage",bad).toString()))
        }
        val missing=JSONObject().put("text","partial").put("time",900)
        assertEquals("partial",merge(known,JSONObject().put("id",42).put("lastMessage",missing).toString()).preview)
        for (invalid in listOf(JSONObject(missing.toString()).put("messageId",8),
            JSONObject(missing.toString()).put("id",9).put("messageId",8),
            JSONObject(missing.toString()).put("id",9).put("messageId",true))) {
            assertEquals(known,merge(known,JSONObject().put("id",42).put("lastMessage",invalid).toString()))
        }
        val exact=JSONObject(missing.toString()).put("id",9).put("messageId",9)
        assertEquals(9L,merge(known,JSONObject().put("id",42).put("lastMessage",exact).toString()).previewMessageId)
    }

}
