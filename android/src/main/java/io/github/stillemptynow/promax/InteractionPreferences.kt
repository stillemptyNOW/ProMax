package io.github.stillemptynow.promax

// Stable IDs, never the displayed array index.
internal enum class PrimaryTab {
    chats, contacts, calls, settings;
    val essential get() = this == chats || this == settings
}

internal class TabBarLayout(restoring: String? = null) {
    var order: List<PrimaryTab> = decode(restoring)
        private set

    val encoded get() = "v1:" + order.joinToString(",") { it.name }

    fun setVisible(tab: PrimaryTab, visible: Boolean) {
        if (visible) {
            if (tab !in order) order = order + tab
        } else if (!tab.essential) order = order.filterNot { it == tab }
    }

    // Destination is the final index in the visible order.
    fun move(tab: PrimaryTab, index: Int) {
        val old = order.indexOf(tab)
        if (old < 0 || index !in order.indices || old == index) return
        order = order.toMutableList().apply { removeAt(old); add(index,tab) }.toList()
    }

    fun resolvedSelection(previous: PrimaryTab) = previous.takeIf { it in order } ?: PrimaryTab.chats

    companion object {
        private fun decode(encoded: String?): List<PrimaryTab> {
            val defaults = PrimaryTab.entries.toList()
            if (encoded == null || encoded.toByteArray().size > 128 || !encoded.startsWith("v1:")) return defaults
            val parts = encoded.drop(3).split(",")
            val parsed = parts.mapNotNull { name -> PrimaryTab.entries.firstOrNull { it.name == name } }
            if (parsed.isEmpty() || parsed.size != parts.size || parsed.toSet().size != parsed.size || parsed.size > defaults.size) return defaults
            val result = parsed.toMutableList()
            if (PrimaryTab.chats !in result) result.add(0,PrimaryTab.chats)
            if (PrimaryTab.settings !in result) result.add(PrimaryTab.settings)
            return result.toList()
        }
    }
}

internal enum class MessageTapCount { double, triple }
internal enum class MessageTapAction { off, edit, deleteForEveryone, reply, copy }

internal data class MessageTapPreferences(
    val doubleTap: MessageTapAction = MessageTapAction.off,
    val tripleTap: MessageTapAction = MessageTapAction.off
) {
    val encoded get() = "v1:" + doubleTap.name + "," + tripleTap.name
    fun action(count: MessageTapCount) = if (count == MessageTapCount.double) doubleTap else tripleTap

    companion object {
        fun restore(encoded: String?): MessageTapPreferences {
            if (encoded == null || encoded.toByteArray().size > 128 || !encoded.startsWith("v1:")) return MessageTapPreferences()
            val parts = encoded.drop(3).split(",")
            if (parts.size != 2) return MessageTapPreferences()
            val double = MessageTapAction.entries.firstOrNull { it.name == parts[0] } ?: return MessageTapPreferences()
            val triple = MessageTapAction.entries.firstOrNull { it.name == parts[1] } ?: return MessageTapPreferences()
            return MessageTapPreferences(double,triple)
        }
    }
}

// Bind shortcuts to a specific visible message and session generation.
internal data class MessageTapTarget(val account: Long,val chat: Long,val message: String,val generation: Long) {
    val isServerTarget get() = account > 0 && chat != 0L && generation >= 0 &&
        (message.toLongOrNull()?.let { it > 0 && it.toString() == message } ?: false)
}

internal data class MessageTapTicket(val target: MessageTapTarget,val deadline: Long,internal val serial: Long)

// No shortcut fires until a quiet interval after the LAST tap. Use monotonic
// times and cancel on scroll, long-press, navigation or logout.
internal class MessageTapSequence(gapMilliseconds: Long = 300) {
    val gapMilliseconds = gapMilliseconds.takeIf { it in 50L..800L } ?: 300L
    private var serial = 0L
    private data class Pending(val ticket: MessageTapTicket,val last: Long,val count: Int)
    private var pending: Pending? = null

    fun register(target: MessageTapTarget, atMillis: Long): MessageTapTicket? {
        if (!target.isServerTarget || atMillis < 0 || atMillis > Long.MAX_VALUE-gapMilliseconds) {
            cancel(); return null
        }
        var count = 1
        pending?.let { prior ->
            if (atMillis < prior.last) { cancel(); return null }
            if (prior.ticket.target == target && atMillis == prior.last) return prior.ticket
            if (prior.ticket.target == target && atMillis < prior.ticket.deadline) count = minOf(prior.count+1,4)
        }
        val ticket = MessageTapTicket(target,atMillis+gapMilliseconds,++serial)
        pending = Pending(ticket,atMillis,count)
        return ticket
    }

    fun finish(ticket: MessageTapTicket, atMillis: Long): MessageTapCount? {
        val active = pending ?: return null
        if (active.ticket != ticket || atMillis < ticket.deadline) return null
        pending = null
        if (atMillis-ticket.deadline > gapMilliseconds) return null // stale UI callback
        return when (active.count) { 2 -> MessageTapCount.double; 3 -> MessageTapCount.triple; else -> null }
    }

    fun cancel() { pending = null }
}

internal data class MessageTapContext(
    val target: MessageTapTarget,
    val sender: Long,
    val sessionReady: Boolean,
    val confirmedRegular: Boolean,
    val editable: Boolean,
    val deleteForEveryoneSupported: Boolean, // unknown MUST be false
    val localOverride: Boolean,
    val busy: Boolean
)

internal enum class MessageTapIntent { none, presentEditor, presentDeleteConfirmation, prepareReply, copyDisplayedText }

internal object MessageTapPolicy {
    fun intent(action: MessageTapAction,target: MessageTapTarget,current: MessageTapContext): MessageTapIntent {
        if (target != current.target || !target.isServerTarget || !current.sessionReady || !current.confirmedRegular ||
            current.busy || current.sender != target.account) return MessageTapIntent.none
        return when(action) {
            MessageTapAction.off -> MessageTapIntent.none
            MessageTapAction.edit -> if (current.editable && !current.localOverride) MessageTapIntent.presentEditor else MessageTapIntent.none
            MessageTapAction.deleteForEveryone -> if (current.deleteForEveryoneSupported && !current.localOverride)
                MessageTapIntent.presentDeleteConfirmation else MessageTapIntent.none
            MessageTapAction.reply -> MessageTapIntent.prepareReply
            MessageTapAction.copy -> MessageTapIntent.copyDisplayedText
        }
    }

    // Only call after explicit confirmation + fresh target/permission checks.
    // The transport must verify ACK before changing local history.
    fun canCommitConfirmedDelete(target: MessageTapTarget,current: MessageTapContext,userConfirmed: Boolean) =
        userConfirmed && intent(MessageTapAction.deleteForEveryone,target,current) == MessageTapIntent.presentDeleteConfirmation
}
