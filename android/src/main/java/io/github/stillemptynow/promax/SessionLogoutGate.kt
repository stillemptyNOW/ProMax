package io.github.stillemptynow.promax

import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.attribute.BasicFileAttributes

/** Independent of the encrypted credential store; contains no token or identity.
 * An absent file permits an existing installation to resume its old session.
 * Every other filesystem error blocks resume. Android keeps this in noBackupFilesDir. */
internal class SessionResumeBarrier(private val path: Path) {
    fun blocked(): Boolean = try {
        Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        true
    } catch (_: NoSuchFileException) { false }

    fun block() {
        try { Files.createFile(path) } catch (_: FileAlreadyExistsException) { /* already denied */ }
        check(blocked())
    }

    fun unblock() { Files.deleteIfExists(path) }
}

/** Separate "display is gone", "credential erased" and "cannot resume after restart".
 * No MAX account or Android Keystore is touched by the unit tests. */
internal class SessionLogoutGate(
    private val isBlocked: () -> Boolean,
    private val block: () -> Unit,
    private val unblock: () -> Unit,
    private val read: () -> String?,
    private val writeVerified: (String) -> Unit,
    private val erase: () -> Unit
) {
    enum class Result { ERASED, BLOCKED_NOT_ERASED, NOT_DURABLE }
    private var denied = false

    @Synchronized fun candidate(): String? {
        if (denied) return null
        denied = try { isBlocked() } catch (_: Exception) { true }
        if (denied) return null
        return try { read()?.takeIf { it.isNotBlank() } } catch (_: Exception) {
            // Do not repeatedly open corrupted/unavailable credentials.
            // A new explicit login can replace them only after verification.
            denied = true
            null
        }
    }

    @Synchronized fun forget(): Result {
        denied = true
        return eraseWithBarrier(block, erase)
    }

    companion object {
        fun eraseWithBarrier(block: () -> Unit, erase: () -> Unit): Result {
            // Intentionally independent attempts: either operation alone protects
            // against automatic reuse, even if the other storage area is unavailable.
            val persisted = try { block(); true } catch (_: Exception) { false }
            return try { erase(); Result.ERASED } catch (_: Exception) {
                if (persisted) Result.BLOCKED_NOT_ERASED else Result.NOT_DURABLE
            }
        }
    }

    @Synchronized fun acceptVerified(token: String, fresh: Boolean) {
        require(token.isNotBlank())
        val blocked = denied || try { isBlocked() } catch (_: Exception) { true }
        if (blocked) {
            denied = true
            check(fresh) // A callback from old-token resume cannot lift a logout.
            block()     // Keep a durable barrier through replacement/write failure.
        }
        writeVerified(token)
        if (blocked) unblock() // Only AFTER new verified credentials committed.
        denied = false
    }
}
