package io.github.stillemptynow.promax

internal const val CHAT_READ_OPCODE = 50

internal data class ReadReceiptTarget(
    val owner: Long, val chat: Long, val rowKey: String, val messageId: Long, val mark: Long
) {
    fun wireFields(): Map<String, Any> = mapOf(
        "type" to "READ_MESSAGE", "chatId" to chat, "messageId" to messageId, "mark" to mark
    )
}

// Bind the reviewed viewport row to the connection on which it was observed.
internal data class ScopedIncomingTarget(val scope:ReceiptScope,val target:ReadReceiptTarget)

// A visible incoming server row is the only source of a read receipt.
internal fun readReceiptTarget(
    owner: Long, chat: Long, key: String, sender: Long, time: Long, fire: Long
): ReadReceiptTarget? {
    if (owner <= 0L || chat == 0L || sender <= 0L || sender == owner || fire != 0L ||
        time !in 1L..253_402_300_799_999L || key.isEmpty() || key.any { it !in '0'..'9' }) return null
    val messageId = key.toLongOrNull()?.takeIf { it > 0L } ?: return null
    return ReadReceiptTarget(owner, chat, key, messageId, time)
}

// Ignore precomposed offscreen rows and require most of a row (or of the
// viewport for a particularly tall row) to actually be visible.
internal fun readReceiptVisible(offset: Int, size: Int, viewportStart: Int, viewportEnd: Int): Boolean {
    val capacity = viewportEnd.toLong() - viewportStart
    if (size <= 0 || capacity <= 0L) return false
    val shown = minOf(offset.toLong() + size, viewportEnd.toLong()) - maxOf(offset.toLong(), viewportStart.toLong())
    return shown > 0 && shown * 5 >= minOf(size.toLong(), capacity) * 3
}

/** Serialized on the UI actor. Never acknowledge a failed request or a stale socket. */
internal class ReadReceiptGate {
    private data class Scope(val owner: Long, val chat: Long, val generation: Int)
    private class Ticket
    private val pending = mutableMapOf<Scope, Ticket>()
    private val acknowledged = linkedMapOf<Scope, Long>()

    fun reset() {
        pending.clear()
        acknowledged.clear()
    }

    suspend fun submit(
        target: ReadReceiptTarget, generation: Int, permitted: () -> Boolean,
        send: suspend (ReadReceiptTarget) -> Boolean
    ): Boolean {
        if (!permitted()) return false
        val scope = Scope(target.owner, target.chat, generation)
        if (scope in pending || (acknowledged[scope] ?: 0L) >= target.mark) return false
        val ticket = Ticket()
        pending[scope] = ticket
        try {
            // Recheck local privacy, account and viewport immediately before the wire call.
            if (!permitted()) return false
            if (!send(target) || pending[scope] !== ticket) return false
            acknowledged.remove(scope)
            acknowledged[scope] = target.mark
            if (acknowledged.size > 4096) acknowledged.remove(acknowledged.keys.first())
            return true
        } finally {
            if (pending[scope] === ticket) pending.remove(scope)
        }
    }
}

// Reverse-layout LazyColumn offsets start at the physical bottom. Clip the
// top (end) there; clip the start for ordinary layout. Keep the ORIGINAL
// capacity for the tall-row threshold so covering content can never make
// a receipt easier to send. All bounds use Long before doing arithmetic.
internal fun readReceiptVisibleBelowHeader(offset:Int,size:Int,viewportStart:Int,viewportEnd:Int,
    coveredPx:Int,reverse:Boolean):Boolean {
    if (coveredPx==0) return readReceiptVisible(offset,size,viewportStart,viewportEnd)
    if (size<=0 || coveredPx<0) return false
    val capacity=viewportEnd.toLong()-viewportStart
    if (capacity<=coveredPx.toLong()) return false
    val start=viewportStart.toLong()+if (reverse) 0L else coveredPx.toLong()
    val end=viewportEnd.toLong()-if (reverse) coveredPx.toLong() else 0L
    val shown=minOf(offset.toLong()+size,end)-maxOf(offset.toLong(),start)
    return shown>0L && shown*5>=minOf(size.toLong(),capacity)*3
}
