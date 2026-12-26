package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test

class ChatLockPolicyTest {
    private val first = ChatLockPolicy.Chat(1, -7)
    private val second = ChatLockPolicy.Chat(1, 12)
    private val other = ChatLockPolicy.Chat(2, -7)

    private fun loaded(ids: Set<Long> = setOf(-7L)) = ChatLockPolicy().apply {
        changeScene(ChatLockPolicy.Scene.ACTIVE)
        assertTrue(loadSucceeded(selectAccount(1)!!, ids))
    }

    @Test fun staleAccountReadAndStorageFailureHideAllContent() {
        val policy = ChatLockPolicy()
        policy.changeScene(ChatLockPolicy.Scene.ACTIVE)
        val stale = policy.selectAccount(1)!!
        val current = policy.selectAccount(2)!!
        assertFalse(policy.loadSucceeded(stale, emptySet()))
        assertFalse(policy.settingsReady)
        assertFalse(policy.mayDisplayConversation(other))
        assertFalse(policy.mayDisplayOrSearchPreview(other))
        assertFalse(policy.mayIncludeNotificationBody(other))
        policy.loadFailed(current)
        assertNull(policy.beginAuthentication(other, ChatLockPolicy.Purpose.UNLOCK))
        assertTrue(policy.loadSucceeded(policy.selectAccount(2)!!, emptySet()))
        assertTrue(policy.mayDisplayConversation(other))
        assertFalse(policy.mayDisplayConversation(first))
        assertFalse(policy.mayDisplayOrSearchPreview(first))
    }

    @Test fun notificationSearchAndListNeverExposeTemporarilyUnlockedChat() {
        val policy = loaded()
        assertFalse(policy.mayDisplayConversation(first))
        assertFalse(policy.mayDisplayOrSearchPreview(first))
        assertFalse(policy.mayIncludeNotificationBody(first))
        assertTrue(policy.mayDisplayOrSearchPreview(second))
        assertFalse(policy.mayIncludeNotificationBody(second))
        policy.changeNotificationPreviewsHidden(false)
        assertTrue(policy.mayIncludeNotificationBody(second))
        val ticket = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        assertTrue(policy.recordAuthentication(ticket, true))
        assertTrue(policy.consumeConversationApproval(ticket))
        assertTrue(policy.mayDisplayConversation(first))
        assertFalse(policy.mayDisplayOrSearchPreview(first))
        assertFalse(policy.mayIncludeNotificationBody(first))
        assertFalse(policy.consumeConversationApproval(ticket))
        policy.closeConversation(first)
        assertFalse(policy.mayDisplayConversation(first))
    }

    @Test fun notificationPreviewOptInNeverTransfersAcrossAccountSelection() {
        val policy = loaded(emptySet())
        policy.changeNotificationPreviewsHidden(false)
        assertTrue(policy.mayIncludeNotificationBody(first))

        val next = policy.selectAccount(2)!!
        assertTrue(policy.notificationPreviewsHidden)
        policy.changeNotificationPreviewsHidden(false)
        assertTrue(policy.notificationPreviewsHidden)
        assertFalse(policy.mayIncludeNotificationBody(other))
        assertTrue(policy.loadSucceeded(next, emptySet()))
        assertFalse(policy.mayIncludeNotificationBody(other))

        policy.changeNotificationPreviewsHidden(false)
        assertTrue(policy.mayIncludeNotificationBody(other))
        val reload = policy.selectAccount(2)!!
        assertTrue(policy.loadSucceeded(reload, emptySet()))
        assertFalse(policy.mayIncludeNotificationBody(other))
        policy.changeNotificationPreviewsHidden(false)
        policy.selectAccount(null)
        assertTrue(policy.notificationPreviewsHidden)
        assertFalse(policy.mayIncludeNotificationBody(other))
    }

    @Test fun inactiveCoversWholeAppAndDefersSystemPromptApproval() {
        val policy = loaded()
        val ticket = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        policy.changeScene(ChatLockPolicy.Scene.INACTIVE)
        assertTrue(policy.requiresSnapshotCover)
        assertFalse(policy.mayDisplayConversation(second))
        assertFalse(policy.mayDisplayOrSearchPreview(second))
        assertTrue(policy.recordAuthentication(ticket, true))
        assertNull(policy.approvedRequest)
        assertFalse(policy.consumeConversationApproval(ticket))
        policy.changeScene(ChatLockPolicy.Scene.ACTIVE)
        assertFalse(policy.requiresSnapshotCover)
        assertEquals(ticket, policy.approvedRequest)
        assertTrue(policy.consumeConversationApproval(ticket))
        policy.changeScene(ChatLockPolicy.Scene.INACTIVE)
        assertFalse(policy.mayDisplayConversation(first))
        policy.changeScene(ChatLockPolicy.Scene.ACTIVE)
        assertTrue(policy.mayDisplayConversation(first))
    }

    @Test fun actualBackgroundRevokesGrantAndPendingCallback() {
        val policy = loaded()
        val old = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        policy.changeScene(ChatLockPolicy.Scene.BACKGROUND)
        policy.changeScene(ChatLockPolicy.Scene.ACTIVE)
        assertFalse(policy.recordAuthentication(old, true))
        assertFalse(policy.consumeConversationApproval(old))
        val new = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        assertTrue(policy.recordAuthentication(new, true))
        assertTrue(policy.consumeConversationApproval(new))
        assertTrue(policy.mayDisplayConversation(first))
        policy.changeScene(ChatLockPolicy.Scene.BACKGROUND)
        policy.changeScene(ChatLockPolicy.Scene.ACTIVE)
        assertFalse(policy.mayDisplayConversation(first))
        assertFalse(policy.consumeConversationApproval(new))
    }

    @Test fun cancellationAccountSwitchAndConcurrentRequestRejectStaleCallback() {
        val policy = loaded(setOf(-7, 12))
        val original = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        assertNull(policy.beginAuthentication(second, ChatLockPolicy.Purpose.UNLOCK))
        policy.closeConversation(first)
        assertFalse(policy.recordAuthentication(original, true))
        val failed = policy.beginAuthentication(second, ChatLockPolicy.Purpose.UNLOCK)!!
        assertFalse(policy.recordAuthentication(failed, false))
        val stale = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        assertTrue(policy.loadSucceeded(policy.selectAccount(2)!!, setOf(-7)))
        assertFalse(policy.recordAuthentication(stale, true))
        assertFalse(policy.mayDisplayConversation(other))
        val valid = policy.beginAuthentication(other, ChatLockPolicy.Purpose.UNLOCK)!!
        assertTrue(policy.recordAuthentication(valid, true))
        assertTrue(policy.consumeConversationApproval(valid))
        assertTrue(policy.mayDisplayConversation(other))
        assertFalse(policy.mayDisplayConversation(first))
        policy.selectAccount(null)
        assertFalse(policy.mayDisplayConversation(other))
    }

    @Test fun lockChangesRequireFreshSystemApprovalAndDurableSettingsCommit() {
        val policy = loaded(emptySet())
        val enable = policy.beginAuthentication(first, ChatLockPolicy.Purpose.ENABLE)!!
        assertNull(policy.proposedLockSettings(enable))
        assertTrue(policy.recordAuthentication(enable, true))
        assertEquals(setOf(-7L), policy.proposedLockSettings(enable))
        assertTrue(policy.commitLockSettings(enable, setOf(-7)))
        assertFalse(policy.mayDisplayConversation(first))
        val unlock = policy.beginAuthentication(first, ChatLockPolicy.Purpose.UNLOCK)!!
        assertTrue(policy.recordAuthentication(unlock, true))
        assertTrue(policy.consumeConversationApproval(unlock))
        assertNull(policy.proposedLockSettings(unlock))
        assertFalse(policy.commitLockSettings(unlock, emptySet()))
        val disable = policy.beginAuthentication(first, ChatLockPolicy.Purpose.DISABLE)!!
        assertFalse(policy.mayDisplayConversation(first))
        assertTrue(policy.recordAuthentication(disable, true))
        assertEquals(emptySet<Long>(), policy.proposedLockSettings(disable))
        assertTrue(policy.commitLockSettings(disable, emptySet()))
        assertTrue(policy.mayDisplayConversation(first))
        assertTrue(policy.mayDisplayOrSearchPreview(first))
    }

    @Test fun failedOrBackgroundedSettingsChangeCannotSilentlyDisable() {
        val policy = loaded()
        val old = policy.beginAuthentication(first, ChatLockPolicy.Purpose.DISABLE)!!
        assertTrue(policy.recordAuthentication(old, true))
        policy.changeScene(ChatLockPolicy.Scene.BACKGROUND)
        policy.changeScene(ChatLockPolicy.Scene.ACTIVE)
        assertFalse(policy.commitLockSettings(old, emptySet()))
        assertFalse(policy.mayDisplayConversation(first))
        val ticket = policy.beginAuthentication(first, ChatLockPolicy.Purpose.DISABLE)!!
        assertTrue(policy.recordAuthentication(ticket, true))
        assertFalse(policy.commitLockSettings(ticket, setOf(12)))
        assertFalse(policy.settingsReady)
        assertFalse(policy.mayDisplayConversation(second))
        assertFalse(policy.mayIncludeNotificationBody(first))
    }
}
