package io.github.stillemptynow.promax

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject

// v1.3.0+124: backend/models/chat_folder.dart and backend/modules/folders.dart.
internal data class ChatFolder(
    val id: String, val title: String, val include: Set<Long>, val types: Set<String>, val hideEmpty: Boolean
) {
    fun contains(room: Room, archived: Set<Long>): Boolean =
        room.id in include || (room.id !in archived && room.folderType in types)
}

internal data class FolderList(val tabs: List<ChatFolder> = emptyList(), val partial: Boolean = false)

internal object FolderWire {
    private fun id(value: Any?): String = when (value) {
        is String, is Long, is Int -> value.toString().also { require(it.length in 1..128 && it.isNotBlank()) }
        else -> error("Invalid folder ID")
    }

    private fun JSONObject.values(key: String, limit: Int): List<Any> {
        if (!has(key)) return emptyList()
        val array = getJSONArray(key)
        require(array.length() <= limit)
        return List(array.length()) { array.get(it) }
    }

    // Exact legacy chat_folder.dart model plus native hideEmpty. Favorites,
    // emoji and updateTime are verified display/order metadata. Imported or
    // widget/subject definitions may encode rules we cannot evaluate.
    private val knownKeys=setOf("id","title","include","filters","options","favorites","hideEmpty",
        "widgets","filterSubjects","updateTime","sourceId","emoji","error")
    // A restriction we cannot evaluate must never broaden a folder.
    private fun parse(item: JSONObject, key: String): ChatFolder {
        require(!item.hasWireError())
        require(item.keys().asSequence().all { it in knownKeys })
        require(item.isNull("sourceId"))
        require(item.isNull("widgets") || item.getJSONArray("widgets").length()==0)
        require(item.isNull("emoji") || item.opt("emoji") is String)
        require(item.isNull("updateTime") || item.wireLong("updateTime")?.let { it>=0L } == true)
        require(item.values("favorites",10000).all {
            val raw=id(it);raw.toLongOrNull()?.let { n -> n!=0L && n.toString()==raw } == true
        })
        val title = (item.opt("title") as? String)?.trim().orEmpty()
        require(title.isNotBlank() && title.length <= 128 && title.none { it.isISOControl() })
        require(item.isNull("filterSubjects") || item.getJSONObject("filterSubjects").length() == 0)
        require(!item.has("exclude"))
        val include = item.values("include", 10000).map {
            val raw = id(it)
            requireNotNull(raw.toLongOrNull()?.takeIf { n -> n != 0L && n.toString() == raw })
        }.toSet()
        val types = item.values("filters", 32).flatMap {
            when (id(it)) {
                "2", "CHANNEL" -> listOf("CHANNEL")
                "3", "GROUP", "CHAT" -> listOf("GROUP", "CHAT")
                "4", "DIALOG" -> listOf("DIALOG")
                else -> error("Unsupported filter")
            }
        }.toSet()
        require(!item.has("hideEmpty") || item.opt("hideEmpty") is Boolean)
        val options = item.values("options", 32).map { id(it) }
        // Legacy's only defined flags are HIDE_EMPTY plus read-only/editor
        // affordances. Unknown future flags may be restrictions: hide the
        // whole folder rather than silently broadening its membership.
        require(options.all { it in setOf("0", "1", "2", "3", "4", "HIDE_EMPTY",
            "NO_DELETE", "NO_TITLE_EDIT", "NO_FILTERS_EDIT", "CHAT_SUGGEST") })
        val hide = item.opt("hideEmpty") == true || "0" in options || "HIDE_EMPTY" in options
        return ChatFolder(key, title, include, types, hide)
    }

    fun invalidates(data: JSONObject): Boolean = !data.hasWireError() && (
        data.optJSONArray("folders") != null || data.optJSONObject("folder") != null ||
        data.optJSONArray("foldersOrder") != null || data.wireLong("folderSync") != null)

    fun decode(data: JSONObject): FolderList {
        require(!data.hasWireError() && data.has("folders") && !data.has("folder"))
        val order = data.values("foldersOrder", 256).map(::id)
        val seen = mutableSetOf<String>()
        var partial = false
        val tabs = data.values("folders", 256).mapNotNull { value ->
            val item = value as? JSONObject ?: error("Invalid folder")
            val key = id(item.opt("id"))
            require(seen.add(key))
            if (key == "all.chat.folder") return@mapNotNull null
            try { parse(item, key) } catch (_: Exception) { partial = true; null }
        }
        return FolderList(tabs.sortedBy { order.indexOf(it.id).takeIf { i -> i >= 0 } ?: Int.MAX_VALUE }, partial)
    }
}

internal data class FolderState(
    val list: FolderList = FolderList(), val refreshing: Boolean = false, val failed: Boolean = false,
    val archived: Set<Long>? = null, val saving: Boolean = false, val archiveError: Boolean = false
) {
    fun visibleTabs(rooms: Collection<Room>):List<ChatFolder> {
        val known=archived ?:return emptyList()
        return list.tabs.filter { folder -> !folder.hideEmpty || rooms.any { folder.contains(it,known) } }
    }

    fun visibleRooms(rooms:Collection<Room>,folder:ChatFolder?,archive:Boolean,query:String,peer:Long?):List<Room> {
        // Null means the local archive record is unknown/unreadable, not an
        // empty archive. Keep the list hidden until a genuine read succeeds.
        val known=archived ?:return emptyList()
        return rooms.filter { room ->
            val hidden=room.id in known
            val visible=if (archive) hidden else folder?.contains(room,known) ?: !hidden
            visible && (room.title.contains(query,true) || room.preview.contains(query,true) ||
                (peer!=null && room.peer==peer))
        }.sortedByDescending { it.time }
    }
}

// One instance per verified connection. All state transitions run on the session's UI actor.
internal class ChatFolders(
    val owner: Long, val generation: Int,
    private val request: suspend (Int, JSONObject) -> JSONObject,
    private val read: suspend (String) -> String?,
    private val write: suspend (String, String) -> Unit
) {
    init { require(owner > 0) }
    private val archiveKey = "chat-archive.v1.$owner"
    private val output = MutableStateFlow(FolderState())
    val state = output.asStateFlow()
    private var active = true
    private var invalidated = false

    fun close() {
        active = false
        output.value = FolderState()
    }

    suspend fun refresh(notification: Boolean = false) {
        if (!active) return
        if (output.value.refreshing) {
            if (notification) invalidated = true
            return
        }
        output.value = output.value.copy(refreshing = true, failed = false)
        try {
            do {
                invalidated = false
                val result = try {
                    val response = request(272, JSONObject().put("folderSync", 0))
                    withContext(Dispatchers.Default) { FolderWire.decode(response) }
                } catch (_: TimeoutCancellationException) {
                    currentCoroutineContext().ensureActive()
                    null
                } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
                if (!active) return
                if (!invalidated) output.value = output.value.copy(list = result ?: FolderList(), failed = result == null)
            } while (invalidated)
        } finally {
            if (active) output.value = output.value.copy(refreshing = false)
        }
    }

    suspend fun loadArchive() {
        if (!active || output.value.saving || output.value.archived != null) return
        output.value = output.value.copy(saving = true, archiveError = false)
        try {
            val raw = read(archiveKey)
            val array = if (raw == null) JSONArray() else JSONArray(raw)
            require(array.length() <= 10000 && (raw == null || raw == array.toString()))
            val ids = buildSet {
                for (i in 0 until array.length()) {
                    val id = when (val value = array.get(i)) {
                        is Long -> value
                        is Int -> value.toLong()
                        else -> error("Invalid local archive ID")
                    }
                    require(id != 0L && add(id))
                }
            }
            if (active) output.value = output.value.copy(archived = ids)
        } catch (e: CancellationException) { throw e } catch (_: Exception) {
            if (active) output.value = output.value.copy(archiveError = true)
        } finally {
            if (active) output.value = output.value.copy(saving = false)
        }
    }

    suspend fun archive(ids: Set<Long>, add: Boolean): Boolean {
        val old = output.value.archived ?: return false
        if (!active || output.value.saving || ids.isEmpty() || 0L in ids) return false
        val next = if (add) old + ids else old - ids
        output.value = output.value.copy(saving = true)
        try {
            require(next.size <= 10000)
            write(archiveKey, JSONArray(next.toList()).toString())
            if (!active) return false
            output.value = output.value.copy(archived = next, archiveError = false)
            return true
        } catch (e: CancellationException) { throw e } catch (_: Exception) {
            if (active) output.value = output.value.copy(archiveError = true)
            return false
        } finally {
            if (active) output.value = output.value.copy(saving = false)
        }
    }
}
