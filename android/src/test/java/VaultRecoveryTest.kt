package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import javax.crypto.AEADBadTagException
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class VaultRecoveryTest {
    @get:Rule val dir = TemporaryFolder()
    private val base get() = File(dir.root, "synthetic.enc")
    private val backup get() = File(dir.root, "synthetic.enc.bak")
    private val key = generate()
    private fun generate() = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    private fun sealed(text: String) = Envelope.seal(key, text.toByteArray())

    // Reproduce AtomicFile's legacy precedence. Never touch application storage.
    private fun readAtomic(): ByteArray {
        if (backup.exists()) check(backup.renameTo(base))
        return base.readBytes()
    }

    private fun vault(keyFor: (Boolean) -> SecretKey = { key },
                      read: () -> ByteArray = ::readAtomic,
                      write: (ByteArray) -> Unit = { base.writeBytes(it) }) =
        Vault(base, keyFor, read, write)

    @Test fun emptyOnlyForNewStoreAndNegativeControlForBaseOnlyCheck() {
        assertEquals("{}", vault(keyFor = { error("unexpected key access") }).read())
        backup.writeBytes(sealed("previous"))
        val old = if (!base.exists()) "{}" else String(Envelope.open(key, readAtomic()))
        assertEquals("{}", old)
        assertEquals("previous", vault(keyFor = { create -> assertFalse(create); key }).read())
        assertFalse(backup.exists())
        assertEquals("previous", vault().read())
    }

    @Test fun backupWinsOverPartialBase() {
        base.writeText("partial")
        backup.writeBytes(sealed("committed"))
        assertEquals("committed", vault().read())
        assertEquals("committed", vault().read())
    }

    @Test fun corruptBackupCannotReplaceBaseDuringReadOrSave() {
        val good = sealed("keep")
        val bad = sealed("damaged").also { it[0] = (it[0].toInt() xor 1).toByte() }
        backup.writeBytes(bad)
        assertThrows(AEADBadTagException::class.java) { vault().read() }
        assertFalse(base.exists())
        base.writeBytes(good)
        assertThrows(AEADBadTagException::class.java) { vault().read() }
        assertThrows(AEADBadTagException::class.java) { vault().save("replacement") }
        assertArrayEquals(good, base.readBytes())
        assertArrayEquals(bad, backup.readBytes())
    }

    @Test fun missingKeyAndWrongKeyDoNotConsumeBackup() {
        val original = sealed("previous")
        backup.writeBytes(original)
        assertThrows(IOException::class.java) {
            vault(keyFor = { create -> assertFalse(create); throw IOException() }).read()
        }
        assertThrows(AEADBadTagException::class.java) { vault(keyFor = { generate() }).read() }
        assertArrayEquals(original, backup.readBytes())
        assertFalse(base.exists())
    }

    @Test fun failedRestoreAndSilentCommitFailureAreExplicit() {
        base.writeBytes(sealed("partial"))
        backup.writeBytes(sealed("previous"))
        assertThrows(IOException::class.java) { vault(read = { base.readBytes() }).read() }
        assertThrows(IOException::class.java) { vault(write = { }).save("not committed") }
        assertEquals("previous", vault().read())
        assertThrows(IOException::class.java) { vault(write = { throw IOException() }).save("not committed") }
        assertEquals("previous", vault().read())
    }

    @Test fun restoredRegistryHonorsLogoutAndDoesNotOpenAnotherKey() {
        val keys = mutableMapOf<String, SecretKey>()
        val opened = mutableListOf<String>()
        fun registry(): AccountSessions {
            val store = vault()
            return AccountSessions(store::read, store::save,
                { SessionResumeBarrier(dir.root.toPath().resolve("max-$it.resume-denied")) }
            ) { slot, create ->
                opened.add(slot)
                keys[slot] ?: run { check(create); generate().also { keys[slot] = it } }
            }
        }
        fun add(id: Long) = registry().run {
            val response = org.json.JSONObject("""{"profile":{"contact":{"id":$id}}}""")
            acceptLogin(begin(null), response, "synthetic-$id", 0) { true }
        }
        val a = add(1)
        val b = add(2)
        val old = base.readBytes()
        assertEquals(SessionLogoutGate.Result.ERASED, registry().forget(a))
        backup.writeBytes(old)
        opened.clear()
        val restarted = registry()
        assertEquals(2L, restarted.choices().single().owner)
        assertThrows(IllegalStateException::class.java) { restarted.begin(a) }
        assertEquals("synthetic-2", restarted.begin(b).token)
        assertEquals(listOf(b.slot), opened)
    }
}
