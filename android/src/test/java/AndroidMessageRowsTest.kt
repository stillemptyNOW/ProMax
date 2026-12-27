package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AndroidMessageRowsTest {
    private val scope=ReceiptScope(7,1,42)
    private fun row(id:Long=8)=JSONObject().put("id",id).put("time",1000).put("sender",9).put("text","synthetic body")
    private fun linked(kind:String="REPLY",target:Long?=8,chat:Long?=42):Line {
        val link=JSONObject().put("type",kind).put("message",JSONObject().put("text","synthetic quote"))
        if (target!=null) link.put("messageId",target)
        if (chat!=null) link.put("chatId",chat)
        return AndroidMessageRows.parse(row(9).put("link",link),scope,scope)!!
    }

    @Test fun strictDisplayScopeIsSeparateFromDeliveryProof() {
        val ordinary=AndroidMessageRows.parse(row(),scope)!!
        assertEquals(scope,ordinary.displayScope)
        assertNull(ordinary.confirmed)
        assertEquals(scope,AndroidMessageRows.parse(row(),scope,scope)?.confirmed)
        assertNull(AndroidMessageRows.parse(row(),scope,scope.copy(generation=2))?.confirmed)
        for ((key,value) in listOf("chatId" to 43,"chatId" to "42","id" to "08","id" to false,
            "sender" to true,"time" to "1000","error" to false,"itemType" to "DELAYED","status" to "REMOVED"))
            assertNull(key,AndroidMessageRows.parse(row().put(key,value),scope))
        assertNull(AndroidMessageRows.parse(row().put("delayedAttributes",JSONObject().put("timeToFire",5000)),scope))
        val delayed=row().put("itemType","DELAYED").put("delayedAttributes",JSONObject().put("timeToFire",5000))
        assertEquals(5000L,AndroidMessageRows.parse(delayed,scope,kind="DELAYED")?.fire)
        assertNull(AndroidMessageRows.parse(row(),scope,kind="DELAYED"))
    }

    @Test fun onlyAffectedReplyCopiesAreRedactedAndIndependentForwardSurvives() {
        val ledger=AndroidDeletionLedger().also { it.bind(7,1);it.observe(DeleteScope(7,1,42),setOf(8L)) }
        fun reconcile(item:Line)=AndroidMessageRows.redactQuote(item,42,{ it in setOf(42L,43L) }) { chat,id -> ledger.visible(DeleteScope(7,1,chat),id) }
        assertEquals("Сообщение недоступно",reconcile(linked()).quote)
        assertEquals("Сообщение недоступно",reconcile(linked(target=null)).quote)
        assertEquals("synthetic quote",reconcile(linked(target=10)).quote)
        assertEquals("synthetic quote",reconcile(linked(chat=43)).quote)
        assertEquals("synthetic quote",reconcile(linked(chat=44)).quote)
        assertEquals("synthetic quote",reconcile(linked(kind="FORWARD")).quote)
        ledger.observe(DeleteScope(7,1,43),setOf(8L))
        assertEquals("Сообщение недоступно",reconcile(linked(chat=43)).quote)
        val conflicting=JSONObject().put("type","REPLY").put("messageId",8)
            .put("message",JSONObject().put("id",10).put("text","synthetic quote"))
        val parsed=AndroidMessageRows.parse(row(9).put("link",conflicting),scope)!!
        assertNull(parsed.replyReference?.id)
        assertEquals("Сообщение недоступно",reconcile(parsed).quote)
    }
    @Test fun conflictingExplicitReplyChatCannotDefaultToUnrelatedContainingRoom() {
        val ledger=AndroidDeletionLedger().also { it.bind(7,1);it.observe(DeleteScope(7,1,42),setOf(8L)) }
        val enclosing=scope.copy(chat=99)
        fun item(kind:String,nested:Any)=row(10).put("link",JSONObject().put("type",kind).put("chatId",42).put("messageId",8)
            .put("message",JSONObject().put("id",8).put("chatId",nested).put("text","synthetic copied quote")))
        fun redact(value:JSONObject):Line=AndroidMessageRows.redactQuote(AndroidMessageRows.parse(value,enclosing)!!,99,{it in setOf(42L,43L,99L)}) { chat,id -> ledger.visible(DeleteScope(7,1,chat),id) }
        for (bad in listOf(43,true,"42",JSONObject.NULL)) {
            val hidden=redact(item("REPLY",bad))
            assertTrue(hidden.replyReference!!.ambiguousChat)
            assertEquals("Сообщение недоступно",hidden.quote)
        }
        assertEquals("Сообщение недоступно",redact(item("REPLY",42)).quote)
        assertEquals("synthetic copied quote",redact(item("FORWARD",43)).quote)
        assertEquals("synthetic copied quote",redact(item("REPLY",43).apply {getJSONObject("link").put("chatId",43)}).quote)
    }

    @Test fun quoteAuthorRequiresAnUnambiguousSameChatReplyAndStrictSender() {
        fun linked(sender:Any,type:String="REPLY",sourceChat:Any=42L,nestedID:Any=8L,
                   status:String="ACTIVE",error:Any?=null):Line {
            val nested=JSONObject().put("id",nestedID).put("sender",sender).put("text","source")
                .put("chatId",sourceChat).put("status",status)
            if (error!=null) nested.put("error",error)
            val link=JSONObject().put("type",type).put("messageId",8L).put("message",nested)
            return checkNotNull(AndroidMessageRows.parse(row(9).put("link",link),scope))
        }
        assertEquals(17L,linked(17L).quoteSender)
        for (sender in listOf(true,"17",0L,-17L,17.0,JSONObject.NULL)) assertNull(linked(sender).quoteSender)
        assertNull(linked(17L,type="FORWARD").quoteSender)
        assertNull(linked(17L,sourceChat=43L).quoteSender)
        assertNull(linked(17L,sourceChat="42").quoteSender)
        assertNull(linked(17L,nestedID=9L).quoteSender)
        assertNull(linked(17L,status="REMOVED").quoteSender)
        assertNull(linked(17L,error="source unavailable").quoteSender)
        val source=linked(17L)
        val visible=AndroidMessageRows.redactQuote(source,42,{true}) { _,_->true }
        assertEquals(17L,visible.quoteSender)
        val removed=AndroidMessageRows.redactQuote(source,42,{true}) { _,_->false }
        assertNull(removed.quoteSender)
        assertEquals("Сообщение недоступно",removed.quote)
        val cleared=AndroidSendWire.unavailableReply(source)
        assertNull(cleared.quoteSender)
        assertNull(cleared.quote)
    }

}
