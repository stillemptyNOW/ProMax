package io.github.stillemptynow.promax

import org.json.JSONArray
import org.json.JSONObject

/**
 * Optional source for the isolated offline rendering process. The normal
 * application's manifest and Application class do not implement this hook.
 * Interactive fixtures only mutate synthetic, in-memory state.
 */
internal interface OfflineUiSnapshotSource {
    val uiSnapshot: OfflineUiSnapshot
    val designPreview: OfflineUiDesignPreview? get() = null
}

internal data class OfflineUiSnapshot(
    val stage: Stage,
    val viewer: Long = 0L,
    val names: Map<Long, String> = emptyMap(),
    val rooms: List<Room> = emptyList(),
    val history: Map<Long, List<Line>> = emptyMap(),
    val openRoom: Long? = null,
    val incoming: Boolean = false,
    val calls: List<CallRecord> = emptyList(),
    val contacts: Map<Long, ContactMetadata> = emptyMap(),
    val folderFixture: OfflineFolderFixture? = null,
    val badgeFixture: Boolean = false
)

// Isolated rendering only: the production ChatFolders reducer/GET272 decoder
// receives an invented wire-shaped reply and an account-scoped memory store.
// No websocket, Vault, files, live account, or production mutation path.
internal data class OfflineFolderFixture(val wireResponse:String,val initialArchive:Set<Long>) {
    fun open(owner:Long,generation:Int,roomIDs:Set<Long>):ChatFolders {
        require(owner > 0L && generation >= 0)
        val allowedRooms = roomIDs.toSet()
        require(initialArchive.size <= 10000 && 0L !in initialArchive && allowedRooms.containsAll(initialArchive))
        val response = JSONObject(wireResponse).toString()
        val key = "chat-archive.v1.$owner"
        var archive = JSONArray(initialArchive.sorted()).toString()
        return ChatFolders(owner,generation,request={ op, body ->
            val request = MaxWire.decode(MaxWire.packet(op,1,body))
            check(request.op == 272 && request.cmd == 0 && request.seq == 1 && request.fields.length() == 1 && request.fields.wireLong("folderSync") == 0L)
            val reply = MaxWire.decode(MaxWire.packet(272,1,JSONObject(response),1))
            check(reply.op == 272 && reply.cmd == 1 && reply.seq == 1)
            reply.fields
        },read={ requestedKey ->
            check(requestedKey == key)
            archive
        },write={ requestedKey,value ->
            check(requestedKey == key)
            val ids = JSONArray(value)
            check(ids.length() <= 10000)
            val seen = mutableSetOf<Long>()
            for (i in 0 until ids.length()) {
                val id = when (val raw=ids.get(i)) {
                    is Long -> raw
                    is Int -> raw.toLong()
                    else -> error("Invalid synthetic archive ID")
                }
                check(id != 0L && id in allowedRooms && seen.add(id))
            }
            archive = value
        })
    }
}
