package io.github.stillemptynow.promax

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AndroidSendPolicyTest {
    private val scope=ReceiptScope(7,1,42)
    private val cid=-19L
    private val fire=2_000_000_000_000L
    private fun scheduled()=JSONObject().put("delayedAttributes",JSONObject().put("timeToFire",fire))
    private fun regular()=JSONObject().put("id",8).put("sender",7).put("time",1000).put("text","synthetic")
    private fun wrapped(value:JSONObject)=JSONObject().put("message",value)

    @Test fun scheduledAcknowledgementRequiresExactTimeAndRejectsContradictoryEchoes() {
        assertNotNull(AndroidSendWire.confirmedRow(scope,scheduled(),cid,fire))
        assertNotNull(AndroidSendWire.confirmedRow(scope,wrapped(scheduled().put("cid",cid)).put("chatId",42),cid,fire))
        assertNotNull(AndroidSendWire.confirmedRow(scope,wrapped(scheduled()).put("delayedAttributes",JSONObject().put("timeToFire",fire)),cid,fire))
        val bad=listOf(
            JSONObject(), JSONObject().put("error",false), JSONObject().put("message",true).put("delayedAttributes",JSONObject().put("timeToFire",fire)),
            scheduled().put("chatId",43), scheduled().put("chat",JSONObject().put("id",43)),
            scheduled().put("itemType","REGULAR"), scheduled().put("sender",9), scheduled().put("cid",-18),
            scheduled().put("status","REMOVED"), scheduled().put("id","08"), scheduled().put("time",true),
            scheduled().put("delayedAttributes",JSONObject().put("timeToFire",fire+1)),
            scheduled().put("delayedAttributes",JSONObject().put("timeToFire",fire.toString())),
            scheduled().put("delayedAttributes",JSONObject().put("timeToFire",fire).put("error",false)),
            wrapped(scheduled().put("error",false)), wrapped(scheduled()).put("error",0),
            wrapped(scheduled().put("cid",cid)).put("cid",-20),
            wrapped(scheduled()).put("delayedAttributes",JSONObject().put("timeToFire",fire+1)),
            wrapped(scheduled()).put("delayedAttributes",JSONObject().put("timeToFire",fire).put("error",false)),
            wrapped(scheduled()).put("delayedAttributes",JSONObject.NULL),
            wrapped(scheduled()).put("status","FAILED"),
            wrapped(scheduled()).put("status",true),
            wrapped(scheduled()).put("status","unknown"),
            wrapped(scheduled()).put("status",JSONObject.NULL)
        )
        bad.forEach { assertNull(it.toString(),AndroidSendWire.confirmedRow(scope,it,cid,fire)) }
    }

    @Test fun regularAcknowledgementAcceptsOnlyAnExactCorrelatedOwnRow() {
        assertNotNull(AndroidSendWire.confirmedRow(scope,regular(),cid,null))
        assertNotNull(AndroidSendWire.confirmedRow(scope,wrapped(regular().put("cid",cid)).put("error",JSONObject.NULL),cid,null))
        listOf(
            JSONObject(), regular().put("sender",8), regular().put("id","08"),
            regular().put("time",true), regular().put("error",false), regular().put("chatId",43),
            regular().put("cid",-20), regular().put("status","REMOVED"), regular().put("itemType","DELAYED"),
            regular().put("delayedAttributes",JSONObject().put("timeToFire",fire)),
            wrapped(regular()).put("delayedAttributes",JSONObject().put("timeToFire",fire)),
            wrapped(regular()).put("status","FAILED"),
            wrapped(regular()).put("status",false),
            wrapped(regular()).put("status","DELAYED"),
            wrapped(regular()).put("status",JSONObject.NULL),
            wrapped(regular()).put("chat",JSONObject().put("id",43))
        ).forEach { assertNull(it.toString(),AndroidSendWire.confirmedRow(scope,it,cid,null)) }
    }

    @Test fun deletedReplyMustStayExplicitlyUnavailableAndCannotRetainBody() {
        val row=Line("8",9,1000,"synthetic old text","synthetic old quote",true,JSONArray().put("synthetic span"),0,scope,displayScope=scope)
        assertTrue(AndroidSendWire.replyEligible(scope,row,true))
        assertFalse(AndroidSendWire.replyEligible(scope,row,false))
        assertFalse(AndroidSendWire.replyEligible(scope.copy(generation=2),row,true))
        assertFalse(AndroidSendWire.replyEligible(scope.copy(chat=43),row,true))
        val redacted=AndroidSendWire.unavailableReply(row)
        assertEquals(row.id,redacted.id)
        assertEquals("Сообщение недоступно",redacted.text)
        assertNull(redacted.quote)
        assertEquals(0,redacted.spans.length())
        assertNull(redacted.confirmed)
        assertTrue(redacted.unavailableReply)
        assertFalse(AndroidSendWire.replyEligible(scope,redacted,true))
    }

    @Test fun neverQueuedCancellationDoesNotCreateUnknownSendAndDuplicateCannotStart() {
        val gate=AndroidSendGate()
        val a=gate.claim(scope)!!
        assertNull(gate.claim(scope))
        gate.finish(a,false)
        assertNull(gate.warning(scope))
        val b=gate.claim(scope)!!
        assertTrue(gate.queued(b))
        assertFalse(gate.queued(b))
        gate.finish(b,false)
        val warning=gate.warning(scope)!!
        assertNull(gate.claim(scope))
        val next=scope.copy(generation=2)
        assertEquals(warning,gate.warning(next))
        assertFalse(gate.release(next.copy(owner=9),warning))
        assertFalse(gate.release(next.copy(chat=43),warning))
        assertTrue(gate.release(next,warning))
        val retry=gate.claim(next)!!
        assertTrue(gate.queued(retry))
        gate.finish(b,true)
        gate.finish(retry,true)
        assertNull(gate.warning(next))
    }

    @Test fun reconnectPreservesOnlyQueuedUncertaintyAndDifferentOwnersIndependent() {
        val gate=AndroidSendGate()
        val queued=gate.claim(scope)!!
        val other=scope.copy(chat=44)
        gate.claim(other)!!
        assertTrue(gate.queued(queued))
        gate.disconnect(1)
        val fresh=scope.copy(generation=2)
        val warning=gate.warning(fresh)!!
        assertNull(gate.warning(other.copy(generation=2)))
        assertNull(gate.claim(fresh))
        assertNotNull(gate.claim(fresh.copy(owner=9)))
        gate.finish(queued,true)
        assertEquals(warning,gate.warning(fresh))
        gate.forgetOwner(7)
        assertNull(gate.warning(fresh))
        assertNotNull(gate.claim(fresh))
    }
}
