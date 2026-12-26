package io.github.stillemptynow.promax

import org.junit.Test
import org.junit.Assert.*

class InteractionPreferencesTest {
    @Test fun tabsHideOnlyOptionalAndRetainSelectionById() {
        val layout = TabBarLayout()
        layout.setVisible(PrimaryTab.chats,false)
        layout.setVisible(PrimaryTab.settings,false)
        layout.setVisible(PrimaryTab.contacts,false)
        assertEquals(listOf(PrimaryTab.chats,PrimaryTab.calls,PrimaryTab.settings),layout.order)
        assertEquals(PrimaryTab.chats,layout.resolvedSelection(PrimaryTab.contacts))
        layout.move(PrimaryTab.settings,0)
        assertEquals(listOf(PrimaryTab.settings,PrimaryTab.chats,PrimaryTab.calls),layout.order)
        assertEquals(PrimaryTab.calls,layout.resolvedSelection(PrimaryTab.calls))
        assertEquals(layout.order,TabBarLayout(layout.encoded).order)
        layout.setVisible(PrimaryTab.contacts,true)
        layout.setVisible(PrimaryTab.contacts,true)
        assertEquals(1,layout.order.count { it == PrimaryTab.contacts })
    }

    @Test fun tabsRecoveryAndMalformedPersistence() {
        assertEquals(listOf(PrimaryTab.chats,PrimaryTab.calls,PrimaryTab.settings),TabBarLayout("v1:calls").order)
        assertEquals(listOf(PrimaryTab.chats,PrimaryTab.settings),TabBarLayout("v1:chats,settings").order)
        listOf("v2:chats,settings","v1:chats,chats","v1:chats,unknown","v1:","v1:chats,","v1:"+"x".repeat(129)).forEach {
            assertEquals(PrimaryTab.entries.toList(),TabBarLayout(it).order)
        }
    }

    @Test fun tapPreferencesOptInAndReassignable() {
        assertEquals(MessageTapAction.off,MessageTapPreferences().doubleTap)
        assertEquals(MessageTapAction.off,MessageTapPreferences().tripleTap)
        val chosen = MessageTapPreferences(MessageTapAction.edit,MessageTapAction.deleteForEveryone)
        assertEquals(chosen,MessageTapPreferences.restore(chosen.encoded))
        assertEquals(MessageTapAction.edit,chosen.action(MessageTapCount.double))
        assertEquals(MessageTapAction.deleteForEveryone,chosen.action(MessageTapCount.triple))
        assertEquals(MessageTapAction.copy,MessageTapPreferences.restore("v1:copy,edit").doubleTap)
        assertEquals(MessageTapPreferences(),MessageTapPreferences.restore("v2:edit,deleteForEveryone"))
    }

    private val target = MessageTapTarget(42,-7,"123",9)

    @Test fun tripleNeverFiresDoubleFirst() {
        val sequence = MessageTapSequence()
        val first = requireNotNull(sequence.register(target,0))
        val second = requireNotNull(sequence.register(target,100))
        assertNull(sequence.finish(second,249))
        val third = requireNotNull(sequence.register(target,250))
        assertNull(sequence.finish(first,300))
        assertNull(sequence.finish(second,400))
        assertEquals(MessageTapCount.triple,sequence.finish(third,550))
        assertNull(sequence.finish(third,551))
    }

    @Test fun doubleWaitsAndFourTapsDoNothing() {
        val sequence = MessageTapSequence()
        sequence.register(target,0)
        val second = requireNotNull(sequence.register(target,100))
        assertNull(sequence.finish(second,399))
        assertEquals(MessageTapCount.double,sequence.finish(second,400))
        listOf(500L,550L,600L).forEach { sequence.register(target,it) }
        val fourth = requireNotNull(sequence.register(target,650))
        assertNull(sequence.finish(fourth,950))
    }

    @Test fun targetsCancellationDuplicateEventsAndStaleCallbacks() {
        val sequence = MessageTapSequence()
        val other = target.copy(message="124")
        sequence.register(target,0)
        val second = requireNotNull(sequence.register(target,100))
        assertEquals(second,sequence.register(target,100))
        val otherTap = requireNotNull(sequence.register(other,150))
        assertNull(sequence.finish(second,400))
        assertNull(sequence.finish(otherTap,450))
        sequence.register(target,500)
        val cancelled = requireNotNull(sequence.register(target,550))
        sequence.cancel()
        assertNull(sequence.finish(cancelled,850))
        sequence.register(target,1000)
        val stale = requireNotNull(sequence.register(target,1050))
        assertNull(sequence.finish(stale,1800))
        assertNull(sequence.register(target.copy(message="temp_1"),2000))
    }

    private fun context(current: MessageTapTarget = target,sender: Long = 42,ready:Boolean=true,
                        regular:Boolean=true,editable:Boolean=true,deleteSupported:Boolean=true,
                        local:Boolean=false,busy:Boolean=false) =
        MessageTapContext(current,sender,ready,regular,editable,deleteSupported,local,busy)

    @Test fun ownEditAndDeleteConfirmationOnly() {
        assertEquals(MessageTapIntent.presentEditor,MessageTapPolicy.intent(MessageTapAction.edit,target,context()))
        assertEquals(MessageTapIntent.presentDeleteConfirmation,MessageTapPolicy.intent(MessageTapAction.deleteForEveryone,target,context()))
        assertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,context(),false))
        assertTrue(MessageTapPolicy.canCommitConfirmedDelete(target,context(),true))
        assertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,context(deleteSupported=false),true))
        assertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,context(sender=43),true))
        assertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,context(target.copy(generation=10)),true))
        listOf(context(sender=43),context(ready=false),context(regular=false),context(local=true),context(busy=true)).forEach {
            assertEquals(MessageTapIntent.none,MessageTapPolicy.intent(MessageTapAction.edit,target,it))
            assertEquals(MessageTapIntent.none,MessageTapPolicy.intent(MessageTapAction.deleteForEveryone,target,it))
        }
        assertEquals(MessageTapIntent.none,MessageTapPolicy.intent(MessageTapAction.edit,target,context(editable=false)))
        assertEquals(MessageTapIntent.none,MessageTapPolicy.intent(MessageTapAction.off,target,context()))
    }
}
