package io.github.stillemptynow.promax

import java.util.UUID

/**
 * Local UI-access policy, not a cryptographic engine or a biometric provider.
 * Run on one serialized UI actor. The adapter must load protected account-scoped
 * settings and report only authentic platform BiometricPrompt/device-credential
 * callbacks. Do not treat an app/network response as system authentication.
 */
internal class ChatLockPolicy {
    data class Chat(val accountId: Long, val chatId: Long) {
        init { require(accountId > 0 && chatId != 0L) }
    }

    enum class Scene { ACTIVE, INACTIVE, BACKGROUND }
    enum class Purpose { UNLOCK, ENABLE, DISABLE }

    data class LoadTicket internal constructor(val accountId: Long, internal val nonce: UUID)
    data class AuthTicket internal constructor(
        val chat: Chat, val purpose: Purpose, internal val nonce: UUID, internal val epoch: UUID
    )

    var scene = Scene.INACTIVE
        private set
    var accountId: Long? = null
        private set
    var notificationPreviewsHidden = true
        private set
    private var lockedIds: Set<Long>? = null
    private var loading: LoadTicket? = null
    private var epoch = UUID.randomUUID()
    private var pending: AuthTicket? = null
    private var approved: AuthTicket? = null
    private var grant: Chat? = null

    /** Obscure the entire app while it is inactive/backgrounded. */
    val requiresSnapshotCover: Boolean get() = scene != Scene.ACTIVE
    val settingsReady: Boolean get() = accountId != null && lockedIds != null
    val approvedRequest: AuthTicket? get() = if (scene == Scene.ACTIVE) approved else null

    /** Use on verified account change or an intentional settings reload. */
    fun selectAccount(account: Long?): LoadTicket? {
        revokeTransientAccess()
        // Never inherit a previous account's decision to reveal previews.
        notificationPreviewsHidden = true
        accountId = account?.takeIf { it > 0L }
        lockedIds = null
        loading = null
        val verified = accountId ?: return null
        return LoadTicket(verified, UUID.randomUUID()).also { loading = it }
    }

    /** Empty means confirmed missing/empty settings, never unreadable settings. */
    fun loadSucceeded(ticket: LoadTicket, locked: Set<Long>): Boolean {
        if (ticket != loading || ticket.accountId != accountId) return false
        loading = null
        if (0L in locked) {
            lockedIds = null
            revokeTransientAccess()
            return false
        }
        lockedIds = locked.toSet()
        return true
    }

    fun loadFailed(ticket: LoadTicket) {
        if (ticket != loading || ticket.accountId != accountId) return
        loading = null
        lockedIds = null
        revokeTransientAccess()
    }

    /**
     * INACTIVE covers previews during a legitimate system prompt. BACKGROUND
     * always revokes grants and pending callbacks. Lifecycle integration must
     * not exempt arbitrary activities from revocation just because a prompt was
     * launched. Platform credential fallback must be tested separately.
     */
    fun changeScene(value: Scene) {
        scene = value
        if (value == Scene.BACKGROUND) revokeTransientAccess()
    }

    fun isProtected(chat: Chat): Boolean {
        val ids = lockedIds ?: return true
        return chat.accountId != accountId || chat.chatId in ids
    }

    fun mayDisplayConversation(chat: Chat): Boolean {
        val ids = lockedIds ?: return false
        return scene == Scene.ACTIVE && chat.accountId == accountId &&
            (chat.chatId !in ids || grant == chat)
    }

    /** Check before reading message preview text or using it for search. */
    fun mayDisplayOrSearchPreview(chat: Chat): Boolean =
        scene == Scene.ACTIVE && !isProtected(chat)

    /** Locked and unknown chats never expose notification content. */
    fun changeNotificationPreviewsHidden(value: Boolean) {
        // The adapter must bind an opt-in to the current verified account.
        if (!value && !settingsReady) return
        notificationPreviewsHidden = value
    }
    fun mayIncludeNotificationBody(chat: Chat): Boolean =
        !notificationPreviewsHidden && !isProtected(chat)

    fun beginAuthentication(chat: Chat, purpose: Purpose): AuthTicket? {
        val ids = lockedIds ?: return null
        if (scene != Scene.ACTIVE || chat.accountId != accountId || pending != null || approved != null) return null
        when (purpose) {
            Purpose.ENABLE -> if (chat.chatId in ids) return null
            Purpose.UNLOCK, Purpose.DISABLE -> if (chat.chatId !in ids) return null
        }
        grant = null
        return AuthTicket(chat, purpose, UUID.randomUUID(), epoch).also { pending = it }
    }

    /** Authentic OS completion only, scoped to this exact current request. */
    fun recordAuthentication(ticket: AuthTicket, succeeded: Boolean): Boolean {
        if (pending != ticket || ticket.epoch != epoch || ticket.chat.accountId != accountId) return false
        pending = null
        if (!succeeded || scene == Scene.BACKGROUND || !settingsReady) return false
        approved = ticket
        return true
    }

    fun consumeConversationApproval(ticket: AuthTicket): Boolean {
        if (!canConsume(ticket) || ticket.purpose != Purpose.UNLOCK ||
            lockedIds?.contains(ticket.chat.chatId) != true) return false
        approved = null
        grant = ticket.chat
        return true
    }

    /**
     * Persist exactly this set for the selected account within a serialized
     * operation. Do not write after a stale account/scene/request. A storage
     * error must trigger a protected-storage reload, not an empty set.
     */
    fun proposedLockSettings(ticket: AuthTicket): Set<Long>? {
        if (!canConsume(ticket)) return null
        val ids = lockedIds?.toMutableSet() ?: return null
        when (ticket.purpose) {
            Purpose.UNLOCK -> return null
            Purpose.ENABLE -> if (!ids.add(ticket.chat.chatId)) return null
            Purpose.DISABLE -> if (!ids.remove(ticket.chat.chatId)) return null
        }
        return ids.toSet()
    }

    /** Call only after verified successful durable persistence. */
    fun commitLockSettings(ticket: AuthTicket, persisted: Set<Long>): Boolean {
        val expected = proposedLockSettings(ticket) ?: return false
        if (expected != persisted) {
            configurationWriteFailed(ticket)
            return false
        }
        lockedIds = persisted.toSet()
        approved = null
        grant = null
        return true
    }

    fun configurationWriteFailed(ticket: AuthTicket) {
        if (!canConsume(ticket) || ticket.purpose == Purpose.UNLOCK) return
        lockedIds = null
        revokeTransientAccess()
    }

    fun cancelAuthentication(ticket: AuthTicket) {
        if (pending == ticket) pending = null
        if (approved == ticket) approved = null
    }

    /** Call on any exit from the selected conversation or alternate navigation. */
    fun closeConversation(chat: Chat) {
        if (grant == chat) grant = null
        if (pending?.chat == chat) pending = null
        if (approved?.chat == chat) approved = null
    }

    private fun canConsume(ticket: AuthTicket): Boolean =
        scene == Scene.ACTIVE && approved == ticket && ticket.epoch == epoch &&
            ticket.chat.accountId == accountId && settingsReady

    private fun revokeTransientAccess() {
        epoch = UUID.randomUUID()
        pending = null
        approved = null
        grant = null
    }
}
