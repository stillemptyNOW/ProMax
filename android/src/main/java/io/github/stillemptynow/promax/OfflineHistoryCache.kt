package io.github.stillemptynow.promax

import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.FileNotFoundException
import java.io.File
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CodingErrorAction
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Read-only display snapshot; no token, pending send, attachment URL, plugin or credential. */
internal data class CachedHistoryLine(val id: String, val time: Long, val sender: Long, val text: String, val quote: String)
internal data class CachedHistoryRoom(
    val id: Long, val title: String, val preview: String, val time: Long, val messages: List<CachedHistoryLine>
) {
    /** Authorized partial page only. Check generation and authoritative live deletes/edits first. */
    fun merging(page: List<CachedHistoryLine>, removed: Set<String> = emptySet()): CachedHistoryRoom {
        val merged = linkedMapOf<String, CachedHistoryLine>()
        messages.forEach { require(merged.put(it.id, it) == null) }
        val seen = hashSetOf<String>()
        page.forEach { require(seen.add(it.id)); merged[it.id] = it }
        removed.forEach { merged.remove(it) }
        val sorted = merged.values.sortedWith(compareBy<CachedHistoryLine> { it.time }.thenBy { it.id })
        val latest = sorted.lastOrNull()
        val advance = (latest != null && latest.time >= time) || removed.isNotEmpty()
        return copy(preview = if (advance) latest?.text.orEmpty() else preview,
            time = if (advance) latest?.time ?: 0L else time, messages = sorted)
    }
}
internal data class CachedHistorySnapshot(val account: Long, val savedAt: Long, val rooms: List<CachedHistoryRoom>)

/** Strict versioned binary layout; no arbitrary nested JSON or remote objects. */
internal object OfflineHistoryCodec {
    const val MAX_BYTES = 8 * 1024 * 1024
    const val MAX_ROOMS = 512
    const val MAX_LINES = 500
    const val MAX_TEXT = 64 * 1024
    private const val MAGIC = 0x504d4831L

    fun encode(snapshot: CachedHistorySnapshot, account: Long): ByteArray {
        require(account > 0 && snapshot.account == account && snapshot.savedAt > 0 && snapshot.rooms.size <= MAX_ROOMS)
        val out = Writer()
        out.int(MAGIC); out.int(account); out.int(snapshot.savedAt); out.int(snapshot.rooms.size.toLong())
        val rooms = hashSetOf<Long>()
        snapshot.rooms.forEach { room ->
            require(room.id != 0L && rooms.add(room.id) && room.time >= 0 && room.messages.size <= MAX_LINES)
            out.int(room.id); out.text(room.title, 4096); out.text(room.preview, MAX_TEXT)
            out.int(room.time); out.int(room.messages.size.toLong())
            val ids = hashSetOf<String>()
            room.messages.forEach { line ->
                require(line.id.isNotEmpty() && ids.add(line.id) && line.time > 0 && line.sender >= 0)
                out.text(line.id, 128); out.int(line.time); out.int(line.sender)
                out.text(line.text, MAX_TEXT); out.text(line.quote, MAX_TEXT)
            }
        }
        return out.bytes.toByteArray()
    }

    fun decode(data: ByteArray, account: Long): CachedHistorySnapshot {
        require(data.size <= MAX_BYTES && account > 0)
        val read = Reader(data)
        require(read.int() == MAGIC && read.int() == account)
        val savedAt = read.int(); require(savedAt > 0)
        val rooms = arrayListOf<CachedHistoryRoom>()
        val roomIds = hashSetOf<Long>()
        repeat(read.count(MAX_ROOMS)) {
            val id = read.int(); val title = read.text(4096); val preview = read.text(MAX_TEXT); val time = read.int()
            require(id != 0L && roomIds.add(id) && time >= 0)
            val lines = arrayListOf<CachedHistoryLine>()
            val ids = hashSetOf<String>()
            repeat(read.count(MAX_LINES)) {
                val key = read.text(128); val timestamp = read.int(); val sender = read.int()
                require(key.isNotEmpty() && ids.add(key) && timestamp > 0 && sender >= 0)
                lines.add(CachedHistoryLine(key, timestamp, sender, read.text(MAX_TEXT), read.text(MAX_TEXT)))
            }
            rooms.add(CachedHistoryRoom(id, title, preview, time, lines))
        }
        require(read.input.available() == 0)
        return CachedHistorySnapshot(account, savedAt, rooms)
    }

    private class Writer {
        val bytes = ByteArrayOutputStream()
        private val out = DataOutputStream(bytes)
        fun int(value: Long) {
            require(bytes.size() <= MAX_BYTES - 8)
            out.writeLong(value)
        }
        fun text(value: String, limit: Int) {
            require(value.length <= limit)
            val encoded = Charsets.UTF_8.newEncoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).encode(CharBuffer.wrap(value))
            val n = encoded.remaining()
            require(n <= limit)
            int(n.toLong())
            require(bytes.size() <= MAX_BYTES - n)
            val data = ByteArray(n); encoded.get(data); out.write(data)
        }
    }

    private class Reader(bytes: ByteArray) {
        val input = DataInputStream(ByteArrayInputStream(bytes))
        fun int(): Long = input.readLong()
        fun count(limit: Int): Int {
            val value = int(); require(value >= 0 && value <= limit.toLong())
            return value.toInt()
        }
        fun text(limit: Int): String {
            val n = count(limit)
            require(n <= input.available())
            val data = ByteArray(n); input.readFully(data)
            return Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(data)).toString()
        }
    }
}

internal object OfflineHistoryCipher {
    const val MAX_SEALED = OfflineHistoryCodec.MAX_BYTES + 28
    private fun aad(account: Long) = "ProMax/local/history/v1/account.$account".toByteArray(Charsets.UTF_8)
    fun seal(value: CachedHistorySnapshot, account: Long, key: SecretKey): ByteArray {
        val plain = OfflineHistoryCodec.encode(value, account)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        require(cipher.iv.size == 12)
        cipher.updateAAD(aad(account))
        return cipher.iv + cipher.doFinal(plain)
    }

    fun open(sealed: ByteArray, account: Long, key: SecretKey): CachedHistorySnapshot {
        require(account > 0 && sealed.size in 28..MAX_SEALED)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, sealed, 0, 12))
        cipher.updateAAD(aad(account))
        return OfflineHistoryCodec.decode(cipher.doFinal(sealed, 12, sealed.size - 12), account)
    }
}

/**
 * Call on a serial IO executor only from a currently admitted account scope.
 * Check epoch before displaying results. Never discover/authorize accounts from
 * a cache filename or restore screen state after OS lock without local auth.
 */
internal class OfflineHistoryStore private constructor(
    context: Context, private val ticket: OfflineHistoryLifecycle.Ticket
) {
    private val account = ticket.scope.accountId
    private val app = context.applicationContext
    private val disk = HistoryPurgeDisk(app.noBackupFilesDir.toPath(), account)
    private val file = AtomicFile(disk.base.toFile())
    private val alias = "ProMax.History.v1.Account.$account"
    private val keyguard = app.getSystemService(KeyguardManager::class.java)

    private fun key(create: Boolean): SecretKey {
        check(keyguard?.isDeviceLocked == false)
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (ks.containsAlias(alias)) return ks.getKey(alias, null) as? SecretKey ?: error("Invalid history key")
        check(create) { "History key unavailable" }
        val params = KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .setKeySize(256)
        // API 35 fixes earlier unlocked-device-required key behavior. The app
        // still needs scope/OS authentication checks on all supported versions.
        if (Build.VERSION.SDK_INT >= 35) params.setUnlockedDeviceRequired(true)
        return KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
            init(params.build())
        }.generateKey()
    }

    private fun readLocked(): CachedHistorySnapshot? {
        check(keyguard?.isDeviceLocked == false)
        val hasFile = file.baseFile.exists() ||
            File(file.baseFile.path + ".bak").exists() || File(file.baseFile.path + ".new").exists()
        val input = try { file.openRead() } catch (e: FileNotFoundException) {
            if (!hasFile) return null else throw e
        }
        val sealed = input.use { stream ->
            val bytes = ByteArrayOutputStream()
            val block = ByteArray(8192)
            while (true) {
                val n = stream.read(block)
                if (n < 0) break
                check(bytes.size() <= OfflineHistoryCipher.MAX_SEALED - n)
                bytes.write(block, 0, n)
            }
            bytes.toByteArray()
        }
        return OfflineHistoryCipher.open(sealed, account, key(create = false))
    }

    fun read(): CachedHistorySnapshot? = lifecycle.access(ticket, disk, write = false) {
        readLocked().also { check(keyguard?.isDeviceLocked == false) }
    }

    fun save(value: CachedHistorySnapshot) = lifecycle.access(ticket, disk, write = true) {
        require(value.account == account)
        val prior = readLocked()
        require(prior == null || value.savedAt > prior.savedAt) { "Stale cache snapshot" }
        val sealed = OfflineHistoryCipher.seal(value, account, key(create = prior == null))
        val out = file.startWrite()
        try {
            out.write(sealed)
            file.finishWrite(out)
        } catch (failure: Exception) {
            file.failWrite(out)
            throw failure
        }
    }

    /** User-confirmed clear only; old handles, including this handle, no longer admit writes.
     * Same scope can retry a partial clear. Open new writable handles only on a fresh verified epoch. */
    fun purgeAfterConfirmation(): OfflineHistoryLifecycle.Purge = lifecycle.purge(ticket, disk) {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (ks.containsAlias(alias)) ks.deleteEntry(alias)
        check(!ks.containsAlias(alias))
    }

    companion object {
        private val lifecycle = OfflineHistoryLifecycle()
        fun open(context: Context, policy: AccountScopePolicy, scope: AccountScopePolicy.Scope) =
            OfflineHistoryStore(context, lifecycle.capture(policy, scope))
    }
}
