package io.github.stillemptynow.promax

import org.json.JSONObject

internal data class Room(
    val id: Long, val title: String, val preview: String, val time: Long, val muted: Boolean,
    val peer: Long? = null, val hasLiveMute: Boolean = false,
    val receipt: PeerReceipt? = null, val liveIdentity: Boolean = false,
    val folderType: String? = null,
    val previewMessageId: Long? = null
)

// NOTIF_CHAT can carry metadata without a last message. Message timestamps
// order previews, not notification preferences. Preserve known mute state
// when a partial update or an older paginated snapshot omits it.
internal fun mergeRoom(
    previous: Room?, item: JSONObject, people: Map<Long, String>, owner: Long, live: Boolean, generation: Int
): Room {
    val id = item.optLong("id")
    val current = previous ?: Room(id, "Чат $id", "", 0L, false)
    if (item.hasWireError()) return current
    val last = item.optJSONObject("lastMessage")?.takeIf {
        messageScopeMatches(it,id) && messageKindMatches(item,"REGULAR") &&
            messageKindMatches(it,"REGULAR") && it.opt("status")!="REMOVED" && it.isNull("delayedAttributes") &&
            (!it.has("id") || deletionMessageId(it.opt("id"))!=null) &&
            (!it.has("messageId") || (deletionMessageId(it.opt("id"))!=null &&
                deletionMessageId(it.opt("messageId"))==deletionMessageId(it.opt("id"))))
    }
    val time = last?.wireLong("time")?.takeIf { it in 1L..MAX_MESSAGE_TIME }
    val freshPreview = time != null && time >= current.time
    val lastId = deletionMessageId(last?.opt("id"))
    val lastText = last?.opt("text") as? String
    // A partial row with a different ID but equal timestamp must not relabel
    // old preview text as another message, bypassing a deletion tombstone.
    val preservePreview = !freshPreview || (lastText == null && time == current.time &&
        (lastId == null || lastId == current.previewMessageId))
    val freshMetadata = live || previous == null || time == null || freshPreview
    val other = item.optJSONObject("participants")?.keys()?.asSequence()
        ?.mapNotNull { it.toLongOrNull() }?.firstOrNull { it != owner }
    val type = item.opt("type") as? String
    val identity = item.has("type") || item.has("participants")
    val applyIdentity = freshMetadata && (live || !current.liveIdentity)
    val receipt = if (applyIdentity) PeerReceipt.snapshot(ReceiptScope(owner, generation, id), item, current.receipt)
        else current.receipt
    val peer = when {
        !applyIdentity || type == null -> current.peer
        type == "DIALOG" -> other ?: current.peer
        else -> null
    }
    val title = (item.opt("title") as? String)?.takeIf { it.isNotBlank() }
        ?: people[other]?.takeIf { it.isNotBlank() }
    val mute = item.opt("muted") as? Boolean
    val acceptMute = mute != null && (live || (!current.hasLiveMute && freshMetadata))
    return current.copy(
        title = if (freshMetadata) title ?: current.title else current.title,
        preview = if (preservePreview) current.preview else lastText.orEmpty(),
        time = if (freshPreview) time!! else current.time,
        previewMessageId = if (preservePreview) current.previewMessageId else lastId.takeIf { lastText != null },
        muted = if (acceptMute) mute!! else current.muted,
        folderType = if (applyIdentity && item.has("type")) type else current.folderType,
        peer = peer,
        receipt = receipt,
        liveIdentity = current.liveIdentity || (live && identity),
        hasLiveMute = current.hasLiveMute || (live && mute != null)
    )
}

// Scope the loading flag to the connection generation, not the ViewModel's
// lifetime. Old request completions must not cancel a newer loading state.
internal data class CallLoadGate(private val generation: Int? = null) {
    val busy: Boolean get() = generation != null

    fun start(current: Int): CallLoadGate = if (busy) this else CallLoadGate(current)
    fun finish(completed: Int): CallLoadGate = if (generation == completed) reset() else this
    fun reset(): CallLoadGate = CallLoadGate()
}
