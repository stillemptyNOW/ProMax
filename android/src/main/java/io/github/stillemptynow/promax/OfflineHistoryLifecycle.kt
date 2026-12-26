package io.github.stillemptynow.promax

import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.attribute.BasicFileAttributes

/** Purge only this account's private cache and its AtomicFile recovery variants.
 * A marker blocks new reads/writes after process restart if cleanup was interrupted. */
internal class HistoryPurgeDisk(directory: Path, val account: Long) {
    init { require(account > 0) }
    val base: Path = directory.resolve("promax-history-v1-account-$account.enc")
    private val marker = base.resolveSibling("${base.fileName}.purging")

    private fun attributes(): BasicFileAttributes? = try {
        Files.readAttributes(marker, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
    } catch (_: NoSuchFileException) { null } // permission or IO errors must not be interpreted as absence

    fun blocked(): Boolean = attributes() != null
    fun block() {
        try { Files.createFile(marker) } catch (_: FileAlreadyExistsException) { /* retry */ }
        check(attributes()?.isRegularFile == true)
    }
    fun clearFiles(): Boolean {
        var complete = true
        for (suffix in arrayOf("", ".bak", ".new")) {
            try { Files.deleteIfExists(base.resolveSibling("${base.fileName}$suffix")) }
            catch (_: Exception) { complete = false } // still attempt the other private files
        }
        return complete
    }
    fun unblock() { Files.delete(marker) }
}

/** All Android callers share one coordinator. MAX activities/service share one app process.
 * Handles must be captured before dispatching async work. Clearing rotates the generation while
 * holding the same lock as disk I/O. A queued write issued before clear cannot recreate history. */
internal class OfflineHistoryLifecycle {
    internal class Ticket internal constructor(
        internal val policy: AccountScopePolicy, internal val scope: AccountScopePolicy.Scope,
        internal val generation: Any
    )
    private class State(var generation: Any = Any(), var denied: AccountScopePolicy.Scope? = null,
                        var retry: Boolean = false)
    private val states = mutableMapOf<Long, State>()
    enum class Purge { CLEARED, BARRIER_UNAVAILABLE, RETRY_KEY, RETRY_FILES, RETRY_KEY_AND_FILES, RETRY_UNBLOCK }

    @Synchronized fun capture(policy: AccountScopePolicy, scope: AccountScopePolicy.Scope): Ticket {
        check(policy.activeScope === scope)
        return Ticket(policy, scope, states.getOrPut(scope.accountId, ::State).generation)
    }

    private fun current(t: Ticket): State {
        check(t.policy.activeScope === t.scope)
        return checkNotNull(states[t.scope.accountId])
    }

    @Synchronized fun <T> access(t: Ticket, disk: HistoryPurgeDisk, write: Boolean, io: () -> T): T {
        val state = current(t)
        require(disk.account == t.scope.accountId)
        check(!state.retry && t.generation === state.generation && state.denied != t.scope)
        check(!write || t.scope.access == AccountScopePolicy.Access.ONLINE)
        check(!disk.blocked())
        val result = io()
        check(current(t) === state)
        return result
    }

    @Synchronized fun purge(t: Ticket, disk: HistoryPurgeDisk, eraseKey: () -> Unit): Purge {
        val state = current(t)
        require(disk.account == t.scope.accountId)
        val retry = state.retry && state.denied == t.scope
        check(retry || (t.generation === state.generation && state.denied != t.scope))
        state.generation = Any()
        state.denied = t.scope
        state.retry = true
        try { disk.block() } catch (_: Exception) { return Purge.BARRIER_UNAVAILABLE }
        // Never decrypt on clear, never create a missing key. Both independent cleanups run.
        val keyCleared = try { eraseKey(); true } catch (_: Exception) { false }
        val filesCleared = disk.clearFiles()
        if (!keyCleared && !filesCleared) return Purge.RETRY_KEY_AND_FILES
        if (!keyCleared) return Purge.RETRY_KEY
        if (!filesCleared) return Purge.RETRY_FILES
        try { disk.unblock() } catch (_: Exception) { return Purge.RETRY_UNBLOCK }
        state.retry = false
        return Purge.CLEARED
    }
}
