package io.github.stillemptynow.promax

// One instance per host, confined to its UI thread. A fresh object identity
// is the navigation nonce even when the same chat is opened twice.
internal class ChatRoute(val scope: ReceiptScope) {
    val chat = ChatLockPolicy.Chat(scope.owner, scope.chat)
    init { require(scope.generation >= 0) }
}

internal enum class PromptResult {
    BIOMETRIC, CANCELLED, UNSUPPORTED, NOT_ENROLLED, NO_HARDWARE, LOCKOUT,
    SECURITY_UPDATE, UNAVAILABLE, DENIED
}

internal fun interface ChatPrompt {
    // Main-thread terminal outcome only. No user-visible grant in the callback.
    fun start(finish: (PromptResult) -> Unit): () -> Unit
}

internal class ChatUnlockGate(
    private val currentRoute: () -> ChatRoute?,
    private val scene: () -> ChatLockPolicy.Scene,
    private val prompt: ChatPrompt
) {
    private val thread = Thread.currentThread()
    private val policy = ChatLockPolicy()
    private var route: ChatRoute? = null
    private var pending: ChatLockPolicy.AuthTicket? = null
    private var stop: (() -> Unit)? = null
    var failure: PromptResult? = null
        private set

    private fun checkThread() = check(Thread.currentThread() === thread)

    // Use for pause/stop, navigation, logout and every connection replacement.
    // Clear identity before cancellation, which can itself invoke a callback.
    fun revoke() {
        checkThread()
        val cancel = stop
        stop = null
        pending = null
        route = null
        failure = null
        policy.changeScene(ChatLockPolicy.Scene.BACKGROUND)
        policy.selectAccount(null)
        try { cancel?.invoke() } catch (_: RuntimeException) { /* already revoked */ }
    }

    private fun current(expected: ChatRoute): Boolean {
        checkThread()
        if (route !== expected) return false
        val state = scene()
        if (state == ChatLockPolicy.Scene.BACKGROUND || currentRoute() !== expected) {
            revoke()
            return false
        }
        policy.changeScene(state)
        return true
    }

    fun select(expected: ChatRoute): ChatLockPolicy.LoadTicket? {
        checkThread()
        if (currentRoute() !== expected || scene() != ChatLockPolicy.Scene.ACTIVE) return null
        revoke()
        route = expected
        return if (current(expected)) policy.selectAccount(expected.scope.owner) else null
    }

    // Only authenticated, account-bound config may supply a set. Missing
    // evidence, unreadable data and storage failure must supply null.
    fun loaded(expected: ChatRoute, ticket: ChatLockPolicy.LoadTicket, ids: Set<Long>?): Boolean {
        if (!current(expected)) return false
        if (ids != null) return policy.loadSucceeded(ticket, ids)
        policy.loadFailed(ticket)
        return false
    }

    // The return value describes prompt admission ONLY. No caller may
    // reveal a row without a fresh mayDisplay(expected) at point of use.
    fun startPrompt(expected: ChatRoute, purpose: ChatLockPolicy.Purpose = ChatLockPolicy.Purpose.UNLOCK): Boolean {
        if (!current(expected) || pending != null) return false
        val ticket = policy.beginAuthentication(expected.chat, purpose) ?: return false
        pending = ticket
        failure = null
        try {
            val cancel = prompt.start { result -> finish(expected, ticket, result) }
            if (pending === ticket) stop = cancel
        } catch (_: RuntimeException) {
            finish(expected, ticket, PromptResult.UNAVAILABLE)
        }
        return failure == null && route === expected
    }

    private fun finish(expected: ChatRoute, ticket: ChatLockPolicy.AuthTicket, result: PromptResult) {
        checkThread()
        if (pending !== ticket || !current(expected)) return
        pending = null
        stop = null
        val success = result == PromptResult.BIOMETRIC
        if (!policy.recordAuthentication(ticket, success)) {
            failure = if (success) PromptResult.DENIED else result
        }
    }

    // A system dialog can briefly take focus. Only consume its approval
    // after focus and privacy visibility return to this exact route.
    fun mayDisplay(expected: ChatRoute): Boolean {
        if (!current(expected) || policy.requiresSnapshotCover) return false
        policy.approvedRequest?.let { policy.consumeConversationApproval(it) }
        return policy.mayDisplayConversation(expected.chat)
    }

    // A settings approval is single-use and can never open a conversation.
    // Discard the policy state until a durable, verified reload.
    fun takeSettings(expected: ChatRoute): Set<Long>? {
        if (!current(expected)) return null
        val ticket = policy.approvedRequest ?: return null
        val ids = policy.proposedLockSettings(ticket) ?: return null
        revoke()
        return ids
    }

    fun close(expected: ChatRoute) {
        checkThread()
        if (route === expected) revoke()
    }
}
