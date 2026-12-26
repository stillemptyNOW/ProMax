package io.github.stillemptynow.promax

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ContactProfileRouteTest {
    private val owner=20L
    private val peer=21L
    private val chat=30L
    private val generation=7

    private fun dialog(owner:Long=this.owner, peer:Long=this.peer, generation:Int=this.generation,
        chat:Long=this.chat):Room {
        val scope=ReceiptScope(owner,generation,chat)
        val wire=JSONObject().put("id",chat).put("type","DIALOG")
            .put("participants",JSONObject().put(owner.toString(),100L).put(peer.toString(),101L))
        return Room(chat,"Peer","",101L,false,peer,receipt=checkNotNull(PeerReceipt.snapshot(scope,wire,null)),folderType="DIALOG")
    }

    private val route=ContactProfileRoute(owner,generation,peer,chat,false)

    @Test fun exactVerifiedDialogRetainsChatEvenWithoutMetadata() {
        // No known name, contact metadata or registration time is needed to
        // access the single verified conversation captured by the user.
        assertTrue(route.accepts(owner,generation,true,false,dialog(),null))
        assertEquals(chat,route.chat)
        assertFalse(route.accepts(owner,generation,false,false,dialog(),null))
        assertFalse(route.accepts(owner,generation,true,false,null,null))
    }

    @Test fun sameOwnerReconnectAndSwitchInvalidateCapturedRoute() {
        assertFalse(route.accepts(owner,generation+1,true,false,dialog(generation=generation+1),null))
        assertFalse(route.accepts(owner+10,generation,true,false,dialog(owner=owner+10),null))
        assertFalse(route.accepts(owner,generation,true,true,dialog(),null))
        assertFalse(route.accepts(owner,generation,true,false,dialog(generation=generation-1),null))
    }

    @Test fun sameChatRetargetOrPartialPeerCannotOpenWrongConversation() {
        val original=dialog()
        assertFalse(route.accepts(owner,generation,true,false,dialog(peer=peer+1),null))
        assertFalse(route.accepts(owner,generation,true,false,dialog(chat=chat+1),null))
        assertFalse(route.accepts(owner,generation,true,false,original.copy(folderType="GROUP"),null))
        assertFalse(route.accepts(owner,generation,true,false,original.copy(receipt=null),null))
        assertFalse(route.accepts(owner,generation,true,false,original.copy(peer=peer+1),null))
    }

    @Test fun conversationOriginAlsoRequiresCurrentRoomAtExecution() {
        val fromChat=route.copy(fromConversation=true)
        assertTrue(fromChat.accepts(owner,generation,true,false,dialog(),chat))
        assertFalse(fromChat.accepts(owner,generation,true,false,dialog(),null))
        assertFalse(fromChat.accepts(owner,generation,true,false,dialog(),chat+1))
        assertFalse(fromChat.copy(chat=null).accepts(owner,generation,true,false,null,null))
    }

    @Test fun lookupWithoutDialogCannotRetargetAndIsolatedFixtureRemainsSeparate() {
        val lookup=route.copy(chat=null)
        assertTrue(lookup.accepts(owner,generation,true,false,null,null))
        assertNull(lookup.chat)
        assertFalse(lookup.accepts(owner,generation,true,false,dialog(),null))
        val fixture=route.copy(isolated=true)
        assertTrue(fixture.accepts(owner,generation,true,true,dialog(),null))
        assertFalse(fixture.accepts(owner,generation,true,false,dialog(),null))
    }
}
