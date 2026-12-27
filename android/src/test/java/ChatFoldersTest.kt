package io.github.stillemptynow.promax

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ChatFoldersTest {
    private fun page(title: String = "One") = JSONObject("""{"folders":[{"id":"one","title":"$title","include":[-7]}]}""")
    private fun room(id: Long, type: String?) = mergeRoom(null,
        JSONObject().put("id", id).put("type", type), emptyMap(), 11, false, 2)

    @Test fun requestOrderAndMembershipThroughWire() = runBlocking {
        val response = JSONObject("""{"folderSync":5,"foldersOrder":[42,"one"],"folders":[
            {"id":"one","title":"Manual","include":["-7"],"updateTime":123,"emoji":"★","favorites":[-7],"widgets":[]},
            {"id":"all.chat.folder","title":"All"},
            {"id":42,"title":"Types","filters":[2,"3","DIALOG"],"options":["HIDE_EMPTY"]}]}""")
        val client = ChatFolders(11, 2, { op, fields ->
            val frame = MaxWire.decode(MaxWire.packet(op, 4, fields))
            assertEquals(272, frame.op)
            assertEquals(1, frame.fields.length())
            assertEquals(0L, frame.fields.wireLong("folderSync"))
            MaxWire.decode(MaxWire.packet(op, 4, response, 1)).fields
        }, { null }, { _, _ -> fail() })
        client.refresh()
        val list = client.state.value.list
        assertFalse(list.partial)
        assertEquals(listOf("42","one"), list.tabs.map { it.id })
        val (types, manual) = list.tabs
        assertTrue(types.hideEmpty)
        for (kind in listOf("CHANNEL","DIALOG","CHAT","GROUP")) {
            assertTrue(types.contains(room(-7,kind), emptySet()))
            assertFalse(types.contains(room(-7,kind), setOf(-7)))
        }
        assertFalse(types.contains(room(-7,null), emptySet()))
        assertFalse(types.contains(room(-7,"UNKNOWN"), emptySet()))
        assertTrue(manual.contains(room(-7,null), setOf(-7)))
        assertFalse(manual.contains(room(-8,"DIALOG"), emptySet()))
    }

    @Test fun malformedCannotBroadenFolder() {
        for (value in listOf("UNREAD", "MUTED", "OWNER", "CONTACT", "BOT", 99, true, 2.5, JSONObject.NULL)) {
            val input = page()
            input.getJSONArray("folders").getJSONObject(0).put("filters", JSONArray().put("CHANNEL").put(value))
            val decoded = FolderWire.decode(input)
            assertTrue(decoded.partial)
            assertTrue(decoded.tabs.isEmpty())
        }
        for (bad in listOf(JSONObject(), page().put("folders",true), page().put("error",1),
                page().put("folder", JSONObject()), page().apply { getJSONArray("folders").put(getJSONArray("folders").get(0)) })) {
            assertThrows(Exception::class.java) { FolderWire.decode(bad) }
        }
        val subjects = page()
        subjects.getJSONArray("folders").getJSONObject(0).put("filterSubjects", JSONObject().put("x",1))
        assertTrue(FolderWire.decode(subjects).tabs.isEmpty())
        assertTrue(FolderWire.decode(JSONObject().put("folders",JSONArray())).tabs.isEmpty())
    }

    @Test fun unknownOptionCannotSilentlyBroadenFolder() {
        fun options(vararg values: Any) = page().apply {
            getJSONArray("folders").getJSONObject(0).put("options", JSONArray(values.toList()))
        }
        for (unknown in listOf(5, "FUTURE_RESTRICTION", "05", true, 1.5, JSONObject.NULL)) {
            val result = FolderWire.decode(options("NO_DELETE", unknown))
            assertTrue(result.partial)
            assertTrue(result.tabs.isEmpty())
        }
        val known = FolderWire.decode(options(0, 1, "NO_TITLE_EDIT", 3, "CHAT_SUGGEST"))
        assertFalse(known.partial)
        assertTrue(known.tabs.single().hideEmpty)
        assertTrue(known.tabs.single().contains(room(-7, "DIALOG"), emptySet()))
    }

    @Test fun staleMetadataCannotRestorePreviousRoomType() {
        val initial = room(9, "CHANNEL")
        val live = mergeRoom(initial, JSONObject("""{"id":9,"type":"GROUP"}"""), emptyMap(), 11,true,2)
        val stale = mergeRoom(live, JSONObject("""{"id":9,"type":"CHANNEL"}"""), emptyMap(), 11,false,2)
        assertEquals("GROUP", stale.folderType)
        val partial = mergeRoom(stale, JSONObject("""{"id":9,"muted":true}"""), emptyMap(), 11,true,2)
        assertEquals("GROUP", partial.folderType)
    }

    @Test fun wireErrorsAndUnrelatedNotificationsAreIgnored() {
        val notice = MaxWire.decode(MaxWire.packet(277, 2, JSONObject().put("folderSync", 9)))
        assertTrue(FolderWire.invalidates(notice.fields))
        assertFalse(FolderWire.invalidates(notice.fields.put("error", false)))
        assertFalse(FolderWire.invalidates(JSONObject().put("folderSync", true)))
        assertFalse(FolderWire.invalidates(JSONObject().put("unknown", 1)))
        assertTrue(FolderWire.invalidates(JSONObject().put("foldersOrder", JSONArray())))
        val input = page().put("error", JSONObject.NULL)
        assertEquals(1, FolderWire.decode(input).tabs.size)
        input.getJSONArray("folders").getJSONObject(0).put("error", 1)
        assertTrue(FolderWire.decode(input).tabs.isEmpty())
    }

    @Test fun notificationDuringSingleFlightDiscardsStaleResponse() = runBlocking {
        val first = CompletableDeferred<JSONObject>()
        var calls = 0
        val session = ChatFolders(11,2,{ _,_ -> if (++calls == 1) first.await() else page("Latest") },{ null },{ _,_ -> })
        val task = async { session.refresh() }
        yield()
        session.refresh()
        repeat(3) { session.refresh(notification = true) }
        assertEquals(1,calls)
        first.complete(page("Old"))
        task.await()
        assertEquals(2,calls)
        assertEquals("Latest",session.state.value.list.tabs.single().title)
        assertFalse(session.state.value.refreshing)
    }

    @Test fun logoutWhileLoadingAndFailedRefresh() = runBlocking {
        val response = CompletableDeferred<JSONObject>()
        val before = ChatFolders(11,2,{ _,_ -> response.await() },{ null },{ _,_ -> })
        val task = async { before.refresh() }
        yield()
        before.close()
        response.complete(page())
        task.await()
        assertEquals(FolderState(), before.state.value)
        var calls = 0
        val after = ChatFolders(12,3,{ _,_ -> if (++calls == 2) error("synthetic") else page() },{ null },{ _,_ -> })
        after.refresh()
        after.refresh(notification = true)
        assertTrue(after.state.value.failed)
        assertTrue(after.state.value.list.tabs.isEmpty())
        after.refresh()
        assertFalse(after.state.value.failed)
    }

    @Test fun archivePersistsOnlyIdsForOwnerAndRestoresMultiple() = runBlocking {
        val disk = mutableMapOf<String,String>()
        fun client(owner: Long, epoch: Int) = ChatFolders(owner,epoch,{ _,_ -> error("No network") },
            { disk[it] }, { key, value -> disk[key] = value })
        val a = client(11,2)
        assertFalse(a.archive(setOf(-7), true))
        a.loadArchive()
        assertTrue(a.archive(setOf(-7,9), true))
        assertEquals("[-7,9]", disk.values.single())
        a.close()
        assertFalse(a.archive(setOf(-7),false))
        val b = client(12,3)
        b.loadArchive()
        assertEquals(emptySet<Long>(), b.state.value.archived)
        val back = client(11,4)
        back.loadArchive()
        assertEquals(setOf(-7L,9L), back.state.value.archived)
        assertTrue(back.archive(setOf(-7,9), false))
        assertEquals(emptySet<Long>(), back.state.value.archived)
    }

    @Test fun archiveFailuresAndStaleWriteDoNotPublish() = runBlocking {
        val pending = CompletableDeferred<Unit>()
        var raw = "[true]"
        var writes = 0
        val session = ChatFolders(11,2,{ _,_ -> error("No network") },{ raw },{ _,_ ->
            if (++writes == 1) error("synthetic")
            pending.await()
        })
        session.loadArchive()
        assertTrue(session.state.value.archiveError)
        assertFalse(session.archive(setOf(3), true))
        raw = "[5]"
        session.loadArchive()
        assertFalse(session.archive(setOf(3), true))
        assertEquals(setOf(5L),session.state.value.archived)
        val task = async { session.archive(setOf(3), true) }
        yield()
        assertFalse(session.archive(setOf(9),true))
        session.close()
        pending.complete(Unit)
        assertFalse(task.await())
        assertEquals(FolderState(),session.state.value)
    }

    @Test fun screenUsesOnlyCurrentRoomsAndRespectsSearchAndArchive() {
        val rows = listOf(room(4,"CHANNEL").copy(title="News", time=42),
            room(-7,"CHAT").copy(title="Book", time=99),
            room(6,"DIALOG").copy(peer=77, preview="Example", time=20))
        val list = FolderWire.decode(JSONObject("""{"folders":[
            {"id":"channels","title":"Channels","filters":["CHANNEL"],"hideEmpty":true},
            {"id":"manual","title":"Manual","include":[-7,12345]}]}"""))
        val state = FolderState(list = list, archived = setOf(4,-7))
        assertEquals(listOf("manual"), state.visibleTabs(rows).map { it.id })
        assertEquals(listOf(6L), state.visibleRooms(rows,null,false,"",null).map { it.id })
        assertEquals(listOf(-7L,4L), state.visibleRooms(rows,null,true,"",null).map { it.id })
        assertEquals(listOf(-7L), state.visibleRooms(rows,list.tabs.last(),false,"BOO",null).map { it.id })
        assertEquals(listOf(6L), state.visibleRooms(rows,null,false,"77",77).map { it.id })
        assertTrue(state.visibleRooms(rows,null,false,"News",null).isEmpty())
        assertTrue(state.visibleRooms(rows,null,true,"example",null).isEmpty())
    }

    @Test fun timeoutIsVisibleAndRetryable() = runBlocking {
        var calls = 0
        val session = ChatFolders(11, 2, { _,_ ->
            if (++calls == 1) withTimeout(0) { page() } else page()
        }, { null }, { _,_ -> })
        session.refresh()
        assertTrue(session.state.value.failed)
        assertFalse(session.state.value.refreshing)
        session.refresh()
        assertFalse(session.state.value.failed)
        assertEquals(1, session.state.value.list.tabs.size)
    }

    @Test fun staleArchiveReadCannotRepopulateClosedSession() = runBlocking {
        val read = CompletableDeferred<String>()
        val session = ChatFolders(11,2,{ _,_ -> error("No network") },{ read.await() },{ _,_ -> fail() })
        val task = async { session.loadArchive() }
        yield()
        session.close()
        read.complete("[3]")
        task.await()
        assertEquals(FolderState(), session.state.value)
        for (input in listOf("[1,1]", "[0]", "[1.5]", "[]trailing", "[false]")) {
            val bad = ChatFolders(11,3,{ _,_ -> error("No network") },{ input },{ _,_ -> fail() })
            bad.loadArchive()
            assertTrue(bad.state.value.archiveError)
            assertNull(bad.state.value.archived)
        }
    }

    @Test fun cancellationReleasesFlight() = runBlocking {
        val pending = CompletableDeferred<JSONObject>()
        val session = ChatFolders(11, 2, { _,_ -> pending.await() }, { null }, { _,_ -> })
        val task = async { session.refresh() }
        yield()
        task.cancelAndJoin()
        assertFalse(session.state.value.refreshing)
        pending.complete(page())
        session.refresh()
        assertEquals(1, session.state.value.list.tabs.size)
    }
    @Test fun unknownTopLevelRulesAndImportedWidgetFoldersAreNotEvaluated() {
        for ((key,value) in listOf("futureMembershipRule" to JSONObject().put("exclude",JSONArray().put(-7)),
            "unknownMetadata" to true,"sourceId" to 11,"widgets" to JSONArray().put(JSONObject()),
            "widgets" to false,"favorites" to JSONArray().put(true),"emoji" to true,"updateTime" to "12")) {
            val input=page()
            input.getJSONArray("folders").getJSONObject(0).put(key,value)
            val decoded=FolderWire.decode(input)
            assertTrue(key,decoded.partial)
            assertTrue(key,decoded.tabs.isEmpty())
        }
        val mixed=page()
        mixed.getJSONArray("folders").put(JSONObject().put("id","unknown").put("title","Hidden").put("unfamiliar",true))
        assertEquals(listOf("one"),FolderWire.decode(mixed).tabs.map{it.id})
        assertTrue(FolderWire.decode(mixed).partial)
        val known=page().apply {getJSONArray("folders").getJSONObject(0).put("sourceId",JSONObject.NULL)
            .put("widgets",JSONObject.NULL).put("filterSubjects",JSONObject.NULL)}
        assertFalse(FolderWire.decode(known).partial)
        // Verified legacy explicit membership may include a locally archived
        // row in a server folder. The archive is not an access/security lock.
        assertTrue(FolderWire.decode(known).tabs.single().contains(room(-7,"DIALOG"),setOf(-7)))
    }

    @Test fun unreadableArchiveHidesNormalFilteredSearchAndArchiveRowsUntilSuccessfulRead()=runBlocking {
        var raw="[true]"
        val session=ChatFolders(11,2,{_,_->page()},{raw},{_,_->error("Unexpected write")})
        val rows=listOf(room(-7,"DIALOG").copy(title="synthetic first"),room(9,"DIALOG").copy(title="synthetic second"))
        session.refresh()
        val manual=session.state.value.list.tabs.single()
        fun assertHidden() {
            val state=session.state.value
            assertTrue(state.visibleTabs(rows).isEmpty())
            assertTrue(state.visibleRooms(rows,null,false,"",null).isEmpty())
            assertTrue(state.visibleRooms(rows,null,false,"synthetic",null).isEmpty())
            assertTrue(state.visibleRooms(rows,manual,false,"",null).isEmpty())
            assertTrue(state.visibleRooms(rows,null,true,"",null).isEmpty())
        }
        assertHidden()
        session.loadArchive()
        assertTrue(session.state.value.archiveError)
        assertFalse(session.archive(setOf(9),true))
        assertHidden()
        raw="[-7]";session.loadArchive()
        val restored=session.state.value
        assertFalse(restored.archiveError)
        assertEquals(listOf(9L),restored.visibleRooms(rows,null,false,"",null).map { it.id })
        assertEquals(listOf(-7L),restored.visibleRooms(rows,null,true,"",null).map { it.id })
        assertEquals(listOf(-7L),restored.visibleRooms(rows,manual,false,"",null).map { it.id })
    }

}
