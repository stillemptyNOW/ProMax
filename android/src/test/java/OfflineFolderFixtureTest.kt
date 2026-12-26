package io.github.stillemptynow.promax

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class OfflineFolderFixtureTest {
    private val wire="""{"folderSync":1,"foldersOrder":["dialog","group","channel"],"folders":[
        {"id":"dialog","title":"Личные","filters":[4]},
        {"id":"group","title":"Группы","filters":[3]},
        {"id":"channel","title":"Каналы","filters":[2]}
    ]}"""
    private val rooms=listOf(
        Room(1L,"Personal","",10L,false,folderType="DIALOG"),
        Room(2L,"Group","",9L,false,folderType="GROUP"),
        Room(3L,"Channel","",8L,false,folderType="CHANNEL"),
        Room(4L,"Archived newest","",100L,false,folderType="GROUP"),
        Room(5L,"Unknown type","",7L,false)
    )
    private val ids=rooms.map { it.id }.toSet()
    private val fixture=OfflineFolderFixture(wire,setOf(4L))

    private fun FolderState.visible(folder:String?=null,archive:Boolean=false)=
        visibleRooms(rooms,list.tabs.firstOrNull { it.id==folder },archive,"",null).map { it.id }

    @Test fun actualWireAndArchiveRoundtripUseProductionReducer() = runBlocking {
        val session=fixture.open(901L,0,ids)
        session.loadArchive()
        session.refresh()
        val state=session.state.value
        assertEquals(901L,session.owner)
        assertFalse(state.failed)
        assertFalse(state.list.partial)
        assertEquals(listOf("dialog","group","channel"),state.list.tabs.map { it.id })
        assertEquals(setOf(4L),state.archived)
        assertEquals(listOf(1L,2L,3L,5L),state.visible())
        assertEquals(listOf(2L),state.visible("group"))
        assertEquals(listOf(3L),state.visible("channel"))
        assertEquals(listOf(1L),state.visible("dialog"))
        assertEquals(listOf(4L),state.visible(archive=true))
        assertTrue(session.archive(setOf(4L),false))
        assertEquals(listOf(4L,2L),session.state.value.visible("group"))
        assertTrue(session.state.value.visible(archive=true).isEmpty())
        assertEquals(4L,session.state.value.visible().first())
        assertTrue(session.archive(setOf(4L),true))
        assertEquals(listOf(2L),session.state.value.visible("group"))
        assertEquals(listOf(4L),session.state.value.visible(archive=true))
        assertFalse(4L in session.state.value.visible())
    }

    @Test fun inMemoryArchiveIsIndependentAcrossFixtureConnections() = runBlocking {
        val first=fixture.open(901L,0,ids)
        first.loadArchive()
        assertTrue(first.archive(setOf(4L),false))
        val next=fixture.open(901L,1,ids)
        next.loadArchive()
        val other=fixture.open(902L,0,ids)
        other.loadArchive()
        assertTrue(first.state.value.archived!!.isEmpty())
        assertEquals(setOf(4L),next.state.value.archived)
        assertEquals(setOf(4L),other.state.value.archived)
        first.close()
        assertFalse(first.archive(setOf(4L),true))
        assertEquals(setOf(4L),next.state.value.archived)
        assertEquals(setOf(4L),other.state.value.archived)
    }

    @Test fun unknownSyntheticArchiveIDsCannotMutateKnownState() = runBlocking {
        val session=fixture.open(901L,0,ids)
        session.loadArchive()
        assertFalse(session.archive(setOf(999L),true))
        assertEquals(setOf(4L),session.state.value.archived)
        assertTrue(session.state.value.archiveError)
        assertFalse(session.archive(setOf(0L),true))
        assertTrue(session.archive(setOf(4L),false))
        assertTrue(session.state.value.archived!!.isEmpty())
        assertFalse(session.state.value.archiveError)
    }

    @Test fun unsupportedFolderWireCannotBroadenMembership() = runBlocking {
        val mixed=OfflineFolderFixture(
            """{"folders":[{"id":"unsafe","title":"Unknown","filters":["FUTURE"]},
                {"id":"channel","title":"Каналы","filters":[2]}]}""",setOf(4L))
        val session=mixed.open(901L,0,ids)
        session.loadArchive()
        session.refresh()
        assertTrue(session.state.value.list.partial)
        assertEquals(listOf("channel"),session.state.value.list.tabs.map { it.id })
        assertEquals(listOf(3L),session.state.value.visible("channel"))
        assertEquals(listOf(4L),session.state.value.visible(archive=true))
    }

    @Test fun rejectsUnknownInitialArchiveAndInvalidOwner() {
        assertThrows(IllegalArgumentException::class.java) {
            OfflineFolderFixture(wire,setOf(999L)).open(901L,0,ids)
        }
        assertThrows(IllegalArgumentException::class.java) { fixture.open(0L,0,ids) }
        assertThrows(IllegalArgumentException::class.java) { fixture.open(901L,-1,ids) }
    }
}
