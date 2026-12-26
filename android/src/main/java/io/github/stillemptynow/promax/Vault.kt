package io.github.stillemptynow.promax

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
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

internal class Vault(context: Context, scope:String = "native") {
    private val file = AtomicFile(context.noBackupFilesDir.resolve("promax-$scope.enc"))
    private val alias = if (scope == "native") "ProMax.Local.v1" else if (scope == "edits") "ProMax.Edits.v1" else "ProMax.Session.v1"
    private fun absent() = java.nio.file.Files.notExists(file.baseFile.toPath()) &&
        java.nio.file.Files.notExists(java.io.File(file.baseFile.path + ".bak").toPath())
    private val key by lazy { vaultKey(alias, absent()) }
    fun read() = if (absent()) "{}" else Envelope.open(key, file.readFully()).decodeToString()
    fun save(json: String) {
        val data = Envelope.seal(key, json.toByteArray())
        val stream = file.startWrite()
        try {
            stream.write(data)
            file.finishWrite(stream)
        } catch (e: Exception) {
            file.failWrite(stream)
            throw e
        }
    }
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
