package io.github.stillemptynow.promax

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object Envelope {
    private const val SUITE = "AES/GCM/NoPadding"
    private val context = "ProMax/local/v1".toByteArray()
    fun seal(key: SecretKey, data: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(SUITE)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(context)
        require(cipher.iv.size == 12)
        return cipher.iv + cipher.doFinal(data)
    }

    fun open(key: SecretKey, data: ByteArray): ByteArray {
        require(data.size >= 28)
        val cipher = Cipher.getInstance(SUITE)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12))
        cipher.updateAAD(context)
        return cipher.doFinal(data, 12, data.size - 12)
    }
}

internal class Vault(
    private val base: File,
    keyFor: (Boolean) -> SecretKey,
    private val readFully: () -> ByteArray,
    private val writeFully: (ByteArray) -> Unit
) {
    constructor(context: Context, scope: String = "native") :
        this(AtomicFile(context.noBackupFilesDir.resolve("promax-$scope.enc")), { create ->
            val alias = when (scope) {
                "native" -> "ProMax.Local.v1"
                "edits" -> "ProMax.Edits.v1"
                else -> "ProMax.Session.v1"
            }
            vaultKey(alias, create)
        })

    constructor(file: AtomicFile, keyFor: (Boolean) -> SecretKey) :
        this(file.baseFile, keyFor, file::readFully, { data ->
            val stream = file.startWrite()
            try {
                stream.write(data)
                stream.fd.sync()
                file.finishWrite(stream)
            } catch (e: Exception) {
                file.failWrite(stream)
                throw e
            }
        })

    private val backup = File(base.path + ".bak")
    private fun missing(file: File) = Files.notExists(file.toPath(), LinkOption.NOFOLLOW_LINKS)
    private fun absent() = missing(base) && missing(backup)
    private val key by lazy { keyFor(absent()) }

    // Both openRead and startWrite can replace base with the legacy backup.
    // Authenticate it first, even when a readable base also exists.
    private fun recover(): ByteArray {
        if (missing(backup)) return Envelope.open(key, readFully())
        val expected = backup.readBytes()
        val plain = Envelope.open(key, expected)
        if (!readFully().contentEquals(expected) || !missing(backup)) throw IOException("Vault recovery failed")
        return plain
    }

    fun read(): String = synchronized(ioLock) {
        if (absent()) "{}" else recover().decodeToString()
    }

    fun save(json: String) = synchronized(ioLock) {
        if (!missing(backup)) recover()
        val data = Envelope.seal(key, json.toByteArray())
        writeFully(data)
        // AtomicFile.finishWrite can merely log a failed rename.
        if (!missing(backup) || !readFully().contentEquals(data)) throw IOException("Vault commit failed")
    }

    // Activity recreation can leave two wrappers for the same path.
    private companion object { val ioLock = Any() }
}

internal fun vaultKey(alias: String, create: Boolean): SecretKey {
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    return store.getKey(alias, null) as? SecretKey ?: run {
        check(create)
        val generator = KeyGenerator.getInstance("AES", "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build())
        generator.generateKey()
    }
}
