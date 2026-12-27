package io.github.stillemptynow.promax

import android.content.Context
import android.util.AtomicFile
import java.security.KeyStore
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

// Empty is authoritative only on first use (neither key nor ciphertext).
// A lost file with a surviving key is not a request to disable every lock.
internal class ChatPrivacyFile(
    private val owner: Long, private val read: () -> String,
    private val keyExists: () -> Boolean, private val write: (String) -> Unit
) {
    init { require(owner > 0) }
    private fun encode(ids: Set<Long>): String {
        require(ids.size <= 10000 && 0L !in ids)
        return "locks-v1|$owner|" + ids.sorted().joinToString(",")
    }

    fun load(): Set<Long> {
        val raw = read()
        if (raw == "{}") {
            check(!keyExists())
            return emptySet()
        }
        check(raw.length <= 220000)
        val part = raw.substringAfterLast('|')
        val ids = if (part.isEmpty()) emptySet() else part.split(',').map(String::toLong).toSet()
        check(encode(ids) == raw)
        return ids
    }

    fun replace(previous: Set<Long>, next: Set<Long>, stillCurrent: () -> Boolean) {
        check(stillCurrent() && load() == previous)
        val value = encode(next)
        check(stillCurrent())
        write(value)
        check(read() == value)
    }

    companion object {
        private val serial = Mutex()
        suspend fun <T> access(context: Context, owner: Long, work: (ChatPrivacyFile) -> T): T = serial.withLock {
            val alias = "ProMax.Lock.v1.Account.$owner"
            val file = AtomicFile(context.noBackupFilesDir.resolve("promax-locks-$owner.enc"))
            val vault = Vault(file) { create -> vaultKey(alias, create) }
            work(ChatPrivacyFile(owner, vault::read, {
                KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.containsAlias(alias)
            }, vault::save))
        }
    }
}

internal fun privateListRows(rooms: Collection<Room>, locked: Set<Long>?, searching: Boolean): List<Room> =
    rooms.mapNotNull { row ->
        if (locked != null && row.id !in locked) row
        else if (searching) null
        else row.copy(preview="", previewMessageId=null, time=0)
    }
