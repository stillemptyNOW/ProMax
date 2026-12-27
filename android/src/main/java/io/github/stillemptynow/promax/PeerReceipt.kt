package io.github.stillemptynow.promax

import org.json.JSONObject

// JSONObject.optLong also accepts strings and rounds floating point values.
internal fun JSONObject.wireLong(key: String): Long? = when (val value = opt(key)) {
    is Long -> value
    is Int -> value.toLong()
    else -> null
}

// A protocol failure is never proof; absent or JSON-null means no explicit error.
internal fun JSONObject.hasWireError(): Boolean = !isNull("error")

private const val LAST_MILLIS = 253_402_300_799_999L
private fun JSONObject.timestamp(key: String) = wireLong(key)?.takeIf { it in 1..LAST_MILLIS }

internal enum class Delivery { SENT, READ }

internal data class ReceiptScope(val owner: Long, val generation: Int, val chat: Long) {
    // Validate before the display parser can coerce a string or truncate a fractional timestamp.
    fun serverRow(row: JSONObject, envelope: JSONObject): ReceiptScope? {
        if (owner <= 0 || chat == 0L || (row.wireLong("sender") ?: 0L) <= 0L ||
            row.timestamp("time") == null || (row.has("status") && row.opt("status")!="SENT")) return null
        for (obj in listOf(envelope, row)) {
            if (!regularMessageEnvelope(obj,chat)) return null
        }
        val id = row.opt("id")
        val serverId = if (id is String) id.toLongOrNull()?.takeIf { it.toString() == id } else row.wireLong("id")
        if (serverId == null || serverId <= 0L || !regularRowWrapperMatches(envelope,chat,serverId) || !regularRowWrapperMatches(row,chat,serverId)) return null
        return this
    }

    fun confirmed(row: JSONObject, envelope: JSONObject, cid: Long? = null): ReceiptScope? {
        if (row.wireLong("sender") != owner || serverRow(row, envelope) == null) return null
        // SEND is already correlated by exact socket, sequence, opcode and generation.
        // If a server echoes a cid at either level, it must agree with that request.
        if (cid != null && (envelope.optJSONObject("message") !== row ||
                (row.has("cid") && row.wireLong("cid") != cid) ||
                (envelope.has("cid") && envelope.wireLong("cid") != cid))) return null
        return this
    }

    fun delivery(confirmed: ReceiptScope?, time: Long, dialog: PeerReceipt?): Delivery? {
        if (confirmed != this || time !in 1..LAST_MILLIS) return null
        return if (dialog?.scope == this && dialog.mark >= time) Delivery.READ else Delivery.SENT
    }
}

// Keep identity separate from Room.peer, which can be populated for display by partial metadata.
internal data class PeerReceipt(val scope: ReceiptScope, val peer: Long, val mark: Long) {
    companion object {
        fun snapshot(scope: ReceiptScope, item: JSONObject, previous: PeerReceipt?): PeerReceipt? {
            if (item.hasWireError()) return null
            val old = previous?.takeIf { it.scope == scope }
            if (!item.has("type") && !item.has("participants")) return old
            if (scope.owner <= 0L || scope.chat == 0L || item.wireLong("id") != scope.chat ||
                item.opt("type") != "DIALOG") return null
            val pair = item.optJSONObject("participants") ?: return null
            val owner = scope.owner.toString()
            if (pair.length() != 2 || !pair.has(owner)) return null
            val key = pair.keys().asSequence().singleOrNull { it != owner } ?: return null
            val peer = key.toLongOrNull()?.takeIf { it > 0 && it.toString() == key } ?: return null
            val prior = old?.takeIf { it.peer == peer }?.mark ?: 0L
            return PeerReceipt(scope, peer, maxOf(prior, pair.timestamp(key) ?: 0L))
        }
    }

    fun advance(current: ReceiptScope, frame: MaxFrame): PeerReceipt {
        val f = frame.fields
        if (frame.cmd != 0 || frame.op != 130 || current != scope ||
            !regularMessageEnvelope(f,scope.chat) ||
            f.wireLong("chatId") != scope.chat || f.wireLong("userId") != peer ||
            (f.has("setAsUnread") && f.opt("setAsUnread") != false)) return this
        val next = f.timestamp("mark") ?: return this
        return if (next > mark) copy(mark = next) else this
    }
}

// Route only to an existing room. The socket identity is checked by MaxClient before dispatch.
internal fun Map<Long, Room>.withPeerMark(owner: Long, generation: Int, frame: MaxFrame): Map<Long, Room> {
    val id = frame.fields.wireLong("chatId") ?: return this
    val room = get(id) ?: return this
    val old = room.receipt ?: return this
    val next = old.advance(ReceiptScope(owner, generation, id), frame)
    return if (next == old) this else this + (id to room.copy(receipt = next))
}
