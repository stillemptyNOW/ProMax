package io.github.stillemptynow.promax

import org.json.JSONArray
import org.json.JSONObject

internal const val DELETE_MESSAGE_OPCODE = 66
internal const val DELETE_MESSAGE_EVENT = 142
internal const val MAX_DELETE_BATCH = 100
internal enum class RemovalSource { SNAPSHOT, HISTORY, SEARCH, NOTIFICATION, SEND_RESPONSE }

internal fun deletionMessageId(raw: Any?): Long? = when (raw) {
    is Long -> raw.takeIf { it > 0 }
    is Int -> raw.toLong().takeIf { it > 0 }
    is String -> raw.toLongOrNull()?.takeIf { it > 0 && it.toString() == raw }
    else -> null
}
private fun deletionChatId(raw: Any?): Long? = when (raw) {
    is Long -> raw.takeIf { it != 0L }
    is Int -> raw.toLong().takeIf { it != 0L }
    else -> null
}

// Legacy v1.3.0+124 MSG_DELETE (66), NOTIF_MSG_DELETE (142). A generic
// success without the exact messageIds list is not proof of deletion.
internal object AndroidDeletionWire {
    fun request(chat: Long, ids: Set<Long>, forEveryone: Boolean): JSONObject? {
        if (chat == 0L || ids.isEmpty() || ids.size > MAX_DELETE_BATCH || ids.any { it <= 0L }) return null
        return JSONObject().put("chatId",chat).put("messageIds",JSONArray(ids.sorted()))
            .put("forMe",!forEveryone).put("itemType","REGULAR")
    }

    private fun regular(fields:JSONObject,chat:Long):Boolean =
        regularMessageEnvelope(fields,chat)

    private fun ids(fields: JSONObject, cap: Int): Set<Long>? {
        val list = fields.optJSONArray("messageIds") ?: return null
        if (list.length() > cap) return null
        val out = linkedSetOf<Long>()
        for (i in 0 until list.length()) {
            val parsed = deletionMessageId(list.opt(i)) ?: return null
            if (!out.add(parsed)) return null
        }
        return out
    }

    // Exact related chat if echoed. Unknown, extra, duplicate, malformed or
    // errored ACK lists confirm nothing; an explicit valid subset is partial.
    fun confirmed(fields: JSONObject, chat: Long, requested: Set<Long>): Set<Long>? {
        if (chat == 0L || requested.isEmpty() || requested.size > MAX_DELETE_BATCH ||
            requested.any { it <= 0L } || !regular(fields,chat)) return null
        val confirmed = ids(fields, MAX_DELETE_BATCH) ?: return null
        return confirmed.takeIf { requested.containsAll(it) }
    }

    fun notification(fields: JSONObject): Pair<Long,Set<Long>>? {
        val chat = deletionChatId(fields.opt("chatId")) ?: deletionChatId(fields.optJSONObject("chat")?.opt("id")) ?: return null
        if (!regular(fields,chat)) return null
        val ids = ids(fields,4096)?.takeIf { it.isNotEmpty() } ?: return null
        return chat to ids
    }

    fun oversizedNotification(fields: JSONObject): Long? {
        val chat = deletionChatId(fields.opt("chatId")) ?: deletionChatId(fields.optJSONObject("chat")?.opt("id")) ?: return null
        if (!regular(fields,chat)) return null
        // Oversized is not a wildcard: every ID must still be canonical and
        // unique before we quarantine the one known affected chat.
        val valid=ids(fields,400000) ?: return null
        return chat.takeIf { valid.size>4096 }
    }

    fun removalWrapperMatches(wrapper:JSONObject,chat:Long,rowID:Long):Boolean =
        regular(wrapper,chat) && (!wrapper.has("status") || wrapper.opt("status")=="REMOVED") &&
            (!wrapper.has("messageId") || deletionMessageId(wrapper.opt("messageId"))==rowID)

    // Some server deletion events are NOTIF_MESSAGE with status REMOVED
    // rather than op142 and omit a message timestamp/body.
    fun removedMessage(event: JSONObject, source: RemovalSource): Pair<Long,Set<Long>>? {
        // A SEND response with a removed status isn't proof of deletion of
        // another loaded row. Only authoritative history/snapshot/event paths
        // may install a tombstone; a normal correlated op66 ACK is separate.
        if (source == RemovalSource.SEND_RESPONSE) return null
        val chat = deletionChatId(event.opt("chatId")) ?: return null
        if (!regular(event,chat)) return null
        val message = event.optJSONObject("message") ?: return null
        if (!regular(message,chat) || message.opt("status") != "REMOVED") return null
        val id = deletionMessageId(message.opt("id")) ?: return null
        if (!removalWrapperMatches(event,chat,id) || !removalWrapperMatches(message,chat,id)) return null
        return chat to setOf(id)
    }

    // A strict regular text response shape isn't proof of plaintext by itself.
    // The production caller only grants delete eligibility after the exact
    // correlated SEND of a normal text that originated in this client.
    private val regularKeys = setOf("id","sender","time","text","cid","chatId","status","attaches","elements")
    fun regularShape(row: JSONObject): Boolean {
        if (row.keys().asSequence().any { it !in regularKeys }) return false
        if (row.has("status") && row.opt("status") != "SENT") return false
        val text = row.opt("text") as? String ?: return false
        if (text.isBlank()) return false
        return listOf("attaches","elements").all { key ->
            !row.has(key) || row.optJSONArray(key)?.length() == 0
        }
    }

    fun matchesOwnPlainSend(row: JSONObject, sentText: String, rawShape: Boolean,
                            provenOwn: Boolean, provenDialog: Boolean, normalBody: Boolean): Boolean =
        rawShape && regularShape(row) && provenOwn && provenDialog && normalBody && sentText.isNotBlank() &&
            row.opt("text") == sentText
}

internal data class DeleteScope(val owner: Long,val generation: Int,val chat: Long)
// Capture the explicitly reviewed scope/IDs before the UI opens its dialog.
// A later coroutine cannot retarget the same message IDs to a new session.
internal class DeleteConfirmation private constructor(val scope: DeleteScope,val requested: Set<Long>) {
    fun matches(current: DeleteScope?, eligible: Set<Long>): Boolean =
        scope == current && eligible.containsAll(requested)

    companion object {
        fun capture(scope: DeleteScope, selected: Set<String>, eligible: Set<Long>): DeleteConfirmation? {
            if (scope.owner <= 0L || scope.chat == 0L || selected.isEmpty() || selected.size > MAX_DELETE_BATCH) return null
            val ids = selected.mapNotNull(::deletionMessageId).toSet()
            if (ids.size != selected.size || !eligible.containsAll(ids)) return null
            return DeleteConfirmation(scope,ids.toSet())
        }
    }
}

private data class DeleteKey(val chat: Long,val id: Long)
internal data class DeleteResult(val requested: Set<Long>,val confirmed: Set<Long>,val uncertain: Boolean = false) {
    val remaining: Set<Long> get() = requested - confirmed
}

// UI-actor only. IDs, never message text. Same-owner reconnect keeps
// tombstones; account replacement resets. Capacity overflow fails closed
// instead of evicting deletion knowledge and resurrecting stale history.
internal class AndroidDeletionLedger(maxEntries: Int = 8192) {
    private val capacity = maxEntries.coerceIn(1,8192)
    private var owner = 0L
    private var connection: Int? = null
    private val removed = linkedSetOf<DeleteKey>()
    private val affectedChats = mutableSetOf<Long>()
    private val uncertain = mutableSetOf<DeleteKey>()
    private val quarantined = mutableSetOf<Long>()
    private var pending: Ticket? = null

    class Ticket internal constructor(val scope: DeleteScope,val requested: Set<Long>,val nonce: Long)
    private var nonce = 0L

    val requiresResync get() = quarantined.isNotEmpty()
    fun isQuarantined(scope:DeleteScope):Boolean = accepts(scope) && scope.chat in quarantined
    fun bind(account: Long, generation: Int) {
        disconnect()
        if (owner != account || account <= 0L) forget()
        owner = account
        connection = generation.takeIf { account > 0L }
    }

    fun disconnect() {
        pending?.let { markUncertain(it.scope,it.requested) }
        pending = null
        connection = null
    }

    fun forget() {
        owner = 0L; connection = null; pending = null
        removed.clear(); affectedChats.clear(); uncertain.clear(); quarantined.clear()
    }

    private fun accepts(scope: DeleteScope) =
        owner > 0L && owner == scope.owner && connection == scope.generation && scope.chat != 0L

    fun visible(scope: DeleteScope,id: Long?): Boolean {
        if (!accepts(scope) || scope.chat in quarantined) return false
        return if (id == null) scope.chat !in affectedChats else DeleteKey(scope.chat,id) !in removed
    }

    fun canRequest(scope: DeleteScope,id: Long): Boolean =
        id > 0L && visible(scope,id) && DeleteKey(scope.chat,id) !in uncertain

    fun begin(scope: DeleteScope, requested: Set<Long>, eligibleOwnRows: Set<Long>): Ticket? {
        if (pending != null || requested.isEmpty() || requested.size > MAX_DELETE_BATCH ||
            !eligibleOwnRows.containsAll(requested) || !requested.all { canRequest(scope,it) }) return null
        return Ticket(scope,requested.toSet(),++nonce).also { pending = it }
    }

    fun observe(scope: DeleteScope, ids: Set<Long>): Boolean {
        if (!accepts(scope) || ids.isEmpty() || ids.any { it <= 0L }) return false
        if (scope.chat in quarantined) return true
        val keys=ids.map { DeleteKey(scope.chat,it) }.toSet()
        val delta=keys-removed
        // Never evict or partially install an oversized batch. Hide only
        // its affected chat; unrelated verified conversations stay visible.
        if (delta.size>capacity-removed.size) {
            quarantined.add(scope.chat)
            return true
        }
        uncertain.removeAll(keys)
        removed.addAll(delta)
        affectedChats.add(scope.chat)
        return true
    }

    // Malformed/unknown response: no optimistic hide, no automatic retry.
    // A genuine NOTIF deletion may still remove such a row independently.
    fun finish(ticket: Ticket, confirmed: Set<Long>?): DeleteResult? {
        if (pending !== ticket || !accepts(ticket.scope)) return null
        pending = null
        if (confirmed == null || !ticket.requested.containsAll(confirmed)) {
            markUncertain(ticket.scope,ticket.requested)
            return DeleteResult(ticket.requested,emptySet(),true)
        }
        if (confirmed.isNotEmpty()) observe(ticket.scope,confirmed)
        val missing = ticket.requested - confirmed
        if (missing.isNotEmpty()) markUncertain(ticket.scope,missing)
        return DeleteResult(ticket.requested,confirmed,missing.isNotEmpty())
    }

    fun requireResync(scope: DeleteScope): Boolean {
        if (!accepts(scope)) return false
        quarantined.add(scope.chat)
        return true
    }

    private fun markUncertain(scope: DeleteScope, ids: Set<Long>) {
        val delta=ids.map { DeleteKey(scope.chat,it) }.toSet()-removed-uncertain
        if (delta.size>capacity-uncertain.size) quarantined.add(scope.chat)
        else uncertain.addAll(delta)
    }
}
