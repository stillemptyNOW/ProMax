package io.github.stillemptynow.promax

import org.json.JSONArray
import org.json.JSONObject

// Correlated responses can omit an echo, but a contradictory explicit
// chat, nested chat identity or error is not proof of any message operation.
internal fun messageScopeMatches(fields: JSONObject, chat: Long): Boolean {
    if (chat == 0L || fields.hasWireError()) return false
    if (fields.has("chatId") && fields.wireLong("chatId") != chat) return false
    if (fields.has("chat")) {
        val nested = fields.optJSONObject("chat") ?: return false
        if (nested.hasWireError() || nested.wireLong("id") != chat) return false
    }
    return true
}

internal fun messageKindMatches(fields: JSONObject, kind: String): Boolean =
    !fields.has("itemType") || fields.opt("itemType") == kind

// A delayed item must never enter a regular history, quote or tombstone path.
internal fun regularMessageEnvelope(fields:JSONObject,chat:Long):Boolean =
    messageScopeMatches(fields,chat) && messageKindMatches(fields,"REGULAR") && fields.isNull("delayedAttributes")

// A distinct server wrapper may omit row echoes; it cannot contradict the
// nested ordinary row's identity or claim an unsupported/different status.
internal fun regularRowWrapperMatches(fields:JSONObject,chat:Long,rowID:Long):Boolean =
    regularMessageEnvelope(fields,chat) && (!fields.has("status") || fields.opt("status")=="SENT") &&
        (!fields.has("messageId") || deletionMessageId(fields.opt("messageId"))==rowID)

internal const val MAX_MESSAGE_TIME = 253_402_300_799_999L

internal data class AndroidTextSubmission(
    val scope: ReceiptScope, val text: String, val reply: Line?,
    val formatted: Boolean, val fire: Long?, val quiet: Boolean
)

internal object AndroidSendWire {
    /** This runs only after the exact socket/op64/sequence response. An
     * attrs-only scheduled ACK is usable only with the exact requested fire
     * time; optional identity echoes never excuse a conflicting value. */
    fun confirmedRow(scope: ReceiptScope, response: JSONObject, cid: Long, fire: Long?): JSONObject? {
        if (scope.owner <= 0L || scope.chat == 0L || cid == 0L) return null
        val row = if (response.has("message")) response.optJSONObject("message") ?: return null else response
        val kind = if (fire == null) "REGULAR" else "DELAYED"
        val statuses = if (fire == null) setOf("SENT") else setOf("SENT","DELAYED")
        for (fields in listOf(response, row)) {
            if (!messageScopeMatches(fields,scope.chat) || !messageKindMatches(fields,kind) ||
                (fields.has("status") && fields.opt("status") !in statuses) ||
                (fields.has("cid") && fields.wireLong("cid") != cid) ||
                (fields.has("sender") && fields.wireLong("sender") != scope.owner) ||
                (fire == null && !fields.isNull("delayedAttributes"))) return null
            if (fire != null && fields.has("delayedAttributes")) {
                val echoed = fields.optJSONObject("delayedAttributes") ?: return null
                if (echoed.hasWireError() || echoed.wireLong("timeToFire") != fire) return null
            }
        }
        if (fire != null) {
            if (fire !in 1L..MAX_MESSAGE_TIME) return null
            val attributes = row.optJSONObject("delayedAttributes") ?: return null
            if (attributes.hasWireError() || attributes.wireLong("timeToFire") != fire ||
                (row.has("id") && deletionMessageId(row.opt("id")) == null) ||
                (row.has("time") && row.wireLong("time")?.let { it in 1L..MAX_MESSAGE_TIME } != true) ||
                (row.has("status") && row.opt("status") !in setOf("SENT","DELAYED"))) return null
            return row
        }
        if (row.wireLong("sender") != scope.owner || deletionMessageId(row.opt("id")) == null ||
            row.wireLong("time")?.let { it in 1L..MAX_MESSAGE_TIME } != true ||
            !row.isNull("delayedAttributes") || (row.has("status") && row.opt("status") != "SENT")) return null
        return row
    }

    fun replyEligible(scope: ReceiptScope, row: Line, visible: Boolean): Boolean =
        visible && !row.unavailableReply && row.confirmed == scope && row.displayScope==scope && row.fire == 0L &&
            deletionMessageId(row.id) != null && scope.owner > 0L && scope.chat != 0L

    // Keep an invalid target explicitly selected until the user cancels or
    // selects another. A removed body must not silently become plain SEND.
    fun unavailableReply(row: Line): Line = row.copy(
        text="Сообщение недоступно", quote=null, spans=JSONArray(), editable=false,
        confirmed=null, strictRegularPayload=false, deleteProof=null, unavailableReply=true, replyReference=null, quoteSender=null
    )
}

// Session-only admission/uncertainty: no draft bodies or credentials in the
// ledger. A queued write without a valid receipt is not evidence of failure.
internal class AndroidSendGate(private val capacity: Int = 4096) {
    private data class Key(val owner: Long,val chat: Long)
    class Ticket internal constructor(val scope: ReceiptScope,val nonce: Long)
    class Warning internal constructor(val owner: Long,val chat: Long,val nonce: Long)
    private data class Pending(val ticket: Ticket,var queued: Boolean = false)
    private val pending = mutableMapOf<Key,Pending>()
    private val uncertain = mutableMapOf<Key,Warning>()
    private var nonce = 0L

    private fun key(scope:ReceiptScope)=Key(scope.owner,scope.chat)

    fun claim(scope:ReceiptScope):Ticket? {
        val key=key(scope)
        if (scope.owner <= 0L || scope.chat == 0L || key in pending || key in uncertain ||
            pending.size + uncertain.size >= capacity.coerceIn(1,4096)) return null
        return Ticket(scope,++nonce).also { pending[key]=Pending(it) }
    }

    fun queued(ticket:Ticket):Boolean {
        val item=pending[key(ticket.scope)] ?: return false
        if (item.ticket !== ticket || item.queued) return false
        item.queued=true
        return true
    }

    fun finish(ticket:Ticket,confirmed:Boolean) {
        val key=key(ticket.scope)
        val item=pending[key] ?: return
        if (item.ticket !== ticket) return
        pending.remove(key)
        if (item.queued && !confirmed) uncertain[key]=Warning(key.owner,key.chat,ticket.nonce)
    }

    fun disconnect(generation:Int) {
        pending.values.map { it.ticket }.filter { it.scope.generation==generation }
            .forEach { finish(it,false) }
    }

    fun warning(scope:ReceiptScope):Warning? = uncertain[key(scope)]

    // Only the explicit warning confirmation may release this attempt.
    // The adapter also revalidates the active, exact generation before calling.
    fun release(scope:ReceiptScope,warning:Warning):Boolean {
        val key=key(scope)
        if (uncertain[key]!==warning) return false
        uncertain.remove(key)
        return true
    }

    fun forgetOwner(owner:Long) {
        pending.keys.removeAll { it.owner==owner }
        uncertain.keys.removeAll { it.owner==owner }
    }
}
